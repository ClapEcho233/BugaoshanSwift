import Foundation

// 抢课：队列模型与一轮的逻辑（不含循环与计时，便于用假接口测试）。
// 守护服务器 internal/xkguard 是同一套规则的 Go 移植，两侧改一处要同步另一处。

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

/// 一轮的逻辑：逐个处理还在抢的目标。遇到选课未开放、限流、网络或登录错误就停在当前目标，
/// 已处理目标的进展照常带回（由调用方决定退避还是停止）
struct CourseGrabEngine: Sendable {

    let selector: CourseSelector

    struct RoundOutput: Sendable {
        var targets: [GrabTarget]
        var logs: [(GrabLogEntry.Kind, String)] = []
        /// 本轮查到的培养方案号（提交表单的 fajhh）
        var planNumber: String?
        /// 本轮最后拿到的已选课程（选课页据此刷新「已选课程」）
        var selected: [SelectedCourse]?
        /// 遇到「选课未开放」：教务原话
        var closedNotice: String?
        /// 中途出错（限流、网络、登录失效）：当前目标未处理完
        var error: Error?
        /// 本轮选上的目标（课程号）
        var succeeded: [String] = []
        /// 本轮转为「需要处理」的目标（课程号）
        var needsAttention: [String] = []
    }

    func round(_ targets: [GrabTarget], planNumber: String?, now: @Sendable () -> Date = { Date() }) async -> RoundOutput {
        var output = RoundOutput(targets: targets, planNumber: planNumber)
        for index in output.targets.indices where output.targets[index].status.isActive {
            var target = output.targets[index]
            defer { output.targets[index] = target }
            do {
                let stop = try await process(&target, output: &output, now: now)
                if stop { break }
            } catch {
                output.error = error
                break
            }
        }
        return output
    }

    /// 处理一个目标；返回 true 表示本轮到此为止（选课未开放）
    private func process(_ target: inout GrabTarget, output: inout RoundOutput, now: @Sendable () -> Date) async throws -> Bool {
        let list = try await selector.api.queryCourses(keyword: target.courseId)
        if let plan = list.planNumber { output.planNumber = plan }
        if let latest = list.selected { output.selected = latest }
        let classes = list.classes.filter { $0.courseId == target.courseId }
        target.remaining = Dictionary(classes.map { ($0.classId, $0.remaining) }, uniquingKeysWith: { first, _ in first })
        target.checkedAt = now()

        // 已经在已选课程里（手动选上、上一轮确认慢了）：直接算成功
        if let hit = list.selected?.first(where: { $0.courseId == target.courseId && target.classIds.contains($0.classId) }) {
            succeed(&target, classId: hit.classId, output: &output, now: now,
                    text: String(localized: "「\(target.name)」\(hit.classId) 班已在已选课程里"))
            return false
        }

        // 按优先级取第一个有余量的课序号
        guard let candidate = target.classIds.lazy
            .compactMap({ id in classes.first { $0.classId == id && $0.hasSeat } })
            .first
        else { return false }
        output.logs.append((.info, String(localized: "「\(target.name)」\(candidate.classId) 班有余量 \(candidate.remaining)，提交选课")))

        // 换课：先退（仍在已选课程里才退）
        var dropped: SelectedCourse?
        if let drop = target.dropFirst,
           let current = list.selected?.first(where: { $0.courseId == drop.courseId && $0.classId == drop.classId }) {
            let report = try await selector.drop(current, planNumber: output.planNumber)
            if let latest = report.selected { output.selected = latest }
            switch report.outcome {
            case .dropped:
                dropped = current
                output.logs.append((.info, String(localized: "已退掉「\(current.name)」\(current.classId) 班")))
            case .closed(let notice):
                output.closedNotice = notice
                return true
            case .failed(let message):
                attention(&target, output: &output,
                          text: String(localized: "退掉「\(current.name)」失败：\(message)"))
                return false
            }
        }

        let report: CourseSelector.Report<CourseSelector.SelectOutcome>
        do {
            report = try await selector.select(candidate.ref, planNumber: output.planNumber)
        } catch {
            // 退掉旧课后提交出错：先把旧课选回来，再把错误交给调用方退避
            if let dropped { await rollback(dropped, target: &target, output: &output) }
            throw error
        }

        if let latest = report.selected { output.selected = latest }
        switch report.outcome {
        case .selected(let hit):
            let text = dropped.map { String(localized: "换课成功：退掉「\($0.name)」\($0.classId) 班，选上「\(target.name)」\(hit.classId) 班") }
                ?? String(localized: "选上「\(target.name)」\(hit.classId) 班（\(hit.statusName)）")
            succeed(&target, classId: hit.classId, output: &output, now: now, text: text)
            return false
        case .closed(let notice):
            output.closedNotice = notice
            if let dropped { await rollback(dropped, target: &target, output: &output) }
            return true
        case .failed(let message, let kind):
            output.logs.append((.warning, String(localized: "「\(target.name)」\(candidate.classId) 班没选上：\(message)")))
            if let dropped { await rollback(dropped, target: &target, output: &output) }
            if kind == .permanent, target.status.isActive {
                attention(&target, output: &output, text: message)
            }
            return false
        case .unconfirmed(let note):
            output.logs.append((.warning, String(localized: "「\(target.name)」\(candidate.classId) 班提交后未确认：\(note)")))
            if let dropped { await rollback(dropped, target: &target, output: &output) }
            return false
        }
    }

    /// 换课没成：把退掉的课选回来。选不回就停下这个目标、提醒用户（不再自动退别的课）。
    /// 放在非结构化 Task 里跑：用户中途停止抢课（取消循环）时也要把退掉的课选回来
    private func rollback(_ dropped: SelectedCourse, target: inout GrabTarget, output: inout RoundOutput) async {
        let selector = selector
        let plan = output.planNumber
        do {
            let report = try await Task { try await selector.select(dropped.ref, planNumber: plan) }.value
            if let latest = report.selected { output.selected = latest }
            if case .selected = report.outcome {
                output.logs.append((.info, String(localized: "已选回「\(dropped.name)」\(dropped.classId) 班")))
                return
            }
            let message: String
            switch report.outcome {
            case .selected: return
            case .closed(let notice): message = notice
            case .failed(let text, _): message = text
            case .unconfirmed(let note): message = note
            }
            attention(&target, output: &output,
                      text: String(localized: "已退掉「\(dropped.name)」\(dropped.classId) 班，但没能选回：\(message)"))
        } catch {
            attention(&target, output: &output,
                      text: String(localized: "已退掉「\(dropped.name)」\(dropped.classId) 班，选回时出错：\(error.localizedDescription)"))
        }
    }

    private func succeed(_ target: inout GrabTarget, classId: String, output: inout RoundOutput,
                         now: @Sendable () -> Date, text: String) {
        target.status = .succeeded(classId: classId, at: now())
        output.logs.append((.success, text))
        output.succeeded.append(target.courseId)
    }

    private func attention(_ target: inout GrabTarget, output: inout RoundOutput, text: String) {
        target.status = .needsAttention(text)
        output.logs.append((.failure, String(localized: "「\(target.name)」已停止：\(text)")))
        output.needsAttention.append(target.courseId)
    }
}

/// 轮询节奏：间隔可调（0.5–10 秒），限流与网络错误翻倍退避（封顶 30 秒），恢复后回到设定；
/// 选课未开放时低频检查
enum GrabPacing {
    static let intervals: [Double] = [0.5, 1, 2, 3, 5, 10]
    static let defaultInterval: Double = 1
    static let maxBackoff: Double = 30
    /// 选课未开放（如每天 22:00 后）时的检查间隔
    static let closedCheckInterval: Double = 15
    /// 连续登录失效几次后停止
    static let maxAuthFailures = 3

    static func clamp(_ interval: Double) -> Double {
        min(max(interval, intervals.first ?? 0.5), intervals.last ?? 10)
    }

    /// 出错后的下一次等待：在上一次退避（或设定间隔）基础上翻倍，封顶 30 秒
    static func backoff(after previous: Double?, interval: Double) -> Double {
        min(max((previous ?? interval) * 2, 2), maxBackoff)
    }
}
