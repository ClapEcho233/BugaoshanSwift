import Foundation
import Combine

// MARK: - 自动签到签退（docs/notes/ccyl-signing.md）
//
// 机制要点（H5 signing 页逆向结论）：
// - 签到/签退 = POST /app/activity/{sign-in,sign-out}-act，body {id, lon, lat}，
//   lon/lat 为 gcj02 明文数字；二维码是静态 URL，无 nonce——时间窗完全由服务端把关。
// - 提交活动自身坐标（list-mine 返回 activityLon/activityLat）即可确定性通过距离校验。
// - 前端不做任何校验；业务失败信封 {code!=0, msg}，"已签到/已签退"类 msg 视为终态。

/// 单活动的自动签状态（UserDefaults JSON 持久化）
struct CcylSignRecord: Codable, Equatable, Sendable {
    var signInDone = false
    var signInAt: Date?
    var signOutDone = false
    var signOutAt: Date?
    /// 最近一次失败信息（成功后清除；供 UI 展示）
    var lastError: String?
    var lastSignInAttempt: Date?
    var lastSignOutAttempt: Date?

    init() {}
}

/// 活动时间解析（list-mine 的 startTime/endTime 兼容多种形态）
enum CcylSignDate {

    /// 支持：epoch 秒(10位)/毫秒(13位) 数字串、yyyy-MM-dd[ H:m[:s]]、yyyy/M/d[ H:m[:s]]
    /// 服务器给的是北京钟面时间：按北京时区换算成绝对时刻（设备不在东八区时也正确）。
    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if s.allSatisfy(\.isNumber) {
            if s.count == 13, let ms = Double(s) { return Date(timeIntervalSince1970: ms / 1000) }
            if s.count == 10, let sec = Double(s) { return Date(timeIntervalSince1970: sec) }
            return nil
        }
        var datePart = s
        var timePart = ""
        if let sp = s.firstIndex(where: { $0 == " " || $0 == "T" }) {
            datePart = String(s[s.startIndex..<sp])
            timePart = String(s[s.index(after: sp)...])
        }
        let d = datePart.split(whereSeparator: { $0 == "-" || $0 == "/" })
        guard d.count == 3, let y = Int(d[0]), let mo = Int(d[1]), let da = Int(d[2]) else { return nil }
        var h = 0, mi = 0, sec = 0
        if !timePart.isEmpty {
            let t = timePart.split(separator: ":")
            guard let hh = Int(t[0]) else { return nil }
            h = hh
            mi = t.count > 1 ? (Int(t[1]) ?? 0) : 0
            sec = t.count > 2 ? (Int(t[2]) ?? 0) : 0
        }
        var comps = DateComponents()
        comps.year = y; comps.month = mo; comps.day = da
        comps.hour = h; comps.minute = mi; comps.second = sec
        comps.timeZone = BeijingTime.timeZone
        return BeijingTime.calendar.date(from: comps)
    }
}

/// 纯决策器：list-mine 活动 + 本地状态 + 当前时间 → 待执行动作。
/// 无 IO、无状态，单测直接覆盖（时间窗/节流/开关字段/坐标有效性）。
enum CcylAutoSignPlanner {

    enum Kind: Equatable, Sendable {
        case signIn, signOut
    }

    struct Action: Equatable, Sendable {
        var kind: Kind
        var activityId: String
        var lon: Double
        var lat: Double
    }

    struct Policy: Sendable {
        /// 同一活动同一动作的重试间隔（秒）
        var retryInterval: TimeInterval = 90
        /// 签退窗口：endTime 起至此宽限期内可签退（服务端实际窗口未实测，取宽松值）
        var signOutCloseGrace: TimeInterval = 6 * 3600
        static let standard = Policy()
    }

    static func plan(
        activities: [CyclActivity],
        records: [String: CcylSignRecord],
        now: Date,
        policy: Policy = .standard
    ) -> [Action] {
        var actions: [Action] = []
        for activity in activities {
            // 签到/签退需要活动场次 ID（list-mine 均返回 activityId；缺失则跳过）
            guard let activityId = activity.activityId, !activityId.isEmpty else { continue }
            // 坐标：活动自身 gcj02 坐标（明文提交即通过服务端距离校验）；无效则不发起
            guard let lon = Double(activity.activityLon ?? ""),
                  let lat = Double(activity.activityLat ?? ""),
                  !(lon == 0 && lat == 0) else { continue }

            let record = records[activityId] ?? CcylSignRecord()
            let start = CcylSignDate.parse(activity.startTime)
            let end = CcylSignDate.parse(activity.endTime)

            // 签到：startTime ≤ now ≤ endTime（endTime 缺失则不封顶），未完成 + 节流
            if activity.isSignIn == "1", !record.signInDone, let start, now >= start,
               end.map({ now <= $0 }) ?? true,
               throttled(record.lastSignInAttempt, now: now, policy: policy) == false {
                actions.append(Action(kind: .signIn, activityId: activityId, lon: lon, lat: lat))
            }
            // 签退：endTime ≤ now ≤ endTime+宽限（与签到独立——用户可能线下已签到）
            if activity.isSignOut == "1", !record.signOutDone, let end,
               now >= end, now <= end + policy.signOutCloseGrace,
               throttled(record.lastSignOutAttempt, now: now, policy: policy) == false {
                actions.append(Action(kind: .signOut, activityId: activityId, lon: lon, lat: lat))
            }
        }
        return actions
    }

    private static func throttled(_ last: Date?, now: Date, policy: Policy) -> Bool {
        guard let last else { return false }
        return now.timeIntervalSince(last) < policy.retryInterval
    }

    /// 服务端"已签到/已签退"类文案 → 终态（目标已达成，停止重试并记成功）
    static func isTerminalMessage(_ msg: String) -> Bool {
        let hints = ["已签到", "已签退", "已经签到", "已经签退", "重复签到", "重复签退", "请勿重复"]
        return hints.contains { msg.contains($0) }
    }
}

/// 自动签到签退调度器（前台轮询 + 手动触发；见 docs/notes/ccyl-signing.md 第 6 节）
@MainActor
final class CcylAutoSignManager: ObservableObject {

    @Published private(set) var enabled = false
    @Published private(set) var records: [String: CcylSignRecord] = [:]
    @Published private(set) var isEvaluating = false
    /// 最近一轮自动执行摘要（无动作/拉取失败为 nil）
    @Published private(set) var lastSummary: String?

    private let api: CcylApiService
    private let defaults: DefaultsStore
    private let log: AuthLogger
    private var pollTask: Task<Void, Never>?
    private var restored = false

    /// 轮询周期（秒）；实际重试节流由 Planner 的 retryInterval 控制
    private static let pollInterval: UInt64 = 60

    init(api: CcylApiService, defaults: DefaultsStore = UserDefaultsStore(), log: AuthLogger = .shared) {
        self.api = api
        self.defaults = defaults
        self.log = log
    }

    // MARK: - 手动签到/签退（详情页全流程展示用）

    struct ManualSignOutcome: Equatable, Sendable {
        var kind: CcylAutoSignPlanner.Kind
        /// code==0 成功，或"已签到"类终态文案（视为达成）
        var success: Bool
        /// 终态（服务端已记录，无需重试）
        var terminal: Bool
        var message: String
        var elapsedMs: Int
    }

    /// 手动签到：同步更新 records（列表卡片徽标同源）并持久化。
    /// 不做节流/时间窗判定（用户主动点击，服务端最终把关）。
    func manualSignIn(activityId: String, lon: Double, lat: Double) async -> ManualSignOutcome {
        await manualSign(.signIn, activityId: activityId, lon: lon, lat: lat)
    }

    func manualSignOut(activityId: String, lon: Double, lat: Double) async -> ManualSignOutcome {
        await manualSign(.signOut, activityId: activityId, lon: lon, lat: lat)
    }

    private func manualSign(
        _ kind: CcylAutoSignPlanner.Kind, activityId: String, lon: Double, lat: Double
    ) async -> ManualSignOutcome {
        await ensureRestored()
        let start = Date()
        do {
            let msg: String
            switch kind {
            case .signIn: msg = try await api.signInActivity(activityId: activityId, lon: lon, lat: lat)
            case .signOut: msg = try await api.signOutActivity(activityId: activityId, lon: lon, lat: lat)
            }
            let outcome = ManualSignOutcome(
                kind: kind, success: true, terminal: false,
                message: msg, elapsedMs: Int(Date().timeIntervalSince(start) * 1000)
            )
            records[activityId] = Self.updatedRecord(records[activityId], outcome: outcome)
            persistRecords()
            lastSummary = "手动\(kind == .signIn ? "签到" : "签退")成功（\(Self.checkTimeFormatter.string(from: Date()))）"
            log.i("CcylAutoSign", "手动[\(activityId)] \(kind == .signIn ? "签到" : "签退")成功")
            return outcome
        } catch {
            let outcome = Self.classifyFailure(
                kind, error: error, elapsedMs: Int(Date().timeIntervalSince(start) * 1000)
            )
            records[activityId] = Self.updatedRecord(records[activityId], outcome: outcome)
            persistRecords()
            if outcome.success {
                log.i("CcylAutoSign", "手动[\(activityId)] 终态: \(outcome.message)")
            } else {
                log.w("CcylAutoSign", "手动[\(activityId)] 失败: \(outcome.message)")
            }
            return outcome
        }
    }

    /// 绑定账号展示（详情页流程第③步）。冷启动恢复的是占位用户
    /// （realname 等下次真实登录才填充），字段链兜底避免空串。
    func accountLabel() async -> String? {
        guard let user = await api.auth.user() else { return nil }
        let name = !user.realname.isEmpty ? user.realname
            : (!user.userName.isEmpty ? user.userName : "已绑定账号（信息待刷新）")
        let org = user.orgName.isEmpty ? "" : "（\(user.orgName)）"
        return "\(name)\(org)"
    }

    /// 结果分类（纯函数，单测覆盖）：业务失败里"已签到"类文案 → 成功终态；
    /// 其他 → 失败（可重试）；网络/认证错误 → 失败。
    nonisolated static func classifyFailure(
        _ kind: CcylAutoSignPlanner.Kind, error: Error, elapsedMs: Int
    ) -> ManualSignOutcome {
        if case let CcylError.general(msg) = error {
            let terminal = CcylAutoSignPlanner.isTerminalMessage(msg)
            return ManualSignOutcome(kind: kind, success: terminal, terminal: terminal, message: msg, elapsedMs: elapsedMs)
        }
        let msg: String
        if case let SCUError.unauthenticated(m) = error {
            msg = "登录已过期且自动重登失败：\(m)"
        } else if let localized = error as? LocalizedError, let desc = localized.errorDescription {
            msg = desc
        } else {
            msg = "\(error)"
        }
        return ManualSignOutcome(kind: kind, success: false, terminal: false, message: msg, elapsedMs: elapsedMs)
    }

    /// 手动结果落到记录（纯函数，单测覆盖）：成功/终态 → done + 时间戳；
    /// 失败 → lastError（保留旧 done 状态不动）。
    nonisolated static func updatedRecord(_ record: CcylSignRecord?, outcome: ManualSignOutcome) -> CcylSignRecord {
        var r = record ?? CcylSignRecord()
        if outcome.success {
            switch outcome.kind {
            case .signIn: r.signInDone = true; r.signInAt = Date()
            case .signOut: r.signOutDone = true; r.signOutAt = Date()
            }
            r.lastError = nil
        } else {
            r.lastError = outcome.message
            switch outcome.kind {
            case .signIn: r.lastSignInAttempt = Date()
            case .signOut: r.lastSignOutAttempt = Date()
            }
        }
        return r
    }

    // MARK: - 开关与生命周期

    func setEnabled(_ on: Bool) async {
        await ensureRestored()
        guard enabled != on else { return }
        enabled = on
        await defaults.setString(StorageKeys.ccylAutoSignEnabled, on ? "1" : nil)
        if on {
            startPolling()
        } else {
            stopPolling()
        }
    }

    /// 冷启动恢复（AppEnvironment.bootstrap / 页面 task 调用；幂等）
    func startIfNeeded() async {
        await ensureRestored()
        if enabled {
            startPolling()
        }
    }

    private func ensureRestored() async {
        guard !restored else { return }
        restored = true
        enabled = await defaults.string(StorageKeys.ccylAutoSignEnabled) == "1"
        if let json = await defaults.string(StorageKeys.ccylAutoSignRecords),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: CcylSignRecord].self, from: data) {
            records = decoded
        }
    }

    private func persistRecords() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        let json = String(data: data, encoding: .utf8)
        Task { await defaults.setString(StorageKeys.ccylAutoSignRecords, json) }
    }

    // MARK: - 轮询（仅前台活跃时由 Timer 驱动；App 进后台由系统挂起，恢复后自然继续）

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !Task.isCancelled else { return }
                await self.evaluateNow()
                try? await Task.sleep(for: .seconds(Self.pollInterval))
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - 执行

    /// 拉取 list-mine → 决策 → 逐个执行签到/签退 → 持久化。
    /// 单飞（isEvaluating）；手动触发与轮询共用。
    func evaluateNow() async {
        guard !isEvaluating else { return }
        isEvaluating = true
        defer { isEvaluating = false }
        await ensureRestored()

        var activities: [CyclActivity] = []
        do {
            var page = 1
            while page <= 5 {
                let batch = try await api.getMyActivities(pageNum: page)
                activities += batch
                if batch.count < 10 { break }
                page += 1
            }
        } catch let error as SCUError {
            // 未绑定/登录失效：停轮询（避免 401 循环），开关保留
            if case .unauthenticated = error {
                log.w("CcylAutoSign", "未登录，暂停自动签轮询")
                stopPolling()
            } else {
                log.w("CcylAutoSign", "list-mine 拉取失败: \(error.localizedDescription)")
            }
            return
        } catch {
            log.w("CcylAutoSign", "list-mine 拉取失败: \(error.localizedDescription)")
            return
        }

        let actions = CcylAutoSignPlanner.plan(activities: activities, records: records, now: Date())
        guard !actions.isEmpty else {
            lastSummary = "已检查（\(Self.checkTimeFormatter.string(from: Date()))）：暂无可自动执行的签到/签退"
            return
        }

        var signed = 0
        var signedOut = 0
        for action in actions {
            // 发起即记尝试时刻（节流以发起为准）
            var record = records[action.activityId] ?? CcylSignRecord()
            switch action.kind {
            case .signIn: record.lastSignInAttempt = Date()
            case .signOut: record.lastSignOutAttempt = Date()
            }
            records[action.activityId] = record

            do {
                let msg: String
                switch action.kind {
                case .signIn:
                    msg = try await api.signInActivity(activityId: action.activityId, lon: action.lon, lat: action.lat)
                case .signOut:
                    msg = try await api.signOutActivity(activityId: action.activityId, lon: action.lon, lat: action.lat)
                }
                switch action.kind {
                case .signIn:
                    record.signInDone = true; record.signInAt = Date(); record.lastError = nil
                    signed += 1
                case .signOut:
                    record.signOutDone = true; record.signOutAt = Date(); record.lastError = nil
                    signedOut += 1
                }
                records[action.activityId] = record
                log.i("CcylAutoSign", "[\(action.activityId)] \(action.kind == .signIn ? "签到" : "签退")成功: \(msg)")
            } catch let error as CcylError {
                // 业务失败：终态文案（已签到等）视为达成；否则记 lastError 待下轮重试
                if case .general(let m) = error {
                    if CcylAutoSignPlanner.isTerminalMessage(m) {
                        switch action.kind {
                        case .signIn: record.signInDone = true; record.signInAt = Date()
                        case .signOut: record.signOutDone = true; record.signOutAt = Date()
                        }
                        record.lastError = nil
                        log.i("CcylAutoSign", "[\(action.activityId)] \(action.kind == .signIn ? "签到" : "签退")终态: \(m)")
                    } else {
                        record.lastError = m
                        log.w("CcylAutoSign", "[\(action.activityId)] \(action.kind == .signIn ? "签到" : "签退")失败: \(m)")
                    }
                    records[action.activityId] = record
                }
            } catch {
                record.lastError = error.localizedDescription
                records[action.activityId] = record
                log.w("CcylAutoSign", "[\(action.activityId)] 网络异常: \(error.localizedDescription)")
            }
        }
        persistRecords()

        // 执行摘要（含时间戳，给「立即检查」可见反馈；动态串，UI 侧 Text(verbatim:) 展示）
        let failed = actions.count - signed - signedOut
        var parts: [String] = []
        if signed > 0 { parts.append("签到 \(signed) 项") }
        if signedOut > 0 { parts.append("签退 \(signedOut) 项") }
        if failed > 0 { parts.append("\(failed) 项失败待重试（见列表）") }
        let stamp = Self.checkTimeFormatter.string(from: Date())
        lastSummary = "已检查（\(stamp)）：\(parts.joined(separator: "，"))"
    }

    static let checkTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()
}
