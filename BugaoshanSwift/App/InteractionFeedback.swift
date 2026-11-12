import SwiftUI
import UIKit

/// 触感反馈的统一口径（2026-11-11 加；此前全 App 没有任何触感反馈）。只有两类，
/// 各页面不要自己挑强度，也不要再加第三类：
///
/// - 在并列选项之间切换（课表翻周、分段控件、电费两张余额卡、Dock 增删）
///   → `.selectionFeedback(trigger:)`
/// - 一次提交有了结果（报名、签到、报修、保存配置、点数字单独刷新）
///   → `Haptics.success()` / `Haptics.failure()`
///
/// 下拉刷新不加（系统刷新控件自带），纯跳转的点按也不加。系统设置里关了触感时这些调用自动无效
enum Haptics {

    static func success() {
        notify(.success)
    }

    static func failure() {
        notify(.error)
    }

    /// 按结果给成功或失败的反馈
    static func outcome(_ succeeded: Bool) {
        notify(succeeded ? .success : .error)
    }

    /// 可以从任意隔离域调用（服务层回调、非主线程的 store）
    private static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        Task { @MainActor in
            UINotificationFeedbackGenerator().notificationOccurred(type)
        }
    }
}

extension View {

    /// 选中项变化时的一下轻触感。只在值确实变了时触发，页面出现时不触发
    func selectionFeedback<T: Equatable>(trigger: T) -> some View {
        sensoryFeedback(.selection, trigger: trigger)
    }

    /// 数字变化时逐位滚动过渡（余额、倒计时），不再直接跳变。`value` 传决定显示内容的那个值；
    /// 倒计时这类只会变小的数传 `countsDown: true`。系统开了「减弱动态效果」时不滚动
    func numericChange<V: Equatable>(_ value: V, countsDown: Bool = false) -> some View {
        modifier(NumericChangeModifier(value: value, countsDown: countsDown))
    }
}

private struct NumericChangeModifier<V: Equatable>: ViewModifier {
    let value: V
    let countsDown: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: countsDown))
            .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: value)
    }
}
