import Foundation

/// 综合素质测评（综测，xsc.scu.edu.cn/QEPhone）子系统认证。
///
/// 认证链路（逆向自云上川大 App 抓包 + 综测 Web SPA，见 docs/notes/qe-api-map.md）：
///
/// 1. 复用 L3 ScuAuth 会话：`GET id.scu.edu.cn/enduser/sp/sso/scdxplugin_jwt67
///    ?enterpriseId=scdx`（与 zhjw 的 scdxplugin_jwt23 同族插件入口；综测
///    id_token 的 aud 即为 scdxplugin_jwt67）+ `Authorization: Bearer <SCU token>`
/// 2. 服务端 302 链：id.scu.edu.cn → xsc.scu.edu.cn/QEPhone/PhoneAPI/AppLogin/StuIndex
///    ?id_token={RS256 JWT}（一次性，10 分钟有效，由插件自动签发）
/// 3. StuIndex 返回 HTML 脚本：`sessionStorage.setItem('token','…')` —— 即综测
///    PhoneAPI 的 Bearer token（无状态、无 Cookie）
///
/// ★ 全链必须用与 ScuAuth 签发时一致的**桌面 UA**（IDaaS token 与 UA 绑定，
/// 移动端 UA 报 401 code:827 browser mismatch；xsc PhoneAPI 路径不拦桌面 UA）。
///
/// token 与 SCU principal 绑定持久化（Keychain qe_session_v1）；根 client 身份
/// 变化（登出/换号/刷新）或 PhoneAPI 返回 401 时重新走 SSO。single-flight。
actor XscQeAuth: SubsystemAuth {

    let moduleId = "qe"
    let dependencies: [any SubsystemAuth] = []

    /// SSO 入口候选链（按序尝试；首跳带 SCU Bearer + 会话 Cookie，**必须用与
    /// token 签发时相同的桌面 UA**——go_/sp 插件校验 token 与 UA 绑定，
    /// 移动端 UA 会报 827 "Invalid token, browser mismatch"）。
    ///
    /// 实测记录（2026-09）：
    /// - `enduser/sp/sso/scdxplugin_jwt67?enterpriseId=scdx&target_url=index`：
    ///   与 zhjw(jwt23) 同族插件入口，桌面 UA + Bearer → 303 → xsc StuIndex ✓
    /// - `portal/sso/go_{uuid}?access_token=`：Web 版门户入口（登录页 JS 逆向）
    ///   兑底；uuid 为云上川大 App 门户链接 ID（appId=1917）
    static let ssoCandidates: [URL] = [
        URL(string: "https://id.scu.edu.cn/enduser/sp/sso/scdxplugin_jwt67?enterpriseId=scdx&target_url=index")!,
        URL(string: "https://id.scu.edu.cn/api/bff/v1.2/enduser/portal/sso/go_2bed30ead40a3172c77ff14725b96ea5JG1eppC7Nuj?access_token=")!,
    ]

    /// StuIndex HTML 中 token / refresh_token 的提取正则
    ///（H5 实测形态：`sessionStorage.setItem('token','xxx')`）
    private static let reToken = try! NSRegularExpression(
        pattern: #"setItem\(\s*['"]token['"]\s*,\s*['"]([^'"]+)['"]"#)
    private static let reRefreshToken = try! NSRegularExpression(
        pattern: #"setItem\(\s*['"]refresh_token['"]\s*,\s*['"]([^'"]+)['"]"#)

    private let scuAuth: ScuAuth
    private let secure: SecureStore
    private let log: AuthLogger
    private weak var bus: AuthBus?

    private var tokenStorage: String?
    private var refreshTokenStorage: String?
    private var boundScuPrincipal: String?
    private var loginTask: Task<String, Error>?
    private var loginToken: UUID?
    private var lastScuClient: CookieClient?
    /// 进行中的过期恢复（single-flight，见 recoverExpiredSession）
    private var recoverTask: Task<Bool, Never>?
    private var recoverToken: UUID?
    /// 登出/失效代次（同 CcylAuth.authGeneration 语义）
    private var authGeneration = 0

    init(
        scuAuth: ScuAuth,
        secure: SecureStore = KeychainStore(),
        log: AuthLogger = .shared,
        bus: AuthBus? = nil
    ) {
        self.scuAuth = scuAuth
        self.secure = secure
        self.log = log
        self.bus = bus
    }

    // MARK: - 绑定校验（所有读取的门卫；不跨账号）

    private func boundToken() async -> String? {
        let principal = await scuAuth.principal
        guard let tokenStorage, let boundScuPrincipal,
              boundScuPrincipal == principal else { return nil }
        return tokenStorage
    }

    func tokenIfBound() async -> String? { await boundToken() }
    func refreshTokenIfBound() async -> String? {
        guard await boundToken() != nil else { return nil }
        return refreshTokenStorage
    }
    func isLoggedIn() async -> Bool { await boundToken() != nil }
    var isReady: Bool { tokenStorage != nil }

    // MARK: - 恢复

    /// qe_session_v1 仅在持久化 principal 与当前 SCU principal 一致时恢复
    func restoreFromStorage() async {
        guard let raw = await secure.read(StorageKeys.qeSession),
              let data = raw.data(using: .utf8),
              let session = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let persistedPrincipal = SafeJSON.string(session["scuPrincipal"])
        let principal = await scuAuth.principal
        if let principal, !persistedPrincipal.isEmpty, persistedPrincipal == principal {
            tokenStorage = SafeJSON.string(session["token"])
            refreshTokenStorage = SafeJSON.string(session["refreshToken"])
            boundScuPrincipal = persistedPrincipal
            log.d("QE", "init: session restored")
        } else {
            log.d("QE", "init: principal mismatch, wiping session")
            await secure.delete(StorageKeys.qeSession)
        }
    }

    // MARK: - 登录（SSO → StuIndex → Bearer token）

    /// 取可用 token；已绑定直接返回，否则 single-flight 走 SSO
    func getToken() async throws -> String {
        if let bound = await boundToken() { return bound }
        // 过期恢复进行中：等它落地。另起登录会把代次 +1，让恢复的提交被跳过
        if let recovering = recoverTask {
            _ = await recovering.value
            if let bound = await boundToken() { return bound }
        }
        if let task = loginTask {
            return try await task.value
        }
        authGeneration += 1
        let generation = authGeneration
        let task = Task { try await self.doLogin(generation: generation) }
        let token = UUID()
        loginTask = task
        loginToken = token
        defer {
            if loginToken == token {
                loginTask = nil
                loginToken = nil
            }
        }
        return try await task.value
    }

    private func doLogin(generation: Int) async throws -> String {
        let principal = await scuAuth.principal
        guard let principal else {
            throw SCUError.unauthenticated(String(localized: "综测：无法确认当前校园账号，请先登录"))
        }
        let scuClient = try await scuAuth.getClient()
        // 根 client 更换（登出/换号/刷新重建）→ 作废本地 token
        if scuClient !== lastScuClient {
            tokenStorage = nil
            refreshTokenStorage = nil
            boundScuPrincipal = nil
            lastScuClient = scuClient
        }
        let bearer = try await scuAuth.getAccessToken()
        log.i("QE", "SSO: starting (candidates=\(Self.ssoCandidates.count))")

        // 第二候选需拼 access_token（token 与 UA 绑定，仅查询参数形式）
        let candidates: [(String, URL)] = Self.ssoCandidates.enumerated().map { i, url in
            ("candidate[\(i)]", i == 1 ? URL(string: url.absoluteString + bearer)! : url)
        }

        var lastError: Error = SCUError.service(String(localized: "综测 SSO 入口为空"))
        for (name, candidate) in candidates {
            let resp: HTTPResponse
            do {
                resp = try await scuClient.followRedirects(
                    to: candidate,
                    headers: [
                        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                        "User-Agent": Constants.userAgent,
                        "Authorization": "Bearer \(bearer)",
                    ]
                )
            } catch {
                lastError = error
                log.w("QE", "SSO \(name) transport error: \(error)")
                continue
            }
            if resp.statusCode == 483 {
                throw SCUError.service(
                    String(localized: "综测被校园网防火墙拦截（483）。请断开代理/VPN，使用校园网或移动数据后重试"),
                    statusCode: 483)
            }
            if resp.statusCode == 401 || resp.statusCode == 403 {
                let snippet = String(resp.bodyString.prefix(200)).replacingOccurrences(of: "\n", with: " ")
                log.w("QE", "SSO \(name) rejected (\(resp.statusCode)) body=\(snippet)")
                lastError = SCUError.unauthenticated(String(localized: "综测 SSO 登录被拒（HTTP \(resp.statusCode)）"))
                continue
            }
            if !(200..<300).contains(resp.statusCode) {
                log.w("QE", "SSO \(name) HTTP \(resp.statusCode), final=\(AuthLogRedactor.redactURL(resp.finalURL))")
                lastError = SCUError.service(
                    String(localized: "综测 SSO 登录失败（HTTP \(resp.statusCode)）"), statusCode: resp.statusCode)
                continue
            }

            let body = resp.bodyString
            // 落回登录页 = 根会话失效（所有候选都会失败，直接终止链）
            if LoginPageDetector.looksLikeLoginPage(body) {
                log.w("QE", "SSO \(name) landed on login page, final=\(AuthLogRedactor.redactURL(resp.finalURL))")
                throw SCUError.unauthenticated(String(localized: "综测 SSO 落到了登录页：统一认证会话已失效"))
            }
            guard let token = Self.extractMatch(Self.reToken, in: body), !token.isEmpty else {
                let snippet = String(body.prefix(300)).replacingOccurrences(of: "\n", with: " ")
                let finalURL = AuthLogRedactor.redactURL(resp.finalURL)
                log.w("QE", "SSO \(name) token not found, final=\(finalURL) body=\(snippet)")
                lastError = SCUError.service(
                    String(localized: "综测登录页解析失败：未找到 token（\(finalURL)）"))
                continue
            }
            let refreshToken = Self.extractMatch(Self.reRefreshToken, in: body) ?? ""

            // 代次校验：invalidate/recover 期间不提交（防登出竞态复活会话）
            guard authGeneration == generation else {
                log.w("QE", "commit skipped: generation changed")
                throw SCUError.unauthenticated(String(localized: "综测登录已取消"))
            }
            tokenStorage = token
            refreshTokenStorage = refreshToken
            boundScuPrincipal = principal
            let session: [String: Any] = [
                "token": token,
                "refreshToken": refreshToken,
                "scuPrincipal": principal,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: session),
               let json = String(data: data, encoding: .utf8) {
                await secure.write(StorageKeys.qeSession, json)
            }
            if let bus {
                Task { @MainActor in bus.subsystemReady["qe"] = true }
            }
            log.i("QE", "SSO: ok via \(name) (token len \(token.count))")
            return token
        }
        throw lastError
    }

    // MARK: - 过期恢复

    /// PhoneAPI 401 后的静默重登（清 token 重走 SSO；single-flight）。
    /// 综测首页三个接口并行，存着的 token 过期时会同时 401：原先每次调用都把代次 +1，后来的作废先来的提交，
    /// 首页接口拿不到新 token 就报「综测登录已过期，重新登录失败」（2026-11-06 模拟器实测）。
    /// failedToken：调用方失败请求所用的 token；别的调用已经换上新 token 时直接返回 true、用新的重放
    func recoverExpiredSession(failedToken: String? = nil) async -> Bool {
        if let failedToken, let current = await boundToken(), current != failedToken {
            return true
        }
        if let task = recoverTask {
            return await task.value
        }
        // 非结构化任务：发起恢复的请求被取消（页面关掉、并行的 async let 被连带取消）时不连累其他等待者
        let task = Task { await self.doRecoverExpiredSession() }
        let id = UUID()
        recoverTask = task
        recoverToken = id
        defer {
            if recoverToken == id {
                recoverTask = nil
                recoverToken = nil
            }
        }
        return await task.value
    }

    private func doRecoverExpiredSession() async -> Bool {
        authGeneration += 1
        let generation = authGeneration
        await secure.delete(StorageKeys.qeSession)
        tokenStorage = nil
        refreshTokenStorage = nil
        boundScuPrincipal = nil
        // 等待可能存在的旧登录任务落地（其提交会因代次变化被跳过）
        if let task = loginTask {
            _ = try? await task.value
        }
        do {
            _ = try await doLogin(generation: generation)
            return authGeneration == generation && tokenStorage != nil
        } catch {
            log.w("QE", "recoverExpiredSession failed: \(error)")
            return false
        }
    }

    // MARK: - SubsystemAuth

    func ensureAuthenticated() async throws {
        _ = try await getToken()
    }

    func invalidate() async {
        authGeneration += 1
        if let task = loginTask {
            task.cancel()
        }
        loginTask = nil
        loginToken = nil
        tokenStorage = nil
        refreshTokenStorage = nil
        boundScuPrincipal = nil
        lastScuClient = nil
        if let bus {
            let id = moduleId
            Task { @MainActor in bus.subsystemReady[id] = false }
        }
    }

    /// 清内存 + 清持久化（登出路径）
    func invalidateSession() async {
        await invalidate()
        await secure.delete(StorageKeys.qeSession)
    }

    // MARK: - 解析

    private static func extractMatch(_ regex: NSRegularExpression, in body: String) -> String? {
        let range = NSRange(body.startIndex..., in: body)
        guard let m = regex.firstMatch(in: body, range: range),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: body) else {
            return nil
        }
        return String(body[r]).trimmingCharacters(in: .whitespaces)
    }
}
