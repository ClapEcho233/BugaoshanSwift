import SwiftUI
import UIKit

// MARK: - 根页面保留导航栏（透明、空），但不占根页面的版面
//
// 与「设置」App 一致：tab 根页面与二级页都显示导航栏，推入/返回时导航栏本身不动，系统只做栏内元素
// 的转场——返回键在左上角原地出现/消失，标题随页面一起移动。
// 原先根页面隐藏导航栏，推入时系统把整条栏「从隐藏滑入」、返回时「滑出到隐藏」，走的是导航栏自己的
// 动画节奏：iOS 27.1 真机上返回键起步时比页面超前 11–27pt，交互式右滑返回时还会跳到别处
//（2026-10-24 用户真机录屏逐帧实测；模拟器上同样脱钩）。
// 根页面的标题由页面内容承担（TabView 子视图的导航偏好传不到外层导航栏），所以这条栏没有标题和按钮；
// 它占的高度用负的 additionalSafeAreaInsets 抵消，根页面安全区仍只到状态栏下缘，版面与隐藏导航栏时一致

extension View {
    /// 挂在导航栈根视图上（MainTabView 的 TabView）
    func rootNavigationBarTakesNoSpace() -> some View {
        background(RootNavigationBarInset())
    }
}

private struct RootNavigationBarInset: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.apply()
    }

    final class Controller: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        /// 根页面控制器（导航栈第一个）的顶部安全区减去导航栏高度。导航栏高度随动态字体、横竖屏变化，
        /// 每次布局时对一遍
        func apply() {
            guard let navigationController, let root = navigationController.viewControllers.first else { return }
            let bar = navigationController.navigationBar
            let inset = bar.isHidden ? 0 : -bar.frame.height
            if root.additionalSafeAreaInsets.top != inset {
                root.additionalSafeAreaInsets.top = inset
            }
        }
    }
}
