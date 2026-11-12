import SwiftUI
import Combine

/// 入口：AppEnvironment 构造 + 启动错误降级页（对应 main.dart 的 try/catch 壳）
@main
struct BugaoshanSwiftApp: App {
    /// 只为接收长按 App 图标的快捷操作（见 QuickActions）
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var environment = AppEnvironment()
    @StateObject private var theme = ThemeManager.shared

    var body: some Scene {
        WindowGroup {
            if AppRuntime.isHostingUnitTests {
                // 单测宿主：不建界面、不走启动序列（见 AppRuntime）
                Color.clear
            } else if let startupError = environment.startupError {
                StartupErrorView(message: startupError) {
                    environment.clearStartupError()
                    Task { await environment.bootstrap() }
                }
            } else {
                RootView()
                    // 学校时间统一按北京时间：日期选择器、Text(date, style:) 等系统控件
                    // 跟随环境时区，设备不在东八区时也按北京日历显示与取值（见 BeijingTime）
                    .environment(\.timeZone, BeijingTime.timeZone)
                    .environmentObject(environment)
                    .environmentObject(environment.config)
                    .environmentObject(environment.authBus)
                    .environmentObject(theme)
                    .task {
                        if environment.startupError == nil {
                            await environment.bootstrap()
                        }
                    }
            }
        }
    }
}

/// 启动失败降级页
struct StartupErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Bugaoshan 启动失败", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: message)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
        } actions: {
            Button("重试", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// 主题管理（三模式：system 退化为默认蓝 / custom 用户选色 / backgroundImage 取色——后续阶段补全）
@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    enum Mode: String, CaseIterable {
        case system
        case custom
    }

    @Published var mode: Mode = .system
    @Published var customColor: Color = .blue

    var accentColor: Color? {
        switch mode {
        case .system: return nil
        case .custom: return customColor
        }
    }
}
