import Foundation
import XCTest
@testable import BugaoshanSwift

/// 成功回包按 8.0.1 原生读字段的调用链构造，不冒称真实成功抓包。
/// -4 验证码 fixture 来自成果包的唯一真实 POST。全部网络打桩，不读取真实账号。
final class ZhidaoTests: XCTestCase {
    private static let session = ZhidaoSession(userID: "123", uuid: "student-uuid", authorization: "test-jwt",
                                              displayName: nil, grayTag: "test-gray")
    private static let input = ZhidaoLoginInput(account: "student@example.com", password: "fake password+&=")
    private static let captcha = #"{"status":"200","msg":"请求成功","rt":{"status":-4,"msg":"滑动验证码错误"}}"#
    private static let courseList = #"{"status":"200","rt":[{"courseId":11,"recruitId":"22","classId":33,"courseName":"测试课程","startTime":"2026-11-16 08:00:00","endTime":"2027-01-01 18:00:00","courseType":2}]}"#
    private static let detail = #"{"status":200,"currentTime":1794787200000,"rt":{"resultStatus":true,"checkId":7,"checkType":2,"checkStatus":3,"createTime":1794787200000,"checkDurationTime":600000,"checkGesture":"teacher-secret"}}"#

    private static func loginBody(uuid: String = "student-uuid", token: String = "test-jwt") throws -> String {
        let jinfo = try ZhidaoCrypto.encrypt("{\"jwt\":\"\(token)\",\"grayTag\":\"test-gray\"}")
        return "{\"status\":\"200\",\"rt\":{\"status\":1,\"userId\":123,\"userUUID\":\"\(uuid)\",\"jinfo\":\"\(jinfo)\"}}"
    }

    private static func form(_ request: HTTPRequest) throws -> [String: String] {
        let raw = String(decoding: try XCTUnwrap(request.body), as: UTF8.self)
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2 else { throw ZhidaoError.invalidResponse }
            result[try XCTUnwrap(String(pieces[0]).removingPercentEncoding)] = try XCTUnwrap(String(pieces[1]).removingPercentEncoding)
        }
        return result
    }

    func testAESMatchesIndependentOpenSSLVectors() throws {
        let cases = [
            ("", "gi1E5W9AdiHF9GffPNQvDg=="),
            ("知到测试 / + &=", "GVCmrsvVop4qMcLmV/L0bfokUh1WUddL+lmnGkt5Cho="),
            (#"{"account":"student@example.com","password":"fake-only"}"#,
             "0yoYUbgekwvY8mUZ5BCNlb1pr+JhlzJzdLVm3Zy8Tx4Pi6r5l2oyLImQUNkgy+eMSf/+5SLkGeoMDz9PC95HzQ=="),
        ]
        for (plaintext, expected) in cases {
            XCTAssertEqual(try ZhidaoCrypto.encrypt(plaintext), expected)
            XCTAssertEqual(try ZhidaoCrypto.decrypt(expected), Data(plaintext.utf8))
        }
        XCTAssertThrowsError(try ZhidaoCrypto.decrypt("not base64"))
    }

    func testLoginPayloadDoesNotMixPushTokenAndAuthorization() async throws {
        let transport = StubTransport()
        transport.addJson(url: "byAccountV5", body: try Self.loginBody())
        let input = ZhidaoLoginInput(account: " student @example.com ", password: " fake password ", validate: "ticket+&=")
        let session = try await ZhidaoAPI(transport: transport).login(input, deviceID: "FDN-TEST")
        XCTAssertEqual(session, Self.session)
        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.url, ZhidaoAPI.loginURL)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.headers["z-version"], "i_801")
        XCTAssertNil(request.headers["Authorization"])
        let fields = try Self.form(request)
        XCTAssertEqual(Set(fields.keys), ["secretStr", "osVersion", "timeNote"])
        XCTAssertEqual(fields["timeNote"], "1515340800")
        let inner = try ZhidaoPayload.object(ZhidaoCrypto.decrypt(XCTUnwrap(fields["secretStr"])))
        XCTAssertEqual(inner["account"] as? String, "student@example.com")
        XCTAssertEqual(inner["password"] as? String, " fake password ")
        XCTAssertEqual(inner["validate"] as? String, "ticket+&=")
        XCTAssertEqual(inner["appVersion"] as? String, "8.0.1")
        XCTAssertNil(inner["areaCode"])
        XCTAssertNil(inner["token"])
        XCTAssertNil(inner["deviceNumber"])
        for key in ["imei", "deviceId", "newDeviceId", "zhsDeviceId"] {
            XCTAssertEqual(inner[key] as? String, "FDN-TEST")
        }
        XCTAssertFalse(String(decoding: request.body ?? Data(), as: UTF8.self).contains("fake password"))
    }

    func testPhonePayloadAndCaptchaAreNotRetried() async throws {
        let transport = StubTransport()
        transport.addJson(url: "byAccountV5", body: Self.captcha)
        do {
            _ = try await ZhidaoAPI(transport: transport).login(
                ZhidaoLoginInput(account: "13800000000", password: "fake"), deviceID: "FDN-TEST")
            XCTFail("应要求用户完成验证码")
        } catch { XCTAssertEqual(error as? ZhidaoError, .captchaRequired) }
        XCTAssertEqual(transport.recordedRequests.count, 1)
        let fields = try Self.form(XCTUnwrap(transport.recordedRequests.first))
        let inner = try ZhidaoPayload.object(ZhidaoCrypto.decrypt(XCTUnwrap(fields["secretStr"])))
        XCTAssertEqual(inner["areaCode"] as? String, "86")
    }

    func testHTTP200DoesNotMeanLoginSucceeded() throws {
        for body in [#"{"status":200}"#, #"{"status":200,"rt":{}}"#,
                     #"{"status":200,"rt":{"status":1,"token":"push-token"}}"#,
                     #"{"status":200,"rt":{"status":1,"userId":123,"userUUID":"u","jinfo":"bad"}}"#] {
            XCTAssertThrowsError(try ZhidaoAPI.parseLogin(Data(body.utf8)))
        }
        XCTAssertThrowsError(try ZhidaoAPI.parseLogin(Data(#"{"status":200,"rt":{"status":-1,"msg":"账号或密码错误"}}"#.utf8))) {
            XCTAssertEqual($0 as? ZhidaoError, .rejected(code: -1, message: "账号或密码错误"))
        }
    }

    func testCourseRequestIncludesOSVersionInSignatureAndRetainsJSON() async throws {
        let transport = StubTransport()
        transport.addJson(url: "getStudyingCourseListV6", body: Self.courseList)
        let courses = try await ZhidaoAPI(transport: transport).courses(session: Self.session)
        let course = try XCTUnwrap(courses.first)
        XCTAssertEqual(course.courseID, "11")
        XCTAssertEqual(course.recruitID, "22")
        XCTAssertEqual(course.classID, "33")
        XCTAssertEqual(course.startDate, BeijingTime.date(year: 2026, month: 11, day: 16, hour: 8))
        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.url, ZhidaoAPI.coursesURL)
        XCTAssertEqual(request.headers["Authorization"], "test-jwt")
        XCTAssertEqual(request.headers["grayTag"], "test-gray")
        let fields = try Self.form(request)
        let json = try XCTUnwrap(fields["jsonStr"])
        XCTAssertEqual(String(decoding: try ZhidaoCrypto.decrypt(XCTUnwrap(fields["secretStr"])), as: UTF8.self), json + "1")
        let inner = try ZhidaoPayload.object(Data(json.utf8))
        XCTAssertEqual(inner["userId"] as? String, "123")
        XCTAssertEqual(inner["pageSize"] as? String, "500")
        XCTAssertEqual(Set(fields.keys), ["jsonStr", "osVersion", "secretStr"])
    }

    func testMalformedCoursesAreNotSilentlyDropped() throws {
        XCTAssertEqual(try ZhidaoAPI.parseCourses(Data(#"{"status":200,"rt":[]}"#.utf8)), [])
        for body in [#"{"status":200,"rt":{}}"#, #"{"status":200,"rt":[{"courseId":11}]}"#, "<html>login</html>"] {
            XCTAssertThrowsError(try ZhidaoAPI.parseCourses(Data(body.utf8)))
        }
    }

    func testClassroomFlowUsesUUIDAndRecruitIDSeparately() async throws {
        let transport = StubTransport()
        transport.addJson(url: "findStudentGroupId", body: #"{"status":200,"rt":{"resultStatus":1,"groupId":99}}"#)
        transport.addJson(url: "checkSigninList", body: #"{"status":200,"rt":{"resultStatus":1,"signinList":[{"checkId":7,"checkType":2}]}}"#)
        let api = ZhidaoAPI(transport: transport)
        let group = try await api.groupID(recruitID: "22", session: Self.session)
        XCTAssertEqual(group, "99")
        let signs = try await api.pendingSignIns(groupID: group, session: Self.session)
        XCTAssertEqual(signs.first?.id, "7")
        XCTAssertNil(signs.first?.status)
        XCTAssertEqual(try Self.form(transport.recordedRequests[0]), ["uuid": "student-uuid", "recruitId": "22"])
        XCTAssertEqual(try Self.form(transport.recordedRequests[1]), ["uuid": "student-uuid", "groupId": "99"])
    }

    func testGestureSubmissionUsesOnlyUserInput() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatStudentCheck", body: #"{"status":200,"currentTime":1794787200000,"rt":{"resultStatus":true,"resultMessage":"签到成功"}}"#)
        let receipt = try await ZhidaoAPI(transport: transport).submitSignIn(checkID: "7", evidence: .gesture("14789"), session: Self.session)
        XCTAssertEqual(receipt.checkID, "7")
        let fields = try Self.form(XCTUnwrap(transport.recordedRequests.first))
        XCTAssertEqual(fields, ["uuid": "student-uuid", "checkId": "7", "checkType": "2",
                                "longitude": "", "latitude": "", "checkGesture": "14789", "expireTime": "0"])
        XCTAssertEqual(transport.recordedRequests.count, 1)
    }

    func testLocationAndRejectedSubmissionDoNotBecomeSuccess() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatStudentCheck", body: #"{"status":200,"rt":{"resultStatus":false,"resultMessage":"不在签到范围"}}"#)
        do {
            _ = try await ZhidaoAPI(transport: transport).submitSignIn(checkID: "7", evidence: .location(
                ZhidaoSignLocation(bd09Latitude: 30.1234567, bd09Longitude: 104.1234567)), session: Self.session)
            XCTFail("应保留签到拒绝结果")
        } catch { XCTAssertEqual(error as? ZhidaoError, .rejected(code: nil, message: "不在签到范围")) }
        let fields = try Self.form(XCTUnwrap(transport.recordedRequests.first))
        XCTAssertEqual(fields["longitude"], "104.123457")
        XCTAssertEqual(fields["latitude"], "30.123457")
        XCTAssertEqual(fields["checkType"], "1")
        XCTAssertEqual(transport.recordedRequests.count, 1)
    }

    func testHistoryCanOnlyQueryCurrentUser() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatCheckStudentHistory", body: #"{"status":200,"rt":{"resultStatus":1,"checkedTimes":1,"unCheckedTimes":0,"checkedRate":"100%","checkStudentHistory":[{"checkId":7,"checkStatus":2,"checkType":2,"checkTime":1794787200000}]}}"#)
        let history = try await ZhidaoAPI(transport: transport).signInHistory(groupID: "99", session: Self.session)
        XCTAssertEqual(history.checkedTimes, 1)
        XCTAssertEqual(history.records.first?.id, "7")
        let fields = try Self.form(XCTUnwrap(transport.recordedRequests.first))
        XCTAssertEqual(fields["sUuid"], Self.session.uuid)
        XCTAssertEqual(fields["isAddMeetingCourseSign"], "1")
    }

    func testInvalidLocationDoesNotSendRequest() async {
        let transport = StubTransport()
        do {
            _ = try await ZhidaoAPI(transport: transport).submitSignIn(checkID: "7", evidence: .location(
                ZhidaoSignLocation(bd09Latitude: .nan, bd09Longitude: 104)), session: Self.session)
            XCTFail("无效位置应在请求前拒绝")
        } catch { XCTAssertEqual(error as? ZhidaoError, .invalidInput) }
        XCTAssertTrue(transport.recordedRequests.isEmpty)
    }

    func testClientPersistsSessionAndKeepsDeviceAfterLogout() async throws {
        let secure = InMemorySecureStore()
        let transport = StubTransport()
        transport.addJson(url: "byAccountV5", body: try Self.loginBody())
        transport.addJson(url: "byAccountV5", body: try Self.loginBody())
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        _ = try await client.login(Self.input)
        let device = await secure.read(ZhidaoClient.deviceStorageKey)
        XCTAssertTrue(device?.hasPrefix("FDN-") == true)
        let restored = await ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport)).restoreSession()
        XCTAssertEqual(restored, Self.session)
        await client.logout()
        let stored = await secure.read(ZhidaoClient.sessionStorageKey)
        XCTAssertNil(stored)
        _ = try await client.login(Self.input)
        let nextDevice = await secure.read(ZhidaoClient.deviceStorageKey)
        XCTAssertEqual(nextDevice, device)
    }

    func testClientRefreshesDetailBeforeSubmission() async throws {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
        let transport = StubTransport()
        transport.addJson(url: "chatCheckInfo", body: Self.detail)
        transport.addJson(url: "chatStudentCheck", body: #"{"status":200,"rt":{"resultStatus":1}}"#)
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        _ = try await client.submitSignIn(checkID: "7", evidence: .gesture("14789"))
        XCTAssertEqual(transport.recordedRequests.count, 2)
        let fields = try Self.form(transport.recordedRequests[1])
        XCTAssertEqual(fields["checkGesture"], "14789")
        XCTAssertFalse(String(decoding: transport.recordedRequests[1].body ?? Data(), as: UTF8.self).contains("teacher-secret"))
    }

    func testClientDoesNotSubmitFinishedOrMismatchedSignIn() async throws {
        for detail in [Self.detail.replacingOccurrences(of: "\"checkStatus\":3", with: "\"checkStatus\":2"),
                       Self.detail.replacingOccurrences(of: "\"checkType\":2", with: "\"checkType\":1")] {
            let secure = InMemorySecureStore()
            await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
            let transport = StubTransport()
            transport.addJson(url: "chatCheckInfo", body: detail)
            let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
            do {
                _ = try await client.submitSignIn(checkID: "7", evidence: .gesture("14789"))
                XCTFail("不可提交的签到应被拒绝")
            } catch { XCTAssertEqual(error as? ZhidaoError, .signInUnavailable) }
            XCTAssertEqual(transport.recordedRequests.count, 1)
        }
    }

    func testHTTP401ClearsOnlyZhidaoSessionWithoutRetry() async throws {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
        await secure.write(StorageKeys.scuAccessToken, "scu-test-token")
        let transport = StubTransport()
        transport.addJson(url: "getStudyingCourseListV6", status: 401, body: "{}")
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        do { _ = try await client.courses(); XCTFail("应要求重新登录") }
        catch { XCTAssertEqual(error as? ZhidaoError, .loginRequired) }
        let stored = await secure.read(ZhidaoClient.sessionStorageKey)
        let scu = await secure.read(StorageKeys.scuAccessToken)
        XCTAssertNil(stored)
        XCTAssertEqual(scu, "scu-test-token")
        XCTAssertEqual(transport.recordedRequests.count, 1)
    }

    func testLateLoginCannotRestoreSessionAfterLogout() async throws {
        let secure = InMemorySecureStore()
        let transport = ZhidaoDelayedTransport(body: try Self.loginBody())
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        let input = Self.input
        let login = Task { try await client.login(input) }
        await transport.waitForRequest()
        do {
            _ = try await client.login(ZhidaoLoginInput(account: "different@example.com", password: "fake"))
            XCTFail("不允许并发切换账号")
        } catch { XCTAssertEqual(error as? ZhidaoError, .busy) }
        await client.logout()
        await transport.release()
        do { _ = try await login.value; XCTFail("已退出的登录不能落地") } catch { }
        let restored = await client.restoreSession()
        let stored = await secure.read(ZhidaoClient.sessionStorageKey)
        XCTAssertNil(restored)
        XCTAssertNil(stored)
    }

    func testServerErrorURLIsRedacted() {
        let message = ZhidaoPayload.message("失败 https://example.com/a?custom-secret=hidden#private", fallback: "fallback")
        XCTAssertFalse(message.contains("hidden"))
        XCTAssertFalse(message.contains("#private"))
    }

    func testCaptchaUsesNativeLoginChallengeAndValidateField() throws {
        let url = try XCTUnwrap(URLComponents(url: ZhidaoAPI.captchaURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(url.host, "base2.zhihuishu.com")
        XCTAssertEqual(url.queryItems?.first(where: { $0.name == "popType" })?.value, "2")
        XCTAssertEqual(ZhidaoCaptcha.successHandlerName, "verifySuccess")
        XCTAssertEqual(try ZhidaoCaptcha.validationTicket(from: Data(#"{"validate":"ticket+&="}"#.utf8)), "ticket+&=")
        for body in [#"{"randstr":"random"}"#, #"{"validate":123}"#, #"{"validate":" "}"#] {
            XCTAssertThrowsError(try ZhidaoCaptcha.validationTicket(from: Data(body.utf8)))
        }
    }

    func testForbiddenDoesNotClearSessionOrRetry() async throws {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
        let transport = StubTransport()
        transport.addJson(url: "getStudyingCourseListV6", status: 403, body: "{}")
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        do { _ = try await client.courses(); XCTFail("应返回权限错误") }
        catch { XCTAssertEqual(error as? ZhidaoError, .http(403)) }
        let restored = await client.restoreSession()
        XCTAssertEqual(restored, Self.session)
        XCTAssertEqual(transport.recordedRequests.count, 1)
    }

    func testConcurrentSignInForSameCheckIsBusy() async throws {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
        let transport = ZhidaoDelayedTransport(body: Self.detail.replacingOccurrences(of: "\"checkStatus\":3", with: "\"checkStatus\":2"))
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        let first = Task { try await client.submitSignIn(checkID: "7", evidence: .gesture("14789")) }
        await transport.waitForRequest()
        do {
            _ = try await client.submitSignIn(checkID: "7", evidence: .gesture("14789"))
            XCTFail("同一签到不能并发提交")
        } catch { XCTAssertEqual(error as? ZhidaoError, .busy) }
        await transport.release()
        do { _ = try await first.value; XCTFail("已签到状态不应重复提交") }
        catch { XCTAssertEqual(error as? ZhidaoError, .signInUnavailable) }
    }
}

/// 特意忽略任务取消，让退出后的迟到回包确实到达客户端，验证代次检查。
private actor ZhidaoDelayedTransport: HTTPTransport {
    let body: String
    private var requested = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var response: CheckedContinuation<HTTPResponse, Never>?

    init(body: String) { self.body = body }

    func request(_ request: HTTPRequest) async throws -> HTTPResponse {
        requested = true
        waiter?.resume()
        waiter = nil
        return await withCheckedContinuation { response = $0 }
    }

    func waitForRequest() async {
        if requested { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        response?.resume(returning: HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8),
                                                 finalURL: ZhidaoAPI.loginURL))
        response = nil
    }
}
