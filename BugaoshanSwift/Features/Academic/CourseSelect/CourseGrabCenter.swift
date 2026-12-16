import Combine
import SwiftUI
import Foundation

/// 抢课队列：抢课只在守护服务器上跑（CourseGrabRemote，App 关掉、锁屏也照常），这里是队列的编辑方与进度的显示方。
///
/// - 2026-12-16 用户拍板去掉「本机抢课」：iOS 不许后台常驻，只能前台亮屏抢，没有实际用处
/// - App 级单例（`AppEnvironment.courseGrab`）
/// - 队列、间隔、本机记的手动选退课日志存进页面快照（带所属账号）：打开页面先显示上次的，再与服务器同步；登出与换账号清空
/// - **服务器是队列的准**：每次拿到服务器状态都整体接过它的队列与间隔；本机改了还没传上去（`pendingPush`，
///   如改动时服务器连不上）就先上传。第一次拿到服务器状态之前不上传：那时还不知道服务器在不在抢，
///   贸然上传会把服务器上正在跑的抢课停掉
/// - 选课页打开时每 3 秒拉一次服务器状态与日志
@MainActor
final class CourseGrabCenter: ObservableObject {

    enum Phase: Equatable {
        case idle
        case running
        /// 选课未开放（教务原话），服务器低频检查
        case waitingForOpen(String)
        /// 限流 / 网络错误后退避中（原因、这次等几秒）
        case backingOff(String, seconds: Double)
    }

    struct Snapshot: Codable, Sendable {
        var targets: [GrabTarget]
        var log: [GrabLogEntry]
        var interval: Double
        var planNumber: String?
        /// 本机改动还没传上服务器；旧快照没有这个字段（本机抢课时代的队列）按「要上传」处理
        var pendingPush: Bool?
    }

    @Published private(set) var targets: [GrabTarget] = []
    /// 本机记的日志（手动选课、退课），时间正序
    @Published private(set) var log: [GrabLogEntry] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var interval: Double = GrabPacing.defaultInterval
    @Published private(set) var rounds = 0
    @Published private(set) var lastRoundAt: Date?
    /// 培养方案号（提交表单的 fajhh；从已选课程里取）
    @Published private(set) var planNumber: String?
    /// 服务器最近拿到的已选课程（不持久化；选课页据此刷新）
    @Published private(set) var latestSelected: [SelectedCourse]?
    /// 服务器是否在抢
    @Published private(set) var isRunning = false
    /// 服务器日志（时间正序）
    @Published private(set) var remoteLog: [GrabLogEntry] = []
    /// 最近一次与服务器同步失败的原因（成功后清空）
    @Published private(set) var remoteError: String?
    /// 这次启动后拿到过服务器状态：之前不知道服务器在不在抢，「开始 / 停止」不可用
    @Published private(set) var synced = false

    let api: any CourseSelectAPI
    let selector: CourseSelector
    /// Debug 模拟数据（不发请求，页面跳过登录门与守护连接门）
    let isMock: Bool

    private let cache: PageSnapshotCache?
    /// 守护服务器（未连接时返回 nil）
    private let remoteProvider: @MainActor () async -> (any CourseGrabRemote)?

    /// 已加载的快照所属账号
    private var owner: String?
    private var loaded = false
    private var pendingPush = false
    /// 选课页打开时轮询服务器
    private var watchers = 0
    private var pollTask: Task<Void, Never>?
    /// 上传串行：后改的后到
    private var pushTask: Task<Void, Never>?
    /// 已发出、还没回来的上传数：有上传在路上时轮询结果不动队列
    private var pushesInFlight = 0
    /// 换账号 / 登出时加一：之前发出的上传回来后不再生效
    private var generation = 0
    /// 本地改动的代次：比改动早发出的请求回来时不覆盖队列（只更新状态与日志）
    private var editRevision = 0

    static let logLimit = 300
    static let remotePollInterval: Double = 3

    /// 页面显示的日志：服务器日志与本机记的手动选退课合并
    var displayLog: [GrabLogEntry] { (log + remoteLog).sorted { $0.at < $1.at } }
    var activeCount: Int { targets.filter(\.status.isActive).count }

    init(
        api: any CourseSelectAPI,
        ocr: @escaping @Sendable (Data) async -> String?,
        cache: PageSnapshotCache?,
        isMock: Bool = false,
        selectorSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        remote: @escaping @MainActor () async -> (any CourseGrabRemote)?
    ) {
        self.remoteProvider = remote
        self.api = api
        self.selector = CourseSelector(api: api, ocr: ocr, sleep: selectorSleep)
        self.cache = cache
        self.isMock = isMock
    }

    /// 正式环境：教务选课接口 + 验证码识别 + 守护服务器；Debug 启动参数 -CourseSelectMock 换成内存模拟接口与模拟服务器
    static func live(zhjwAuth: SsoRelayAuth, cache: PageSnapshotCache, guardian: GuardianManager) -> CourseGrabCenter {
        let ocr: @Sendable (Data) async -> String? = { DdddOcrRecognizer.recognizeRaw(imageData: $0) }
        #if DEBUG
        if let mock = MockCourseSelectAPI.fromLaunchArguments() {
            let remote = MockCourseGrabRemote()
            return CourseGrabCenter(api: mock, ocr: { _ in "ab12" }, cache: nil, isMock: true, remote: { remote })
        }
        #endif
        return CourseGrabCenter(
            api: ZhjwCourseSelectService(auth: zhjwAuth), ocr: ocr, cache: cache,
            remote: { [weak guardian] in
                guard let guardian, guardian.loggedIn else { return nil }
                return await guardian.courseGrabClient
            })
    }

    // MARK: - 账号与持久化

    /// 页面出现时同步读一次快照（viewer 为此刻已知账号，可能为 nil）
    func loadIfNeeded(viewer: String?) {
        guard !loaded else { return }
        loaded = true
        guard let snapshot = cache?.read(.courseGrab, as: Snapshot.self, viewer: viewer) else { return }
        owner = snapshot.owner
        targets = snapshot.value.targets
        log = snapshot.value.log
        interval = GrabPacing.clamp(snapshot.value.interval)
        planNumber = snapshot.value.planNumber
        pendingPush = snapshot.value.pendingPush ?? !snapshot.value.targets.isEmpty
    }

    /// 登录到某账号后（含冷启动恢复）：队列属于别的账号就清空
    func accountChanged(to principal: String?) {
        guard let owner, owner != principal else {
            if owner == nil { self.owner = principal }
            return
        }
        clearMemory()
        self.owner = principal
    }

    /// 登出：清空（快照文件随 PageSnapshotCache.removeAll 删除）
    func reset() {
        clearMemory()
        owner = nil
        loaded = false
    }

    /// 守护服务器上的队列不动（服务器有自己的凭据，换账号时服务器本就不接受别的学号）
    private func clearMemory() {
        pollTask?.cancel()
        pollTask = nil
        pushTask?.cancel()
        pushTask = nil
        pushesInFlight = 0
        generation += 1
        editRevision += 1
        pendingPush = false
        synced = false
        isRunning = false
        phase = .idle
        remoteLog = []
        remoteError = nil
        targets = []
        log = []
        planNumber = nil
        latestSelected = nil
        rounds = 0
        lastRoundAt = nil
        interval = GrabPacing.defaultInterval
    }

    private func persist() {
        guard let cache else { return }
        cache.write(Snapshot(targets: targets, log: log, interval: interval, planNumber: planNumber,
                             pendingPush: pendingPush),
                    for: .courseGrab, owner: owner)
    }

    // MARK: - 队列编辑（改动整体上传服务器）

    func upsert(_ target: GrabTarget) {
        var target = target
        target.classIds = target.classIds.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if let index = targets.firstIndex(where: { $0.id == target.id }) {
            targets[index] = target
        } else {
            targets.append(target)
        }
        edited()
    }

    func remove(_ courseId: String) {
        targets.removeAll { $0.courseId == courseId }
        edited()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        targets.move(fromOffsets: source, toOffset: destination)
        edited()
    }

    /// 「需要处理」或已选上的目标重新开始抢
    func reactivate(_ courseId: String) {
        guard let index = targets.firstIndex(where: { $0.courseId == courseId }) else { return }
        targets[index].status = .active
        edited()
    }

    func setInterval(_ value: Double) {
        interval = GrabPacing.clamp(value)
        edited()
    }

    private func edited() {
        pendingPush = true
        persist()
        pushRemote()
    }

    func clearLog() {
        log = []
        remoteLog = []
        persist()
        Task {
            guard let service = await remoteProvider() else { return }
            if let status = try? await service.clearCourseGrabLog() { applyRemote(status, revision: editRevision) }
        }
    }

    /// 页面上的手动选课、退课记进本机日志
    func note(_ kind: GrabLogEntry.Kind, _ text: String) {
        let now = Date()
        log.append(GrabLogEntry(at: now, kind: kind, text: text))
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
        persist()
    }

    /// 手动选课、退课后同步方案号
    func notePlanNumber(_ plan: String?) {
        guard let plan, !plan.isEmpty, plan != planNumber else { return }
        planNumber = plan
        persist()
    }

    // MARK: - 开始 / 停止

    func start() {
        guard synced, !isRunning, activeCount > 0 else { return }
        isRunning = true
        pendingPush = true
        pushRemote(running: true)
    }

    func stop() {
        guard synced, isRunning else { return }
        isRunning = false
        pendingPush = true
        pushRemote(running: false)
    }

    static func formatInterval(_ seconds: Double) -> String {
        seconds == seconds.rounded()
            ? String(localized: "\(Int(seconds)) 秒")
            : String(localized: "\(seconds.formatted(.number.precision(.fractionLength(1)))) 秒")
    }

    // MARK: - 与服务器同步

    /// 选课页出现 / 消失：页面打开时轮询服务器
    func watch() {
        watchers += 1
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshRemote()
                try? await Task.sleep(for: .seconds(Self.remotePollInterval))
            }
        }
    }

    func unwatch() {
        watchers = max(watchers - 1, 0)
        if watchers == 0 {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    /// 拉一次服务器状态（下拉刷新也走这里）。没连守护服务器时什么都不做（页面另有提示）
    func refreshRemote() async {
        guard let service = await remoteProvider() else { return }
        let revision = editRevision
        do {
            applyRemote(try await service.courseGrabStatus(), revision: revision)
        } catch is CancellationError {
        } catch {
            remoteError = Self.describe(error)
        }
    }

    /// 本地改动整体上传；请求体在改动当时就定下，串行发送。第一次拿到服务器状态前不上传（见类注释）
    private func pushRemote(running: Bool? = nil) {
        guard synced else { return }
        editRevision += 1
        let revision = editRevision
        let generation = generation
        let body = (targets: targets, interval: interval, running: running ?? isRunning)
        let previous = pushTask
        pushesInFlight += 1
        pushTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let outcome: Result<RemoteGrabStatus, Error>?
            if let service = await self.remoteProvider() {
                do {
                    outcome = .success(try await service.updateCourseGrab(
                        targets: body.targets, interval: body.interval, running: body.running))
                } catch {
                    outcome = .failure(error)
                }
            } else {
                outcome = nil
            }
            guard generation == self.generation else { return }
            self.pushesInFlight -= 1
            switch outcome {
            case .success(let status):
                if revision == self.editRevision { self.pendingPush = false }
                self.applyRemote(status, revision: revision)
            case .failure(let error) where error is CancellationError:
                return
            case .failure(let error):
                self.pushFailed(Self.describe(error), revision: revision, running: running)
            case nil:
                self.pushFailed(String(localized: "未连接守护服务器，请先在「我的 → 守护」中连接"),
                                revision: revision, running: running)
            }
        }
    }

    /// 上传失败：改动留在本机（pendingPush），下次拿到服务器状态时重传；「开始 / 停止」没传上去时按钮回到原状态
    private func pushFailed(_ message: String, revision: Int, running: Bool?) {
        remoteError = message
        persist()
        if let running, revision == editRevision { isRunning = !running }
    }

    /// 合并服务器状态：状态、日志、已选课程总是带回；队列与开关只在本地没有更新的改动、也没有上传在路上时才动——
    /// 有还没传上去的改动（第一次同步、上次上传失败）就重传，否则整体接过服务器的队列与间隔
    private func applyRemote(_ status: RemoteGrabStatus, revision: Int) {
        synced = true
        remoteError = nil
        rounds = status.rounds
        lastRoundAt = status.lastRoundDate
        if let selected = status.selected?.map(\.course), selected != latestSelected { latestSelected = selected }
        let entries = status.log.reversed().map(\.entry)
        if entries != remoteLog { remoteLog = entries }
        phase = switch (status.running, status.phase) {
        case (false, _): .idle
        case (true, "waiting"): .waitingForOpen(status.phaseText ?? "")
        case (true, "backoff"): .backingOff(status.phaseText ?? "", seconds: status.backoffSeconds ?? 0)
        default: .running
        }

        guard revision == editRevision, pushesInFlight == 0 else { return }
        isRunning = status.running
        if pendingPush {
            pushRemote()
            return
        }
        let adopted = status.targets.map(\.target)
        let newlySucceeded = adopted.contains { remote in
            guard case .succeeded = remote.status else { return false }
            return targets.first { $0.courseId == remote.courseId }?.status.isActive == true
        }
        if adopted != targets { targets = adopted }
        let remoteInterval = GrabPacing.clamp(status.interval)
        if remoteInterval != interval { interval = remoteInterval }
        if newlySucceeded { Haptics.success() }
        persist()
    }

    private static func describe(_ error: Error) -> String {
        if let guardian = error as? GuardianClient.GuardianError, guardian == .unsupported {
            return String(localized: "守护服务器版本过旧，不支持抢课，请先更新服务器镜像")
        }
        return error.localizedDescription
    }
}
