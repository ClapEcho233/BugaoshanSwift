import Combine
import Foundation

/// 校园跑（创高守护）页面状态：服务端状态、场地/路线与任务操作。
/// 页面持有（各子页、编辑表单共享同一实例）；服务端是唯一事实来源——配置由编辑表单各自持有
/// 草稿、点「保存」才整体写回，本地只额外保存未决的启动幂等键
@MainActor
final class ChingaoModel: ObservableObject {

    /// 状态加载阶段：服务器旧镜像没有 /v1/chingao 时为 unsupported
    enum Availability: Equatable {
        case loading, ready, unsupported, failed(String)
    }

    @Published private(set) var availability = Availability.loading
    @Published private(set) var status: ChingaoStatus?
    /// 有缓存状态时刷新失败只提示，不清掉旧数据
    @Published private(set) var refreshError: String?
    @Published private(set) var refreshing = false

    @Published private(set) var fields: [ChingaoField] = []
    @Published private(set) var fieldsError: String?
    @Published private(set) var fieldsLoading = false

    @Published private(set) var routes: [ChingaoRoute] = []
    @Published private(set) var routesLoaded = false
    @Published private(set) var routesError: String?

    /// 已经验证过的账号资料（只在本次会话内展示姓名）
    @Published private(set) var verifiedUser: ChingaoUserInfo?

    private let provider: () async -> (any ChingaoService)?
    private let defaults: UserDefaults

    /// Debug 模拟服务（不连守护服务器，页面跳过「未连接」门）
    let isMock: Bool

    init(provider: @escaping () async -> (any ChingaoService)?, defaults: UserDefaults = .standard, isMock: Bool = false) {
        self.provider = provider
        self.defaults = defaults
        self.isMock = isMock
    }

    /// 正式环境：经守护管理器取带连接凭证的客户端；Debug 启动参数 -ChingaoMock 换成内存模拟服务
    static func live(guardian: GuardianManager) -> ChingaoModel {
        #if DEBUG
        if let mock = ChingaoMockService.fromLaunchArguments() {
            return ChingaoModel(provider: { mock }, defaults: UserDefaults(suiteName: "chingao-mock") ?? .standard, isMock: true)
        }
        #endif
        return ChingaoModel(provider: { [weak guardian] in await guardian?.chingaoClient })
    }

    nonisolated static let emptyDraft = ChingaoConfig(routeID: "", fieldID: 0, options: .suggested, schedule: .off)

    // MARK: - 状态

    private func requireService() async throws -> any ChingaoService {
        guard let service = await provider() else { throw GuardianClient.GuardianError.notConfigured }
        return service
    }

    func refresh() async {
        refreshing = true
        defer { refreshing = false }
        do {
            let latest = try await requireService().chingaoStatus()
            status = latest
            availability = .ready
            refreshError = nil
        } catch GuardianClient.GuardianError.unsupported {
            availability = .unsupported
        } catch {
            if status == nil {
                availability = .failed(error.localizedDescription)
            } else {
                refreshError = error.localizedDescription
            }
        }
    }

    /// 首次进入/下拉：状态 + 路线；有账号时再拉场地（场地要服务端登录创高）
    func load() async {
        await refresh()
        guard availability == .ready else { return }
        async let routes: Void = loadRoutes()
        async let fields: Void = status?.credentialsSet == true ? loadFields() : ()
        _ = await (routes, fields)
    }

    /// 服务端配置 → 可编辑草稿（尚无配置时参数给默认值）
    nonisolated static func draft(from config: ChingaoConfig) -> ChingaoConfig {
        var draft = config
        if draft.options.speedKmh <= 0 || draft.options.cadence <= 0 || draft.options.durationSeconds < 2 {
            draft.options = .suggested
        }
        return draft
    }

    var isConfigured: Bool { status?.config.isConfigured ?? false }

    func field(id: Int) -> ChingaoField? { fields.first { $0.id == id } }
    func route(id: String) -> ChingaoRoute? { routes.first { $0.id == id } }

    /// 跑步配置摘要「约 3.04 公里 · 场地」：场地未加载时先显示距离驱动模式，场地名缺失时退回路线名
    func planSummary(_ config: ChingaoConfig) -> String {
        let target: String
        if let field = field(id: config.fieldID) {
            let km = ChingaoFormat.number(ChingaoEstimate.distanceMeters(options: config.options, field: field, conservative: false) / 1000, digits: 2...2)
            target = String(localized: "约 \(km) 公里")
        } else {
            target = String(localized: "按距离结束")
        }
        let place = field(id: config.fieldID)?.name ?? route(id: config.routeID)?.name
        return [target, place].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - 场地与路线

    func loadFields() async {
        fieldsLoading = true
        defer { fieldsLoading = false }
        do {
            fields = try await requireService().chingaoFields().filter(\.isRunning)
            fieldsError = nil
        } catch {
            fieldsError = error.localizedDescription
        }
    }

    func loadRoutes() async {
        do {
            routes = try await requireService().chingaoRoutes()
            routesError = nil
        } catch {
            routesError = error.localizedDescription
        }
        routesLoaded = true
    }

    func uploadRoute(name: String, coordinateSystem: String, fileName: String, data: Data) async throws -> ChingaoRoute {
        let route = try await requireService().uploadChingaoRoute(
            name: name, coordinateSystem: coordinateSystem, fileName: fileName, data: data)
        routes.removeAll { $0.id == route.id }
        routes.insert(route, at: 0)
        return route
    }

    func deleteRoute(_ route: ChingaoRoute) async throws {
        try await requireService().deleteChingaoRoute(id: route.id)
        routes.removeAll { $0.id == route.id }
    }

    // MARK: - 账号与配置

    func uploadCredentials(username: String, password: String) async throws {
        verifiedUser = try await requireService().putChingaoCredentials(username: username, password: password)
        await refresh()
        if fields.isEmpty { await loadFields() }
    }

    /// 整体替换服务端配置（编辑表单点「保存」）
    func save(_ config: ChingaoConfig) async throws {
        try await requireService().putChingaoConfig(config.normalizedForUpload())
        await refresh()
    }

    func clearAll() async throws {
        try await requireService().clearChingao()
        verifiedUser = nil
        routes = []
        fields = []
        pendingStartKey = nil
        await refresh()
    }

    // MARK: - 任务

    /// 未决的启动幂等键：请求发出后没拿到响应（超时/断网）时保留，重试沿用同一键，
    /// 服务端对同键返回原任务、不会再申请运动 ID；拿到任何明确响应后清除
    private(set) var pendingStartKey: String? {
        get { defaults.string(forKey: "chingao_pending_start_key") }
        set { defaults.set(newValue, forKey: "chingao_pending_start_key") }
    }

    func startRun() async throws -> ChingaoRun {
        let key = pendingStartKey ?? "app-\(UUID().uuidString.lowercased())"
        pendingStartKey = key
        do {
            let run = try await requireService().startChingaoRun(idempotencyKey: key)
            pendingStartKey = nil
            await refresh()
            return run
        } catch let error as GuardianClient.GuardianError {
            if case .transport = error {} else { pendingStartKey = nil }
            throw error
        } catch {
            pendingStartKey = nil
            throw error
        }
    }

    func cancel(_ run: ChingaoRun) async throws -> ChingaoRun {
        let updated = try await requireService().cancelChingaoRun(id: run.id)
        await refresh()
        return updated
    }

    func reconcile(_ run: ChingaoRun) async throws -> ChingaoRun {
        let updated = try await requireService().reconcileChingaoRun(id: run.id)
        await refresh()
        return updated
    }

    func runs(limit: Int = 50) async throws -> [ChingaoRun] {
        try await requireService().chingaoRuns(limit: limit)
    }

    func run(id: String) async throws -> ChingaoRun {
        try await requireService().chingaoRun(id: id)
    }

    func records() async throws -> (records: [ChingaoRecord], stats: [ChingaoTermStat]) {
        let service = try await requireService()
        async let records = service.chingaoRecords()
        async let stats = service.chingaoTermTotal()
        return try await (ChingaoRecord.newestFirst(records), stats)
    }

    /// 活动任务期间轮询状态：跑步中按结束时刻等待（最长 30 秒一查），其余阶段 3 秒一查；
    /// 任务结束（不再有活动任务）即返回。页面以活动任务 id+状态为 task id 调用
    func pollWhileActive() async {
        while !Task.isCancelled, let active = status?.activeRun {
            let delay: Double
            if active.state == .running, let end = active.endDate {
                delay = min(30, max(3, end.timeIntervalSinceNow + 2))
            } else {
                delay = 3
            }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }
}
