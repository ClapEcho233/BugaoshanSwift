import SwiftUI
import UIKit

// MARK: - 列表页通用组件（下拉刷新 / 顶部控件栏 / 状态覆盖层）
//
// iOS 27 下，列表若登记为导航栏的内容滚动视图（SwiftUI 默认如此），系统刷新控件由导航栏
// 托管：转圈画在导航栏正下方，下拉时导航栏整体变高。页面有顶部 safeAreaBar（分段控件/
// 搜索框/筛选条）时，转圈就压在控件上、控件随下拉被整体推下；刷新期间列表内容变化时，
// 收回后顶部 inset 还会被多减、列表永久上移（2026-09-28 调试实测：此时 prefersLargeTitles
// 关掉也照样由导航栏托管）。`listRefreshable` 解除导航栏对列表的跟踪，刷新控件改由列表
// 自己托管，出现在 safeAreaBar 下方；控件栏仍用原生 safeAreaBar，保留系统滚动边缘毛玻璃
//
// 系统 `.refreshable` 的任务会被页面重绘取消：刷新一开始改了状态（isLoading、读库回写、
// 占位条……），SwiftUI 就取消在途的刷新任务（2026-10-22 实测：主页下拉 60ms 即被取消）。
// 网络请求随之以「已取消」失败，刷新控件提前收起——内容弹回原位时转圈还没消失、叠在内容上，
// 数据也没真正刷新（「我的」页常驻「刷新失败，展示的是缓存数据」即由此而来）。所以页面一律
// 用 `pageRefreshable` / `listRefreshable`，不直接用 `.refreshable`

extension EnvironmentValues {
    /// 下拉刷新进行中（`pageRefreshable` / `listRefreshable` 注入）：刷新控件已在转，
    /// 整页加载态、数字占位条都不再出现，旧内容保留到新数据回来
    @Entry var isPullRefreshing = false
}

extension View {
    /// 代替 `.refreshable`：刷新动作放进独立 Task 并等它跑完，页面重绘取消不了它，
    /// 刷新控件一直转到数据真正回来。状态覆盖层要挂在它之前（内侧）才读得到 `isPullRefreshing`
    func pageRefreshable(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(PageRefreshModifier(action: action))
    }

    /// 列表页的 `pageRefreshable`：刷新控件留在列表内（顶部控件栏下方），不由导航栏托管。
    /// 挂在 List 上（样式修饰符与状态覆盖层之后）
    func listRefreshable(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        pageRefreshable(action)
            .background(NavigationBarScrollTrackingDetacher())
    }

    /// 刷新中的数字占位条（代替 `.redacted(reason: .placeholder)`）：下拉刷新期间不占位，
    /// 只在点数字单独刷新、首次加载时显示
    func refreshPlaceholder(_ isRefreshing: Bool) -> some View {
        modifier(RefreshPlaceholderModifier(isRefreshing: isRefreshing))
    }

    /// 列表顶部的控件栏（分段控件/搜索框/筛选条）：原生 safeAreaBar，不随列表滚动，内容滚入
    /// 其下时呈系统毛玻璃。所在列表的下拉刷新须用 `listRefreshable`，否则转圈会压在控件上
    func pinnedTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        safeAreaBar(edge: .top) {
            bar()
                .scenePadding(.horizontal)
                .padding(.bottom, 8)
        }
    }

    /// 状态覆盖层的铺满底色：空 List（无行）在 iOS 27 画的是白底而非分组灰底（在列表背后垫底色
    /// 透不出来，实测过），不垫的话推入时整页白、数据回来才变灰，加载快时就是一次白闪。
    /// 只挂在「确实在显示」的分支上——对可空内容整体加会在无内容时渲染整页底色、盖住列表
    func stateOverlayBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
    }
}

/// 把高度向上取整到整点。列表行高度带小数时，该行与上一行之间会漏出 1px 页面底色
///（亚像素取整，看着像一条残留的通栏分隔线；与动画、编辑态、行身份无关，均实测排除）。
/// Dock 设置页增删行后、二课详情页多行折行的信息行下都出现过，行内容高度落在整点后消失
struct IntegralHeightLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    func integralHeight() -> some View {
        IntegralHeightLayout { self }
    }
}

private struct PageRefreshModifier: ViewModifier {
    let action: @MainActor @Sendable () async -> Void
    @State private var isRefreshing = false

    func body(content: Content) -> some View {
        content
            .environment(\.isPullRefreshing, isRefreshing)
            .refreshable {
                // 外层任务被取消时 `value` 仍等内层跑完（取消不会传给非结构化 Task）
                await Task { @MainActor in
                    isRefreshing = true
                    await action()
                    isRefreshing = false
                }.value
            }
    }
}

private struct RefreshPlaceholderModifier: ViewModifier {
    let isRefreshing: Bool
    @Environment(\.isPullRefreshing) private var isPullRefreshing

    func body(content: Content) -> some View {
        content.redacted(reason: isRefreshing && !isPullRefreshing ? .placeholder : [])
    }
}

/// 读下拉刷新状态：页面自绘的状态覆盖层用它包一层（页面 body 里直接读环境拿到的是外层的值）
struct PullRefreshReader<Content: View>: View {
    @Environment(\.isPullRefreshing) private var isPullRefreshing
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(isPullRefreshing)
    }
}

/// 把所在页面登记给导航栏的内容滚动视图换成一个不在界面上的占位滚动视图，使导航栏不再
/// 跟踪列表（不托管其刷新控件）。系统滚动边缘毛玻璃由列表自身按安全区绘制，不受影响。
/// SwiftUI 可能在页面出现/重建列表时重新登记，故在各时机反复检查
private struct NavigationBarScrollTrackingDetacher: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.detach()
    }

    final class Controller: UIViewController {
        /// 全局共用一个占位视图：同页多个列表（如二课各 tab）不会互相覆盖
        private static let placeholder = UIScrollView()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            detach()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            detach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            detach()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            detach()
        }

        /// 沿父控制器链替换登记的内容滚动视图，到导航栈中的页面控制器为止（不影响栈外的
        /// 根视图）。登记时机可能晚于本次调用，下一轮主循环再查一次
        func detach() {
            replaceTrackedScrollView()
            DispatchQueue.main.async { [weak self] in self?.replaceTrackedScrollView() }
        }

        private func replaceTrackedScrollView() {
            let placeholder = Self.placeholder
            var candidate = parent
            while let controller = candidate {
                if let tracked = controller.contentScrollView(for: .top), tracked !== placeholder {
                    controller.setContentScrollView(placeholder, for: .top)
                }
                if controller.parent is UINavigationController { return }
                candidate = controller.parent
            }
        }
    }
}

/// 页面状态覆盖层：失败 → 加载中 → 空态（有数据时不显示）。挂在 `listRefreshable` 之前：
/// 下拉刷新期间不显示加载态（刷新控件已在转，否则两个转圈叠在一起）
struct ListStateOverlay: View {
    @Environment(\.isPullRefreshing) private var isPullRefreshing
    var isLoading: Bool
    var errorMessage: String?
    var isEmpty = false
    var loadingTitle: LocalizedStringKey = "加载中…"
    var emptyTitle: LocalizedStringKey = "暂无数据"
    var emptyIcon = "tray"
    var emptyDescription: LocalizedStringKey? = nil
    var searchText = ""
    /// 列表本身为空时需不透明底色（空 List 不画分组底色）；列表有固定行时传 false
    var opaque = true
    let retry: () -> Void

    private var showsLoading: Bool { isLoading && !isPullRefreshing }

    /// 有数据时不渲染任何东西（否则下面的背景会整页盖住列表）
    private var isShowing: Bool {
        errorMessage != nil || showsLoading || isEmpty
    }

    var body: some View {
        // 空 List 不绘制分组底色：状态视图自带同色背景，与有数据时观感一致。
        // 背景只能挂在「确实在显示」的分支上：对可空内容直接加 frame/background
        // 会渲染出整页底色，把列表盖住
        if isShowing {
            if opaque {
                content.stateOverlayBackground()
            } else {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("重试", action: retry)
                    .buttonStyle(.borderedProminent)
            }
        } else if showsLoading {
            ProgressView(loadingTitle)
        } else if isEmpty {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: emptyIcon)
                } description: {
                    if let emptyDescription { Text(emptyDescription) }
                }
            }
        }
    }
}

// MARK: - 本地快照的「更新于」说明

/// 列表末尾的一行「更新于 …」：页面先显示本地快照（`PageSnapshotCache`）时，让人知道数据是什么时候的。
/// 放在列表最后一个分区之后；没有快照时刻时不占位
struct SnapshotTimeSection: View {
    let fetchedAt: Date?
    /// 进页面后没能刷新（未登录、离线、自动登录没成功）：注明显示的是上次的数据
    var isOutdated = false

    var body: some View {
        if let fetchedAt {
            Section {
            } footer: {
                let time = Self.timeText(fetchedAt)
                (isOutdated
                    ? Text("更新于 \(time) · 未能刷新，显示的是上次的数据")
                    : Text("更新于 \(time)"))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    /// 今天只写时刻「10:32」，其他日子带日期「11月8日 10:32」（北京时间）
    static func timeText(_ date: Date, now: Date = Date()) -> String {
        let time = BeijingTime.format(date, pattern: "HH:mm")
        if BeijingTime.isSameDay(date, now) { return time }
        let day = date.formatted(Date.FormatStyle.dateTime.month().day().beijingTime)
        return "\(day) \(time)"
    }
}
