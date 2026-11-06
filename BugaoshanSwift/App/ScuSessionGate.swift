import SwiftUI

// MARK: - 统一认证登录门（各校园/学业页共用）
//
// 冷启动时 token 过了本地 1 小时 TTL 要续期或自动登录（几百毫秒到数秒），这期间 scuState 还不是 .ready。
// 页面若当场判「未登录」、又只在 .task 里加载一次，自动登录完成后也不会刷新（2026-11-06 用户反馈：
// 开 App 进综测显示未登录，去「我的」页看是已登录，回来才正常）。页面统一这样接：
// - 加载前 `guard await environment.scuSessionReady() else { needsLogin = true; return }`：等会话恢复落地再判断
// - 认证类错误用 `needsLogin = await environment.isSignedOut(after: error)`：统一认证仍可用时（子系统 SSO
//   被拒等）显示错误、可重试，不写「未登录」
// - `.onScuSignIn { if needsLogin { await load() } }`：登录态变为可用（自动登录完成、在登录页登录、
//   网络恢复后重试成功）时自动重新加载
// - 「未登录」占位用 `ScuLoginRequiredView`：自动登录中显示「正在登录…」，否则带「登录」按钮

/// 「未登录」占位：会话恢复中显示「正在登录…」；否则说明 + 「登录」按钮（弹统一认证登录页，
/// 登录成功后页面经 onScuSignIn 自动重新加载）。自带分组底色（用作列表覆盖层时列表无行、是白底）
struct ScuLoginRequiredView: View {
    @EnvironmentObject private var authBus: AuthBus

    var description: LocalizedStringKey?

    @State private var showLogin = false

    init(_ description: LocalizedStringKey? = nil) {
        self.description = description
    }

    var body: some View {
        Group {
            if authBus.isRestoringSession {
                ProgressView("正在登录…")
            } else {
                ContentUnavailableView {
                    Label("未登录", systemImage: "person.badge.key")
                } description: {
                    if let description {
                        Text(description)
                    }
                } actions: {
                    Button("登录") { showLogin = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .stateOverlayBackground()
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                ScuLoginPage()
            }
        }
    }
}

extension View {
    /// 统一认证登录态变为可用（冷启动自动登录完成、在登录页登录、网络恢复后重试成功）时执行 action，
    /// 让显示「未登录」的页面自动重新加载。页面里经 `environment.authBus` 读状态不会随之刷新
    ///（AppEnvironment 不转发 AuthBus 的变化），所以要靠它
    func onScuSignIn(perform action: @escaping @MainActor () async -> Void) -> some View {
        modifier(ScuSignInObserver(action: action))
    }
}

private struct ScuSignInObserver: ViewModifier {
    @EnvironmentObject private var authBus: AuthBus
    let action: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content.onChange(of: authBus.scuState) { old, new in
            guard new == .ready, old != .ready else { return }
            Task { await action() }
        }
    }
}
