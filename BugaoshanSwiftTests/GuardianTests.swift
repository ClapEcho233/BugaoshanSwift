import CryptoKit
import Foundation
import XCTest
@testable import BugaoshanSwift

/// 守护测试：设备连接（学号检查 → 握手 → ECDH/HKDF 派生，与 Go 服务端同向量）、凭证失效/续期/断开、
/// 本地采样策略真值表、API 客户端编解码（StubURLProtocol）、云端样本同步落库与游标推进。
final class GuardianTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    /// 写入一条已连接的会话（等同握手成功后 Keychain 里的内容）
    private func seedSession(
        _ secure: InMemorySecureStore, defaults: UserDefaults, credential: String = "tok",
        studentId: String = "2023141460000", deviceId: String = "device-1",
        expiresAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000) + 60 * 24 * 60 * 60 * 1000
    ) async {
        defaults.set("https://guardian.example", forKey: "guardian_server_url")
        let session = GuardianManager.Session(
            serverURL: "https://guardian.example", studentId: studentId, deviceId: deviceId,
            credential: credential, expiresAt: expiresAt)
        let json = String(data: try! JSONEncoder().encode(session), encoding: .utf8)!
        await secure.write("guardian_session_v2", json)
        await secure.write("guardian_device_id", deviceId)
    }

    @MainActor
    func testSyncIdempotentAndResetsCursorOnServerDataLoss() async throws {
        let defaults = UserDefaults(suiteName: "guardian-reset-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        await seedSession(secure, defaults: defaults)

        // 状态端点：服务端最新样本时间（第二次同步时服务端已重建，只剩旧样本 500）
        var serverLatest: Int64 = 2000
        var samplesBody = """
        {"samples":[{"room_key":"R","type":1,"ts":1000,"balance":10,"price":0.5},
                    {"room_key":"R","type":1,"ts":2000,"balance":11,"price":0.5}],
         "server_time":2999}
        """
        StubURLProtocol.handler = { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/v1/status") {
                let body = #"{"active":true,"watch_configured":true,"credentials_set":true,"last_sample_ts":\#(serverLatest),"last_error":"","session_state":"ok","threshold":20,"poll_interval_ms":3600000}"#
                return (200, ["Content-Type": "application/json"], Data(body.utf8))
            }
            if url.contains("/v1/samples") {
                return (200, ["Content-Type": "application/json"], Data(samplesBody.utf8))
            }
            return nil
        }

        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        _ = await manager.client
        let database = DatabaseService()
        let tmp = NSTemporaryDirectory() + "guardian-reset-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try await database.open(atPath: tmp)

        // 第一次同步：2 条入库，游标推进到 2000
        let first = await manager.syncSamples(database: database, roomKey: "R", types: [1])
        XCTAssertEqual(first, 2)
        XCTAssertEqual(defaults.double(forKey: "guardian_sync_cursor_R_1"), 2000)

        // 第二次同步：服务端重建（只剩 ts=500 的样本，last_sample_ts=500 < 游标 2000）
        // → 拉空 → 检测回退 → since=0 重拉；已有行不重复插入（幂等），新行 1 条；
        // 本地 1000/2000 历史保留（云端只作为增量权威，不做破坏性删除）
        serverLatest = 500
        samplesBody = """
        {"samples":[{"room_key":"R","type":1,"ts":500,"balance":9,"price":0.5}],
         "server_time":600}
        """
        let second = await manager.syncSamples(database: database, roomKey: "R", types: [1])
        XCTAssertEqual(second, 1, "只应新增服务端重建后的 500 一条")
        let records = try await database.getBalanceRecords(roomKey: "R", balanceType: 1)
        XCTAssertEqual(Set(records.map(\.timestamp)), [500, 1000, 2000], "历史行保留且无重复")

        // 游标随服务端数据推进到 500（下一轮从 500 起增量）
        XCTAssertEqual(defaults.double(forKey: "guardian_sync_cursor_R_1"), 500)
    }

    // MARK: - 本地采样策略

    func testShouldRecordLocalSamplePolicy() {
        let now: Int64 = 1_000_000_000_000
        let window = GuardianManager.freshWindowMs(pollIntervalMs: nil) // 默认 1h → 2h05m
        let fresh: Int64 = now - window / 2          // 窗口中点：新鲜
        let stale: Int64 = now - window - 1          // 刚超窗：过期

        // 未开启守护：完全保留原有行为（总是写）
        XCTAssertTrue(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: false, lastKnownCloudSampleTs: fresh, nowMs: now))
        XCTAssertTrue(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: false, lastKnownCloudSampleTs: nil, nowMs: now))

        // 开启守护 + 云端新鲜：不写（历史只来自云端）
        XCTAssertFalse(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: true, lastKnownCloudSampleTs: fresh, nowMs: now))

        // 轮询周期缩短 → 窗口收紧（服务端 poll_interval_ms 生效）
        let shortWindow = GuardianManager.freshWindowMs(pollIntervalMs: 10 * 60 * 1000)
        XCTAssertEqual(shortWindow, 25 * 60 * 1000) // 2×10min + 5min
        XCTAssertTrue(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: true, lastKnownCloudSampleTs: now - 30 * 60 * 1000,
            nowMs: now, freshWindowMs: shortWindow))

        // 开启守护 + 云端过期 / 状态未知：写（冗余兜底）
        XCTAssertTrue(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: true, lastKnownCloudSampleTs: stale, nowMs: now))
        XCTAssertTrue(GuardianManager.shouldRecordLocalSample(
            guardianEnabled: true, lastKnownCloudSampleTs: nil, nowMs: now))
    }

    // MARK: - API 客户端

    /// 多路由桩：不同路由共存（StubURLProtocol 只有一个 handler，逐次覆盖会顶掉前者）
    private var stubRoutes: [String: (Int, String)] = [:]

    private func stubJSON(_ url: String, status: Int = 200, body: String) {
        stubRoutes[url] = (status, body)
        let routes = stubRoutes
        StubURLProtocol.handler = { request in
            for (key, resp) in routes where request.url?.absoluteString.contains(key) == true {
                return (resp.0, ["Content-Type": "application/json"], Data(resp.1.utf8))
            }
            return nil
        }
    }

    /// 删除服务器数据失败时必须抛错并保持连接（不能静默登出让用户误以为已删除）；成功才登出
    @MainActor
    func testDeleteAccountFailureKeepsConnection() async throws {
        stubJSON("/v1/status", body: #"{"active":false,"watch_configured":false,"credentials_set":false,"session_state":"idle","threshold":0}"#)
        stubJSON("/v1/account", status: 500, body: #"{"error":"数据库繁忙"}"#)
        let defaults = UserDefaults(suiteName: "guardian-del-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        await seedSession(secure, defaults: defaults)
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        _ = await manager.client
        XCTAssertTrue(manager.loggedIn)

        do {
            try await manager.deleteAccount()
            XCTFail("删除失败应抛错")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .server("数据库繁忙"))
        }
        XCTAssertTrue(manager.loggedIn)

        stubJSON("/v1/account", body: #"{"ok":true}"#)
        try await manager.deleteAccount()
        XCTAssertFalse(manager.loggedIn)
        XCTAssertNil(manager.status)
        let stored = await secure.read("guardian_session_v2")
        XCTAssertNil(stored, "删除数据后服务器已吊销全部设备，本机连接一并清除")
        let deleteReq = StubURLProtocol.recordedRequests.last { $0.url.path == "/v1/account" }
        XCTAssertEqual(deleteReq?.method, "DELETE")
    }

    func testClientSamplesAndStatus() async throws {
        stubJSON("/v1/samples", body: """
        {"samples":[{"room_key":"01_02_03_601B","type":1,"ts":1000,"balance":221.39,"price":0.5464},
                    {"room_key":"01_02_03_601B","type":1,"ts":2000,"balance":220.01,"price":0.5464}],
         "server_time":2999}
        """)
        stubJSON("/v1/status", body: """
        {"active":true,"watch_configured":true,"credentials_set":true,
         "last_sample_ts":2000,"last_error":"","session_state":"ok","threshold":20}
        """)

        let client = GuardianClient(
            baseURL: URL(string: "https://guardian.example")!,
            credential: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))

        let samples = try await client.getSamples(type: 1, since: 1000)
        XCTAssertEqual(samples.samples.count, 2)
        XCTAssertEqual(samples.samples.last?.balance ?? 0, 220.01, accuracy: 0.001)
        XCTAssertEqual(samples.serverTime, 2999)

        let status = try await client.getStatus()
        XCTAssertTrue(status.active)

        // 精确 URL 断言（回归防护：曾因 appendingPathComponent 把 ? 编码进路径导致 404）
        let samplesReq = StubURLProtocol.recordedRequests.first { $0.url.absoluteString.contains("/v1/samples") }
        XCTAssertEqual(samplesReq?.url.absoluteString, "https://guardian.example/v1/samples?type=1&since=1000")
        XCTAssertEqual(samplesReq?.url.port, nil)
        let statusReq = StubURLProtocol.recordedRequests.first { $0.url.path == "/v1/status" }
        XCTAssertEqual(statusReq?.url.absoluteString, "https://guardian.example/v1/status")
        XCTAssertEqual(status.lastSampleTs, 2000)
        XCTAssertEqual(status.sessionState, "ok")
        XCTAssertEqual(status.threshold, 20)

        // 请求带令牌
        let req = StubURLProtocol.recordedRequests.first { $0.url.path.contains("status") }
        XCTAssertEqual(req?.headers["authorization"], "Bearer tok")
    }

    func testClientUnauthorizedAndServerError() async throws {
        stubJSON("/v1/status", status: 401, body: #"{"error":"令牌无效"}"#)
        let client = GuardianClient(
            baseURL: URL(string: "https://guardian.example")!,
            credential: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))
        do {
            _ = try await client.getStatus()
            XCTFail("应抛 unauthorized")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .unauthorized)
        }

        StubURLProtocol.reset()
        stubJSON("/v1/status", status: 400, body: #"{"error":"参数错误"}"#)
        do {
            _ = try await client.getStatus()
            XCTFail("应抛 server")
        } catch let error as GuardianClient.GuardianError {
            guard case .server(let msg) = error else { return XCTFail("应为 server 错误") }
            XCTAssertEqual(msg, "参数错误")
        }
    }

    func testTransportErrorMapsToTransportCase() {
        // 未匹配任何路由 → 传输层错误 → 统一映射为 transport 错误（带基础前缀）
        StubURLProtocol.handler = nil
        let client = GuardianClient(
            baseURL: URL(string: "https://guardian.example")!,
            credential: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))
        let exp = expectation(description: "transport error")
        var caught: GuardianClient.GuardianError?
        let task = Task {
            do {
                _ = try await client.getStatus()
            } catch let error as GuardianClient.GuardianError {
                caught = error
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        _ = task  // 消除未使用 throwing task 提示
        guard case .transport(let msg)? = caught else {
            return XCTFail("应为 transport 错误, got \(String(describing: caught))")
        }
        XCTAssertTrue(msg.hasPrefix("连接守护服务器失败"), "应带基础前缀: \(msg)")
    }

    func testTransportHintPerCode() {
        // TLS 类：提示代理与备案排查（真实案例：未备案域名被拦 80/443）
        let tls = GuardianClient.transportHint(URLError(.secureConnectionFailed))
        XCTAssertTrue(tls.contains("代理") && tls.contains("备案"), tls)
        XCTAssertTrue(GuardianClient.transportHint(URLError(.serverCertificateUntrusted)).contains("代理"))
        // DNS / 连接 / 超时
        XCTAssertTrue(GuardianClient.transportHint(URLError(.cannotFindHost)).contains("域名"))
        XCTAssertTrue(GuardianClient.transportHint(URLError(.cannotConnectToHost)).contains("建立连接"))
        XCTAssertTrue(GuardianClient.transportHint(URLError(.timedOut)).contains("超时"))
        // 未列举的 code 走兜底分支
        XCTAssertTrue(GuardianClient.transportHint(URLError(.badURL)).hasPrefix("连接守护服务器失败"))
    }

    // MARK: - 同步落库与游标

    @MainActor
    func testSyncSamplesInsertsRecordsAndAdvancesCursor() async throws {
        let defaults = UserDefaults(suiteName: "guardian-test-\(UUID().uuidString)")!
        stubJSON("/v1/samples", body: """
        {"samples":[{"room_key":"01_02_03_601B","type":1,"ts":1000,"balance":221.39,"price":0.5464},
                    {"room_key":"01_02_03_601B","type":1,"ts":2000,"balance":220.01,"price":0.5464},
                    {"room_key":"其他房间","type":1,"ts":3000,"balance":1,"price":1}],
         "server_time":2999}
        """)
        stubJSON("/v1/status", body: """
        {"active":true,"watch_configured":true,"credentials_set":true,
         "last_sample_ts":2000,"last_error":"","session_state":"ok","threshold":20}
        """)

        let secure = InMemorySecureStore()
        await seedSession(secure, defaults: defaults)
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        // 等冷启动恢复跑完（地址与连接齐备即置 loggedIn）
        _ = await manager.client
        XCTAssertTrue(manager.loggedIn)

        let database = DatabaseService()
        let tmp = NSTemporaryDirectory() + "guardian-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try await database.open(atPath: tmp)

        let inserted = await manager.syncSamples(database: database, roomKey: "01_02_03_601B", types: [1])
        // 第三条 room_key 不匹配被过滤
        XCTAssertEqual(inserted, 2)

        let records = try await database.getBalanceRecords(roomKey: "01_02_03_601B", balanceType: 1)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.balance ?? 0, 220.01, accuracy: 0.001)

        // 游标推进到本批最大 ts（含被过滤的其他房间行：服务端实际只存本房间样本，
        // 游标按全部拉取推进避免重复拉取）
        XCTAssertEqual(defaults.double(forKey: "guardian_sync_cursor_01_02_03_601B_1"), 3000)

        // 云端样本新鲜 → 本地查询不写历史（默认 1h 轮询 → 窗口 2h05m）
        XCTAssertFalse(manager.shouldRecordLocalSample(nowMs: 2500))
        XCTAssertFalse(manager.shouldRecordLocalSample(nowMs: 2000 + 2 * 60 * 60 * 1000))
        // 超过 2 周期+缓冲 → 恢复写入
        XCTAssertTrue(manager.shouldRecordLocalSample(nowMs: 2000 + 3 * 60 * 60 * 1000))
    }

    // MARK: - 设备连接

    /// 与 Go 服务端同算法的固定向量（server 端用 crypto/ecdh + crypto/hkdf 对同一组私钥生成）：
    /// 客户端私钥 0x11×32、服务端私钥 0x22×32、学号 2023141460000
    func testDeriveCredentialMatchesGoServerVector() throws {
        let client = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        XCTAssertEqual(
            client.publicKey.x963Representation.base64EncodedString(),
            "BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=",
            "公钥须为 65 字节未压缩 SEC1（04‖X‖Y）的标准 Base64")
        let credential = try GuardianManager.deriveCredential(
            privateKey: client,
            serverPublicKey: "BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=",
            studentId: "2023141460000")
        XCTAssertEqual(credential, "My3fy7DrF6lJEUgD6DvW7K9r2uPk5HiIFB8MKyX3Hqs")

        XCTAssertThrowsError(try GuardianManager.deriveCredential(
            privateKey: client, serverPublicKey: "bm90LWEta2V5", studentId: "2023141460000")) { error in
            XCTAssertEqual(error as? GuardianClient.GuardianError, .keyAgreementFailed)
        }
    }

    /// 模拟新版服务端：学号检查、握手（固定服务端私钥，按请求里的客户端公钥派生凭证）、
    /// /v1/status 只认派生出的凭证、设备吊销
    private final class FakeAuthServer: @unchecked Sendable {
        let studentId = "2023141460000"
        var password = "secret"
        let serverKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        var credential: String?
        var expiresAt: Int64 = 1_790_000_000_000
        var connectBodies: [[String: String]] = []
        var revoked: [String] = []

        func install() {
            StubURLProtocol.handler = { [self] request in
                let path = request.url?.path ?? ""
                let body = StubURLProtocol.recordedRequests.last?.body ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: String] ?? [:]
                switch (request.httpMethod ?? "GET", path) {
                case ("POST", "/v1/auth/check"):
                    return json["scu_username"] == studentId
                        ? Self.ok(#"{"ok":true}"#)
                        : Self.reply(403, #"{"error":"当前登录学号与服务器配置不一致"}"#)
                case ("POST", "/v1/auth/connect"):
                    connectBodies.append(json)
                    guard json["scu_username"] == studentId else {
                        return Self.reply(403, #"{"error":"当前登录学号与服务器配置不一致"}"#)
                    }
                    guard json["scu_password"] == password else {
                        return Self.reply(401, #"{"error":"统一认证账号或密码验证失败"}"#)
                    }
                    guard let raw = Data(base64Encoded: json["client_public_key"] ?? ""),
                          let clientKey = try? P256.KeyAgreement.PublicKey(x963Representation: raw),
                          let shared = try? serverKey.sharedSecretFromKeyAgreement(with: clientKey) else {
                        return Self.reply(400, #"{"error":"协商公钥无效"}"#)
                    }
                    let key = shared.hkdfDerivedSymmetricKey(
                        using: SHA256.self, salt: Data(studentId.utf8),
                        sharedInfo: Data("BugaoshanGuardian/session/v1".utf8), outputByteCount: 32)
                    credential = key.withUnsafeBytes { Data($0) }.base64EncodedString()
                        .replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "=", with: "")
                    let pub = serverKey.publicKey.x963Representation.base64EncodedString()
                    return Self.ok(#"{"server_public_key":"\#(pub)","expires_at":\#(expiresAt)}"#)
                case (let method, let path) where path.hasPrefix("/v1/auth/sessions/") && method == "DELETE":
                    revoked.append(String(path.dropFirst("/v1/auth/sessions/".count)))
                    return Self.ok(#"{"ok":true}"#)
                case ("GET", "/v1/status"):
                    guard let credential,
                          request.value(forHTTPHeaderField: "Authorization") == "Bearer \(credential)" else {
                        return Self.reply(401, #"{"error":"连接凭证无效或已过期"}"#)
                    }
                    return Self.ok(#"{"active":true,"watch_configured":true,"credentials_set":true,"last_sample_ts":2000,"last_error":"","session_state":"ok","threshold":20}"#)
                default:
                    return nil
                }
            }
        }

        static func ok(_ body: String) -> (Int, [String: String], Data) { reply(200, body) }
        static func reply(_ status: Int, _ body: String) -> (Int, [String: String], Data) {
            (status, ["Content-Type": "application/json"], Data(body.utf8))
        }
    }

    @MainActor
    func testConnectNegotiatesCredentialAndPersistsSession() async throws {
        let server = FakeAuthServer()
        server.install()
        let defaults = UserDefaults(suiteName: "guardian-connect-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))

        try await manager.connect(serverURL: "guardian.example", studentId: server.studentId, password: "secret")
        XCTAssertTrue(manager.loggedIn)
        XCTAssertEqual(manager.serverURLString, "https://guardian.example")
        XCTAssertEqual(manager.lastKnownCloudSampleTs, 2000, "握手后用派生凭证拉状态确认")
        XCTAssertEqual(manager.session?.credential, server.credential, "双方派生出同一凭证")
        XCTAssertEqual(manager.session?.expiresAt, server.expiresAt)

        // 握手请求：学号/密码/设备标识/公钥齐全；设备标识持久化，学号检查先于握手且不带密码
        let body = try XCTUnwrap(server.connectBodies.first)
        XCTAssertEqual(body["scu_username"], server.studentId)
        XCTAssertEqual(body["scu_password"], "secret")
        let deviceId = await secure.read("guardian_device_id")
        XCTAssertEqual(body["device_id"], deviceId)
        XCTAssertEqual(Data(base64Encoded: body["client_public_key"] ?? "")?.count, 65)
        let paths = StubURLProtocol.recordedRequests.map(\.url.path)
        XCTAssertEqual(Array(paths.prefix(3)), ["/v1/auth/check", "/v1/auth/connect", "/v1/status"])
        let check = StubURLProtocol.recordedRequests.first { $0.url.path == "/v1/auth/check" }
        XCTAssertFalse(check?.bodyString.contains("secret") ?? true)
        XCTAssertNil(check?.headers["authorization"])

        // Keychain 里的连接可被新实例恢复
        let stored = await secure.read("guardian_session_v2")
        XCTAssertNotNil(stored)
        let restored = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        let client = await restored.client
        XCTAssertEqual(client?.credential, server.credential)

        // 同设备重连沿用设备标识（服务器据此只轮换本机凭证）
        try await manager.updatePassword("secret")
        XCTAssertEqual(server.connectBodies.count, 2)
        XCTAssertEqual(server.connectBodies.last?["device_id"], deviceId)
        XCTAssertNotEqual(server.connectBodies[0]["client_public_key"], server.connectBodies[1]["client_public_key"],
                          "每次握手都生成新的临时密钥")
    }

    @MainActor
    func testConnectFailuresKeepDisconnected() async throws {
        let server = FakeAuthServer()
        server.install()
        let manager = GuardianManager(
            secure: InMemorySecureStore(),
            defaults: UserDefaults(suiteName: "guardian-fail-\(UUID().uuidString)")!,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))

        // 学号不符：只发学号检查，密码不出本机
        do {
            try await manager.connect(serverURL: "guardian.example", studentId: "2099000000000", password: "secret")
            XCTFail("应抛 studentMismatch")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .studentMismatch)
        }
        XCTAssertTrue(server.connectBodies.isEmpty)

        // 密码错误：握手 401 → passwordRejected（不是「连接失效」）
        do {
            try await manager.connect(serverURL: "guardian.example", studentId: server.studentId, password: "wrong")
            XCTFail("应抛 passwordRejected")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .passwordRejected)
        }
        // 未保存密码又没输入：同样按密码未通过处理，界面改为手输
        do {
            try await manager.connect(serverURL: "guardian.example", studentId: server.studentId)
            XCTFail("应抛 passwordRejected")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .passwordRejected)
        }
        XCTAssertFalse(manager.loggedIn)
        XCTAssertNil(manager.session)

        // 旧版服务器没有 /v1/auth/*（Go ServeMux 纯文本 404）→ unsupported
        StubURLProtocol.handler = { _ in (404, ["Content-Type": "text/plain"], Data("404 page not found".utf8)) }
        do {
            try await manager.connect(serverURL: "guardian.example", studentId: server.studentId, password: "secret")
            XCTFail("应抛 unsupported")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .unsupported)
        }
    }

    /// 本机保存的同学号密码免输；属于其他学号的保存密码不会被取用
    @MainActor
    func testConnectUsesSavedPasswordForSameStudent() async throws {
        let server = FakeAuthServer()
        server.install()
        let manager = GuardianManager(
            secure: InMemorySecureStore(),
            defaults: UserDefaults(suiteName: "guardian-saved-\(UUID().uuidString)")!,
            session: URLSession(configuration: StubURLProtocol.makeConfig()),
            savedPassword: { $0 == "2023141460000" ? "secret" : nil })
        let hasSaved = await manager.hasSavedPassword(for: server.studentId)
        XCTAssertTrue(hasSaved)
        let hasOther = await manager.hasSavedPassword(for: "2099000000000")
        XCTAssertFalse(hasOther)
        try await manager.connect(serverURL: "guardian.example", studentId: server.studentId)
        XCTAssertTrue(manager.loggedIn)
        XCTAssertEqual(server.connectBodies.first?["scu_password"], "secret")
    }

    /// 401：凭证被吊销/到期 → 清本机连接并给出原因；旧版配对令牌启动时清除并提示
    @MainActor
    func testUnauthorizedDropsSessionAndLegacyTokenIsCleared() async throws {
        stubJSON("/v1/status", body: #"{"active":true,"watch_configured":true,"credentials_set":true,"session_state":"ok","threshold":20}"#)
        let defaults = UserDefaults(suiteName: "guardian-401-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        await seedSession(secure, defaults: defaults)
        await secure.write("guardian_token", "legacy")
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        _ = await manager.client
        let legacy = await secure.read("guardian_token")
        XCTAssertNil(legacy)
        XCTAssertEqual(manager.disconnectReason, .legacyToken)

        stubJSON("/v1/status", status: 401, body: #"{"error":"连接凭证无效或已过期"}"#)
        await manager.refreshStatus()
        XCTAssertFalse(manager.loggedIn)
        XCTAssertEqual(manager.disconnectReason, .revoked)
        let stored = await secure.read("guardian_session_v2")
        XCTAssertNil(stored)

        // 已过期的凭证 401 → expired
        await seedSession(secure, defaults: defaults, expiresAt: 1000)
        let expired = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        _ = await expired.client
        await expired.refreshStatus()
        XCTAssertFalse(expired.loggedIn)
        XCTAssertEqual(expired.disconnectReason, .expired)
    }

    /// 断开 / 切换学号：清本机并吊销服务器上的本机凭证；同学号不受影响
    @MainActor
    func testDisconnectAndAccountSwitchRevokeThisDevice() async throws {
        let server = FakeAuthServer()
        server.install()
        let defaults = UserDefaults(suiteName: "guardian-switch-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        try await manager.connect(serverURL: "guardian.example", studentId: server.studentId, password: "secret")
        let deviceId = try XCTUnwrap(manager.session?.deviceId)

        await manager.scuAccountChanged(to: server.studentId)
        XCTAssertTrue(manager.loggedIn, "同一学号不断开")

        await manager.scuAccountChanged(to: "2099000000000")
        XCTAssertFalse(manager.loggedIn)
        XCTAssertNil(manager.disconnectReason, "主动断开不算被动失效")
        let stored = await secure.read("guardian_session_v2")
        XCTAssertNil(stored)
        // 吊销在后台发出
        for _ in 0..<50 where server.revoked.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(server.revoked, [deviceId])
        // 地址保留，设备标识不变（下次连接仍是同一设备）
        XCTAssertEqual(manager.serverURLString, "https://guardian.example")
        let kept = await secure.read("guardian_device_id")
        XCTAssertEqual(kept, deviceId)
    }

    /// 到期前 14 天内用保存的密码静默续期；24 小时内不重复尝试；远未到期不续
    @MainActor
    func testRenewIfNeededNearExpiry() async throws {
        let server = FakeAuthServer()
        server.install()
        let defaults = UserDefaults(suiteName: "guardian-renew-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let day: Int64 = 24 * 60 * 60 * 1000
        // 远未到期：不续期（服务端认得现有凭证，冷启动的状态拉取不会把连接判为失效）
        server.credential = "tok"
        await seedSession(secure, defaults: defaults, studentId: server.studentId, expiresAt: now + 60 * day)
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()),
            savedPassword: { _ in "secret" })
        _ = await manager.client
        await manager.renewIfNeeded(nowMs: now)
        XCTAssertTrue(server.connectBodies.isEmpty)

        // 剩 10 天：续期，换成新凭证与到期时间
        await manager.renewIfNeeded(nowMs: now + 50 * day)
        XCTAssertEqual(server.connectBodies.count, 1)
        XCTAssertEqual(manager.session?.credential, server.credential)
        XCTAssertEqual(manager.session?.expiresAt, server.expiresAt)

        // 24 小时内不再尝试（即使仍在窗口内）
        server.expiresAt = now + 51 * day
        await manager.renewIfNeeded(nowMs: now + 50 * day + 60 * 60 * 1000)
        XCTAssertEqual(server.connectBodies.count, 1)
    }
}
