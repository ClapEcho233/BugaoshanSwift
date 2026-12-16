import Foundation
import XCTest
@testable import BugaoshanSwift

/// 守护通知（Bark）：上课提醒的课程展开（与主页同一口径）、Bark 推送地址解析、设置编解码、
/// 课程上传去重（StubURLProtocol，不发真实请求）
final class GuardianNotifyTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    private func bj(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        BeijingTime.date(year: y, month: mo, day: d, hour: h, minute: mi)
    }

    private func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// 2026 秋：08-31 周一开学，20 周，江安节次
    private var autumn: ScheduleConfig {
        var c = ScheduleConfig()
        c.semesterName = "2026-2027 秋"
        c.semesterStartDate = ScheduleConfig.parseDate("2026-08-31")!
        c.totalWeeks = 20
        c.timeSlots = ScheduleConfig.jiangAnTimeSlots
        return c
    }

    private let courses = [
        Course(id: "a", name: "高等数学 (01)", teacher: "张三*,李四", location: "一教A101",
               startWeek: 1, endWeek: 16, dayOfWeek: 3, startSection: 3, endSection: 4),
        Course(id: "b", name: "大学英语", startWeek: 1, endWeek: 16,
               dayOfWeek: 3, startSection: 1, endSection: 2, weekType: .odd),
        Course(id: "d", name: "大学物理", startWeek: 1, endWeek: 16,
               dayOfWeek: 4, startSection: 1, endSection: 2),
    ]

    // MARK: - 课程展开

    func testPlannerKeepsUnfinishedClassesWithHomeSemantics() {
        // 第 7 周（单周）周三 10:30：英语 08:15 已下课不上传；高数 10:15 正在上（服务器不会补发，但保留到下课）
        let now = bj(2026, 10, 14, 10, 30)
        let entries = CourseReminderPlanner.entries(config: autumn, courses: courses, now: now)
        // 高数第 7–16 周 10 次 + 物理第 7–16 周 10 次 + 英语第 9/11/13/15 周 4 次
        XCTAssertEqual(entries.count, 24)
        XCTAssertEqual(entries.first?.startAt, ms(bj(2026, 10, 14, 10, 15)))
        XCTAssertEqual(entries.first?.endAt, ms(bj(2026, 10, 14, 11, 55)))
        // 展示去噪与主页一致：去掉课序号、主讲标记与多位教师
        XCTAssertEqual(entries.first?.name, "高等数学")
        XCTAssertEqual(entries.first?.location, "一教A101")
        let teacher = "张三"
        XCTAssertEqual(entries.first?.teacher, String(localized: "\(teacher)等"))
        XCTAssertEqual(entries[1].startAt, ms(bj(2026, 10, 15, 8, 15)), "次日物理")
        XCTAssertEqual(entries.map(\.startAt), entries.map(\.startAt).sorted())
        // 每一节都与主页当天的排课一致
        for entry in entries {
            let start = Date(timeIntervalSince1970: TimeInterval(entry.startAt) / 1000)
            XCTAssertTrue(HomeSchedule.entries(on: start, config: autumn, courses: courses)
                .contains { ms($0.interval.start) == entry.startAt })
        }
    }

    func testPlannerOutsideSemester() {
        XCTAssertTrue(CourseReminderPlanner.entries(config: autumn, courses: courses, now: bj(2027, 1, 20)).isEmpty)
        XCTAssertTrue(CourseReminderPlanner.entries(config: autumn, courses: [], now: bj(2026, 10, 14)).isEmpty)
        // 开学前也按教学周展开：第一节是 09-02 周三的英语
        let before = CourseReminderPlanner.entries(config: autumn, courses: courses, now: bj(2026, 8, 20))
        XCTAssertEqual(before.first?.startAt, ms(bj(2026, 9, 2, 8, 15)))
    }

    // MARK: - Bark 地址

    func testBarkAddressParsing() {
        XCTAssertEqual(BarkAddress.parse("https://api.day.app/AbC123xyz/这里改成你自己的推送内容"),
                       .init(server: "https://api.day.app", key: "AbC123xyz"))
        XCTAssertEqual(BarkAddress.parse("  http://bark.example.com:8080/key_1/  "),
                       .init(server: "http://bark.example.com:8080", key: "key_1"))
        XCTAssertEqual(BarkAddress.parse("AbC123xyz"), .init(server: nil, key: "AbC123xyz"))
        XCTAssertNil(BarkAddress.parse("https://api.day.app/"))
        XCTAssertNil(BarkAddress.parse("ftp://api.day.app/key"))
        XCTAssertNil(BarkAddress.parse("不是 key"))
        XCTAssertEqual(BarkAddress.displayServer("https://api.day.app"), "api.day.app")
        XCTAssertEqual(BarkAddress.displayServer("http://10.0.0.2:8080"), "http://10.0.0.2:8080")
    }

    // MARK: - 编解码

    private let overviewJSON = """
    {"settings":{"bark":{"server_url":"https://api.day.app","device_key":"k"},
      "categories":{"electricity_low":true,"electricity_guard":false,"course":true,"qe_activity":true,"qe_sign":false,"chingao":true},
      "course_lead_minutes":20,"qe_poll_minutes":1,"qe_auto_apply":true},
     "delivery":{"last_success_at":1,"last_failure_at":2,"last_error":"Bark 拒绝推送（400）：failed to get device token"},
     "course":{"upcoming":3,"next_start_at":1760000000000,"uploaded_at":1759990000000,"schedule_name":"2026秋"},
     "qe":{"active":true,"last_success_at":0,"last_error":"","pending_signs":1,"next_sign_at":0,
       "next_poll_at":1760000002500,"pending_applies":2,"next_apply_at":0}}
    """

    /// 2026-11 之前的服务器：没有综测查询间隔、自动报名与对应状态
    private let legacyOverviewJSON = """
    {"settings":{"bark":{"server_url":"https://api.day.app","device_key":"k"},
      "categories":{"electricity_low":true,"electricity_guard":true,"course":true,"qe_activity":true,"qe_sign":true,"chingao":true},
      "course_lead_minutes":15},
     "delivery":{"last_success_at":0,"last_failure_at":0,"last_error":""},
     "course":{"upcoming":0,"next_start_at":0,"uploaded_at":0,"schedule_name":""},
     "qe":{"active":true,"last_success_at":0,"last_error":"","pending_signs":0,"next_sign_at":0}}
    """

    func testOverviewDecodingAndSettingsEncoding() throws {
        let overview = try JSONDecoder().decode(NotifyOverview.self, from: Data(overviewJSON.utf8))
        XCTAssertTrue(overview.settings.bark.isConfigured)
        XCTAssertFalse(overview.settings.categories.electricityGuard)
        XCTAssertEqual(overview.settings.courseLeadMinutes, 20)
        XCTAssertTrue(overview.delivery.failing, "失败晚于最近一次成功")
        XCTAssertEqual(overview.course.upcoming, 3)
        XCTAssertNotNil(overview.course.nextStartDate)
        XCTAssertNil(overview.qe.lastSuccessDate)
        XCTAssertTrue(overview.settings.supportsQePolling)
        XCTAssertEqual(overview.settings.qePollMinutes, 1)
        XCTAssertEqual(overview.settings.qeAutoApply, true)
        XCTAssertEqual(overview.qe.nextPollDate, Date(timeIntervalSince1970: 1_760_000_002.5))
        XCTAssertEqual(overview.qe.pendingApplies, 2)
        XCTAssertNil(overview.qe.nextApplyDate, "0 = 都已开始报名")

        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(overview.settings)) as? [String: Any]
        XCTAssertEqual(encoded?["course_lead_minutes"] as? Int, 20)
        XCTAssertEqual(encoded?["qe_poll_minutes"] as? Int, 1)
        XCTAssertEqual(encoded?["qe_auto_apply"] as? Bool, true)
        let categories = encoded?["categories"] as? [String: Bool]
        XCTAssertEqual(Set(categories?.keys.map { $0 } ?? []),
                       ["electricity_low", "electricity_guard", "course", "qe_activity", "qe_sign", "chingao"])
        XCTAssertEqual((encoded?["bark"] as? [String: String])?["device_key"], "k")
    }

    func testLegacyServerOmitsQePollingFields() throws {
        let overview = try JSONDecoder().decode(NotifyOverview.self, from: Data(legacyOverviewJSON.utf8))
        XCTAssertFalse(overview.settings.supportsQePolling)
        XCTAssertNil(overview.qe.nextPollDate)
        XCTAssertNil(overview.qe.pendingApplies)
        // 旧服务器拒收未知字段：没收到的键保存时也不能发
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(overview.settings)) as? [String: Any]
        XCTAssertEqual(Set(encoded?.keys.map { $0 } ?? []), ["bark", "categories", "course_lead_minutes"])
        XCTAssertNil(overview.settings.categories.courseSelect, "旧服务器没有选课类别：通知页不显示开关")
    }

    func testCourseSelectCategoryRoundTripsWhenServerHasIt() throws {
        let json = legacyOverviewJSON.replacingOccurrences(of: #""chingao":true}"#, with: #""chingao":true,"course_select":false}"#)
        let overview = try JSONDecoder().decode(NotifyOverview.self, from: Data(json.utf8))
        XCTAssertEqual(overview.settings.categories.courseSelect, false)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(overview.settings)) as? [String: Any]
        XCTAssertEqual((encoded?["categories"] as? [String: Bool])?["course_select"], false)
    }

    func testTestKindsMatchServer() {
        // 与服务端 api.TestKinds 一致（顺序即开发者页列表顺序）
        XCTAssertEqual(NotifyTestKind.allCases.map(\.rawValue), [
            "generic", "electricity_low", "electricity_guard", "course",
            "qe_activity", "qe_apply", "qe_sign_open", "qe_sign_due", "chingao_started", "chingao_result", "chingao_review",
            "course_select_success", "course_select_attention",
        ])
    }

    // MARK: - 课程上传

    @MainActor
    func testCourseSyncSkipsUnchangedInput() async throws {
        let defaults = UserDefaults(suiteName: "notify-sync-\(UUID().uuidString)")!
        let secure = InMemorySecureStore()
        defaults.set("https://guardian.example", forKey: "guardian_server_url")
        let session = GuardianManager.Session(
            serverURL: "https://guardian.example", studentId: "2023141460000", deviceId: "d",
            credential: "tok", expiresAt: Int64(Date().timeIntervalSince1970 * 1000) + 60 * 24 * 60 * 60 * 1000)
        await secure.write("guardian_session_v2", String(data: try JSONEncoder().encode(session), encoding: .utf8)!)
        StubURLProtocol.handler = { request in
            if request.url?.path == "/v1/notify/courses" {
                return (200, ["Content-Type": "application/json"], Data(#"{"ok":true,"count":0}"#.utf8))
            }
            return (200, ["Content-Type": "application/json"],
                    Data(#"{"active":false,"watch_configured":false,"credentials_set":true,"session_state":"idle","threshold":20}"#.utf8))
        }
        let manager = GuardianManager(secure: secure, defaults: defaults,
                                      session: URLSession(configuration: StubURLProtocol.makeConfig()))
        _ = await manager.client
        // 未打开的数据库 = 没有课表：照样上传空列表（清掉服务器上的旧课程）
        let database = DatabaseService()
        let first = await manager.syncCourseReminders(database: database)
        XCTAssertEqual(first, 0)
        let second = await manager.syncCourseReminders(database: database)
        XCTAssertNil(second, "输入不变时不重复上传")
        let forced = await manager.syncCourseReminders(database: database, force: true)
        XCTAssertEqual(forced, 0)

        let uploads = StubURLProtocol.recordedRequests.filter { $0.url.path == "/v1/notify/courses" }
        XCTAssertEqual(uploads.count, 2)
        XCTAssertEqual(uploads.first?.method, "PUT")
        let body = try JSONSerialization.jsonObject(with: uploads.first!.body) as? [String: Any]
        XCTAssertEqual((body?["entries"] as? [Any])?.count, 0)
        XCTAssertNotNil(body?["schedule_name"])
    }

    func testCourseFingerprintTracksInputOnly() {
        let session = GuardianManager.Session(serverURL: "https://g", studentId: "s", deviceId: "d", credential: "c", expiresAt: 0)
        let a = GuardianManager.courseFingerprint(session: session, config: autumn, courses: courses)
        XCTAssertEqual(a, GuardianManager.courseFingerprint(session: session, config: autumn, courses: courses))
        var edited = courses
        edited[0].location = "二教B202"
        XCTAssertNotEqual(a, GuardianManager.courseFingerprint(session: session, config: autumn, courses: edited))
        var other = session
        other.serverURL = "https://other"
        XCTAssertNotEqual(a, GuardianManager.courseFingerprint(session: other, config: autumn, courses: courses))
    }
}
