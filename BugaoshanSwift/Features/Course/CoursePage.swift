import SwiftUI

/// 详情/编辑两态的呈现槽（单一 sheet(item:) 驱动，消除双 sheet 竞争）
enum CourseSheet: Identifiable {
    case detail(Course)
    /// original = nil 时为新建课程
    case edit(Course?)

    var id: String {
        switch self {
        case .detail(let course): return "detail-\(course.id)"
        case .edit: return "edit"
        }
    }
}

/// 课表主页面（对应 course_page.dart）：
/// 页内顶栏（标题=周次，副标题=日期与状态；标题菜单切换课表/回到本周；
/// 前导翻周、尾随导入导出/添加）+ 水平翻页周网格 + 假期页 + 空态。
struct CoursePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var config: AppConfig
    @StateObject private var provider: CourseProvider

    @State private var pageIndex = 0
    /// 详情/编辑共用一个呈现槽（单一 sheet(item:)）：
    /// 冷启动后首次「详情→编辑」若用两个独立 sheet 状态，编辑 sheet 的
    /// content 会在旧状态快照中求值（editingCourse 仍为 nil）而弹出新建；
    /// 合并为一个枚举后 item 切换由 SwiftUI 原生处理，无时序竞争
    @State private var activeSheet: CourseSheet?
    @State private var showImportSheet = false
    @State private var showCalendarExport = false
    @State private var showManagement = false
    @State private var showRecolorConfirm = false

    init() {
        // CourseProvider 依赖 environment，占位注入，onAppear 内重建
        _provider = StateObject(wrappedValue: CourseProvider(database: DatabaseService()))
    }

    var body: some View {
        Group {
            if provider.hasSchedule, let scheduleConfig = provider.config {
                courseContent(scheduleConfig)
            } else if !provider.hasLoaded {
                // 首次加载中：中性占位，避免「导入课表」空态闪现
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NoScheduleView(
                    onImport: { showImportSheet = true },
                    onManage: { showManagement = true },
                    onCreate: {
                        Task {
                            await provider.createSchedule(name: String(localized: "默认课表"))
                        }
                    }
                )
            }
        }
        .task {
            environment.authLogger.i("App", "boot: CoursePage task")
            provider.attach(database: environment.database)
            await provider.reload()
            environment.authLogger.i("App", "boot: CoursePage first reload done")
            resetToToday()
        }
        .onChange(of: provider.config?.id) {
            resetToToday()
        }
        .onChange(of: showVacationPage) { _, available in
            // 放假页消失（如删掉了下学期课表）时，停在放假页的页码已越界，落回末周
            guard !available, let scheduleConfig = provider.config,
                  pageIndex >= scheduleConfig.totalWeeks else { return }
            pageIndex = scheduleConfig.totalWeeks - 1
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .detail(let course):
                CourseDetailSheet(
                    course: course,
                    config: provider.config ?? ScheduleConfig(),
                    onClose: { activeSheet = nil },
                    onEdit: { courseToEdit in
                        activeSheet = .edit(courseToEdit)
                    },
                    onDelete: { courseId in
                        activeSheet = nil
                        Task { await provider.deleteCourse(id: courseId) }
                    }
                )
                .presentationDetents([.medium])
            case .edit(let original):
                NavigationStack {
                    CourseEditPage(
                        provider: provider,
                        original: original,
                        prefillDayOfWeek: nil,
                        prefillSection: nil
                    )
                }
            }
        }
        .sheet(isPresented: $showCalendarExport) {
            if let sheet = exportSheet {
                sheet.environmentObject(environment)
            }
        }
        .sheet(isPresented: $showImportSheet) {
            ImportScheduleSheet(provider: provider)
        }
        .sheet(isPresented: $showManagement) {
            NavigationStack {
                ScheduleManagementPage(provider: provider)
            }
        }
    }

    // MARK: - 主体

    /// 今天处于两学期之间的假期：末周之后多一页放假页（规则见 ScheduleConfig.isOnVacation）
    private var showVacationPage: Bool {
        provider.config?.isOnVacation(on: Date(), schedules: provider.schedules) ?? false
    }

    @ViewBuilder
    private func courseContent(_ scheduleConfig: ScheduleConfig) -> some View {
        let showVacationPage = self.showVacationPage
        let pageCount = showVacationPage ? scheduleConfig.totalWeeks + 1 : scheduleConfig.totalWeeks
        let headerWeek = min(pageIndex + 1, scheduleConfig.totalWeeks)
        let isViewingVacation = showVacationPage && pageIndex >= scheduleConfig.totalWeeks
        let style = gridStyle
        VStack(spacing: 0) {
            headerBar(
                title: isViewingVacation ? Text("放假中") : Text("第 \(headerWeek) 周"),
                subtitle: subtitle(scheduleConfig, visibleWeek: headerWeek, isOnVacation: showVacationPage),
                pageCount: pageCount
            )
            CourseGridHeader(
                config: scheduleConfig,
                week: headerWeek,
                showWeekend: config.showWeekend,
                todayWeek: provider.currentWeek
            )
            Divider()
            // 网格视口 = 顶栏与 tab bar 之间的剩余空间。GeometryReader 自身尺寸
            // 只取决于父级提议、不依赖内容，行高由视口推导不会形成布局循环
            GeometryReader { geo in
                let sections = CGFloat(scheduleConfig.sectionsPerDay)
                // 行高：自动（0）＝整表一屏适应；显式（>0）直接生效，超出视口时网格纵向滚动
                let autoRowHeight = max(geo.size.height / sections, 1)
                let rowHeight = config.courseRowHeight > 0 ? config.courseRowHeight : autoRowHeight
                let gridHeight = sections * rowHeight
                if rowHeight > autoRowHeight {
                    ScrollView(.vertical) {
                        gridBody(scheduleConfig, headerWeek: headerWeek, rowHeight: rowHeight,
                                 gridHeight: gridHeight, style: style, showVacationPage: showVacationPage)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else {
                    gridBody(scheduleConfig, headerWeek: headerWeek, rowHeight: rowHeight,
                             gridHeight: gridHeight, style: style, showVacationPage: showVacationPage)
                }
            }
        }
        // 课表背景图（set_course_style_page.dart）：铺在整页内容之下；
        // ignoresSafeArea 让背景延伸到状态栏/底部安全区，避免上下白条
        .background { ScheduleBackgroundLayer().ignoresSafeArea() }
    }

    // MARK: - 顶栏

    /// 页内顶栏（根级导航栏隐藏，见 MainTabView）：布局对齐系统导航栏——
    /// 前导翻周、居中标题菜单（回到本周/切换课表/管理）、尾随更多与添加；
    /// 按钮用系统液态玻璃按钮样式
    private func headerBar(title: Text, subtitle: String, pageCount: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                movePage(-1, total: pageCount)
            } label: {
                headerIcon("上一周", systemImage: "chevron.left")
            }
            .disabled(pageIndex <= 0)
            Button {
                movePage(1, total: pageCount)
            } label: {
                headerIcon("下一周", systemImage: "chevron.right")
            }
            .disabled(pageIndex >= pageCount - 1)

            Spacer(minLength: 0)
            titleMenu(title: title, subtitle: subtitle)
            Spacer(minLength: 0)

            Menu {
                Button {
                    showImportSheet = true
                } label: {
                    Label("导入课表", systemImage: "square.and.arrow.down")
                }
                Button {
                    exportSchedule()
                } label: {
                    Label("导出课表", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button {
                    showRecolorConfirm = true
                } label: {
                    Label("随机配色", systemImage: "paintpalette")
                }
                .disabled(provider.courses.isEmpty)
                Button {
                    showManagement = true
                } label: {
                    Label("管理课表", systemImage: "list.bullet")
                }
            } label: {
                headerIcon("更多", systemImage: "ellipsis")
            }
            .confirmationDialog("随机配色", isPresented: $showRecolorConfirm, titleVisibility: .visible) {
                Button("重新配色") {
                    Task { await provider.recolorCourses() }
                }
            } message: {
                Text("为本课表的课程重新随机分配颜色：同一门课同色，不同课程不重复。手动选过的颜色会被替换。")
            }
            Button {
                activeSheet = .edit(nil)
            } label: {
                headerIcon("添加课程", systemImage: "plus")
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .scenePadding(.horizontal)
        .padding(.bottom, 8)
    }

    /// 顶栏图标：统一字形框，使不同符号（… 较扁）的玻璃圆钮等大（约 44pt，同系统栏按钮）
    private func headerIcon(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .frame(width: 28, height: 28)
        }
    }

    /// 标题菜单（对应系统 toolbarTitleMenu 交互）：周次标题 + 日期副标题
    private func titleMenu(title: Text, subtitle: String) -> some View {
        Menu {
            Button {
                resetToToday()
            } label: {
                Label("回到本周", systemImage: "calendar.badge.clock")
            }
            Picker(selection: scheduleSelection) {
                ForEach(provider.schedules, id: \.id) { schedule in
                    (schedule.semesterName.isEmpty ? Text("默认课表") : Text(verbatim: schedule.semesterName))
                        .tag(schedule.id)
                }
            } label: {
                Label("切换课表", systemImage: "arrow.left.arrow.right")
            }
            .pickerStyle(.menu)
            Button {
                showManagement = true
            } label: {
                Label("管理课表", systemImage: "list.bullet")
            }
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    title
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.down.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                }
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    /// 标题菜单的课表选择绑定：选中即切换
    private var scheduleSelection: Binding<String> {
        Binding(
            get: { provider.currentScheduleId },
            set: { id in
                guard id != provider.currentScheduleId else { return }
                Task { await provider.switchSchedule(id: id) }
            }
        )
    }

    /// 导航副标题：今天日期 · 周次状态（未开学/放假中/本周/当前第 N 周）。
    /// 「放假中」描述今天而非所看的页：假期里翻回各周也照样显示（同 Flutter 顶栏假期徽章）
    private func subtitle(_ scheduleConfig: ScheduleConfig, visibleWeek: Int, isOnVacation: Bool) -> String {
        let today = Date().formatted(Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime)
        let status: String
        // 与 getCurrentWeek 同一口径：周一开学时，开学前一天的周日已属第 1 周（网格第 1 周周日列）
        if scheduleConfig.teachingWeek(of: Date()) < 1 {
            status = String(localized: "未开学")
        } else if isOnVacation {
            status = String(localized: "放假中")
        } else if visibleWeek == scheduleConfig.getCurrentWeek() {
            status = String(localized: "本周")
        } else {
            status = String(localized: "当前第 \(scheduleConfig.getCurrentWeek()) 周")
        }
        return "\(today) · \(status)"
    }

    /// 网格体：节次列 + 横向翻周 TabView；行高由调用方定
    private func gridBody(
        _ scheduleConfig: ScheduleConfig,
        headerWeek: Int,
        rowHeight: Double,
        gridHeight: Double,
        style: CourseGridStyle,
        showVacationPage: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            // 节次列固定在分页视图外：横向翻周时不随页滑动
            CourseGridGutter(
                config: scheduleConfig,
                week: headerWeek,
                todayWeek: provider.currentWeek,
                rowHeight: rowHeight,
                showGridLines: config.showCourseGrid
            )
            TabView(selection: $pageIndex) {
                ForEach(1...scheduleConfig.totalWeeks, id: \.self) { week in
                    CourseGridDayColumns(
                        courses: provider.courses,
                        config: scheduleConfig,
                        week: week,
                        showWeekend: config.showWeekend,
                        todayWeek: provider.currentWeek,
                        rowHeight: rowHeight,
                        style: style,
                        onTapCourse: { course in
                            activeSheet = .detail(course)
                        }
                    )
                    .tag(week - 1)
                }
                if showVacationPage {
                    VacationView(config: scheduleConfig)
                        .tag(scheduleConfig.totalWeeks)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: gridHeight)
        }
    }

    /// 从 AppConfig 组装课表样式
    private var gridStyle: CourseGridStyle {
        CourseGridStyle(
            cardFontSize: config.courseCardFontSize,
            colorOpacity: config.courseColorOpacity,
            showGridLines: config.showCourseGrid,
            showTeacherName: config.showTeacherName,
            showLocation: config.showLocation,
            showWeeks: config.showCourseWeeks,
            showNonCurrentWeekCourses: config.showNonCurrentWeekCourses
        )
    }

    // MARK: - 翻周

    /// 落到今天所在的页：放假中直接进放假页（同 Flutter _indexForToday，不再先停末周），
    /// 否则当前教学周（学期前第 1 周、学期后末周）。冷启动、切换课表、「回到本周」共用
    private func resetToToday() {
        guard let scheduleConfig = provider.config else { return }
        let target = showVacationPage
            ? scheduleConfig.totalWeeks
            : min(max(provider.currentWeek - 1, 0), scheduleConfig.totalWeeks - 1)
        withAnimation(config.pageAnimation) {
            pageIndex = target
        }
    }

    private func movePage(_ delta: Int, total: Int) {
        let target = min(max(pageIndex + delta, 0), total - 1)
        withAnimation(config.pageAnimation) {
            pageIndex = target
        }
    }

    private func exportSchedule() {
        showCalendarExport = true
    }

    private var exportSheet: CalendarExportSheet? {
        guard let config = provider.config else { return nil }
        return CalendarExportSheet(
            title: String(localized: "导出课表"),
            icsContent: IcsBuilder.courseScheduleIcs(config: config, courses: provider.courses),
            icsFileName: IcsBuilder.calendarFileName(semesterName: config.semesterName),
            events: CalendarEventBuilder.courseEvents(config: config, courses: provider.courses),
            includeCopy: true,
            onCopy: {
                if let json = provider.exportCurrentSchedule() {
                    UIPasteboard.general.string = json
                }
            }
        )
    }
}

// MARK: - 空态

struct NoScheduleView: View {
    let onImport: () -> Void
    let onManage: () -> Void
    let onCreate: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("暂无课表", systemImage: "calendar")
        } description: {
            Text("从教务系统导入，或从其他设备分享的文件导入")
        } actions: {
            Button("导入课表", action: onImport)
                .buttonStyle(.borderedProminent)
            Button("新建课表", action: onCreate)
            Button("课表管理", action: onManage)
        }
    }
}

// MARK: - 假期页

struct VacationView: View {
    let config: ScheduleConfig

    var body: some View {
        ContentUnavailableView {
            Label("放假中", systemImage: "beach.umbrella.fill")
        } description: {
            Text(verbatim: vacationText)
        }
    }

    private var vacationText: String {
        let today = Date().startOfDay
        let end = config.semesterEndDate.startOfDay
        if today > end {
            let days = today.days(since: end)
            return String(localized: "本学期已结束（\(days) 天前）")
        }
        let days = end.days(since: today)
        return String(localized: "距离放假还有 \(days) 天")
    }
}
