import SwiftUI
import WidgetKit

// MARK: - 数据

/// 本周课表网格的一列（一天）
struct WeekDayColumn: Hashable {
    /// 1=周一 … 7=周日
    let dayOfWeek: Int
    let date: Date
    let classes: [ScheduledClass]
}

struct WeekScheduleEntry: TimelineEntry {
    enum Content {
        case noSchedule
        /// 学期已结束（无本周可显示）
        case afterTerm(daysUntilNextTerm: Int?)
        /// week：显示的教学周；daysUntilStart：未开学时距开学天数（显示第 1 周预览）
        case week(week: Int, totalWeeks: Int, daysUntilStart: Int?, columns: [WeekDayColumn], rows: Int, morningSections: Int, afternoonSections: Int)
    }

    let date: Date
    let content: Content

    static func make(at now: Date, schedule: ScheduleContext?, calendar: WidgetAcademicCalendar?) -> WeekScheduleEntry {
        guard let schedule else { return WeekScheduleEntry(date: now, content: .noSchedule) }
        let week: Int
        var daysUntilStart: Int?
        switch schedule.termStatus(on: now, calendar: calendar) {
            case .inTerm(let current, _):
                week = current
            case .beforeTerm(let days):
                week = 1
                daysUntilStart = days
            case .afterTerm(let days):
                return WeekScheduleEntry(date: now, content: .afterTerm(daysUntilNextTerm: days))
        }
        let start = schedule.schedule.startDate
        let allDays = (1...7).map { day in
            WeekDayColumn(
                dayOfWeek: day,
                date: dateForCourseDay(week: week, dayOfWeek: day, semesterStartDate: start),
                classes: schedule.classes(on: dateForCourseDay(week: week, dayOfWeek: day, semesterStartDate: start))
            )
        }
        // 周末有课才显示周末两列，此时周日在首列（同课表页：教务周以周日为首日）
        let hasWeekendClasses = allDays.contains { $0.dayOfWeek >= 6 && !$0.classes.isEmpty }
        let columns = hasWeekendClasses
            ? [allDays[6]] + allDays[0..<6]
            : Array(allDays[0..<5])
        // 行数：至少到下午最后一节；本周有晚课再展开到最后一节晚课，没有晚课时每行更高、字更好排
        let sections = schedule.schedule
        let lastUsed = columns.flatMap(\.classes).map(\.course.endSection).max() ?? 0
        let daytime = sections.morningSections + sections.afternoonSections
        var rows = max(lastUsed, daytime)
        if !sections.timeSlots.isEmpty {
            rows = min(rows, max(sections.timeSlots.count, lastUsed))
        }
        return WeekScheduleEntry(
            date: now,
            content: .week(
                week: week, totalWeeks: sections.totalWeeks, daysUntilStart: daysUntilStart,
                columns: columns, rows: max(rows, 1),
                morningSections: sections.morningSections, afternoonSections: sections.afternoonSections
            )
        )
    }

    static func sample(at now: Date) -> WeekScheduleEntry {
        func item(_ name: LocalizedStringResource, _ day: Int, _ start: Int, _ length: Int, _ color: Int) -> ScheduledClass {
            ScheduledClass(
                course: WidgetCourse(
                    name: String(localized: name), teacher: "", location: "",
                    startWeek: 1, endWeek: 20, dayOfWeek: day, startSection: start, endSection: start + length - 1,
                    colorValue: color, weekType: 0
                ),
                day: now, interval: nil
            )
        }
        let monday = schoolDay(now, offset: 1 - schoolWeekday(now))
        let plan: [[ScheduledClass]] = [
            [item("高等数学", 1, 1, 2, 0xFF4F8EF7), item("大学英语", 1, 5, 2, 0xFFE8803A)],
            [item("大学物理", 2, 3, 2, 0xFF3FB27F), item("程序设计", 2, 6, 3, 0xFF9B6BE0)],
            [item("高等数学", 3, 1, 2, 0xFF4F8EF7), item("体育", 3, 5, 2, 0xFFE05B7A)],
            [item("线性代数", 4, 3, 2, 0xFF2EA8B8), item("大学物理", 4, 6, 2, 0xFF3FB27F)],
            [item("大学英语", 5, 1, 2, 0xFFE8803A)],
        ]
        let columns = plan.enumerated().map { index, classes in
            WeekDayColumn(dayOfWeek: index + 1, date: schoolDay(monday, offset: index), classes: classes)
        }
        return WeekScheduleEntry(
            date: now,
            content: .week(
                week: 7, totalWeeks: 20, daysUntilStart: nil, columns: columns, rows: 9,
                morningSections: 4, afternoonSections: 5
            )
        )
    }
}

struct WeekScheduleProvider: TimelineProvider {
    func placeholder(in context: Context) -> WeekScheduleEntry {
        .sample(at: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (WeekScheduleEntry) -> Void) {
        let now = Date()
        let schedule = WidgetDatabase.open().flatMap(ScheduleContext.load)
        if schedule == nil, context.isPreview {
            completion(.sample(at: now))
            return
        }
        completion(.make(at: now, schedule: schedule, calendar: WidgetAcademicCalendar.load()))
    }

    /// 今天每节课的上课/下课时刻切换「正在上」高亮与已上完淡显，零点换到新的一天
    func getTimeline(in context: Context, completion: @escaping (Timeline<WeekScheduleEntry>) -> Void) {
        let now = Date()
        let schedule = WidgetDatabase.open().flatMap(ScheduleContext.load)
        let calendar = WidgetAcademicCalendar.load()
        let midnight = nextSchoolMidnight(after: now)
        var dates = [now]
        if let schedule {
            dates += Set(schedule.transitions(on: now)).filter { $0 > now && $0 < midnight }.sorted()
        }
        dates.append(midnight)
        let entries = dates.map { WeekScheduleEntry.make(at: $0, schedule: schedule, calendar: calendar) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - 视图

struct WeekScheduleView: View {
    let entry: WeekScheduleEntry

    var body: some View {
        switch entry.content {
            case .noSchedule:
                WidgetEmptyState(symbol: "calendar.badge.plus", title: Text("暂无课表"), subtitle: Text("打开 App 导入课表"))
            case .afterTerm(let days):
                if let days {
                    WidgetEmptyState(symbol: "sun.max", title: Text("放假中"), subtitle: Text("还有 \(days) 天开学"))
                } else {
                    WidgetEmptyState(symbol: "sun.max", title: Text("本学期已结束"), subtitle: Text("享受假期～"))
                }
            case .week(let week, let totalWeeks, let daysUntilStart, let columns, let rows, let morning, let afternoon):
                VStack(alignment: .leading, spacing: 6) {
                    header(week: week, totalWeeks: totalWeeks, daysUntilStart: daysUntilStart, columns: columns)
                    WeekGrid(
                        now: entry.date, columns: columns, rows: rows,
                        boundaries: [morning, morning + afternoon].filter { $0 > 0 && $0 < rows }
                    )
                }
        }
    }

    private func header(week: Int, totalWeeks: Int, daysUntilStart: Int?, columns: [WeekDayColumn]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("第\(week)周")
                .font(.headline)
            if let daysUntilStart {
                Text("还有 \(daysUntilStart) 天开学")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text("共 \(totalWeeks) 周")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let first = columns.first, let last = columns.last {
                Text(verbatim: "\(schoolFormat(first.date, template: "Md")) – \(schoolFormat(last.date, template: "Md"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }
}

/// 周网格：表头（星期 + 日期，今天高亮）+ 节次列 + 课程块。过去的天与今天已上完的课淡显，正在上的课描边
private struct WeekGrid: View {
    let now: Date
    let columns: [WeekDayColumn]
    let rows: Int
    /// 上午/下午结束的节次：画一条分隔线
    let boundaries: [Int]

    private let gutterWidth: CGFloat = 13
    private let columnSpacing: CGFloat = 3

    var body: some View {
        let accent = WidgetTheme.accent
        VStack(spacing: 4) {
            HStack(spacing: columnSpacing) {
                Color.clear.frame(width: gutterWidth, height: 0)
                ForEach(columns, id: \.self) { column in
                    dayHeader(column, accent: accent)
                }
            }
            GeometryReader { proxy in
                let rowHeight = proxy.size.height / CGFloat(rows)
                HStack(alignment: .top, spacing: columnSpacing) {
                    gutter(rowHeight: rowHeight)
                    ForEach(columns, id: \.self) { column in
                        dayColumn(column, rowHeight: rowHeight)
                    }
                }
                .background(alignment: .topLeading) {
                    ForEach(boundaries, id: \.self) { section in
                        Rectangle()
                            .fill(Color.secondary.opacity(0.25))
                            .frame(height: 0.5)
                            .offset(y: CGFloat(section) * rowHeight)
                    }
                }
            }
        }
    }

    private func dayHeader(_ column: WeekDayColumn, accent: Color) -> some View {
        let isToday = schoolDays(from: now, to: column.date) == 0
        return VStack(spacing: 0) {
            weekdayName(column.dayOfWeek)
                .font(.system(size: 10, weight: isToday ? .bold : .regular))
            Text(verbatim: schoolFormat(column.date, pattern: "d"))
                .font(.system(size: 12, weight: isToday ? .bold : .medium, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(isToday ? Color.white : Color.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .background {
            if isToday {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(accent)
                    .widgetAccentable()
            }
        }
    }

    private func weekdayName(_ day: Int) -> Text {
        switch day {
            case 1: return Text("一")
            case 2: return Text("二")
            case 3: return Text("三")
            case 4: return Text("四")
            case 5: return Text("五")
            case 6: return Text("六")
            default: return Text("日")
        }
    }

    private func gutter(rowHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(1...rows, id: \.self) { section in
                Text(verbatim: "\(section)")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                    .frame(width: gutterWidth, height: rowHeight, alignment: .top)
            }
        }
    }

    private func dayColumn(_ column: WeekDayColumn, rowHeight: CGFloat) -> some View {
        let isPastDay = schoolDays(from: column.date, to: now) > 0
        return ZStack(alignment: .top) {
            Color.clear
            ForEach(column.classes, id: \.self) { item in
                let start = max(item.course.startSection, 1)
                let end = min(max(item.course.endSection, start), rows)
                if start <= rows {
                    let phase = item.phase(at: now)
                    WeekCourseBlock(item: item, phase: phase)
                        .frame(height: CGFloat(end - start + 1) * rowHeight - 2)
                        .offset(y: CGFloat(start - 1) * rowHeight + 1)
                        .opacity(isPastDay || phase == .finished ? 0.45 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WeekCourseBlock: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let item: ScheduledClass
    let phase: ScheduledClass.Phase

    var body: some View {
        let color = courseColor
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: item.course.displayName)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(4)
                .minimumScaleFactor(0.8)
            let location = item.course.trimmedLocation
            if !location.isEmpty {
                Text(verbatim: location)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color.opacity(renderingMode == .fullColor ? 0.24 : 0.18), in: .rect(cornerRadius: 5, style: .continuous))
        .overlay {
            if phase == .ongoing {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(color, lineWidth: 1.5)
                    .widgetAccentable()
            }
        }
        .clipped()
    }

    private var courseColor: Color {
        let argb = UInt32(truncatingIfNeeded: item.course.colorValue)
        guard renderingMode == .fullColor, argb != 0, (argb >> 24) != 0 else { return .primary }
        return Color(argb: item.course.colorValue)
    }
}

struct WeekScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.weekSchedule, provider: WeekScheduleProvider()) { entry in
            WeekScheduleView(entry: entry)
                .widgetChrome(opening: "course")
        }
        .configurationDisplayName("本周课表")
        .description("一周的课程网格，今天高亮、正在上的课描边。")
        .supportedFamilies([.systemLarge, .systemExtraLarge])
    }
}
