import CoreLocation
import Foundation
import XCTest
@testable import BugaoshanSwift

/// 校园跑（创高守护）App 端：服务端 JSON 编解码（含 Go 零值与上游宽松字段）、请求形态
/// （幂等键、multipart、配置只含已知字段）、启动幂等键的保留/清除、里程估算与坐标换算。
/// 网络全部走 StubURLProtocol，不连真实服务器
final class ChingaoTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    private func makeClient() -> GuardianClient {
        GuardianClient(
            baseURL: URL(string: "https://guardian.example")!, credential: "tok",
            session: URLSession(configuration: StubURLProtocol.makeConfig()))
    }

    private func stub(_ routes: [String: (Int, String)]) {
        StubURLProtocol.handler = { request in
            let url = request.url?.absoluteString ?? ""
            // 最长匹配优先：/runs/x/cancel 不被 /runs 吃掉
            for key in routes.keys.sorted(by: { $0.count > $1.count }) where url.contains(key) {
                let (status, body) = routes[key]!
                return (status, ["Content-Type": "application/json"], Data(body.utf8))
            }
            return nil
        }
    }

    /// 与 server/internal/chingaoguard/testdata/invalid-record.json 同形（真实回包脱敏）
    private static let invalidRecord = """
    {"sportId":"remote-1","routeId":"24","planRouteName":"江安校区","beginTime":"2026-10-16 20:39:37",
     "endTime":"2026-10-16 20:59:37","odometer":"3.60","activeTime":"00:20:00","avgSpeed":"10.79",
     "stepCount":"3332","isValid":"-1","isValidReason":"24","checkStatus":"-2","checkResult":"",
     "customReason":"","tip":"数据异常"}
    """

    // MARK: - 解码

    func testStatusDecodesGoZeroValuesAndRuns() throws {
        // 未配置：route_id 空、weekdays 为 null、time 空串；活动任务 + 最近任务（带上游结果）
        let json = """
        {"credentials_set":true,"username":"2024000000001",
         "config":{"route_id":"","field_id":0,
                   "options":{"speed_kmh":0,"cadence":0,"duration_seconds":0,"coordinate_system":""},
                   "schedule":{"enabled":false,"time":"","weekdays":null}},
         "active_run":{"id":"a","request_key":"manual/k","source":"manual","state":"running","principal":"u:x",
                       "sport_id":"s1","created_at":1000,"begin_at":2000,"end_at":1202000,"updated_at":2000,
                       "next_check_at":0,"checks":0,"error":"","sensor_state":""},
         "latest_run":{"id":"b","request_key":"schedule/2026-10-16","source":"schedule","state":"invalid",
                       "sport_id":"remote-1","created_at":1,"begin_at":2,"end_at":3,"updated_at":4,
                       "next_check_at":0,"checks":1,"error":"创高将本次运动判为无效：数据异常（原因码 24）",
                       "sensor_state":"zip","result":\(Self.invalidRecord),
                       "diagnostics":{"payload_sha256":"x","save_finished_at":5,"save_error":""}},
         "next_run_at":0,"server_time":5000,"time_zone":"Asia/Shanghai"}
        """
        let status = try JSONDecoder().decode(ChingaoStatus.self, from: Data(json.utf8))
        XCTAssertTrue(status.credentialsSet)
        XCTAssertFalse(status.config.isConfigured)
        XCTAssertEqual(status.config.schedule, .off)
        XCTAssertNil(status.nextRunDate)

        let active = try XCTUnwrap(status.activeRun)
        XCTAssertEqual(active.state, .running)
        XCTAssertTrue(active.state.isActive)
        XCTAssertEqual(active.endDate, Date(milliseconds: 1_202_000))

        let latest = try XCTUnwrap(status.latestRun)
        XCTAssertTrue(latest.isScheduled)
        XCTAssertEqual(latest.state, .invalid)
        XCTAssertTrue(latest.state.canReconcile)
        XCTAssertEqual(latest.diagnostics?.saveFinishedAt, 5)
        let record = try XCTUnwrap(latest.result)
        XCTAssertEqual(record.verdict, .invalid)
        XCTAssertTrue(record.isCheckStatusKnown, "无效记录的 -2 不单独展示审核状态码")
        XCTAssertEqual(record.invalidReason, "24")
        XCTAssertEqual(record.odometer, "3.60")
        // 原因码 24 资料未收录：展示上游 tip + 代码
        XCTAssertNil(ChingaoRecord.reasonText(code: "24"))
        XCTAssertTrue(ChingaoFormat.invalidReason(record)?.contains("24") == true)
        // 北京时间 20:39:37 = UTC 12:39:37
        XCTAssertEqual(record.beginDate, BeijingTime.date(year: 2026, month: 10, day: 16, hour: 20, minute: 39).addingTimeInterval(37))
    }

    func testRecordScalarsAndLegacyReasonField() throws {
        // 数字形态的字段、旧资料字段名 inValidReason、未知状态
        let json = #"[{"sportId":7,"isValid":1,"odometer":3.2,"inValidReason":"","stepCount":3000},{"isValid":"0","inValidReason":"14"}]"#
        let records = try JSONDecoder().decode([ChingaoRecord].self, from: Data(json.utf8))
        XCTAssertEqual(records[0].sportID, "7")
        XCTAssertEqual(records[0].verdict, .valid)
        XCTAssertEqual(records[0].odometer, "3.2")
        XCTAssertEqual(records[0].stepCount, "3000")
        XCTAssertEqual(records[1].verdict, .undetermined)
        XCTAssertEqual(records[1].invalidReason, "14")
        XCTAssertNil(ChingaoFormat.invalidReason(records[1]), "非无效记录不显示原因")
    }

    /// 2026-10 实测（脱敏）：保存回包与入库时为 checkStatus=0「提交成功，待审核」，审核通过后运动列表为
    /// checkStatus=1「有效，纳入考核的跑步次数1次 」（末尾带空格）；字段可能是数字。与服务端 testdata 同形
    func testReviewVerdictFromRealShapes() throws {
        let json = """
        [{"sportId":"remote-1","beginTime":"2026-10-21 08:45:43","isValid":1,"checkStatus":0,"tip":"提交成功，待审核"},
         {"sportId":"remote-2","beginTime":"2026-10-21 09:45:43","isValid":"1","checkStatus":"1","tip":"有效，纳入考核的跑步次数1次 "},
         {"sportId":"remote-3","beginTime":"2026-10-19 11:15:29","isValid":"1","checkStatus":"7"}]
        """
        let records = try JSONDecoder().decode([ChingaoRecord].self, from: Data(json.utf8))
        XCTAssertEqual(records.map(\.verdict), [.pendingReview, .approved, .valid])
        XCTAssertEqual(records.map(\.isCheckStatusKnown), [true, true, false], "未收录的审核状态码原样展示")
        XCTAssertEqual(ChingaoFormat.tip(records[1]), "有效，纳入考核的跑步次数1次")
        XCTAssertNil(ChingaoFormat.tip(records[2]))
        XCTAssertNil(ChingaoFormat.invalidReason(records[0]))
        // 上游按时间升序，界面最新在前
        XCTAssertEqual(ChingaoRecord.newestFirst(records).map(\.sportID), ["remote-2", "remote-1", "remote-3"])
    }

    func testRunFollowingReviewDecodes() throws {
        let json = """
        {"id":"r","source":"manual","state":"completed","sport_id":"remote-1","created_at":1,
         "next_review_at":1792545140381,"review_checks":1,
         "result":{"sportId":"remote-1","isValid":"1","checkStatus":"0","tip":"提交成功，待审核"},
         "diagnostics":{"payload_sha256":"x","review_observed_at":0}}
        """
        var run = try JSONDecoder().decode(ChingaoRun.self, from: Data(json.utf8))
        XCTAssertEqual(run.nextReviewAt, 1_792_545_140_381)
        XCTAssertTrue(run.isFollowingReview)
        XCTAssertEqual(run.symbol, "clock")
        // 审核通过后服务器清零 next_review_at；旧服务器不返回该字段时同样视为不跟进
        run.result?.checkStatus = "1"
        XCTAssertFalse(run.isFollowingReview)
        XCTAssertEqual(run.symbol, ChingaoRunState.completed.symbol)
        let legacy = try JSONDecoder().decode(ChingaoRun.self, from: Data(#"{"id":"x","state":"completed","created_at":1}"#.utf8))
        XCTAssertEqual(legacy.nextReviewAt, 0)
    }

    func testUnknownRunStateFallsBack() throws {
        let json = #"{"id":"x","source":"manual","state":"teleported","created_at":1}"#
        let run = try JSONDecoder().decode(ChingaoRun.self, from: Data(json.utf8))
        XCTAssertEqual(run.state, .unrecognized)
        XCTAssertFalse(run.state.isActive)
    }

    // MARK: - 配置编码

    func testConfigEncodesOnlyKnownFields() throws {
        // 服务端 DisallowUnknownFields 且拒绝 options.coordinate_system 非空：不能编码它；空日期不编码
        let config = ChingaoConfig(
            routeID: "r", fieldID: 27, options: .suggested,
            schedule: .init(enabled: true, time: "19:30", weekdays: [5, 1, 3], startDate: "2026-10-16", endDate: nil))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config.normalizedForUpload())) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["route_id", "field_id", "options", "schedule"])
        let options = try XCTUnwrap(object["options"] as? [String: Any])
        XCTAssertEqual(Set(options.keys), ["speed_kmh", "cadence", "duration_seconds"])
        let schedule = try XCTUnwrap(object["schedule"] as? [String: Any])
        XCTAssertEqual(Set(schedule.keys), ["enabled", "time", "weekdays", "start_date"])
        XCTAssertEqual(schedule["weekdays"] as? [Int], [1, 3, 5], "星期升序")
    }

    func testScheduleJitterRoundTripAndServerSupport() throws {
        // 新版服务端总带 jitter_minutes（零值也不省略）；旧版没有这个键 → nil，表示不支持
        let modern = try JSONDecoder().decode(ChingaoConfig.Schedule.self, from: Data(
            #"{"enabled":true,"time":"19:30","jitter_minutes":0,"weekdays":[1]}"#.utf8))
        XCTAssertEqual(modern.jitterMinutes, 0)
        XCTAssertTrue(modern.supportsJitter)
        let legacy = try JSONDecoder().decode(ChingaoConfig.Schedule.self, from: Data(
            #"{"enabled":true,"time":"19:30","weekdays":[1]}"#.utf8))
        XCTAssertNil(legacy.jitterMinutes)
        XCTAssertFalse(legacy.supportsJitter)

        // 旧版服务端 DisallowUnknownFields：不支持时不能编码该键；支持时零值也照常上传
        let legacyBody = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil(legacyBody["jitter_minutes"])
        var jittered = modern
        jittered.jitterMinutes = 15
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(jittered)) as? [String: Any])
        XCTAssertEqual(body["jitter_minutes"] as? Int, 15)
        XCTAssertTrue(jittered.summary.hasPrefix("19:15–19:45 · "), "有波动时摘要写开始时刻的窗口：\(jittered.summary)")
        XCTAssertTrue(modern.summary.hasPrefix("19:30 · "), "不波动时摘要只写时刻")
    }

    func testJitterMustStayWithinBeijingDay() {
        var config = ChingaoModel.emptyDraft
        config.routeID = "r"
        config.fieldID = 27
        // 与服务端 Validate 同口径：time ± N 不能跨过午夜
        for (time, jitter, ok) in [("23:55", 10, false), ("00:05", 10, false), ("23:49", 10, true),
                                   ("00:10", 10, true), ("23:55", 0, true)] {
            config.schedule = .init(enabled: true, time: time, jitterMinutes: jitter, weekdays: [1], startDate: nil, endDate: nil)
            XCTAssertEqual(config.blockingProblem == nil, ok, "\(time) ±\(jitter)")
        }
        config.schedule = .init(enabled: true, time: "23:55", weekdays: [1], startDate: nil, endDate: nil)
        XCTAssertNil(config.blockingProblem, "服务端不支持波动时不检查")
    }

    func testNormalizeClearsPartialDisabledSchedule() {
        var config = ChingaoModel.emptyDraft
        // 关闭且没选星期：整体清空（服务端对部分填写的定时报参数错误）
        config.schedule = .init(enabled: false, time: "19:00", weekdays: [], startDate: nil, endDate: nil)
        XCTAssertEqual(config.normalizedForUpload().schedule, .off)
        // 关闭但时间、星期齐全：保留，下次打开沿用
        config.schedule = .init(enabled: false, time: "19:00", weekdays: [2], startDate: nil, endDate: nil)
        XCTAssertEqual(config.normalizedForUpload().schedule.weekdays, [2])
    }

    // MARK: - 请求

    func testStartRunSendsIdempotencyKey() async throws {
        stub(["/v1/chingao/runs": (202, #"{"id":"r1","source":"manual","state":"failed","created_at":1,"error":"当前不在场地允许运动时段"}"#)])
        let run = try await makeClient().startChingaoRun(idempotencyKey: "app-1")
        // 202 也要检查 state：准备阶段失败同样返回任务
        XCTAssertEqual(run.state, .failed)
        let request = try XCTUnwrap(StubURLProtocol.recordedRequests.last)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://guardian.example/v1/chingao/runs")
        XCTAssertEqual(request.headers["idempotency-key"], "app-1")
        XCTAssertEqual(request.headers["authorization"], "Bearer tok")
        XCTAssertTrue(request.body.isEmpty, "启动请求无请求体")
    }

    func testRouteUploadIsMultipart() async throws {
        stub(["/v1/chingao/routes": (201, #"{"id":"r","name":"操场","coordinate_system":"wgs84","points":[{"lat":30.5,"lon":104.0},{"lat":30.6,"lon":104.1}],"created_at":1}"#)])
        let route = try await makeClient().uploadChingaoRoute(
            name: "操场", coordinateSystem: "wgs84", fileName: "track.kml", data: Data("<kml/>".utf8))
        XCTAssertEqual(route.points.count, 2)
        let request = try XCTUnwrap(StubURLProtocol.recordedRequests.last)
        XCTAssertEqual(request.method, "POST")
        XCTAssertTrue(request.headers["content-type"]?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = request.bodyString
        XCTAssertTrue(body.contains("name=\"name\"\r\n\r\n操场\r\n"))
        XCTAssertTrue(body.contains("name=\"coordinate_system\"\r\n\r\nwgs84\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"track.kml\""), "服务端按文件扩展名判断格式")
        XCTAssertTrue(body.contains("<kml/>"))
    }

    func testOldServerMapsToUnsupported() async {
        // 旧镜像没有该路由：Go ServeMux 回纯文本 404
        StubURLProtocol.handler = { _ in (404, ["Content-Type": "text/plain"], Data("404 page not found\n".utf8)) }
        do {
            _ = try await makeClient().chingaoStatus()
            XCTFail("应抛 unsupported")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .unsupported)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        // 业务 404（JSON 错误体）仍是 server 错误
        stub(["/v1/chingao/runs/x": (404, #"{"error":"创高凭据、配置、路线或任务不存在"}"#)])
        do {
            _ = try await makeClient().chingaoRun(id: "x")
            XCTFail("应抛 server")
        } catch let error as GuardianClient.GuardianError {
            XCTAssertEqual(error, .server("创高凭据、配置、路线或任务不存在"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testRecordsAndTotalTolerateNull() async throws {
        stub(["/v1/chingao/records": (200, #"{"data":null}"#),
              "/v1/chingao/total": (200, #"{"data":{"datas":[{"unit":"次","des":"跑步次数","value":30}]}}"#)])
        let client = makeClient()
        let records = try await client.chingaoRecords()
        XCTAssertTrue(records.isEmpty)
        let stats = try await client.chingaoTermTotal()
        XCTAssertEqual(stats, [ChingaoTermStat(title: "跑步次数", value: "30", unit: "次")])
    }

    // MARK: - 启动幂等键

    @MainActor
    func testStartKeyKeptOnlyWhenOutcomeUnknown() async throws {
        let defaults = UserDefaults(suiteName: "chingao-key-\(UUID().uuidString)")!
        let client = makeClient()
        let model = ChingaoModel(provider: { client }, defaults: defaults)

        // 无响应（传输失败）：保留键，重试必须沿用
        StubURLProtocol.handler = { _ in nil }
        do {
            _ = try await model.startRun()
            XCTFail("应抛传输错误")
        } catch {}
        let kept = try XCTUnwrap(model.pendingStartKey)

        // 重试：服务端按同一键返回原任务；拿到明确响应后清除
        stub(["/v1/chingao/runs": (202, #"{"id":"r1","source":"manual","state":"running","created_at":1}"#),
              "/v1/chingao/status": (200, #"{"credentials_set":true,"username":"u","config":{"route_id":"","field_id":0,"options":{"speed_kmh":0,"cadence":0,"duration_seconds":0},"schedule":{"enabled":false,"time":"","weekdays":null}},"next_run_at":0,"server_time":1}"#)])
        _ = try await model.startRun()
        let retry = StubURLProtocol.recordedRequests.last { $0.url.path == "/v1/chingao/runs" }
        XCTAssertEqual(retry?.headers["idempotency-key"], kept)
        XCTAssertNil(model.pendingStartKey)

        // 明确的业务拒绝（409 已有活动任务）：不保留键，下次是新的启动
        stub(["/v1/chingao/runs": (409, #"{"error":"已有运动正在执行，或请求标识已被使用"}"#)])
        do {
            _ = try await model.startRun()
            XCTFail("应抛 server")
        } catch {}
        XCTAssertNil(model.pendingStartKey)
    }

    func testEditableDraftAndValidation() {
        // 服务端零值配置 → 草稿给默认参数
        let zero = ChingaoConfig(routeID: "", fieldID: 0, options: .init(speedKmh: 0, cadence: 0, durationSeconds: 0), schedule: .off)
        var draft = ChingaoModel.draft(from: zero)
        XCTAssertEqual(draft.options, .suggested)
        XCTAssertNotNil(draft.blockingProblem, "未选路线不能保存")
        draft.routeID = "r"
        XCTAssertNotNil(draft.blockingProblem, "未选场地不能保存")
        draft.fieldID = 27
        XCTAssertNil(draft.blockingProblem)
        XCTAssertTrue(draft.differs(from: zero))

        // 定时：开启却没选星期、结束早于开始都不能保存
        draft.schedule = .init(enabled: true, time: "19:00", weekdays: [], startDate: nil, endDate: nil)
        XCTAssertNotNil(draft.blockingProblem)
        draft.schedule = .init(enabled: true, time: "19:00", weekdays: [3, 1], startDate: "2026-10-20", endDate: "2026-10-19")
        XCTAssertNotNil(draft.blockingProblem)
        draft.schedule.endDate = "2026-10-20"
        XCTAssertNil(draft.blockingProblem, "起止同一天合法")

        // 星期顺序不同不算改动
        var reordered = draft
        reordered.schedule.weekdays = [1, 3]
        XCTAssertFalse(reordered.differs(from: draft))
    }

    @MainActor
    func testSaveSendsWholeNormalizedConfig() async throws {
        let client = makeClient()
        let model = ChingaoModel(provider: { client }, defaults: UserDefaults(suiteName: "chingao-save-\(UUID().uuidString)")!)
        stub(["/v1/chingao/config": (200, #"{"ok":true}"#),
              "/v1/chingao/status": (200, #"{"credentials_set":true,"username":"u","config":{"route_id":"r","field_id":27,"options":{"speed_kmh":11.5,"cadence":170,"duration_seconds":1200},"schedule":{"enabled":false,"time":"","weekdays":null}},"next_run_at":0,"server_time":1}"#)])
        let config = ChingaoConfig(routeID: "r", fieldID: 27, options: .suggested,
                                   schedule: .init(enabled: false, time: "19:00", weekdays: [], startDate: nil, endDate: nil))
        try await model.save(config)
        let put = try XCTUnwrap(StubURLProtocol.recordedRequests.last { $0.url.path == "/v1/chingao/config" })
        XCTAssertEqual(put.method, "PUT")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: put.body) as? [String: Any])
        let schedule = try XCTUnwrap(body["schedule"] as? [String: Any])
        XCTAssertEqual(schedule["time"] as? String, "", "关闭且没选星期的定时整体清空后再上传")
        // 保存后刷新状态
        XCTAssertTrue(model.isConfigured)
    }

    // MARK: - 估算与坐标

    private let field = ChingaoField(id: 27, sportType: 2, name: "二号运动场", minDistanceKm: 3, minMinutes: 0,
                                     minSpeedKmh: 1, maxSpeedKmh: 17)

    func testDistanceEstimateMatchesServerFormula() {
        // 20 分钟是安全时限；正常预期以距离停止目标为准，保守值仍表示时限内的可达能力。
        let options = ChingaoConfig.Options.suggested
        XCTAssertEqual(ChingaoEstimate.distanceMeters(options: options, field: field, conservative: false), 3035, accuracy: 0.01)
        XCTAssertEqual(ChingaoEstimate.distanceMeters(options: options, field: field, conservative: true), 3239.526, accuracy: 0.01)
        XCTAssertNil(ChingaoEstimate.problem(options: options, field: field))

        // 9 km/h × 20 分钟最不利估算 2.45 公里 < 3：服务端会在申请运动 ID 前失败
        let slow = ChingaoConfig.Options(speedKmh: 9, cadence: 170, durationSeconds: 1200)
        XCTAssertEqual(ChingaoEstimate.distanceMeters(options: slow, field: field, conservative: true), 2451.730, accuracy: 0.01)
        XCTAssertNotNil(ChingaoEstimate.problem(options: slow, field: field))

        // 超出场地时速范围
        let fast = ChingaoConfig.Options(speedKmh: 18, cadence: 170, durationSeconds: 1200)
        XCTAssertNotNil(ChingaoEstimate.problem(options: fast, field: field))
    }

    func testDistanceStopEstimateHonorsMinimumTimeAndMargin() {
        let options = ChingaoConfig.Options.suggested
        var timed = field
        timed.minMinutes = 20
        XCTAssertEqual(ChingaoEstimate.distanceMeters(options: options, field: timed, conservative: false), 3623.859, accuracy: 0.01)
        var longer = field
        longer.minDistanceKm = 4
        XCTAssertEqual(ChingaoEstimate.minimumTargetMeters(field: longer), 4020)
        XCTAssertNotNil(ChingaoEstimate.problem(options: options, field: longer))
        var unspecified = field
        unspecified.minDistanceKm = 0
        XCTAssertEqual(ChingaoEstimate.minimumTargetMeters(field: unspecified), 3020)
    }

    func testCoordinateConversionAndBoundary() {
        // 与服务端 wgs84ToGCJ02 同式（期望值由同一公式离线计算）
        let converted = ChingaoGeo.wgs84ToGCJ02(CLLocationCoordinate2D(latitude: 30.5585, longitude: 103.9978))
        XCTAssertEqual(converted.latitude, 30.555870081686187, accuracy: 1e-9)
        XCTAssertEqual(converted.longitude, 104.00006150756693, accuracy: 1e-9)
        // 境外坐标原样返回
        let abroad = ChingaoGeo.wgs84ToGCJ02(CLLocationCoordinate2D(latitude: 37.33, longitude: -122.03))
        XCTAssertEqual(abroad.latitude, 37.33)

        var boxed = field
        boxed.boundary = "30.0,104.0;30.0,104.01;30.01,104.01;30.01,104.0"
        XCTAssertEqual(boxed.boundaryPolygon.count, 4)
        let route = ChingaoRoute(
            id: "r", name: "r", coordinateSystem: "gcj02",
            points: [ChingaoPoint(lat: 30.005, lon: 104.005), ChingaoPoint(lat: 30.02, lon: 104.005),
                     ChingaoPoint(lat: 30.005, lon: 104.006)],
            createdAt: 0)
        XCTAssertEqual(ChingaoGeo.pointsOutside(route: route, field: boxed), 1)
        XCTAssertFalse(route.isClosed, "首尾相距超过 1 米为往返路线")
        // 围栏缺失时不做本地校验
        XCTAssertEqual(ChingaoGeo.pointsOutside(route: route, field: field), 0)
    }
}
