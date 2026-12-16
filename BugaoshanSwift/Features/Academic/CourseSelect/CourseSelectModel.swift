import Combine
import Foundation

/// 选课页（及其推入的搜索页、抢课编辑表单）共享的状态：选课是否开放、已选课程、搜课条件、手动选课与退课。
/// 抢课队列在 App 级的 `CourseGrabCenter`（抢课在守护服务器上跑），这里只持有引用
@MainActor
final class CourseSelectModel: ObservableObject {

    /// 选课首页的状态；nil = 还没查到
    @Published private(set) var phase: CourseSelectPhase?
    /// 已选课程；nil = 还没拿到（不当作「一门没选」）
    @Published private(set) var selected: [SelectedCourse]?
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    /// 正在手动选课 / 退课的课堂（id = 课程号_课序号）
    @Published private(set) var busy: Set<String> = []
    /// 搜课条件与结果排序（离开搜索页再进来时保留）
    @Published var query = CourseQuery()
    @Published var sort = CourseResultSort.standard
    /// 开课院系、课程类别的下拉选项；nil = 还没拿到
    @Published private(set) var queryOptions: CourseQueryOptions?
    @Published private(set) var queryOptionsError: String?

    let grab: CourseGrabCenter
    private var latestSelectedObserver: AnyCancellable?
    /// 已选课程的上课时段（键 = 课程号_课序号）：守护服务器带回的已选列表没有时段，从这里补上，撞时间照样能算
    private var sessionCache: [String: [ClassSession]] = [:]

    init(grab: CourseGrabCenter) {
        self.grab = grab
        // 抢课循环每轮都会拿到已选课程：抢到、换课后「已选课程」跟着变
        latestSelectedObserver = grab.$latestSelected
            .compactMap { $0 }
            .sink { [weak self] latest in self?.adopt(latest) }
    }

    enum ActionResult: Equatable {
        case success(String)
        case failure(String)

        var message: String {
            switch self {
            case .success(let text), .failure(let text): return text
            }
        }

        var succeeded: Bool {
            if case .success = self { return true }
            return false
        }
    }

    /// 查选课状态与已选课程（依次请求：教务对并发刷新敏感）。返回错误交给页面判断是否未登录
    @discardableResult
    func load() async -> Error? {
        isLoading = true
        defer { isLoading = false }
        do {
            let latestPhase = try await grab.api.fetchPhase()
            let list = try await grab.api.queryCourses(keyword: CourseSelectCodec.selectedOnlyKeyword)
            phase = latestPhase
            if let latest = list.selected { adopt(latest) }
            if case .open(_, let plan) = latestPhase { grab.notePlanNumber(plan) }
            grab.notePlanNumber(list.planNumber)
            loadError = nil
            return nil
        } catch {
            loadError = error.localizedDescription
            return error
        }
    }

    /// 按条件搜课（交给教务的条件查，校区、余量等在回包里筛）；回包里的已选课程顺带更新
    func search(_ query: CourseQuery) async throws -> [OfferedClass] {
        let result = try await grab.api.queryCourses(query)
        if let latest = result.selected { adopt(latest) }
        grab.notePlanNumber(result.planNumber)
        return result.classes
    }

    /// 拉一次下拉选项（拿到后不再拉）。方案号从选课首页或已选课程里取，都没有时先查一次选课首页
    func loadQueryOptions() async {
        guard queryOptions == nil else { return }
        do {
            var plan = grab.planNumber
            if plan == nil, case .open(_, let fromPhase) = try await grab.api.fetchPhase() {
                plan = fromPhase
                grab.notePlanNumber(fromPhase)
            }
            guard let plan, !plan.isEmpty else {
                queryOptionsError = String(localized: "选课未开放，暂时拿不到开课院系与课程类别")
                return
            }
            let options = try await grab.api.fetchQueryOptions(planNumber: plan)
            guard !options.departments.isEmpty || !options.categories.isEmpty else {
                queryOptionsError = String(localized: "教务页面里没有找到开课院系与课程类别")
                return
            }
            queryOptions = options
            queryOptionsError = nil
        } catch {
            queryOptionsError = error.localizedDescription
        }
    }

    private func adopt(_ latest: [SelectedCourse]) {
        selected = Self.fillingSessions(latest, cache: &sessionCache)
    }

    /// 带时段的记进缓存，不带的（守护服务器带回的）从缓存补
    nonisolated static func fillingSessions(_ latest: [SelectedCourse], cache: inout [String: [ClassSession]]) -> [SelectedCourse] {
        latest.map { course in
            var course = course
            if course.sessions.isEmpty {
                course.sessions = cache[course.id] ?? []
            } else {
                cache[course.id] = course.sessions
            }
            return course
        }
    }

    /// 与这个课堂撞时间的已选课程（还没拿到已选课程时为空）
    func conflicts(of offered: OfferedClass) -> [SelectedCourse] {
        CourseConflict.conflicts(offered, with: selected ?? [])
    }

    /// 已选课程里这门课（任一课序号）
    func selectedClass(of courseId: String) -> SelectedCourse? {
        selected?.first { $0.courseId == courseId }
    }

    func select(_ offered: OfferedClass) async -> ActionResult {
        busy.insert(offered.id)
        defer { busy.remove(offered.id) }
        do {
            let report = try await grab.selector.select(offered.ref, planNumber: grab.planNumber)
            if let latest = report.selected { adopt(latest) }
            let result: ActionResult
            switch report.outcome {
            case .selected(let hit):
                result = .success(String(localized: "已选上「\(offered.name)」\(hit.classId) 班（\(hit.statusName)）"))
            case .closed(let notice):
                phase = .closed(notice: notice)
                result = .failure(notice)
            case .failed(let message, _):
                result = .failure(message)
            case .unconfirmed(let note):
                result = .failure(CourseSelector.unconfirmedText(note))
            }
            grab.note(result.succeeded ? .success : .failure,
                      String(localized: "手动选课「\(offered.name)」\(offered.classId) 班：\(result.message)"))
            return result
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// 当场换班（选课模式）：退掉现在的班再选新班，没选上自动选回原来的班
    func swap(_ current: SelectedCourse, to offered: OfferedClass) async -> ActionResult {
        busy.formUnion([current.id, offered.id])
        defer { busy.subtract([current.id, offered.id]) }
        let result: ActionResult
        let kind: GrabLogEntry.Kind
        do {
            let report = try await grab.selector.swap(dropping: current, for: offered.ref, planNumber: grab.planNumber)
            if let latest = report.selected { adopt(latest) }
            switch report.outcome {
            case .swapped(let hit):
                result = .success(String(localized: "已从 \(current.classId) 班换到「\(offered.name)」\(hit.classId) 班（\(hit.statusName)）"))
                kind = .success
            case .dropFailed(let message, let closed):
                if closed { phase = .closed(notice: message) }
                result = .failure(closed ? message : String(localized: "没能退掉原来的 \(current.classId) 班：\(message)"))
                kind = .failure
            case .restored(let reason):
                result = .failure(String(localized: "没选上 \(offered.classId) 班：\(reason)。已选回原来的 \(current.classId) 班"))
                kind = .warning
            case .lost(let reason, let rollback):
                result = .failure(String(localized: "没选上 \(offered.classId) 班：\(reason)。原来的 \(current.classId) 班也没能选回：\(rollback)，请尽快重新选课"))
                kind = .failure
            }
        } catch {
            result = .failure(error.localizedDescription)
            kind = .failure
        }
        // 成功的说明里已有课名与两个班号，失败的说明里没有课名
        grab.note(kind, result.succeeded
                  ? String(localized: "手动换班：\(result.message)")
                  : String(localized: "手动换班「\(offered.name)」：\(result.message)"))
        return result
    }

    func drop(_ course: SelectedCourse) async -> ActionResult {
        busy.insert(course.id)
        defer { busy.remove(course.id) }
        do {
            let report = try await grab.selector.drop(course, planNumber: grab.planNumber)
            if let latest = report.selected { adopt(latest) }
            let result: ActionResult
            switch report.outcome {
            case .dropped:
                result = .success(String(localized: "已退掉「\(course.name)」\(course.classId) 班"))
            case .closed(let notice):
                phase = .closed(notice: notice)
                result = .failure(notice)
            case .failed(let message):
                result = .failure(message)
            }
            grab.note(result.succeeded ? .info : .failure,
                      String(localized: "手动退课「\(course.name)」\(course.classId) 班：\(result.message)"))
            return result
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

/// 选课页的显示口径
enum CourseSelectFormat {

    /// 当前语言的短星期名（下标 0 = 周日；教务 skxq 周一=1…周日=7，取模即对齐）
    private static let weekdaySymbols: [String] = {
        var calendar = BeijingTime.calendar
        calendar.locale = .autoupdatingCurrent
        return calendar.shortWeekdaySymbols
    }()

    /// 星期几的短名（教务 skxq：周一 = 1 … 周日 = 7）
    static func weekday(_ value: Int) -> String {
        (1...7).contains(value) ? weekdaySymbols[value % 7] : ""
    }

    /// 「周二 1–2 节 · 1-16周 · 江安 综合楼C101」；没有排时间的课（毕业论文等）返回 nil
    static func session(_ session: ClassSession) -> String {
        var parts: [String] = []
        let day = (1...7).contains(session.weekday) ? weekdaySymbols[session.weekday % 7] : ""
        let sections = session.length > 1
            ? String(localized: "\(session.startSection)–\(session.endSection) 节")
            : String(localized: "第 \(session.startSection) 节")
        parts.append([day, sections].filter { !$0.isEmpty }.joined(separator: " "))
        if !session.weeks.isEmpty { parts.append(session.weeks) }
        let place = [session.campus, session.building + session.room].filter { !$0.isEmpty }.joined(separator: " ")
        if !place.isEmpty { parts.append(place) }
        return parts.joined(separator: " · ")
    }

    /// 余量：有余量「余量 3 / 60」；满员「已满 · 容量 60」；志愿式超额「超额 29 人 · 容量 100」
    static func seats(_ offered: OfferedClass) -> String {
        if offered.remaining > 0 {
            return String(localized: "余量 \(offered.remaining) / \(offered.capacity)")
        }
        if offered.remaining < 0 {
            return String(localized: "超额 \(-offered.remaining) 人 · 容量 \(offered.capacity)")
        }
        return String(localized: "已满 · 容量 \(offered.capacity)")
    }

    static func credits(_ value: Double) -> String {
        value == value.rounded()
            ? String(localized: "\(Int(value)) 学分")
            : String(localized: "\(value.formatted(.number.precision(.fractionLength(1)))) 学分")
    }

    /// 选课限制说明拼成一行：「允许修读类型 主修 · 允许年级 2024级」
    static func restriction(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != ";" }
            .joined(separator: " · ")
    }

    /// 日志时刻：今天「23:05:12」，其他日子带日期（北京时间）
    static func logTime(_ date: Date, now: Date = Date()) -> String {
        let time = BeijingTime.format(date, pattern: "HH:mm:ss")
        if BeijingTime.isSameDay(date, now) { return time }
        return "\(date.formatted(Date.FormatStyle.dateTime.month().day().beijingTime)) \(time)"
    }
}
