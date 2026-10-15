import SwiftUI
import UIKit

// MARK: - 右滑返回根页面时导航栏锚定退出页
//
// tab 根页面隐藏导航栏、二级页显示（见 MainTabView），二级页右滑返回根页面时导航栏要在转场中
// 由显示变为隐藏。SwiftUI 在交互式转场开始后才切换导航栏隐藏，iOS 27.0 下导航栏随退出页整体
// 滑走；iOS 27.1（真机 24B5089g 实测）里返回键/标题会脱离退出页跳到别处。二级页之间返回
// （两侧都显示导航栏）不受影响，点返回键的非交互返回也不受影响。
// 规避：交互式返回到根页面一开始（导航栏还在静止位置），把导航栏截图贴到退出页上随页面滑动，
// 真导航栏在转场期间用空遮罩藏起；转场结束（完成或取消）撤掉截图、恢复导航栏

extension View {
    /// 挂在导航栈根视图上（MainTabView 的 TabView）
    func anchorsNavigationBarOnInteractivePop() -> some View {
        background(InteractivePopBarAnchor())
    }
}

private struct InteractivePopBarAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private weak var observedNavigationController: UINavigationController?
        /// 当前转场贴在退出页上的导航栏截图（转场结束移除后自动置空）
        private weak var anchoredSnapshot: UIView?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil {
                stopObserving()
            } else {
                observePopGestures()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            observePopGestures()
        }

        /// 边缘右滑与页面内容右滑（iOS 26+）两个返回手势都旁听：只加 target，不动系统的 delegate
        private func observePopGestures() {
            guard let navigationController, navigationController !== observedNavigationController else { return }
            stopObserving()
            observedNavigationController = navigationController
            for gesture in popGestures(of: navigationController) {
                gesture.addTarget(self, action: #selector(popGestureChanged(_:)))
            }
        }

        /// 手势不持有 target，离开界面时摘掉，避免导航控制器比本控制器活得久时回调野指针
        private func stopObserving() {
            guard let navigationController = observedNavigationController else { return }
            for gesture in popGestures(of: navigationController) {
                gesture.removeTarget(self, action: #selector(popGestureChanged(_:)))
            }
            observedNavigationController = nil
        }

        private func popGestures(of navigationController: UINavigationController) -> [UIGestureRecognizer] {
            [navigationController.interactivePopGestureRecognizer,
             navigationController.interactiveContentPopGestureRecognizer].compactMap { $0 }
        }

        /// 系统的 target 先于本 target 响应：began 时交互式转场已开始，但导航栏尚未切到隐藏、
        /// 仍在静止位置（之后的 changed 里它才开始随转场移动），只在这一刻截图
        @objc private func popGestureChanged(_ gesture: UIGestureRecognizer) {
            guard gesture.state == .began, anchoredSnapshot == nil,
                  let navigationController = observedNavigationController,
                  let coordinator = navigationController.transitionCoordinator, coordinator.isInteractive,
                  coordinator.viewController(forKey: .to) === navigationController.viewControllers.first,
                  let fromView = coordinator.viewController(forKey: .from)?.view
            else { return }

            let bar = navigationController.navigationBar
            guard !bar.isHidden, let snapshot = bar.snapshotView(afterScreenUpdates: false) else { return }
            // 在退出页自身坐标系里定位（导航栏静止时下缘即页面顶部安全区），与转场进度无关
            snapshot.frame = CGRect(x: 0, y: fromView.safeAreaInsets.top - bar.bounds.height,
                                    width: bar.bounds.width, height: bar.bounds.height)
            fromView.addSubview(snapshot)
            anchoredSnapshot = snapshot

            // 系统转场会改导航栏的 frame/hidden，遮罩不受影响：空遮罩 = 整条导航栏不绘制
            let mask = CALayer()
            bar.layer.mask = mask
            let restore = {
                snapshot.removeFromSuperview()
                if bar.layer.mask === mask { bar.layer.mask = nil }
            }
            if !coordinator.animate(alongsideTransition: nil, completion: { _ in restore() }) {
                restore()
            }
        }
    }
}
