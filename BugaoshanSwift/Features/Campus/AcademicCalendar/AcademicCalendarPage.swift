import SwiftUI

/// 事件类型 → 颜色（校历网格色条、事件圆点、主页日期块共用；五类五色相，区分明显）
extension AcademicCalendarEvent {
    var tint: Color {
        switch tag {
        case "holiday": return .red       // 假期
        case "exam": return .orange       // 考试
        case "start": return .green       // 开学/行课
        case "course": return .purple     // 实践/课程周
        default: return .indigo           // 其它活动
        }
    }
}

/// 校历页（对应 academic_calendar_page.dart 的交互校历）：整学期一屏连续滚动，一行一个教学周
/// （周日起，行首标月份与周次，星期表头钉在顶部），事件日按类型色条连成区间，事件说明与倒计时
/// 直接列在它开始的那一周下方，不用再去页底对照图例。进页面定位到本周，「今天」随时回到本周；
/// 学期经导航标题菜单切换。排版逻辑见 `AcademicCalendarLayout`
struct AcademicCalendarPage: View {
    @State private var calendar: AcademicCalendarData
    @State private var selectedSemesterIndex: Int
    /// 今天所在的学期；没有（寒暑假中段）时不显示「今天」按钮
    @State private var todaySemesterIndex: Int?
    @State private var showExportSheet = false
    /// 用户已经自己滚动过：此后尺寸再变也不把页面拉回本周（换学期时复位）
    @State private var hasScrolledByHand = false

    /// 定位到本周时本周所在行的位置：靠上，留出上一周的一角作上下文
    private static let todayAnchor = UnitPoint(x: 0.5, y: 0.15)

    /// 本地校历在构造时同步读好（缓存 → 内置）：推入转场开始时副标题、学期菜单、「今天」「导出」
    /// 与星期表头都已就位。原先在 task 里异步读，数据恰在转场中途到达时导航栏中途变化、
    /// 学期菜单修饰符切分支把整页重建（真机录屏里返回键与页面脱钩跳动的同类问题）
    init() {
        let data = Self.localCalendar()
        let now = Date()
        _calendar = State(initialValue: data)
        _todaySemesterIndex = State(initialValue: AcademicCalendarLayout.semesterIndex(containing: now, in: data.semesters))
        _selectedSemesterIndex = State(initialValue: AcademicCalendarLayout.defaultSemesterIndex(on: now, in: data.semesters) ?? 0)
    }

    /// NavigationLink(destination:) 每次渲染都会构造本页（校园页、主页校历卡），按缓存原文复用解析结果
    private static var localCache: (raw: String?, data: AcademicCalendarData)?

    private static func localCalendar() -> AcademicCalendarData {
        let raw = UserDefaults.standard.string(forKey: StorageKeys.cachedAcademicCalendarJson)
        if let localCache, localCache.raw == raw { return localCache.data }
        let data = AcademicCalendarService.localCalendar()
        localCache = (raw, data)
        return data
    }

    private var semesters: [AcademicCalendarSemester] {
        calendar.semesters
    }

    private var currentSemester: AcademicCalendarSemester? {
        semesters.indices.contains(selectedSemesterIndex) ? semesters[selectedSemesterIndex] : nil
    }

    var body: some View {
        let today = Date()
        let layout = currentSemester.map(AcademicCalendarLayout.init(semester:))
        ScrollViewReader { proxy in
            ScrollView {
                if let semester = currentSemester, let layout {
                    SemesterGrid(semester: semester, layout: layout, today: today)
                }
            }
            // 进页定位（含今天则到本周）。推入时滚动视图的尺寸和顶部内缩（导航栏、星期表头）分几步
            // 才到位，每变一次系统都把内容贴回顶端，所以每次变化后都重新定位，直到用户自己滚动为止；
            // 这几步都在首帧上屏之前，推入转场里看不到跳动。原先只在内容 onAppear 里调一次 scrollTo，
            // 随后被贴回顶端，页面一直停在学期开头、要点「今天」才到本周（2026-11-11 实测；
            // `ScrollPosition(id:)` 给初值、只等内容高度有值再定位这两种写法同样停在开头）
            .onScrollGeometryChange(for: [CGFloat].self) { geometry in
                [geometry.contentSize.height, geometry.containerSize.height, geometry.contentInsets.top]
            } action: { _, _ in
                guard !hasScrolledByHand, let layout else { return }
                scrollToToday(proxy, layout: layout, today: Date())
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { hasScrolledByHand = true }
            }
            // 换学期整个滚动视图重建：从顶部开始，内容排好后再定位一次。
            // 只换内容的话旧偏移会留下来
            .id(currentSemester?.name)
            .overlay { stateOverlay }
            .safeAreaBar(edge: .top) {
                if layout != nil {
                    WeekdayHeader()
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let todayIndex = todaySemesterIndex {
                        Button("今天") {
                            if todayIndex == selectedSemesterIndex, let layout {
                                withAnimation {
                                    scrollToToday(proxy, layout: layout, today: Date())
                                }
                            } else {
                                selectedSemesterIndex = todayIndex
                            }
                        }
                    }
                    if let semester = currentSemester, !semester.events.isEmpty {
                        Button {
                            showExportSheet = true
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .navigationTitle("校历")
        .navigationSubtitle(currentSemester?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SemesterSwitcherMenu(semesters: semesters, selection: $selectedSemesterIndex))
        .onChange(of: selectedSemesterIndex) {
            hasScrolledByHand = false
        }
        .sheet(isPresented: $showExportSheet) {
            if let semester = currentSemester {
                CalendarExportSheet(
                    title: String(localized: "校历导出"),
                    icsContent: IcsBuilder.academicCalendarIcs(semester: semester),
                    icsFileName: IcsBuilder.calendarFileName(semesterName: semester.name),
                    events: CalendarEventBuilder.academicEvents(semester: semester)
                )
            }
        }
        // 远程更新只写缓存，下次进入生效（同此前）；不绑在页面生命周期上，离开页面也不打断
        .onAppear {
            Task { await AcademicCalendarService().refreshFromRemote() }
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if semesters.isEmpty {
            ContentUnavailableView("暂无校历数据", systemImage: "calendar")
        }
    }

    private func scrollToToday(_ proxy: ScrollViewProxy, layout: AcademicCalendarLayout, today: Date) {
        if let week = layout.week(containing: today) {
            proxy.scrollTo(week.id, anchor: Self.todayAnchor)
        } else if let first = layout.weeks.first {
            proxy.scrollTo(first.id, anchor: .top)
        }
    }
}

// MARK: - 网格

/// 网格列宽：月份 | 周次 | 日 一 … 六（星期表头与各周行共用，保证列对齐）
private struct GridMetrics: DynamicProperty {
    static let horizontalPadding: CGFloat = 16
    /// 本周行底色：向左右页边距各探出的宽度与圆角
    static let currentWeekBleed: CGFloat = 8
    static let currentWeekCornerRadius: CGFloat = 12

    @ScaledMetric(relativeTo: .footnote) var monthWidth: CGFloat = 34
    @ScaledMetric(relativeTo: .footnote) var weekWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .body) var rowHeight: CGFloat = 46
    /// 今天圆点与事件色条的高度
    @ScaledMetric(relativeTo: .body) var markSize: CGFloat = 34

    var leadingWidth: CGFloat { monthWidth + weekWidth }
}

private struct GridColumns<Month: View, WeekNumber: View, Day: View>: View {
    let metrics: GridMetrics
    @ViewBuilder let month: () -> Month
    @ViewBuilder let week: () -> WeekNumber
    @ViewBuilder let day: (Int) -> Day

    var body: some View {
        HStack(spacing: 0) {
            column(width: metrics.monthWidth, alignment: .leading, month)
            column(width: metrics.weekWidth, alignment: .center, week)
            ForEach(0..<7, id: \.self) { index in
                day(index)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// 定宽列。内容可能为空（无月份标签/学期外无周次）：修饰符挂在空视图上不占位，
    /// 那一行会整体左移，所以先垫一个定宽的占位再叠内容
    private func column<Content: View>(
        width: CGFloat, alignment: Alignment, _ content: () -> Content
    ) -> some View {
        ZStack(alignment: alignment) {
            Color.clear
                .frame(width: width, height: 0)
            content()
        }
        .frame(width: width, alignment: alignment)
    }
}

/// 钉在顶部的星期表头（周日为首列：教务周以周日为首日，一行恰好一个教学周）
private struct WeekdayHeader: View {
    /// 动态键（目录里手动登记为 manual）
    private static let symbols = ["日", "一", "二", "三", "四", "五", "六"]

    var metrics = GridMetrics()

    var body: some View {
        GridColumns(metrics: metrics) {
            EmptyView()
        } week: {
            Text("周次")
                .font(.caption2)
        } day: { index in
            Text(LocalizedStringKey(Self.symbols[index]))
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, GridMetrics.horizontalPadding)
        .padding(.vertical, 6)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

private struct SemesterGrid: View {
    let semester: AcademicCalendarSemester
    let layout: AcademicCalendarLayout
    let today: Date

    var body: some View {
        let currentIndex = layout.weeks.firstIndex { $0.contains(today) }
        VStack(spacing: 0) {
            ForEach(Array(layout.weeks.enumerated()), id: \.element.id) { index, week in
                WeekBlock(
                    week: week, layout: layout, today: today,
                    isCurrent: index == currentIndex,
                    showsDivider: showsDivider(above: index, currentIndex: currentIndex)
                )
                .id(week.id)
            }
            footer
        }
        .padding(.horizontal, GridMetrics.horizontalPadding)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// 本周行有底色托着，紧贴它上下的两条分隔线不画（线压着圆角底色的边显得碎）。
    /// 本周下方列着事件说明时，下一周的线照留：它隔开的是说明与下一行
    private func showsDivider(above index: Int, currentIndex: Int?) -> Bool {
        guard index > 0 else { return false }
        guard let currentIndex else { return true }
        if index == currentIndex { return false }
        if index == currentIndex + 1 { return !layout.weeks[currentIndex].events.isEmpty }
        return true
    }

    private var footer: some View {
        let style = Date.FormatStyle.dateTime.year().month().day().beijingTime
        return VStack(spacing: 2) {
            Text(verbatim: "\(semester.startDate.formatted(style)) – \(semester.endDate.formatted(style))")
            Text("共 \(semester.totalWeeks) 周")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
        .padding(.bottom, 24)
    }
}

/// 一个教学周：日期行 + 本周开始的事件说明
private struct WeekBlock: View {
    let week: AcademicCalendarLayout.Week
    let layout: AcademicCalendarLayout
    let today: Date
    /// 今天所在的那一周：整行铺主题色浅底，滚动长学期时一眼找得到
    let isCurrent: Bool
    let showsDivider: Bool

    var metrics = GridMetrics()

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let days = week.days
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider {
                Divider()
                    .padding(.leading, metrics.monthWidth)
            }
            GridColumns(metrics: metrics) {
                if let date = week.monthLabelDate {
                    // 当前月份的标签着主题色（同系统日历），与本周周次、今天圆点同一套提示
                    let isCurrentMonth = BeijingTime.calendar.isDate(date, equalTo: today, toGranularity: .month)
                    Text(verbatim: date.formatted(Date.FormatStyle.dateTime.month(.abbreviated).beijingTime))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isCurrentMonth ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            } week: {
                if let number = week.number {
                    Text(verbatim: "\(number)")
                        .font(.subheadline.weight(isCurrent ? .bold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                        .accessibilityLabel(Text("第 \(number) 周"))
                }
            } day: { index in
                DayCell(
                    day: days[index],
                    event: layout.event(on: days[index]),
                    isToday: BeijingTime.isSameDay(days[index], today),
                    inSemester: week.number != nil,
                    markSize: metrics.markSize
                )
            }
            .frame(height: metrics.rowHeight)
            .background {
                // 事件色条：一段一个形状，铺在七个日期格那一块（月份、周次两列空出来）
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: metrics.leadingWidth)
                    ZStack {
                        ForEach(layout.eventRuns(in: week)) { run in
                            EventBar(run: run, markSize: metrics.markSize)
                        }
                    }
                }
            }
            .background {
                if isCurrent {
                    // 整行（含月份、周次两列）的圆角浅底，向页边距里探出一段：行尾平切的色条不会戳出圆角。
                    // 深色底上同样的透明度太暗，提一档（同事件色条）
                    RoundedRectangle(cornerRadius: GridMetrics.currentWeekCornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.2 : 0.1))
                        .padding(.horizontal, -GridMetrics.currentWeekBleed)
                }
            }

            if !week.events.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(week.events, id: \.label) { event in
                        EventLine(event: event, today: today)
                    }
                }
                .padding(.leading, metrics.leadingWidth + 6)
                .padding(.top, 2)
                .padding(.bottom, 14)
            }
        }
    }
}

/// 日期格：今天实心主题色圆；事件日的数字着事件色（色条另由 `EventBar` 画在行背景里）；
/// 学期外的日子（报到周、寒暑假）数字淡显
private struct DayCell: View {
    let day: Date
    let event: AcademicCalendarEvent?
    let isToday: Bool
    let inSemester: Bool
    let markSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let number = BeijingTime.calendar.component(.day, from: day)
        Text(verbatim: "\(number)")
            .font(.body.weight(isToday || number == 1 ? .semibold : (event != nil ? .medium : .regular)))
            .monospacedDigit()
            .foregroundStyle(numberColor)
            .frame(width: markSize, height: markSize)
            .background {
                if isToday {
                    Circle().fill(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
    }

    /// 事件日的数字用事件色，往正文色靠三成保证在浅色条上读得清（系统橙、绿直接当字色太浅）
    private var numberColor: Color {
        if isToday { return .white }
        if let event {
            return event.tint.mix(with: colorScheme == .dark ? .white : .black, by: 0.3)
        }
        return inSemester ? .primary : .secondary
    }

    private var accessibilityText: Text {
        let date = day.formatted(Date.FormatStyle.dateTime.month().day().weekday(.wide).beijingTime)
        if let event {
            return Text(verbatim: "\(date), \(event.label)")
        }
        return Text(verbatim: date)
    }
}

/// 一段事件色条：两端的半圆正好套住首末日的数字（单日就是一个圆，与今天的圆点同大），
/// 延续到上/下一行的那端铺到行边并渐隐
private struct EventBar: View {
    let run: AcademicCalendarLayout.EventRun
    let markSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    /// 延续端渐隐的宽度（占一个日期格的比例）
    private static let fadeCells: CGFloat = 0.4

    var body: some View {
        let shape = EventBarShape(run: run, markSize: markSize)
        // 先垫一层页面底色再铺事件色：本周行有主题色浅底，半透明的事件色直接叠上去会发灰
        // （橙色考试周叠在青绿底上成了土黄），垫底后各行色条同色
        shape
            .fill(Color(.systemBackground))
            // 深色底上同样的透明度太暗，提一档
            .overlay { shape.fill(run.event.tint.opacity(colorScheme == .dark ? 0.3 : 0.18)) }
            .mask {
                let fade = Self.fadeCells / 7
                LinearGradient(
                    stops: [
                        .init(color: run.continuesBefore ? .clear : .black, location: 0),
                        .init(color: .black, location: fade),
                        .init(color: .black, location: 1 - fade),
                        .init(color: run.continuesAfter ? .clear : .black, location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            }
    }
}

/// 色条轮廓，画在七个日期格合起来的矩形里
private struct EventBarShape: Shape {
    let run: AcademicCalendarLayout.EventRun
    let markSize: CGFloat

    func path(in rect: CGRect) -> Path {
        let cell = rect.width / 7
        let radius = markSize / 2
        let minX = run.continuesBefore ? rect.minX : rect.minX + cell * (CGFloat(run.start) + 0.5) - radius
        let maxX = run.continuesAfter ? rect.maxX : rect.minX + cell * (CGFloat(run.end) + 0.5) + radius
        let leading = run.continuesBefore ? 0 : radius
        let trailing = run.continuesAfter ? 0 : radius
        return Path(
            roundedRect: CGRect(x: minX, y: rect.midY - radius, width: maxX - minX, height: markSize),
            cornerRadii: RectangleCornerRadii(
                topLeading: leading, bottomLeading: leading, bottomTrailing: trailing, topTrailing: trailing
            ),
            style: .circular
        )
    }
}

/// 事件说明：色点 + 名称 + 倒计时，次行日期（区间带天数）；已结束的淡显
private struct EventLine: View {
    let event: AcademicCalendarEvent
    let today: Date

    var body: some View {
        let status = event.status(on: today)
        let finished = status == .finished
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(event.tint.opacity(finished ? 0.4 : 1))
                    .frame(width: 8, height: 8)
                Text(verbatim: event.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(finished ? Color.secondary : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                statusText(status)
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(statusColor(status))
            }
            dateText
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
        }
        .accessibilityElement(children: .combine)
    }

    private func statusText(_ status: AcademicCalendarEventStatus) -> Text {
        switch status {
        case .finished:
            return Text("已结束")
        case .active(let daysLeft):
            return event.dayCount == 1 ? Text("今天") : Text("进行中 · 还剩 \(daysLeft) 天")
        case .upcoming(1):
            return Text("明天")
        case .upcoming(let days):
            return Text("\(days) 天后")
        }
    }

    private func statusColor(_ status: AcademicCalendarEventStatus) -> Color {
        switch status {
        case .finished: Color(.tertiaryLabel)
        case .active: Color.accentColor
        case .upcoming: Color.secondary
        }
    }

    /// 单日「8月31日 周一」，区间「10月1日 – 10月7日 · 7 天」（按北京日历）
    private var dateText: Text {
        guard let end = event.endDate, end.days(since: event.date) > 0 else {
            return Text(verbatim: event.date.formatted(
                Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime))
        }
        let style = Date.FormatStyle.dateTime.month().day().beijingTime
        let range = "\(event.date.formatted(style)) – \(end.formatted(style))"
        return Text("\(range) · \(event.dayCount) 天")
    }
}

/// 学期切换：挂在导航标题菜单（与计划完成度页的方案切换同一交互）
private struct SemesterSwitcherMenu: ViewModifier {
    let semesters: [AcademicCalendarSemester]
    @Binding var selection: Int

    func body(content: Content) -> some View {
        // 条件放在工具栏内容里，不切修饰符分支（会把整页视图重建，见计划完成度页 PlanSwitcherMenu）
        content.toolbar {
            if semesters.count > 1 {
                ToolbarTitleMenu {
                    Picker("学期", selection: $selection) {
                        ForEach(Array(semesters.enumerated()).reversed(), id: \.offset) { index, semester in
                            Text(verbatim: semester.name).tag(index)
                        }
                    }
                }
            }
        }
    }
}
