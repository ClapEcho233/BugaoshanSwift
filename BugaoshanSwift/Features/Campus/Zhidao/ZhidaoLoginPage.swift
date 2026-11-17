import SwiftUI
import Combine
import WebKit

// MARK: - 知到登录（手机号/邮箱 + 密码；需要时弹官方滑动验证码）
//
// 第一次登录不带 validate；后端遇到 rt.status == -4 抛 `.captchaRequired`、不自动重试。
// 这时弹官方 base2 验证码页（`ZhidaoAPI.captchaURL`），用户本人拖完滑块，`verifySuccess`
// 交回的 validate 原样填进新的 `ZhidaoLoginInput` 再登录一次。票据不保存、不写日志

struct ZhidaoLoginPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let onSignIn: () -> Void

    @State private var account = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showsCaptcha = false

    private var input: ZhidaoLoginInput {
        ZhidaoLoginInput(account: account, password: password)
    }

    var body: some View {
        Form {
            Section {
                TextField("手机号 / 邮箱", text: $account)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("知到密码", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .onSubmit { Task { await submit(validate: nil) } }
            } header: {
                Text("知到账号")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let errorMessage {
                        Label {
                            Text(verbatim: errorMessage)
                        } icon: {
                            Image(systemName: "exclamationmark.circle")
                        }
                        .foregroundStyle(.red)
                    }
                    Text("手机号默认按中国大陆（+86）登录。密码只用于本次登录，不保存在本机；登录后本机只保留知到的登录凭证。")
                }
            }
        }
        .navigationTitle("登录知到")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isLoading)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isLoading {
                    ProgressView()
                } else {
                    Button("登录") {
                        Task { await submit(validate: nil) }
                    }
                    .disabled(!input.isValid)
                }
            }
        }
        .sheet(isPresented: $showsCaptcha) {
            ZhidaoCaptchaSheet { result in
                showsCaptcha = false
                switch result {
                case .verified(let validate):
                    Task { await submit(validate: validate) }
                case .failed(let message):
                    errorMessage = message
                case .cancelled:
                    errorMessage = String(localized: "已取消安全验证，登录需要先完成验证")
                }
            }
        }
    }

    private func submit(validate: String?) async {
        guard !isLoading, input.isValid else { return }
        var input = self.input
        input.validate = validate
        isLoading = true
        defer { isLoading = false }
        do {
            try await environment.zhidao.login(input)
            Haptics.success()
            onSignIn()
            dismiss()
        } catch ZhidaoError.captchaRequired where validate == nil {
            // 第一次没带票据：要先过滑动验证码，不算失败
            errorMessage = nil
            showsCaptcha = true
        } catch is CancellationError {
        } catch {
            Haptics.failure()
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 官方滑动验证码

enum ZhidaoCaptchaResult: Equatable {
    case verified(String)
    case failed(String)
    case cancelled
}

/// 铺满宽度的 large sheet（半屏浮动 sheet 在 iOS 27 会从左往右漂，见 ui-patterns.md）
struct ZhidaoCaptchaSheet: View {
    let onFinish: (ZhidaoCaptchaResult) -> Void

    @StateObject private var model = ZhidaoCaptchaModel()

    var body: some View {
        NavigationStack {
            ZhidaoCaptchaWebView(webView: model.webView)
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if let loadError = model.loadError {
                        ContentUnavailableView {
                            Label("验证码加载失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(verbatim: loadError)
                        } actions: {
                            Button("重试") { model.load() }
                                .buttonStyle(.borderedProminent)
                        }
                        .stateOverlayBackground()
                    } else if model.isLoading {
                        ProgressView("加载中…").stateOverlayBackground()
                    }
                }
                .navigationTitle("安全验证")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { onFinish(.cancelled) }
                    }
                }
        }
        .onAppear {
            model.onFinish = onFinish
            model.load()
        }
    }
}

private struct ZhidaoCaptchaWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
final class ZhidaoCaptchaModel: NSObject, ObservableObject {
    static let messageName = "zhidaoCaptcha"
    private static let host = ZhidaoAPI.captchaURL.host ?? "base2.zhihuishu.com"

    /// 官方页面在 `window.iOSInfo` 存在时经 `WebViewJavascriptBridge.callHandler(name, data)`
    /// 回调原生（wkwebviewForShuxiaUtils.js 的 iosNativeWkFun）。文档开始时放一个只转发到
    /// 本页消息处理者的同名对象；只在主框架注入，处理者再核对来源
    private static let bridgeScript = """
    (function () {
        if (window.WebViewJavascriptBridge) { return; }
        window.iOSInfo = window.iOSInfo || {};
        window.WebViewJavascriptBridge = {
            callHandler: function (name, data, callback) {
                window.webkit.messageHandlers.\(messageName).postMessage({ name: String(name), data: data || null });
            },
            registerHandler: function () {}
        };
    })();
    """

    @Published private(set) var isLoading = true
    @Published private(set) var loadError: String?

    let webView: WKWebView
    var onFinish: ((ZhidaoCaptchaResult) -> Void)?
    private var finished = false

    override init() {
        let configuration = WKWebViewConfiguration()
        // 不留 cookie / 缓存：验证码页与登录无共享状态
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let controller = configuration.userContentController
        controller.addUserScript(
            WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.isScrollEnabled = false
        super.init()
        // userContentController 强引用消息处理者，经弱引用中转避免 模型 → webView → 配置 → 模型 的环
        controller.add(ZhidaoWeakMessageHandler(self), name: Self.messageName)
        webView.navigationDelegate = self
    }

    func load() {
        loadError = nil
        isLoading = true
        finished = false
        webView.load(URLRequest(url: Self.captchaURL(width: webView.bounds.width)))
    }

    /// 弹窗宽度跟随 sheet（官方默认 360），保留 popType=2 等其余参数
    private static func captchaURL(width: CGFloat) -> URL {
        guard width > 0, var components = URLComponents(url: ZhidaoAPI.captchaURL, resolvingAgainstBaseURL: false) else {
            return ZhidaoAPI.captchaURL
        }
        let popupWidth = Int(min(360, max(280, width - 32)))
        components.queryItems = (components.queryItems ?? []).map {
            $0.name == "width" ? URLQueryItem(name: "width", value: String(popupWidth)) : $0
        }
        return components.url ?? ZhidaoAPI.captchaURL
    }

    private func finish(_ result: ZhidaoCaptchaResult) {
        guard !finished else { return }
        finished = true
        onFinish?(result)
    }
}

extension ZhidaoCaptchaModel: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 只认官方验证码页主框架发来的消息
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == Self.host,
              let body = message.body as? [String: Any],
              let name = body["name"] as? String
        else { return }
        switch name {
        case ZhidaoCaptcha.successHandlerName:
            guard let payload = body["data"] as? [String: Any],
                  JSONSerialization.isValidJSONObject(payload),
                  let data = try? JSONSerialization.data(withJSONObject: payload),
                  let validate = try? ZhidaoCaptcha.validationTicket(from: data)
            else {
                finish(.failed(ZhidaoError.invalidResponse.localizedDescription))
                return
            }
            finish(.verified(validate))
        case ZhidaoCaptcha.closeHandlerName:
            finish(.cancelled)
        case ZhidaoCaptcha.failureHandlerName:
            // 拖错一次易盾会自动刷新滑块，留在页面上让用户再试；只有组件加载失败（-100）才报错
            let code = (body["data"] as? [String: Any]).flatMap { ZhidaoPayload.integer($0["code"]) }
            if code == -100 {
                loadError = String(localized: "滑块组件没能加载，请检查网络后重试")
            }
        default:
            break
        }
    }
}

extension ZhidaoCaptchaModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failLoading(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failLoading(error)
    }

    /// 只停在官方验证码页：主框架跳到别处一律不放行（不跟随重定向，同后端）
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.targetFrame?.isMainFrame ?? false else {
            decisionHandler(.allow)
            return
        }
        let url = navigationAction.request.url
        decisionHandler(url?.scheme == "https" && url?.host == Self.host ? .allow : .cancel)
    }

    private func failLoading(_ error: any Error) {
        if (error as? URLError)?.code == .cancelled { return }
        isLoading = false
        loadError = String(localized: "知到网络请求失败，请稍后重试")
    }
}

/// WKUserContentController 会强引用消息处理者，经这一层弱引用转发
@MainActor
private final class ZhidaoWeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
