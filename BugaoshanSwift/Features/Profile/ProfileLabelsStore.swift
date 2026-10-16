import Foundation
import Combine

/// 我的页个人信息标签状态（对应 user_info_provider.dart 的 labels 部分）。
///
/// - 仅驻内存（余额类数据不落盘），登出即清空
/// - generation 守卫：登出 / 新一轮刷新后到达的旧响应无声作废
/// - 按账号隔离：刷新时账号与缓存归属不同则先丢弃旧数据，
///   换号登录不会闪现上一个账号的余额
/// - 有数据时刷新失败保留旧数据（页面模式约定）
@MainActor
final class ProfileLabelsStore: ObservableObject {

    typealias ProfileLabel = WfwApiService.ProfileLabel

    /// nil = 尚无数据（未登录 / 未取数）；[] = 服务端无标签（卡片隐藏）
    @Published private(set) var labels: [ProfileLabel]?
    @Published private(set) var isLoading = false
    @Published private(set) var hasError = false
    /// 点单个数字发起的刷新只让这几项显示占位；空 = 整体刷新（全部占位）。
    /// 接口一次返回全部标签，其余项随同一请求静默更新
    @Published private(set) var focusedNames: Set<String> = []

    /// 当前 labels 所属账号（ScuAuth principal）
    private var owner: String?
    private var generation = 0

    /// 该标签是否正在刷新（数字显示占位）
    func isRefreshing(_ name: String) -> Bool {
        isLoading && (focusedNames.isEmpty || focusedNames.contains(name))
    }

    /// 只刷新某一项（点击数字）：已有请求在途时并入它、不重复发起
    func refresh(_ name: String, using api: WfwApiService, owner: String?) async {
        if isLoading {
            if !focusedNames.isEmpty { focusedNames.insert(name) }
            return
        }
        await refresh(using: api, owner: owner, focusing: [name])
    }

    func refresh(using api: WfwApiService, owner: String?) async {
        await refresh(using: api, owner: owner, focusing: [])
    }

    private func refresh(using api: WfwApiService, owner: String?, focusing names: Set<String>) async {
        generation += 1
        let current = generation
        if owner != self.owner {
            labels = nil
            self.owner = owner
        }
        isLoading = true
        hasError = false
        focusedNames = names

        let result = await fetchWithRetry(api, generation: current)
        guard current == generation else { return }
        isLoading = false
        focusedNames = []
        if let result {
            labels = result
        } else {
            hasError = true
        }
    }

    func clear() {
        generation += 1
        labels = nil
        owner = nil
        isLoading = false
        hasError = false
        focusedNames = []
    }

    /// 认证错误直接失败（withAuthRetry 内已重放过一次）；其余错误（限流、
    /// 网络瞬断、与子系统预热争用同一会话）1s 后重试一次（对应 Dart _doFetch）
    private func fetchWithRetry(_ api: WfwApiService, generation current: Int) async -> [ProfileLabel]? {
        do {
            return try await api.fetchProfileLabels()
        } catch let error as SCUError where error.isUnauthenticated {
            return nil
        } catch {
            try? await Task.sleep(for: .seconds(1))
            guard current == generation else { return nil }
            return try? await api.fetchProfileLabels()
        }
    }
}

extension WfwApiService.ProfileLabel {
    /// 已知三项走本地化，其余原样显示（对应 Dart localizeLabel）
    var displayName: String {
        switch name {
        case "图书借阅量": return String(localized: "图书借阅量")
        case "校园卡余额": return String(localized: "校园卡余额")
        case "网费余额": return String(localized: "网费余额")
        default: return name
        }
    }
}
