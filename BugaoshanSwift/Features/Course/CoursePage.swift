import SwiftUI

/// 详情/编辑两态的呈现槽（单一 sheet(item:) 驱动，消除双 sheet 竞争）
enum CourseSheet: Identifiable {
    /// week = 打开时课表页正在看的教学周
    case detail(Course, week: Int)
    case edit(Course)
    /// 以该课程为模板新建
    case copy(Course)
    case create

    var id: String {
        switch self {
        case .detail(let course, _): return "detail-\(course.id)"
        case .edit(let course): return "edit-\(course.id)"
        case .copy(let course): return "copy-\(course.id)"
        case .create: return "create"
        }
    }
}

/// 课表主页面（对应 course_page.dart）：
/// 页内顶栏（标题=周次，副标题=日期与状态；标题菜单回到本周/跳到某周/切换课表；
/// 前导翻周、尾随更多）+ 水平翻页周网格 + 假期页 + 空态。
/// 网格只有「点课程卡看详情」一种交互，编辑/删除/创建副本都在详情里（课表主要用来看，见 CourseGridDayColumns）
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
    @State private var showScheduleSettings = false
    @State private var showCourseStyle = false

    init() {
        // CourseProvider 依赖 environment，占位注入，onAppear 内重建
        _provider = StateObject(wrappedValue: CourseProvider(database: DatabaseService()))
    }

    var body: some View {
        Group {
            // 等首次加载完（课程与当前周都就绪）再建网格：否则翻页视图先按第 1 周建好几页、随即跳到本周又重建
            if provider.hasLoaded, provider.hasSchedule, let scheduleConfig = provider.config {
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
                            // 新课表的开学日期是今天，接着打开设置让用户改成真实的
                            showScheduleSettings = true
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
        // 翻到相邻一周（滑动停稳或点箭头）时一下轻触感；选周次、回到本周、切课表这类跨多周的跳转不给
        .sensoryFeedback(trigger: pageIndex) { old, new in
            abs(new - old) == 1 ? .selection : nil
        }
        .onChange(of: showVacationPage) { _, available in
            // 放假页消失（如删掉了下学期课表）时，停在放假页的页码已越界，落回末周
            guard !available, let scheduleConfig = provider.config,
                  pageIndex >= scheduleConfig.totalWeeks else { return }
            pageIndex = scheduleConfig.totalWeeks - 1
        }
        // 总周数改小（课表设置）后页码越界：落回末周
        .onChange(of: provider.config?.totalWeeks) { _, total in
            guard let total, !showVacationPage, pageIndex >= total else { return }
            pageIndex = max(total - 1, 0)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .detail(let course, let week):
                CourseDetailSheet(
                    course: course,
                    config: provider.config ?? ScheduleConfig(),
                    courses: provider.courses,
                    week: week,
                    onEdit: { activeSheet = .edit($0) },
                    onCopy: { activeSheet = .copy($0) },
                    onDelete: { courseId in
                        activeSheet = nil
                        Task { await provider.deleteCourse(id: courseId) }
                    }
                )
                .presentationDetents([.medium, .large])
            case .edit(let original):
                NavigationStack {
                    CourseEditPage(provider: provider, original: original)
                }
            case .copy(let template):
                NavigationStack {
                    CourseEditPage(provider: provider, original: template, isCopy: true)
                }
            case .create:
                NavigationStack {
                    CourseEditPage(provider: provider, original: nil)
                }
            }
        }
        .sheet(isPresented: $showScheduleSettings) {
            if let scheduleConfig = provider.config {
                NavigationStack {
                    ScheduleSettingsPage(provider: provider, schedule: scheduleConfig)
                }
            }
        }
        .sheet(isPresented: $showCourseStyle) {
            NavigationStack {
                CourseStyleSettingsPage()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成", role: .confirm) { showCourseStyle = false }
                        }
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

    /// 页内顶栏（根级导航栏透明、无内容且不占版面，见 MainTabView）：布局对齐系统导航栏——
    /// 前导翻周（一组）、居中标题菜单（回到本周/选择周次/切换课表/管理）、尾随更多（添加课程也收在里面：
    /// 课表以看为主、课程几乎都来自教务导入，用户不要一点就加课的顶栏按钮）。
    /// 周次只用小标题：主页大标题下已经写着第几周，这里不再用大标题重复（2026-11-10 试过与主页
    /// 同款的左对齐大标题，被否决：「没必要大张旗鼓展示第 11 周，主页已经有了，还都在一个角落」）
    private func headerBar(title: Text, subtitle: String, pageCount: Int) -> some View {
        ZStack {
            // 标题按整行居中，两侧让出翻周胶囊的宽度（右侧「…」较窄，让同样的宽度标题才居中）
            titleMenu(title: title, subtitle: subtitle)
                .padding(.horizontal, Self.stepperWidth + 8)
            HStack(spacing: 0) {
                weekStepper(pageCount: pageCount)
                Spacer(minLength: 0)
                moreMenu
            }
        }
        .scenePadding(.horizontal)
        .padding(.bottom, 8)
    }

    /// 「…」的字形框；玻璃按钮样式给它四周各加 7pt，实测是 42pt 的圆，翻周胶囊取同样的高度
    private static let headerGlyphSize: Double = 28
    private static let headerButtonHeight: Double = 42
    private static let stepperButtonWidth: Double = 38
    private static let stepperWidth: Double = stepperButtonWidth * 2 + 8

    /// 上一周 / 下一周：两个按钮共用一块玻璃胶囊（同系统导航栏里成组的按钮），比三个并排圆钮轻
    private func weekStepper(pageCount: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                movePage(-1, total: pageCount)
            } label: {
                stepperIcon("上一周", systemImage: "chevron.left", enabled: pageIndex > 0)
            }
            .disabled(pageIndex <= 0)
            Button {
                movePage(1, total: pageCount)
            } label: {
                stepperIcon("下一周", systemImage: "chevron.right", enabled: pageIndex < pageCount - 1)
            }
            .disabled(pageIndex >= pageCount - 1)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// 字形颜色同「…」（玻璃按钮样式用主题色）；到头时置灰
    private func stepperIcon(_ title: LocalizedStringKey, systemImage: String, enabled: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.title3)
            .foregroundStyle(enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .frame(width: Self.stepperButtonWidth, height: Self.headerButtonHeight)
            .contentShape(.rect)
    }

    /// 「…」：导入、导出、添加课程 | 随机配色、课程样式 | 课表设置、管理课表
    private var moreMenu: some View {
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
            Button {
                activeSheet = .create
            } label: {
                Label("添加课程", systemImage: "plus")
            }
            Divider()
            Button {
                showRecolorConfirm = true
            } label: {
                Label("随机配色", systemImage: "paintpalette")
            }
            .disabled(provider.courses.isEmpty)
            Button {
                showCourseStyle = true
            } label: {
                Label("课程样式", systemImage: "square.grid.3x3")
            }
            Divider()
            Button {
                showScheduleSettings = true
            } label: {
                Label("课表设置", systemImage: "slider.horizontal.3")
            }
            Button {
                showManagement = true
            } label: {
                Label("管理课表", systemImage: "list.bullet")
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: Self.headerGlyphSize, height: Self.headerGlyphSize)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .confirmationDialog("随机配色", isPresented: $showRecolorConfirm, titleVisibility: .visible) {
            Button("重新配色") {
                Task { await provider.recolorCourses() }
            }
        } message: {
            Text("为本课表的课程重新随机分配颜色：同一门课同色，不同课程不重复。手动选过的颜色会被替换。")
        }
    }

    /// 标题菜单（对应系统 toolbarTitleMenu 交互）：周次标题 + 日期副标题。
    /// 回到本周 / 跳到任意一周（不用连点翻周）/ 切换课表 / 管理课表
    private func titleMenu(title: Text, subtitle: String) -> some View {
        Menu {
            Button {
                resetToToday()
            } label: {
                Label("回到本周", systemImage: "calendar.badge.clock")
            }
            .disabled(pageIndex == todayPageIndex)
            if let scheduleConfig = provider.config {
                Picker(selection: weekSelection) {
                    ForEach(1...max(scheduleConfig.totalWeeks, 1), id: \.self) { week in
                        if week == provider.currentWeek {
                            Text("第 \(week) 周 · 本周").tag(week - 1)
                        } else {
                            Text("第 \(week) 周").tag(week - 1)
                        }
                    }
                    if showVacationPage {
                        Text("放假中").tag(scheduleConfig.totalWeeks)
                    }
                } label: {
                    Label("选择周次", systemImage: "calendar")
                }
                .pickerStyle(.menu)
            }
            Divider()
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
                    .minimumScaleFactor(0.85)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// 标题菜单的周次选择：选中即翻到该周
    private var weekSelection: Binding<Int> {
        Binding(
            get: { pageIndex },
            set: { index in
                withAnimation(config.pageAnimation) {
                    pageIndex = index
                }
            }
        )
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
    /// 「放假中」描述今天而非所看的页：假期里翻回各周也照样显示（同 Flutter 顶栏假期徽章）。
    /// 看别的周时状态较长，日期省掉星期，免得被两侧按钮挤成省略号
    private func subtitle(_ scheduleConfig: ScheduleConfig, visibleWeek: Int, isOnVacation: Bool) -> String {
        let dateStyle = Date.FormatStyle.dateTime.month().day()
        let withWeekday = Date().formatted(dateStyle.weekday(.abbreviated).beijingTime)
        // 与 getCurrentWeek 同一口径：周一开学时，开学前一天的周日已属第 1 周（网格第 1 周周日列）
        if scheduleConfig.teachingWeek(of: Date()) < 1 {
            return "\(withWeekday) · " + String(localized: "未开学")
        } else if isOnVacation {
            return "\(withWeekday) · " + String(localized: "放假中")
        } else if visibleWeek == scheduleConfig.getCurrentWeek() {
            return "\(withWeekday) · " + String(localized: "本周")
        }
        let dateOnly = Date().formatted(dateStyle.beijingTime)
        return "\(dateOnly) · " + String(localized: "当前第 \(scheduleConfig.getCurrentWeek()) 周")
    }

    /// 网格体：节次列 + 横向翻周（CourseWeekPager）；行高由调用方定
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
                rowHeight: rowHeight
            )
            CourseWeekPager(
                pageCount: showVacationPage ? scheduleConfig.totalWeeks + 1 : scheduleConfig.totalWeeks,
                selection: $pageIndex,
                animation: config.pageAnimation
            ) { index in
                if index < scheduleConfig.totalWeeks {
                    CourseWeekPage(columns: CourseGridDayColumns(
                        courses: provider.courses,
                        config: scheduleConfig,
                        week: index + 1,
                        showWeekend: config.showWeekend,
                        todayWeek: provider.currentWeek,
                        rowHeight: rowHeight,
                        style: style,
                        onTapCourse: { course in
                            activeSheet = .detail(course, week: index + 1)
                        }
                    ))
                    .equatable()
                } else {
                    VacationView(config: scheduleConfig)
                }
            }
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

    /// 今天所在的页：放假中是放假页（同 Flutter _indexForToday，不再先停末周），
    /// 否则当前教学周（学期前第 1 周、学期后末周）
    private var todayPageIndex: Int {
        guard let scheduleConfig = provider.config else { return 0 }
        return showVacationPage
            ? scheduleConfig.totalWeeks
            : min(max(provider.currentWeek - 1, 0), scheduleConfig.totalWeeks - 1)
    }

    /// 落到今天所在的页。冷启动、切换课表、「回到本周」共用
    private func resetToToday() {
        guard provider.config != nil else { return }
        let target = todayPageIndex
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

// MARK: - 翻页的一页

/// 翻页视图的一页：一周的天列 + 没有课时的提示（不拦截翻页手势）。
/// 翻页一改页码课表页就整体重算，已建好的几页靠 `.equatable()` 跳过（比较时略过点按回调），
/// 否则每翻一页都要把这几页的课程卡重算一遍
private struct CourseWeekPage: View, Equatable {
    let columns: CourseGridDayColumns

    var body: some View {
        columns.overlay {
            if columns.courses.isEmpty {
                Text("课表里还没有课程")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            } else if !columns.courses.contains(where: { $0.isActive(inWeek: columns.week) }) {
                Text("第 \(columns.week) 周没有课")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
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
