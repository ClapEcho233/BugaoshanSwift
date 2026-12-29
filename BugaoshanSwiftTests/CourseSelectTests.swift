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
            campus: "江安", building: "一教D座", room: "D107", weekMask: "111111111111111100000000")])
        XCTAssertEqual(result.classes[1].remaining, 0)
        XCTAssertFalse(result.classes[1].hasSeat)

        let selected = try XCTUnwrap(result.selected)
        XCTAssertEqual(selected.map(\.id), ["105803020_40", "107118000_09", "314003030_02", "888007010A58_09"])
        XCTAssertEqual(selected[2], SelectedCourse(
            courseId: "314003030", classId: "02", term: "2026-2027-2-1", name: "应用密码学",
            teacher: "杨进*", credits: 3, property: "必修", statusCode: "016", statusName: "置入",
            planNumber: "202503250895", sessions: [ClassSession(
                weekday: 3, startSection: 5, length: 3, weeks: "1-16周", campus: "江安", building: "综合楼B座",
                room: "B203", weekMask: "111111111111111100000000")]))
        // timeAndPlaceList：单周的课周次位串隔一位一个 1
        XCTAssertEqual(selected[1].sessions.map(\.weekMask), ["001010101000000000000000"])
        XCTAssertEqual(selected[1].sessions.map(\.weeks), ["3-9周单周"])
        XCTAssertEqual(selected[0].statusName, "拟选")
        XCTAssertEqual(result.planNumber, "202503250895")
    }

    /// 撞时间：fixture 里已选「学术英语写作」周一 3–4 节、「体育-4游泳」周一 5–6 节（1-12周）
    func testConflictsWithSelectedCourses() throws {
        let result = try CourseSelectParser.courseList(try fixture("course_select_search", "json"))
        let selected = try XCTUnwrap(result.selected)
        let names = result.classes.map { CourseConflict.conflicts($0, with: selected).map(\.name) }
        XCTAssertEqual(names, [
            ["学术英语写作"],  // 01 周一 1–3 节，第 3 节撞上
            [],               // 02 就是已选的那个班：同一门课不算
            [],               // 03 周二
            ["体育-4游泳"],    // 04 周一 5–7 节
            [],               // 05 周四
        ])
    }

    func testOverlapNeedsSameDaySectionsAndWeeks() {
        func session(_ weekday: Int, _ start: Int, _ length: Int, _ mask: String) -> ClassSession {
            ClassSession(weekday: weekday, startSection: start, length: length, weeks: "", campus: "", building: "",
                         room: "", weekMask: mask)
        }
        let firstHalf = "111111110000000000000000"
        let secondHalf = "000000001111111100000000"
        XCTAssertTrue(session(3, 10, 3, firstHalf).overlaps(session(3, 12, 1, firstHalf)))
        XCTAssertFalse(session(3, 10, 3, firstHalf).overlaps(session(3, 10, 3, secondHalf)), "周次错开不算撞")
        XCTAssertFalse(session(3, 10, 2, firstHalf).overlaps(session(3, 12, 1, firstHalf)), "节次挨着不算撞")
        XCTAssertFalse(session(2, 10, 3, firstHalf).overlaps(session(3, 10, 3, firstHalf)))
        XCTAssertTrue(session(3, 10, 3, "").overlaps(session(3, 11, 1, secondHalf)), "没有周次位串按撞上算")
        // 同一课堂按周次拆成几段（2-4、5-6、7-9、10-12 周）：只要有一段撞上就算
        let selected = SelectedCourse(courseId: "x", classId: "01", term: "", name: "别的课", teacher: "", credits: 2,
                                      property: "", statusCode: "", statusName: "", planNumber: "",
                                      sessions: [session(3, 11, 2, "000011000000000000000000")])
        let music = OfferedClass(courseId: "101075020", classId: "01", term: "", name: "音乐", credits: 2, teacher: "",
                                 department: "", category: "", examType: "", campus: "", remaining: 1, capacity: 1,
                                 modeCode: "02", modeName: "", restriction: "",
                                 sessions: [session(3, 10, 3, "011100000000000000000000"),
                                            session(3, 10, 3, "000011000000000000000000")])
        XCTAssertEqual(CourseConflict.conflicts(music, with: [selected]).map(\.name), ["别的课"])
        var later = selected
        later.sessions = [session(3, 11, 2, "000000000000111100000000")]
        XCTAssertEqual(CourseConflict.conflicts(music, with: [later]), [])
    }

    /// 守护服务器带回的已选课程没有时段：从之前教务回包里记下的补上
    func testSelectedSessionsFilledFromCache() {
        let session = ClassSession(weekday: 1, startSection: 3, length: 2, weeks: "1-16周", campus: "", building: "",
                                   room: "", weekMask: "1")
        let withTimes = SelectedCourse(courseId: "1", classId: "01", term: "", name: "课", teacher: "", credits: 2,
                                       property: "", statusCode: "", statusName: "", planNumber: "", sessions: [session])
        var bare = withTimes
        bare.sessions = []
        var cache: [String: [ClassSession]] = [:]
        XCTAssertEqual(CourseSelectModel.fillingSessions([withTimes], cache: &cache), [withTimes])
        XCTAssertEqual(CourseSelectModel.fillingSessions([bare], cache: &cache), [withTimes])
        var other = bare
        other.classId = "02"
        XCTAssertEqual(CourseSelectModel.fillingSessions([other], cache: &cache), [other], "换了班就不再沿用原来的时段")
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
        XCTAssertEqual(form, "dealType=5&fajhh=202503250895&fj=0&kcIds=314003030_01_2026-2027-2-1"
            + "&kcms=24212%2C29992%2C23494%2C30721%2C23398%2C95%2C48%2C49%2C"
            + "&sj=0_0&kclbdm=&kzh=&xqh=&kclbdm2=&inputCode=an83&tokenValue=tok")
    }

    func testQueryFormCarriesFilters() {
        var query = CourseQuery(keyword: "网络", teacher: " 王 ", department: "304", category: "703", weekday: 3, section: 5)
        XCTAssertEqual(CourseSelectCodec.queryForm(query),
                       "kkxsh=304&kch=&kcm=%E7%BD%91%E7%BB%9C&skjs=%E7%8E%8B&xq=3&jc=5&kclbdm=703&kclbdm2=&vt=&fj=")
        // 只选星期不选节次：教务只给星期照样回全校，不交给教务（在结果里筛）
        query.section = 0
        XCTAssertTrue(CourseSelectCodec.queryForm(query).contains("&xq=0&jc=0&"))
        XCTAssertTrue(query.hasServerCondition)
        XCTAssertFalse(CourseQuery(weekday: 3, campus: "江安", onlyWithSeats: true).hasServerCondition,
                       "只有结果内筛选时不查（无条件查询是全校 8 MB）")
        XCTAssertTrue(CourseQuery(weekday: 3, section: 5).hasServerCondition)
        XCTAssertTrue(CourseQuery(teacher: "王").hasServerCondition)
    }

    func testQueryMatchesLocalFilters() {
        func offered(remaining: Int, campus: String, weekday: Int) -> OfferedClass {
            OfferedClass(courseId: "1", classId: "01", term: "t", name: "课", credits: 2, teacher: "", department: "",
                         category: "", examType: "", campus: campus, remaining: remaining, capacity: 50,
                         modeCode: "01", modeName: "直选式", restriction: "",
                         sessions: [ClassSession(weekday: weekday, startSection: 1, length: 2, weeks: "1-16周",
                                                 campus: campus, building: "", room: "")])
        }
        let full = offered(remaining: 0, campus: "江安", weekday: 2)
        let open = offered(remaining: 3, campus: "望江", weekday: 3)
        XCTAssertFalse(CourseQuery(onlyWithSeats: true).matches(full))
        XCTAssertTrue(CourseQuery(onlyWithSeats: true).matches(open))
        XCTAssertTrue(CourseQuery(campus: "江安").matches(full))
        XCTAssertFalse(CourseQuery(campus: "江安").matches(open))
        XCTAssertTrue(CourseQuery(weekday: 3).matches(open))
        XCTAssertFalse(CourseQuery(weekday: 3).matches(full))
        XCTAssertTrue(CourseQuery(weekday: 3, section: 5).matches(full), "星期 + 节次交给教务，结果里不再按星期筛")

        // 选课方式、考试类型、学分、冲突
        var volunteer = open
        volunteer.modeCode = "02"
        volunteer.examType = "考查"
        volunteer.credits = 1.5
        XCTAssertTrue(CourseQuery(mode: "02").matches(volunteer))
        XCTAssertFalse(CourseQuery(mode: "02").matches(open))
        XCTAssertTrue(CourseQuery(examType: "考查").matches(volunteer))
        XCTAssertFalse(CourseQuery(examType: "考试").matches(volunteer))
        XCTAssertTrue(CourseQuery(credits: 1.5).matches(volunteer))
        XCTAssertFalse(CourseQuery(credits: 2).matches(volunteer))
        XCTAssertTrue(CourseQuery(noConflict: true).matches(open))
        XCTAssertFalse(CourseQuery(noConflict: true).matches(open, conflicting: true))
        XCTAssertTrue(CourseQuery().matches(open, conflicting: true), "没开「不与已选课程冲突」时冲突的照样列出")

        XCTAssertEqual(CourseQuery().filterCount, 0)
        XCTAssertEqual(CourseQuery(keyword: "网络", mode: "01", credits: 2, noConflict: true).filterCount, 3)
        XCTAssertEqual(CourseQuery.creditOptions(in: [full, volunteer, open], keeping: 4), [1.5, 2, 4])
        XCTAssertTrue(CourseQuery(keyword: "网络", campus: "江安").sameServerQuery(as: CourseQuery(keyword: " 网络 ")))
        XCTAssertFalse(CourseQuery(weekday: 3, section: 5).sameServerQuery(as: CourseQuery(weekday: 3, section: 6)))
        XCTAssertTrue(CourseQuery(weekday: 3).sameServerQuery(as: CourseQuery()), "只选星期不交给教务")
    }

    func testResultGroupsAndSort() {
        func offered(_ courseId: String, _ classId: String, remaining: Int, credits: Double,
                     at slot: (Int, Int)?) -> OfferedClass {
            OfferedClass(courseId: courseId, classId: classId, term: "", name: courseId, credits: credits, teacher: "",
                         department: "", category: "", examType: "", campus: "", remaining: remaining, capacity: 50,
                         modeCode: "01", modeName: "", restriction: "",
                         sessions: slot.map { [ClassSession(weekday: $0.0, startSection: $0.1, length: 2, weeks: "",
                                                            campus: "", building: "", room: "")] } ?? [])
        }
        let classes = [
            offered("A", "01", remaining: 0, credits: 2, at: (3, 1)),
            offered("B", "01", remaining: 5, credits: 3, at: (2, 5)),
            offered("A", "02", remaining: 9, credits: 2, at: (1, 3)),
            offered("C", "01", remaining: 5, credits: 1, at: nil),
        ]
        func layout(_ sort: CourseResultSort) -> [String] {
            CourseResultGroup.make(classes, sort: sort).flatMap { $0.classes.map(\.id) }
        }
        XCTAssertEqual(layout(.standard), ["A_01", "A_02", "B_01", "C_01"], "同一门课的班放在一起，保持回包顺序")
        XCTAssertEqual(layout(.seats), ["A_02", "A_01", "B_01", "C_01"], "按组里余量最多的班排；并列保持原顺序")
        XCTAssertEqual(layout(.time), ["A_02", "A_01", "B_01", "C_01"], "周一最前，没排时间的最后")
        XCTAssertEqual(layout(.credits), ["B_01", "A_01", "A_02", "C_01"])
    }

    /// 自由选课页（freeCourse/index?fajhh=…）的下拉框，结构照 2026-12-16 实测页面，选项为节选
    func testParsesQueryOptions() {
        let html = """
        <div class="profile-info-name"> 开课院系</div>
        <select name="kkxsh" id="kkxsh">
            <option value="">全部</option>
                <option value="101">艺术学院</option>
                <option value="106">历史文化学院（旅游学院、考古文博学院）</option>
                <option value="502L">West China School of Medicine</option>
                <option value="101">艺术学院</option>
        </select>
        <input type="text" id="kch"/>
        <select name="kclbdm" id="kclbdm">
            <option value="">全部</option>
            <option value="0">国家统一课</option>
            <option value="703" selected>通识模块-智慧与交叉</option>
            <option value="4">校外专家+国际周</option>
        </select>
        """
        let options = CourseSelectParser.queryOptions(html)
        XCTAssertEqual(options.departments.map(\.code), ["101", "106", "502L"])
        XCTAssertEqual(options.departments[1].name, "历史文化学院（旅游学院、考古文博学院）")
        XCTAssertEqual(options.categories.map(\.name), ["国家统一课", "通识模块-智慧与交叉", "校外专家+国际周"])
        XCTAssertEqual(CourseSelectParser.queryOptions("<html>没有表单</html>"),
                       CourseQueryOptions(departments: [], categories: []))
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
        XCTAssertEqual(SelectFailureKind.classify("校验失败！"), .captcha)
        XCTAssertEqual(SelectFailureKind.classify("对不起，当前为非选课阶段！"), .closed)
        XCTAssertEqual(SelectFailureKind.classify("课余量不足"), .retry)
        XCTAssertEqual(SelectFailureKind.classify("该课堂已选满"), .retry)
        XCTAssertEqual(SelectFailureKind.classify("该课堂已提交，正在处理中，请勿重复提交！"), .retry)  // 2026-12-29 正选实测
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

    /// 换班的已选列表按调用次序给：第 1 次是退课后的确认，之后是选课后的确认
    private static func scriptedLists(_ lists: [[SelectedCourse]]) -> @Sendable (String) throws -> CourseListResult {
        let counter = CallCounter()
        return { _ in
            counter.increment()
            return CourseListResult(classes: [], selected: lists[min(counter.value, lists.count) - 1])
        }
    }

    func testSwapDropsThenSelects() async throws {
        let api = FakeCourseSelectAPI()
        api.submitResponses = [.accepted(redisKey: "rk")]
        api.queryHandler = Self.scriptedLists([[], [Self.selected("312023030", "01")]])

        let current = Self.selected("312023030", "02")
        let report = try await selector(api).swap(dropping: current, for: Self.target, planNumber: nil)
        XCTAssertEqual(report.outcome, .swapped(Self.selected("312023030", "01")))
        XCTAssertEqual(api.droppedForms.count, 1)
        XCTAssertTrue(api.droppedForms[0].contains("kxh=02"))
        XCTAssertEqual(api.submittedForms.count, 1)
        XCTAssertTrue(api.submittedForms[0].contains("kcIds=312023030_01_"))
        XCTAssertEqual(report.selected, [Self.selected("312023030", "01")])
    }

    func testSwapRestoresOriginalWhenNewClassFails() async throws {
        let api = FakeCourseSelectAPI()
        api.submitResponses = [.rejected(message: "课余量已满，选课失败"), .accepted(redisKey: "rk")]
        api.queryHandler = Self.scriptedLists([[], [Self.selected("312023030", "02")]])

        let current = Self.selected("312023030", "02")
        let report = try await selector(api).swap(dropping: current, for: Self.target, planNumber: nil)
        XCTAssertEqual(report.outcome, .restored("课余量已满，选课失败"))
        XCTAssertEqual(api.submittedForms.count, 2)
        XCTAssertTrue(api.submittedForms[1].contains("kcIds=312023030_02_"), "选回原来的班")
        XCTAssertEqual(report.selected, [current])
    }

    func testSwapReportsLostWhenRollbackFails() async throws {
        let api = FakeCourseSelectAPI()
        api.submitResponses = [.rejected(message: "课余量不足"), .rejected(message: "课余量不足")]
        api.queryHandler = Self.scriptedLists([[]])

        let report = try await selector(api).swap(
            dropping: Self.selected("312023030", "02"), for: Self.target, planNumber: nil)
        XCTAssertEqual(report.outcome, .lost("课余量不足", rollback: "课余量不足"))
        XCTAssertEqual(api.submittedForms.count, 2)
    }

    func testSwapStopsWhenDropFails() async throws {
        let api = FakeCourseSelectAPI()
        let current = Self.selected("312023030", "02")
        api.dropResponse = DropResponse(ok: false, message: "该课程不允许退课")
        api.queryHandler = Self.scriptedLists([[current]])

        let report = try await selector(api).swap(dropping: current, for: Self.target, planNumber: nil)
        XCTAssertEqual(report.outcome, .dropFailed("该课程不允许退课", closed: false))
        XCTAssertEqual(api.submittedForms, [], "原来的班没退掉就不选新班")

        let closedAPI = FakeCourseSelectAPI()
        closedAPI.dropPhase = .closed(notice: "对不起，当前为非选课阶段！")
        let closed = try await selector(closedAPI).swap(dropping: current, for: Self.target, planNumber: nil)
        XCTAssertEqual(closed.outcome, .dropFailed("对不起，当前为非选课阶段！", closed: true))
        XCTAssertEqual(closedAPI.droppedForms, [])
    }

    func testUnconfirmedTextSkipsRepeatedLead() {
        XCTAssertEqual(CourseSelector.unconfirmedText("选课成功！"), "提交后没有在已选课程里找到：选课成功！")
        XCTAssertEqual(CourseSelector.unconfirmedText("提交后没有在已选课程里找到"), "提交后没有在已选课程里找到")
        XCTAssertEqual(CourseSelector.unconfirmedText(""), "提交后没有在已选课程里找到")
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

    func queryCourses(_ query: CourseQuery) async throws -> CourseListResult {
        let handler = lock.withLock { () -> @Sendable (String) throws -> CourseListResult in
            queries.append(query.keyword)
            return queryHandler
        }
        return try handler(query.keyword)
    }

    func fetchQueryOptions(planNumber: String) async throws -> CourseQueryOptions {
        CourseQueryOptions(departments: [], categories: [])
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
