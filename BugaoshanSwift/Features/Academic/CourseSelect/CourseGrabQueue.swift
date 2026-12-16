import Foundation

// 抢课队列的模型。抢课只在守护服务器上跑（规则在服务端 internal/xkguard，见 docs/agents/ui-academic.md）：
// App 编辑队列、整体上传，再把服务器回来的状态与余量显示出来

/// 一个抢课目标：一门课 + 按优先级排好的课序号（一门课只有一个目标）
struct GrabTarget: Identifiable, Codable, Hashable, Sendable {
    var courseId: String
    /// 学期号（zxjxjhh），提交时拼进 kcIds
    var term: String
    var name: String
    /// 想要的课序号，优先级从高到低：有余量时从前往后取第一个
    var classIds: [String]
    /// 换课：抢到前先退掉的已选课程（仍在已选课程里才退；没选上会尝试选回）
    var dropFirst: ClassRef?
    var status: Status = .active
    /// 最近一次查到的余量（课序号 → 余量）
    var remaining: [String: Int] = [:]
    var checkedAt: Date?

    var id: String { courseId }

    enum Status: Codable, Hashable, Sendable {
        /// 还在抢
        case active
        /// 已选上（课序号、时刻）
        case succeeded(classId: String, at: Date)
        /// 需要用户处理：被教务拒绝（限选、冲突、学分上限…）、换课退掉后没能选回等。不再自动重试
        case needsAttention(String)

        var isActive: Bool { self == .active }
    }
}

/// 抢课日志一条
struct GrabLogEntry: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case info, success, warning, failure
    }

    var id = UUID()
    var at: Date
    var kind: Kind
    var text: String
    /// 同一句话连续出现的次数（退避中反复报同一个错时合并）
    var count = 1
}

/// 查询间隔：可调 0.5–10 秒（服务器按这个间隔查余量；限流与网络错误由服务器翻倍退避，封顶 30 秒）
enum GrabPacing {
    static let intervals: [Double] = [0.5, 1, 2, 3, 5, 10]
    static let defaultInterval: Double = 1
    /// 选课未开放（如每天 22:00 后）时服务器的检查间隔（服务端 xkguard.ClosedCheckInterval）
    static let closedCheckInterval: Double = 15

    static func clamp(_ interval: Double) -> Double {
        min(max(interval, intervals.first ?? 0.5), intervals.last ?? 10)
    }
}
