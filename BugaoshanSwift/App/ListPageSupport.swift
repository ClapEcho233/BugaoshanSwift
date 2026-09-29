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

extension View {
    /// 代替 `.refreshable`：刷新控件留在列表内（顶部控件栏下方），不由导航栏托管。
    /// 挂在 List 上（样式修饰符之后）
    func listRefreshable(_ action: @escaping @Sendable () async -> Void) -> some View {
        refreshable(action: action)
            .background(NavigationBarScrollTrackingDetacher())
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

    /// 状态覆盖层的铺满底色：空 List（无行）在 iOS 27 不画分组底色。只挂在「确实在显示」
    /// 的分支上——对可空内容整体加会在无内容时渲染整页底色、盖住列表
    func stateOverlayBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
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

/// 页面状态覆盖层：失败 → 加载中 → 空态（有数据时不显示）
struct ListStateOverlay: View {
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

    /// 有数据时不渲染任何东西（否则下面的背景会整页盖住列表）
    private var isShowing: Bool {
        errorMessage != nil || isLoading || isEmpty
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
        } else if isLoading {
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
