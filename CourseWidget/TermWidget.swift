import SwiftUI
import WidgetKit

// MARK: - 数据

struct TermEntry: TimelineEntry {
    let date: Date
    /// nil = 既没有课表也没有校历（App 尚未启动过）
    let status: TermStatus?
    let semesterName: String
    /// 学期进度 0…1（学期内才有）
    let progress: Double?
    let events: [WidgetCalendarEvent]

    /// 有课表按课表算周次（同主页）；没有课表按校历推算当前/下一学期
    static func make(at now: Date, schedule: ScheduleContext?, calendar: WidgetAcademicCalendar?) -> TermEntry {
        let events = calendar?.upcomingEvents(on: now, limit: 3) ?? []
        if let schedule {
            let status = schedule.termStatus(on: now, calendar: calendar)
            return TermEntry(
                date: now, status: status,
                semesterName: schedule.schedule.name.isEmpty
                    ? (calendar?.currentSemester(on: now)?.name ?? "")
                    : schedule.schedule.name,
                progress: progress(status: status, start: schedule.schedule.startDate, now: now),
                events: events
            )
        }
        guard let calendar else {
            return TermEntry(date: now, status: nil, semesterName: "", progress: nil, events: [])
        }
        if let semester = calendar.currentSemester(on: now), let week = semester.week(on: now) {
            let status = TermStatus.inTerm(week: week, totalWeeks: semester.totalWeeks)
            return TermEntry(
                date: now, status: status, semesterName: semester.name,
                progress: progress(status: status, start: semester.startDate, now: now), events: events
            )
        }
        let next = calendar.nextSemester(after: now)
        let days = next.map { max(1, schoolDays(from: now, to: $0.startDate)) }
        let status: TermStatus = calendar.isBetweenSemesters(on: now)
            ? .afterTerm(daysUntilNextTerm: days)
            : .beforeTerm(daysUntilStart: days ?? 1)
        return TermEntry(date: now, status: status, semesterName: next?.name ?? "", progress: nil, events: events)
    }

    /// 已过天数 / 学期总天数（开学日到末周周六）
    private static func progress(status: TermStatus, start: Date, now: Date) -> Double? {
        guard case .inTerm(_, let totalWeeks) = status,
              let end = computeSemesterEndDate(semesterStartDate: start, totalWeeks: totalWeeks)
        else { return nil }
        let total = Double(schoolDays(from: start, to: end) + 1)
        let elapsed = Double(schoolDays(from: start, to: now) + 1)
        return min(max(elapsed / total, 0), 1)
    }

    static func sample(at now: Date) -> TermEntry {
        TermEntry(
            date: now, status: .inTerm(week: 7, totalWeeks: 20), semesterName: String(localized: "2026-2027学年秋季学期"),
            progress: 0.32, events: []
        )
    }
}

struct TermProvider: TimelineProvider {
    func placeholder(in context: Context) -> TermEntry {
        .sample(at: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (TermEntry) -> Void) {
        let now = Date()
        let entry = TermEntry.make(
            at: now, schedule: WidgetDatabase.open().flatMap(ScheduleContext.load), calendar: WidgetAcademicCalendar.load()
        )
        completion(context.isPreview && entry.status == nil ? .sample(at: now) : entry)
    }

    /// 周次与倒计时按北京日变化：今天一条、之后每个零点一条
    func getTimeline(in context: Context, completion: @escaping (Timeline<TermEntry>) -> Void) {
        let now = Date()
        let schedule = WidgetDatabase.open().flatMap(ScheduleContext.load)
        let calendar = WidgetAcademicCalendar.load()
        var dates = [now]
        var midnight = nextSchoolMidnight(after: now)
        for _ in 0..<3 {
            dates.append(midnight)
            midnight = schoolDay(midnight, offset: 1)
        }
        let entries = dates.map { TermEntry.make(at: $0, schedule: schedule, calendar: calendar) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - 视图

/// 学期名缩写：「2026-2027学年秋季学期」→「2026-2027 秋」，认不出季节时原样
private func shortSemesterName(_ name: String) -> String {
    guard let year = name.firstMatch(of: #/\d{4}-\d{4}/#)?.output else { return name }
    if name.contains("秋") { return String(localized: "\(String(year)) 秋") }
    if name.contains("春") { return String(localized: "\(String(year)) 春") }
    if name.contains("夏") { return String(localized: "\(String(year)) 夏") }
    return name
}

struct TermWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TermEntry

    var body: some View {
        switch family {
            case .accessoryCircular:
                TermCircularView(entry: entry)
            case .accessoryRectangular:
                TermRectangularView(entry: entry)
            case .accessoryInline:
                TermInlineView(entry: entry)
            default:
                if entry.status == nil {
                    WidgetEmptyState(symbol: "calendar", title: Text("暂无校历"), subtitle: Text("打开 App 同步校历"))
                } else if family == .systemSmall {
                    TermSummaryView(entry: entry, showsNextEvent: true)
                } else {
                    HStack(spacing: 14) {
                        TermSummaryView(entry: entry, showsNextEvent: entry.events.isEmpty)
                            .frame(maxWidth: .infinity)
                        if !entry.events.isEmpty {
                            TermEventList(events: entry.events, now: entry.date)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
        }
    }
}

/// 学期名 → 大号周次（或假期/开学倒计时）→ 学期进度条 → 最近一条校历事件
private struct TermSummaryView: View {
    let entry: TermEntry
    let showsNextEvent: Bool

    var body: some View {
        let accent = WidgetTheme.accent
        VStack(alignment: .leading, spacing: 4) {
            WidgetTitleRow(symbol: "calendar", title: Text(verbatim: shortSemesterName(entry.semesterName)), tint: accent)
            Spacer(minLength: 0)
            headline(accent: accent)
            if let progress = entry.progress {
                ProgressView(value: progress)
                    .tint(accent)
                    .widgetAccentable()
                Text("学期已过 \(Int((progress * 100).rounded()))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if showsNextEvent, let event = entry.events.first {
                HStack(spacing: 5) {
                    Circle()
                        .fill(WidgetTheme.tint(forEventTag: event.tag))
                        .frame(width: 6, height: 6)
                    Text(verbatim: event.label)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 2)
                    WidgetText.eventTiming(event, now: entry.date)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.caption2)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func headline(accent: Color) -> some View {
        switch entry.status {
            case .inTerm(let week, let totalWeeks):
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    // 一整句插值（键「第%@周」），英文语序是「Week 7」
                    let number = Text(verbatim: " \(week) ")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(accent)
                    Text("第\(number)周")
                        .font(.headline)
                        .widgetAccentable()
                    Text(verbatim: "/ \(totalWeeks)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            case .beforeTerm(let days):
                countdown(days: days, label: Text("天后开学"), title: Text("未开学"), accent: accent)
            case .afterTerm(let days):
                if let days {
                    countdown(days: days, label: Text("天后开学"), title: Text("放假中"), accent: accent)
                } else {
                    Text("放假中")
                        .font(.title.weight(.bold))
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
            case nil:
                EmptyView()
        }
    }

    private func countdown(days: Int, label: Text, title: Text, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: "\(days)")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                label
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}

/// 最近三条校历事件：日期块按事件类型着色（同校历页）+ 名称 + 时间说明
private struct TermEventList: View {
    let events: [WidgetCalendarEvent]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(events, id: \.self) { event in
                HStack(spacing: 8) {
                    WidgetDateBadge(date: event.start, tint: WidgetTheme.tint(forEventTag: event.tag), size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: event.label)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        WidgetText.eventTiming(event, now: now)
                        .font(.caption2)
                        .foregroundStyle(event.isActive(on: now) ? WidgetTheme.accent : Color.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - 锁屏

private struct TermCircularView: View {
    let entry: TermEntry

    var body: some View {
        switch entry.status {
            case .inTerm(let week, let totalWeeks):
                Gauge(value: Double(week), in: 0...Double(max(totalWeeks, 1))) {
                    Text("周")
                } currentValueLabel: {
                    Text(verbatim: "\(week)")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
            case .beforeTerm(let days), .afterTerm(.some(let days)):
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: -1) {
                        Text(verbatim: "\(days)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.6)
                        Text("天开学")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .padding(4)
                    .widgetAccentable()
                }
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "sun.max")
                        .font(.title3.weight(.semibold))
                        .widgetAccentable()
                }
        }
    }
}

private struct TermRectangularView: View {
    let entry: TermEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "calendar")
                    .font(.caption2)
                    .widgetAccentable()
                if let status = entry.status {
                    statusTitle(status)
                        .font(.headline)
                        .widgetAccentable()
                    // 总周数单独靠右，标题放不下「第 8 周 / 共 20 周」
                    if case .inTerm(_, let totalWeeks) = status {
                        Spacer(minLength: 2)
                        Text("共 \(totalWeeks) 周")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("暂无校历")
                        .font(.headline)
                        .widgetAccentable()
                }
            }
            if let progress = entry.progress {
                ProgressView(value: progress)
                    .widgetAccentable()
            }
            if let event = entry.events.first {
                Text("\(Text(verbatim: event.label)) · \(WidgetText.eventTiming(event, now: entry.date))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusTitle(_ status: TermStatus) -> Text {
        switch status {
            case .inTerm(let week, _): return Text("第\(week)周")
            case .beforeTerm(let days): return Text("还有 \(days) 天开学")
            case .afterTerm(.some(let days)): return Text("放假中 · \(days) 天后开学")
            case .afterTerm(nil): return Text("放假中")
        }
    }
}

private struct TermInlineView: View {
    let entry: TermEntry

    var body: some View {
        Label {
            if let status = entry.status {
                if let event = entry.events.first {
                    Text("\(WidgetText.term(status)) · \(Text(verbatim: event.label)) \(WidgetText.eventTiming(event, now: entry.date))")
                } else {
                    WidgetText.term(status)
                }
            } else {
                Text("暂无校历")
            }
        } icon: {
            Image(systemName: "calendar")
        }
    }
}

struct TermWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.term, provider: TermProvider()) { entry in
            TermWidgetView(entry: entry)
                .widgetChrome(opening: "academic_calendar")
        }
        .configurationDisplayName("教学周")
        .description("当前是第几教学周、学期进度，以及最近的校历事件。")
        .supportedFamilies([
            .systemSmall, .systemMedium,
            .accessoryCircular, .accessoryRectangular, .accessoryInline,
        ])
    }
}
