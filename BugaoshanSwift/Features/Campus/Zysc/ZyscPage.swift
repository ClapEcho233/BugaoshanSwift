import Combine
import SwiftUI
import WebKit

/// 志愿四川页（2026-11-04 用户要求：App 保存证件号 + 密码，打开时没登录或登录已过期就自动重新登录）。
///
/// 网页本身照旧（H5 + 美化脚本），前面加一道原生登录门：
/// - 保存了登录信息时，先在同源空白页读网页 localStorage 的 token，原生调 `user/userMessage` 校验；
///   没有 token 或已失效（401 / 434）就原生调 `auth/login`，按 H5 的键写回 localStorage 再加载网页。
///   校验超时或服务端异常按「不确定」处理、直接加载，不为此重登（单端登录，重登会挤掉别处的登录）
/// - 浏览中带 token 的接口报登录失效时同样自动重登一次（60 秒冷却），重登后原页重载
/// - 自动登录被服务端拒绝（密码改过等）就暂停自动登录并提示，免得拿错误密码反复尝试
/// - 没保存时与原来一样直接打开；在网页里用证件号登录成功后询问是否保存
/// 协议细节见 `ZyscAccount.swift` 文件头
struct ZyscPage: View {
    @StateObject private var model = ZyscWebModel()
    @State private var showAccount = false

    var body: some View {
        ZyscWebView(webView: model.webView)
            .overlay {
                if model.showsProgress {
                    VStack(spacing: 12) {
                        ProgressView()
                        model.phase == .signingIn ? Text("正在登录志愿四川…") : Text("正在检查登录状态…")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.showsProgress)
            .navigationTitle("志愿四川")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        model.webView.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("后退")
                    .disabled(!model.canGoBack)
                    Button {
                        model.webView.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .accessibilityLabel("前进")
                    .disabled(!model.canGoForward)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAccount = true
                    } label: {
                        Image(systemName: "person.badge.key")
                    }
                    .accessibilityLabel("登录信息")
                }
            }
            .sheet(isPresented: $showAccount) {
                ZyscAccountSheet(model: model)
            }
            .alert(
                alertTitle,
                isPresented: Binding(
                    get: { model.alert != nil },
                    set: { if !$0 { model.alert = nil } }
                ),
                presenting: model.alert
            ) { alert in
                switch alert {
                case .loginFailed:
                    Button("更新登录信息") { showAccount = true }
                    Button("好", role: .cancel) {}
                case .passwordChangeRequired:
                    Button("好", role: .cancel) {}
                case .offerSave(let captured):
                    Button("保存") { Task { await model.save(captured) } }
                    Button("不保存", role: .cancel) {}
                }
            } message: { alert in
                switch alert {
                case .loginFailed(let reason):
                    Text("\(reason)\n可以在右上角「登录信息」里更新密码。")
                case .passwordChangeRequired(let reason):
                    Text(verbatim: reason)
                case .offerSave(let captured):
                    Text("保存后，打开志愿四川时如果没有登录或登录已过期，会自动用证件号 \(captured.maskedCardNum) 登录。密码只保存在本机钥匙串里。")
                }
            }
            .task { await model.start() }
    }

    private var alertTitle: Text {
        switch model.alert {
        case .loginFailed?:
            Text("自动登录失败")
        case .passwordChangeRequired?:
            Text("需要先修改密码")
        case .offerSave(let captured)?:
            if let saved = model.credentials {
                saved.cardNum == captured.cardNum ? Text("更新保存的密码？") : Text("改为保存这个账号？")
            } else {
                Text("保存志愿四川登录信息？")
            }
        case nil:
            Text(verbatim: "")
        }
    }
}

enum ZyscAlert: Equatable {
    /// 自动登录失败（被拒绝时已暂停自动登录）
    case loginFailed(String)
    case passwordChangeRequired(String)
    /// 网页里证件登录成功，询问是否保存（或更新）这组证件号与密码
    case offerSave(ZyscCredentials)
}

/// 模型持有的 WKWebView 直接挂进视图层级（预检、写登录态、重载都由模型驱动）
private struct ZyscWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 模型

@MainActor
final class ZyscWebModel: NSObject, ObservableObject {
    enum Phase: Equatable {
        /// 读 token、校验登录态
        case preparing
        /// 原生登录中
        case signingIn
        case ready
    }

    @Published private(set) var phase: Phase = .preparing
    /// 加载覆盖层：登录时立即显示；检查登录态通常两三百毫秒就完，超过 0.4 秒才显示，免得一闪
    @Published private(set) var showsProgress = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var credentials: ZyscCredentials?
    @Published var alert: ZyscAlert?

    let webView: WKWebView

    private let api: ZyscApi
    private let store: ZyscCredentialStore
    private let beautifyJS: String?
    private var started = false
    /// 浏览中自动重登的冷却：登录成功但接口仍报失效时不至于循环重登
    private var lastExpiryRelogin: Date?
    private var pendingDocument: (navigation: WKNavigation, continuation: CheckedContinuation<Void, Never>)?
    private var progressTask: Task<Void, Never>?
    private var observations: [NSKeyValueObservation] = []

    init(api: ZyscApi = ZyscApi(), store: ZyscCredentialStore = ZyscCredentialStore()) {
        #if DEBUG
        if let (mockApi, mockStore) = ZyscMock.dependencies() {
            self.api = mockApi
            self.store = mockStore
        } else {
            self.api = api
            self.store = store
        }
        #else
        self.api = api
        self.store = store
        #endif
        beautifyJS = Self.bundledScript("volunteer_sichuan")

        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let controller = configuration.userContentController
        if let bridge = Self.bundledScript("zysc_bridge") {
            controller.addUserScript(
                WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = Constants.userAgent
        super.init()

        // userContentController 强引用消息处理者，经弱引用中转避免 模型 → webView → 配置 → 模型 的环
        controller.add(WeakScriptMessageHandler(self), name: "zysc")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // H5 是单页应用，页内跳转只改 url 与历史，不触发 didFinish
        observations = [
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateNavigationState() }
            },
            webView.observe(\.canGoBack) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateNavigationState() }
            },
            webView.observe(\.canGoForward) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateNavigationState() }
            },
        ]
    }

    // MARK: 打开页面

    func start() async {
        guard !started else { return }
        started = true
        let saved = await store.load()
        credentials = saved
        guard let saved, saved.pausedReason == nil else {
            finish(loading: ZyscApi.homeURL)
            return
        }
        enter(.preparing)
        await openBlankDocument()
        let token = await currentToken()
        if !token.isEmpty, await checkToken(token) != .expired {
            finish(loading: ZyscApi.homeURL)
            return
        }
        await autoSignIn(saved, landing: ZyscApi.homeURL, duringBrowsing: false)
    }

    // MARK: 登录信息（sheet 调用）

    /// 先用这组信息登录，成功才保存；登录态写进网页并重载当前页（在登录页时回首页）。
    /// 返回失败原因（nil = 成功）
    func saveAndSignIn(_ input: ZyscCredentials) async -> String? {
        do {
            let session = try await api.login(input)
            var saved = input
            saved.pausedReason = nil
            await store.save(saved)
            credentials = saved
            enter(.signingIn)
            await apply(session, landing: ZyscWeb.landing(after: webView.url))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 保存网页里登录成功的那组信息（不再验证）
    func save(_ captured: ZyscCredentials) async {
        var saved = captured
        saved.pausedReason = nil
        await store.save(saved)
        credentials = saved
    }

    func deleteCredentials() async {
        await store.delete()
        credentials = nil
    }

    // MARK: 自动登录

    /// - duringBrowsing: 浏览中登录失效触发。失败时不改动页面（网页自己会跳到它的登录页）
    private func autoSignIn(_ saved: ZyscCredentials, landing: URL, duringBrowsing: Bool) async {
        enter(.signingIn)
        do {
            let session = try await api.login(saved)
            await apply(session, landing: landing)
        } catch ZyscError.rejected(let message) {
            var paused = saved
            paused.pausedReason = message
            await store.save(paused)
            credentials = paused
            alert = .loginFailed(message)
            finish(loading: duringBrowsing ? nil : landing)
        } catch ZyscError.passwordChangeRequired(let message) {
            alert = .passwordChangeRequired(message)
            finish(loading: duringBrowsing ? nil : ZyscApi.loginPageURL)
        } catch {
            alert = .loginFailed(error.localizedDescription)
            finish(loading: duringBrowsing ? nil : landing)
        }
    }

    /// 网页里带 token 的接口报登录失效（bridge 每个文档只报一次）
    private func handleExpired() async {
        guard phase == .ready, let saved = credentials, saved.pausedReason == nil else { return }
        if let last = lastExpiryRelogin, Date().timeIntervalSince(last) < 60 { return }
        lastExpiryRelogin = Date()
        await autoSignIn(saved, landing: ZyscWeb.landing(after: webView.url), duringBrowsing: true)
    }

    /// 网页里证件登录成功：与已保存的相同就只解除暂停，否则询问保存
    private func handleWebLogin(_ captured: ZyscCredentials) {
        guard !captured.cardNum.isEmpty, !captured.password.isEmpty else { return }
        if let saved = credentials, saved.sameLogin(as: captured) {
            if saved.pausedReason != nil {
                Task { await save(captured) }
            }
            return
        }
        alert = .offerSave(captured)
    }

    /// 写登录态并跳到 landing。当前不在站内（外链页面）时先回同源空白页再写
    private func apply(_ session: ZyscLoginSession, landing: URL) async {
        if !ZyscWeb.isSitePage(webView.url), !ZyscWeb.isPreflight(webView.url) {
            await openBlankDocument()
        }
        _ = try? await webView.evaluateJavaScript(ZyscWeb.writeSessionScript(session))
        finish(loading: landing)
    }

    // MARK: 网页操作

    /// 同源空白页：localStorage 按源隔离，不加载 H5 就能读写它的登录态（不发请求）
    private func openBlankDocument() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            resumeAnyPendingDocument()
            guard let navigation = webView.loadHTMLString(
                "<!DOCTYPE html><html><head><meta name=\"viewport\" content=\"width=device-width\"></head><body></body></html>",
                baseURL: ZyscWeb.preflightURL
            ) else {
                continuation.resume()
                return
            }
            pendingDocument = (navigation, continuation)
            // 兜底：导航回调意外缺失时不让页面一直卡在加载
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.resumePendingDocument(navigation)
            }
        }
    }

    /// 空白页加载完（或失败）：结束等待。只认 openBlankDocument 发起的那次导航
    @discardableResult
    private func resumePendingDocument(_ navigation: WKNavigation?) -> Bool {
        guard let navigation, let pending = pendingDocument, pending.navigation === navigation else {
            return false
        }
        resumeAnyPendingDocument()
        return true
    }

    private func resumeAnyPendingDocument() {
        guard let pending = pendingDocument else { return }
        pendingDocument = nil
        pending.continuation.resume()
    }

    private func currentToken() async -> String {
        (try? await webView.evaluateJavaScript(ZyscWeb.readTokenScript)) as? String ?? ""
    }

    /// 校验 token，最多等 6 秒：超时 / 网络错误 / 服务端异常返回 nil（不确定）
    private func checkToken(_ token: String) async -> ZyscTokenStatus? {
        let api = self.api
        return await withTaskGroup(of: ZyscTokenStatus?.self) { group in
            group.addTask { try? await api.tokenStatus(token) }
            group.addTask {
                try? await Task.sleep(for: .seconds(6))
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
    }

    private func navigate(to url: URL) {
        if ZyscWeb.differOnlyInFragment(webView.url, url) {
            // 只差 # 之后的部分时 load 是同文档跳转、不会重新加载，网页读不到新写的登录态
            let target = (try? JSONEncoder().encode(url.absoluteString)).flatMap { String(data: $0, encoding: .utf8) }
            guard let target else { return }
            webView.evaluateJavaScript("location.replace(\(target)); location.reload();", completionHandler: nil)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    private func enter(_ newPhase: Phase) {
        phase = newPhase
        if newPhase == .signingIn {
            progressTask?.cancel()
            showsProgress = true
        } else if progressTask == nil, !showsProgress {
            progressTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.showsProgress = true
            }
        }
    }

    private func finish(loading url: URL?) {
        if let url { navigate(to: url) }
        phase = .ready
        progressTask?.cancel()
        progressTask = nil
        showsProgress = false
    }

    /// 返回键不能退到预检空白页
    private func updateNavigationState() {
        let back = webView.backForwardList.backItem
        canGoBack = back.map { !ZyscWeb.isPreflight($0.url) } ?? false
        canGoForward = webView.canGoForward
    }

    private static func bundledScript(_ name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

extension ZyscWebModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if resumePendingDocument(navigation) { return }
        if ZyscWeb.isSitePage(webView.url), let beautifyJS {
            webView.evaluateJavaScript(beautifyJS, completionHandler: nil)
        }
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        resumePendingDocument(navigation)
        updateNavigationState()
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        resumePendingDocument(navigation)
        updateNavigationState()
    }
}

extension ZyscWebModel: WKUIDelegate {
    /// H5 里 window.open 的链接（西部计划、积分明细等）：没有多窗口，在当前页打开
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

extension ZyscWebModel: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // 只认站点主框架发来的消息
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == ZyscWeb.host,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return }
        switch type {
        case "login":
            handleWebLogin(ZyscCredentials(
                cardNum: ZyscCredentials.normalizedCardNum(SafeJSON.string(body["cardNum"])),
                password: SafeJSON.string(body["password"])
            ))
        case "expired":
            Task { await handleExpired() }
        default:
            break
        }
    }
}

/// WKUserContentController 会强引用消息处理者，经这一层弱引用转发
@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

extension ZyscWeb {
    static func isPreflight(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.host == preflightURL.host && url.path == preflightURL.path
    }

    /// 「清除所有数据」：删掉 WebView 里志愿四川（scyol.com）的 Cookie 与 localStorage 等网站数据
    @MainActor
    static func removeWebsiteData() async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let matched = records.filter { $0.displayName == "scyol.com" || $0.displayName.hasSuffix(".scyol.com") }
        guard !matched.isEmpty else { return }
        await store.removeData(ofTypes: types, for: matched)
    }
}

// MARK: - 登录信息 sheet

/// 证件号 + 密码。保存前先登录一次（成功才保存），登录态随即写进网页
struct ZyscAccountSheet: View {
    @ObservedObject var model: ZyscWebModel

    @Environment(\.dismiss) private var dismiss
    @State private var cardNum = ""
    @State private var password = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var confirmDelete = false

    private var draft: ZyscCredentials {
        ZyscCredentials(cardNum: ZyscCredentials.normalizedCardNum(cardNum), password: password)
    }

    private var isDirty: Bool {
        if let saved = model.credentials { return !saved.sameLogin(as: draft) }
        return !cardNum.isEmpty || !password.isEmpty
    }

    private var canSave: Bool { !draft.cardNum.isEmpty && !draft.password.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("证件号码", text: $cardNum)
                        .textContentType(.username)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                } header: {
                    Text("志愿四川账号")
                } footer: {
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(.red)
                    } else {
                        Text("保存时会先用这组证件号和密码登录一次，成功才保存。之后打开志愿四川时，如果没有登录或登录已过期，会自动重新登录。密码只保存在本机钥匙串里。")
                    }
                }
                .disabled(saving)

                if let saved = model.credentials {
                    Section {
                        if let reason = saved.pausedReason {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: "pause.circle.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("自动登录已暂停")
                                    Text(verbatim: reason)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("用已保存的信息重新登录") {
                            Task { await submit(saved) }
                        }
                        .disabled(saving)
                        Button("删除登录信息", role: .destructive) {
                            confirmDelete = true
                        }
                        .disabled(saving)
                        .confirmationDialog("删除志愿四川登录信息？", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("删除", role: .destructive) {
                                Task {
                                    await model.deleteCredentials()
                                    dismiss()
                                }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("删除后不再自动登录，网页里当前的登录状态不受影响。")
                        }
                    } footer: {
                        saved.pausedReason == nil
                            ? Text("证件号 \(saved.maskedCardNum)")
                            : Text("密码改过的话，在上面填新密码后保存，即恢复自动登录。")
                    }
                }
            }
            .modifier(DraftEditorChrome(
                title: "登录信息",
                isDirty: isDirty,
                canSave: canSave,
                saving: saving,
                save: { Task { await submit(draft) } }
            ))
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            cardNum = model.credentials?.cardNum ?? ""
            password = model.credentials?.password ?? ""
        }
    }

    private func submit(_ credentials: ZyscCredentials) async {
        saving = true
        errorMessage = nil
        let failure = await model.saveAndSignIn(credentials)
        saving = false
        if let failure {
            errorMessage = failure
        } else {
            dismiss()
        }
    }
}
