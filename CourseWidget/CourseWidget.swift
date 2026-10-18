import AppIntents
import SwiftUI
import WidgetKit

// MARK: - 配置（长按小组件 →「编辑小组件」）

enum CourseColorStyle: String, AppEnum {
    case colorful
    case monochrome

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "配色" }
    static var caseDisplayRepresentations: [CourseColorStyle: DisplayRepresentation] {
        [.colorful: "课程颜色", .monochrome: "单色"]
    }
}

enum CourseDensity: String, AppEnum {
    case standard
    case compact

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "排版" }
    static var caseDisplayRepresentations: [CourseDensity: DisplayRepresentation] {
        [.standard: "标准", .compact: "紧凑"]
    }
}

/// 今日课程的配置。旧版三项偏好（widget_show_tomorrow / widget_color_style / widget_density）
/// 移植自 Flutter 版，存在 App Group 里，但 App 从未提供设置入口；现改为每个小组件各自配置
struct CourseWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "今日课程" }
    static var description: IntentDescription { "今天接下来的课程，课上完后可显示明天的课。" }

    @Parameter(title: "课上完后显示明天", default: true)
    var showsTomorrow: Bool

    @Parameter(title: "配色", default: .colorful)
    var colorStyle: CourseColorStyle

    @Parameter(title: "排版", default: .standard)
    var density: CourseDensity
}

// MARK: - 数据

/// 某一时刻小组件要展示的那一天
struct CourseDayState {
    enum Content {
        /// 没有课表；校历显示两学期之间时为放假中
        case noSchedule(onVacation: Bool)
        case day(classes: [ScheduledClass], isTomorrow: Bool)
    }

    let displayDay: Date
    let status: TermStatus?
    let content: Content

    var isTomorrow: Bool {
        if case .day(_, true) = content { return true }
        return false
    }

    var classes: [ScheduledClass] {
        if case .day(let classes, _) = content { return classes }
        return []
    }

    /// 今天没有剩余的课、且明天在学期内时改显示明天（同主页「明天第一节」的时机）
    static func make(
        at now: Date, schedule: ScheduleContext?, calendar: WidgetAcademicCalendar?, showsTomorrow: Bool
    ) -> CourseDayState {
        guard let schedule else {
            return CourseDayState(
                displayDay: now, status: nil,
                content: .noSchedule(onVacation: calendar?.isBetweenSemesters(on: now) ?? false)
            )
        }
        let today = schedule.classes(on: now)
        let tomorrowDay = schoolDay(now, offset: 1)
        if showsTomorrow,
           !today.contains(where: { $0.phase(at: now) != .finished }),
           case .inTerm = schedule.termStatus(on: tomorrowDay, calendar: nil) {
            return CourseDayState(
                displayDay: tomorrowDay,
                status: schedule.termStatus(on: tomorrowDay, calendar: calendar),
                content: .day(classes: schedule.classes(on: tomorrowDay), isTomorrow: true)
            )
        }
        return CourseDayState(
            displayDay: now,
            status: schedule.termStatus(on: now, calendar: calendar),
            content: .day(classes: today, isTomorrow: false)
        )
    }

    /// 添加小组件时的示例（不读真实数据）
    static func sample(at now: Date) -> CourseDayState {
        func course(_ name: LocalizedStringResource, _ location: LocalizedStringResource, _ section: Int, _ color: Int) -> WidgetCourse {
            WidgetCourse(
                name: String(localized: name), teacher: "", location: String(localized: location),
                startWeek: 1, endWeek: 20, dayOfWeek: schoolWeekday(now),
                startSection: section, endSection: section + 1, colorValue: color, weekType: 0
            )
        }
        let first = ScheduledClass(
            course: course("高等数学", "一教A101", 1, 0xFF4F8EF7), day: now,
            interval: DateInterval(start: now.addingTimeInterval(-20 * 60), duration: 95 * 60)
        )
        let second = ScheduledClass(
            course: course("大学物理", "二教B202", 3, 0xFF3FB27F), day: now,
            interval: DateInterval(start: now.addingTimeInterval(95 * 60), duration: 95 * 60)
        )
        return CourseDayState(
            displayDay: now, status: .inTerm(week: 7, totalWeeks: 20),
            content: .day(classes: [first, second], isTomorrow: false)
        )
    }
}

struct CourseEntry: TimelineEntry {
    let date: Date
    let state: CourseDayState
    let configuration: CourseWidgetIntent

    /// 展示的课在此刻的状态（明天的课一律未开始）
    func phase(of item: ScheduledClass) -> ScheduledClass.Phase {
        state.isTomorrow ? .upcoming : item.phase(at: date)
    }

    /// 接下来要上的课（正在上的或下一节）
    var focus: ScheduledClass? {
        state.classes.first { phase(of: $0) != .finished }
    }
}

struct CourseProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CourseEntry {
        CourseEntry(date: Date(), state: .sample(at: Date()), configuration: CourseWidgetIntent())
    }

    func snapshot(for configuration: CourseWidgetIntent, in context: Context) async -> CourseEntry {
        let now = Date()
        let schedule = WidgetDatabase.open().flatMap(ScheduleContext.load)
        // 小组件库里预览时没有课表就展示示例，实际放到桌面后按真实数据显示空态
        if schedule == nil, context.isPreview {
            return CourseEntry(date: now, state: .sample(at: now), configuration: configuration)
        }
        let state = CourseDayState.make(
            at: now, schedule: schedule, calendar: WidgetAcademicCalendar.load(),
            showsTomorrow: configuration.showsTomorrow
        )
        return CourseEntry(date: now, state: state, configuration: configuration)
    }

    /// 时间线预先排好今天每节课的上课/下课时刻与零点，到点即切换「正在上课 / 下一节 / 明天」，
    /// 不依赖系统刷新预算；零点后重新生成
    func timeline(for configuration: CourseWidgetIntent, in context: Context) async -> Timeline<CourseEntry> {
        let now = Date()
        let schedule = WidgetDatabase.open().flatMap(ScheduleContext.load)
        let calendar = WidgetAcademicCalendar.load()
        let midnight = nextSchoolMidnight(after: now)
        var dates = [now]
        if let schedule {
            dates += Set(schedule.transitions(on: now)).filter { $0 > now && $0 < midnight }.sorted()
        }
        dates.append(midnight)
        let entries = dates.map { date in
            CourseEntry(
                date: date,
                state: .make(at: date, schedule: schedule, calendar: calendar, showsTomorrow: configuration.showsTomorrow),
                configuration: configuration
            )
        }
        return Timeline(entries: entries, policy: .atEnd)
    }
}

// MARK: - 视图

struct CourseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CourseEntry

    var body: some View {
        switch family {
            case .accessoryRectangular:
                CourseRectangularView(entry: entry)
            case .accessoryInline:
                CourseInlineView(entry: entry)
            case .accessoryCircular:
                CourseCircularView(entry: entry)
            default:
                CourseSystemView(entry: entry, family: family)
        }
    }
}

/// 页眉文字：「10月18日 周日 第7周」，明天模式插入「明天」；short 为小尺寸的「周日 · 第7周 / 明天 · 第8周」
private struct CourseHeaderText: View {
    let state: CourseDayState
    var short = false

    var body: some View {
        let term = state.status.map(WidgetText.term) ?? Text(verbatim: "")
        if short {
            let day = state.isTomorrow
                ? Text("明天").foregroundStyle(.orange)
                : Text(verbatim: schoolFormat(state.displayDay, template: "EEE"))
            Text("\(day) · \(term)")
        } else {
            let date = schoolFormat(state.displayDay, template: "MdEEE")
            if state.isTomorrow {
                Text("\(Text(verbatim: date)) \(Text("明天").foregroundStyle(.orange)) \(term)")
            } else {
                Text("\(Text(verbatim: date)) \(term)")
            }
        }
    }
}

/// 桌面小组件。小/中尺寸是主页课程卡的「此刻 + 之后」：接下来那节课占主位，其余每节一行；
/// 大尺寸列出全天（已上完的淡显）。2026-10-18 用户反馈旧版小尺寸「太拥挤，字都快到边框外面去了」：
/// 页眉 + 两张三行卡片 + 「还有 N 节课」约需 150pt，小尺寸边距内只有约 126pt，溢出后被居中挤出边距
struct CourseSystemView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: CourseEntry
    let family: WidgetFamily

    var body: some View {
        switch family {
            case .systemSmall, .systemMedium:
                CourseFocusLayout(entry: entry, family: family, style: style)
            default:
                largeList
        }
    }

    private var style: CourseStyle {
        CourseStyle(
            usesCourseColors: entry.configuration.colorStyle == .colorful && renderingMode == .fullColor,
            isFullColor: renderingMode == .fullColor,
            showsLocation: entry.configuration.density == .standard
        )
    }

    private var isCompactDensity: Bool { entry.configuration.density == .compact }

    private var largeList: some View {
        VStack(alignment: .leading, spacing: isCompactDensity ? 8 : 12) {
            HStack {
                Text("不高山下")
                    .font(.headline)
                Spacer()
                CourseHeaderText(state: entry.state)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.bottom, 2)
            // 大尺寸保留已上完的课（淡显）
            let classes = entry.state.classes
            if classes.isEmpty {
                CourseEmptyState(entry: entry)
            } else {
                let shown = Array(classes.prefix(isCompactDensity ? 7 : 6))
                VStack(alignment: .leading, spacing: isCompactDensity ? 6 : 10) {
                    ForEach(shown, id: \.self) { item in
                        CourseCard(
                            item: item,
                            phase: entry.phase(of: item),
                            isTomorrow: entry.state.isTomorrow,
                            compact: isCompactDensity,
                            style: style
                        )
                    }
                }
                if classes.count > shown.count {
                    Text("还有 \(classes.count - shown.count) 节课")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(2)
    }
}

/// 课程卡片的配色与密度（来自小组件配置与系统渲染模式）
struct CourseStyle {
    let usesCourseColors: Bool
    let isFullColor: Bool
    let showsLocation: Bool

    func color(of item: ScheduledClass, isTomorrow: Bool) -> Color {
        guard usesCourseColors else { return .primary.opacity(0.72) }
        let argb = UInt32(truncatingIfNeeded: item.course.colorValue)
        if argb == 0 || (argb >> 24) == 0 {
            return isTomorrow ? .orange : .blue
        }
        return Color(argb: item.course.colorValue)
    }
}

/// 小/中尺寸：页眉 → 接下来那节课（课名两行、时间、地点，上课中带进度条）→「之后」。
/// 小尺寸「之后」只写下一节一行；中尺寸右栏列出最多 3 节（每节一行）
private struct CourseFocusLayout: View {
    let entry: CourseEntry
    let family: WidgetFamily
    let style: CourseStyle

    var body: some View {
        let remaining = entry.state.classes.filter { entry.phase(of: $0) != .finished }
        VStack(alignment: .leading, spacing: 6) {
            CourseHeaderText(state: entry.state, short: family == .systemSmall)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let focus = remaining.first {
                let later = Array(remaining.dropFirst())
                if family == .systemSmall {
                    CourseFocusBlock(entry: entry, item: focus, style: style)
                    Spacer(minLength: 0)
                    smallFooter(later)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        CourseFocusBlock(entry: entry, item: focus, style: style)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                        laterColumn(later)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                CourseEmptyState(entry: entry)
            }
        }
    }

    /// 「之后 16:45 脚本语言程序设计」；没有下一节时注明
    @ViewBuilder
    private func smallFooter(_ later: [ScheduledClass]) -> some View {
        Group {
            if let next = later.first {
                Text("之后 \(Text(verbatim: next.startTimeText).monospacedDigit()) \(Text(verbatim: next.course.displayName).foregroundStyle(Color.primary))")
            } else if entry.state.isTomorrow {
                Text("明天只有这一节")
            } else {
                Text("今天最后一节")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func laterColumn(_ later: [ScheduledClass]) -> some View {
        let shown = later.prefix(3)
        return VStack(alignment: .leading, spacing: 5) {
            Text("之后")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            if later.isEmpty {
                Group {
                    if entry.state.isTomorrow {
                        Text("明天只有这一节")
                    } else {
                        Text("今天之后没有课了")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            ForEach(Array(shown), id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: item.startTimeText)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(style.color(of: item, isTomorrow: entry.state.isTomorrow))
                        .frame(width: 3, height: 10)
                        .widgetAccentable()
                    Text(verbatim: item.course.displayName)
                        .font(.caption)
                }
                .lineLimit(1)
            }
            if later.count > shown.count {
                Text("还有 \(later.count - shown.count) 节课")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 接下来那节课：课程色竖条 + 课名（两行）+ 时间 + 地点；上课中时间用课程色、下方细进度条
private struct CourseFocusBlock: View {
    let entry: CourseEntry
    let item: ScheduledClass
    let style: CourseStyle

    var body: some View {
        let phase = entry.phase(of: item)
        let color = style.color(of: item, isTomorrow: entry.state.isTomorrow)
        let location = style.showsLocation ? item.course.trimmedLocation : ""
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: item.course.displayName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .padding(.bottom, 1)
            Text(verbatim: item.timeText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(phase == .ongoing ? color : Color.secondary)
            if !location.isEmpty {
                Text(verbatim: location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if phase == .ongoing, let interval = item.interval {
                ProgressView(timerInterval: interval.start...interval.end, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(color)
                .widgetAccentable()
                .padding(.top, 3)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 9)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 3)
                .widgetAccentable()
        }
    }
}

/// 大尺寸的一节课：左侧课程色竖条 + 课名 + 时间/地点；正在上的课名加粗、时间用课程色
struct CourseCard: View {
    let item: ScheduledClass
    let phase: ScheduledClass.Phase
    let isTomorrow: Bool
    let compact: Bool
    let style: CourseStyle

    var body: some View {
        let accent = style.color(of: item, isTomorrow: isTomorrow)
        let location = style.showsLocation ? item.course.trimmedLocation : ""
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Text(verbatim: item.course.displayName)
                .font(compact ? .footnote : .subheadline)
                .fontWeight(phase == .ongoing ? .bold : .medium)
                .lineLimit(compact ? 1 : 2)
            Text(verbatim: location.isEmpty ? item.timeText : "\(item.timeText) · \(location)")
                .font(compact ? .caption2 : .caption)
                .foregroundStyle(phase == .ongoing ? accent : Color.secondary)
                .lineLimit(compact ? 1 : 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 竖条宽 3 + 间距 6（紧凑）/ 宽 4 + 间距 8（标准），叠在留白里与文字区等高
        .padding(.leading, compact ? 9 : 12)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: compact ? 3 : 4)
                .widgetAccentable()
        }
        .opacity(phase == .finished ? (style.isFullColor ? 0.45 : 0.6) : 1)
    }
}

private struct CourseEmptyState: View {
    let entry: CourseEntry

    var body: some View {
        switch entry.state.content {
            case .noSchedule(true):
                WidgetEmptyState(symbol: "sun.max", title: Text("放假中"), subtitle: Text("享受假期～"))
            case .noSchedule(false):
                WidgetEmptyState(symbol: "calendar.badge.plus", title: Text("暂无课表"), subtitle: Text("打开 App 导入课表"))
            case .day(let classes, let isTomorrow):
                switch entry.state.status {
                    case .beforeTerm(let days):
                        WidgetEmptyState(symbol: "calendar", title: Text("未开学"), subtitle: Text("还有 \(days) 天开学"))
                    case .afterTerm:
                        WidgetEmptyState(symbol: "sun.max", title: Text("放假中"), subtitle: Text("享受假期～"))
                    default:
                        if !classes.isEmpty {
                            WidgetEmptyState(symbol: "checkmark.circle", title: Text("今天的课都上完啦"), subtitle: Text("好好休息吧"))
                        } else if isTomorrow {
                            WidgetEmptyState(symbol: "cup.and.saucer", title: Text("明天没有课"))
                        } else {
                            WidgetEmptyState(symbol: "cup.and.saucer", title: Text("今天没有课"))
                        }
                }
        }
    }
}

// MARK: - 锁屏

/// 锁屏矩形：接下来那节课的课名、时间地点，第三行是状态（正在上课还剩多久 / 多久后上课 / 明天）
struct CourseRectangularView: View {
    let entry: CourseEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let item = entry.focus {
                HStack(spacing: 4) {
                    Image(systemName: "book.closed.fill")
                        .font(.caption2)
                    Text(verbatim: item.course.displayName)
                        .font(.headline)
                }
                .widgetAccentable()
                Text(verbatim: detail(item))
                    .font(.caption)
                status(item)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                    emptyTitle
                        .font(.headline)
                }
                .widgetAccentable()
                emptySubtitle
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ item: ScheduledClass) -> String {
        let location = item.course.trimmedLocation
        return location.isEmpty ? item.timeText : "\(item.timeText) · \(location)"
    }

    @ViewBuilder
    private func status(_ item: ScheduledClass) -> some View {
        if entry.state.isTomorrow {
            Text("明天 · 共 \(entry.state.classes.count) 节课")
        } else if let interval = item.interval {
            if entry.phase(of: item) == .ongoing {
                Text("正在上课 · 还剩 \(Text(interval.end, style: .relative))")
            } else {
                Text("\(Text(interval.start, style: .relative))后上课")
            }
        } else {
            Text("今天还有 \(remainingCount) 节课")
        }
    }

    private var remainingCount: Int {
        entry.state.classes.filter { entry.phase(of: $0) != .finished }.count
    }

    private var emptyTitle: Text {
        switch entry.state.content {
            case .noSchedule(true): return Text("放假中")
            case .noSchedule(false): return Text("暂无课表")
            case .day(let classes, let isTomorrow):
                if case .beforeTerm = entry.state.status { return Text("未开学") }
                if case .afterTerm = entry.state.status { return Text("放假中") }
                if isTomorrow { return Text("明天没有课") }
                return classes.isEmpty ? Text("今天没有课") : Text("今天的课上完啦")
        }
    }

    private var emptySubtitle: Text {
        switch entry.state.content {
            case .noSchedule(true): return Text("享受假期～")
            case .noSchedule(false): return Text("打开 App 导入课表")
            case .day:
                if case .beforeTerm(let days) = entry.state.status { return Text("还有 \(days) 天开学") }
                if case .afterTerm = entry.state.status { return Text("享受假期～") }
                return Text("好好休息吧")
        }
    }
}

/// 锁屏单行（时钟上方）：「10:15 高等数学 · 一教A101」
struct CourseInlineView: View {
    let entry: CourseEntry

    var body: some View {
        if let item = entry.focus {
            let location = item.course.trimmedLocation
            let place = location.isEmpty ? "" : " · \(location)"
            if entry.state.isTomorrow {
                Label {
                    Text("明天 \(item.startTimeText) \(item.course.displayName)\(place)")
                } icon: {
                    Image(systemName: "book.closed")
                }
            } else if entry.phase(of: item) == .ongoing {
                Label {
                    Text(verbatim: "\(item.course.displayName)\(place)")
                } icon: {
                    Image(systemName: "book.closed.fill")
                }
            } else {
                Label {
                    Text(verbatim: "\(item.startTimeText) \(item.course.displayName)\(place)")
                } icon: {
                    Image(systemName: "book.closed")
                }
            }
        } else {
            Label {
                switch entry.state.content {
                    case .noSchedule(true): Text("放假中")
                    case .noSchedule(false): Text("暂无课表")
                    case .day(let classes, let isTomorrow):
                        if case .afterTerm = entry.state.status {
                            Text("放假中")
                        } else if case .beforeTerm(let days) = entry.state.status {
                            Text("还有 \(days) 天开学")
                        } else if isTomorrow {
                            Text("明天没有课")
                        } else if classes.isEmpty {
                            Text("今天没有课")
                        } else {
                            Text("今天的课上完啦")
                        }
                }
            } icon: {
                Image(systemName: "book.closed")
            }
        }
    }
}

/// 锁屏圆形：上课中为进度环（中间是下课时刻），未开始显示上课时刻
struct CourseCircularView: View {
    let entry: CourseEntry

    var body: some View {
        if let item = entry.focus, let interval = item.interval {
            if entry.phase(of: item) == .ongoing {
                ProgressView(timerInterval: interval.start...interval.end, countsDown: false) {
                    Text(verbatim: item.course.displayName)
                } currentValueLabel: {
                    VStack(spacing: 0) {
                        Image(systemName: "book.closed.fill")
                            .font(.system(size: 10))
                        Text(verbatim: schoolFormat(interval.end, pattern: "HH:mm"))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .progressViewStyle(.circular)
                .widgetAccentable()
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Group {
                            if entry.state.isTomorrow {
                                Text("明天")
                            } else {
                                Text("下一节")
                            }
                        }
                        .font(.system(size: 10, weight: .medium))
                        .widgetAccentable()
                        Text(verbatim: item.startTimeText)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.7)
                    }
                    .padding(4)
                }
            }
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: entry.focus == nil ? "checkmark" : "book.closed.fill")
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
        }
    }
}

struct CourseWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKind.course, intent: CourseWidgetIntent.self, provider: CourseProvider()) { entry in
            CourseWidgetView(entry: entry)
                .widgetChrome(opening: "course")
        }
        .configurationDisplayName("今日课程")
        .description("今天接下来的课程，课上完后可显示明天的课。")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryRectangular, .accessoryInline, .accessoryCircular,
        ])
    }
}
