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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
    }

    private func persist() {
        guard let fetchedAt else {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        let snapshot = Snapshot(owner: owner, fetchedAt: fetchedAt, exams: exams)
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
