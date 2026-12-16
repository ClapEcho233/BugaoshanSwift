#if DEBUG
import Foundation

/// Debug 通知设置模拟：启动参数 `-NotifyMock unset|ready` 时「守护 → 通知」与开发者「推送测试」不连守护服务器，
/// 改用内存数据，用于截图验证各状态；不发任何网络请求（推送测试只模拟成功）。
/// - unset：未配置 Bark，各类提醒为默认开启
/// - ready：Bark 已配置；服务器上有 86 节待上的课；综测 6 分钟前查询过，1 个活动待签；
///   开启自动报名后有 2 个活动排队（最早后天 12:00 开始报名）
/// - apply：同 ready，综测每分钟查询、已开启自动报名
/// - legacy：同 ready，但模拟旧服务器（没有综测查询间隔与自动报名字段）
@MainActor
final class NotifyMockService: GuardianNotifyService {

    static func fromLaunchArguments() -> NotifyMockService? {
        guard let scenario = UserDefaults.standard.string(forKey: "NotifyMock"), !scenario.isEmpty else { return nil }
        return NotifyMockService(scenario: scenario)
    }

    private var overview: NotifyOverview

    init(scenario: String) {
        let now = Date()
        func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
        let tomorrowMorning = BeijingTime.date(on: now.startOfDay.adding(days: 1), minuteOfDay: 8 * 60 + 15)
        let ready = ["ready", "apply", "legacy"].contains(scenario)
        let legacy = scenario == "legacy"
        let apply = scenario == "apply"
        overview = NotifyOverview(
            settings: NotifySettings(
                bark: .init(serverURL: NotifySettings.Bark.defaultServer, deviceKey: ready ? "MockDeviceKey123" : ""),
                categories: .init(electricityLow: true, electricityGuard: true, course: true,
                                  qeActivity: true, qeSign: true, chingao: true,
                                  courseSelect: legacy ? nil : true),
                courseLeadMinutes: 15,
                qePollMinutes: legacy ? nil : (apply ? 1 : 15),
                qeAutoApply: legacy ? nil : apply),
            delivery: .init(lastSuccessAt: ready ? ms(now.addingTimeInterval(-3600)) : 0, lastFailureAt: 0, lastError: ""),
            course: .init(upcoming: ready ? 86 : 0, nextStartAt: ready ? ms(tomorrowMorning) : 0,
                          uploadedAt: ready ? ms(now.addingTimeInterval(-25 * 60)) : 0, scheduleName: "2026-2027 秋"),
            qe: .init(active: ready, lastSuccessAt: ready ? ms(now.addingTimeInterval(-6 * 60)) : 0, lastError: "",
                      pendingSigns: ready ? 1 : 0,
                      nextSignAt: ready ? ms(BeijingTime.date(on: now.startOfDay.adding(days: 2), minuteOfDay: 18 * 60 + 40)) : 0,
                      nextPollAt: legacy ? nil : 0, pendingApplies: legacy ? nil : 0, nextApplyAt: legacy ? nil : 0))
        refreshQeSchedule()
    }

    /// 同服务端：下一次查询 = 北京零点起按间隔的下一格 + 2.5 秒；开启自动报名时模拟 2 个排队活动
    private func refreshQeSchedule() {
        let settings = overview.settings
        overview.qe.active = (settings.bark.isConfigured && (settings.categories.qeActivity || settings.categories.qeSign))
            || settings.qeAutoApply == true
        guard let minutes = settings.qePollMinutes else { return }
        let now = Date()
        let interval = TimeInterval(minutes * 60)
        let dayStart = now.startOfDay
        let slot = dayStart.addingTimeInterval((floor(now.timeIntervalSince(dayStart) / interval) + 1) * interval)
        let next = min(slot, dayStart.adding(days: 1)).addingTimeInterval(2.5)
        overview.qe.nextPollAt = overview.qe.active ? Int64(next.timeIntervalSince1970 * 1000) : 0
        let autoApply = settings.qeAutoApply == true
        overview.qe.pendingApplies = autoApply ? 2 : 0
        overview.qe.nextApplyAt = autoApply
            ? Int64(BeijingTime.date(on: now.startOfDay.adding(days: 2), minuteOfDay: 12 * 60).timeIntervalSince1970 * 1000) : 0
    }

    func notifyOverview() async throws -> NotifyOverview {
        try? await Task.sleep(for: .milliseconds(300))
        return overview
    }

    func saveNotifySettings(_ settings: NotifySettings) async throws -> NotifyOverview {
        try? await Task.sleep(for: .milliseconds(300))
        overview.settings = settings
        refreshQeSchedule()
        return overview
    }

    func sendTestNotification(bark: NotifySettings.Bark?, kind: NotifyTestKind?) async throws {
        try? await Task.sleep(for: .milliseconds(600))
    }

    func syncCourseReminders(database: DatabaseService, force: Bool) async -> Int? {
        try? await Task.sleep(for: .milliseconds(400))
        overview.course.uploadedAt = Int64(Date().timeIntervalSince1970 * 1000)
        return overview.course.upcoming
    }
}
#endif
