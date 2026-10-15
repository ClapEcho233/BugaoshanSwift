import SwiftUI

/// 主界面：dock 驱动的 TabView（iOS 26+ 自动液态玻璃 tab bar）。
/// 层级：NavigationStack 为父、TabView 为子——二级页 push 到外层栈，
/// 与 TabView 平级，转场时连同 tab bar 整体盖过去、返回时随根页面露出
/// （tab bar 与根页面同层）；若栈在 tab 内则 tab bar 会浮在所有二级页之上。
/// tab 根页面统一隐藏导航栏，标题/操作由页面内容承担（见 body 内注释）；
/// TabView 子视图的导航偏好不会传到外层共享导航栏，嵌套 NavigationStack
/// 也会被外层栈压平，因此根页面无法使用系统导航栏。
/// visibleDockIds 决定 tab 内容与顺序；少于 2 项时不显示 tab bar。
struct MainTabView: View {
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus

    /// 默认停在主页；主页被移出 dock 时回落到第一个 tab（见 onAppear）
    @State private var selection: String = "home"

    var body: some View {
        let visibleIds = visibleTabIds
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(visibleIds, id: \.self) { id in
                    tabContent(for: id)
                        .tabItem {
                            let item = DockRegistry.item(id: id)
                            Label(LocalizedStringKey(item?.label ?? id), systemImage: item?.icon ?? "circle")
                        }
                        .tag(id)
                }
            }
            .onAppear {
                if !visibleIds.contains(selection), let first = visibleIds.first {
                    selection = first
                }
            }
            // 跨 tab 跳转（守护推送深链、主页「去导入」）：切到指定 tab（消费后清空，避免返回时重复跳转）
            .onChange(of: environment.pendingTab) { _, pending in
                guard let pending, visibleIds.contains(pending) else { return }
                selection = pending
                environment.pendingTab = nil
            }
            // 根级所有 tab 统一隐藏导航栏：标题由页面内容承担。
            // 规避单栈架构下共享导航栏大标题的滚动跟踪在 tab 间切换不重绑的
            // 系统缺陷，以及按 tab 切换导航栏显隐造成的中间帧闪烁。
            // push 二级页自带系统导航栏（标题+返回键），不受根级隐藏影响。
            .toolbar(.hidden, for: .navigationBar)
            // 右滑返回根页面时导航栏由显示变隐藏，iOS 27.1 起返回键/标题会脱离退出页跳位
            .anchorsNavigationBarOnInteractivePop()
        }
    }

    private var visibleTabIds: [String] {
        let ids = config.visibleDockIds
        return ids.count >= 2 ? ids : (ids.first.map { [$0] } ?? ["course"])
    }

    @ViewBuilder
    private func tabContent(for id: String) -> some View {
        switch id {
        case "home":
            HomePage()
        case "course":
            CoursePage()
        case "campus":
            CampusPage()
        case "profile":
            ProfilePage()
        default:
            PlaceholderFeaturePage(dockId: id)
        }
    }
}

/// 未实现功能的占位页（后续阶段逐个替换为真实现）
struct PlaceholderFeaturePage: View {
    let dockId: String

    var body: some View {
        ContentUnavailableView {
            Label(LocalizedStringKey(DockRegistry.item(id: dockId)?.label ?? dockId), systemImage: DockRegistry.item(id: dockId)?.icon ?? "circle")
        } description: {
            Text("该功能将在后续版本中提供")
        }
        .navigationTitle(Text(LocalizedStringKey(DockRegistry.item(id: dockId)?.label ?? dockId)))
        .navigationBarTitleDisplayMode(.inline)
    }
}
