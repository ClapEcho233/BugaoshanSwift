import XCTest
@testable import BugaoshanSwift

/// 综测（XscQeAuth + QeService）测试：
/// SSO 链 fixture → token 解析 / principal 绑定 / 失效恢复 / API 层 401 单次重放。
/// 全部经 StubURLProtocol / StubTransport 打桩，不发真实请求。
final class XscQeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    override func tearDown() {
        StubURLProtocol.reset()
        QeService.transportOverride = nil
        super.tearDown()
    }

    // MARK: - 工具

    private func makeScuAuthReady() async -> ScuAuth {
        let secure = InMemorySecureStore()
        let defaults = InMemoryDefaultsStore()
        let auth = ScuAuth(
            transport: StubTransport(),
            secure: secure,
            defaults: defaults,
            log: AuthLogger.shared,
            cookieClientFactory: {
                CookieClient(log: AuthLogger.shared, sessionConfiguration: StubURLProtocol.makeConfig())
            }
        )
        await secure.write(StorageKeys.scuAccessToken, "scu-tok")
        let binding: [String: String] = [
            "principal": "user1",
            "tokenFingerprint": tokenFingerprint("scu-tok"),
        ]
        await secure.write(
            StorageKeys.scuPrincipalBinding,
            String(data: try! JSONSerialization.data(withJSONObject: binding), encoding: .utf8)!
        )
        await defaults.setInt(StorageKeys.scuLoginTimestamp, Int(Date().timeIntervalSince1970))
        await auth.restoreFromStorage()
        // session/save 成功
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"success":true}"#.utf8)) }
        return auth
    }

    /// StuIndex 落地 HTML（token/refresh_token 形态与 H5 实测一致）
    private static let stuIndexHtml = """
    <script>
    sessionStorage.setItem('token','qe-token-abc123');
    sessionStorage.setItem('refresh_token','qe-refresh-xyz');
    sessionStorage.setItem('state','AppState');
    window.location.replace('https://xsc.scu.edu.cn/QEPhone/Phone/index.html#/StuIndex');
    </script>
    """

    private func stubSsoSuccess() {
        StubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "id.scu.edu.cn", url.path.contains("scdxplugin_jwt67") {
                // 302 → xsc StuIndex（模拟插件签发 id_token 后跳转）
                return (302, ["Location": "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/AppLogin/StuIndex?id_token=jwt"], Data())
            }
            if url.host == "xsc.scu.edu.cn", url.path.contains("StuIndex") {
                return (200, [:], Data(XscQeTests.stuIndexHtml.utf8))
            }
            return (200, [:], Data(#"{"success":true}"#.utf8))
        }
    }

    // MARK: - XscQeAuth

    func testSsoLoginParsesTokenAndSendsBearer() async throws {
        let scuAuth = await makeScuAuthReady()
        let secure = InMemorySecureStore()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: secure)
        stubSsoSuccess()

        let token = try await qe.getToken()
        XCTAssertEqual(token, "qe-token-abc123")

        // 首跳必须带 SCU Bearer；SSO 链只走一次（缓存生效）
        let ssoRequests = StubURLProtocol.recordedRequests.filter {
            $0.url.host == "id.scu.edu.cn" && $0.url.path.contains("scdxplugin_jwt67")
        }
        XCTAssertEqual(ssoRequests.count, 1)
        XCTAssertEqual(
            ssoRequests[0].headers["Authorization"] ?? ssoRequests[0].headers["authorization"],
            "Bearer scu-tok"
        )

        // 缓存：再次 getToken 不重走 SSO
        _ = try await qe.getToken()
        let count = StubURLProtocol.recordedRequests.count
        XCTAssertEqual(
            StubURLProtocol.recordedRequests.filter {
                $0.url.host == "id.scu.edu.cn" && $0.url.path.contains("scdxplugin_jwt67")
            }.count, 1
        )
        XCTAssertLessThanOrEqual(StubURLProtocol.recordedRequests.count, count)
        let ready = await qe.isReady
        XCTAssertTrue(ready)

        // 持久化包含 principal 绑定
        let persisted = await secure.read(StorageKeys.qeSession)
        XCTAssertNotNil(persisted)
        XCTAssertTrue(persisted!.contains("user1"))
    }

    func testSsoRejectedIsUnauthenticated() async throws {
        let scuAuth = await makeScuAuthReady()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: InMemorySecureStore())
        StubURLProtocol.handler = { request in
            // 两个候选入口都拒绝（id.scu 的综测入口）
            if request.url!.host == "id.scu.edu.cn" {
                return (403, [:], Data())
            }
            return (200, [:], Data(#"{"success":true}"#.utf8))
        }
        do {
            _ = try await qe.getToken()
            XCTFail("应抛未认证")
        } catch let error as SCUError {
            XCTAssertTrue(error.isUnauthenticated)
        }
    }

    func testSsoLandingOnLoginPageIsUnauthenticated() async throws {
        let scuAuth = await makeScuAuthReady()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: InMemorySecureStore())
        StubURLProtocol.handler = { _ in
            (200, [:], Data("<html><title>统一身份认证登录</title></html>".utf8))
        }
        do {
            _ = try await qe.getToken()
            XCTFail("落到登录页应判根会话失效")
        } catch let error as SCUError {
            XCTAssertTrue(error.isUnauthenticated)
        }
    }

    func testSsoMissingTokenIsServiceError() async throws {
        let scuAuth = await makeScuAuthReady()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: InMemorySecureStore())
        StubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "id.scu.edu.cn" && url.path.contains("jwt67") {
                // SSO 成功但落地页无 token（非登录页）
                return (200, [:], Data("<html><body>unrelated page</body></html>".utf8))
            }
            return (200, [:], Data(#"{"success":true}"#.utf8))
        }
        do {
            _ = try await qe.getToken()
            XCTFail("无 token 应抛服务错误")
        } catch let error as SCUError {
            XCTAssertFalse(error.isUnauthenticated)
        }
    }

    func testRestoreFromStoragePrincipalBinding() async throws {
        let scuAuth = await makeScuAuthReady()
        let secure = InMemorySecureStore()
        let session: [String: Any] = [
            "token": "old-token",
            "refreshToken": "old-refresh",
            "scuPrincipal": "user1",
        ]
        await secure.write(
            StorageKeys.qeSession,
            String(data: try JSONSerialization.data(withJSONObject: session), encoding: .utf8)!
        )
        let qe = XscQeAuth(scuAuth: scuAuth, secure: secure)
        await qe.restoreFromStorage()
        let restored = await qe.tokenIfBound()
        XCTAssertEqual(restored, "old-token")

        // principal 不一致 → 不恢复
        let secure2 = InMemorySecureStore()
        await secure2.write(
            StorageKeys.qeSession,
            String(data: try JSONSerialization.data(withJSONObject: [
                "token": "old-token", "scuPrincipal": "someone-else",
            ] as [String: Any]), encoding: .utf8)!
        )
        let qe2 = XscQeAuth(scuAuth: scuAuth, secure: secure2)
        await qe2.restoreFromStorage()
        let notRestored = await qe2.tokenIfBound()
        XCTAssertNil(notRestored)
    }

    func testRecoverExpiredSessionReLogin() async throws {
        let scuAuth = await makeScuAuthReady()
        let secure = InMemorySecureStore()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: secure)
        stubSsoSuccess()
        _ = try await qe.getToken()

        let ok = await qe.recoverExpiredSession()
        XCTAssertTrue(ok)
        let newToken = await qe.tokenIfBound()
        XCTAssertEqual(newToken, "qe-token-abc123")
    }

    // MARK: - QeApiService（token 获取 + 401 单次重放）

    func testApiServiceRetriesOnceOn401() async throws {
        let scuAuth = await makeScuAuthReady()
        let secure = InMemorySecureStore()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: secure)
        stubSsoSuccess()
        _ = try await qe.getToken()

        let stub = StubTransport()
        QeService.transportOverride = stub
        var calls = 0
        // StubTransport 桩一次性消费：首错后重放需第二个桩
        stub.add(match: { $0.url.path.contains("GetIndex") }) {
            calls += 1
            return HTTPResponse(
                statusCode: 401, headers: [:], body: Data(),
                finalURL: URL(string: "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api/StudentJudge2/GetIndex")!
            )
        }
        stub.add(match: { $0.url.path.contains("GetIndex") }) {
            HTTPResponse(
                statusCode: 200, headers: [:],
                body: Data(#"{"StuInfo":{"Name":"张三"},"FiveEduColumn":[],"KSScore":[],"IsReportConfirm":true}"#.utf8),
                finalURL: URL(string: "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api/StudentJudge2/GetIndex")!
            )
        }

        let api = QeApiService(auth: qe)
        // 401 会触发 recoverExpiredSession（重走 SSO；StubURLProtocol stub 仍生效）
        let index = try await api.getIndex()
        XCTAssertEqual(index.stuName, "张三")
        let getIndexCalls = stub.recordedRequests.filter { $0.url.path.contains("GetIndex") }.count
        XCTAssertEqual(getIndexCalls, 2, "401 后应精确重放一次")
    }

    func testSaveApplyActivityFormEncoding() async throws {
        let scuAuth = await makeScuAuthReady()
        let qe = XscQeAuth(scuAuth: scuAuth, secure: InMemorySecureStore())
        stubSsoSuccess()
        _ = try await qe.getToken()

        let stub = StubTransport()
        QeService.transportOverride = stub
        stub.add(match: { $0.url.path.contains("SaveApplyActivity") }) {
            HTTPResponse(
                statusCode: 200, headers: [:],
                body: Data(#"{"errcode":0,"errmsg":"报名成功"}"#.utf8),
                finalURL: URL(string: "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api/StudentJudge2/SaveApplyActivity")!
            )
        }

        let api = QeApiService(auth: qe)
        let result = try await api.saveApplyActivity(actionId: "guid-1", userRole: "队员")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.errmsg, "报名成功")

        let req = stub.recordedRequests[0]
        XCTAssertEqual(req.method, "POST")
        let body = String(data: req.body ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("ActionId=guid-1"), "表单应含 ActionId，实际: \(body)")
        XCTAssertTrue(body.contains("UserRole="), "表单应含 UserRole，实际: \(body)")
        XCTAssertEqual(req.headers["Referer"] ?? req.headers["referer"], QeService.referer)
        XCTAssertEqual(
            req.headers["User-Agent"] ?? req.headers["user-agent"],
            Constants.userAgent,
            "必须用与 token 签发一致的桌面 UA（token 与 UA 绑定）"
        )
        XCTAssertTrue(
            (req.headers["Authorization"] ?? "").hasPrefix("Bearer qe-token-abc123")
        )
    }

    // MARK: - 模型解析（字段名与 H5/抓包逐字对齐）

    func testParseActivityListFromFixture() throws {
        let fixture = """
        {
          "YearTime":[{"text":"2026-2027学年第一学期","value":"2026-2027-1"}],
          "ActionType":[{"text":"基础性评价","value":"20F678B3-7770-4C78-AC14-B9853E29B2F6"}],
          "ActivityLevel":[{"text":"校级","value":"1"}],
          "CYStatus":[{"text":"已参与","value":"1"}],
          "PageData": {
            "CurrentPage":1, "TotalPages":1, "TotalItems":6, "ItemsPerPage":10,
            "Items": [{
              "Id":"34ccadc1-1234","ActionName":"团日活动","PublishUnitName":"网安0101班",
              "ActionTime":"2026-09-16 15:30:00至2026-09-18 16:00:00",
              "BMTime":"2026-09-16 20:02:00至2026-09-19 15:30:00",
              "ActionField":"江安一教B座B503","ActionType":"德育素质","TypeName":"班团会议",
              "ActionLevel":"班级","SignStatus":"1","ActivityStus":"7",
              "RoleName":"","QDStatus":"1","QTStatus":"1","IsQD":"1","IsQT":"0"
            }]
          }
        }
        """
        let json = try SafeJSON.parseObject(fixture, api: "fixture")
        let result = QeActivityListResult.fromJson(json)
        XCTAssertEqual(result.yearTime.count, 1)
        XCTAssertEqual(result.page.items.count, 1)
        let item = result.page.items[0]
        XCTAssertEqual(item.id, "34ccadc1-1234")
        XCTAssertEqual(item.typeName, "班团会议")
        XCTAssertTrue(item.isSignedUp)
        XCTAssertEqual(item.qdStatus, "1")
        XCTAssertEqual(item.isQT, "0")
    }

    func testParseActivityDetailFromFixture() throws {
        let fixture = """
        {"Data":{
          "Id":"2b65e14a-c805","YearTerm":"2026-2027学年第1学期","ApplyDate":"2026-09-23",
          "PublishUnitName":"网络空间安全学院","ApplyMenName":"李**","UserId":"李**",
          "ActionName":"草坪音乐节","ActionBigType":"美育素质","ActionType":"","ObjectType":"","ActionLevel":"院级",
          "ActivityTime":"2026-09-29 19:00:00至2026-09-29 21:00:00",
          "BMTime":"2026-09-23 12:30:00至2026-09-29 19:00:00",
          "LimitNum":"13","IsQD":"1","IsQT":"0",
          "QDTime":"2026-09-29 18:40:00至2026-09-29 19:10:00","QTTime":"",
          "QDTypeName":"拍照签到","QDMemo":"请同学们在规定时间段内进行签到",
          "ActionField":"望江校区体育中心露天体育场","ActionIntro":"","Memo":"",
          "CollegeNoLimit":"网络空间安全学院","SpecialtyNameLimit":"无限制",
          "SignStatus":"0","UserRole":null
         },
         "ActionRole":[{"text":"队员","value":"队员"},{"text":"负责人","value":"负责人"}],
         "ActionRoleIndex":0,"ActionRoleText":""}
        """
        let json = try SafeJSON.parseObject(fixture, api: "fixture")
        let detail = QeActivityDetail.fromJson(json)
        XCTAssertEqual(detail.actionName, "草坪音乐节")
        XCTAssertEqual(detail.qdTypeName, "拍照签到")
        XCTAssertEqual(detail.limitNum, "13")
        XCTAssertFalse(detail.isSignedUp)
        XCTAssertEqual(detail.actionRole.map(\.text), ["队员", "负责人"])
    }

    func testParseSignInfoRoundTrip() throws {
        let fixture = """
        {"Id":"sign-1","ActionName":"音乐会","QDType":"3","QDTypeName":"拍照签到",
         "ServiceUploadUrl":"/QEPhone/PhoneAPI/Upload/File","FileList":[],"QDParam":"","Content":""}
        """
        let json = try SafeJSON.parseObject(fixture, api: "fixture")
        var info = QeSignInfo(raw: json)
        XCTAssertEqual(info.serviceUploadUrl, "/QEPhone/PhoneAPI/Upload/File")
        info.appendFile(address: "/files/a.jpg")
        info.qdParam = "8888"
        let serialized = try info.serialized()
        let back = try SafeJSON.parseObject(serialized, api: "roundtrip")
        let files = SafeJSON.objectList(back["FileList"] as? [Any] ?? [])
        XCTAssertEqual(SafeJSON.string(files.first?["Address"]), "/files/a.jpg")
        XCTAssertEqual(SafeJSON.string(back["QDParam"]), "8888")
        XCTAssertEqual(SafeJSON.string(back["Id"]), "sign-1", "原始字段必须原样保留")
    }

    func testParseReportFixtures() throws {
        let listFixture = """
        {"YearTime":[{"text":"2025-2026学年","value":"2025-2026"}],
         "PageData":{"Items":[{
           "Id":"rep-1","YearTime":"2025-2026学年","StudyScore":"88.5",
           "TypeScore1":"10","TypeScore2":"9","TypeScore3":"8","TypeScore4":"7","TypeScore5":"6",
           "SumScore":"92.5","SumClassRank":"3/60","SumSpecialtyRank":"9/240"}]}}
        """
        let list = QeReportListResult.fromJson(
            try SafeJSON.parseObject(listFixture, api: "fixture"))
        XCTAssertEqual(list.page.items.count, 1)
        XCTAssertEqual(list.page.items[0].sumScore, "92.5")
        XCTAssertEqual(list.page.items[0].sumClassRank, "3/60")

        let orderFixture = """
        {"OrderConfig":{"OrderName":"2025-2026学年综测","YearTime":"2025-2026学年","JudgeJc":"初评",
          "StatusName":"待确认","BETime":"","Tip":"","Remark":""},
         "StudentInfo":{"Name":"张三","StudentId":"202514****09","CollegeName":"网络空间安全学院",
          "SpecialtyName":"信息安全","ClassName":"1班"},
         "JudgeScore":{"SumScore":"92.5","StudyScore":"88.5","TypeScore":"4.0","Type":"1",
          "SumClassRankBL":"5%","SumSpecialtyRankBL":"4%","StudyClassRankBL":"6%","StudySpecialtyRankBL":"5%","StatusName":"1"},
         "KSScore":[{"TermNoText":"2025-2026学年第2学期","CourseName":"操作系统","Score":"91"}],
         "ActionTypeList":{}}
        """
        let order = QeReportOrder.fromJson(
            try SafeJSON.parseObject(orderFixture, api: "fixture"))
        XCTAssertEqual(order.studentInfo.name, "张三")
        XCTAssertEqual(order.judgeScore.sumScore, "92.5")
        XCTAssertEqual(order.ksScore.first?["CourseName"], "操作系统")

        let detailFixture = """
        {"TitleName":"德育素质","ClassName":"1班","FiveEduActionAllScore":"6 次",
         "FiveEduActionScore":[{"ActionName":"团日活动","Score":"2 次","ActionTime":"2026-09-16"}],
         "KSScore":[]}
        """
        let detail = QeReportDetail.fromJson(
            try SafeJSON.parseObject(detailFixture, api: "fixture"))
        XCTAssertEqual(detail.titleName, "德育素质")
        XCTAssertEqual(detail.actionScores.first?.score, "2 次")
    }

    func testFiveEduTypeIds() {
        // 服务端约定：0001 德育 … 0005 劳育（GetActivityPageList.typeId / 报告 typeId 共用）
        XCTAssertEqual(QeFiveEduType.allCases.map(\.rawValue), ["0001", "0002", "0003", "0004", "0005"])
        XCTAssertEqual(QeFiveEduType.deyu.label, "德育")
        XCTAssertEqual(QeFiveEduType.laoyu.label, "劳育")
    }
}
