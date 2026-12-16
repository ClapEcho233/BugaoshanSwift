import Combine
import CryptoKit
import Foundation
import SwiftUI

/// 守护状态管理器：
/// - 设备连接（docs/guardian-auth.md）：服务器只接受部署时配置的学号；首次连接验证统一认证密码，
///   再以 P-256 ECDH + HKDF-SHA256 为本机协商独立凭证。凭证与服务器地址、学号、设备标识、有效期
///   一起存 Keychain；服务器地址另存 UserDefaults 供设置页回显
/// - 云端样本同步：增量拉取写入本地 balance_records（图表/Widget 零改动）
/// - 本地采样策略：云端健康时不写本地（历史只来自云端），云端异常降级写入
/// - 通知：全部由服务器经 Bark 推送（App 不发本地通知）；这里读写通知设置、上传上课提醒用的课程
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
    /// 本机保存的统一认证密码（参数为学号；仅当保存的账号就是该学号时返回）：连接表单免输密码、到期前静默续期
    private let savedPassword: @Sendable (String) async -> String?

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
    /// 被动断开（凭证到期/被吊销、旧版令牌作废）的原因，未连接页据此提示；重新连接成功后清空
    @Published private(set) var disconnectReason: DisconnectReason?
    /// 当前连接（含凭证，仅内存与 Keychain）
    @Published private(set) var session: Session?

    /// 最近一次得知云端最新样本时间（同步或状态接口刷新）
    private(set) var lastKnownCloudSampleTs: Int64?
    /// 最近一次读到的通知设置里 Bark 是否已配置（「守护」页通知行回显；nil = 尚未读到）
    @Published private(set) var barkConfigured: Bool?
    /// 服务器版本早于 Bark 通知（没有 /v1/notify），「守护」页通知行提示更新镜像
    @Published private(set) var notifyUnsupported = false
    /// 上传课程进行中（前台同步与课表变动可能同时触发，只跑一个）；期间又有触发时结束后再跑一次
    private var courseSyncing = false
    private var courseSyncAgain = false

    private var restoreTask: Task<Void, Never>?
    /// 握手串行队列：同一安装实例的握手必须串行（docs/guardian-auth.md），后完成的才是服务器上的有效凭证
    private var handshakeQueue: Task<Void, Never>?
    /// 断开代次：握手期间用户断开/删除数据时，迟到的握手结果不得写回（同 ScuAuth 登出代次）
    private var sessionEpoch = 0

    init(secure: any SecureStore = KeychainStore(), defaults: UserDefaults = .standard,
         session: URLSession? = nil,
         savedPassword: @escaping @Sendable (String) async -> String? = { _ in nil }) {
        self.secure = secure
        self.defaults = defaults
        self.sessionOverride = session
        self.savedPassword = savedPassword
        let restore = Task { await restoreSession() }
        restoreTask = restore
        // 续期与状态拉取放在恢复之后另起：续期握手最长 75 秒，不能让等恢复的 client 调用方一起等
        Task {
            await restore.value
            await renewIfNeeded()
            await refreshStatus()
        }
    }

    // MARK: - 服务器地址（自建服务，App 不预置任何服务器）

    /// 服务器地址是否已配置（登录/同步的前置条件）
    var isServerConfigured: Bool { !serverURLString.isEmpty }

    var serverURLString: String {
        get { defaults.string(forKey: "guardian_server_url") ?? "" }
        set {
            let value = Self.normalizedServerURL(newValue)
            let old = defaults.string(forKey: "guardian_server_url") ?? ""
            guard value != old else { return }
            defaults.set(value, forKey: "guardian_server_url")
            // 换服务器：旧状态全部作废（状态/云端新鲜度属于旧服务器）；凭证与服务器绑定，地址不符即不再使用
            status = nil
            lastError = nil
            lastKnownCloudSampleTs = nil
            if session?.serverURL != value {
                loggedIn = false
            }
        }
    }

    var serverURL: URL? { URL(string: serverURLString) }

    /// 去空白；缺协议头时自动补 https（自建常见裸域名输入）
    nonisolated static func normalizedServerURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty && !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            value = "https://" + value
        }
        return value
    }

    // MARK: - 设备连接

    /// 本机与守护服务器协商出的连接（Keychain 存 JSON）
    struct Session: Codable, Equatable, Sendable {
        var serverURL: String
        var studentId: String
        var deviceId: String
        /// 协商凭证（Base64URL 无填充，Bearer）
        var credential: String
        /// 凭证到期时刻（UTC 毫秒，服务器给出，90 天）
        var expiresAt: Int64

        enum CodingKeys: String, CodingKey {
            case serverURL = "server_url"
            case studentId = "student_id"
            case deviceId = "device_id"
            case credential
            case expiresAt = "expires_at"
        }

        var expiresDate: Date { Date(timeIntervalSince1970: TimeInterval(expiresAt) / 1000) }
    }

    /// 被动断开的原因
    enum DisconnectReason: Equatable {
        /// 旧版静态配对令牌已作废（服务器改为学号验证 + 设备密钥协商）
        case legacyToken
        /// 本机凭证到期
        case expired
        /// 本机凭证被吊销：其他设备更新了统一认证密码、删除了服务器数据或移除了本机
        case revoked
    }

    private static let sessionKey = "guardian_session_v2"
    private static let deviceIdKey = "guardian_device_id"
    private static let legacyTokenKey = "guardian_token"
    nonisolated static let sessionKeyInfo = "BugaoshanGuardian/session/v1"
    /// 到期前多久开始静默续期
    nonisolated static let renewWindowMs: Int64 = 14 * 24 * 60 * 60 * 1000
    /// 静默续期最短间隔：保存的密码失效时，不能每次回到前台都拿错误密码去登录统一认证
    private static let renewRetryInterval: TimeInterval = 24 * 60 * 60
    /// 握手超时：服务器排队 + 统一认证登录（含验证码识别）最长 60 秒
    private static let handshakeTimeout: TimeInterval = 75

    private func restoreSession() async {
        if await secure.read(Self.legacyTokenKey) != nil {
            // 旧版配对令牌连不上新版服务器：清掉并提示重新连接（地址保留）
            await secure.delete(Self.legacyTokenKey)
            disconnectReason = .legacyToken
        }
        guard let raw = await secure.read(Self.sessionKey),
              let stored = try? JSONDecoder().decode(Session.self, from: Data(raw.utf8)) else { return }
        // 重装后 UserDefaults 清空而 Keychain 仍在：沿用连接里的地址
        if serverURLString.isEmpty {
            serverURLString = stored.serverURL
        }
        guard stored.serverURL == serverURLString, serverURL != nil else { return }
        session = stored
        loggedIn = true
    }

    /// 本安装实例的设备标识（UUID，Keychain 仅本机：重装沿用、换机/备份恢复不带走，同设备重连只轮换自己的凭证）
    private func loadDeviceId() async -> String {
        if let id = await secure.read(Self.deviceIdKey), !id.isEmpty { return id }
        let id = UUID().uuidString
        await secure.write(Self.deviceIdKey, id)
        return id
    }

    private func makeClient(timeout: TimeInterval = 15) -> GuardianClient? {
        guard let session, loggedIn, let url = URL(string: session.serverURL) else { return nil }
        return GuardianClient(
            baseURL: url, credential: session.credential, session: sessionOverride, timeout: timeout)
    }

    /// 已连接则返回带凭证的客户端（等冷启动恢复完成）
    var client: GuardianClient? {
        get async {
            await restoreTask?.value
            return makeClient()
        }
    }

    /// 创高（校园跑）接口客户端：同一服务器与凭证，超时放宽到 60 秒——
    /// 上传账号、开始跑步、核对入库都要服务端同步走完创高上游请求
    var chingaoClient: GuardianClient? {
        get async {
            await restoreTask?.value
            return makeClient(timeout: 60)
        }
    }

    /// 守护服务器抢课（/v1/xk）接口客户端：同一服务器与凭证，默认超时
    var courseGrabClient: GuardianClient? {
        get async {
            await restoreTask?.value
            return makeClient()
        }
    }

    /// 本机保存的、属于该学号的统一认证密码（连接表单据此决定是否需要手输）
    func hasSavedPassword(for studentId: String) async -> Bool {
        await savedPassword(studentId) != nil
    }

    /// 连接：学号检查 → 握手（服务器验证统一认证密码）→ 派生凭证 → 状态确认 → 存 Keychain。
    /// password 为 nil 时用本机保存的同学号密码。失败抛错且不改动已有连接（服务器同样不改动）
    func connect(serverURL: String, studentId: String, password: String? = nil) async throws {
        let address = Self.normalizedServerURL(serverURL)
        let epoch = sessionEpoch
        var secret = password
        if secret == nil { secret = await savedPassword(studentId) }
        // 没有可用密码（未保存且未输入）按密码未通过处理，界面据此显示密码输入框
        guard let secret, !secret.isEmpty else { throw GuardianClient.GuardianError.passwordRejected }
        try await serialized {
            if self.session?.serverURL != address { self.serverURLString = address }
            guard let url = URL(string: address) else { throw GuardianClient.GuardianError.notConfigured }
            let result = try await self.handshake(
                url: url, address: address, studentId: studentId, password: secret)
            // 握手期间断开或删除了数据：结果作废（服务器上的这条凭证到期自然失效）
            guard epoch == self.sessionEpoch else { return }
            await self.adopt(result.session, status: result.status)
        }
    }

    /// 更新统一认证密码（修改校园密码后）：用新密码重新握手。服务器验证通过后更新加密保存的密码，
    /// 并吊销其他设备的连接，只保留本机这次的新凭证
    func updatePassword(_ password: String) async throws {
        guard let session else { throw GuardianClient.GuardianError.notConfigured }
        try await connect(serverURL: session.serverURL, studentId: session.studentId, password: password)
    }

    /// 凭证到期前 14 天内静默续期：用本机保存的同学号密码重新握手（密码未变时服务器不再登录统一认证，
    /// 只轮换本机凭证）。没有保存密码或续期失败时保持现状，24 小时内不再重试，到期后 401 再提示重新连接
    func renewIfNeeded(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async {
        guard let session, session.expiresAt - nowMs < Self.renewWindowMs else { return }
        let lastAttempt = defaults.double(forKey: "guardian_renew_attempt_at")
        let now = TimeInterval(nowMs) / 1000
        guard now - lastAttempt >= Self.renewRetryInterval,
              let password = await savedPassword(session.studentId) else { return }
        defaults.set(now, forKey: "guardian_renew_attempt_at")
        try? await connect(serverURL: session.serverURL, studentId: session.studentId, password: password)
    }

    private func serialized(_ body: @escaping @MainActor () async throws -> Void) async throws {
        let previous = handshakeQueue
        let task = Task { @MainActor in
            await previous?.value
            try await body()
        }
        handshakeQueue = Task { _ = try? await task.value }
        try await task.value
    }

    private struct HandshakeResult {
        var session: Session
        /// nil = 确认状态时网络失败（凭证已被服务器接受，照常保存）
        var status: GuardianClient.Status?
        var statusError: String?
    }

    private func handshake(url: URL, address: String, studentId: String, password: String) async throws -> HandshakeResult {
        let open = GuardianClient(baseURL: url, session: sessionOverride, timeout: Self.handshakeTimeout)
        // 先单独核对学号（不带密码），学号不符时密码不出本机
        try await open.checkStudent(studentId)
        let deviceId = await loadDeviceId()
        // 临时私钥只在内存，用完即弃
        let privateKey = P256.KeyAgreement.PrivateKey()
        let response = try await open.connect(
            studentId: studentId, password: password, deviceId: deviceId,
            clientPublicKey: privateKey.publicKey.x963Representation.base64EncodedString())
        let credential = try Self.deriveCredential(
            privateKey: privateKey, serverPublicKey: response.serverPublicKey, studentId: studentId)
        let session = Session(
            serverURL: address, studentId: studentId, deviceId: deviceId,
            credential: credential, expiresAt: response.expiresAt)
        // 用派生凭证拉一次状态，确认双方派生结果一致后再标为已连接
        do {
            let status = try await GuardianClient(baseURL: url, credential: credential, session: sessionOverride)
                .getStatus()
            return HandshakeResult(session: session, status: status)
        } catch GuardianClient.GuardianError.unauthorized {
            throw GuardianClient.GuardianError.keyAgreementFailed
        } catch {
            return HandshakeResult(session: session, status: nil, statusError: error.localizedDescription)
        }
    }

    private func adopt(_ new: Session, status: GuardianClient.Status?, statusError: String? = nil) async {
        if let data = try? JSONEncoder().encode(new), let json = String(data: data, encoding: .utf8) {
            await secure.write(Self.sessionKey, json)
        }
        session = new
        loggedIn = true
        disconnectReason = nil
        if let status {
            self.status = status
            lastKnownCloudSampleTs = status.lastSampleTs
            lastError = nil
        } else {
            lastError = statusError
        }
    }

    /// 由己方临时私钥与服务器临时公钥派生连接凭证（与服务端 handleConnect 同算法）：
    /// Z = ECDH(P-256)；HKDF-SHA256(IKM = Z, salt = UTF-8(学号), info = sessionKeyInfo) 取 32 字节；Base64URL 无填充
    nonisolated static func deriveCredential(
        privateKey: P256.KeyAgreement.PrivateKey, serverPublicKey: String, studentId: String
    ) throws -> String {
        guard let raw = Data(base64Encoded: serverPublicKey),
              let publicKey = try? P256.KeyAgreement.PublicKey(x963Representation: raw),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: publicKey) else {
            throw GuardianClient.GuardianError.keyAgreementFailed
        }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(studentId.utf8),
            sharedInfo: Data(sessionKeyInfo.utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func clearSession() async {
        sessionEpoch += 1
        await secure.delete(Self.sessionKey)
        session = nil
        loggedIn = false
        status = nil
        lastError = nil
        lastKnownCloudSampleTs = nil
        barkConfigured = nil
        notifyUnsupported = false
        // 重新连接（可能是另一台服务器）后重新上传课程
        defaults.removeObject(forKey: "guardian_course_sync_fingerprint")
    }

    /// 服务器 401：仅当出错请求用的仍是当前凭证时才断开（续期刚换了凭证时，旧请求的 401 不算数）
    private func handleUnauthorized(credential: String?) async {
        guard let current = session, current.credential == credential else { return }
        let expired = current.expiresAt <= Int64(Date().timeIntervalSince1970 * 1000)
        await clearSession()
        disconnectReason = expired ? .expired : .revoked
    }

    /// 断开连接：先清本机（界面立即回到未连接），再在后台尽力吊销服务器上的本机凭证，不让退出登录等调用方等网络；
    /// 吊销失败不影响（凭证随本机删除已无人持有，到期自然失效，也可在其他设备上移除）。服务器上的守护照常运行
    func disconnect() async {
        let client = makeClient()
        let deviceId = session?.deviceId
        await clearSession()
        disconnectReason = nil
        if let client, let deviceId {
            Task { try? await client.revokeSession(deviceId: deviceId) }
        }
    }

    /// 统一认证切换到其他学号：停止使用原学号的守护连接（吊销本机并断开）
    func scuAccountChanged(to studentId: String) async {
        await restoreTask?.value
        guard let session, session.studentId != studentId else { return }
        await disconnect()
    }

    /// 删除服务器全部数据（服务器同时吊销全部设备连接）并断开。删除失败（网络/凭证失效）抛错且保持连接，
    /// 不能静默断开——否则用户以为数据已删、实际仍留在服务器上
    func deleteAccount() async throws {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        try await client.deleteAccount()
        await clearSession()
    }

    // MARK: - 设备

    /// 本学号已连接的设备
    func listDevices() async throws -> [GuardianClient.DeviceSession] {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        do {
            return try await client.listSessions()
        } catch GuardianClient.GuardianError.unauthorized {
            await handleUnauthorized(credential: client.credential)
            throw GuardianClient.GuardianError.unauthorized
        }
    }

    /// 移除其他设备的连接（移除本机走 disconnect）
    func revokeDevice(_ deviceId: String) async throws {
        if deviceId == session?.deviceId {
            await disconnect()
            return
        }
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        do {
            try await client.revokeSession(deviceId: deviceId)
        } catch GuardianClient.GuardianError.unauthorized {
            await handleUnauthorized(credential: client.credential)
            throw GuardianClient.GuardianError.unauthorized
        }
    }

    // MARK: - 状态与同步

    func refreshStatus() async {
        // 不等 restoreTask：冷启动恢复流程自己会调用本方法
        guard let client = makeClient() else { return }
        do {
            let st = try await client.getStatus()
            status = st
            lastKnownCloudSampleTs = st.lastSampleTs
            lastError = nil
        } catch GuardianClient.GuardianError.unauthorized {
            await handleUnauthorized(credential: client.credential)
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
            if inserted > 0 {
                WidgetUpdateService.reload(WidgetUpdateService.Kind.electricity)
            }
            await refreshStatus()
        } catch GuardianClient.GuardianError.unauthorized {
            await handleUnauthorized(credential: client.credential)
        } catch {
            lastError = error.localizedDescription
        }
        return inserted
    }

    /// 前台同步：App 回到前台即增量拉取（无需进电费页），趋势图/小组件只要
    /// App 偶尔被打开就能持续拿到云端数据；未配置守护或未应用房间时为空操作
    func syncOnForeground(database: DatabaseService) async {
        await renewIfNeeded()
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

    // MARK: - 通知（Bark）

    /// 最近一次读到的「上课提醒」开关（前台/课表变动时据此决定是否上传课程；未读到时按服务端默认开启）
    private var courseRemindersEnabled: Bool {
        get { defaults.object(forKey: "guardian_notify_course_enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "guardian_notify_course_enabled") }
    }

    private func remember(_ overview: NotifyOverview) {
        notifyUnsupported = false
        barkConfigured = overview.settings.bark.isConfigured
        courseRemindersEnabled = overview.settings.categories.course
    }

    /// 带 401 处理的通知接口调用
    private func notifyCall<T>(_ body: (GuardianClient) async throws -> T) async throws -> T {
        guard let client = await client else { throw GuardianClient.GuardianError.notConfigured }
        do {
            return try await body(client)
        } catch GuardianClient.GuardianError.unauthorized {
            await handleUnauthorized(credential: client.credential)
            throw GuardianClient.GuardianError.unauthorized
        }
    }

    func notifyOverview() async throws -> NotifyOverview {
        let overview = try await notifyCall { try await $0.notifyOverview() }
        remember(overview)
        return overview
    }

    func saveNotifySettings(_ settings: NotifySettings) async throws -> NotifyOverview {
        let overview = try await notifyCall { try await $0.putNotifySettings(settings) }
        remember(overview)
        return overview
    }

    func sendTestNotification(bark: NotifySettings.Bark?, kind: NotifyTestKind? = nil) async throws {
        try await notifyCall { try await $0.testNotify(bark: bark, kind: kind) }
    }

    /// 「守护」页通知行的 Bark 状态（旧服务器没有该接口时标记需更新，其他失败静默）
    func refreshNotifySummary() async {
        do {
            _ = try await notifyOverview()
        } catch GuardianClient.GuardianError.unsupported {
            notifyUnsupported = true
        } catch {}
    }

    /// 报名或取消报名综测活动后请服务器尽快查询：新报的签到时段开始时就能提醒，取消的不再提醒（失败静默）
    func refreshQeReminders() async {
        guard loggedIn else { return }
        _ = try? await notifyCall { try await $0.refreshQeReminders() }
    }

    /// 把当前课表的未来课程上传给服务器（上课提醒）。课表与配置不变时 12 小时内不重复上传；
    /// force = 设置页里刚打开上课提醒或手动同步。返回上传的节数，未上传返回 nil
    @discardableResult
    func syncCourseReminders(database: DatabaseService, force: Bool = false) async -> Int? {
        guard loggedIn, force || courseRemindersEnabled, let session else { return nil }
        guard !courseSyncing else {
            courseSyncAgain = true
            return nil
        }
        courseSyncing = true
        defer {
            courseSyncing = false
            if courseSyncAgain {
                courseSyncAgain = false
                Task { await self.syncCourseReminders(database: database) }
            }
        }
        let config = await database.getScheduleConfig()
        let courses = config == nil ? [] : await database.getCourses()
        let fingerprint = Self.courseFingerprint(session: session, config: config, courses: courses)
        let lastAt = defaults.double(forKey: "guardian_course_sync_at")
        let now = Date()
        guard force || fingerprint != defaults.string(forKey: "guardian_course_sync_fingerprint")
                || now.timeIntervalSince1970 - lastAt > 12 * 60 * 60 else { return nil }
        let entries = config.map { CourseReminderPlanner.entries(config: $0, courses: courses, now: now) } ?? []
        do {
            let count = try await notifyCall {
                try await $0.putCourseReminders(scheduleName: config?.semesterName ?? "", entries: entries)
            }
            defaults.set(fingerprint, forKey: "guardian_course_sync_fingerprint")
            defaults.set(now.timeIntervalSince1970, forKey: "guardian_course_sync_at")
            return count
        } catch {
            return nil
        }
    }

    /// 课表输入的摘要（服务器、学号 + 课表配置与课程）：只看输入不看「此刻之后」的结果，
    /// 时间推移本身不会触发重新上传
    nonisolated static func courseFingerprint(session: Session, config: ScheduleConfig?, courses: [Course]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = Data("\(session.serverURL)|\(session.studentId)|".utf8)
        data.append((try? encoder.encode(config)) ?? Data())
        data.append((try? encoder.encode(courses)) ?? Data())
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
