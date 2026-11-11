import Foundation
import Combine

/// UI 状态桥：认证栈（actor）→ SwiftUI（MainActor ObservableObject）
@MainActor
final class AuthBus: ObservableObject {
    @Published var scuState: AuthState = .unknown
    /// 统一认证会话恢复中（冷启动读回 token 后续期或自动登录、网络失败后按需重试，见
    /// AppEnvironment.resumeScuSession）：页面显示「正在登录…」而不是「未登录」。
    /// 初值 true：启动序列跑完之前同样不该显示「未登录」
    @Published var isRestoringSession = true
    @Published var username: String?
    @Published var realname: String?
    /// 各子系统 moduleId → ready
    @Published var subsystemReady: [String: Bool] = [:]
    /// 会话过期提示触发器（根视图 onChange 消费；视图侧 5s 冷却）
    @Published var sessionExpiredTrigger: Int = 0
    /// 自动登录连续 3 次失败触发器（根视图弹警告引导重新登录）
    @Published var autoLoginFailedTrigger: Int = 0

    nonisolated init() {}
}
