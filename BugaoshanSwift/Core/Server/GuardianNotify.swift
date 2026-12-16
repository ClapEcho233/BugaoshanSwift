import Foundation

// 守护通知（/v1/notify/*，见 docs/server-design.md「通知」）：所有提醒由守护服务器经用户自己的 Bark 推送，
// App 不发本地通知、也不注册 APNs。设置保存在服务器；上课提醒需要 App 把当前课表的未来课程
// 换算成绝对时刻上传（CourseReminderPlanner，教学周与节次口径和主页一致）

/// 通知设置（字段与服务端 notify.Settings 一致）
struct NotifySettings: Codable, Equatable, Sendable {

    struct Bark: Codable, Equatable, Sendable {
        var serverURL: String
        var deviceKey: String

        static let defaultServer = "https://api.day.app"

        var isConfigured: Bool { !deviceKey.isEmpty }

        enum CodingKeys: String, CodingKey {
            case serverURL = "server_url"
            case deviceKey = "device_key"
        }
    }

    struct Categories: Codable, Equatable, Sendable {
        var electricityLow: Bool
        var electricityGuard: Bool
        var course: Bool
        var qeActivity: Bool
        var qeSign: Bool
        var chingao: Bool
        /// 守护服务器抢课：抢到、需要处理、登录失效停止。nil = 旧服务器没有这个类别：不编码（服务端拒收未知字段），界面不显示
        var courseSelect: Bool?

        enum CodingKeys: String, CodingKey {
            case electricityLow = "electricity_low"
            case electricityGuard = "electricity_guard"
            case course
            case qeActivity = "qe_activity"
            case qeSign = "qe_sign"
            case chingao
            case courseSelect = "course_select"
        }
    }

    var bark: Bark
    var categories: Categories
    /// 上课前多少分钟提醒（1...120）
    var courseLeadMinutes: Int
    /// 综测查询间隔（分钟，1...1440）：服务器按北京时间对齐到间隔的整点，再晚 2~3 秒查询。
    /// nil = 旧服务器没有这个字段：不编码（服务端拒收未知字段），界面不显示间隔与自动报名
    var qePollMinutes: Int?
    /// 自动报名：之后出现的新活动、以及报名尚未开始的活动，开放报名时由服务器报名（nil 同上）
    var qeAutoApply: Bool?

    /// 服务器支持自定义综测查询间隔与自动报名（2026-11 起的镜像）
    var supportsQePolling: Bool { qePollMinutes != nil && qeAutoApply != nil }

    enum CodingKeys: String, CodingKey {
        case bark, categories
        case courseLeadMinutes = "course_lead_minutes"
        case qePollMinutes = "qe_poll_minutes"
        case qeAutoApply = "qe_auto_apply"
    }
}

/// GET /v1/notify/settings：设置 + 最近一次投递结果 + 上课提醒与综测提醒的状态
struct NotifyOverview: Decodable, Equatable, Sendable {

    struct Delivery: Decodable, Equatable, Sendable {
        var lastSuccessAt: Int64
        var lastFailureAt: Int64
        var lastError: String

        /// 最近一次投递失败且之后没有成功过
        var failing: Bool { !lastError.isEmpty && lastFailureAt > lastSuccessAt }

        enum CodingKeys: String, CodingKey {
            case lastSuccessAt = "last_success_at"
            case lastFailureAt = "last_failure_at"
            case lastError = "last_error"
        }
    }

    struct Course: Decodable, Equatable, Sendable {
        /// 服务器上尚未开始的课数
        var upcoming: Int
        var nextStartAt: Int64
        var uploadedAt: Int64
        var scheduleName: String

        var nextStartDate: Date? { nextStartAt > 0 ? Date(timeIntervalSince1970: TimeInterval(nextStartAt) / 1000) : nil }
        var uploadedDate: Date? { uploadedAt > 0 ? Date(timeIntervalSince1970: TimeInterval(uploadedAt) / 1000) : nil }

        enum CodingKeys: String, CodingKey {
            case upcoming
            case nextStartAt = "next_start_at"
            case uploadedAt = "uploaded_at"
            case scheduleName = "schedule_name"
        }
    }

    struct Qe: Decodable, Equatable, Sendable {
        var active: Bool
        var lastSuccessAt: Int64
        var lastError: String
        /// 已报名、还有签到/签退未完成的活动数
        var pendingSigns: Int
        var nextSignAt: Int64
        /// 下一次定时查询（网格点 + 2~3 秒）；以下三项旧服务器没有
        var nextPollAt: Int64?
        /// 待自动报名的活动数；nextApplyAt 其中最早的报名开始时刻（0 = 都已开始报名）
        var pendingApplies: Int?
        var nextApplyAt: Int64?

        var lastSuccessDate: Date? { lastSuccessAt > 0 ? Date(timeIntervalSince1970: TimeInterval(lastSuccessAt) / 1000) : nil }
        var nextSignDate: Date? { nextSignAt > 0 ? Date(timeIntervalSince1970: TimeInterval(nextSignAt) / 1000) : nil }
        var nextPollDate: Date? { Self.date(nextPollAt) }
        var nextApplyDate: Date? { Self.date(nextApplyAt) }

        private static func date(_ ms: Int64?) -> Date? {
            guard let ms, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        }

        enum CodingKeys: String, CodingKey {
            case active
            case lastSuccessAt = "last_success_at"
            case lastError = "last_error"
            case pendingSigns = "pending_signs"
            case nextSignAt = "next_sign_at"
            case nextPollAt = "next_poll_at"
            case pendingApplies = "pending_applies"
            case nextApplyAt = "next_apply_at"
        }
    }

    var settings: NotifySettings
    var delivery: Delivery
    var course: Course
    var qe: Qe
}

/// 上传给服务器的一节课（时刻为 UTC 毫秒）
struct CourseReminderEntry: Codable, Equatable, Sendable {
    var startAt: Int64
    var endAt: Int64
    var name: String
    var location: String
    var teacher: String

    enum CodingKeys: String, CodingKey {
        case startAt = "start_at"
        case endAt = "end_at"
        case name, location, teacher
    }
}

// MARK: - 接口

extension GuardianClient {

    private struct CourseUpload: Encodable {
        var scheduleName: String
        var entries: [CourseReminderEntry]

        enum CodingKeys: String, CodingKey {
            case scheduleName = "schedule_name"
            case entries
        }
    }

    private struct CourseUploadResult: Decodable { var count: Int }

    private struct TestBody: Encodable {
        var bark: NotifySettings.Bark?
        var kind: String?
    }

    private func sendNotify<Body: Encodable>(_ path: String, method: String, body: Body) async throws -> Data {
        try await perform(path: path, method: method, body: try JSONEncoder().encode(body), contentType: "application/json")
    }

    func notifyOverview() async throws -> NotifyOverview {
        try decode(try await perform(path: "/v1/notify/settings", method: "GET"))
    }

    /// 整体保存，返回保存后的概览（服务端规范化过的设置）
    func putNotifySettings(_ settings: NotifySettings) async throws -> NotifyOverview {
        try decode(try await sendNotify("/v1/notify/settings", method: "PUT", body: settings))
    }

    /// 发送测试通知；bark 为待保存的配置（nil = 用服务器已保存的）；
    /// kind 为某类提醒的示例（开发者页，见 NotifyTestKind），nil = 通用测试通知
    func testNotify(bark: NotifySettings.Bark?, kind: NotifyTestKind? = nil) async throws {
        _ = try await sendNotify("/v1/notify/test", method: "POST", body: TestBody(bark: bark, kind: kind?.rawValue))
    }

    /// 整体替换服务器上的课程，返回服务器保存的节数（已结束的课不保存）
    func putCourseReminders(scheduleName: String, entries: [CourseReminderEntry]) async throws -> Int {
        let result: CourseUploadResult = try decode(try await sendNotify(
            "/v1/notify/courses", method: "PUT", body: CourseUpload(scheduleName: scheduleName, entries: entries)))
        return result.count
    }

    /// 请服务器尽快查询一次综测（报名/取消报名成功后，签到提醒随之增删）
    func refreshQeReminders() async throws {
        _ = try await perform(path: "/v1/notify/qe/refresh", method: "POST")
    }
}

/// 开发者页可测试的推送（与服务端 api.TestKinds 一致）：服务器用正式提醒的同一文案模板生成示例，
/// 标题前加「【测试】」，分组、打断级别与点按跳转也同正式提醒，且不受各类提醒开关影响
enum NotifyTestKind: String, CaseIterable, Identifiable, Sendable {
    case generic
    case electricityLow = "electricity_low"
    case electricityGuard = "electricity_guard"
    case course
    case qeActivity = "qe_activity"
    case qeApply = "qe_apply"
    case qeSignOpen = "qe_sign_open"
    case qeSignDue = "qe_sign_due"
    case chingaoStarted = "chingao_started"
    case chingaoResult = "chingao_result"
    case chingaoReview = "chingao_review"
    case courseSelectSuccess = "course_select_success"
    case courseSelectAttention = "course_select_attention"

    var id: String { rawValue }
}

// MARK: - 上课提醒的课程

/// 把当前课表展开成未来每节课的绝对时刻：逐个北京日取 `HomeSchedule.entries`（教学周归属、节次时间、
/// 学期边界与主页「今天的课」同一口径），只保留尚未下课的课
enum CourseReminderPlanner {

    /// 最多展开多少天（一学期 20 周约 140 天）
    static let horizonDays = 160
    /// 与服务端 courseguard.MaxEntries 一致
    static let maxEntries = 3000

    static func entries(config: ScheduleConfig, courses: [Course], now: Date) -> [CourseReminderEntry] {
        guard !courses.isEmpty, config.totalWeeks > 0 else { return [] }
        let today = now.startOfDay
        let lastDay = config.semesterEndDate
        var result: [CourseReminderEntry] = []
        for offset in 0..<horizonDays {
            let day = today.adding(days: offset)
            if day.days(since: lastDay) > 0 { break }
            for entry in HomeSchedule.entries(on: day, config: config, courses: courses) where entry.interval.end > now {
                result.append(CourseReminderEntry(
                    startAt: Int64((entry.interval.start.timeIntervalSince1970 * 1000).rounded()),
                    endAt: Int64((entry.interval.end.timeIntervalSince1970 * 1000).rounded()),
                    name: entry.course.homeDisplayName,
                    location: entry.course.location,
                    teacher: entry.course.homeDisplayTeacher))
                if result.count >= maxEntries { return result }
            }
        }
        return result
    }
}

// MARK: - Bark 地址

/// Bark App 首页复制出来的是推送地址（`https://api.day.app/<Device Key>/这里改成你自己的推送内容`）；
/// 粘贴地址时拆出服务器与 Key，单独粘 Key 时只取 Key
enum BarkAddress {

    struct Parsed: Equatable {
        /// nil = 输入只是 Key，服务器不变
        var server: String?
        var key: String
    }

    static func parse(_ input: String) -> Parsed? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.contains("://") else {
            return isKey(text) ? Parsed(server: nil, key: text) : nil
        }
        guard let url = URL(string: text) ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""),
              let scheme = url.scheme, ["http", "https"].contains(scheme), let host = url.host(),
              let key = url.pathComponents.dropFirst().first, isKey(key) else {
            return nil
        }
        var server = "\(scheme)://\(host)"
        if let port = url.port { server += ":\(port)" }
        return Parsed(server: server, key: key)
    }

    /// 与服务端校验一致：字母、数字、下划线与连字符
    static func isKey(_ text: String) -> Bool {
        (1...128).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// 设置页显示用：去掉 https://
    static func displayServer(_ server: String) -> String {
        server.hasPrefix("https://") ? String(server.dropFirst("https://".count)) : server
    }
}
