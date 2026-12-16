import XCTest
@testable import BugaoshanSwift

/// 抢课一轮的逻辑（CourseGrabEngine）与循环（CourseGrabCenter）：用内存里的「教务」模拟选课、退课与余量变化。
/// 守护服务器 internal/xkguard 的测试按同一组场景写，规则改一侧要同步另一侧
final class CourseGrabTests: XCTestCase {

    // MARK: - 一轮

    func testAlreadySelectedCountsAsSuccessWithoutSubmitting() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 0)]
        server.selected = [Self.chosen("A", "01")]
        let output = await round(server, [Self.target("A", ["01"])], plan: nil)
        XCTAssertEqual(output.targets[0].status, .succeeded(classId: "01", at: Self.now))
        XCTAssertEqual(output.succeeded, ["A"])
        XCTAssertEqual(server.events, ["query:A"])
    }

    func testNoSeatOnlyRecordsRemaining() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 0), Self.offered("A", "02", remaining: -3)]
        let output = await round(server, [Self.target("A", ["01", "02"])], plan: nil)
        XCTAssertEqual(output.targets[0].status, .active)
        XCTAssertEqual(output.targets[0].remaining, ["01": 0, "02": -3])
        XCTAssertEqual(output.targets[0].checkedAt, Self.now)
        XCTAssertEqual(server.events, ["query:A"])
        XCTAssertTrue(output.logs.isEmpty)
    }

    func testPicksFirstClassWithSeatInPriorityOrder() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 3), Self.offered("A", "02", remaining: 0),
                          Self.offered("A", "03", remaining: 1)]
        let output = await round(server, [Self.target("A", ["02", "03", "01"])], plan: "P")
        XCTAssertEqual(output.targets[0].status, .succeeded(classId: "03", at: Self.now))
        XCTAssertEqual(server.events, ["query:A", "submit:A_03", "query:A"])
        XCTAssertTrue(server.submittedForms[0].contains("fajhh=P&"))
        XCTAssertEqual(output.logs.last?.0, .success)
    }

    func testSwapDropsFirstThenSelects() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        server.selected = [Self.chosen("B", "05")]
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        let output = await round(server, [target], plan: nil)
        XCTAssertEqual(output.targets[0].status, .succeeded(classId: "01", at: Self.now))
        XCTAssertEqual(server.events, ["query:A", "drop:B_05", "query:B", "submit:A_01", "query:A"])
        XCTAssertEqual(server.selected.map(\.id), ["A_01"])
        XCTAssertTrue(output.logs.last?.1.contains("换课成功") == true)
    }

    func testSwapSkipsDropWhenOldCourseIsGone() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        _ = await round(server, [target], plan: nil)
        XCTAssertFalse(server.events.contains { $0.hasPrefix("drop:") })
    }

    func testSwapFailureSelectsOldCourseBack() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1), Self.offered("B", "05", remaining: 0)]
        server.selected = [Self.chosen("B", "05")]
        // 别人抢先：提交 A 时余量没了
        server.rejectSubmit["A_01"] = "课余量已满，选课失败"
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        let output = await round(server, [target], plan: nil)
        XCTAssertEqual(output.targets[0].status, .active)
        XCTAssertEqual(server.events, ["query:A", "drop:B_05", "query:B", "submit:A_01", "submit:B_05", "query:B"])
        XCTAssertEqual(server.selected.map(\.id), ["B_05"])
        XCTAssertTrue(output.logs.contains { $0.1.contains("已选回") })
    }

    func testSwapRollbackFailureStopsTarget() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        server.selected = [Self.chosen("B", "05")]
        server.rejectSubmit["A_01"] = "课余量已满，选课失败"
        server.rejectSubmit["B_05"] = "课余量已满，选课失败"
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        let output = await round(server, [target], plan: nil)
        guard case .needsAttention(let message) = output.targets[0].status else {
            return XCTFail("应停下：\(output.targets[0].status)")
        }
        XCTAssertTrue(message.contains("没能选回"))
        XCTAssertEqual(output.needsAttention, ["A"])
    }

    /// 用户中途停止抢课（循环被取消）：退掉的课照样选回来。假教务不看取消，选回时轮询结果的等待会看
    func testSwapRollbackSurvivesCancellation() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        server.selected = [Self.chosen("B", "05")]
        server.rejectSubmit["A_01"] = "课余量已满，选课失败"
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        let engine = CourseGrabEngine(selector: CourseSelector(
            api: server, ocr: { _ in "ab12" }, sleep: { _ in try Task.checkCancellation() }))
        let task = Task { await engine.round([target], planNumber: nil, now: { Self.now }) }
        task.cancel()
        let output = await task.value
        XCTAssertEqual(output.targets[0].status, .active, "\(output.logs.map(\.1))")
        XCTAssertEqual(server.selected.map(\.id), ["B_05"])
    }

    func testDropRejectedStopsTargetWithoutSubmitting() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        server.selected = [Self.chosen("B", "05")]
        server.rejectDrop = "该课程不允许退课"
        var target = Self.target("A", ["01"])
        target.dropFirst = ClassRef(courseId: "B", classId: "05", term: Self.term, name: "B")
        let output = await round(server, [target], plan: nil)
        XCTAssertEqual(output.targets[0].status, .needsAttention("退掉「B」失败：该课程不允许退课"))
        XCTAssertFalse(server.events.contains { $0.hasPrefix("submit:") })
    }

    func testPermanentRejectionStopsTarget() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 2)]
        server.rejectSubmit["A_01"] = "与已选课程上课时间冲突"
        let output = await round(server, [Self.target("A", ["01"])], plan: nil)
        XCTAssertEqual(output.targets[0].status, .needsAttention("与已选课程上课时间冲突"))
    }

    func testRetryableRejectionKeepsTargetActive() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 2)]
        server.rejectSubmit["A_01"] = "课余量已满，选课失败"
        let output = await round(server, [Self.target("A", ["01"])], plan: nil)
        XCTAssertEqual(output.targets[0].status, .active)
        XCTAssertEqual(output.logs.last?.0, .warning)
    }

    func testClosedStopsRoundBeforeLaterTargets() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1), Self.offered("C", "01", remaining: 1)]
        server.phases = [.closed(notice: "对不起，当前为非选课阶段！")]
        let output = await round(server, [Self.target("A", ["01"]), Self.target("C", ["01"])], plan: nil)
        XCTAssertEqual(output.closedNotice, "对不起，当前为非选课阶段！")
        XCTAssertEqual(server.events, ["query:A"])
        XCTAssertEqual(output.targets.map(\.status), [.active, .active])
    }

    func testErrorKeepsEarlierProgress() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 0)]
        server.queryErrors["C"] = SCUError.rateLimited
        let output = await round(server, [Self.target("A", ["01"]), Self.target("C", ["01"])], plan: nil)
        XCTAssertEqual(output.targets[0].remaining, ["01": 0])
        XCTAssertEqual(output.error as? SCUError, .rateLimited)
    }

    func testSkipsInactiveTargetsAndPicksUpPlanNumber() async {
        let server = GrabFakeServer()
        server.selected = [Self.chosen("Z", "01")]
        var done = Self.target("A", ["01"])
        done.status = .needsAttention("x")
        let output = await round(server, [done, Self.target("C", ["01"])], plan: nil)
        XCTAssertEqual(server.events, ["query:C"])
        XCTAssertEqual(output.planNumber, "202500000000")
    }

    func testPacing() {
        XCTAssertEqual(GrabPacing.clamp(0.1), 0.5)
        XCTAssertEqual(GrabPacing.clamp(60), 10)
        XCTAssertEqual(GrabPacing.backoff(after: nil, interval: 0.5), 2)
        XCTAssertEqual(GrabPacing.backoff(after: nil, interval: 5), 10)
        XCTAssertEqual(GrabPacing.backoff(after: 16, interval: 1), 30)
        XCTAssertEqual(GrabPacing.backoff(after: 30, interval: 1), 30)
    }

    // MARK: - 循环

    @MainActor
    func testLoopStopsAfterEverythingIsSelected() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        let (center, recorder) = makeCenter(server)
        center.upsert(Self.target("A", ["01"]))
        center.start()
        await waitUntilStopped(center)
        XCTAssertEqual(center.targets[0].status.isActive, false)
        XCTAssertEqual(recorder.awake, [true, false])
        XCTAssertEqual(center.phase, .idle)
        XCTAssertTrue(center.log.contains { $0.kind == .success })
        XCTAssertTrue(center.log.last?.text.contains("都处理完了") == true)
    }

    @MainActor
    func testLoopBacksOffOnRateLimitAndRecovers() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 0)]
        server.queryErrorSequence = [SCUError.rateLimited, SCUError.rateLimited, SCUError.rateLimited]
        let (center, recorder) = makeCenter(server)
        center.upsert(Self.target("A", ["01"]))
        center.setInterval(1)
        // 第 6 次查询起放出名额
        server.onQuery = { count in if count >= 6 { server.classes[0].remaining = 1 } }
        center.start()
        await waitUntilStopped(center)
        XCTAssertEqual(Array(recorder.delays.prefix(5)), [2, 4, 8, 1, 1])
        // 同一句话合并
        XCTAssertEqual(center.log.first { $0.kind == .warning }?.count, 3)
    }

    @MainActor
    func testLoopStopsAfterRepeatedAuthFailures() async {
        let server = GrabFakeServer()
        server.queryErrorSequence = Array(repeating: SCUError.unauthenticated(), count: 5)
        let (center, recorder) = makeCenter(server)
        center.upsert(Self.target("A", ["01"]))
        center.start()
        await waitUntilStopped(center)
        XCTAssertEqual(recorder.delays, [2, 4])
        XCTAssertTrue(center.log.last?.text.contains("登录失效") == true)
        XCTAssertEqual(center.targets[0].status, .active)
    }

    @MainActor
    func testLoopWaitsWhileClosedThenContinues() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 1)]
        server.phases = [.closed(notice: "对不起，当前为非选课阶段！"), .closed(notice: "对不起，当前为非选课阶段！")]
        let (center, recorder) = makeCenter(server)
        center.upsert(Self.target("A", ["01"]))
        center.start()
        await waitUntilStopped(center)
        XCTAssertEqual(Array(recorder.delays.prefix(2)), [GrabPacing.closedCheckInterval, GrabPacing.closedCheckInterval])
        XCTAssertTrue(center.log.contains { $0.text.contains("选课已开放") })
        XCTAssertFalse(center.targets[0].status.isActive)
    }

    @MainActor
    func testEditsDuringRoundSurviveAndStopKeepsQueue() async {
        let server = GrabFakeServer()
        server.classes = [Self.offered("A", "01", remaining: 0)]
        let (center, _) = makeCenter(server)
        center.upsert(Self.target("A", ["01"]))
        center.start()
        var edited = Self.target("A", ["02", "01", "02"])
        edited.name = "改过的名字"
        center.upsert(edited)
        for _ in 0..<50 { await Task.yield() }
        center.stop()
        XCTAssertEqual(center.targets[0].classIds, ["02", "01"])
        XCTAssertEqual(center.targets[0].name, "改过的名字")
        XCTAssertFalse(center.isRunning)
        XCTAssertEqual(center.log.last?.text, "已停止抢课")
    }

    @MainActor
    func testPersistsPerAccountAndResets() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PageSnapshotCache(directory: directory)
        let server = GrabFakeServer()
        let first = CourseGrabCenter(api: server, ocr: { _ in "ab12" }, cache: cache, observeLifecycle: false)
        first.accountChanged(to: "u1")
        first.upsert(Self.target("A", ["01"]))
        first.setInterval(3)

        let second = CourseGrabCenter(api: server, ocr: { _ in "ab12" }, cache: cache, observeLifecycle: false)
        second.loadIfNeeded(viewer: "u1")
        XCTAssertEqual(second.targets.map(\.courseId), ["A"])
        XCTAssertEqual(second.interval, 3)

        let other = CourseGrabCenter(api: server, ocr: { _ in "ab12" }, cache: cache, observeLifecycle: false)
        other.loadIfNeeded(viewer: "u2")
        XCTAssertTrue(other.targets.isEmpty)

        second.accountChanged(to: "u2")
        XCTAssertTrue(second.targets.isEmpty)
        XCTAssertEqual(second.interval, GrabPacing.defaultInterval)
    }

    // MARK: - 工具

    private static let term = "2026-2027-2-1"
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func round(_ server: GrabFakeServer, _ targets: [GrabTarget], plan: String?) async -> CourseGrabEngine.RoundOutput {
        let engine = CourseGrabEngine(selector: CourseSelector(api: server, ocr: { _ in "ab12" }, sleep: { _ in }))
        return await engine.round(targets, planNumber: plan, now: { Self.now })
    }

    @MainActor
    private func makeCenter(_ server: GrabFakeServer) -> (CourseGrabCenter, LoopRecorder) {
        let recorder = LoopRecorder()
        let center = CourseGrabCenter(
            api: server, ocr: { _ in "ab12" }, cache: nil,
            setScreenAwake: { recorder.setAwake($0) },
            sleep: { seconds in
                recorder.record(seconds)
                await Task.yield()
            },
            selectorSleep: { _ in },
            observeLifecycle: false)
        return (center, recorder)
    }

    @MainActor
    private func waitUntilStopped(_ center: CourseGrabCenter, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<5000 where center.isRunning {
            await Task.yield()
        }
        XCTAssertFalse(center.isRunning, "循环没有停下", file: file, line: line)
        center.stop()
    }

    private static func target(_ courseId: String, _ classIds: [String]) -> GrabTarget {
        GrabTarget(courseId: courseId, term: term, name: courseId, classIds: classIds)
    }

    fileprivate static func offered(_ courseId: String, _ classId: String, remaining: Int) -> OfferedClass {
        OfferedClass(courseId: courseId, classId: classId, term: term, name: courseId, credits: 2, teacher: "",
                     department: "", category: "", examType: "", campus: "", remaining: remaining, capacity: 50,
                     modeCode: "01", modeName: "直选式", restriction: "", sessions: [])
    }

    fileprivate static func chosen(_ courseId: String, _ classId: String) -> SelectedCourse {
        SelectedCourse(courseId: courseId, classId: classId, term: term, name: courseId, teacher: "", credits: 2,
                       property: "任选", statusCode: "001", statusName: "选中", planNumber: "202500000000")
    }
}

/// 记录循环里的等待时长与屏幕常亮开关（sleep 闭包不在主线程上调用）
private final class LoopRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var awakeStorage: [Bool] = []
    private var delayStorage: [Double] = []

    var awake: [Bool] { lock.withLock { awakeStorage } }
    var delays: [Double] { lock.withLock { delayStorage } }

    func setAwake(_ value: Bool) { lock.withLock { awakeStorage.append(value) } }
    func record(_ seconds: Double) { lock.withLock { delayStorage.append(seconds) } }
}

/// 内存里的「教务」：查询、选课、退课都改同一份数据；可按课程号安排拒绝与错误
final class GrabFakeServer: CourseSelectAPI, @unchecked Sendable {
    private let lock = NSLock()

    var classes: [OfferedClass] = []
    var selected: [SelectedCourse] = []
    /// 依次返回的首页状态（用完后为开放）
    var phases: [CourseSelectPhase] = []
    /// 课堂 id → 拒绝文案
    var rejectSubmit: [String: String] = [:]
    var rejectDrop: String?
    /// 课程号 → 查询时抛出的错误
    var queryErrors: [String: Error] = [:]
    /// 依次抛出的查询错误（用完后正常）
    var queryErrorSequence: [Error] = []
    /// 每次查询前调用（参数：第几次查询）
    var onQuery: (@Sendable (Int) -> Void)?

    private(set) var events: [String] = []
    private(set) var submittedForms: [String] = []
    private var queryCount = 0

    func fetchPhase() async throws -> CourseSelectPhase {
        lock.withLock { phases.isEmpty ? .open(token: "tok", planNumber: nil) : phases.removeFirst() }
    }

    func fetchDropPhase() async throws -> CourseSelectPhase {
        .open(token: "dropTok", planNumber: nil)
    }

    func queryCourses(keyword: String) async throws -> CourseListResult {
        let (count, hook) = lock.withLock { () -> (Int, (@Sendable (Int) -> Void)?) in
            queryCount += 1
            return (queryCount, onQuery)
        }
        hook?(count)
        return try lock.withLock {
            events.append("query:\(keyword)")
            if !queryErrorSequence.isEmpty { throw queryErrorSequence.removeFirst() }
            if let error = queryErrors[keyword] { throw error }
            return CourseListResult(classes: classes.filter { $0.courseId == keyword }, selected: selected)
        }
    }

    func fetchCaptcha() async throws -> Data { Data([0]) }

    func submit(form: String) async throws -> SubmitResponse {
        lock.withLock {
            submittedForms.append(form)
            let kcIds = Self.field("kcIds", in: form) ?? ""
            let parts = kcIds.split(separator: "_").map(String.init)
            let id = "\(parts[0])_\(parts[1])"
            events.append("submit:\(id)")
            if let message = rejectSubmit[id] { return .rejected(message: message) }
            selected.append(CourseGrabTests.chosen(parts[0], parts[1]))
            if let index = classes.firstIndex(where: { $0.id == id }) { classes[index].remaining -= 1 }
            return .accepted(redisKey: "k")
        }
    }

    func queryResult(redisKey: String, courseCount: Int) async throws -> SelectResultStatus {
        SelectResultStatus(isFinished: true, messages: [])
    }

    func drop(form: String) async throws -> DropResponse {
        lock.withLock {
            let id = "\(Self.field("kch", in: form) ?? "")_\(Self.field("kxh", in: form) ?? "")"
            events.append("drop:\(id)")
            if let message = rejectDrop { return DropResponse(ok: false, message: message) }
            selected.removeAll { $0.id == id }
            return DropResponse(ok: true, message: "")
        }
    }

    private static func field(_ name: String, in form: String) -> String? {
        form.split(separator: "&").lazy
            .map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
            .first { $0.first == name }
            .map { ($0.count > 1 ? $0[1] : "").removingPercentEncoding ?? "" }
    }
}
