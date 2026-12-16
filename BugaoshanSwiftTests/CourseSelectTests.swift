import XCTest
@testable import BugaoshanSwift

/// 选课协议层：解析（2026-12-15 真实回包脱敏 fixture）、编码、失败分类、组合操作。
/// 期望值与守护服务器 internal/zhjw 的 Go 测试同一组，改一侧同步另一侧
final class CourseSelectTests: XCTestCase {

    private func fixture(_ name: String, _ ext: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: name, withExtension: ext))
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 课程列表

    func testParsesSearchByCourseId() throws {
        let result = try CourseSelectParser.courseList(try fixture("course_select_search", "json"))
        XCTAssertEqual(result.classes.count, 5)
        XCTAssertTrue(result.classes.allSatisfy { $0.courseId == "314003030" && $0.term == "2026-2027-2-1" })
        XCTAssertEqual(result.classes.map(\.classId).prefix(3), ["01", "02", "03"])

        let first = result.classes[0]
        XCTAssertEqual(first.name, "应用密码学")
        XCTAssertEqual(first.teacher, "赵亮*")
        XCTAssertEqual(first.credits, 3)
        XCTAssertEqual(first.remaining, 3)
        XCTAssertEqual(first.capacity, 17)
        XCTAssertEqual(first.modeCode, "02")
        XCTAssertEqual(first.modeName, "志愿式")
        XCTAssertFalse(first.isDirect)
        XCTAssertTrue(first.hasSeat)
        XCTAssertEqual(first.department, "网安学院")
        XCTAssertEqual(first.category, "")
        XCTAssertEqual(first.examType, "")
        XCTAssertEqual(first.campus, "江安")
        XCTAssertEqual(first.restriction, "允许院系专业： 网络空间安全学院信息与计算科学（网络空间安全方向）（强基计划）\n允许修读类型 主修")
        XCTAssertEqual(first.sessions, [ClassSession(
            weekday: 1, startSection: 1, length: 3, weeks: "1-16周",
            campus: "江安", building: "一教D座", room: "D107")])
        XCTAssertEqual(result.classes[1].remaining, 0)
        XCTAssertFalse(result.classes[1].hasSeat)

        let selected = try XCTUnwrap(result.selected)
        XCTAssertEqual(selected.map(\.id), ["105803020_40", "107118000_09", "314003030_02", "888007010A58_09"])
        XCTAssertEqual(selected[2], SelectedCourse(
            courseId: "314003030", classId: "02", term: "2026-2027-2-1", name: "应用密码学",
            teacher: "杨进*", credits: 3, property: "必修", statusCode: "016", statusName: "置入",
            planNumber: "202503250895"))
        XCTAssertEqual(selected[0].statusName, "拟选")
        XCTAssertEqual(result.planNumber, "202503250895")
    }

    func testMergesRowsOfOneClassAndKeepsEdgeCases() throws {
        let result = try CourseSelectParser.courseList(try fixture("course_select_rows", "json"))
        XCTAssertEqual(result.classes.map(\.id),
                       ["101075020_01", "312023030_01", "101014060_01", "888005010A37_18"])
        // 一个课堂四个时段（同一星期节次、不同周次）合成一项
        let music = result.classes[0]
        XCTAssertEqual(music.sessions.map(\.weeks), ["2-4周", "5-6周", "7-9周", "10-12周"])
        XCTAssertEqual(music.sessions[0].weekday, 3)
        XCTAssertEqual(music.sessions[0].startSection, 10)
        XCTAssertEqual(music.sessions[0].endSection, 12)
        // 直选式
        XCTAssertTrue(result.classes[1].isDirect)
        XCTAssertEqual(result.classes[1].modeName, "直选式")
        XCTAssertEqual(result.classes[1].remaining, 8)
        // 没有上课时间（毕业论文）
        XCTAssertEqual(result.classes[2].sessions, [])
        // 志愿式超额报名：余量为负
        XCTAssertEqual(result.classes[3].remaining, -29)
        XCTAssertFalse(result.classes[3].hasSeat)
        // yxkclist 是 "[]" 字符串：没有已选课程，但不是缺失
        XCTAssertEqual(result.selected, [])
    }

    func testSelectedOnlyQueryHasNoClasses() throws {
        let result = try CourseSelectParser.courseList(try fixture("course_select_selected", "json"))
        XCTAssertEqual(result.classes, [])
        XCTAssertEqual(result.selected?.count, 4)
    }

    func testMissingSelectedListIsNil() throws {
        let result = try CourseSelectParser.courseList(#"{"rwRxkZlList":[]}"#)
        XCTAssertNil(result.selected)
        XCTAssertThrowsError(try CourseSelectParser.courseList(#"{"foo":1}"#))
    }

    // MARK: - 选课首页

    func testClosedPage() throws {
        let html = try fixture("course_select_closed", "html")
        XCTAssertEqual(CourseSelectParser.phase(html), .closed(notice: "对不起，当前为非选课阶段！"))
        XCTAssertNoThrow(try ZhjwApiService.checkSessionExpiry(body: html, statusCode: 200))
    }

    func testOpenPageTokenAndPlanNumber() {
        let html = """
        <a href="/student/courseSelect/planCourse/index?fajhh=202503250895">方案选课</a>
        <input type="hidden" id="tokenValue" name="tokenValue" value="8f2c1e">
        """
        XCTAssertEqual(CourseSelectParser.phase(html), .open(token: "8f2c1e", planNumber: "202503250895"))
        // 属性顺序不同、没有方案号
        let swapped = #"<input value='abc' type="hidden" name="tokenValue"/>"#
        XCTAssertEqual(CourseSelectParser.phase(swapped), .open(token: "abc", planNumber: nil))
        // 空 token 不算开放
        XCTAssertFalse(CourseSelectParser.phase(#"<input name="tokenValue" value="">"#).isOpen)
    }

    // MARK: - 编码

    func testKcmsUsesUtf16CodeUnits() {
        XCTAssertEqual(CourseSelectCodec.kcms(name: "应用密码学", classId: "01"),
                       "24212,29992,23494,30721,23398,95,48,49,")
        // 扩展平面的字按代理对拆开（JS charCodeAt 语义）
        XCTAssertEqual(CourseSelectCodec.kcms(name: "𠀀A", classId: "02"), "55360,56320,65,95,48,50,")
        XCTAssertEqual(CourseSelectCodec.kcIds(courseId: "888005010A31", classId: "01", term: "2026-2027-2-1"),
                       "888005010A31_01_2026-2027-2-1")
    }

    func testSubmitForm() {
        let form = CourseSelectCodec.submitForm(
            courseId: "314003030", classId: "01", term: "2026-2027-2-1", name: "应用密码学",
            planNumber: "202503250895", captcha: "an83", token: "tok")
        XCTAssertEqual(form, "dealType=5&fajhh=202503250895&kcIds=314003030_01_2026-2027-2-1"
            + "&kcms=24212%2C29992%2C23494%2C30721%2C23398%2C95%2C48%2C49%2C"
            + "&sj=0_0&kclbdm=&kzh=&xqh=&kclbdm2=&inputCode=an83&tokenValue=tok")
    }

    func testQueryFormPicksCourseIdOrName() {
        XCTAssertTrue(CourseSelectCodec.queryForm(keyword: " 314003030 ").contains("&kch=314003030&kcm=&"))
        XCTAssertTrue(CourseSelectCodec.queryForm(keyword: "888005010A31").contains("&kch=888005010A31&kcm=&"))
        XCTAssertTrue(CourseSelectCodec.queryForm(keyword: "密码").contains("&kch=&kcm=%E5%AF%86%E7%A0%81&"))
        XCTAssertTrue(CourseSelectCodec.queryForm(keyword: "体育-2篮球").contains("&kch=&kcm="))
        XCTAssertFalse(CourseSelectCodec.isCourseId("abc"))
        XCTAssertEqual(CourseSelectCodec.dropForm(courseId: "312023030", classId: "02", planNumber: "1", token: "t"),
                       "fajhh=1&kch=312023030&kxh=02&tokenValue=t")
        XCTAssertEqual(CourseSelectCodec.resultForm(redisKey: "k", courseCount: 1), "kcNum=1&redisKey=k")
    }

    // MARK: - 回包

    func testSubmitResponses() {
        XCTAssertEqual(CourseSelectParser.submitResponse(#"{"result":"ok","redisKey":"rk1"}"#),
                       .accepted(redisKey: "rk1"))
        // 2026-12-16 实测回包（redisKey 里的学号、token 已替换）
        XCTAssertEqual(CourseSelectParser.submitResponse(
            #"{"result":"ok","redisKey":"2025000000000:1797398579609","token":"00000000000000000000000000000000"}"#),
            .accepted(redisKey: "2025000000000:1797398579609"))
        XCTAssertEqual(CourseSelectParser.submitResponse(#"{"result":"验证码错误！"}"#),
                       .rejected(message: "验证码错误！"))
        XCTAssertEqual(CourseSelectParser.submitResponse(#"{"result":"ok"}"#),
                       .rejected(message: "教务未返回结果"))
        let closed = #"<div class="alert alert-danger"><button>✕</button> 对不起，当前为非选课阶段！</div>"#
        XCTAssertEqual(CourseSelectParser.submitResponse(closed), .rejected(message: "对不起，当前为非选课阶段！"))
    }

    func testResultAndDropResponses() {
        // 2026-12-16 实测：成功与院系限制被拒
        let success = CourseSelectParser.resultStatus(
            #"{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}"#)
        XCTAssertEqual(success, SelectResultStatus(isFinished: true, messages: ["选课成功！"]))
        XCTAssertNil(success.rejection)
        let rejected = CourseSelectParser.resultStatus(
            #"{"result":["","316102010_02:对不起，您不满足课程学生院系的要求！"],"isFinish":true,"schoolId":"100006"}"#)
        XCTAssertEqual(rejected.rejection, "对不起，您不满足课程学生院系的要求！")
        XCTAssertEqual(SelectFailureKind.classify(rejected.rejection ?? ""), .permanent)
        XCTAssertNil(SelectResultStatus(isFinished: false, messages: ["排队中"]).rejection, "没处理完不算拒绝")
        XCTAssertEqual(CourseSelectParser.dropResponse("删除课程成功！"), DropResponse(ok: true, message: "删除课程成功！"))
        XCTAssertEqual(CourseSelectParser.resultStatus(#"{"isFinish":false}"#),
                       SelectResultStatus(isFinished: false, messages: []))
        XCTAssertEqual(CourseSelectParser.resultStatus("oops"), SelectResultStatus(isFinished: false, messages: []))
        XCTAssertEqual(CourseSelectParser.dropResponse(#"{"result":"ok"}"#), DropResponse(ok: true, message: ""))
        XCTAssertEqual(CourseSelectParser.dropResponse(#"{"result":"该课程不允许退课"}"#),
                       DropResponse(ok: false, message: "该课程不允许退课"))
    }

    func testFailureClassification() {
        XCTAssertEqual(SelectFailureKind.classify("验证码错误！"), .captcha)
        XCTAssertEqual(SelectFailureKind.classify("对不起，当前为非选课阶段！"), .closed)
        XCTAssertEqual(SelectFailureKind.classify("课余量不足"), .retry)
        XCTAssertEqual(SelectFailureKind.classify("该课程已选"), .permanent)
        XCTAssertEqual(SelectFailureKind.classify("与已选课程上课时间冲突"), .permanent)
        XCTAssertEqual(SelectFailureKind.classify("超出学分上限"), .permanent)
        XCTAssertEqual(SelectFailureKind.classify("对不起，您不满足课程学生院系的要求！"), .permanent)
        XCTAssertEqual(SelectFailureKind.classify("服务器内部错误"), .retry)
    }

    // MARK: - 验证码

    func testNormalizeCaptcha() {
        XCTAssertEqual(CourseSelector.normalizeCaptcha("xan83"), "an83")
        XCTAssertEqual(CourseSelector.normalizeCaptcha("AN-83"), "an83")
        XCTAssertNil(CourseSelector.normalizeCaptcha("an8"))
        XCTAssertNil(CourseSelector.normalizeCaptcha(nil))
    }

    /// 真实选课验证码（180×60 JPEG，黑色干扰线）：现有 ddddocr 模型取末 4 位能认出来
    func testRecognizesRealCourseSelectCaptcha() throws {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "course_select_captcha", withExtension: "jpg"))
        let raw = DdddOcrRecognizer.recognizeRaw(imageData: try Data(contentsOf: url))
        XCTAssertEqual(CourseSelector.normalizeCaptcha(raw), "an83", "raw = \(raw ?? "nil")")
    }

    // MARK: - 组合操作

    private func selector(_ api: FakeCourseSelectAPI, ocr: String? = "an83") -> CourseSelector {
        CourseSelector(api: api, ocr: { _ in ocr }, sleep: { _ in })
    }

    // 组合操作的样例用 fixture 里一门直选式课（不是用户已选的课）
    private static let target = ClassRef(
        courseId: "312023030", classId: "01", term: "2026-2027-2-1", name: "设施布局与材料处理（全英文）")

    private static func selected(_ courseId: String, _ classId: String, status: String = "拟选") -> SelectedCourse {
        SelectedCourse(courseId: courseId, classId: classId, term: "2026-2027-2-1", name: "设施布局与材料处理（全英文）",
                       teacher: "", credits: 3, property: "任选", statusCode: "008", statusName: status,
                       planNumber: "202503250895")
    }

    func testSelectSucceedsAfterCaptchaRetry() async throws {
        let api = FakeCourseSelectAPI()
        api.submitResponses = [.rejected(message: "验证码错误"), .accepted(redisKey: "rk")]
        api.results = [SelectResultStatus(isFinished: false, messages: []),
                       SelectResultStatus(isFinished: true, messages: ["选课成功"])]
        api.queryHandler = { _ in CourseListResult(classes: [], selected: [Self.selected("312023030", "01")]) }

        let report = try await selector(api).select(Self.target, planNumber: "202503250895")
        XCTAssertEqual(report.outcome, .selected(Self.selected("312023030", "01")))
        XCTAssertEqual(api.submittedForms.count, 2)
        XCTAssertEqual(api.phaseFetches, 2, "每次提交前重新取 token")
        XCTAssertTrue(api.submittedForms[1].contains("inputCode=an83&tokenValue=token2"))
        XCTAssertEqual(api.resultQueries, 2)
    }

    func testSelectClosedAndPermanentAndUnconfirmed() async throws {
        let closedAPI = FakeCourseSelectAPI()
        closedAPI.phase = .closed(notice: "对不起，当前为非选课阶段！")
        let closed = try await selector(closedAPI).select(Self.target, planNumber: nil)
        XCTAssertEqual(closed.outcome, .closed("对不起，当前为非选课阶段！"))
        XCTAssertEqual(closedAPI.submittedForms, [])

        let conflictAPI = FakeCourseSelectAPI()
        conflictAPI.submitResponses = [.rejected(message: "与已选课程上课时间冲突")]
        let conflict = try await selector(conflictAPI).select(Self.target, planNumber: nil)
        XCTAssertEqual(conflict.outcome, .failed("与已选课程上课时间冲突", .permanent))

        let missingAPI = FakeCourseSelectAPI()
        missingAPI.submitResponses = [.accepted(redisKey: "rk")]
        missingAPI.results = [SelectResultStatus(isFinished: true, messages: ["选课成功！"])]
        missingAPI.queryHandler = { _ in CourseListResult(classes: [], selected: []) }
        let missing = try await selector(missingAPI).select(Self.target, planNumber: nil)
        XCTAssertEqual(missing.outcome, .unconfirmed("选课成功！"), "说成功但已选列表里没有：未确认，下一轮先查已选")
        XCTAssertEqual(missing.selected, [])

        // 处理完给了拒绝原话：按原话分类
        let restrictedAPI = FakeCourseSelectAPI()
        restrictedAPI.submitResponses = [.accepted(redisKey: "rk")]
        restrictedAPI.results = [SelectResultStatus(isFinished: true, messages: ["对不起，您不满足课程学生院系的要求！"])]
        let restricted = try await selector(restrictedAPI).select(Self.target, planNumber: nil)
        XCTAssertEqual(restricted.outcome, .failed("对不起，您不满足课程学生院系的要求！", .permanent))

        let fullAPI = FakeCourseSelectAPI()
        fullAPI.submitResponses = [.accepted(redisKey: "rk")]
        fullAPI.results = [SelectResultStatus(isFinished: true, messages: ["课余量不足"])]
        let full = try await selector(fullAPI).select(Self.target, planNumber: nil)
        XCTAssertEqual(full.outcome, .failed("课余量不足", .retry))
    }

    func testCaptchaUnreadableThreeTimesGivesUp() async throws {
        let api = FakeCourseSelectAPI()
        let report = try await selector(api, ocr: "a?").select(Self.target, planNumber: nil)
        guard case .failed(_, .captcha) = report.outcome else { return XCTFail("\(report.outcome)") }
        XCTAssertEqual(api.captchaFetches, 3)
        XCTAssertEqual(api.submittedForms, [])
    }

    func testDropConfirmsAgainstSelectedList() async throws {
        let api = FakeCourseSelectAPI()
        api.dropResponse = DropResponse(ok: true, message: "")
        api.queryHandler = { _ in CourseListResult(classes: [], selected: []) }
        let course = Self.selected("312023030", "02")
        let dropped = try await selector(api).drop(course, planNumber: nil)
        XCTAssertEqual(dropped.outcome, .dropped)
        XCTAssertEqual(api.droppedForms, ["fajhh=202503250895&kch=312023030&kxh=02&tokenValue=dropToken"])

        let stuck = FakeCourseSelectAPI()
        stuck.dropResponse = DropResponse(ok: false, message: "该课程不允许退课")
        stuck.queryHandler = { _ in CourseListResult(classes: [], selected: [course]) }
        let failed = try await selector(stuck).drop(course, planNumber: nil)
        XCTAssertEqual(failed.outcome, .failed("该课程不允许退课"))
    }

    // MARK: - HTTP 层（StubURLProtocol）

    func testServiceSendsCourseListQuery() async throws {
        StubURLProtocol.reset()
        let body = try fixture("course_select_search", "json")
        StubURLProtocol.handler = { _ in (200, ["Content-Type": "application/json;charset=UTF-8"], Data(body.utf8)) }
        defer { StubURLProtocol.reset() }
        let client = CookieClient(sessionConfiguration: StubURLProtocol.makeConfig())
        let service = ZhjwCourseSelectService(getClient: { client })

        let result = try await service.queryCourses(keyword: "314003030")
        XCTAssertEqual(result.classes.count, 5)
        let request = try XCTUnwrap(StubURLProtocol.recordedRequests.last)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.path, "/student/courseSelect/freeCourse/courseList")
        XCTAssertTrue(request.bodyString.contains("kch=314003030"))
    }

    func testServiceTreatsLoginPageAsUnauthenticated() async throws {
        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in
            (200, ["Content-Type": "text/html"],
             Data(#"<html><form id="loginForm" action="/j_spring_security_check"><input name="j_username"></form></html>"#.utf8))
        }
        defer { StubURLProtocol.reset() }
        let client = CookieClient(sessionConfiguration: StubURLProtocol.makeConfig())
        let invalidations = CallCounter()
        let service = ZhjwCourseSelectService(getClient: { client }, invalidate: { invalidations.increment() })
        do {
            _ = try await service.fetchPhase()
            XCTFail("应当抛出未登录")
        } catch let error as SCUError {
            XCTAssertTrue(error.isUnauthenticated)
        }
        XCTAssertEqual(invalidations.value, 1, "重放前作废子系统缓存")
    }
}

/// 线程安全计数（@Sendable 闭包里用）
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// 脚本化的假选课接口
final class FakeCourseSelectAPI: CourseSelectAPI, @unchecked Sendable {
    private let lock = NSLock()

    var phase: CourseSelectPhase?
    var dropPhase: CourseSelectPhase = .open(token: "dropToken", planNumber: nil)
    var submitResponses: [SubmitResponse] = []
    var results: [SelectResultStatus] = []
    var dropResponse = DropResponse(ok: true, message: "")
    var queryHandler: @Sendable (String) throws -> CourseListResult = { _ in CourseListResult(classes: [], selected: []) }

    private(set) var phaseFetches = 0
    private(set) var captchaFetches = 0
    private(set) var resultQueries = 0
    private(set) var submittedForms: [String] = []
    private(set) var droppedForms: [String] = []
    private(set) var queries: [String] = []

    func fetchPhase() async throws -> CourseSelectPhase {
        lock.withLock {
            phaseFetches += 1
            return phase ?? .open(token: "token\(phaseFetches)", planNumber: nil)
        }
    }

    func fetchDropPhase() async throws -> CourseSelectPhase {
        lock.withLock { dropPhase }
    }

    func queryCourses(keyword: String) async throws -> CourseListResult {
        let handler = lock.withLock { () -> @Sendable (String) throws -> CourseListResult in
            queries.append(keyword)
            return queryHandler
        }
        return try handler(keyword)
    }

    func fetchCaptcha() async throws -> Data {
        lock.withLock { captchaFetches += 1 }
        return Data([0xFF, 0xD8])
    }

    func submit(form: String) async throws -> SubmitResponse {
        lock.withLock {
            submittedForms.append(form)
            return submitResponses.isEmpty ? .rejected(message: "未安排回包") : submitResponses.removeFirst()
        }
    }

    func queryResult(redisKey: String, courseCount: Int) async throws -> SelectResultStatus {
        lock.withLock {
            resultQueries += 1
            return results.isEmpty ? SelectResultStatus(isFinished: true, messages: []) : results.removeFirst()
        }
    }

    func drop(form: String) async throws -> DropResponse {
        lock.withLock {
            droppedForms.append(form)
            return dropResponse
        }
    }
}
