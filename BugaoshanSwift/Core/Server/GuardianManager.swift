import Combine
import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// 电费守护状态管理器（M2）：
/// - 服务账号令牌（Keychain）与服务器地址（UserDefaults，支持自建）
/// - 云端样本同步：增量拉取写入本地 balance_records（图表/Widget 零改动）
/// - 本地采样策略：云端健康时不写本地（历史只来自云端），云端异常降级写入
/// - APNs 设备令牌注册
@MainActor
final class GuardianManager: ObservableObject {

    /// 云端样本新鲜窗口：2 个轮询周期 + 5 分钟缓冲（服务端默认 1h 轮询 → 2h05m）。
    /// 超窗即视为云端异常，本地查询恢复写入历史（冗余兜底）；
    /// 服务端通过 /v1/status 的 poll_interval_ms 告知周期，未知时按 1h 计
    nonisolated static func freshWindowMs(pollIntervalMs: Int64?) -> Int64 {
        let interval = pollIntervalMs ?? 60 * 60 * 1000
        return interval * 2 + 5 * 60 * 1000
    }

    private let secure: any SecureStore
    private let defaults: UserDefaults

    /// 守护房间键（schoolCode_regCode_unitCode_roomNo）：uploadWatch/sync 时记忆，
    /// 前台同步无需页面上下文即可定位同步目标
    private var watchedRoomKeyValue: String {
        get { defaults.string(forKey: "guardian_room_key") ?? "" }
        set { defaults.set(newValue, forKey: "guardian_room_key") }
    }
    /// 测试注入 StubURLProtocol 会话；生产(nil)用独立 ephemeral
    private let sessionOverride: URLSession?

    @Published private(set) var loggedIn = false
    @Published private(set) var status: GuardianClient.Status?
    @Published private(set) var syncing = false
    @Published private(set) var lastError: String?

    /// 最近一次得知云端最新样本时间（同步或状态接口刷新）
    private(set) var lastKnownCloudSampleTs: Int64?

    init(secure: any SecureStore = KeychainStore(), defaults: UserDefaults = .standard,
         session: URLSession? = nil) {
        self.secure = secure
        self.defaults = defaults
        self.sessionOverride = session
        Task { await restoreSession() }
    }

    // MARK: - 服务器地址（自建服务，App 不预置任何服务器）

    /// 服务器地址是否已配置（登录/同步的前置条件）
    var isServerConfigured: Bool { !serverURLString.isEmpty }

    var serverURLString: String {
        get { defaults.string(forKey: "guardian_server_url") ?? "" }
        set {
            var value = newValue.trimmingCharacters(in: .whitespaces)
            // 缺协议头时自动补 https（自建常见裸域名输入）
            if !value.isEmpty && !value.hasPrefix("http://") && !value.hasPrefix("https://") {
                value = "https://" + value
            }
            let old = defaults.string(forKey: "guardian_server_url") ?? ""
            guard value != old else { return }
            defaults.set(value, forKey: "guardian_server_url")
            // 换服务器：旧状态全部作废（状态/云端新鲜度属于旧服务器）；
            // 旧令牌会在下次状态刷新 401 时自动登出，重新登录即可
            status = nil
            lastError = nil
            lastKnownCloudSampleTs = nil
        }
    }

    var serverURL: URL? { URL(string: serverURLString) }

    // MARK: - 会话

    private func restoreSession() async {
        guard let token = await secure.read(Self.tokenKey), !token.isEmpty,
              serverURL != nil else { return }
        loggedIn = true
        await refreshStatus()
    }

    private static let tokenKey = "guardian_token"

    /// 已登录则返回带令牌的客户端
    var client: GuardianClient? {
        get async {
            guard let url = serverURL,
                  let token = await secure.read(Self.tokenKey),
                  !token.isEmpty else { return nil }
            return GuardianClient(baseURL: url, token: token, session: sessionOverride)
        }
    }

    /// 创高（校园跑）接口客户端：同一服务器与令牌，超时放宽到 60 秒——
    /// 上传账号、开始跑步、核对入库都要服务端同步走完创高上游请求
    var chingaoClient: GuardianClient? {
        get async {
            guard let url = serverURL,
                  let token = await secure.read(Self.tokenKey),
                  !token.isEmpty else { return nil }
            return GuardianClient(baseURL: url, token: token, session: sessionOverride, timeout: 60)
        }
    }

    /// 配对：保存服务器地址 + 配对令牌，并立即拉状态验证连通性与令牌有效性。
    /// 验证失败抛错（unauthorized = 令牌不匹配）；成功置 loggedIn。
    func configure(serverURL: String, token: String) async throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { throw GuardianClient.GuardianError.notConfigured }
        self.serverURLString = serverURL
        await secure.write(Self.tokenKey, trimmedToken)
        guard let url = self.serverURL else { throw GuardianClient.GuardianError.notConfigured }
        let client = GuardianClient(baseURL: url, token: trimmedToken, session: sessionOverride)
        do {
            let st = try await client.getStatus()
            loggedIn = true
            status = st
            lastKnownCloudSampleTs = st.lastSampleTs
            lastError = nil
        } catch let error as GuardianClient.GuardianError where error == .unauthorized {
            await secure.delete(Self.tokenKey)
            loggedIn = false
            throw error
        }
    }

    /// 断开连接（仅清本地令牌，服务器数据保留；配对令牌重填即恢复）
    func logout() async {
        await secure.delete(Self.tokenKey)
        loggedIn = false
        status = nil
        lastKnownCloudSampleTs = nil
    }

    /// 删除服务器全部数据并登出。删除失败（网络/令牌失效）抛错且保持连接，
    /// 不能静默登出——否则用户以为数据已删、实际仍留在服务器上
    func deleteAccount() async throws {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        try await client.deleteAccount()
        await logout()
    }

    // MARK: - 状态与同步

    func refreshStatus() async {
        guard let client = await client else { return }
        do {
            let st = try await client.getStatus()
            status = st
            lastKnownCloudSampleTs = st.lastSampleTs
            lastError = nil
        } catch let error as GuardianClient.GuardianError where error == .unauthorized {
            await logout()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 上传守护配置（房间绑定来自电费页 RoomBinding；cusNo/cusName 即学号/姓名）。
    /// PUT 会触发服务端 ForcePoll 立即查一次——立即刷新通常拿不到刚落库的样本，
    /// 追加一次延迟刷新让「最近采样」无需重进页面即可出现
    func uploadWatch(_ config: GuardianClient.WatchConfig) async throws {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        try await client.putWatch(config)
        // 与服务端同规则的房间键：schoolCode_regCode_unitCode_roomNo
        watchedRoomKeyValue = [config.schoolCode, config.regCode, config.unitCode, config.roomNo]
            .joined(separator: "_")
        await refreshStatus()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            await self?.refreshStatus()
        }
    }

    func uploadCredentials(scuUsername: String, scuPassword: String) async throws {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        try await client.putCredentials(scuUsername: scuUsername, scuPassword: scuPassword)
    }

    /// 增量同步云端样本到本地 balance_records（云端数据为准的核心落地点）。
    /// - 幂等插入：重复拉取不产生重复行（insertBalanceRecordIfAbsent）
    /// - 服务端数据回退检测：拉空且服务端 last_sample_ts 早于游标（服务器重建/换库）
    ///   时重置游标全量重拉——云端仍是权威，本地缺口自动补齐
    /// 返回本次新写入条数。
    @discardableResult
    func syncSamples(database: DatabaseService, roomKey: String? = nil, types: [Int] = [1, 2]) async -> Int {
        guard let client = await client, loggedIn else { return 0 }
        let room = roomKey ?? watchedRoomKeyValue
        guard !room.isEmpty else { return 0 }
        watchedRoomKeyValue = room
        syncing = true
        defer { syncing = false }
        var inserted = 0
        do {
            for type in types {
                let cursorKey = "guardian_sync_cursor_\(room)_\(type)"
                var cursor = Int64(defaults.double(forKey: cursorKey))
                var resp = try await client.getSamples(type: type, since: cursor)
                if cursor > 0, resp.samples.isEmpty,
                   let serverLatest = status?.lastSampleTs, serverLatest > 0, serverLatest < cursor {
                    cursor = 0
                    resp = try await client.getSamples(type: type, since: 0)
                }
                for sample in resp.samples where sample.roomKey == room {
                    let didInsert = try await database.insertBalanceRecordIfAbsent(BalanceRecord(
                        id: nil,
                        roomKey: sample.roomKey,
                        balanceType: sample.type,
                        timestamp: sample.ts,
                        balance: sample.balance,
                        price: sample.price
                    ))
                    if didInsert { inserted += 1 }
                }
                // 推进游标到本批最大 ts（含被过滤行：服务端只存本房间样本，
                // 按全部拉取推进避免每轮重复拉取）
                if let maxTs = resp.samples.map(\.ts).max() {
                    defaults.set(Double(maxTs), forKey: cursorKey)
                }
                lastKnownCloudSampleTs = max(lastKnownCloudSampleTs ?? 0,
                                             resp.samples.last?.ts ?? 0)
            }
            lastError = nil
            await refreshStatus()
        } catch let error as GuardianClient.GuardianError where error == .unauthorized {
            await logout()
        } catch {
            lastError = error.localizedDescription
        }
        return inserted
    }

    /// 前台同步：App 回到前台即增量拉取（无需进电费页），趋势图/小组件只要
    /// App 偶尔被打开就能持续拿到云端数据；未配置守护或未应用房间时为空操作
    func syncOnForeground(database: DatabaseService) async {
        guard loggedIn, !watchedRoomKeyValue.isEmpty else { return }
        _ = await syncSamples(database: database)
        await refreshStatus()
    }

    // MARK: - 本地采样策略

    /// 本地查询成功后是否写入历史：
    /// - 未开启守护 → 写（原有行为完全保留）
    /// - 已开启且云端样本新鲜（≤1h）→ 不写（历史只来自云端）
    /// - 已开启但云端缺失/过期/未知 → 写（冗余兜底；本地与云端样本同为真实读数，
    ///   云端恢复后两者在曲线上并存，无需清理）
    nonisolated static func shouldRecordLocalSample(
        guardianEnabled: Bool, lastKnownCloudSampleTs: Int64?, nowMs: Int64,
        freshWindowMs: Int64? = nil
    ) -> Bool {
        let freshWindow = freshWindowMs ?? GuardianManager.freshWindowMs(pollIntervalMs: nil)
        guard guardianEnabled else { return true }
        guard let cloudTs = lastKnownCloudSampleTs else { return true }
        return nowMs - cloudTs > freshWindow
    }

    /// 供电费页判定的便捷入口（新鲜窗口跟服务端实际轮询周期）
    func shouldRecordLocalSample(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        Self.shouldRecordLocalSample(
            guardianEnabled: loggedIn,
            lastKnownCloudSampleTs: lastKnownCloudSampleTs,
            nowMs: nowMs,
            freshWindowMs: GuardianManager.freshWindowMs(pollIntervalMs: status?.pollIntervalMs))
    }

    // MARK: - 推送

    /// 开启守护时申请通知权限并注册远程推送
    func enablePush() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// AppDelegate 回调：拿到 APNs 设备令牌后上报
    func didRegisterForRemoteNotifications(deviceToken: Data) async {
        guard let client = await client else { return }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        try? await client.putApnsToken(token)
    }
}
