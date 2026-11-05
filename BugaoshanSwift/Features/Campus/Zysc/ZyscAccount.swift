import Foundation

// 志愿四川（zysc.scyol.com/fzysc，uni-app H5）账号与登录接口。
//
// 站点协议（2026-11-04 对照 H5 前端 static/js 的 index、pages-regist-regist、
// pages-tabbar-user 源码，未用真实账号抓包）：
// - 接口根 `https://zysc.scyol.com/apiv2/zysc/`，请求头 `token`（localStorage 里的
//   token，没有时空串）+ `edition: dep_code:001`；HTTP 恒 200，业务码在 JSON `code`
// - 证件登录 `POST auth/login`，JSON `{openid, cardNum, getPwd}`（密码明文，无验证码；
//   openid 只在微信里有，网页外为空串）。成功 `code=200`，`data` 含 token / id /
//   entryMobile / mobile / isInsertSchool / skillStatus / lastLoginInfo；
//   `isWeakPassword=1` 时不给可用登录态（要先改密码），`forcePasswordChange=1` 表示
//   管理员重置过密码、登录后必须改密码。失败时 `message` 是服务端文案
// - 登录失效：`code=401`（实测空/无效 token 调 `user/userMessage` 回「请先登录」）、
//   `434`（「本账号已在其它终端登录」——单端登录，别处一登录这边就失效）
// - 网页登录态在 localStorage（uni.setStorageSync：字符串原样存，其余类型存
//   `JSON.stringify({type, data})`），App 原生登录后按 H5 `loginSuccess` 同样写入

/// 志愿四川证件号 + 密码（Keychain `zysc_credentials_v1`）。
/// 独立账号（证件号一般是身份证号），与统一认证无关：退出统一认证不清，「清除所有数据」时删除
struct ZyscCredentials: Codable, Equatable, Sendable {
    var cardNum: String
    var password: String
    /// 自动登录被服务端拒绝（账号或密码错误等）时的服务端文案。非 nil 时打开页面不再自动登录，
    /// 免得拿错误密码反复尝试；重新保存，或在网页里用同一组证件号和密码登录成功后清除
    var pausedReason: String? = nil

    /// 同一组证件号与密码（不看暂停状态）
    func sameLogin(as other: ZyscCredentials) -> Bool {
        cardNum == other.cardNum && password == other.password
    }

    /// 提示里展示的证件号：只留前 3 位与后 4 位（身份证号 510***********1234）
    var maskedCardNum: String {
        let chars = Array(cardNum)
        guard chars.count > 7 else {
            guard let first = chars.first, let last = chars.last, chars.count > 2 else { return cardNum }
            return "\(first)\(String(repeating: "*", count: chars.count - 2))\(last)"
        }
        return String(chars.prefix(3)) + String(repeating: "*", count: chars.count - 7) + String(chars.suffix(4))
    }

    /// 输入框里的证件号：去掉首尾空白（H5 原样提交，不改大小写）
    static func normalizedCardNum(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 凭据的 Keychain 读写（测试注入 InMemorySecureStore）
struct ZyscCredentialStore: Sendable {
    var secure: any SecureStore = KeychainStore()

    func load() async -> ZyscCredentials? {
        guard let raw = await secure.read(StorageKeys.zyscCredentials),
              let credentials = try? JSONDecoder().decode(ZyscCredentials.self, from: Data(raw.utf8)),
              !credentials.cardNum.isEmpty, !credentials.password.isEmpty
        else { return nil }
        return credentials
    }

    func save(_ credentials: ZyscCredentials) async {
        guard let data = try? JSONEncoder().encode(credentials),
              let raw = String(data: data, encoding: .utf8) else { return }
        await secure.write(StorageKeys.zyscCredentials, raw)
    }

    func delete() async {
        await secure.delete(StorageKeys.zyscCredentials)
    }
}

/// 网页里现有 token 的状态
enum ZyscTokenStatus: Equatable, Sendable {
    case valid
    /// 401（未登录 / 过期）或 434（已在其它终端登录）
    case expired
}

/// 原生登录拿到的登录态：token + 登录接口 `data` 原文（JSON，按 H5 的键写进 localStorage）
struct ZyscLoginSession: Equatable, Sendable {
    let token: String
    let dataJSON: String
}

enum ZyscError: LocalizedError, Equatable {
    /// 服务端拒绝登录（账号或密码错误等），带服务端文案
    case rejected(String)
    /// 账号可登录，但要先在网页里改密码（弱密码 / 管理员重置）
    case passwordChangeRequired(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .rejected(let message), .passwordChangeRequired(let message):
            message
        case .badResponse:
            String(localized: "志愿四川返回了无法识别的数据")
        }
    }
}

/// 志愿四川接口（与 H5 同源同头，只用到登录与登录态校验）
struct ZyscApi: Sendable {
    static let apiBase = "https://zysc.scyol.com/apiv2/zysc/"
    static let siteRoot = "https://zysc.scyol.com/fzysc/"
    static let homeURL = URL(string: "https://zysc.scyol.com/fzysc/#/pages/tabbar/index")!
    static let loginPageURL = URL(string: "https://zysc.scyol.com/fzysc/#/pages/regist/regist")!

    var transport: any HTTPTransport = URLSessionTransport()

    /// 用 `user/userMessage`（H5「我的」页取用户信息的接口）校验 token。
    /// 返回 nil = 业务码既不是成功也不是登录失效（服务端异常等），调用方按「不确定」处理
    func tokenStatus(_ token: String) async throws -> ZyscTokenStatus? {
        let request = HTTPRequest(
            method: "GET",
            url: URL(string: Self.apiBase + "user/userMessage")!,
            headers: Self.headers(token: token, json: false)
        )
        let response = try await transport.request(request)
        let object = try SafeJSON.parseObject(response.bodyString, api: "zysc userMessage")
        switch SafeJSON.int(object["code"], fallback: -1) {
        case 200: return .valid
        case 401, 434: return .expired
        default: return nil
        }
    }

    /// 证件号 + 密码登录（同 H5「证件登录」）
    func login(_ credentials: ZyscCredentials) async throws -> ZyscLoginSession {
        struct Body: Encodable {
            let openid: String
            let cardNum: String
            let getPwd: String
        }
        let body = try JSONEncoder().encode(
            Body(openid: "", cardNum: credentials.cardNum, getPwd: credentials.password)
        )
        var headers = Self.headers(token: "", json: true)
        headers["Origin"] = "https://zysc.scyol.com"
        let request = HTTPRequest(
            method: "POST",
            url: URL(string: Self.apiBase + "auth/login")!,
            headers: headers,
            body: body
        )
        let response = try await transport.request(request)
        return try Self.parseLogin(response.bodyString)
    }

    static func parseLogin(_ body: String) throws -> ZyscLoginSession {
        guard let object = try? SafeJSON.parseObject(body, api: "zysc login") else {
            throw ZyscError.badResponse
        }
        let code = SafeJSON.int(object["code"], fallback: -1)
        guard code == 200 else {
            let message = SafeJSON.string(object["message"]).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ZyscError.rejected(message.isEmpty ? String(localized: "志愿四川登录失败（\(code)）") : message)
        }
        guard let data = object["data"] as? [String: Any] else { throw ZyscError.badResponse }
        if SafeJSON.int(data["isWeakPassword"]) == 1 {
            throw ZyscError.passwordChangeRequired(
                String(localized: "志愿四川认为这个密码过于简单，要先在网页里用证件号登录并按提示修改密码。")
            )
        }
        if SafeJSON.int(data["forcePasswordChange"]) == 1 {
            throw ZyscError.passwordChangeRequired(
                String(localized: "志愿四川的密码已被管理员重置，要先在网页里用证件号登录并按提示修改密码。")
            )
        }
        let token = SafeJSON.string(data["token"])
        guard !token.isEmpty,
              let json = try? JSONSerialization.data(withJSONObject: data),
              let dataJSON = String(data: json, encoding: .utf8)
        else { throw ZyscError.badResponse }
        return ZyscLoginSession(token: token, dataJSON: dataJSON)
    }

    /// 与 H5 请求封装（`426f` 模块）一致的请求头；UA 与网页同一个
    static func headers(token: String, json: Bool) -> [String: String] {
        [
            "token": token,
            "edition": "dep_code:001",
            "Content-Type": json ? "application/json" : "application/x-www-form-urlencoded",
            "Cache-Control": "no-cache",
            "User-Agent": Constants.userAgent,
            "Referer": siteRoot,
        ]
    }
}

/// 网页 localStorage 读写脚本与路由判断
enum ZyscWeb {
    static let host = "zysc.scyol.com"

    /// 预检用的空白页地址：与站点同源（localStorage 按源隔离），不对应任何真实资源，
    /// 只作 `loadHTMLString` 的 baseURL，不会发请求
    static let preflightURL = URL(string: "https://zysc.scyol.com/__bugaoshan_preflight__")!

    static let readTokenScript = "localStorage.getItem('token') || ''"

    /// 按 H5 `loginSuccess` 写登录态：token / userid / entryMobile / mobile / schoolStatus /
    /// skillStatus（uni.setStorageSync 编码），lastLoginInfo 为 JSON 串；清掉 toUrl 与
    /// 强制改密码的残留键。返回 token 是否已写入
    static func writeSessionScript(_ session: ZyscLoginSession) -> String {
        """
        (function (d) {
          function put(k, v) {
            if (v === undefined) return;
            localStorage.setItem(k, typeof v === 'string' ? v : JSON.stringify({ type: typeof v, data: v }));
          }
          put('token', d.token);
          put('userid', d.id);
          put('entryMobile', d.entryMobile);
          put('mobile', d.mobile);
          put('schoolStatus', d.isInsertSchool);
          put('skillStatus', d.skillStatus);
          if (d.lastLoginInfo !== undefined) localStorage.setItem('lastLoginInfo', JSON.stringify(d.lastLoginInfo));
          ['toUrl', 'forceResetPassword', 'tempMobile'].forEach(function (k) { localStorage.removeItem(k); });
          return localStorage.getItem('token') === d.token;
        })(\(session.dataJSON))
        """
    }

    /// 是否是站点 H5 页面（同源，且不是预检空白页）
    static func isSitePage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == host else { return false }
        return url.path != preflightURL.path
    }

    /// H5 登录 / 注册 / 改密码页（`#/pages/regist/…`）
    static func isLoginRoute(_ url: URL?) -> Bool {
        guard isSitePage(url), let fragment = url?.fragment else { return false }
        return fragment.hasPrefix("/pages/regist/")
    }

    /// 自动重新登录后去哪：正停在站内某页（不是登录页）就原地重载，否则回首页
    static func landing(after current: URL?) -> URL {
        if isSitePage(current), !isLoginRoute(current), let current, current.path.hasPrefix("/fzysc") {
            return current
        }
        return ZyscApi.homeURL
    }

    /// 两个地址只差 `#` 之后的部分：WebKit 按同文档导航处理，不会重新加载页面
    static func differOnlyInFragment(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        func base(_ url: URL) -> Substring {
            url.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        }
        return base(lhs) == base(rhs)
    }
}
