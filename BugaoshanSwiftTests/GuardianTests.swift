import Foundation
import XCTest
@testable import BugaoshanSwift

/// 电费守护 M2 测试：本地采样策略真值表、API 客户端编解码（StubURLProtocol）、
/// 云端样本同步落库与游标推进。
final class GuardianTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    @MainActor
    func testSyncIdempotentAndResetsCursorOnServerDataLoss() async throws {
        let defaults = UserDefaults(suiteName: "guardian-reset-\(UUID().uuidString)")!
        defaults.set("https://guardian.example", forKey: "guardian_server_url")
        let secure = InMemorySecureStore()
        await secure.write("guardian_token", "tok")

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

    @MainActor
    func testConfigurePairing() async throws {
        // 状态端点按令牌区分：正确令牌返回状态，错误令牌 401
        StubURLProtocol.handler = { request in
            guard request.url?.absoluteString.contains("/v1/status") == true else { return nil }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer good-token" {
                let body = #"{"active":true,"watch_configured":true,"credentials_set":true,"last_sample_ts":2000,"last_error":"","session_state":"ok","threshold":20}"#
                return (200, ["Content-Type": "application/json"], Data(body.utf8))
            }
            return (401, ["Content-Type": "application/json"], Data(#"{"error":"令牌无效"}"#.utf8))
        }
        let defaults = UserDefaults(suiteName: "guardian-cfg-\(UUID().uuidString)")!
        let manager = GuardianManager(
            secure: InMemorySecureStore(), defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))

        // 错误令牌 → unauthorized，未配对
        do {
            try await manager.configure(serverURL: "guardian.example", token: "bad-token")
            XCTFail("应抛 unauthorized")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertFalse(manager.loggedIn)

        // 正确令牌 → 配对成功（地址自动补 https://，云样本时间已同步）
        try await manager.configure(serverURL: "guardian.example", token: "good-token")
        XCTAssertTrue(manager.loggedIn)
        XCTAssertEqual(manager.serverURLString, "https://guardian.example")
        XCTAssertEqual(manager.lastKnownCloudSampleTs, 2000)
    }

    /// 删除服务器数据失败时必须抛错并保持连接（不能静默登出让用户误以为已删除）；成功才登出
    @MainActor
    func testDeleteAccountFailureKeepsConnection() async throws {
        stubJSON("/v1/status", body: #"{"active":false,"watch_configured":false,"credentials_set":false,"session_state":"idle","threshold":0}"#)
        stubJSON("/v1/account", status: 500, body: #"{"error":"数据库繁忙"}"#)
        let defaults = UserDefaults(suiteName: "guardian-del-\(UUID().uuidString)")!
        let manager = GuardianManager(
            secure: InMemorySecureStore(), defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        try await manager.configure(serverURL: "guardian.example", token: "tok")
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
            token: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))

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
            token: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))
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
            token: "tok", session: URLSession(configuration: StubURLProtocol.makeConfig()))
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

        defaults.set("https://guardian.example", forKey: "guardian_server_url")
        let secure = InMemorySecureStore()
        await secure.write("guardian_token", "tok")
        let manager = GuardianManager(
            secure: secure, defaults: defaults,
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
        // 等 restoreSession 跑完（地址+令牌齐备即置 loggedIn）
        try await Task.sleep(for: .milliseconds(200))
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
}
