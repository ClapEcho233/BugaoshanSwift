import XCTest
@testable import BugaoshanSwift

/// 抢课队列的本机部分：查询间隔与快照（按账号保存、登出清空、没传上去的改动下次重传）。
/// 抢课规则只在守护服务器上（Go `internal/xkguard` 的测试）；与服务器的同步见 `CourseGrabRemoteTests`
@MainActor
final class CourseGrabTests: XCTestCase {

    func testPacing() {
        XCTAssertEqual(GrabPacing.clamp(0.1), 0.5)
        XCTAssertEqual(GrabPacing.clamp(60), 10)
        XCTAssertEqual(GrabPacing.clamp(2), 2)
        XCTAssertTrue(GrabPacing.intervals.contains(GrabPacing.defaultInterval))
    }

    func testPersistsPerAccountAndResets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PageSnapshotCache(directory: directory)
        func center(_ remote: FakeGrabRemote? = nil) -> CourseGrabCenter {
            CourseGrabCenter(api: FakeCourseSelectAPI(), ocr: { _ in "ab12" }, cache: cache, remote: { remote })
        }

        // 没连守护时也能编辑：改动存进快照，标记待上传
        let first = center()
        first.accountChanged(to: "u1")
        first.upsert(Self.target("A", ["01"]))
        first.setInterval(3)

        let other = center()
        other.loadIfNeeded(viewer: "u2")
        XCTAssertTrue(other.targets.isEmpty)

        // 连上之后第一次同步把待上传的队列传上去（带上服务器此刻的开关）
        let remote = FakeGrabRemote()
        let second = center(remote)
        second.loadIfNeeded(viewer: "u1")
        XCTAssertEqual(second.targets.map(\.courseId), ["A"])
        XCTAssertEqual(second.interval, 3)
        await second.refreshRemote()
        await waitFor { remote.puts.count == 1 }
        XCTAssertEqual(remote.puts[0].targets.map(\.courseId), ["A"])
        XCTAssertEqual(remote.puts[0].interval, 3)
        XCTAssertFalse(remote.puts[0].running)

        second.accountChanged(to: "u2")
        XCTAssertTrue(second.targets.isEmpty)
        XCTAssertFalse(second.synced)
        XCTAssertEqual(second.interval, GrabPacing.defaultInterval)
    }

    static func target(_ courseId: String, _ classIds: [String]) -> GrabTarget {
        GrabTarget(courseId: courseId, term: "2026-2027-2-1", name: courseId, classIds: classIds)
    }

    func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<5000 where !condition() {
            await Task.yield()
        }
        XCTAssertTrue(condition(), "等待超时", file: file, line: line)
    }
}
