import SwiftUI
import UIKit
import Combine

/// 长按 App 图标的快捷操作（2026-11-11）：课表 / 成绩 / 电费查询 / 第二课堂，点了直达该页，
/// 与小组件深链走同一条路由（`AppEnvironment.pendingRoute`）。
///
/// SwiftUI 的 App 生命周期收不到快捷操作，所以挂了一个只做这件事的应用代理与场景代理：
/// 冷启动时快捷操作在场景连接参数里，App 已在后台时由场景代理的回调送达。两条路都只把目标页
/// 记到 `QuickActionCenter`，由 `RootView` 上的 `WidgetBridge` 取走——界面还没建好时先存着
enum QuickActions {

    /// 列出的页面（Dock id），顺序即长按菜单里的顺序
    static let dockIds = ["course", "grades", "balance_query", "ccyl"]

    private static let typePrefix = (Bundle.main.bundleIdentifier ?? "bugaoshan") + ".open."

    /// 启动时登记（标题随 App 语言）。动态登记而不写进 Info.plist：标题直接用 Dock 项的本地化名称
    @MainActor
    static func install() {
        UIApplication.shared.shortcutItems = dockIds.compactMap { id in
            guard let item = DockRegistry.item(id: id) else { return nil }
            return UIApplicationShortcutItem(
                type: typePrefix + id,
                localizedTitle: String(localized: String.LocalizationValue(item.label)),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: item.icon),
                userInfo: nil)
        }
    }

    /// 快捷操作对应的 Dock id；不是本 App 登记的类型返回 nil
    static func dockId(for item: UIApplicationShortcutItem) -> String? {
        dockId(forType: item.type)
    }

    static func dockId(forType type: String) -> String? {
        guard type.hasPrefix(typePrefix) else { return nil }
        let id = String(type.dropFirst(typePrefix.count))
        return dockIds.contains(id) ? id : nil
    }

    @MainActor
    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let id = dockId(for: item) else { return false }
        QuickActionCenter.shared.pendingDockId = id
        return true
    }
}

/// 等待界面取走的快捷操作
@MainActor
final class QuickActionCenter: ObservableObject {
    static let shared = QuickActionCenter()

    @Published var pendingDockId: String?
}

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if !AppRuntime.isHostingUnitTests {
            QuickActions.install()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // 冷启动：是点快捷操作启动的就先记下
        if let item = options.shortcutItem {
            QuickActions.handle(item)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {

    /// App 已在运行（后台）时点快捷操作
    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem
    ) async -> Bool {
        QuickActions.handle(shortcutItem)
    }
}
