import XCTest
@testable import BugaoshanSwift

/// 二课自动签到签退：服务端点契约 + 决策器纯逻辑
/// （端点逆向依据 docs/notes/ccyl-signing.md）
final class CcylSigningTests: XCTestCase {

    override func setUp() {
        super.setUp()
        CcylService.transportOverride = nil
    }

    override func tearDown() {
        CcylService.transportOverride = nil
        super.tearDown()
    }

    // MARK: - CcylService.signInActivity / signOutActivity（StubTransport 打桩）

    func testSignInRequestShapeAndSuccess() async throws {
        let stub = StubTransport()
        stub.addJson(url: "sign-in-act", body: #"{"code":0,"msg":"签到成功"}"#)
        CcylService.transportOverride = stub

        let msg = try await CcylService.signInActivity(token: "TOKEN", activityId: "act1", lon: 104.083, lat: 30.651)
        XCTAssertEqual(msg, "签到成功")

        let req = try XCTUnwrap(stub.recordedRequests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertTrue(req.url.absoluteString.hasSuffix("/app/activity/sign-in-act"))
        XCTAssertEqual(req.headers["token"], "TOKEN")
        // body：{"id","lon","lat"}——lon/lat 必须是 JSON number（H5 逆向契约）
        let bodyData = try XCTUnwrap(req.body)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(body["id"] as? String, "act1")
        XCTAssertEqual(body["lon"] as? Double ?? -1, 104.083, accuracy: 0.0001)
        XCTAssertEqual(body["lat"] as? Double ?? -1, 30.651, accuracy: 0.0001)
    }

    func testSignOutRequestShape() async throws {
        let stub = StubTransport()
        stub.addJson(url: "sign-out-act", body: #"{"code":0}"#)
        CcylService.transportOverride = stub

        // code==0 无 msg → 默认文案
        let msg = try await CcylService.signOutActivity(token: "T", activityId: "a9", lon: 104, lat: 30.6)
        XCTAssertEqual(msg, "签退成功")
        let req = try XCTUnwrap(stub.recordedRequests.first)
        XCTAssertTrue(req.url.absoluteString.hasSuffix("/app/activity/sign-out-act"))
        let bodyData = try XCTUnwrap(req.body)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(body["lon"] as? Double ?? -1, 104, accuracy: 0.0001)
    }

    func testBusinessFailurePreservesServerMessage() async throws {
        let stub = StubTransport()
        stub.addJson(url: "sign-in-act", body: #"{"code":500,"msg":"活动未开始"}"#)
        CcylService.transportOverride = stub

        do {
            _ = try await CcylService.signInActivity(token: "T", activityId: "a", lon: 1, lat: 1)
            XCTFail("应抛业务失败")
        } catch let error as CcylError {
            guard case .general(let m) = error else { return XCTFail("应为 general: \(error)") }
            XCTAssertEqual(m, "活动未开始")  // msg 保留供调度器终态判定
        }
    }

    func testAuthExpiredEnvelope() async throws {
        let stub = StubTransport()
        stub.addJson(url: "sign-out-act", body: #"{"msg":"token不能为空","code":401}"#)
        CcylService.transportOverride = stub

        do {
            _ = try await CcylService.signOutActivity(token: "T", activityId: "a", lon: 1, lat: 1)
            XCTFail("应抛 authExpired")
        } catch let error as CcylError {
            guard case .authExpired = error else { return XCTFail("应为 authExpired: \(error)") }
        }
    }

    // MARK: - CcylSignDate.parse

    func testDateParsingFormats() {
        let c = Calendar.current
        func comps(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> DateComponents {
            var x = DateComponents(); x.year = y; x.month = mo; x.day = d; x.hour = h; x.minute = mi; x.second = s
            return x
        }
        XCTAssertEqual(c.date(from: comps(2025, 9, 27, 10, 0)), CcylSignDate.parse("2025-09-27 10:00:00"))
        XCTAssertEqual(c.date(from: comps(2025, 9, 27, 10, 30)), CcylSignDate.parse("2025/09/27 10:30"))
        XCTAssertEqual(c.date(from: comps(2025, 9, 27, 0, 0)), CcylSignDate.parse("2025-09-27"))
        // epoch 毫秒/秒
        XCTAssertEqual(Date(timeIntervalSince1970: 1_758_944_400), CcylSignDate.parse("1758944400000"))
        XCTAssertEqual(Date(timeIntervalSince1970: 1_758_944_400), CcylSignDate.parse("1758944400"))
        // 非法输入
        XCTAssertNil(CcylSignDate.parse(nil))
        XCTAssertNil(CcylSignDate.parse(""))
        XCTAssertNil(CcylSignDate.parse("  "))
        XCTAssertNil(CcylSignDate.parse("garbage"))
        XCTAssertNil(CcylSignDate.parse("12345"))  // 位数不对
    }

    // MARK: - CcylAutoSignPlanner

    private func makeActivity(
        id: String = "act1",
        isSignIn: String = "1",
        isSignOut: String = "1",
        start: String? = "2025-09-27 10:00:00",
        end: String? = "2025-09-27 12:00:00",
        lon: String? = "104.083",
        lat: String? = "30.651"
    ) -> CyclActivity {
        CyclActivity.fromJson([
            "activityId": id,
            "activityLibraryId": "lib1",
            "name": "测试活动",
            "activityName": "测试活动",
            "orgName": "测试学院",
            "isSignIn": isSignIn,
            "isSignOut": isSignOut,
            "startTime": start as Any,
            "endTime": end as Any,
            "activityLon": lon as Any,
            "activityLat": lat as Any,
            "doing": true,
        ])
    }

    private func date(_ h: Int, _ m: Int = 0) -> Date {
        var c = DateComponents(); c.year = 2025; c.month = 9; c.day = 27; c.hour = h; c.minute = m
        return Calendar.current.date(from: c)!
    }

    func testPlanDuringActivitySignsInOnly() {
        // 11:00（活动 10:00-12:00）→ 仅签到（签退窗口 12:00 起）
        let actions = CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: [:], now: date(11)
        )
        XCTAssertEqual(actions, [.init(kind: .signIn, activityId: "act1", lon: 104.083, lat: 30.651)])
    }

    func testPlanAfterEndSignsOutOnly() {
        let actions = CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: [:], now: date(13)
        )
        XCTAssertEqual(actions, [.init(kind: .signOut, activityId: "act1", lon: 104.083, lat: 30.651)])
    }

    func testPlanBeforeStartNoAction() {
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: [:], now: date(9)
        ).isEmpty)
    }

    func testPlanAfterSignOutGraceNoAction() {
        // endTime+6h 之外（19:00 > 12:00+6h）→ 不再签退
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: [:], now: date(19)
        ).isEmpty)
        // 恰在宽限边界（18:00）→ 仍可签退
        XCTAssertEqual(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: [:], now: date(18)
        ).count, 1)
    }

    func testPlanRespectsFlagsAndDedup() {
        var rec = CcylSignRecord()
        rec.signInDone = true
        // 签到已完成 → 活动进行中仅无动作；结束后也仅签退
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: ["act1": rec], now: date(11)
        ).isEmpty)
        let out = CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: ["act1": rec], now: date(13)
        )
        XCTAssertEqual(out.map(\.kind), [.signOut])

        // isSignIn=0 / isSignOut=0 → 对应动作不发
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity(isSignIn: "0", isSignOut: "0")], records: [:], now: date(11)
        ).isEmpty)
        XCTAssertEqual(CcylAutoSignPlanner.plan(
            activities: [makeActivity(isSignIn: "0")], records: [:], now: date(13)
        ).map(\.kind), [.signOut])
    }

    func testPlanThrottleRespectsRetryInterval() {
        var rec = CcylSignRecord()
        rec.lastSignInAttempt = date(10, 59)   // 60s 前 < retryInterval(90s)
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: ["act1": rec], now: date(11)
        ).isEmpty)
        rec.lastSignInAttempt = date(10, 58)   // 120s 前 → 放行
        XCTAssertEqual(CcylAutoSignPlanner.plan(
            activities: [makeActivity()], records: ["act1": rec], now: date(11)
        ).map(\.kind), [.signIn])
    }

    func testPlanSkipsInvalidCoordinatesOrMissingId() {
        // 坐标缺失 / (0,0) / 非数字 → 不发起
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity(lon: nil, lat: nil)], records: [:], now: date(11)
        ).isEmpty)
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity(lon: "0", lat: "0")], records: [:], now: date(11)
        ).isEmpty)
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity(lon: "abc", lat: "30")], records: [:], now: date(11)
        ).isEmpty)
        // endTime 解析失败 → 签到不封顶、签退不发起
        let actions = CcylAutoSignPlanner.plan(
            activities: [makeActivity(end: "bad")], records: [:], now: date(13)
        )
        XCTAssertEqual(actions.map(\.kind), [.signIn])
        // activityId 缺失 → 全部跳过
        XCTAssertTrue(CcylAutoSignPlanner.plan(
            activities: [makeActivity(id: "")], records: [:], now: date(11)
        ).isEmpty)
    }

    // MARK: - 终态文案判定

    func testTerminalMessageDetection() {
        XCTAssertTrue(CcylAutoSignPlanner.isTerminalMessage("您已签到，请勿重复操作"))
        XCTAssertTrue(CcylAutoSignPlanner.isTerminalMessage("已签退"))
        XCTAssertTrue(CcylAutoSignPlanner.isTerminalMessage("重复签到"))
        XCTAssertFalse(CcylAutoSignPlanner.isTerminalMessage("活动未开始"))
        XCTAssertFalse(CcylAutoSignPlanner.isTerminalMessage("距离活动地点过远"))
        XCTAssertFalse(CcylAutoSignPlanner.isTerminalMessage(""))
    }

    // MARK: - 时间短格式（CcylTimeDisplay）

    func testTimeDisplaySameDayCompact() {
        XCTAssertEqual(CcylTimeDisplay.range("2025-09-27 10:00:00", "2025-09-27 12:00:00"), "09-27 10:00~12:00")
        // 跨日 → 两侧都带日期
        XCTAssertEqual(CcylTimeDisplay.range("2025-09-27 20:00:00", "2025-09-28 10:00:00"), "09-27 20:00 ~ 09-28 10:00")
    }

    func testTimeDisplayFallbacks() {
        // 解析失败 → 原文拼接
        XCTAssertEqual(CcylTimeDisplay.range("bad", "2025-09-27 12:00:00"), "bad ~ 2025-09-27 12:00:00")
        // 单侧空 → 只显示另一侧
        XCTAssertEqual(CcylTimeDisplay.range(nil, "2025-09-27 12:00:00"), "2025-09-27 12:00:00")
        XCTAssertEqual(CcylTimeDisplay.range("2025-09-27 10:00:00", nil), "2025-09-27 10:00:00")
        // 两侧全空 → fallback
        XCTAssertEqual(CcylTimeDisplay.range(nil, nil), "")
        XCTAssertEqual(CcylTimeDisplay.range(nil, nil, fallback: "—"), "—")
        XCTAssertEqual(CcylTimeDisplay.range("", ""), "")
    }

    // MARK: - 手动签结果分类与记录落地（纯函数）

    func testClassifyFailureTerminalMessage() {
        // "已签到"类文案 → 成功终态
        let terminal = CcylAutoSignManager.classifyFailure(
            .signIn, error: CcylError.general("您已签到，请勿重复操作"), elapsedMs: 120
        )
        XCTAssertTrue(terminal.success)
        XCTAssertTrue(terminal.terminal)
        XCTAssertEqual(terminal.message, "您已签到，请勿重复操作")
        XCTAssertEqual(terminal.elapsedMs, 120)

        // 一般业务失败 → 失败可重试
        let fail = CcylAutoSignManager.classifyFailure(
            .signOut, error: CcylError.general("活动未开始"), elapsedMs: 80
        )
        XCTAssertFalse(fail.success)
        XCTAssertFalse(fail.terminal)

        // 认证/网络错误 → 失败
        let net = CcylAutoSignManager.classifyFailure(
            .signIn, error: SCUError.unauthenticated("重新登录失败"), elapsedMs: 1
        )
        XCTAssertFalse(net.success)
        XCTAssertTrue(net.message.contains("重新登录"))
    }

    func testUpdatedRecordForManualOutcome() {
        // 成功 → done + 时间戳 + 清 lastError
        var record = CcylAutoSignManager.updatedRecord(
            nil,
            outcome: .init(kind: .signIn, success: true, terminal: false, message: "签到成功", elapsedMs: 10)
        )
        XCTAssertTrue(record.signInDone)
        XCTAssertNotNil(record.signInAt)
        XCTAssertNil(record.lastError)
        XCTAssertFalse(record.signOutDone)

        // 终态 → 同样记 done
        record.lastError = "活动未开始"
        record = CcylAutoSignManager.updatedRecord(
            record,
            outcome: .init(kind: .signIn, success: true, terminal: true, message: "已签到", elapsedMs: 5)
        )
        XCTAssertTrue(record.signInDone)
        XCTAssertNil(record.lastError)

        // 失败 → lastError 记录，不动已达成状态
        record = CcylAutoSignManager.updatedRecord(
            record,
            outcome: .init(kind: .signOut, success: false, terminal: false, message: "活动未结束", elapsedMs: 5)
        )
        XCTAssertTrue(record.signInDone)          // 不受签退失败影响
        XCTAssertFalse(record.signOutDone)
        XCTAssertEqual(record.lastError, "活动未结束")
        XCTAssertNotNil(record.lastSignOutAttempt)
    }

    // MARK: - 星级解析（CcylStarRating）

    func testStarRatingParsing() {
        // 原始数字优先
        XCTAssertEqual(CcylStarRating.parse(starName: "三星级", raw: "5"), 5)
        XCTAssertEqual(CcylStarRating.parse(starName: nil, raw: "3"), 3)
        // 名称里的中文数字
        XCTAssertEqual(CcylStarRating.parse(starName: "三星级", raw: nil), 3)
        XCTAssertEqual(CcylStarRating.parse(starName: "五星级", raw: ""), 5)
        // 名称里的阿拉伯数字
        XCTAssertEqual(CcylStarRating.parse(starName: "4星级", raw: nil), 4)
        // 越界/无法解析
        XCTAssertNil(CcylStarRating.parse(starName: "6星级", raw: nil))
        XCTAssertNil(CcylStarRating.parse(starName: "校级", raw: "abc"))
        XCTAssertNil(CcylStarRating.parse(starName: nil, raw: nil))
        XCTAssertNil(CcylStarRating.parse(starName: "", raw: "0"))
    }

    // MARK: - 记录持久化编解码

    func testRecordCodableRoundtrip() throws {
        var rec = CcylSignRecord()
        rec.signInDone = true
        rec.signInAt = Date(timeIntervalSince1970: 1_758_950_000)
        rec.lastError = "活动未开始"
        rec.lastSignOutAttempt = Date(timeIntervalSince1970: 1_758_951_000)
        let data = try JSONEncoder().encode(["a": rec])
        let decoded = try JSONDecoder().decode([String: CcylSignRecord].self, from: data)
        XCTAssertEqual(decoded["a"], rec)
    }
}
