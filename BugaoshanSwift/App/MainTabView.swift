import SwiftUI

/// 要打开的页面：Dock id + 页面参数（深链 `bugaoshan://open/<Dock id>?type=`、主页卡片、dock 快捷入口）
struct AppRoute: Hashable {
    let dockId: String
    /// 电费页默认展示的类型（BalanceType），nil = 照明
    var balanceType: Int?
}

/// 主界面：dock 驱动的 TabView（iOS 26+ 自动液态玻璃 tab bar）。
/// 层级：NavigationStack 为父、TabView 为子——二级页 push 到外层栈，
/// 与 TabView 平级，转场时连同 tab bar 整体盖过去、返回时随根页面露出
/// （tab bar 与根页面同层）；若栈在 tab 内则 tab bar 会浮在所有二级页之上。
/// tab 根页面统一隐藏导航栏，标题/操作由页面内容承担（见 body 内注释）；
/// TabView 子视图的导航偏好不会传到外层共享导航栏，嵌套 NavigationStack
/// 也会被外层栈压平，因此根页面无法使用系统导航栏。
/// 也正因如此，成绩、电费等依赖导航栏（标题/工具栏/搜索）的功能页不能当 tab 根页面：
/// 它们在 dock 里是快捷入口——点按时不切 tab，而是把该页推入外层栈，
/// 与从校园页点进去完全一致（盖住 tab bar，返回回到原 tab）。
/// visibleDockIds 决定 tab 内容与顺序；少于 2 项时不显示 tab bar。
struct MainTabView: View {
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus

    /// 启动停在「我的 → 启动页」选的页面（默认主页；主页被移出 dock 时回落到第一个根页面，见 onAppear）
    @State private var selection: String = "home"
    /// 启动页只在首次出现时定一次：二级页返回时根内容会再次 onAppear，不能把用户切回启动页
    @State private var didPickLaunchTab = false
    /// 点按 dock 快捷入口（或深链）后推入的功能页
    @State private var shortcut: AppRoute?

    var body: some View {
        let visibleIds = visibleTabIds
        NavigationStack {
            TabView(selection: tabSelection) {
                ForEach(visibleIds, id: \.self) { id in
                    tabContent(for: id)
                        .tabItem {
                            let item = DockRegistry.item(id: id)
                            Label(LocalizedStringKey(item?.dockLabel ?? id), systemImage: item?.icon ?? "circle")
                        }
                        .tag(id)
                }
            }
            .navigationDestination(item: $shortcut) { route in
                // 以路由为身份：已推入电费页时再从深链换类型打开，页面按新参数重建
                CampusPage.destination(for: route)
                    .id(route)
            }
            .onAppear {
                if !didPickLaunchTab {
                    didPickLaunchTab = true
                    selection = DockRegistry.launchTab(in: visibleIds, preference: config.launchTab,
                                                       lastTab: config.lastRootTab)
                } else if !visibleIds.contains(selection) || !DockRegistry.rootTabIds.contains(selection) {
                    selection = DockRegistry.initialTab(in: visibleIds)
                }
                if let pending = environment.pendingRoute {
                    open(pending, visibleIds: visibleIds)
                }
            }
            // 记下停留的根页面，供启动页「上次停留的页面」用（非 @Published，不触发重绘）
            .onChange(of: selection) { _, id in
                config.lastRootTab = id
            }
            // Dock 设置里移除了当前 tab：回落到默认 tab
            .onChange(of: visibleIds) { _, ids in
                if !ids.contains(selection) {
                    selection = DockRegistry.initialTab(in: ids)
                }
            }
            // 跨 tab 跳转（守护推送深链、主页「去导入」）：切到指定 tab（消费后清空，避免返回时重复跳转）
            .onChange(of: environment.pendingRoute) { _, pending in
                guard let pending else { return }
                open(pending, visibleIds: visibleIds)
            }
            // 根级保留一条透明、空的导航栏（同「设置」App）：推入/返回两侧都有导航栏，
            // 返回键原地出现/消失、标题随页面移动；若根级隐藏导航栏，系统会把整条栏从隐藏滑入，
            // 与页面脱钩。标题仍由页面内容承担（不用导航栏大标题：单栈架构下共享导航栏的
            // 大标题滚动跟踪在 tab 间切换不重绑），这条栏占的高度在根页面抵消掉，版面不变
            // 显式 visible：没有标题和按钮时 SwiftUI 会自动把导航栏隐藏掉
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .rootNavigationBarTakesNoSpace()
        }
    }

    /// 选中快捷入口时不切 tab（它没有根页面），改为推入对应功能页
    private var tabSelection: Binding<String> {
        Binding {
            selection
        } set: { id in
            if DockRegistry.rootTabIds.contains(id) {
                selection = id
            } else {
                shortcut = AppRoute(dockId: id)
            }
        }
    }

    /// 消费跨 tab 跳转：目标是可见的根页面就切过去（收起已推入的快捷入口页）；
    /// 被移出 dock 的根页面忽略；功能页（小组件深链）推入外层栈
    private func open(_ route: AppRoute, visibleIds: [String]) {
        environment.pendingRoute = nil
        let id = route.dockId
        if DockRegistry.rootTabIds.contains(id) {
            guard visibleIds.contains(id) else { return }
            selection = id
            shortcut = nil
        } else if DockRegistry.item(id: id) != nil {
            shortcut = route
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
            // 快捷入口不会被选中（见 tabSelection），无需根页面
            Color.clear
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
