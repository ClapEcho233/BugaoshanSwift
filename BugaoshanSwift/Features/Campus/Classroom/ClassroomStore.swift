import Foundation
import Combine
import SwiftUI

// MARK: - 教室查询状态容器（对应 lib/providers/classroom_provider.dart）

/// 查询结果按 (校区, 楼栋, 日期) 缓存；超过上限按插入序淘汰最旧（保留当前查询），
/// 避免长会话内缓存无界增长。single-flight：同 key 在途请求直接复用。
@MainActor
final class ClassroomStore: ObservableObject {

    static let maxCachedQueries = 30

    // MARK: 索引（校区 + 教学楼）

    @Published private(set) var campuses: [ClassroomCampus] = []
    @Published private(set) var buildings: [ClassroomBuilding] = []
    @Published private(set) var indexLoading = false
    @Published private(set) var indexError: String?
    @Published private(set) var indexNeedsLogin = false

    private var indexLoaded = false
    private var indexGeneration = 0

    // MARK: 当前查询（页面直接观察的三项镜像；数据本体在缓存里）

    @Published private(set) var queryResult: ClassroomQueryResult?
    @Published private(set) var queryLoading = false
    @Published private(set) var queryError: String?
    @Published private(set) var queryNeedsLogin = false
    private(set) var currentKey: QueryKey?
    /// queryResult 所属的查询：换楼/换日期且未命中缓存时清掉旧结果，免得新楼名下先显示上一栋楼的教室
    private var resultKey: QueryKey?

    // MARK: 依赖与缓存

    private var api: ZhjwApiService?
    /// 认证类错误时统一认证是否已不可用（AppEnvironment.isSignedOut）：只有这时才显示「未登录」，
    /// 教务 SSO 被拒而统一认证仍可用时按加载失败显示、可重试
    private var isSignedOut: (@MainActor (Error) async -> Bool)?
    private var cache: [QueryKey: QueryEntry] = [:]

    struct QueryKey: Hashable, Sendable {
        let campusNumber: String
        let buildingNumber: String
        let searchDate: String
    }

    /// 缓存条目（class 以便在途 Task 与结果共存于值语义字典中）
    private final class QueryEntry {
        var result: ClassroomQueryResult?
        var task: Task<Void, Never>?
    }

    /// 绑定 zhjw 认证（页面 task 阶段调用一次；重复调用无副作用）
    func attach(auth: SsoRelayAuth, isSignedOut: @escaping @MainActor (Error) async -> Bool) {
        if api == nil {
            api = ZhjwApiService(auth: auth)
            self.isSignedOut = isSignedOut
        }
    }

    private func needsLogin(after error: Error) async -> Bool {
        guard let isSignedOut else { return Self.describe(error).needsLogin }
        return await isSignedOut(error)
    }

    // MARK: - 索引加载

    func ensureIndexLoaded(forceRefresh: Bool = false) async {
        guard api != nil else { return }
        if indexLoading { return }
        if !forceRefresh && indexLoaded { return }

        let generation = indexGeneration + 1
        indexGeneration = generation
        indexLoading = true
        indexError = nil
        indexNeedsLogin = false
        do {
            let index = try await api!.fetchClassroomIndex()
            guard generation == indexGeneration else { return }
            campuses = index.campuses
            buildings = index.buildings
            indexLoaded = true
            indexLoading = false
        } catch {
            let signedOut = await needsLogin(after: error)
            guard generation == indexGeneration else { return }
            indexLoading = false
            indexNeedsLogin = signedOut
            indexError = Self.describe(error).message
        }
    }

    // MARK: - 占用查询

    /// 查询指定楼栋在指定日期的教室占用；命中缓存立即返回，否则发起请求。
    /// 刷新失败但缓存已有结果时保留旧数据（仅置 error 供页面提示）。
    func query(
        campus: ClassroomCampus,
        building: ClassroomBuilding,
        date: Date,
        forceRefresh: Bool = false
    ) {
        guard api != nil else { return }
        let searchDate = ScheduleConfig.formatDate(date)
        let key = QueryKey(
            campusNumber: campus.campusNumber,
            buildingNumber: building.teachingBuildingNumber,
            searchDate: searchDate
        )
        currentKey = key

        // 缓存命中
        if !forceRefresh, let entry = cache[key], let result = entry.result {
            queryResult = result
            resultKey = key
            queryError = nil
            queryNeedsLogin = false
            queryLoading = false
            return
        }
        // 同一查询的刷新保留旧结果（失败时仍展示）；别的查询的结果不能留在页面上
        if resultKey != key {
            queryResult = nil
            resultKey = nil
        }
        // single-flight：复用在途请求，等其完成后镜像更新
        if !forceRefresh, let entry = cache[key], entry.task != nil {
            queryLoading = true
            queryError = nil
            queryNeedsLogin = false
            return
        }

        let entry = cache[key] ?? QueryEntry()
        cache[key] = entry
        queryLoading = true
        queryError = nil
        queryNeedsLogin = false
        entry.task = Task { [weak self] in
            await self?.runQuery(key: key, building: building, searchDate: searchDate)
        }
        evictOldEntries(keeping: key)
    }

    /// 下拉刷新：强制重新查询并等待请求结束，刷新指示器随请求收回
    /// （`query` 立即返回，直接用于 refreshable 会让指示器一闪即逝、数据在收回后才落地）
    func refresh(campus: ClassroomCampus, building: ClassroomBuilding, date: Date) async {
        query(campus: campus, building: building, date: date, forceRefresh: true)
        guard let key = currentKey else { return }
        await cache[key]?.task?.value
    }

    private func runQuery(key: QueryKey, building: ClassroomBuilding, searchDate: String) async {
        guard let api else { return }
        do {
            let result = try await api.fetchClassroomAvailability(
                campusNumber: key.campusNumber,
                buildingNumber: key.buildingNumber,
                searchDate: searchDate
            )
            if let entry = cache[key] {
                entry.result = result
                entry.task = nil
            }
            if currentKey == key {
                queryResult = result
                resultKey = key
                queryLoading = false
                queryError = nil
                queryNeedsLogin = false
            }
        } catch {
            if let entry = cache[key] {
                entry.task = nil
            }
            let signedOut = await needsLogin(after: error)
            guard currentKey == key else { return }
            queryLoading = false
            queryNeedsLogin = signedOut
            queryError = Self.describe(error).message   // 保留 queryResult（有缓存时刷新失败保留旧数据）
        }
    }

    /// 按插入序淘汰最旧的查询缓存，但保留当前查询，避免页面回退时丢数据
    private func evictOldEntries(keeping current: QueryKey) {
        guard cache.count > Self.maxCachedQueries else { return }
        let evictable = cache.keys.filter { $0 != current }
        for key in evictable.prefix(cache.count - Self.maxCachedQueries) {
            cache[key] = nil
        }
    }

    // MARK: - 错误归类

    private static func describe(_ error: Error) -> (message: String, needsLogin: Bool) {
        if let error = error as? SCUError {
            if error.isUnauthenticated { return (String(localized: "登录已过期，请重新登录"), true) }
            if case .rateLimited = error { return (String(localized: "请勿频繁刷新，请稍后再试"), false) }
            return (error.errorDescription ?? String(localized: "加载失败"), false)
        }
        return (error.localizedDescription, false)
    }
}
