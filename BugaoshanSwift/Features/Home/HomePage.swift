import SwiftUI
import Combine

/// 主页（默认首个 tab）：周次与校历 → 今日课程（课上完后预告明天）→ 近期考试（有则显示）。
/// 大标题作为首个分组的页眉（同「我的」页；根级导航栏隐藏，见 MainTabView）。
/// 课表/校历全在本地，秒开；考表走缓存 + 后台刷新（ExamScheduleStore）。
/// 所有时刻按北京时间换算成绝对时间再比较（见 BeijingTime），倒计时随 TimelineView 每分钟刷新
struct HomePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var model = HomeModel()

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
        .refreshable {
            await model.reloadSchedule(from: environment.database)
            await refreshExams(force: true)
        }
        // TabView 切回本 tab 时 task 会重跑：课表可能刚在课表页改过，每次都重读（本地 DB，开销很小）
        .task {
            await model.reloadSchedule(from: environment.database)
            await model.loadCalendarIfNeeded()
            Task { await refreshExams(force: false) }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await model.reloadSchedule(from: environment.database)
                await refreshExams(force: false)
            }
        }
        .onChange(of: authBus.scuState) { _, state in
            guard state == .ready else { return }
            Task { await refreshExams(force: false) }
        }
    }

    private func content(now: Date) -> some View {
        // 有课表按课表算周次；没有课表时退回校历学期
        let termConfig = model.config ?? model.calendar.flatMap { HomeSchedule.calendarConfig($0, on: now) }
        let highlights = model.calendar.map { HomeCalendar.highlights(in: $0, now: now) } ?? []
        return List {
            Section {
                HomeTermRow(
                    now: now,
                    status: termConfig.map { HomeSchedule.status(on: now, config: $0, calendar: model.calendar) }
                )
                ForEach(highlights) { highlight in
                    NavigationLink {
                        AcademicCalendarPage()
                    } label: {
                        HomeCalendarRow(highlight: highlight)
                    }
                }
            } header: {
                // 根级导航栏隐藏：大标题作为首个分组页眉，随内容滚动；清零水平内缩使左缘
                // 与分组卡片对齐（同「我的」页）
                Text("主页")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(.horizontal, 0)
            }
            .headerProminence(.increased)

            courseSections(now: now)

            HomeExamSection(store: environment.examSchedule, now: now)
        }
        .listStyle(.insetGrouped)
    }

    // MARK: 今日课程

    @ViewBuilder
    private func courseSections(now: Date) -> some View {
        if let config = model.config {
            let today = HomeSchedule.entries(on: now, config: config, courses: model.courses)
            let nextId = today.first { $0.phase(at: now) == .upcoming }?.id
            Section {
                if today.isEmpty {
                    Text("今天没有课")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(today) { entry in
                        HomeCourseRow(entry: entry, now: now, isNext: entry.id == nextId)
                    }
                }
            } header: {
                Text("今日课程")
            } footer: {
                if BeijingTime.deviceDiffers(at: now) {
                    Text("时间均为北京时间")
                }
            }

            // 今天没课或已全部上完 → 预告明天
            if today.allSatisfy({ $0.phase(at: now) == .finished }) {
                let tomorrow = BeijingTime.calendar.date(byAdding: .day, value: 1, to: now)!
                let entries = HomeSchedule.entries(on: tomorrow, config: config, courses: model.courses)
                if !entries.isEmpty {
                    Section("明天") {
                        ForEach(entries) { entry in
                            HomeCourseRow(entry: entry, now: now, isPreview: true)
                        }
                    }
                }
            }
        } else if model.hasLoaded {
            Section("今日课程") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("还没有课表")
                        Text("导入后这里会显示每天的课程")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("去导入") {
                        environment.pendingTab = "course"
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: 考表

    /// 已登录才拉取；未到刷新间隔且非下拉刷新时跳过。失败保留缓存（静默）
    private func refreshExams(force: Bool) async {
        let store = environment.examSchedule
        guard force || store.needsRefresh() else { return }
        guard await environment.scuAuth.isReady else { return }
        let owner = await environment.scuAuth.principal
        let api = ZhjwApiService(auth: environment.zhjwAuth)
        await store.refresh(owner: owner) {
            try await api.fetchExamPlan()
        }
    }
}

/// 主页本地数据：当前课表与校历（课表页各自持有 CourseProvider，这里只读同一个 DatabaseService）
@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var config: ScheduleConfig?
    @Published private(set) var courses: [Course] = []
    /// 首次读库完成前不显示「还没有课表」，避免空态闪现
    @Published private(set) var hasLoaded = false
    @Published private(set) var calendar: AcademicCalendarData?

    func reloadSchedule(from database: DatabaseService) async {
        let config = await database.getScheduleConfig()
        let courses = await database.getCourses()
        if config != self.config { self.config = config }
        if courses != self.courses { self.courses = courses }
        hasLoaded = true
    }

    /// 校历只取一次（loadCalendar 每次都会触发远程更新，不随 tab 切换重复请求）
    func loadCalendarIfNeeded() async {
        guard calendar == nil else { return }
        let data = await AcademicCalendarService().loadCalendar()
        calendar = data.semesters.isEmpty ? nil : data
    }
}

// MARK: - 周次行

/// 大字周次 + 日期；右侧学期进度环（学期中）或开学倒计时（假期/未开学）
private struct HomeTermRow: View {
    let now: Date
    /// nil = 既没有课表也没有校历
    let status: HomeTermStatus?

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                title
                    .font(.title2.bold())
                Text(verbatim: now.formatted(
                    Date.FormatStyle.dateTime.month().day().weekday(.wide).beijingTime))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var title: some View {
        switch status {
        case .inTerm(let week, _):
            Text("第 \(week) 周")
        case .beforeTerm:
            Text("未开学")
        case .afterTerm:
            Text("放假中")
        case nil:
            Text("今天")
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch status {
        case .inTerm(let week, let total):
            Gauge(value: Double(week), in: 0...Double(max(total, 1))) {
                Text("教学周")
            } currentValueLabel: {
                Text(verbatim: "\(week)/\(total)")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(Color.accentColor)
        case .beforeTerm(let days):
            HomeCountdownLabel(value: days, caption: Text("天后开学"))
        case .afterTerm(let days?):
            HomeCountdownLabel(value: days, caption: Text("天后开学"))
        case .afterTerm(nil), nil:
            EmptyView()
        }
    }
}

/// 右侧大数字 + caption（与「我的」页统计行同一视觉语言）
private struct HomeCountdownLabel: View {
    let value: Int
    let caption: Text
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: "\(value)")
                .font(.title2.bold())
                .monospacedDigit()
                .foregroundStyle(tint)
            caption
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 校历行

extension HomeCalendarHighlight: Identifiable {
    var id: String { "\(event.label)-\(event.date.timeIntervalSince1970)" }
}

private struct HomeCalendarRow: View {
    let highlight: HomeCalendarHighlight

    private var event: AcademicCalendarEvent { highlight.event }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(event.tint)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.label)
                    .lineLimit(1)
                Text(verbatim: dateText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            timing
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(highlight.daysLeft != nil ? Color.accentColor : .secondary)
        }
    }

    @ViewBuilder
    private var timing: some View {
        if let left = highlight.daysLeft {
            Text("进行中 · 还剩 \(left) 天")
        } else if highlight.daysUntil == 1 {
            Text("明天")
        } else {
            Text("\(highlight.daysUntil) 天后")
        }
    }

    /// 单日「1月1日」，区间「1月3日 – 1月16日」（按北京日历）
    private var dateText: String {
        let style = Date.FormatStyle.dateTime.month().day().beijingTime
        let start = event.date.formatted(style)
        guard let end = event.endDate, end != event.date else { return start }
        return "\(start) – \(end.formatted(style))"
    }
}

// MARK: - 课程行

/// 色条 + 课名 + 时间地点；上课中显示进度条与剩余时间，下一节显示开课倒计时，已下课变淡
private struct HomeCourseRow: View {
    let entry: HomeCourseEntry
    let now: Date
    var isNext = false
    /// 明天的课：只展示，不算状态
    var isPreview = false

    private var course: Course { entry.course }
    private var color: Color { course.colorValue.argbColor }
    private var phase: HomeCourseEntry.Phase { isPreview ? .upcoming : entry.phase(at: now) }

    var body: some View {
        HStack(spacing: 12) {
            Capsule()
                .fill(color)
                .frame(width: 4, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: detailText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if phase == .ongoing {
                    ProgressView(value: entry.progress(at: now))
                        .tint(color)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
            status
                .font(.subheadline)
                .monospacedDigit()
        }
        .opacity(phase == .finished ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    /// 「08:15–09:55 · 一教A101」
    private var detailText: String {
        let time = "\(BeijingTime.format(entry.interval.start, pattern: "HH:mm"))–\(BeijingTime.format(entry.interval.end, pattern: "HH:mm"))"
        let location = course.location.trimmingCharacters(in: .whitespaces)
        return location.isEmpty ? time : "\(time) · \(location)"
    }

    @ViewBuilder
    private var status: some View {
        switch phase {
        case .ongoing:
            remainingCountdown
                .foregroundStyle(color)
        case .upcoming where isNext:
            startCountdown
                .foregroundStyle(Color.accentColor)
        case .finished:
            Text("已下课")
                .foregroundStyle(.secondary)
        case .upcoming:
            EmptyView()
        }
    }

    /// 连堂课剩余常超过一小时：按「时 分」显示，比「126 分钟」好读
    @ViewBuilder
    private var remainingCountdown: some View {
        let total = minutes(until: entry.interval.end)
        if total < 60 {
            Text("还剩 \(total) 分钟")
        } else if total % 60 == 0 {
            Text("还剩 \(total / 60) 小时")
        } else {
            Text("还剩 \(total / 60) 小时 \(total % 60) 分")
        }
    }

    @ViewBuilder
    private var startCountdown: some View {
        let total = minutes(until: entry.interval.start)
        if total < 60 {
            Text("\(total) 分钟后")
        } else if total % 60 == 0 {
            Text("\(total / 60) 小时后")
        } else {
            Text("\(total / 60) 小时 \(total % 60) 分后")
        }
    }

    /// 距 date 的分钟数（向上取整，至少 1）
    private func minutes(until date: Date) -> Int {
        max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
    }
}

// MARK: - 近期考试

/// 未结束的考试（最多 3 场，更多时给「查看全部」）；没有则整节不显示
private struct HomeExamSection: View {
    @ObservedObject var store: ExamScheduleStore
    let now: Date

    var body: some View {
        let upcoming = HomeExams.upcoming(store.exams, now: now)
        if !upcoming.isEmpty {
            Section("近期考试") {
                ForEach(upcoming.prefix(3)) { entry in
                    NavigationLink {
                        ExamPlanPage()
                    } label: {
                        HomeExamRow(entry: entry, now: now)
                    }
                }
                if upcoming.count > 3 {
                    NavigationLink {
                        ExamPlanPage()
                    } label: {
                        Text("查看全部 \(upcoming.count) 场考试")
                    }
                }
            }
        }
    }
}

private struct HomeExamRow: View {
    let entry: HomeExamEntry
    let now: Date

    private var exam: ExamInfo { entry.exam }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: exam.courseName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: timeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(verbatim: placeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            countdown
        }
        .accessibilityElement(children: .combine)
    }

    /// 「10月20日 周二 08:30–10:30」
    private var timeText: String {
        let day = entry.interval.start.formatted(
            Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime)
        let start = BeijingTime.format(entry.interval.start, pattern: "HH:mm")
        let end = BeijingTime.format(entry.interval.end, pattern: "HH:mm")
        return "\(day) \(start)–\(end)"
    }

    private var placeText: String {
        guard exam.seatNumber != "未知", !exam.seatNumber.isEmpty else { return exam.location }
        let seat = String(localized: "座位号 \(exam.seatNumber)")
        return "\(exam.location) · \(seat)"
    }

    @ViewBuilder
    private var countdown: some View {
        let days = entry.interval.start.days(since: now)
        if entry.interval.start <= now {
            Text("进行中")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        } else if days == 0 {
            Text("今天")
                .font(.title3.bold())
                .foregroundStyle(.orange)
        } else if days == 1 {
            Text("明天")
                .font(.title3.bold())
                .foregroundStyle(.orange)
        } else {
            HomeCountdownLabel(value: days, caption: Text("天后"), tint: days <= 3 ? .orange : .accentColor)
        }
    }
}
