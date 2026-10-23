#if DEBUG
import Foundation

/// Debug 校园跑模拟服务：启动参数 `-ChingaoMock setup|idle|running` 时校园跑页不连守护服务器，
/// 改用内存数据（合成账号、操场路线、示例任务与记录），用于截图验证各状态；不发任何网络请求。
/// - setup：未上传账号、无配置
/// - idle：已配置并开启定时；最近一次已入库待审核，更早的一次被判无效、一次审核通过
/// - running：正在跑步（6 分钟前开始，共 20 分钟）
actor ChingaoMockService: ChingaoService {

    static func fromLaunchArguments() -> ChingaoMockService? {
        guard let scenario = UserDefaults.standard.string(forKey: "ChingaoMock"), !scenario.isEmpty else { return nil }
        return ChingaoMockService(scenario: scenario)
    }

    private var credentialsSet: Bool
    private var config: ChingaoConfig
    private var routes: [ChingaoRoute]
    private var runs: [ChingaoRun]

    private static let username = "2024000000001"

    init(scenario: String) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let route = ChingaoRoute(
            id: "mock-route", name: "二号运动场 400 米", coordinateSystem: "gcj02",
            points: Self.ovalTrack(), createdAt: now - 3 * 86_400_000)
        let reviewing = ChingaoRun(
            id: "mock-run-reviewing", source: "manual", state: .completed, sportID: "mock-sport-3",
            createdAt: now - 2 * 3_600_000, beginAt: now - 2 * 3_600_000, endAt: now - 2 * 3_600_000 + 1_000_000,
            sensorState: "zip", nextReviewAt: now + 40 * 60_000,
            result: Self.record(id: "mock-sport-3", minutesAgo: 120, valid: "1", checkStatus: "0", tip: "提交成功，待审核"))
        let invalid = ChingaoRun(
            id: "mock-run-invalid", source: "manual", state: .invalid, sportID: "mock-sport-1",
            createdAt: now - 26 * 3_600_000, beginAt: now - 26 * 3_600_000, endAt: now - 26 * 3_600_000 + 1_200_000,
            error: "创高将本次运动判为无效：数据异常（原因码 24）", sensorState: "zip",
            result: Self.record(id: "mock-sport-1", minutesAgo: 26 * 60, valid: "-1", checkStatus: "-2", reason: "24", tip: "数据异常"))
        let completed = ChingaoRun(
            id: "mock-run-done", source: "schedule", state: .completed, sportID: "mock-sport-0",
            createdAt: now - 74 * 3_600_000, beginAt: now - 74 * 3_600_000, endAt: now - 74 * 3_600_000 + 1_200_000,
            sensorState: "zip",
            result: Self.record(id: "mock-sport-0", minutesAgo: 74 * 60, valid: "1", checkStatus: "1", tip: "有效，纳入考核的跑步次数1次 "),
            diagnostics: .init(reviewObservedAt: now - 60 * 3_600_000))
        switch scenario {
        case "setup":
            credentialsSet = false
            config = ChingaoConfig(routeID: "", fieldID: 0, options: .init(speedKmh: 0, cadence: 0, durationSeconds: 0), schedule: Self.zeroSchedule)
            routes = []
            runs = []
        case "running":
            credentialsSet = true
            config = ChingaoConfig(routeID: route.id, fieldID: 27, options: .suggested, schedule: Self.zeroSchedule)
            routes = [route]
            let running = ChingaoRun(
                id: "mock-run-active", source: "manual", state: .running, sportID: "mock-sport-2",
                createdAt: now - 360_000, beginAt: now - 360_000, endAt: now - 360_000 + 1_200_000)
            runs = [running, reviewing, invalid, completed]
        default:
            credentialsSet = true
            config = ChingaoConfig(
                routeID: route.id, fieldID: 27, options: .suggested,
                schedule: .init(enabled: true, time: "19:30", jitterMinutes: 10, weekdays: [1, 3, 5], startDate: nil, endDate: nil))
            routes = [route]
            runs = [reviewing, invalid, completed]
        }
    }

    // MARK: - ChingaoService

    func chingaoStatus() async throws -> ChingaoStatus {
        try await Task.sleep(for: .milliseconds(300))
        let now = Date()
        return ChingaoStatus(
            credentialsSet: credentialsSet, username: credentialsSet ? Self.username : "",
            config: config, activeRun: runs.first { $0.state.isActive }, latestRun: runs.first,
            nextRunAt: nextRun(after: now), serverTime: Int64(now.timeIntervalSince1970 * 1000))
    }

    func putChingaoCredentials(username: String, password: String) async throws -> ChingaoUserInfo {
        try await Task.sleep(for: .seconds(1))
        guard username == Self.username else {
            throw GuardianClient.GuardianError.server("创高账号或密码错误，或登录凭证已失效")
        }
        credentialsSet = true
        return ChingaoUserInfo(xh: username, xm: "测试同学")
    }

    func chingaoFields() async throws -> [ChingaoField] {
        try await Task.sleep(for: .milliseconds(500))
        return [
            ChingaoField(id: 24, sportType: 2, name: "江安校区", minDistanceKm: 3, minMinutes: 0,
                         minSpeedKmh: 1, maxSpeedKmh: 17, boundary: Self.boundary(scale: 6)),
            ChingaoField(id: 27, sportType: 2, name: "江安校区2号运动场", minDistanceKm: 3, minMinutes: 0,
                         minSpeedKmh: 1, maxSpeedKmh: 17, boundary: Self.boundary(scale: 1.6)),
            ChingaoField(id: 31, sportType: 2, name: "望江体育中心", minDistanceKm: 3, minMinutes: 0,
                         minSpeedKmh: 1, maxSpeedKmh: 17),
        ]
    }

    func chingaoRoutes() async throws -> [ChingaoRoute] { routes }

    func uploadChingaoRoute(name: String, coordinateSystem: String, fileName: String, data: Data) async throws -> ChingaoRoute {
        try await Task.sleep(for: .seconds(1))
        let route = ChingaoRoute(
            id: UUID().uuidString, name: name, coordinateSystem: coordinateSystem,
            points: Self.ovalTrack(), createdAt: Int64(Date().timeIntervalSince1970 * 1000))
        routes.insert(route, at: 0)
        return route
    }

    func deleteChingaoRoute(id: String) async throws {
        guard config.routeID != id else {
            throw GuardianClient.GuardianError.server("创高守护参数错误: 请先在守护配置中选择其他路线")
        }
        routes.removeAll { $0.id == id }
    }

    func putChingaoConfig(_ config: ChingaoConfig) async throws {
        try await Task.sleep(for: .milliseconds(400))
        // 服务端回包总带 jitter_minutes（未上传即 0）
        var stored = config
        stored.schedule.jitterMinutes = stored.schedule.jitterMinutes ?? 0
        self.config = stored
    }

    func startChingaoRun(idempotencyKey: String) async throws -> ChingaoRun {
        try await Task.sleep(for: .seconds(1))
        if runs.contains(where: { $0.state.isActive }) {
            throw GuardianClient.GuardianError.server("已有运动正在执行，或请求标识已被使用")
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let run = ChingaoRun(
            id: UUID().uuidString, source: "manual", state: .running, sportID: "mock-sport-\(runs.count + 1)",
            createdAt: now, beginAt: now, endAt: now + Int64(config.options.durationSeconds) * 1000)
        runs.insert(run, at: 0)
        return run
    }

    func chingaoRuns(limit: Int) async throws -> [ChingaoRun] { Array(runs.prefix(limit)) }

    func chingaoRun(id: String) async throws -> ChingaoRun {
        guard let run = runs.first(where: { $0.id == id }) else {
            throw GuardianClient.GuardianError.server("创高凭据、配置、路线或任务不存在")
        }
        return run
    }

    func cancelChingaoRun(id: String) async throws -> ChingaoRun {
        guard let index = runs.firstIndex(where: { $0.id == id }), runs[index].state == .running else {
            throw GuardianClient.GuardianError.server("已有运动正在执行，或请求标识已被使用")
        }
        runs[index].state = .cancelled
        runs[index].error = "用户取消，未提交成绩"
        return runs[index]
    }

    func reconcileChingaoRun(id: String) async throws -> ChingaoRun {
        try await Task.sleep(for: .seconds(1))
        throw GuardianClient.GuardianError.server("创高记录中暂未找到本次运动，未重新提交")
    }

    func chingaoRecords() async throws -> [ChingaoRecord] {
        try await Task.sleep(for: .milliseconds(600))
        // 上游运动列表按时间升序
        return runs.compactMap(\.result).reversed()
    }

    func chingaoTermTotal() async throws -> [ChingaoTermStat] {
        [ChingaoTermStat(title: "跑步次数", value: "12", unit: "次"),
         ChingaoTermStat(title: "项目次数", value: "0", unit: "次")]
    }

    func clearChingao() async throws {
        credentialsSet = false
        config = ChingaoConfig(routeID: "", fieldID: 0, options: .init(speedKmh: 0, cadence: 0, durationSeconds: 0), schedule: Self.zeroSchedule)
        routes = []
        runs = []
    }

    // MARK: - 合成数据

    /// 新版服务端的零值定时（带 jitter_minutes: 0）
    private static let zeroSchedule = ChingaoConfig.Schedule(
        enabled: false, time: "", jitterMinutes: 0, weekdays: [], startDate: nil, endDate: nil)

    private func nextRun(after now: Date) -> Int64 {
        let schedule = config.schedule
        guard schedule.enabled else { return 0 }
        let parts = schedule.time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return 0 }
        let jitterSeconds = (schedule.jitterMinutes ?? 0) * 60
        for offset in 0...7 {
            let day = BeijingTime.calendar.date(byAdding: .day, value: offset, to: now) ?? now
            var candidate = BeijingTime.date(on: day, minuteOfDay: parts[0] * 60 + parts[1])
            if jitterSeconds > 0 {
                // 服务端按 HMAC(种子, 日期) 选偏移；这里按日期序号取一个固定的伪随机偏移
                let dayNumber = Int(candidate.timeIntervalSince1970 / 86_400)
                candidate += TimeInterval(dayNumber * 7_919 % (2 * jitterSeconds + 1) - jitterSeconds)
            }
            if candidate > now, schedule.weekdays.contains(BeijingTime.weekday(candidate)) {
                return Int64(candidate.timeIntervalSince1970 * 1000)
            }
        }
        return 0
    }

    /// 江安附近一圈 400 米椭圆（GCJ-02，合成坐标）
    private static let center = (lat: 30.5585, lon: 103.9978)

    private static func ovalTrack() -> [ChingaoPoint] {
        (0...48).map { i in
            let angle = Double(i) / 48 * 2 * .pi
            return ChingaoPoint(lat: center.lat + 0.00075 * sin(angle), lon: center.lon + 0.0006 * cos(angle))
        }
    }

    private static func boundary(scale: Double) -> String {
        [(-1.0, -1.0), (-1.0, 1.0), (1.0, 1.0), (1.0, -1.0)]
            .map { "\(center.lat + $0.0 * 0.0006 * scale),\(center.lon + $0.1 * 0.0006 * scale)" }
            .joined(separator: ";")
    }

    private static func record(id: String, minutesAgo: Int, valid: String, checkStatus: String, reason: String = "", tip: String) -> ChingaoRecord {
        let begin = Date().addingTimeInterval(TimeInterval(-minutesAgo * 60))
        return ChingaoRecord(
            sportID: id, routeName: "江安校区2号运动场",
            beginTime: BeijingTime.format(begin, pattern: "yyyy-MM-dd HH:mm:ss"),
            endTime: BeijingTime.format(begin.addingTimeInterval(1200), pattern: "yyyy-MM-dd HH:mm:ss"),
            odometer: "3.60", activeTime: "00:20:00", avgSpeed: "10.79", stepCount: "3332",
            isValid: valid, invalidReason: reason, checkStatus: checkStatus, tip: tip)
    }
}
#endif
