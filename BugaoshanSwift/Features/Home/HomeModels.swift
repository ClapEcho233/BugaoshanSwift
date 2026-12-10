import Foundation
import Combine

// MARK: - 今日课程

/// 主页课程条目：某天的一次排课，节次已按北京时间换算成绝对起止时刻
struct HomeCourseEntry: Identifiable, Equatable {
    let course: Course
    let interval: DateInterval

    var id: String { course.id }

    enum Phase: Equatable {
        case finished, ongoing, upcoming
    }

    func phase(at now: Date) -> Phase {
        if now >= interval.end { return .finished }
        if now >= interval.start { return .ongoing }
        return .upcoming
    }

    /// 上课进度 0…1（未开始 0，已结束 1）
    func progress(at now: Date) -> Double {
        min(max(now.timeIntervalSince(interval.start) / interval.duration, 0), 1)
    }
}

extension Course {
    /// 主页展示用课名：去掉导入时拼上的「 (课序号)」（JwxtParser 拼接格式「课程名 (01)」），
    /// 只认空格 + 两位以上数字，手动录入的「大学英语(2)」不受影响
    var homeDisplayName: String {
        name.replacing(#/ \(\d{2,}\)$/#, with: "")
    }

    /// 主页展示用教师：去掉教务标主讲教师的「*」；多位教师（通识课常见五六位）只显示第一位加「等」
    var homeDisplayTeacher: String {
        let names = teacher.replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: { ",，、".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = names.first else { return "" }
        guard names.count > 1 else { return first }
        let etAl = String(localized: "\(first)等")
        return etAl
    }
}

/// 某天在学期中的位置
enum HomeTermStatus: Equatable {
    case beforeTerm(daysUntilStart: Int)
    case inTerm(week: Int, totalWeeks: Int)
    /// 学期已结束；daysUntilNextTerm 来自校历的下学期开学日（未知为 nil）
    case afterTerm(daysUntilNextTerm: Int?)
}

enum HomeSchedule {

    // 教学周归属统一用 `ScheduleConfig.teachingWeek(of:)`（与课表页、小组件同一口径）

    static func status(
        on day: Date, config: ScheduleConfig, calendar: AcademicCalendarData? = nil
    ) -> HomeTermStatus {
        let week = config.teachingWeek(of: day)
        if week < 1 {
            return .beforeTerm(daysUntilStart: max(1, config.semesterStartDate.days(since: day)))
        }
        if week > config.totalWeeks {
            let next = calendar?.findNextSemester(after: day)
            return .afterTerm(daysUntilNextTerm: next.map { $0.startDate.days(since: day) })
        }
        return .inTerm(week: week, totalWeeks: config.totalWeeks)
    }

    /// 无课表时按校历推算：当前学期，否则下一学期（开学倒计时）
    static func calendarConfig(_ data: AcademicCalendarData, on day: Date) -> ScheduleConfig? {
        guard let semester = data.findCurrentSemester(on: day) ?? data.findNextSemester(after: day) else {
            return nil
        }
        var config = ScheduleConfig()
        config.semesterName = semester.name
        config.semesterStartDate = semester.startDate
        config.totalWeeks = semester.totalWeeks
        return config
    }

    /// day 当天（北京日）要上的课：学期范围内、该周有课、星期匹配；按上课时刻排序
    static func entries(on day: Date, config: ScheduleConfig, courses: [Course]) -> [HomeCourseEntry] {
        let week = config.teachingWeek(of: day)
        guard week >= 1, week <= config.totalWeeks else { return [] }
        let weekday = BeijingTime.weekday(day)
        return courses
            .filter { $0.dayOfWeek == weekday && $0.isActive(inWeek: week) }
            .compactMap { course in
                config.sectionInterval(on: day, startSection: course.startSection, endSection: course.endSection)
                    .map { HomeCourseEntry(course: course, interval: $0) }
            }
            .sorted {
                $0.interval.start == $1.interval.start
                    ? $0.course.name < $1.course.name
                    : $0.interval.start < $1.interval.start
            }
    }
}

/// 主页课程卡片编排：上半是此刻最该关注的一节（或今天已无课的状态），下半「之后」列今天其余的课。
/// 已下课的课不再展示（主次分明：过去的课对此刻没有信息量）；
/// 「之后」只列今天的课，不混入明天的课（行内不标日期，混在一起会被当成今天的）
struct HomeAgenda: Equatable {

    enum Focus: Equatable {
        /// 正在上的课
        case ongoing(HomeCourseEntry)
        /// 今天的下一节
        case next(HomeCourseEntry)
        /// 今天没有剩余的课；todayHadClasses 区分「已上完」与「今天没有课」
        case free(todayHadClasses: Bool)

        var entry: HomeCourseEntry? {
            switch self {
            case .ongoing(let entry), .next(let entry): entry
            case .free: nil
            }
        }
    }

    /// 空档提示阈值（分钟）：常规课间不提示，午休/晚饭这类大段空闲才提示
    static let gapThreshold = 30

    let focus: Focus
    /// 今天在首行那节之后的课（按上课时刻）；为空时卡片仍留「之后」并写明没有课了
    let later: [HomeCourseEntry]
    /// 今天没有剩余的课时明天的第一节：单独标「明天第一节」，不进「之后」（之后只有今天的课）
    let tomorrowFirst: HomeCourseEntry?

    /// today/tomorrow 为 HomeSchedule.entries 的结果（已按上课时刻排序）
    init(today: [HomeCourseEntry], tomorrow: [HomeCourseEntry], now: Date) {
        let remaining = today.filter { $0.phase(at: now) != .finished }
        if let first = remaining.first {
            focus = first.phase(at: now) == .ongoing ? .ongoing(first) : .next(first)
            later = Array(remaining.dropFirst())
            tomorrowFirst = nil
        } else {
            focus = .free(todayHadClasses: !today.isEmpty)
            later = []
            tomorrowFirst = tomorrow.first
        }
    }

    /// entries 各节之前的空闲分钟数：距 previousEnd 及前面各节中最晚的下课时刻；
    /// 不足阈值、时间重叠或首节没有参照时为 nil
    static func gaps(in entries: [HomeCourseEntry], after previousEnd: Date?) -> [Int?] {
        var latestEnd = previousEnd
        var result: [Int?] = []
        for entry in entries {
            if let latestEnd {
                let minutes = Int(entry.interval.start.timeIntervalSince(latestEnd) / 60)
                result.append(minutes >= gapThreshold ? minutes : nil)
            } else {
                result.append(nil)
            }
            latestEnd = max(latestEnd ?? entry.interval.end, entry.interval.end)
        }
        return result
    }
}

// MARK: - 校历

/// 主页校历提示：进行中或即将到来的校历事件
struct HomeCalendarHighlight: Equatable {
    let event: AcademicCalendarEvent
    /// 距开始的天数（进行中为 0）
    let daysUntil: Int
    /// 进行中时的剩余天数（含今天）；未开始为 nil
    let daysLeft: Int?
}

enum HomeCalendar {

    /// 未结束的校历事件，按开始日排序取前 limit 个（跨学期，寒暑假期间能看到下学期报到/开学）
    static func highlights(
        in data: AcademicCalendarData, now: Date, limit: Int = 2
    ) -> [HomeCalendarHighlight] {
        let today = now.startOfDay
        let events = data.semesters
            .flatMap(\.events)
            .filter { !$0.isFinished(on: now) }
            .sorted { $0.date < $1.date }
            .prefix(limit)
        return events.map { event in
            if event.isActive(on: now) {
                let last = event.endDate ?? event.date
                return HomeCalendarHighlight(event: event, daysUntil: 0, daysLeft: last.days(since: today) + 1)
            }
            return HomeCalendarHighlight(event: event, daysUntil: event.date.days(since: today), daysLeft: nil)
        }
    }
}

// MARK: - 近期考试

struct HomeExamEntry: Identifiable, Equatable {
    let exam: ExamInfo
    let interval: DateInterval

    var id: String { exam.id }
}

enum HomeExams {

    /// 未结束且时间可解析的考试，按开考时刻排序（与当前绝对时刻比较）
    static func upcoming(_ exams: [ExamInfo], now: Date) -> [HomeExamEntry] {
        exams
            .compactMap { exam in exam.interval.map { HomeExamEntry(exam: exam, interval: $0) } }
            .filter { $0.interval.end > now }
            .sorted { $0.interval.start < $1.interval.start }
    }
}

// MARK: - 余额

/// 主页余额行：校园卡/网费取自「我的」页标签（wfw，仅驻内存），电费取本地最新采样
struct HomeBalanceItem: Identifiable, Equatable {

    enum Kind: String, CaseIterable {
        case campusCard, network, electric, ac
    }

    enum Level: Equatable {
        case normal
        /// 低于提醒线
        case low
        /// 已为 0（或欠费）
        case depleted
    }

    let kind: Kind
    let amount: Double
    /// 采样时刻（电费；校园卡/网费随登录实时拉取，为 nil）
    var updatedAt: Date?

    var id: Kind { kind }

    /// 电费读数单位是度，校园卡、网费是元
    var isElectricity: Bool { kind == .electric || kind == .ac }

    /// 提醒线：校园卡 10 元、电费 10 度（同电费页数字标红线）；网费只提示用完
    var lowThreshold: Double {
        switch kind {
        case .campusCard, .electric, .ac: 10
        case .network: 0
        }
    }

    var level: Level {
        if amount <= 0 { return .depleted }
        return amount < lowThreshold ? .low : .normal
    }

    /// wfw 标签值（如 "52.30"、"12.5元"）取第一个数字；"-" 等无数值为 nil
    static func amount(fromLabel value: String) -> Double? {
        guard let match = value.firstMatch(of: #/-?\d+(?:\.\d+)?/#) else { return nil }
        return Double(match.output)
    }

    /// 按固定顺序（校园卡 → 网费 → 照明 → 空调）组装；缺数据的项不出现
    static func items(
        labels: [WfwApiService.ProfileLabel]?, electricity: [Int: BalanceRecord]
    ) -> [HomeBalanceItem] {
        func label(_ name: String) -> Double? {
            labels?.first { $0.name == name }.flatMap { amount(fromLabel: $0.value) }
        }
        func sample(_ type: Int) -> BalanceRecord? { electricity[type] }
        return Kind.allCases.compactMap { kind in
            switch kind {
            case .campusCard:
                label("校园卡余额").map { HomeBalanceItem(kind: kind, amount: $0) }
            case .network:
                label("网费余额").map { HomeBalanceItem(kind: kind, amount: $0) }
            case .electric:
                sample(BalanceType.electric).map { HomeBalanceItem(kind: kind, amount: $0.balance, updatedAt: $0.date) }
            case .ac:
                sample(BalanceType.ac).map { HomeBalanceItem(kind: kind, amount: $0.balance, updatedAt: $0.date) }
            }
        }
    }
}

/// 考表缓存（主页「近期考试」与考表页共用）：持久化到 UserDefaults，冷启动立即可显示，
/// 之后按需后台刷新；按账号隔离（换号先丢弃旧数据），登出清空；刷新失败保留旧数据
@MainActor
final class ExamScheduleStore: ObservableObject {

    static let defaultsKey = "home_exam_cache_v1"
    /// 主页自动刷新的最小间隔（下拉刷新不受限）
    static let refreshInterval: TimeInterval = 30 * 60

    @Published private(set) var exams: [ExamInfo] = []
    @Published private(set) var isRefreshing = false
    private(set) var fetchedAt: Date?

    /// 当前 exams 所属账号（ScuAuth principal）
    private var owner: String?
    private var generation = 0
    private let defaults: UserDefaults

    private struct Snapshot: Codable {
        var owner: String?
        var fetchedAt: Date
        var exams: [ExamInfo]
    }

    /// 缓存变化时回调（App 用它把考表镜像给小组件；测试不传，避免写入共享容器）
    private let onChange: (([ExamInfo]?, Date?) -> Void)?

    init(defaults: UserDefaults = .standard, onChange: (([ExamInfo]?, Date?) -> Void)? = nil) {
        self.defaults = defaults
        self.onChange = onChange
        if let data = defaults.data(forKey: Self.defaultsKey),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            exams = snapshot.exams
            owner = snapshot.owner
            fetchedAt = snapshot.fetchedAt
        }
    }

    func needsRefresh(now: Date = Date()) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) > Self.refreshInterval
    }

    /// 外部已拿到最新考表（考表页加载成功）时直接写入，主页随之更新
    func update(_ exams: [ExamInfo], owner: String?, at date: Date = Date()) {
        generation += 1
        isRefreshing = false
        self.exams = exams
        self.owner = owner
        fetchedAt = date
        persist()
    }

    func refresh(owner: String?, fetch: () async throws -> [ExamInfo]) async {
        generation += 1
        let current = generation
        if owner != self.owner {
            exams = []
            fetchedAt = nil
            self.owner = owner
            persist()
        }
        isRefreshing = true
        let result = try? await fetch()
        guard current == generation else { return }
        isRefreshing = false
        if let result {
            exams = result
            fetchedAt = Date()
            persist()
        }
    }

    func clear() {
        generation += 1
        exams = []
        owner = nil
        fetchedAt = nil
        isRefreshing = false
        defaults.removeObject(forKey: Self.defaultsKey)
        onChange?(nil, nil)
    }

    private func persist() {
        guard let fetchedAt else {
            defaults.removeObject(forKey: Self.defaultsKey)
            onChange?(nil, nil)
            return
        }
        let snapshot = Snapshot(owner: owner, fetchedAt: fetchedAt, exams: exams)
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        onChange?(exams, fetchedAt)
    }

    /// 启动时把已有缓存同步给小组件（升级前的缓存从未镜像过）
    func publishCurrent() {
        onChange?(fetchedAt == nil ? nil : exams, fetchedAt)
    }
}
