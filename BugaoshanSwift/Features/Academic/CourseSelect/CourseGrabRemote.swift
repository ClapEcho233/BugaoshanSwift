import Foundation

// 守护服务器抢课（/v1/xk，服务端 internal/xkguard）：App 是队列的编辑方，整体上传队列、间隔与是否在抢；
// 服务器按 internal/xkguard 的规则查余量、提交，抢到或需要处理时经 Bark 推送。
// 字段与服务端 xkguard.Target / Status 一致（snake_case）

protocol CourseGrabRemote: Sendable {
    func courseGrabStatus() async throws -> RemoteGrabStatus
    func updateCourseGrab(targets: [GrabTarget], interval: Double, running: Bool) async throws -> RemoteGrabStatus
    func clearCourseGrabLog() async throws -> RemoteGrabStatus
}

/// GET /v1/xk
struct RemoteGrabStatus: Decodable, Sendable {
    var running: Bool
    var interval: Double
    var targets: [RemoteGrabTarget]
    /// idle / running / waiting（选课未开放）/ backoff（出错退避）
    var phase: String
    var phaseText: String?
    var backoffSeconds: Double?
    var rounds: Int
    var lastRoundAt: Int64?
    var selected: [RemoteSelectedCourse]?
    /// 新的在前
    var log: [RemoteGrabLog]

    enum CodingKeys: String, CodingKey {
        case running, interval, targets, phase, rounds, selected, log
        case phaseText = "phase_text"
        case backoffSeconds = "backoff_seconds"
        case lastRoundAt = "last_round_at"
    }

    var lastRoundDate: Date? { lastRoundAt.flatMap { $0 > 0 ? Self.date($0) : nil } }

    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }
}

// 解码放在扩展里：留着成员逐一构造器（模拟数据与单测用）
extension RemoteGrabStatus {
    /// 数组字段缺省或为 null 时按空数组：1.10 镜像队列为空时回 `"targets":null`（Go 的 nil 切片），
    /// 严格解码会让整个状态解析失败，页面只剩「守护服务响应异常」（2026-12-17 线上）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        running = try c.decode(Bool.self, forKey: .running)
        interval = try c.decode(Double.self, forKey: .interval)
        targets = try c.decodeIfPresent([RemoteGrabTarget].self, forKey: .targets) ?? []
        phase = try c.decode(String.self, forKey: .phase)
        phaseText = try c.decodeIfPresent(String.self, forKey: .phaseText)
        backoffSeconds = try c.decodeIfPresent(Double.self, forKey: .backoffSeconds)
        rounds = try c.decodeIfPresent(Int.self, forKey: .rounds) ?? 0
        lastRoundAt = try c.decodeIfPresent(Int64.self, forKey: .lastRoundAt)
        selected = try c.decodeIfPresent([RemoteSelectedCourse].self, forKey: .selected)
        log = try c.decodeIfPresent([RemoteGrabLog].self, forKey: .log) ?? []
    }
}

struct RemoteClassRef: Codable, Sendable {
    var courseId: String
    var classId: String
    var term: String
    var name: String

    enum CodingKeys: String, CodingKey {
        case courseId = "course_id"
        case classId = "class_id"
        case term, name
    }

    init(_ ref: ClassRef) {
        courseId = ref.courseId
        classId = ref.classId
        term = ref.term
        name = ref.name
    }

    var ref: ClassRef { ClassRef(courseId: courseId, classId: classId, term: term, name: name) }
}

struct RemoteGrabTarget: Codable, Sendable {
    var courseId: String
    var term: String
    var name: String
    var classIds: [String]
    var dropFirst: RemoteClassRef?
    /// active / succeeded / needs_attention
    var status: String
    var succeededClassId: String?
    var succeededAt: Int64?
    var attention: String?
    var remaining: [String: Int]?
    var checkedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case courseId = "course_id"
        case term, name
        case classIds = "class_ids"
        case dropFirst = "drop_first"
        case status
        case succeededClassId = "succeeded_class_id"
        case succeededAt = "succeeded_at"
        case attention, remaining
        case checkedAt = "checked_at"
    }

    init(_ target: GrabTarget) {
        courseId = target.courseId
        term = target.term
        name = target.name
        classIds = target.classIds
        dropFirst = target.dropFirst.map(RemoteClassRef.init)
        switch target.status {
        case .active:
            status = "active"
        case .succeeded(let classId, let at):
            status = "succeeded"
            succeededClassId = classId
            succeededAt = Int64((at.timeIntervalSince1970 * 1000).rounded())
        case .needsAttention(let message):
            status = "needs_attention"
            attention = message
        }
        // 余量与查询时刻由服务器写，不上传
    }

    /// class_ids 缺省或为 null 时按空数组（同 RemoteGrabStatus：Go 的 nil 切片编码成 null）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseId = try c.decode(String.self, forKey: .courseId)
        term = try c.decode(String.self, forKey: .term)
        name = try c.decode(String.self, forKey: .name)
        classIds = try c.decodeIfPresent([String].self, forKey: .classIds) ?? []
        dropFirst = try c.decodeIfPresent(RemoteClassRef.self, forKey: .dropFirst)
        status = try c.decode(String.self, forKey: .status)
        succeededClassId = try c.decodeIfPresent(String.self, forKey: .succeededClassId)
        succeededAt = try c.decodeIfPresent(Int64.self, forKey: .succeededAt)
        attention = try c.decodeIfPresent(String.self, forKey: .attention)
        remaining = try c.decodeIfPresent([String: Int].self, forKey: .remaining)
        checkedAt = try c.decodeIfPresent(Int64.self, forKey: .checkedAt)
    }

    var grabStatus: GrabTarget.Status {
        switch status {
        case "succeeded":
            return .succeeded(classId: succeededClassId ?? "", at: RemoteGrabStatus.date(succeededAt ?? 0))
        case "needs_attention":
            return .needsAttention(attention ?? "")
        default:
            return .active
        }
    }

    var target: GrabTarget {
        GrabTarget(
            courseId: courseId, term: term, name: name, classIds: classIds, dropFirst: dropFirst?.ref,
            status: grabStatus, remaining: remaining ?? [:],
            checkedAt: checkedAt.flatMap { $0 > 0 ? RemoteGrabStatus.date($0) : nil })
    }
}

struct RemoteSelectedCourse: Decodable, Sendable {
    var courseId: String
    var classId: String
    var term: String
    var name: String
    var teacher: String
    var credits: Double
    var property: String
    var statusCode: String
    var statusName: String
    var planNumber: String

    enum CodingKeys: String, CodingKey {
        case courseId = "course_id"
        case classId = "class_id"
        case term, name, teacher, credits, property
        case statusCode = "status_code"
        case statusName = "status_name"
        case planNumber = "plan_number"
    }

    var course: SelectedCourse {
        SelectedCourse(courseId: courseId, classId: classId, term: term, name: name, teacher: teacher,
                       credits: credits, property: property, statusCode: statusCode, statusName: statusName,
                       planNumber: planNumber)
    }
}

struct RemoteGrabLog: Decodable, Sendable {
    var id: Int64
    var at: Int64
    var kind: String
    var text: String
    var count: Int

    /// 服务器日志的 id 映射成固定 UUID：每次轮询拿到同一条日志时列表不重建
    var entry: GrabLogEntry {
        let suffix = String(format: "%012llx", UInt64(max(id, 0)) & 0xFFFF_FFFF_FFFF)
        return GrabLogEntry(
            id: UUID(uuidString: "5845AAAA-0000-4000-8000-\(suffix)") ?? UUID(),
            at: RemoteGrabStatus.date(at),
            kind: GrabLogEntry.Kind(rawValue: kind) ?? .info,
            text: text,
            count: max(count, 1))
    }
}

// MARK: - 接口

extension GuardianClient: CourseGrabRemote {

    private struct UpdateBody: Encodable {
        var targets: [RemoteGrabTarget]
        var interval: Double
        var running: Bool
    }

    func courseGrabStatus() async throws -> RemoteGrabStatus {
        try decode(try await perform(path: "/v1/xk", method: "GET"))
    }

    func updateCourseGrab(targets: [GrabTarget], interval: Double, running: Bool) async throws -> RemoteGrabStatus {
        let body = UpdateBody(targets: targets.map(RemoteGrabTarget.init), interval: interval, running: running)
        return try decode(try await perform(
            path: "/v1/xk", method: "PUT", body: try JSONEncoder().encode(body), contentType: "application/json"))
    }

    func clearCourseGrabLog() async throws -> RemoteGrabStatus {
        try decode(try await perform(path: "/v1/xk/log", method: "DELETE"))
    }
}
