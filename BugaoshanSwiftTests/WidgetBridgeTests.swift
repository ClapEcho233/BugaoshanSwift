import XCTest
@testable import BugaoshanSwift

/// App → 小组件的数据镜像与深链（小组件侧解码见 CourseWidget/WidgetData.swift）
final class WidgetBridgeTests: XCTestCase {

    func testDeepLinkParsesDockId() {
        XCTAssertEqual(WidgetUpdateService.dockId(fromDeepLink: URL(string: "bugaoshan://open/exam_plan")!), "exam_plan")
        XCTAssertEqual(WidgetUpdateService.dockId(fromDeepLink: URL(string: "bugaoshan://open/course")!), "course")
        XCTAssertNil(WidgetUpdateService.dockId(fromDeepLink: URL(string: "bugaoshan://open")!))
        XCTAssertNil(WidgetUpdateService.dockId(fromDeepLink: URL(string: "bugaoshan://other/course")!))
        XCTAssertNil(WidgetUpdateService.dockId(fromDeepLink: URL(string: "https://open/course")!))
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
