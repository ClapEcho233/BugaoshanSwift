#if DEBUG
import Foundation

/// Debug 选课模拟接口：启动参数 `-CourseSelectMock open|closed` 时选课页不连教务，改用内存数据
/// （合成课程与已选课程），用于截图验证各状态；不发任何网络请求。抢课队列配 `MockCourseGrabRemote`（模拟守护服务器）
/// - open：选课开放；「计算机网络」01 班满员，查询几次后放出 1 个名额（演示抢课）；「数据库系统」01 班与已选的
///   「操作系统」撞时间，「大学美育」与「形势与政策」同一时段但周次错开（演示冲突按周次判断）
///   选课模式下搜 304010030：已选 02 班，03 班有余量可「换班」，01 班直选式满员不给操作
/// - closed：非选课阶段（每天 22:00 后的样子）
actor MockCourseSelectAPI: CourseSelectAPI {

    static func fromLaunchArguments() -> MockCourseSelectAPI? {
        guard let scenario = UserDefaults.standard.string(forKey: "CourseSelectMock"), !scenario.isEmpty else { return nil }
        return MockCourseSelectAPI(open: scenario != "closed")
    }

    private let open: Bool
    private var classes: [OfferedClass]
    private var selected: [SelectedCourse]
    private var networkQueries = 0

    static let term = "2026-2027-2-1"
    static let plan = "000000000000"

    init(open: Bool) {
        self.open = open
        func session(_ weekday: Int, _ start: Int, _ length: Int, _ weeks: String = "1-16周",
                     _ building: String = "综合楼", _ room: String = "C101", campus: String = "江安") -> ClassSession {
            ClassSession(weekday: weekday, startSection: start, length: length, weeks: weeks,
                         campus: campus, building: building, room: room, weekMask: Self.weekMask(weeks))
        }
        func offered(_ id: String, _ kxh: String, _ name: String, _ credits: Double, _ teacher: String,
                     remaining: Int, capacity: Int, direct: Bool, restriction: String = "",
                     department: String = "计算机学院", category: String = "其它", examType: String = "考试",
                     sessions: [ClassSession]) -> OfferedClass {
            OfferedClass(courseId: id, classId: kxh, term: Self.term, name: name, credits: credits, teacher: teacher,
                         department: department, category: category, examType: examType,
                         campus: sessions.first?.campus ?? "江安",
                         remaining: remaining, capacity: capacity, modeCode: direct ? "01" : "02",
                         modeName: direct ? "直选式" : "志愿式", restriction: restriction, sessions: sessions)
        }
        classes = [
            offered("304010030", "01", "计算机网络", 3, "张明*", remaining: 0, capacity: 60, direct: true,
                    restriction: "允许修读类型 主修", sessions: [session(2, 1, 2), session(4, 3, 2, "1-8周")]),
            offered("304010030", "02", "计算机网络", 3, "李华*", remaining: 0, capacity: 60, direct: true,
                    sessions: [session(3, 6, 3, "1-16周", "一教", "A203")]),
            offered("304010030", "03", "计算机网络", 3, "王芳*", remaining: 4, capacity: 60, direct: true,
                    sessions: [session(5, 10, 3, "1-16周", "一教", "B105")]),
            offered("304022020", "01", "数据库系统", 2, "赵强*", remaining: 12, capacity: 80, direct: true,
                    sessions: [session(1, 3, 2)]),
            offered("304022020", "02", "数据库系统", 2, "钱进*", remaining: 3, capacity: 60, direct: true,
                    sessions: [session(3, 3, 2, "1-16周", "一教", "D301", campus: "望江")]),
            offered("101103020", "01", "大学美育·音乐鉴赏", 2, "周琳*", remaining: -35, capacity: 100, direct: false,
                    restriction: "允许修读类型 主修", department: "艺术学院", category: "通识模块-人文与艺术",
                    examType: "考查", sessions: [session(3, 10, 3, "2-12周", "艺术楼", "101")]),
            offered("888007010A35", "03", "体育-4羽毛球", 1, "陈杰*", remaining: 0, capacity: 50, direct: false,
                    department: "体育学院", category: "国家统一课", examType: "考查",
                    sessions: [session(4, 8, 2, "1-12周", "体育馆", "羽毛球馆")]),
        ]
        func chosen(_ id: String, _ kxh: String, _ name: String, _ credits: Double, _ teacher: String,
                    _ property: String, _ code: String, _ status: String, _ sessions: [ClassSession]) -> SelectedCourse {
            SelectedCourse(courseId: id, classId: kxh, term: Self.term, name: name, teacher: teacher, credits: credits,
                           property: property, statusCode: code, statusName: status, planNumber: Self.plan,
                           sessions: sessions)
        }
        selected = [
            chosen("304010030", "02", "计算机网络", 3, "李华*", "必修", "016", "置入",
                   [session(3, 6, 3, "1-16周", "一教", "A203")]),
            chosen("304031040", "01", "操作系统", 4, "孙伟*", "必修", "016", "置入", [session(1, 3, 2), session(3, 1, 2)]),
            chosen("107118000", "09", "形势与政策-4", 0, "刘洋*", "必修", "016", "置入",
                   [session(3, 10, 2, "13-16周", "一教", "C102")]),
            chosen("888007010A35", "03", "体育-4羽毛球", 1, "陈杰*", "必修", "008", "拟选",
                   [session(4, 8, 2, "1-12周", "体育馆", "羽毛球馆")]),
        ]
    }

    func fetchPhase() async throws -> CourseSelectPhase {
        try await Task.sleep(for: .milliseconds(150))
        return open ? .open(token: "mock-token", planNumber: Self.plan) : .closed(notice: "对不起，当前为非选课阶段！")
    }

    func fetchDropPhase() async throws -> CourseSelectPhase {
        try await fetchPhase()
    }

    func queryCourses(_ query: CourseQuery) async throws -> CourseListResult {
        try await Task.sleep(for: .milliseconds(250))
        let key = query.trimmedKeyword
        if key == "304010030" {
            networkQueries += 1
            // 查询几次后 01 班有人退课，放出 1 个名额
            if networkQueries == 4, let index = classes.firstIndex(where: { $0.id == "304010030_01" }) {
                classes[index].remaining = 1
            }
        }
        guard key != CourseSelectCodec.selectedOnlyKeyword else { return CourseListResult(classes: [], selected: selected) }
        let departmentName = Self.departments.first { $0.code == query.department }?.name
        let hits = classes.filter { offered in
            (key.isEmpty || offered.courseId == key || offered.name.localizedCaseInsensitiveContains(key))
                && (query.trimmedTeacher.isEmpty || offered.teacher.contains(query.trimmedTeacher))
                && (departmentName == nil || offered.department == departmentName)
                && (query.category.isEmpty || offered.category == Self.categories.first { $0.code == query.category }?.name)
                && (query.timeSlot.map { slot in
                    offered.sessions.contains { $0.weekday == slot.weekday && (($0.startSection)...($0.endSection)).contains(slot.section) }
                } ?? true)
        }
        return CourseListResult(classes: hits, selected: selected)
    }

    static let departments = [
        CourseQueryOptions.Option(code: "101", name: "艺术学院"),
        CourseQueryOptions.Option(code: "304", name: "计算机学院"),
        CourseQueryOptions.Option(code: "888", name: "体育学院"),
    ]
    static let categories = [
        CourseQueryOptions.Option(code: "0", name: "国家统一课"),
        CourseQueryOptions.Option(code: "700", name: "通识模块-人文与艺术"),
        CourseQueryOptions.Option(code: "799", name: "其它"),
    ]

    func fetchQueryOptions(planNumber: String) async throws -> CourseQueryOptions {
        try await Task.sleep(for: .milliseconds(200))
        return CourseQueryOptions(departments: Self.departments, categories: Self.categories)
    }

    func fetchCaptcha() async throws -> Data {
        Data([0xFF, 0xD8, 0xFF])
    }

    func submit(form: String) async throws -> SubmitResponse {
        try await Task.sleep(for: .milliseconds(300))
        guard open else { return .rejected(message: "对不起，当前为非选课阶段！") }
        let fields = Self.decode(form)
        let parts = (fields["kcIds"] ?? "").split(separator: "_").map(String.init)
        guard parts.count >= 2, let index = classes.firstIndex(where: { $0.courseId == parts[0] && $0.classId == parts[1] }) else {
            return .rejected(message: "课程不存在")
        }
        let offered = classes[index]
        if selected.contains(where: { $0.courseId == offered.courseId }) {
            return .rejected(message: "该课程已选，不能重复选择")
        }
        if offered.isDirect && offered.remaining <= 0 {
            return .rejected(message: "课余量已满，选课失败")
        }
        if offered.isDirect { classes[index].remaining -= 1 }
        selected.append(SelectedCourse(
            courseId: offered.courseId, classId: offered.classId, term: offered.term, name: offered.name,
            teacher: offered.teacher, credits: offered.credits, property: "任选",
            statusCode: offered.isDirect ? "001" : "008", statusName: offered.isDirect ? "选中" : "拟选",
            planNumber: Self.plan, sessions: offered.sessions))
        return .accepted(redisKey: "mock-\(offered.id)")
    }

    func queryResult(redisKey: String, courseCount: Int) async throws -> SelectResultStatus {
        SelectResultStatus(isFinished: true, messages: ["选课成功"])
    }

    func drop(form: String) async throws -> DropResponse {
        try await Task.sleep(for: .milliseconds(300))
        let fields = Self.decode(form)
        guard let index = selected.firstIndex(where: { $0.courseId == fields["kch"] && $0.classId == fields["kxh"] }) else {
            return DropResponse(ok: false, message: "没有找到该课程")
        }
        if selected[index].statusCode == "016" && selected[index].courseId == "107118000" {
            return DropResponse(ok: false, message: "该课程不允许退课")
        }
        let course = selected.remove(at: index)
        if let offered = classes.firstIndex(where: { $0.courseId == course.courseId && $0.classId == course.classId }),
           classes[offered].isDirect {
            classes[offered].remaining += 1
        }
        return DropResponse(ok: true, message: "退课成功")
    }

    /// 「2-12周」→ 24 位周次位串（模拟数据只用连续周）
    private static func weekMask(_ weeks: String) -> String {
        let bounds = weeks.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard let first = bounds.first else { return "" }
        let last = bounds.count > 1 ? bounds[1] : first
        return String((1...24).map { (first...last).contains($0) ? "1" : "0" })
    }

    private static func decode(_ form: String) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in form.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let key = kv.first else { continue }
            fields[key] = (kv.count > 1 ? kv[1] : "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
        }
        return fields
    }
}
/// Debug 模拟守护服务器 /v1/xk：开始抢课后每次拉状态算一轮，第 3 轮抢到队列里第一门课，队列处理完就停
actor MockCourseGrabRemote: CourseGrabRemote {
    private var running = false
    private var interval: Double = GrabPacing.defaultInterval
    private var targets: [RemoteGrabTarget] = []
    private var log: [RemoteGrabLog] = []
    private var rounds = 0

    private func status() -> RemoteGrabStatus {
        RemoteGrabStatus(running: running, interval: interval, targets: targets,
                         phase: running ? "running" : "idle", phaseText: nil, backoffSeconds: nil,
                         rounds: rounds, lastRoundAt: rounds > 0 ? Self.now : nil, selected: nil, log: log)
    }

    private static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func append(_ kind: String, _ text: String) {
        log.insert(RemoteGrabLog(id: Int64(log.count + 1), at: Self.now, kind: kind, text: text, count: 1), at: 0)
    }

    func courseGrabStatus() async throws -> RemoteGrabStatus {
        try await Task.sleep(for: .milliseconds(150))
        guard running else { return status() }
        rounds += 1
        for index in targets.indices {
            targets[index].remaining = Dictionary(uniqueKeysWithValues: targets[index].classIds.map { ($0, 0) })
            targets[index].checkedAt = Self.now
        }
        if rounds % 3 == 0, let index = targets.firstIndex(where: { $0.status == "active" }),
           let classId = targets[index].classIds.first {
            targets[index].status = "succeeded"
            targets[index].succeededClassId = classId
            targets[index].succeededAt = Self.now
            append("success", "选上「\(targets[index].name)」\(classId) 班（选中）")
        }
        if !targets.contains(where: { $0.status == "active" }) {
            running = false
            append("info", "队列里的课都处理完了，已停止")
        }
        return status()
    }

    func updateCourseGrab(targets: [GrabTarget], interval: Double, running: Bool) async throws -> RemoteGrabStatus {
        try await Task.sleep(for: .milliseconds(200))
        let old = Dictionary(self.targets.map { ($0.courseId, $0) }, uniquingKeysWith: { first, _ in first })
        self.targets = targets.map { target in
            var remote = RemoteGrabTarget(target)
            remote.remaining = old[target.courseId]?.remaining
            remote.checkedAt = old[target.courseId]?.checkedAt
            return remote
        }
        self.interval = interval
        if running != self.running {
            append("info", running ? "开始抢课：\(targets.filter(\.status.isActive).count) 门" : "已停止抢课")
        }
        self.running = running
        return status()
    }

    func clearCourseGrabLog() async throws -> RemoteGrabStatus {
        log = []
        return status()
    }
}
#endif
