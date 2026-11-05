import JavaScriptCore
import XCTest
@testable import BugaoshanSwift

/// 志愿四川：登录接口请求与解析、凭据存储、路由判断，以及注入网页的两段脚本
///（写登录态脚本、zysc_bridge.js）在 JavaScriptCore 里按假 localStorage / XHR 实跑。
/// 登录回包字段按 H5 前端源码（pages-regist-regist 的 loginSuccess）构造，未用真实账号抓包；
/// 401 回包形态为实测（空 / 无效 token 调 user/userMessage）。全部打桩，不发真实请求
final class ZyscTests: XCTestCase {

    private static let loginOK = """
    {"code":200,"message":"登录成功","data":{"token":"tok-1","id":123,"entryMobile":null,\
    "mobile":"13800000000","isInsertSchool":0,"skillStatus":1,"isWeakPassword":0,"forcePasswordChange":0,\
    "lastLoginInfo":{"loginIp":"1.2.3.4","loginTime":"2026-11-01 10:00:00"}}}
    """

    // MARK: - 登录接口

    func testLoginRequestMatchesH5() async throws {
        let transport = StubTransport()
        transport.addJson(url: "auth/login", body: Self.loginOK)
        let api = ZyscApi(transport: transport)

        let session = try await api.login(ZyscCredentials(cardNum: "51010020000101123X", password: "p@ss"))
        XCTAssertEqual(session.token, "tok-1")

        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://zysc.scyol.com/apiv2/zysc/auth/login")
        XCTAssertEqual(request.headers["Content-Type"], "application/json")
        XCTAssertEqual(request.headers["edition"], "dep_code:001")
        XCTAssertEqual(request.headers["token"], "")
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: String]
        )
        XCTAssertEqual(body, ["openid": "", "cardNum": "51010020000101123X", "getPwd": "p@ss"])
    }

    func testLoginRejectedKeepsServerMessage() {
        XCTAssertThrowsError(try ZyscApi.parseLogin(#"{"code":500,"data":null,"message":"账号或密码错误"}"#)) {
            XCTAssertEqual($0 as? ZyscError, .rejected("账号或密码错误"))
        }
        // 没有 message 时给带业务码的兜底文案
        XCTAssertThrowsError(try ZyscApi.parseLogin(#"{"code":"403"}"#)) { error in
            guard case .rejected(let message) = error as? ZyscError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("403"))
        }
    }

    func testLoginNeedsPasswordChange() {
        for flag in ["isWeakPassword", "forcePasswordChange"] {
            let body = #"{"code":200,"data":{"token":"t","\#(flag)":"1"}}"#
            XCTAssertThrowsError(try ZyscApi.parseLogin(body)) { error in
                guard case .passwordChangeRequired = error as? ZyscError else { return XCTFail("\(flag): \(error)") }
            }
        }
    }

    func testLoginBadResponse() {
        for body in ["<html>502</html>", #"{"code":200,"data":{}}"#, #"{"code":200}"#] {
            XCTAssertThrowsError(try ZyscApi.parseLogin(body)) {
                XCTAssertEqual($0 as? ZyscError, .badResponse, body)
            }
        }
    }

    func testTokenStatus() async throws {
        let cases: [(String, ZyscTokenStatus?)] = [
            (#"{"code":200,"data":{"id":1},"message":"成功"}"#, .valid),
            // 实测：空 / 无效 token
            ("{\n\t\"code\":401,\n\t\"data\":null,\n\t\"message\":\"请先登录\"\n}", .expired),
            (#"{"code":434,"message":"本账号已在其它终端登录"}"#, .expired),
            (#"{"code":500,"message":"系统繁忙"}"#, nil),
        ]
        for (body, expected) in cases {
            let transport = StubTransport()
            transport.addJson(url: "user/userMessage", body: body)
            let status = try await ZyscApi(transport: transport).tokenStatus("tok-9")
            XCTAssertEqual(status, expected, body)
            let request = try XCTUnwrap(transport.recordedRequests.first)
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.headers["token"], "tok-9")
            XCTAssertEqual(request.headers["Content-Type"], "application/x-www-form-urlencoded")
        }
    }

    // MARK: - 凭据

    func testCredentialStoreRoundTrip() async {
        let secure = InMemorySecureStore()
        let store = ZyscCredentialStore(secure: secure)
        let empty = await store.load()
        XCTAssertNil(empty)

        var credentials = ZyscCredentials(cardNum: "510100200001011234", password: "pw")
        await store.save(credentials)
        let loaded = await store.load()
        XCTAssertEqual(loaded, credentials)

        credentials.pausedReason = "密码错误"
        await store.save(credentials)
        let paused = await store.load()
        XCTAssertEqual(paused?.pausedReason, "密码错误")
        XCTAssertTrue(paused?.sameLogin(as: ZyscCredentials(cardNum: "510100200001011234", password: "pw")) == true)

        await store.delete()
        let deleted = await store.load()
        XCTAssertNil(deleted)
    }

    func testCredentialStoreToleratesMissingFields() async {
        let secure = InMemorySecureStore()
        await secure.write(StorageKeys.zyscCredentials, #"{"cardNum":"1","password":"2"}"#)
        let loaded = await ZyscCredentialStore(secure: secure).load()
        XCTAssertEqual(loaded, ZyscCredentials(cardNum: "1", password: "2"))

        await secure.write(StorageKeys.zyscCredentials, #"{"cardNum":"","password":"2"}"#)
        let blank = await ZyscCredentialStore(secure: secure).load()
        XCTAssertNil(blank)
    }

    func testMaskedCardNum() {
        XCTAssertEqual(ZyscCredentials(cardNum: "51010020000101123X", password: "").maskedCardNum, "510***********123X")
        XCTAssertEqual(ZyscCredentials(cardNum: "AB12345", password: "").maskedCardNum, "A*****5")
        XCTAssertEqual(ZyscCredentials(cardNum: "AB", password: "").maskedCardNum, "AB")
        XCTAssertEqual(ZyscCredentials.normalizedCardNum("  510100x \n"), "510100x")
    }

    // MARK: - 路由

    func testRoutes() throws {
        let detail = try XCTUnwrap(URL(string: "https://zysc.scyol.com/fzysc/#/pages/activityDetail/activityDetail?id=9"))
        let login = ZyscApi.loginPageURL
        let reset = try XCTUnwrap(URL(string: "https://zysc.scyol.com/fzysc/#/pages/regist/resetPwd?mobile=1&reason=force"))
        let external = try XCTUnwrap(URL(string: "https://www.zysc.scyol.com/integral-details/#/?id=1"))

        XCTAssertTrue(ZyscWeb.isSitePage(detail))
        XCTAssertFalse(ZyscWeb.isSitePage(external))
        XCTAssertFalse(ZyscWeb.isSitePage(ZyscWeb.preflightURL))
        XCTAssertTrue(ZyscWeb.isPreflight(ZyscWeb.preflightURL))
        XCTAssertFalse(ZyscWeb.isPreflight(ZyscApi.homeURL))

        XCTAssertTrue(ZyscWeb.isLoginRoute(login))
        XCTAssertTrue(ZyscWeb.isLoginRoute(reset))
        XCTAssertFalse(ZyscWeb.isLoginRoute(detail))

        // 重登后：站内页原地重载，登录页 / 外链 / 空白页回首页
        XCTAssertEqual(ZyscWeb.landing(after: detail), detail)
        XCTAssertEqual(ZyscWeb.landing(after: login), ZyscApi.homeURL)
        XCTAssertEqual(ZyscWeb.landing(after: external), ZyscApi.homeURL)
        XCTAssertEqual(ZyscWeb.landing(after: ZyscWeb.preflightURL), ZyscApi.homeURL)
        XCTAssertEqual(ZyscWeb.landing(after: nil), ZyscApi.homeURL)

        XCTAssertTrue(ZyscWeb.differOnlyInFragment(detail, ZyscApi.homeURL))
        XCTAssertTrue(ZyscWeb.differOnlyInFragment(ZyscApi.homeURL, ZyscApi.homeURL))
        XCTAssertFalse(ZyscWeb.differOnlyInFragment(ZyscWeb.preflightURL, ZyscApi.homeURL))
        XCTAssertFalse(ZyscWeb.differOnlyInFragment(nil, ZyscApi.homeURL))
    }

    // MARK: - 写登录态脚本（与 uni.setStorageSync 同一编码）

    func testWriteSessionScriptMatchesUniStorage() throws {
        let session = try ZyscApi.parseLogin(Self.loginOK)
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var store = { toUrl: '/pages/x', forceResetPassword: '1', tempMobile: '138', other: 'keep' };
        var localStorage = {
          setItem: function (k, v) { store[k] = String(v); },
          getItem: function (k) { return Object.prototype.hasOwnProperty.call(store, k) ? store[k] : null; },
          removeItem: function (k) { delete store[k]; }
        };
        """)
        let result = context.evaluateScript(ZyscWeb.writeSessionScript(session))
        XCTAssertNil(context.exception)
        XCTAssertEqual(result?.toBool(), true)

        let json = try XCTUnwrap(context.evaluateScript("JSON.stringify(store)")?.toString())
        let store = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
        XCTAssertEqual(store["token"], "tok-1")
        XCTAssertEqual(store["userid"], #"{"type":"number","data":123}"#)
        XCTAssertEqual(store["mobile"], "13800000000")
        // typeof null === 'object'，与 uni.setStorageSync(null) 一致
        XCTAssertEqual(store["entryMobile"], #"{"type":"object","data":null}"#)
        XCTAssertEqual(store["schoolStatus"], #"{"type":"number","data":0}"#)
        XCTAssertEqual(store["skillStatus"], #"{"type":"number","data":1}"#)
        let lastLogin = try XCTUnwrap(store["lastLoginInfo"])
        let parsed = try JSONSerialization.jsonObject(with: Data(lastLogin.utf8)) as? [String: String]
        XCTAssertEqual(parsed?["loginIp"], "1.2.3.4")
        XCTAssertNil(store["toUrl"])
        XCTAssertNil(store["forceResetPassword"])
        XCTAssertNil(store["tempMobile"])
        XCTAssertEqual(store["other"], "keep")
    }

    // MARK: - zysc_bridge.js

    /// 假的 window / location / document / XHR 环境 + 桥脚本
    private func bridgeContext(host: String = "zysc.scyol.com") throws -> JSContext {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "zysc_bridge", withExtension: "js"))
        let bridge = try String(contentsOf: url, encoding: .utf8)
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, exception in
            XCTFail("JS 异常：\(exception?.toString() ?? "")")
        }
        context.evaluateScript("""
        var window = this;
        var posted = [];
        window.webkit = { messageHandlers: { zysc: { postMessage: function (m) { posted.push(m); } } } };
        var location = { host: '\(host)' };
        var domListeners = {};
        var loginTabs = null;
        var document = {
          body: {},
          addEventListener: function (name, f) { domListeners[name] = f; },
          querySelector: function (selector) { return selector === '.login-type' ? loginTabs : null; }
        };
        function MutationObserver(callback) { this.observe = function () {}; }
        function requestAnimationFrame(f) { f(); }
        function XMLHttpRequest() { this.loadListeners = []; this.responseText = ''; }
        XMLHttpRequest.prototype.open = function (method, url) { this.method = method; this.url = url; };
        XMLHttpRequest.prototype.setRequestHeader = function (name, value) {};
        XMLHttpRequest.prototype.send = function (body) { this.body = body; };
        XMLHttpRequest.prototype.addEventListener = function (name, f) { if (name === 'load') this.loadListeners.push(f); };
        function request(url, token, body, response) {
          var xhr = new XMLHttpRequest();
          xhr.open('POST', url, true);
          xhr.setRequestHeader('Content-Type', 'application/json');
          xhr.setRequestHeader('token', token);
          xhr.send(body);
          xhr.responseText = response;
          xhr.loadListeners.forEach(function (f) { f(); });
        }
        var api = 'https://zysc.scyol.com/apiv2/zysc/';
        """)
        context.evaluateScript(bridge)
        return context
    }

    private func posted(_ context: JSContext) throws -> [[String: AnyHashable]] {
        let json = try XCTUnwrap(context.evaluateScript("JSON.stringify(posted)")?.toString())
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: AnyHashable]])
    }

    func testBridgeCapturesSuccessfulCardLogin() throws {
        let context = try bridgeContext()
        let form = #"JSON.stringify({openid: '', cardNum: '510X', getPwd: 'pw'})"#
        // 失败、弱密码、短信登录（没有 getPwd）都不报
        context.evaluateScript(#"request(api + 'auth/login', '', \#(form), '{"code":500,"message":"密码错误"}')"#)
        context.evaluateScript(#"request(api + 'auth/login', '', \#(form), '{"code":200,"data":{"token":"t","isWeakPassword":1}}')"#)
        context.evaluateScript(#"request(api + 'auth/login', '', JSON.stringify({openid: '', cardNum: '510X', code: '1234'}), '{"code":200,"data":{"token":"t"}}')"#)
        XCTAssertEqual(try posted(context), [])

        context.evaluateScript(#"request(api + 'auth/login', '', \#(form), '{"code":200,"data":{"token":"t","isWeakPassword":0}}')"#)
        XCTAssertEqual(try posted(context), [["type": "login", "cardNum": "510X", "password": "pw"]])
    }

    func testBridgeReportsExpiryOnlyForTokenRequests() throws {
        let context = try bridgeContext()
        // 不带 token（本来就没登录）、非接口地址、接口正常：不报
        context.evaluateScript(#"request(api + 'user/userMessage', '', null, '{"code":401,"message":"请先登录"}')"#)
        context.evaluateScript(#"request('https://example.com/x', 'tok', null, '{"code":401}')"#)
        context.evaluateScript(#"request(api + 'user/userMessage', 'tok', null, '{"code":200}')"#)
        context.evaluateScript(#"request(api + 'user/userMessage', 'tok', null, 'not json')"#)
        XCTAssertEqual(try posted(context), [])

        context.evaluateScript(#"request(api + 'user/userMessage', 'tok', null, '{"code":434,"message":"本账号已在其它终端登录"}')"#)
        context.evaluateScript(#"request(api + 'act/list', 'tok', null, '{"code":401}')"#)
        // 同一文档只报一次
        XCTAssertEqual(try posted(context), [["type": "expired", "code": 434]])
    }

    func testBridgeIgnoresOtherHosts() throws {
        let context = try bridgeContext(host: "www.zysc.scyol.com")
        context.evaluateScript(#"request(api + 'user/userMessage', 'tok', null, '{"code":401}')"#)
        XCTAssertEqual(try posted(context), [])
    }

    func testBridgeSwitchesLoginTabToCard() throws {
        let context = try bridgeContext()
        context.evaluateScript("""
        var clicked = '';
        function tab(text, active) {
          return { textContent: text, classList: { contains: function () { return active; } },
                   click: function () { clicked += text; } };
        }
        loginTabs = { querySelectorAll: function () { return [tab('微信登录', true), tab('证件登录', false), tab('短信登录', false)]; } };
        domListeners.DOMContentLoaded();
        domListeners.DOMContentLoaded();
        """)
        // 同一个登录页只切一次（用户再手动切回微信登录不会被改掉）
        XCTAssertEqual(context.evaluateScript("clicked")?.toString(), "证件登录")
    }
}
