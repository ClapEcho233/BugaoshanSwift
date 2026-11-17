import Foundation
import XCTest
@testable import BugaoshanSwift

/// 知到二维码签到：扫码解析（findVideoQrcodeMapDtoByQRCode）与 checkType=3 提交。
/// 回包按原生 WTQrCodeScanModel / WTFlipCourseQrSignDtoModel 的属性名构造（YYModel 无自定义映射），
/// 未抓到真实回包。全部网络打桩
final class ZhidaoQRCodeTests: XCTestCase {
    private static let session = ZhidaoSession(userID: "123", uuid: "student-uuid", authorization: "test-jwt",
                                              displayName: nil, grayTag: "test-gray")
    private static let qrSign = #"{"status":"200","currentTime":1794787200000,"rt":{"codeType":"QR_SIGN","signInfo":{"signId":7,"expireTime":1794787210000,"signType":3,"checkDurationTime":600000}}}"#
    private static let detail = #"{"status":200,"currentTime":1794787200000,"rt":{"resultStatus":true,"checkId":7,"checkType":3,"checkStatus":3,"createTime":1794787200000,"checkDurationTime":600000}}"#

    private static func form(_ request: HTTPRequest) throws -> [String: String] {
        let raw = String(decoding: try XCTUnwrap(request.body), as: UTF8.self)
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            result[try XCTUnwrap(String(pieces[0]).removingPercentEncoding)] = try XCTUnwrap(String(pieces[1]).removingPercentEncoding)
        }
        return result
    }

    private static func client(_ transport: StubTransport) async throws -> ZhidaoClient {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(session), as: UTF8.self))
        return ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
    }

    func testResolveSendsRawContentAsURLField() async throws {
        let transport = StubTransport()
        transport.addJson(url: "findVideoQrcodeMapDtoByQRCode", body: Self.qrSign)
        let content = "https://example.zhihuishu.com/qr?code=a+b&c=1"
        let ticket = try await ZhidaoAPI(transport: transport).resolveQRCode("  \(content)\n", session: Self.session)
        XCTAssertEqual(ticket, ZhidaoQRSignTicket(checkID: "7", expireTime: "1794787210000"))
        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.url, ZhidaoAPI.qrCodeURL)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.headers["Authorization"], "test-jwt")
        XCTAssertEqual(try Self.form(request), ["url": content])
    }

    func testOnlySignCodesAreAccepted() throws {
        let other = #"{"status":200,"rt":{"codeType":"COURSE","courseDto":{"courseId":1}}}"#
        XCTAssertThrowsError(try ZhidaoAPI.parseQRCode(Data(other.utf8))) {
            XCTAssertEqual($0 as? ZhidaoError, .qrCodeUnsupported)
        }
        for expired in [#"{"status":200}"#, #"{"status":200,"rt":null}"#, #"{"status":200,"rt":{"codeType":"QR_SIGN"}}"#] {
            XCTAssertThrowsError(try ZhidaoAPI.parseQRCode(Data(expired.utf8))) {
                XCTAssertEqual($0 as? ZhidaoError, .qrCodeExpired)
            }
        }
        XCTAssertThrowsError(try ZhidaoAPI.parseQRCode(Data(#"{"status":500,"msg":"二维码已失效"}"#.utf8))) {
            XCTAssertEqual($0 as? ZhidaoError, .rejected(code: 500, message: "二维码已失效"))
        }
        XCTAssertThrowsError(try ZhidaoAPI.parseQRCode(Data(#"{"status":200,"rt":{"codeType":"QR_SIGN","signInfo":{"signId":7}}}"#.utf8)))
    }

    func testPolymasCodesAreRejectedWithoutRequest() async {
        let transport = StubTransport()
        for content in ["event-abc123", "https://zhs.hk/xyz", "   "] {
            do {
                _ = try await ZhidaoAPI(transport: transport).resolveQRCode(content, session: Self.session)
                XCTFail("不应解析 \(content)")
            } catch {
                XCTAssertTrue([.qrCodeUnsupported, .invalidInput].contains(error as? ZhidaoError))
            }
        }
        XCTAssertTrue(transport.recordedRequests.isEmpty)
    }

    func testQRCodeSubmissionUsesTypeThreeAndExpireTime() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatStudentCheck", body: #"{"status":200,"rt":{"resultStatus":true,"resultMessage":"签到成功"}}"#)
        let ticket = ZhidaoQRSignTicket(checkID: "7", expireTime: "1794787210000")
        _ = try await ZhidaoAPI(transport: transport).submitSignIn(checkID: "7", evidence: .qrCode(ticket), session: Self.session)
        XCTAssertEqual(try Self.form(XCTUnwrap(transport.recordedRequests.first)),
                       ["uuid": "student-uuid", "checkId": "7", "checkType": "3", "longitude": "", "latitude": "",
                        "checkGesture": "", "expireTime": "1794787210000"])
    }

    func testClientResolvesThenSubmitsAfterRereadingDetail() async throws {
        let transport = StubTransport()
        transport.addJson(url: "findVideoQrcodeMapDtoByQRCode", body: Self.qrSign)
        transport.addJson(url: "chatCheckInfo", body: Self.detail)
        transport.addJson(url: "chatStudentCheck", body: #"{"status":200,"rt":{"resultStatus":1}}"#)
        let client = try await Self.client(transport)
        let ticket = try await client.resolveQRCode("teacher-screen-code")
        _ = try await client.submitSignIn(checkID: "7", evidence: .qrCode(ticket))
        XCTAssertEqual(transport.recordedRequests.map { $0.url.lastPathComponent },
                       ["findVideoQrcodeMapDtoByQRCode", "chatCheckInfo", "chatStudentCheck"])
    }

    func testCodeForAnotherSignInIsNotSubmitted() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatCheckInfo", body: Self.detail)
        let client = try await Self.client(transport)
        do {
            _ = try await client.submitSignIn(checkID: "7", evidence: .qrCode(ZhidaoQRSignTicket(checkID: "8", expireTime: "1")))
            XCTFail("别的签到的二维码不能提交")
        } catch { XCTAssertEqual(error as? ZhidaoError, .qrCodeMismatch) }
        XCTAssertEqual(transport.recordedRequests.map { $0.url.lastPathComponent }, ["chatCheckInfo"])
    }

    func testQRCodeEvidenceRejectedForOtherTypes() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatCheckInfo", body: Self.detail.replacingOccurrences(of: "\"checkType\":3", with: "\"checkType\":2"))
        let client = try await Self.client(transport)
        do {
            _ = try await client.submitSignIn(checkID: "7", evidence: .qrCode(ZhidaoQRSignTicket(checkID: "7", expireTime: "1")))
            XCTFail("手势签到不能用二维码票据提交")
        } catch { XCTAssertEqual(error as? ZhidaoError, .signInUnavailable) }
        XCTAssertEqual(transport.recordedRequests.count, 1)
    }

    func testTypeThreeIsSubmittable() {
        let open = ZhidaoSignIn(id: "7", type: 3, status: 3, locationName: nil, createdAt: nil, checkedAt: nil,
                                durationMilliseconds: nil, rangeMetres: nil, serverTime: nil)
        XCTAssertTrue(open.canSubmit)
        let unknown = ZhidaoSignIn(id: "7", type: 4, status: 3, locationName: nil, createdAt: nil, checkedAt: nil,
                                   durationMilliseconds: nil, rangeMetres: nil, serverTime: nil)
        XCTAssertFalse(unknown.canSubmit)
    }
}
