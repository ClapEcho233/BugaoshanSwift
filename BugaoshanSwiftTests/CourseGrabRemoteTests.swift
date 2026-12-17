import XCTest
@testable import BugaoshanSwift

/// 守护服务器抢课（/v1/xk）：字段映射与 CourseGrabCenter 和服务器的同步（服务器是队列的准）。
/// 字段与服务端 internal/xkguard 一致，改一侧同步另一侧
@MainActor
final class CourseGrabRemoteTests: XCTestCase {

    private static let term = "2026-2027-2-1"

    // MARK: - 字段

    func testTargetEncodingMatchesServerFields() throws {
        var target = GrabTarget(courseId: "304010030", term: Self.term, name: "计算机网络", classIds: ["01", "03"])
        target.dropFirst = ClassRef(courseId: "304010030", classId: "02", term: Self.term, name: "计算机网络")
        target.remaining = ["01": 0]
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RemoteGrabTarget(target))) as? [String: Any])
        XCTAssertEqual(json["course_id"] as? String, "304010030")
        XCTAssertEqual(json["class_ids"] as? [String], ["01", "03"])
        XCTAssertEqual((json["drop_first"] as? [String: Any])?["class_id"] as? String, "02")
        XCTAssertEqual(json["status"] as? String, "active")
        XCTAssertNil(json["remaining"], "余量由服务器写，不上传")

        target.status = .needsAttention("冲突")
        let attention = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RemoteGrabTarget(target))) as? [String: Any])
        XCTAssertEqual(attention["status"] as? String, "needs_attention")
        XCTAssertEqual(attention["attention"] as? String, "冲突")
    }

    /// 1.10 镜像队列为空时的真实回包（线上 81 字节）：targets 是 null，不能整体解析失败
    func testDecodesNullArraysAsEmpty() throws {
        let body = #"{"running":false,"interval":1,"targets":null,"phase":"idle","rounds":0,"log":[]}"#
        let status = try JSONDecoder().decode(RemoteGrabStatus.self, from: Data(body.utf8))
        XCTAssertTrue(status.targets.isEmpty)
        XCTAssertTrue(status.log.isEmpty)
        XCTAssertEqual(status.phase, "idle")

        let missing = #"{"running":false,"interval":1,"phase":"idle","log":null,"#
            + #""targets":[{"course_id":"304010030","term":"2026-2027-2-1","name":"计算机网络","class_ids":null,"status":"active"}]}"#
        let decoded = try JSONDecoder().decode(RemoteGrabStatus.self, from: Data(missing.utf8))
        XCTAssertTrue(decoded.log.isEmpty)
        XCTAssertEqual(decoded.rounds, 0)
        XCTAssertEqual(decoded.targets.first?.classIds, [])
    }

    func testDecodesServerStatus() throws {
        let body = """
        {"running":true,"interval":1,"phase":"backoff","phase_text":"教务提示「请勿频繁刷新」","backoff_seconds":4,
         "rounds":12,"last_round_at":1800000000000,
         "targets":[{"course_id":"304010030","term":"2026-2027-2-1","name":"计算机网络","class_ids":["01"],
                     "status":"succeeded","succeeded_class_id":"01","succeeded_at":1800000001000,
                     "remaining":{"01":0},"checked_at":1800000000500}],
         "selected":[{"course_id":"304010030","class_id":"01","term":"2026-2027-2-1","name":"计算机网络","teacher":"",
                      "credits":3,"property":"必修","status_code":"008","status_name":"拟选","plan_number":"P"}],
         "log":[{"id":2,"at":1800000001000,"kind":"success","text":"选上","count":1},
                {"id":1,"at":1800000000000,"kind":"warning","text":"限流","count":3}]}
        """
        let status = try JSONDecoder().decode(RemoteGrabStatus.self, from: Data(body.utf8))
        let target = status.targets[0].target
        XCTAssertEqual(target.status, .succeeded(classId: "01", at: Date(timeIntervalSince1970: 1_800_000_001)))
        XCTAssertEqual(target.remaining, ["01": 0])
        XCTAssertEqual(status.selected?.first?.course.statusName, "拟选")
        let entries = status.log.map(\.entry)
        XCTAssertEqual(entries[1].kind, .warning)
        XCTAssertEqual(entries[1].count, 3)
        XCTAssertEqual(entries[0].id, status.log[0].entry.id, "同一条服务器日志映射成同一个 id")
        XCTAssertNotEqual(entries[0].id, entries[1].id)
    }

    // MARK: - 同步

    private func makeCenter(_ remote: FakeGrabRemote?) -> CourseGrabCenter {
        CourseGrabCenter(api: FakeCourseSelectAPI(), ocr: { _ in "ab12" }, cache: nil, remote: { remote })
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<5000 where !condition() {
            await Task.yield()
        }
        XCTAssertTrue(condition(), "等待超时", file: file, line: line)
    }

    private func target(_ courseId: String, _ classIds: [String]) -> GrabTarget {
        GrabTarget(courseId: courseId, term: Self.term, name: courseId, classIds: classIds)
    }

    func testFirstSyncAdoptsServerQueue() async {
        let remote = FakeGrabRemote()
        remote.seed([RemoteGrabTarget(target("B1", ["05"]))], running: true, interval: 2)
        let center = makeCenter(remote)
        XCTAssertFalse(center.synced)
        await center.refreshRemote()
        XCTAssertTrue(center.synced)
        XCTAssertEqual(center.targets.map(\.courseId), ["B1"])
        XCTAssertEqual(center.interval, 2)
        XCTAssertTrue(center.isRunning)
        XCTAssertEqual(center.phase, .running)
        XCTAssertTrue(remote.puts.isEmpty, "服务器是准：没有本地改动时不上传")
    }

    func testEditsBeforeFirstSyncWaitForServerState() async {
        let remote = FakeGrabRemote()
        remote.seed([RemoteGrabTarget(target("B1", ["05"]))], running: true)
        let center = makeCenter(remote)
        center.upsert(target("A1", ["01"]))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(remote.puts.isEmpty, "还不知道服务器在不在抢，不上传（否则会把正在跑的抢课停掉）")
        center.start()
        XCTAssertFalse(center.isRunning, "同步前不能开始")

        await center.refreshRemote()
        await waitFor { remote.puts.count == 1 }
        XCTAssertEqual(remote.puts[0].targets.map(\.courseId), ["A1"])
        XCTAssertTrue(remote.puts[0].running, "带上服务器此刻的开关")
    }

    func testStartStopAndServerProgress() async {
        let remote = FakeGrabRemote()
        let center = makeCenter(remote)
        await center.refreshRemote()
        center.upsert(target("A1", ["01", "02"]))
        center.setInterval(2)
        await waitFor { remote.puts.count == 2 }
        XCTAssertEqual(remote.puts[1].targets.map(\.courseId), ["A1"])
        XCTAssertEqual(remote.puts[1].interval, 2)
        XCTAssertFalse(remote.puts[1].running)

        center.start()
        XCTAssertTrue(center.isRunning)
        await waitFor { remote.puts.count == 3 }
        XCTAssertTrue(remote.puts[2].running)

        // 服务器抢到了
        remote.finish("A1", classId: "02")
        await center.refreshRemote()
        XCTAssertEqual(center.targets[0].status, .succeeded(classId: "02", at: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(center.targets[0].remaining, ["02": 0])
        XCTAssertFalse(center.isRunning)
        XCTAssertEqual(center.displayLog.last?.text, "队列里的课都处理完了，已停止")
        XCTAssertEqual(center.phase, .idle)
    }

    func testEditsWhileRequestInFlightAreNotOverwritten() async {
        let remote = FakeGrabRemote()
        let center = makeCenter(remote)
        await center.refreshRemote()
        center.upsert(target("A1", ["01"]))
        await waitFor { remote.puts.count == 1 }
        // 优先级改了之后才回来的旧状态不覆盖队列
        center.upsert(target("A1", ["02", "01"]))
        await center.refreshRemote()
        XCTAssertEqual(center.targets[0].classIds, ["02", "01"])
        await waitFor { remote.puts.count == 2 }
        XCTAssertEqual(remote.puts[1].targets[0].classIds, ["02", "01"])
        await center.refreshRemote()
        XCTAssertEqual(center.targets[0].classIds, ["02", "01"])
    }

    func testFailedUploadIsRetriedAndNotOverwritten() async {
        let remote = FakeGrabRemote()
        let center = makeCenter(remote)
        await center.refreshRemote()
        remote.failPuts = true
        center.upsert(target("A1", ["01"]))
        await waitFor { center.remoteError != nil }
        XCTAssertEqual(center.targets.map(\.courseId), ["A1"], "传不上去的改动留在本机")

        remote.failPuts = false
        await center.refreshRemote()
        XCTAssertEqual(center.targets.map(\.courseId), ["A1"], "服务器的旧队列不覆盖没传上去的改动")
        await waitFor { remote.puts.contains { $0.targets.map(\.courseId) == ["A1"] } }
        await waitFor { center.remoteError == nil }
    }

    func testFailedStartRevertsButton() async {
        let remote = FakeGrabRemote()
        let center = makeCenter(remote)
        await center.refreshRemote()
        center.upsert(target("A1", ["01"]))
        await waitFor { remote.puts.count == 1 }
        remote.failPuts = true
        center.start()
        XCTAssertTrue(center.isRunning)
        await waitFor { !center.isRunning }
        XCTAssertNotNil(center.remoteError)
    }

    func testWithoutGuardianStaysUnsynced() async {
        let center = makeCenter(nil)
        center.upsert(target("A1", ["01"]))
        await center.refreshRemote()
        XCTAssertFalse(center.synced)
        XCTAssertNil(center.remoteError, "没连守护时页面另有提示，不报同步错误")
        center.start()
        XCTAssertFalse(center.isRunning)
        XCTAssertEqual(center.targets.map(\.courseId), ["A1"])
    }
}

/// 内存里的守护服务器 /v1/xk
final class FakeGrabRemote: CourseGrabRemote, @unchecked Sendable {
    struct Put {
        var targets: [GrabTarget]
        var interval: Double
        var running: Bool
    }

    private let lock = NSLock()
    private var running = false
    private var interval: Double = 1
    private var targets: [RemoteGrabTarget] = []
    private var log: [RemoteGrabLog] = []
    private var putStorage: [Put] = []
    private var failStorage = false

    var puts: [Put] { lock.withLock { putStorage } }
    /// 上传返回错误（GET 照常）
    var failPuts: Bool {
        get { lock.withLock { failStorage } }
        set { lock.withLock { failStorage = newValue } }
    }

    func seed(_ targets: [RemoteGrabTarget], running: Bool, interval: Double = 1) {
        lock.withLock {
            self.targets = targets
            self.running = running
            self.interval = interval
        }
    }

    /// 模拟服务器抢到这门课、队列处理完后停止
    func finish(_ courseId: String, classId: String) {
        lock.withLock {
            for index in targets.indices where targets[index].courseId == courseId {
                targets[index].status = "succeeded"
                targets[index].succeededClassId = classId
                targets[index].succeededAt = 1_800_000_000_000
                targets[index].remaining = [classId: 0]
            }
            running = false
            log.insert(RemoteGrabLog(id: Int64(log.count + 1), at: 1_800_000_000_000, kind: "info",
                                     text: "队列里的课都处理完了，已停止", count: 1), at: 0)
        }
    }

    private func status() -> RemoteGrabStatus {
        RemoteGrabStatus(running: running, interval: interval, targets: targets,
                         phase: running ? "running" : "idle", phaseText: nil, backoffSeconds: nil,
                         rounds: 0, lastRoundAt: nil, selected: nil, log: log)
    }

    func courseGrabStatus() async throws -> RemoteGrabStatus {
        lock.withLock { status() }
    }

    func updateCourseGrab(targets: [GrabTarget], interval: Double, running: Bool) async throws -> RemoteGrabStatus {
        try lock.withLock {
            if failStorage { throw SCUError.service("服务器出错", statusCode: 500) }
            putStorage.append(Put(targets: targets, interval: interval, running: running))
            self.targets = targets.map(RemoteGrabTarget.init)
            self.interval = interval
            self.running = running
            return status()
        }
    }

    func clearCourseGrabLog() async throws -> RemoteGrabStatus {
        lock.withLock {
            log = []
            return status()
        }
    }
}
