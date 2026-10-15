import SwiftUI
import Combine
import UserNotifications

/// 入口：AppEnvironment 构造 + 启动错误降级页（对应 main.dart 的 try/catch 壳）
@main
struct BugaoshanSwiftApp: App {
    @StateObject private var environment = AppEnvironment()
    @StateObject private var theme = ThemeManager.shared
    @UIApplicationDelegateAdaptor(GuardianAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            if let startupError = environment.startupError {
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

/// APNs 远程推送注册回调（令牌上报守护服务）+ 通知点击深链（切到校园 tab）。
/// 通知权限申请由 GuardianManager.enablePush 在用户开启守护时发起，这里只接回调。
@MainActor
final class GuardianAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            // AppEnvironment 单例不可达（@StateObject 私有）；用通知转发给根视图挂的环境。
            // 更直接的方式：全局共享——但项目手动 DI 不用单例，改由 NotificationCenter 转发
            NotificationCenter.default.post(name: .guardianDeviceToken, object: deviceToken)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // 模拟器/无推送环境：静默（守护功能本身不受影响，只是收不到推送）
    }

    // 前台也展示横幅（余额告警不能因为 app 在前台而丢失）
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // 点击通知：切到校园 tab（余额页入口在校园页；不做更深层的自动 push，保持简单）
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            NotificationCenter.default.post(name: .guardianNotificationTapped, object: nil)
        }
        completionHandler()
    }
}

extension Notification.Name {
    /// APNs 设备令牌可用（AppDelegate → RootView → GuardianManager）
    static let guardianDeviceToken = Notification.Name("guardianDeviceToken")
    /// 守护推送被点击（AppDelegate → RootView → MainTabView 切 tab）
    static let guardianNotificationTapped = Notification.Name("guardianNotificationTapped")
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
