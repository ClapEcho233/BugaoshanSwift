import XCTest
@testable import BugaoshanSwift

/// 页面本地快照（成绩 / 计划完成度 / 体测）：读写往返、按账号隔离、登出清空、坏文件自愈
final class PageSnapshotCacheTests: XCTestCase {

    private var directory: URL!
    private var cache: PageSnapshotCache!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-snapshots-\(UUID().uuidString)", isDirectory: true)
        cache = PageSnapshotCache(directory: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func sampleItem(_ name: String) -> SchemeScoreItem {
        SchemeScoreItem(
            courseName: name, englishCourseName: nil, courseAttributeName: "必修", credit: "3",
            cj: "92", courseScore: 92, gradePointScore: 4, gradeName: "A",
            academicYearCode: "2026-2027", termName: "秋")
    }

    func testRoundTripKeepsValueOwnerAndTime() throws {
        let groups = [PassingScoreGroup(label: "2026-2027 秋", items: [sampleItem("概率统计")])]
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        cache.write(groups, for: .grades, owner: "2023141460001", at: time)

        let snapshot = try XCTUnwrap(cache.read(.grades, as: [PassingScoreGroup].self))
        XCTAssertEqual(snapshot.value, groups)
        XCTAssertEqual(snapshot.owner, "2023141460001")
        XCTAssertEqual(snapshot.fetchedAt, time)
        // 其他键互不影响
        XCTAssertNil(cache.read(.fitness, as: [String: FitnessApiService.FitnessScore].self))
    }

    func testPlanCompletionAndFitnessModelsRoundTrip() throws {
        let node = PlanCompletionNode.fromJson([
            "id": "1", "pId": "0", "flagId": "x", "flagType": "kch",
            "name": "[304112010]新生研讨课[1学分,2023-2024学年秋](必修,96.0(20240107))",
            "sfwc": "否", "yxxf": "", "zsxf": "",
        ])
        let plans = [PlanCompletionPlan(id: "", name: "网络空间安全", nodes: [node])]
        cache.write(plans, for: .planCompletion, owner: nil)
        XCTAssertEqual(cache.read(.planCompletion, as: [PlanCompletionPlan].self)?.value, plans)

        let score = FitnessApiService.FitnessScore.fromJson(["total_score": 81.5, "total_grade": "良好", "sex": "男"])
        cache.write(["2026": score], for: .fitness, owner: "a")
        XCTAssertEqual(cache.read(.fitness, as: [String: FitnessApiService.FitnessScore].self)?.value, ["2026": score])
    }

    func testReadHidesSnapshotOfAnotherKnownAccount() {
        cache.write([sampleItem("A")], for: .grades, owner: "alice")
        // 已知当前账号且不同：不返回
        XCTAssertNil(cache.read(.grades, as: [SchemeScoreItem].self, viewer: "bob"))
        // 同一账号、或当前账号尚未恢复出来（nil）：返回
        XCTAssertNotNil(cache.read(.grades, as: [SchemeScoreItem].self, viewer: "alice"))
        XCTAssertNotNil(cache.read(.grades, as: [SchemeScoreItem].self, viewer: nil))
    }

    func testRemoveSnapshotsNotOwnedByKeepsOnlyExactOwner() {
        cache.write([sampleItem("A")], for: .grades, owner: "alice")
        cache.write([String: FitnessApiService.FitnessScore](), for: .fitness, owner: "bob")
        cache.write([PlanCompletionPlan](), for: .planCompletion, owner: nil)

        cache.removeSnapshots(notOwnedBy: "alice")

        XCTAssertNotNil(cache.read(.grades, as: [SchemeScoreItem].self))
        XCTAssertNil(cache.read(.fitness, as: [String: FitnessApiService.FitnessScore].self))
        XCTAssertNil(cache.read(.planCompletion, as: [PlanCompletionPlan].self))
    }

    func testRemoveAllClearsEverything() {
        cache.write([sampleItem("A")], for: .grades, owner: "alice")
        cache.write([PlanCompletionPlan](), for: .planCompletion, owner: "alice")
        cache.removeAll()
        XCTAssertNil(cache.read(.grades, as: [SchemeScoreItem].self))
        XCTAssertNil(cache.read(.planCompletion, as: [PlanCompletionPlan].self))
    }

    func testUndecodableFileIsTreatedAsMissingAndDeleted() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("grades.json")
        try Data(#"{"owner":"alice","fetchedAt":1,"value":{"old":"shape"}}"#.utf8).write(to: url)

        XCTAssertNil(cache.read(.grades, as: [SchemeScoreItem].self))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testStaleness() {
        let now = Date()
        let snapshot = PageSnapshotCache.Snapshot(owner: nil, fetchedAt: now.addingTimeInterval(-120), value: 1)
        XCTAssertTrue(snapshot.isStale(after: 60, now: now))
        XCTAssertFalse(snapshot.isStale(after: 300, now: now))
    }

    func testSnapshotTimeTextShowsDateOnlyForOtherDays() {
        let now = BeijingTime.date(year: 2026, month: 11, day: 9, hour: 15, minute: 0)
        let today = BeijingTime.date(year: 2026, month: 11, day: 9, hour: 10, minute: 32)
        let yesterday = BeijingTime.date(year: 2026, month: 11, day: 8, hour: 23, minute: 5)
        XCTAssertEqual(SnapshotTimeSection.timeText(today, now: now), "10:32")
        let text = SnapshotTimeSection.timeText(yesterday, now: now)
        XCTAssertTrue(text.hasSuffix(" 23:05"), text)
        XCTAssertTrue(text.contains("8"), text)
    }
}
