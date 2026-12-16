import Combine
import Foundation

/// 选课页（及其推入的搜索页、抢课编辑表单）共享的状态：选课是否开放、已选课程、手动选课与退课。
/// 抢课队列与循环在 App 级的 `CourseGrabCenter`，这里只持有引用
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

    let grab: CourseGrabCenter
    private var latestSelectedObserver: AnyCancellable?

    init(grab: CourseGrabCenter) {
        self.grab = grab
        // 抢课循环每轮都会拿到已选课程：抢到、换课后「已选课程」跟着变
        latestSelectedObserver = grab.$latestSelected
            .compactMap { $0 }
            .sink { [weak self] latest in self?.selected = latest }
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
            if let latest = list.selected { selected = latest }
            if case .open(_, let plan) = latestPhase { grab.notePlanNumber(plan) }
            grab.notePlanNumber(list.planNumber)
            loadError = nil
            return nil
        } catch {
            loadError = error.localizedDescription
            return error
        }
    }

    /// 搜索课程（课程号或课名）；回包里的已选课程顺带更新
    func search(_ keyword: String) async throws -> [OfferedClass] {
        let result = try await grab.api.queryCourses(keyword: keyword)
        if let latest = result.selected { selected = latest }
        grab.notePlanNumber(result.planNumber)
        return result.classes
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
            if let latest = report.selected { selected = latest }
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
                result = .failure(String(localized: "提交后没有在已选课程里找到：\(note)"))
            }
            grab.note(result.succeeded ? .success : .failure,
                      String(localized: "手动选课「\(offered.name)」\(offered.classId) 班：\(result.message)"))
            return result
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func drop(_ course: SelectedCourse) async -> ActionResult {
        busy.insert(course.id)
        defer { busy.remove(course.id) }
        do {
            let report = try await grab.selector.drop(course, planNumber: grab.planNumber)
            if let latest = report.selected { selected = latest }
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
