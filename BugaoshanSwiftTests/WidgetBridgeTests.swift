import XCTest
@testable import BugaoshanSwift

/// App → 小组件的数据镜像与深链（小组件侧解码见 CourseWidget/WidgetData.swift）
final class WidgetBridgeTests: XCTestCase {

    func testDeepLinkParsesDockId() {
        func route(_ string: String) -> AppRoute? {
            WidgetUpdateService.route(fromDeepLink: URL(string: string)!)
        }
        XCTAssertEqual(route("bugaoshan://open/exam_plan"), AppRoute(dockId: "exam_plan"))
        XCTAssertEqual(route("bugaoshan://open/course"), AppRoute(dockId: "course"))
        XCTAssertNil(route("bugaoshan://open"))
        XCTAssertNil(route("bugaoshan://other/course"))
        XCTAssertNil(route("https://open/course"))
    }

    /// 电费页深链带类型：小组件空调列进来直接展示空调；未知类型按照明（不带参数）处理
    func testDeepLinkParsesBalanceType() {
        func route(_ string: String) -> AppRoute? {
            WidgetUpdateService.route(fromDeepLink: URL(string: string)!)
        }
        XCTAssertEqual(route("bugaoshan://open/balance_query?type=2"),
                       AppRoute(dockId: "balance_query", balanceType: BalanceType.ac))
        XCTAssertEqual(route("bugaoshan://open/balance_query?type=1"),
                       AppRoute(dockId: "balance_query", balanceType: BalanceType.electric))
        XCTAssertEqual(route("bugaoshan://open/balance_query?type=9"), AppRoute(dockId: "balance_query"))
        XCTAssertEqual(route("bugaoshan://open/balance_query?type=ac"), AppRoute(dockId: "balance_query"))
    }

    /// 考表镜像只带小组件要用的字段（准考证号、提示不出 App），键序固定、内容不变字节不变
    func testExamSnapshotOmitsTicketAndIsStable() throws {
        let exam = ExamInfo(
            courseName: "高等数学", week: "18", date: "2027-01-08", weekday: "星期五",
            timeRange: "08:30-10:30", location: "一教A101", seatNumber: "23",
            ticketNumber: "T123456", tip: "带学生证"
        )
        let fetchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try XCTUnwrap(WidgetUpdateService.examSnapshotData([exam], fetchedAt: fetchedAt))
        XCTAssertEqual(WidgetUpdateService.examSnapshotData([exam], fetchedAt: fetchedAt), data)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["fetchedAt"] as? Double, 1_800_000_000)
        let exams = try XCTUnwrap(json["exams"] as? [[String: String]])
        XCTAssertEqual(exams, [[
            "courseName": "高等数学", "date": "2027-01-08", "timeRange": "08:30-10:30",
            "location": "一教A101", "seatNumber": "23",
        ]])
    }

    @MainActor
    func testExamStoreReportsChangesToWidgets() async {
        let suite = "exam-widget-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var published: [[ExamInfo]?] = []
        let store = ExamScheduleStore(defaults: defaults) { exams, _ in published.append(exams) }
        let exam = ExamInfo(
            courseName: "A", week: "", date: "2027-01-08", weekday: "", timeRange: "08:30-10:30",
            location: "", seatNumber: "", ticketNumber: "", tip: ""
        )

        // 首次归属账号先清空旧数据（nil），拉取成功后镜像，登出再清除
        await store.refresh(owner: "u1") { [exam] }
        store.clear()

        XCTAssertEqual(published, [nil, [exam], nil])
    }
}
