import Combine
import Foundation
import SwiftUI
import UIKit

/// 本机抢课：持有队列、间隔与日志，在前台按间隔一轮轮跑 `CourseGrabEngine`。
///
/// - App 级单例（`AppEnvironment.courseGrab`）：离开选课页照常跑，回到页面看得到进度
/// - 运行时保持屏幕常亮；进入后台暂停（iOS 不允许后台常驻，借 beginBackgroundTask 把当前一轮跑完），
///   回到前台自动继续。要锁屏后继续抢，交给守护服务器
/// - 队列、间隔、日志存进页面快照（带所属账号）：重启 App 不丢，登出与换账号清空
/// - 运行位置可选「守护服务器」（CourseGrabRemote）：队列仍在这里编辑，改动整体上传；抢课由服务器跑，
///   App 关掉、锁屏也照常进行。选课页打开时每 3 秒拉一次服务器状态与日志
@MainActor
final class CourseGrabCenter: ObservableObject {

    enum Phase: Equatable {
        case idle
        case running
        /// 选课未开放（教务原话），低频检查
        case waitingForOpen(String)
        /// 限流 / 网络错误后退避中（原因、这次等几秒）
        case backingOff(String, seconds: Double)
        /// App 在后台，回到前台继续
        case suspended
    }

    /// 抢课在哪儿跑
    enum RunLocation: String, Codable, Sendable {
        /// 本机：App 在前台时抢
        case device
        /// 守护服务器：App 关掉也照常抢
        case guardian
    }

    struct Snapshot: Codable, Sendable {
        var targets: [GrabTarget]
        var log: [GrabLogEntry]
        var interval: Double
        var planNumber: String?
        /// 旧快照没有：按本机
        var location: RunLocation?
    }

    @Published private(set) var targets: [GrabTarget] = []
    /// 时间正序；页面倒序显示
    @Published private(set) var log: [GrabLogEntry] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var interval: Double = GrabPacing.defaultInterval
    @Published private(set) var rounds = 0
    @Published private(set) var lastRoundAt: Date?
    /// 培养方案号（提交表单的 fajhh；从已选课程里取）
    @Published private(set) var planNumber: String?
    /// 抢课循环最近拿到的已选课程（不持久化；选课页据此刷新）
    @Published private(set) var latestSelected: [SelectedCourse]?
    @Published private(set) var location: RunLocation = .device
    /// 守护服务器是否在抢（运行位置为守护服务器时有意义）
    @Published private(set) var remoteRunning = false
    /// 服务器日志（时间正序）
    @Published private(set) var remoteLog: [GrabLogEntry] = []
    /// 最近一次与服务器同步失败的原因（成功后清空）
    @Published private(set) var remoteError: String?

    let api: any CourseSelectAPI
    let selector: CourseSelector
    /// Debug 模拟数据（不发请求，页面跳过登录门）
    let isMock: Bool

    private let cache: PageSnapshotCache?
    private let setScreenAwake: @MainActor (Bool) -> Void
    private let sleep: @Sendable (Double) async throws -> Void
    private let observeLifecycle: Bool
    /// 守护服务器（未连接时返回 nil；模拟数据模式为 nil）
    private let remoteProvider: (@MainActor () async -> (any CourseGrabRemote)?)?

    /// 已加载的快照所属账号
    private var owner: String?
    private var loaded = false
    private var loopTask: Task<Void, Never>?
    private var inBackground = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []
    /// 选课页打开时轮询服务器
    private var watchers = 0
    private var pollTask: Task<Void, Never>?
    /// 上传串行：后改的后到
    private var pushTask: Task<Void, Never>?
    /// 本地改动的代次：轮询结果晚于改动返回时不覆盖队列（只更新状态与日志）
    private var editRevision = 0

    static let logLimit = 300
    static let remotePollInterval: Double = 3

    var isRunning: Bool { location == .guardian ? remoteRunning : loopTask != nil }
    /// 能选「守护服务器」（模拟数据模式不能）
    var supportsRemote: Bool { remoteProvider != nil }
    /// 页面显示的日志：守护服务器模式下合并服务器日志与本机记的手动选退课
    var displayLog: [GrabLogEntry] {
        guard location == .guardian else { return log }
        return (log + remoteLog).sorted { $0.at < $1.at }
    }
    var activeCount: Int { targets.filter(\.status.isActive).count }

    init(
        api: any CourseSelectAPI,
        ocr: @escaping @Sendable (Data) async -> String?,
        cache: PageSnapshotCache?,
        isMock: Bool = false,
        setScreenAwake: @escaping @MainActor (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        selectorSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        observeLifecycle: Bool = true,
        remote: (@MainActor () async -> (any CourseGrabRemote)?)? = nil
    ) {
        self.remoteProvider = remote
        self.api = api
        self.selector = CourseSelector(api: api, ocr: ocr, sleep: selectorSleep)
        self.cache = cache
        self.isMock = isMock
        self.setScreenAwake = setScreenAwake
        self.sleep = sleep
        self.observeLifecycle = observeLifecycle
        if observeLifecycle { observeAppLifecycle() }
    }

    /// 正式环境：教务选课接口 + 验证码识别；Debug 启动参数 -CourseSelectMock 换成内存模拟接口
    static func live(zhjwAuth: SsoRelayAuth, cache: PageSnapshotCache, guardian: GuardianManager) -> CourseGrabCenter {
        let ocr: @Sendable (Data) async -> String? = { DdddOcrRecognizer.recognizeRaw(imageData: $0) }
        #if DEBUG
        if let mock = MockCourseSelectAPI.fromLaunchArguments() {
            return CourseGrabCenter(api: mock, ocr: { _ in "ab12" }, cache: nil, isMock: true)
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
        location = supportsRemote ? (snapshot.value.location ?? .device) : .device
    }

    /// 登录到某账号后（含冷启动恢复）：队列属于别的账号就停掉并清空
    func accountChanged(to principal: String?) {
        guard let owner, owner != principal else {
            if owner == nil { self.owner = principal }
            return
        }
        clearMemory()
        self.owner = principal
    }

    /// 登出：停止并清空（快照文件随 PageSnapshotCache.removeAll 删除）
    func reset() {
        clearMemory()
        owner = nil
        loaded = false
    }

    private func clearMemory() {
        cancelLoop()
        // 守护服务器上的队列不动（服务器有自己的凭据，换账号时服务器本就不接受别的学号）
        pollTask?.cancel()
        pollTask = nil
        location = .device
        remoteRunning = false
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
        cache.write(Snapshot(targets: targets, log: log, interval: interval, planNumber: planNumber, location: location),
                    for: .courseGrab, owner: owner)
    }

    // MARK: - 队列编辑

    func upsert(_ target: GrabTarget) {
        var target = target
        target.classIds = target.classIds.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if let index = targets.firstIndex(where: { $0.id == target.id }) {
            targets[index] = target
        } else {
            targets.append(target)
        }
        persist()
        pushRemote()
    }

    func remove(_ courseId: String) {
        targets.removeAll { $0.courseId == courseId }
        if location == .device, isRunning, activeCount == 0 { stop(String(localized: "队列里没有要抢的课了，已停止")) }
        persist()
        pushRemote()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        targets.move(fromOffsets: source, toOffset: destination)
        persist()
        pushRemote()
    }

    /// 「需要处理」或已选上的目标重新开始抢
    func reactivate(_ courseId: String) {
        guard let index = targets.firstIndex(where: { $0.courseId == courseId }) else { return }
        targets[index].status = .active
        persist()
        pushRemote()
    }

    func setInterval(_ value: Double) {
        interval = GrabPacing.clamp(value)
        persist()
        pushRemote()
    }

    func clearLog() {
        log = []
        persist()
        guard location == .guardian else { return }
        remoteLog = []
        Task {
            guard let service = await remoteProvider?() else { return }
            if let status = try? await service.clearCourseGrabLog() { applyRemote(status, revision: editRevision) }
        }
    }

    /// 页面上的手动选课、退课也记进日志
    func note(_ kind: GrabLogEntry.Kind, _ text: String) {
        append(kind, text)
    }

    /// 手动选课、退课后同步方案号
    func notePlanNumber(_ plan: String?) {
        guard let plan, !plan.isEmpty, plan != planNumber else { return }
        planNumber = plan
        persist()
    }

    // MARK: - 运行

    func start() {
        if location == .guardian {
            guard !remoteRunning, activeCount > 0 else { return }
            remoteRunning = true
            pushRemote(running: true)
            return
        }
        guard loopTask == nil, activeCount > 0 else { return }
        phase = inBackground ? .suspended : .running
        append(.info, String(localized: "开始抢课：\(activeCount) 门，间隔 \(Self.formatInterval(interval))"))
        setScreenAwake(true)
        loopTask = Task { [weak self] in await self?.runLoop() }
    }

    func stop(_ reason: String? = nil) {
        if location == .guardian {
            guard remoteRunning else { return }
            remoteRunning = false
            pushRemote(running: false)
            return
        }
        guard loopTask != nil else { return }
        cancelLoop()
        append(.info, reason ?? String(localized: "已停止抢课"))
    }

    private func cancelLoop() {
        loopTask?.cancel()
        loopTask = nil
        phase = .idle
        setScreenAwake(false)
        endBackgroundTask()
    }

    private func runLoop() async {
        let engine = CourseGrabEngine(selector: selector)
        var backoff: Double?
        var authFailures = 0
        var closedNotice: String?

        while !Task.isCancelled {
            if inBackground {
                phase = .suspended
                endBackgroundTask()
                try? await sleep(1)
                continue
            }

            var delay = interval
            do {
                if closedNotice != nil {
                    // 未开放时只看选课首页，开放了再查余量
                    if case .closed(let notice) = try await api.fetchPhase() {
                        closedNotice = notice
                        phase = .waitingForOpen(notice)
                        try? await sleep(GrabPacing.closedCheckInterval)
                        continue
                    }
                    closedNotice = nil
                    append(.info, String(localized: "选课已开放，继续抢课"))
                }
                if phase != .running { phase = .running }

                let output = await engine.round(targets, planNumber: planNumber)
                guard !Task.isCancelled else { apply(output); break }
                apply(output)
                rounds += 1
                lastRoundAt = Date()

                if let error = output.error { throw error }
                authFailures = 0
                backoff = nil

                if let notice = output.closedNotice {
                    if closedNotice == nil {
                        append(.warning, String(localized: "选课未开放：\(notice)，每 \(Int(GrabPacing.closedCheckInterval)) 秒检查一次"))
                    }
                    closedNotice = notice
                    phase = .waitingForOpen(notice)
                    delay = GrabPacing.closedCheckInterval
                }
                if activeCount == 0 {
                    stop(String(localized: "队列里的课都处理完了，已停止"))
                    break
                }
            } catch is CancellationError {
                break
            } catch {
                if let scu = error as? SCUError, scu.isUnauthenticated {
                    authFailures += 1
                    if authFailures >= GrabPacing.maxAuthFailures {
                        Haptics.failure()
                        stop(String(localized: "登录失效，已停止抢课：\(error.localizedDescription)"))
                        break
                    }
                }
                let wait = GrabPacing.backoff(after: backoff, interval: interval)
                backoff = wait
                delay = wait
                let reason = error.localizedDescription
                phase = .backingOff(reason, seconds: wait)
                // 等待时长只放在状态里：日志里同一个错连着出现时合并成一条
                append(.warning, String(localized: "\(reason)，自动退避重试"))
            }
            try? await sleep(delay)
        }
    }

    /// 合并一轮的结果：用户在这一轮期间改过的优先级、换课设置保留，只带回状态与余量
    private func apply(_ output: CourseGrabEngine.RoundOutput) {
        if let plan = output.planNumber { planNumber = plan }
        if let latest = output.selected, latest != latestSelected { latestSelected = latest }
        for result in output.targets {
            guard let index = targets.firstIndex(where: { $0.courseId == result.courseId }) else { continue }
            targets[index].remaining = result.remaining
            targets[index].checkedAt = result.checkedAt
            if result.status != .active, targets[index].status == .active {
                targets[index].status = result.status
            }
        }
        for (kind, text) in output.logs { append(kind, text, persist: false) }
        if !output.succeeded.isEmpty {
            Haptics.success()
        } else if !output.needsAttention.isEmpty {
            Haptics.failure()
        }
        persist()
    }

    private func append(_ kind: GrabLogEntry.Kind, _ text: String, persist shouldPersist: Bool = true) {
        let now = Date()
        // 同一句话连着出现（退避中反复报同一个错）只更新时刻与次数
        if let last = log.last, last.kind == kind, last.text == text {
            log[log.count - 1].at = now
            log[log.count - 1].count += 1
        } else {
            log.append(GrabLogEntry(at: now, kind: kind, text: text))
            if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
        }
        if shouldPersist { persist() }
    }

    static func formatInterval(_ seconds: Double) -> String {
        seconds == seconds.rounded()
            ? String(localized: "\(Int(seconds)) 秒")
            : String(localized: "\(seconds.formatted(.number.precision(.fractionLength(1)))) 秒")
    }

    // MARK: - 守护服务器

    /// 切换运行位置（在抢时不能切）。切到守护服务器：服务器正在抢就接过它的队列，否则上传本机队列
    func setLocation(_ newValue: RunLocation) {
        guard newValue != location, !isRunning, newValue == .device || supportsRemote else { return }
        location = newValue
        phase = .idle
        remoteError = nil
        persist()
        if newValue == .guardian {
            Task { await syncOnSwitch() }
            startPollingIfNeeded()
        } else {
            pollTask?.cancel()
            pollTask = nil
            remoteLog = []
            remoteRunning = false
        }
    }

    private func syncOnSwitch() async {
        guard let service = await remoteService() else { return }
        let revision = editRevision
        do {
            let status = try await service.courseGrabStatus()
            if status.running {
                applyRemote(status, revision: revision, adopt: true)
            } else {
                applyRemote(status, revision: revision)
                pushRemote()
            }
        } catch {
            remoteError = Self.describe(error)
        }
    }

    /// 选课页出现 / 消失：页面打开时轮询服务器
    func watch() {
        watchers += 1
        startPollingIfNeeded()
    }

    func unwatch() {
        watchers = max(watchers - 1, 0)
        if watchers == 0 {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func startPollingIfNeeded() {
        guard pollTask == nil, watchers > 0, location == .guardian else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.location == .guardian else { return }
                await self.refreshRemote()
                try? await Task.sleep(for: .seconds(Self.remotePollInterval))
            }
        }
    }

    /// 拉一次服务器状态（下拉刷新也走这里）
    func refreshRemote() async {
        guard location == .guardian, let service = await remoteService() else { return }
        let revision = editRevision
        do {
            applyRemote(try await service.courseGrabStatus(), revision: revision)
        } catch is CancellationError {
        } catch {
            remoteError = Self.describe(error)
        }
    }

    private func remoteService() async -> (any CourseGrabRemote)? {
        guard let service = await remoteProvider?() else {
            remoteError = String(localized: "未连接守护服务器，请先在「我的 → 守护」中连接")
            return nil
        }
        return service
    }

    /// 本地改动整体上传（守护服务器模式）；请求体在改动当时就定下，串行发送
    private func pushRemote(running: Bool? = nil) {
        guard location == .guardian else { return }
        editRevision += 1
        let revision = editRevision
        let body = (targets: targets, interval: interval, running: running ?? remoteRunning)
        let previous = pushTask
        pushTask = Task { [weak self] in
            await previous?.value
            guard let self, let service = await self.remoteService() else {
                if running == true { self?.remoteRunning = false }
                return
            }
            do {
                let status = try await service.updateCourseGrab(
                    targets: body.targets, interval: body.interval, running: body.running)
                self.applyRemote(status, revision: revision)
            } catch {
                self.remoteError = Self.describe(error)
                if running == true { self.remoteRunning = false }
                if running == false { self.remoteRunning = true }
            }
        }
    }

    /// 合并服务器状态。adopt：整体接过服务器队列；否则只带回各目标的状态与余量，
    /// 且本地在这次请求之后又改过队列时不动队列（下一次上传会带上改动）
    private func applyRemote(_ status: RemoteGrabStatus, revision: Int, adopt: Bool = false) {
        guard location == .guardian else { return }
        remoteError = nil
        remoteRunning = status.running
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
        if adopt {
            targets = status.targets.map(\.target)
            interval = GrabPacing.clamp(status.interval)
            persist()
            return
        }
        guard revision == editRevision else { return }
        var succeeded = false
        for remote in status.targets {
            guard let index = targets.firstIndex(where: { $0.courseId == remote.courseId }) else { continue }
            let newStatus = remote.grabStatus
            if targets[index].status.isActive, case .succeeded = newStatus { succeeded = true }
            if targets[index].status != newStatus { targets[index].status = newStatus }
            let remaining = remote.remaining ?? [:]
            if targets[index].remaining != remaining { targets[index].remaining = remaining }
            targets[index].checkedAt = remote.checkedAt.flatMap { $0 > 0 ? RemoteGrabStatus.date($0) : nil }
        }
        if succeeded { Haptics.success() }
        persist()
    }

    private static func describe(_ error: Error) -> String {
        if let guardian = error as? GuardianClient.GuardianError, guardian == .unsupported {
            return String(localized: "守护服务器版本过旧，不支持抢课，请先更新服务器镜像")
        }
        return error.localizedDescription
    }

    // MARK: - 前后台

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.willEnterForeground() }
        })
    }

    private func didEnterBackground() {
        inBackground = true
        guard location == .device, isRunning else { return }
        append(.warning, String(localized: "App 进入后台，抢课暂停；回到前台后继续"))
        // 正在进行的一轮（可能退了课正要选）借后台时间跑完
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CourseGrab") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func willEnterForeground() {
        inBackground = false
        endBackgroundTask()
        guard location == .device, isRunning else { return }
        phase = .running
        append(.info, String(localized: "回到前台，继续抢课"))
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
