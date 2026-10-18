import SwiftUI
import WidgetKit

// MARK: - 数据

struct ExamEntry: TimelineEntry {
    let date: Date
    /// nil = App 还没有同步过考表（未登录 / 已登出）
    let exams: [WidgetExam]?

    var upcoming: [UpcomingExam] {
        UpcomingExam.list(exams ?? [], now: date)
    }

    static func sample(at now: Date) -> ExamEntry {
        func exam(_ name: LocalizedStringResource, days: Int, time: String, _ location: LocalizedStringResource) -> WidgetExam {
            WidgetExam(
                courseName: String(localized: name),
                date: schoolFormat(schoolDay(now, offset: days), pattern: "yyyy-MM-dd"),
                timeRange: time,
                location: String(localized: location),
                seatNumber: "23"
            )
        }
        return ExamEntry(date: now, exams: [
            exam("高等数学", days: 3, time: "08:30-10:30", "一教A101"),
            exam("大学物理", days: 6, time: "14:00-16:00", "二教B202"),
            exam("大学英语", days: 9, time: "10:30-12:30", "一教C305"),
        ])
    }
}

struct ExamProvider: TimelineProvider {
    func placeholder(in context: Context) -> ExamEntry {
        .sample(at: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (ExamEntry) -> Void) {
        let now = Date()
        let exams = WidgetExamSnapshot.load()?.exams
        if context.isPreview, UpcomingExam.list(exams ?? [], now: now).isEmpty {
            completion(.sample(at: now))
            return
        }
        completion(ExamEntry(date: now, exams: exams))
    }

    /// 倒计时按北京日变化：未来一周每个零点一条，另加每场考试的开考/结束时刻
    func getTimeline(in context: Context, completion: @escaping (Timeline<ExamEntry>) -> Void) {
        let now = Date()
        let exams = WidgetExamSnapshot.load()?.exams
        var midnight = nextSchoolMidnight(after: now)
        var dates: Set<Date> = []
        for _ in 0..<7 {
            dates.insert(midnight)
            midnight = schoolDay(midnight, offset: 1)
        }
        let horizon = midnight
        for exam in UpcomingExam.list(exams ?? [], now: now) {
            for date in [exam.interval.start, exam.interval.end] where date > now && date < horizon {
                dates.insert(date)
            }
        }
        let entries = [ExamEntry(date: now, exams: exams)]
            + dates.sorted().map { ExamEntry(date: $0, exams: exams) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - 视图

/// 三天内（含进行中）橙色提醒，同主页「近期考试」
private func examTint(_ exam: UpcomingExam, now: Date) -> Color {
    exam.daysUntil(from: now) <= 3 ? .orange : WidgetTheme.accent
}

/// 「10月21日 08:30」
private func examDateText(_ exam: UpcomingExam) -> String {
    "\(schoolFormat(exam.interval.start, template: "MMMd")) \(schoolFormat(exam.interval.start, pattern: "HH:mm"))"
}

/// 「08:30–10:30 · 一教A101 · 座位 23」
private func examDetailText(_ exam: UpcomingExam, includesSeat: Bool) -> String {
    let start = schoolFormat(exam.interval.start, pattern: "HH:mm")
    let end = schoolFormat(exam.interval.end, pattern: "HH:mm")
    var parts = ["\(start)–\(end)"]
    if !exam.exam.trimmedLocation.isEmpty { parts.append(exam.exam.trimmedLocation) }
    if includesSeat, let seat = exam.exam.seat {
        parts.append(String(localized: "座位 \(seat)"))
    }
    return parts.joined(separator: " · ")
}

/// 倒计时：进行中 / 今天 / 明天 / N 天后
private func examCountdown(_ exam: UpcomingExam, now: Date) -> Text {
    exam.interval.start <= now ? Text("进行中") : WidgetText.countdown(days: exam.daysUntil(from: now))
}

struct ExamWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ExamEntry

    var body: some View {
        let upcoming = entry.upcoming
        switch family {
            case .accessoryRectangular:
                ExamRectangularView(exams: entry.exams, upcoming: upcoming, now: entry.date)
            case .accessoryInline:
                ExamInlineView(exams: entry.exams, upcoming: upcoming, now: entry.date)
            case .accessoryCircular:
                ExamCircularView(upcoming: upcoming, now: entry.date)
            default:
                if entry.exams == nil {
                    WidgetEmptyState(symbol: "doc.text", title: Text("暂无考表"), subtitle: Text("登录后在 App 中查看考表"))
                } else if upcoming.isEmpty {
                    WidgetEmptyState(symbol: "checkmark.seal", title: Text("近期没有考试"))
                } else if family == .systemSmall {
                    ExamSmallView(upcoming: upcoming, now: entry.date)
                } else {
                    ExamListView(upcoming: upcoming, now: entry.date, family: family)
                }
        }
    }
}

/// 小尺寸：最近一场的大号倒计时 + 课名 + 时间地点
private struct ExamSmallView: View {
    let upcoming: [UpcomingExam]
    let now: Date

    var body: some View {
        let exam = upcoming[0]
        let tint = examTint(exam, now: now)
        VStack(alignment: .leading, spacing: 4) {
            WidgetTitleRow(symbol: "doc.text.fill", title: Text("考试"), tint: tint) {
                if upcoming.count > 1 {
                    Text("共 \(upcoming.count) 场")
                }
            }
            Spacer(minLength: 0)
            countdown(exam, tint: tint)
            Text(verbatim: exam.exam.courseName)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Text(verbatim: detail(exam))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func countdown(_ exam: UpcomingExam, tint: Color) -> some View {
        let days = exam.daysUntil(from: now)
        Group {
            if exam.interval.start <= now {
                Text("进行中")
                    .font(.title2.weight(.bold))
            } else if days <= 1 {
                // 今天/明天：大字写日子，小字写开考时刻
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    WidgetText.countdown(days: days)
                        .font(.title2.weight(.bold))
                    Text(verbatim: schoolFormat(exam.interval.start, pattern: "HH:mm"))
                        .font(.headline.weight(.semibold))
                        .monospacedDigit()
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: "\(days)")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("天后")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .foregroundStyle(tint)
        .widgetAccentable()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    /// 今天/明天已在倒计时写了时刻，下面只写地点；更远的写日期与地点
    private func detail(_ exam: UpcomingExam) -> String {
        if exam.daysUntil(from: now) <= 1 || exam.interval.start <= now {
            return examDetailText(exam, includesSeat: true)
        }
        let location = exam.exam.trimmedLocation
        let date = examDateText(exam)
        return location.isEmpty ? date : "\(date) · \(location)"
    }
}

/// 中/大尺寸：近期考试列表（日期块 + 课名 + 时间地点座位 + 倒计时）
private struct ExamListView: View {
    let upcoming: [UpcomingExam]
    let now: Date
    let family: WidgetFamily

    var body: some View {
        let limit = family == .systemMedium ? 3 : 6
        let shown = Array(upcoming.prefix(limit))
        VStack(alignment: .leading, spacing: family == .systemMedium ? 6 : 10) {
            WidgetTitleRow(symbol: "doc.text.fill", title: Text("近期考试"), tint: WidgetTheme.accent) {
                if upcoming.count > shown.count {
                    Text("共 \(upcoming.count) 场")
                }
            }
            ForEach(shown, id: \.self) { exam in
                row(exam)
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ exam: UpcomingExam) -> some View {
        let tint = examTint(exam, now: now)
        let isMedium = family == .systemMedium
        return HStack(spacing: 8) {
            WidgetDateBadge(date: exam.interval.start, tint: tint, size: isMedium ? 30 : 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: exam.exam.courseName)
                    .font((isMedium ? Font.footnote : Font.subheadline).weight(.semibold))
                Text(verbatim: examDetailText(exam, includesSeat: true))
                    .font(isMedium ? .caption2 : .caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            examCountdown(exam, now: now)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(exam.daysUntil(from: now) <= 3 ? Color.orange : Color.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

// MARK: - 锁屏

private struct ExamRectangularView: View {
    let exams: [WidgetExam]?
    let upcoming: [UpcomingExam]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let exam = upcoming.first {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text.fill")
                        .font(.caption2)
                    Text(verbatim: exam.exam.courseName)
                        .font(.headline)
                }
                .widgetAccentable()
                Text("\(examCountdown(exam, now: now)) · \(Text(verbatim: examDateText(exam)))")
                    .font(.caption)
                Text(verbatim: exam.exam.trimmedLocation.isEmpty ? examDetailText(exam, includesSeat: true) : exam.exam.trimmedLocation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text")
                        .font(.caption2)
                    if exams == nil {
                        Text("暂无考表")
                            .font(.headline)
                    } else {
                        Text("近期没有考试")
                            .font(.headline)
                    }
                }
                .widgetAccentable()
                if exams == nil {
                    Text("登录后在 App 中查看考表")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExamInlineView: View {
    let exams: [WidgetExam]?
    let upcoming: [UpcomingExam]
    let now: Date

    var body: some View {
        Label {
            if let exam = upcoming.first {
                Text("\(Text(verbatim: exam.exam.courseName)) · \(examCountdown(exam, now: now))")
            } else if exams == nil {
                Text("暂无考表")
            } else {
                Text("近期没有考试")
            }
        } icon: {
            Image(systemName: "doc.text")
        }
    }
}

/// 锁屏圆形：距最近一场考试的天数；当天显示开考时刻
private struct ExamCircularView: View {
    let upcoming: [UpcomingExam]
    let now: Date

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let exam = upcoming.first {
                let days = exam.daysUntil(from: now)
                VStack(spacing: -1) {
                    if exam.interval.start <= now {
                        Image(systemName: "pencil.line")
                            .font(.system(size: 14, weight: .semibold))
                        Text("考试中")
                            .font(.system(size: 10, weight: .semibold))
                    } else if days == 0 {
                        Text("今天")
                            .font(.system(size: 10, weight: .medium))
                        Text(verbatim: schoolFormat(exam.interval.start, pattern: "HH:mm"))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                    } else {
                        Text(verbatim: "\(days)")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                        Text("天后考试")
                            .font(.system(size: 9, weight: .medium))
                    }
                }
                .minimumScaleFactor(0.6)
                .padding(4)
                .widgetAccentable()
            } else {
                Image(systemName: "doc.text")
                    .font(.title3.weight(.semibold))
            }
        }
    }
}

struct ExamWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.exam, provider: ExamProvider()) { entry in
            ExamWidgetView(entry: entry)
                .widgetChrome(opening: "exam_plan")
        }
        .configurationDisplayName("考试倒计时")
        .description("最近的考试与倒计时，数据来自 App 里的考表。")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryRectangular, .accessoryInline, .accessoryCircular,
        ])
    }
}
