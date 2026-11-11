import Foundation
import XCTest
@testable import BugaoshanSwift

/// CookieClient 语义复刻测试：per-host jar、父域匹配、Set-Cookie 切分、
/// 手动重定向、跨源敏感头剥离、重定向上限。
final class CookieClientTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    private func makeClient() -> CookieClient {
        CookieClient(log: AuthLogger.shared, sessionConfiguration: StubURLProtocol.makeConfig())
    }

    // MARK: - Cookie jar

    func testStoresAndSendsCookiesSameHost() async throws {
        StubURLProtocol.handler = { request in
            if request.url!.path == "/set" {
                return (200, ["Set-Cookie": "session=abc; Path=/; HttpOnly"], Data())
            }
            return (200, [:], Data())
        }
        let client = makeClient()
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://a.scu.edu.cn/set")!))

        // 同 host 二次请求带上 cookie
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://a.scu.edu.cn/api")!))
        let cookieHeader = StubURLProtocol.recordedRequests.last?.headers["cookie"]
        XCTAssertEqual(cookieHeader, "session=abc")
    }

    func testParentDomainMatch() async throws {
        StubURLProtocol.handler = { request in
            if request.url!.host == "scu.edu.cn" {
                return (200, ["Set-Cookie": "root=1"], Data())
            }
            return (200, [:], Data())
        }
        let client = makeClient()
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://scu.edu.cn/x")!))
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://id.scu.edu.cn/api")!))

        let cookieHeader = StubURLProtocol.recordedRequests.last?.headers["cookie"]
        XCTAssertEqual(cookieHeader, "root=1")
    }

    func testNoCrossHostLeak() async throws {
        StubURLProtocol.handler = { request in
            if request.url!.host == "a.com" {
                return (200, ["Set-Cookie": "secret=x"], Data())
            }
            return (200, [:], Data())
        }
        let client = makeClient()
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://a.com/")!))
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://b.com/")!))

        let cookieHeader = StubURLProtocol.recordedRequests.last?.headers["cookie"]
        XCTAssertNil(cookieHeader)
    }

    // MARK: - Set-Cookie 切分

    func testSplitSetCookieHeaderWithExpiresComma() {
        let raw = "a=1; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT, b=2; Path=/"
        let parts = CookieClient.splitSetCookieHeader(raw)
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts[0].hasPrefix("a=1"))
        XCTAssertTrue(parts[1].hasPrefix("b=2"))
    }

    /// 长 cookie（带 JWT）+ 多个 cookie + 值里含逗号：只在「逗号后紧跟 name=」处切分，其余原样保留
    func testSplitSetCookieHeaderLongValuesAndCommasInsideValues() {
        let jwt = String(repeating: "eyJhbGciOiJSUzI1NiJ9.", count: 200)
        let raw = "id_token=\(jwt); Path=/; HttpOnly,  JSESSIONID=abc, def; Path=/zhjw, x-y_z=1"
        let parts = CookieClient.splitSetCookieHeader(raw)
        XCTAssertEqual(parts, [
            "id_token=\(jwt); Path=/; HttpOnly",
            "JSESSIONID=abc, def; Path=/zhjw",
            "x-y_z=1",
        ])
        XCTAssertEqual(CookieClient.splitSetCookieHeader(""), [""])
        XCTAssertEqual(CookieClient.splitSetCookieHeader("a=1"), ["a=1"])
    }

    // MARK: - followRedirects

    func testFollowRedirectsPerHopCookies() async throws {
        StubURLProtocol.handler = { request in
            switch (request.url!.host, request.url!.path) {
            case ("id.scu.edu.cn", "/seed"):
                return (200, ["Set-Cookie": "sso=1; Path=/"], Data())
            case ("id.scu.edu.cn", "/start"):
                return (302, ["Location": "https://app.scu.edu.cn/landing"], Data("sso".utf8))
            case ("app.scu.edu.cn", "/landing"):
                return (200, [:], Data("ok".utf8))
            default:
                return nil
            }
        }
        let client = makeClient()
        // 先在 id.scu.edu.cn 域种下 cookie
        _ = try await client.send(HTTPRequest(method: "GET", url: URL(string: "https://id.scu.edu.cn/seed")!))

        let response = try await client.followRedirects(
            to: URL(string: "https://id.scu.edu.cn/start")!,
            headers: ["Authorization": "Bearer tok"]
        )
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.bodyString, "ok")

        // start（同源）：带 Authorization + cookie；landing（跨源）：两者都剥离
        let start = StubURLProtocol.recordedRequests[1]
        XCTAssertEqual(start.headers["authorization"], "Bearer tok")
        XCTAssertEqual(start.headers["cookie"], "sso=1")
        let landing = StubURLProtocol.recordedRequests.last!
        XCTAssertNil(landing.headers["authorization"])
        XCTAssertNil(landing.headers["cookie"])
    }

    func testSensitiveHeaderAllowedOrigin() async throws {
        StubURLProtocol.handler = { request in
            switch request.url!.host {
            case "id.scu.edu.cn":
                return (302, ["Location": "https://allowed.scu.edu.cn/x"], Data())
            default:
                return (200, [:], Data())
            }
        }
        let client = makeClient()
        _ = try await client.followRedirects(
            to: URL(string: "https://id.scu.edu.cn/start")!,
            headers: ["Authorization": "Bearer tok"],
            sensitiveHeaderAllowedOrigins: [URL(string: "https://allowed.scu.edu.cn/")!]
        )
        let final = StubURLProtocol.recordedRequests.last!
        XCTAssertEqual(final.headers["authorization"], "Bearer tok")
    }

    func testRelativeLocationResolution() async throws {
        StubURLProtocol.handler = { request in
            if request.url!.path == "/step1" {
                return (302, ["Location": "/step2"], Data())
            }
            return (200, [:], Data("done".utf8))
        }
        let client = makeClient()
        let response = try await client.followRedirects(to: URL(string: "https://x.scu.edu.cn/step1")!)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(StubURLProtocol.recordedRequests.last!.url.absoluteString, "https://x.scu.edu.cn/step2")
    }

    func testMaxRedirectsExceeded() async throws {
        StubURLProtocol.handler = { _ in
            (302, ["Location": "https://loop.scu.edu.cn/next"], Data())
        }
        let client = makeClient()
        do {
            _ = try await client.followRedirects(to: URL(string: "https://loop.scu.edu.cn/start")!)
            XCTFail("应抛出重定向上限错误")
        } catch let error as SCUError {
            if case .service(let message, _) = error {
                XCTAssertTrue(message.contains("重定向链超过上限"))
            } else {
                XCTFail("错误类型不符: \(error)")
            }
        }
        // 11 次请求（0...10 跳）
        XCTAssertEqual(StubURLProtocol.recordedRequests.count, 11)
    }

    // MARK: - 日志脱敏（SSO 跳转链里的 ticket、code、id_token、access_token 等不得进日志与错误；
    // 向量同 server/internal/httpclient/redact_test.go）

    /// 各敏感参数取值里的独有片段，断言它们不出现在日志/错误里
    private static let secretValues = [
        "casTicketSecret",
        "oauthCodeSecret",
        "stateSecret",
        "idTokenPayloadSecret",
        "accessTokenPayloadSecret",
        "refreshTokenSecret",
        "plainTokenSecret",
        "JSESSIONIDSECRET",
        "userinfoSecret",
    ]

    private func assertNoSecrets(_ text: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in Self.secretValues where text.contains(secret) {
            XCTFail("\(label) 泄漏了敏感值 \(secret):\n\(text)", file: file, line: line)
        }
    }

    /// 独立日志器：不与其他测试共用 shared 的环形缓冲
    private func makeLoggedClient() -> (CookieClient, AuthLogger) {
        let log = AuthLogger()
        log.consoleEnabled = false
        return (CookieClient(log: log, sessionConfiguration: StubURLProtocol.makeConfig()), log)
    }

    func testRedactURL() {
        let cases: [(String, String)] = [
            ("https://xsc.scu.edu.cn/QEPhone/sso", "https://xsc.scu.edu.cn/QEPhone/sso"),
            ("https://xsc.scu.edu.cn/sso?ticket=ST-1234-casTicketSecret", "https://xsc.scu.edu.cn/sso?ticket=***"),
            ("https://a.com/cb?code=oauthCodeSecret&state=stateSecret", "https://a.com/cb?code=***&state=***"),
            ("https://a.com/cb#id_token=eyJhbGciOiJSUzI1NiJ9.idTokenPayloadSecret.sig&access_token=x",
             "https://a.com/cb#id_token=***&access_token=***"),
            ("http://zhjw.scu.edu.cn/login;jsessionid=JSESSIONIDSECRET?x=1", "http://zhjw.scu.edu.cn/login?x=***"),
            ("https://user:userinfoSecret@a.com:8443/p", "https://a.com:8443/p"),
            ("https://a.com/p?plainTokenSecret", "https://a.com/p?***"),
            ("https://a.com/p?eyJhbGciOiJSUzI1NiJ9.accessTokenPayloadSecret.sig=", "https://a.com/p?***"),
        ]
        for (raw, expected) in cases {
            let redacted = AuthLogRedactor.redactURL(URL(string: raw)!)
            XCTAssertEqual(redacted, expected, raw)
            assertNoSecrets(redacted, "redactURL")
        }
        // 相对 Location 解析出的 URL 按绝对地址脱敏
        let relative = URL(string: "/landing?token=plainTokenSecret", relativeTo: URL(string: "https://a.com/x")!)!
        XCTAssertEqual(AuthLogRedactor.redactURL(relative), "https://a.com/landing?token=***")
    }

    /// 兜底规则：没经过 redactURL 的 URL、HTML 片段、JSON 里的凭据也要脱敏
    func testRedactorRules() {
        let cases: [(String, String)] = [
            ("url=https://a.com/cb?ticket=ST-1234-casTicketSecret&state=stateSecret#id_token=x.idTokenPayloadSecret&code=oauthCodeSecret",
             "url=https://a.com/cb?ticket=***&state=***#id_token=***&code=***"),
            ("http://zhjw.scu.edu.cn/login;jsessionid=JSESSIONIDSECRET?TOKEN=plainTokenSecret",
             "http://zhjw.scu.edu.cn/login;jsessionid=***?TOKEN=***"),
            ("body=<script>location.href='/sso?access_token=accessTokenPayloadSecret'</script>",
             "body=<script>location.href='/sso?access_token=***'</script>"),
            ("{\"jwt\":\"eyJhbGciOiJSUzI1NiJ9.idTokenPayloadSecret.sig\"}", "{\"jwt\":\"<redacted>\"}"),
            ("{\"refresh_token\":\"refreshTokenSecret\"}", "{\"refresh_token\":\"<redacted>\"}"),
            // 已脱敏的不变，普通日志不受影响
            ("https://a.com/cb?code=***&state=***#id_token=***", "https://a.com/cb?code=***&state=***#id_token=***"),
            ("followRedirects: end hop=1 status=200", "followRedirects: end hop=1 status=200"),
        ]
        for (raw, expected) in cases {
            let redacted = AuthLogRedactor.apply(raw)
            XCTAssertEqual(redacted, expected, raw)
            assertNoSecrets(redacted, "AuthLogRedactor")
        }
    }

    func testFollowRedirectsLogsRedacted() async throws {
        StubURLProtocol.handler = { request in
            switch (request.url!.host, request.url!.path) {
            case ("id.scu.edu.cn", _):
                return (302, ["Location": "https://xsc.scu.edu.cn/sso;jsessionid=JSESSIONIDSECRET?ticket=ST-1234-casTicketSecret"], Data())
            case ("xsc.scu.edu.cn", let path) where path.hasPrefix("/sso"):
                // 统一认证回跳：query 带 JWT，fragment 带授权码
                return (302, ["Location": "/landing?id_token=eyJhbGciOiJSUzI1NiJ9.idTokenPayloadSecret.sig"
                    + "&access_token=eyJhbGciOiJSUzI1NiJ9.accessTokenPayloadSecret.sig&token=plainTokenSecret"
                    + "#code=oauthCodeSecret"], Data())
            default:
                return (200, [:], Data("ok".utf8))
            }
        }
        let (client, log) = makeLoggedClient()
        let response = try await client.followRedirects(
            to: URL(string: "https://id.scu.edu.cn/authorize?code=oauthCodeSecret&state=stateSecret")!
        )
        XCTAssertEqual(response.bodyString, "ok")

        let logs = log.exportText()
        assertNoSecrets(logs, "跳转日志")
        // 仍保留排查所需的路径与参数名
        for expected in [
            "/authorize?code=***&state=***",
            "/sso?ticket=***",
            "/landing?id_token=***&access_token=***&token=***#code=***",
        ] {
            XCTAssertTrue(logs.contains(expected), "日志应包含 \(expected):\n\(logs)")
        }
    }

    func testSendLogOmitsPathParameters() async throws {
        StubURLProtocol.handler = { _ in (200, [:], Data()) }
        let (client, log) = makeLoggedClient()
        _ = try await client.send(HTTPRequest(
            method: "GET", url: URL(string: "http://zhjw.scu.edu.cn/login;jsessionid=JSESSIONIDSECRET?x=1")!
        ))
        let logs = log.exportText()
        assertNoSecrets(logs, "请求日志")
        XCTAssertTrue(logs.contains("GET zhjw.scu.edu.cn/login -> 200"), logs)
    }

    func testTransportErrorRedacted() async {
        StubURLProtocol.handler = { request in
            if request.url!.host == "id.scu.edu.cn" {
                return (302, ["Location": "https://dead.scu.edu.cn/sso?ticket=ST-1234-casTicketSecret"], Data())
            }
            return nil  // 连接错误
        }
        let (client, log) = makeLoggedClient()
        do {
            _ = try await client.followRedirects(to: URL(string: "https://id.scu.edu.cn/start?state=stateSecret")!)
            XCTFail("连接错误应抛出")
        } catch {
            assertNoSecrets(error.localizedDescription, "传输错误")
        }
        assertNoSecrets(log.exportText(), "日志")
    }

    func testUnparsableLocationRedacted() async {
        StubURLProtocol.handler = { _ in
            (302, ["Location": "http://a.com:xx/sso?ticket=ST-1234-casTicketSecret"], Data())
        }
        let (client, log) = makeLoggedClient()
        do {
            _ = try await client.followRedirects(to: URL(string: "https://id.scu.edu.cn/start?state=stateSecret")!)
            XCTFail("无法解析的 Location 应抛出")
        } catch {
            let message = error.localizedDescription
            assertNoSecrets(message, "解析错误")
            // 只写来源（脱敏后的当前跳）
            XCTAssertTrue(message.contains("https://id.scu.edu.cn/start?state=***"), message)
        }
        assertNoSecrets(log.exportText(), "日志")
    }

    // MARK: - reusable / close

    func testReusableCloseIsNoop() async {
        let client = makeClient()
        await client.markReusable()
        await client.close()
        // reusable close 不销毁会话（无崩溃即可）
    }
}
