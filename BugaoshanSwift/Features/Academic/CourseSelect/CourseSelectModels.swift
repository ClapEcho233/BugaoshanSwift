import Foundation

// 选课（教务「自由选课」）的数据模型与解析。
// 字段语义以 2026-12-15 实测为准（freeCourse/courseList 真实回包 + freeCourse/index 前端脚本），
// 见 docs/agents/reverse-apis.md「教务选课」。守护服务器 internal/zhjw 是同一套解析的 Go 移植：
// fixture 在 server/internal/zhjw/testdata 有一份副本（BugaoshanSwiftTests/Fixtures/course_select_*），
// 期望值两侧一致，改一侧同步另一侧。

/// 一个上课时段（课程列表里同一课堂按时段拆成多行，每行一个时段）
struct ClassSession: Hashable, Codable, Sendable {
    /// 星期 1...7（skxq）
    var weekday: Int
    /// 起始节次（skjc）
    var startSection: Int
    /// 连续节数（cxjc，缺省 1）
    var length: Int
    /// 周次说明，如「1-16周」（zcsm）
    var weeks: String
    /// 校区 / 楼 / 教室（xqm / jxlm / jasm）
    var campus: String
    var building: String
    var room: String
    /// 上课周次位串（课程列表 skzc / 已选课程 classWeek，实测 24 位，第 1 位 = 第 1 周，「1」有课）；取不到为空
    var weekMask = ""

    var endSection: Int { startSection + max(length, 1) - 1 }

    /// 和另一个时段撞上：同一天、节次有交叠、有共同的上课周（任一方没有周次位串时按撞上算）
    func overlaps(_ other: ClassSession) -> Bool {
        guard weekday == other.weekday,
              startSection <= other.endSection, other.startSection <= endSection else { return false }
        guard !weekMask.isEmpty, !other.weekMask.isEmpty else { return true }
        return zip(weekMask, other.weekMask).contains { $0 == "1" && $1 == "1" }
    }
}

/// 可选的一个课堂（课程号 + 课序号）
struct OfferedClass: Identifiable, Hashable, Codable, Sendable {
    /// 课程号 kch（可带字母，如 888005010A31）
    var courseId: String
    /// 课序号 kxh
    var classId: String
    /// 执行教学计划号 zxjxjhh，即学期号（如 2026-2027-2-1），提交时拼进 kcIds
    var term: String
    /// 课程名 kcm
    var name: String
    /// 学分 xf
    var credits: Double
    /// 上课教师 skjs（「*」是教务原样的负责教师标记）
    var teacher: String
    /// 开课院系简称 kkxsjc
    var department: String
    /// 课程类别 kclbmc（另有 kclbmc2 细分，二者都可能为空）
    var category: String
    /// 考试类型 kslxmc
    var examType: String
    /// 开课校区 kkxqm
    var campus: String
    /// 本课余量 bkskyl：志愿式课程超额报名时为负数
    var remaining: Int
    /// 本课容量 bkskrl
    var capacity: Int
    /// 选课方式代码 xkmsdm：01 直选式（先到先得）/ 02 志愿式（先拟选、后统一筛选）
    var modeCode: String
    /// 选课方式名 xkmssm
    var modeName: String
    /// 选课限制说明 xkxzsm（原文，换行分隔）
    var restriction: String
    var sessions: [ClassSession]

    var id: String { "\(courseId)_\(classId)" }
    /// 有余量才值得提交（志愿式超额时余量为负）
    var hasSeat: Bool { remaining > 0 }
    /// 直选式：抢课真正起作用的情形
    var isDirect: Bool { modeCode == "01" }
}

/// 已选课程（课程列表回包的 yxkclist，与课表接口 xkxx 同形）
struct SelectedCourse: Identifiable, Hashable, Codable, Sendable {
    var courseId: String
    var classId: String
    var term: String
    var name: String
    var teacher: String
    var credits: Double
    /// 课程属性：必修 / 选修 / 任选
    var property: String
    /// 选课状态代码与名称：实测 008 拟选（自己选的志愿式）、016 置入（培养方案自动排入）
    var statusCode: String
    var statusName: String
    /// 培养方案号 programPlanNumber：提交 / 退课表单的 fajhh
    var planNumber: String
    /// 上课时段（timeAndPlaceList）：用来标出搜到的课与已选课程撞时间。守护服务器带回的已选列表没有这项
    var sessions: [ClassSession] = []

    var id: String { "\(courseId)_\(classId)" }
}

/// 课程列表查询（freeCourse/courseList）的结果：课程 + 同一回包里的已选课程
struct CourseListResult: Sendable {
    var classes: [OfferedClass]
    /// 回包缺 yxkclist 时为 nil（不当作「一门没选」）
    var selected: [SelectedCourse]?

    /// 培养方案号：取已选课程里的 programPlanNumber
    var planNumber: String? {
        selected?.lazy.map(\.planNumber).first { !$0.isEmpty }
    }
}

/// 选课页的两种模式（用户 2026-12-16：「区分选课模式和抢课模式，预选时没必要用抢课那一套队列逻辑」；
/// 用户选了页面顶部手动切换、记住上次的选择，默认选课；没有按教务阶段自动切）
/// - select：直接选课、当场换班，没有抢课队列（预选不限人数、结束后抽签，用不着抢）
/// - grab：满员的课进队列，交给守护服务器抢（正选、补退选先到先得）
enum CourseSelectMode: String, CaseIterable, Identifiable, Sendable {
    case select, grab

    var id: Self { self }

    /// 分段标题与页面标题、「选课」「抢课」按钮同字而英文不同，各用一个键
    var title: LocalizedStringResource {
        switch self {
        case .select: LocalizedStringResource("course_select.mode.select", defaultValue: "选课")
        case .grab: LocalizedStringResource("course_select.mode.grab", defaultValue: "抢课")
        }
    }
}

/// 选课首页（courseSelect/index）的状态
enum CourseSelectPhase: Equatable, Sendable {
    /// 开放中：提交用的 tokenValue（一次一取）、页面上能找到的方案号
    case open(token: String, planNumber: String?)
    /// 未开放：教务提示原文，如「对不起，当前为非选课阶段！」
    case closed(notice: String)

    var isOpen: Bool {
        if case .open = self { return true }
        return false
    }
}

/// 提交选课的回包
enum SubmitResponse: Equatable, Sendable {
    /// result == "ok"：进入排队，凭 redisKey 查结果
    case accepted(redisKey: String)
    /// 其余：教务原话
    case rejected(message: String)
}

/// 退课回包（最终以已选列表为准）
struct DropResponse: Equatable, Sendable {
    var ok: Bool
    var message: String
}

/// 提交 / 退课要用的课堂标识（可选课程与已选课程都能转成它）
struct ClassRef: Hashable, Codable, Sendable {
    var courseId: String
    var classId: String
    var term: String
    var name: String

    var id: String { "\(courseId)_\(classId)" }
}

extension OfferedClass {
    var ref: ClassRef { ClassRef(courseId: courseId, classId: classId, term: term, name: name) }
}

extension SelectedCourse {
    var ref: ClassRef { ClassRef(courseId: courseId, classId: classId, term: term, name: name) }
}

/// 选课结果查询（selectResult/query）
struct SelectResultStatus: Equatable, Sendable {
    /// isFinish：只表示处理完了，不代表选上——以已选列表为准
    var isFinished: Bool
    /// 回包里的结果说明（去掉了「课程号_课序号:」前缀）
    var messages: [String]

    /// 成功的说明都含这几个字（实测「选课成功！」，前端同样按它判断）
    static let successMarker = "选课成功"

    /// 处理完了且说明不是「选课成功」：教务拒绝的原话（实测「对不起，您不满足课程学生院系的要求！」）
    var rejection: String? {
        guard isFinished else { return nil }
        return messages.first { !$0.contains(Self.successMarker) }
    }
}

/// 失败原文的处理方式
enum SelectFailureKind: Equatable, Sendable {
    /// 验证码错：换一张重试
    case captcha
    /// 非选课阶段 / 不在选课时间
    case closed
    /// 已选、冲突、学分上限、不符合限制等：重试也没用，停下这门课等用户处理
    case permanent
    /// 余量不足等：下一轮再试
    case retry

    /// 按关键字分类（2026-12-16 实测到的拒绝原文：「对不起，您不满足课程学生院系的要求！」；其余按常见措辞，未知一律下一轮再试）
    static func classify(_ message: String) -> SelectFailureKind {
        // 「校验失败！」：2026-12-29 选课页临时打开验证码框之后才出现，换一张再交就受理
        if message.contains("验证码") || message.contains("校验失败") { return .captcha }
        if message.contains("非选课阶段") || message.contains("选课时间") || message.contains("选课未开始")
            || message.contains("选课已结束") {
            return .closed
        }
        // 「处理中」「重复提交」：上一次提交还在教务的队列里（「该课堂已提交，正在处理中，请勿重复提交！」），等它出结果，不是拒绝
        let retryWords = ["处理中", "重复提交", "余量", "已满", "选满", "名额", "人数", "容量", "繁忙", "稍后", "频繁"]
        if retryWords.contains(where: message.contains) { return .retry }
        let permanentWords = ["已选", "已经选", "冲突", "学分", "上限", "不允许", "不能选", "不可选", "限选",
                              "重复", "超出", "不符合", "不满足", "没有权限", "无权"]
        if permanentWords.contains(where: message.contains) { return .permanent }
        return .retry
    }
}

// MARK: - 编码

enum CourseSelectCodec {

    /// kcIds：`课程号_课序号_学期号`（前端 xuanze() 同式）
    static func kcIds(courseId: String, classId: String, term: String) -> String {
        "\(courseId)_\(classId)_\(term)"
    }

    /// kcms：`课程名_课序号` 逐个 UTF-16 码元的十进制值，每个后面跟一个逗号。
    /// 前端用 JS `charCodeAt`（UTF-16 码元），所以扩展平面的字按代理对拆成两个数
    static func kcms(name: String, classId: String) -> String {
        "\(name)_\(classId)".utf16.map { "\($0)," }.joined()
    }

    /// 提交选课的表单（参考脚本的字段 + 自由选课页表单里的 fj=0；fajhh 取培养方案号，取不到时留空）
    static func submitForm(
        courseId: String, classId: String, term: String, name: String,
        planNumber: String, captcha: String, token: String
    ) -> String {
        let fields: [(String, String)] = [
            ("dealType", "5"),
            ("fajhh", planNumber),
            ("fj", "0"),
            ("kcIds", kcIds(courseId: courseId, classId: classId, term: term)),
            ("kcms", kcms(name: name, classId: classId)),
            ("sj", "0_0"),
            ("kclbdm", ""),
            ("kzh", ""),
            ("xqh", ""),
            ("kclbdm2", ""),
            ("inputCode", captcha),
            ("tokenValue", token),
        ]
        return encode(fields)
    }

    /// 课程列表查询表单（字段与自由选课页 guolv() 一致）：关键字全是数字字母且含数字时按课程号查，
    /// 否则按课程名（教务是包含匹配）；上课时间只在星期与节次都选了时交给教务
    static func queryForm(_ query: CourseQuery) -> String {
        let keyword = query.trimmedKeyword
        let byCourseId = isCourseId(keyword)
        let slot = query.timeSlot
        return encode([
            ("kkxsh", query.department),
            ("kch", byCourseId ? keyword : ""),
            ("kcm", byCourseId ? "" : keyword),
            ("skjs", query.trimmedTeacher),
            ("xq", String(slot?.weekday ?? 0)),
            ("jc", String(slot?.section ?? 0)),
            ("kclbdm", query.category),
            ("kclbdm2", ""),
            ("vt", ""),
            ("fj", ""),
        ])
    }

    static func queryForm(keyword: String) -> String {
        queryForm(CourseQuery(keyword: keyword))
    }

    /// 只拉已选课程：按一个不存在的课程号查，课程为空、回包照样带 yxkclist（实测约 20 KB；
    /// 不带任何条件会拉回全校 9000 多行、8 MB）
    static let selectedOnlyKeyword = "000000000"

    static func isCourseId(_ text: String) -> Bool {
        !text.isEmpty && text.contains(where: \.isNumber)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func dropForm(courseId: String, classId: String, planNumber: String, token: String) -> String {
        encode([("fajhh", planNumber), ("kch", courseId), ("kxh", classId), ("tokenValue", token)])
    }

    /// kcNum 按提交的课程门数（参考脚本传的是课序号，对 01 号课堂恰好等于 1）
    static func resultForm(redisKey: String, courseCount: Int) -> String {
        encode([("kcNum", String(courseCount)), ("redisKey", redisKey)])
    }

    static func encode(_ fields: [(String, String)]) -> String {
        fields.map { "\($0.0)=\(FormEncoding.encode($0.1))" }.joined(separator: "&")
    }
}

// MARK: - 解析

enum CourseSelectParser {

    /// 课程列表回包：rwRxkZlList（同一课堂按时段多行，合并）+ yxkclist（JSON 字符串）
    static func courseList(_ body: String) throws -> CourseListResult {
        let root = try SafeJSON.parseObject(body, api: "courseList")
        guard let rowsAny = root["rwRxkZlList"] else {
            throw SCUError.service(String(localized: "选课课程列表格式异常（缺少 rwRxkZlList）"))
        }
        // 实测是数组；前端先 JSON.stringify 再 eval，个别版本可能是字符串，两种都认
        var rows: [[String: Any]] = []
        if let list = rowsAny as? [Any] {
            rows = SafeJSON.objectList(list)
        } else if let text = rowsAny as? String, let list = try? SafeJSON.parseAnyArray(text, api: "rwRxkZlList") {
            rows = SafeJSON.objectList(list)
        }
        var order: [String] = []
        var merged: [String: OfferedClass] = [:]
        for row in rows {
            let courseId = text(row["kch"])
            let classId = text(row["kxh"])
            guard !courseId.isEmpty, !classId.isEmpty else { continue }
            let term = text(row["zxjxjhh"])
            let key = "\(term)_\(courseId)_\(classId)"
            if merged[key] == nil {
                order.append(key)
                merged[key] = OfferedClass(
                    courseId: courseId,
                    classId: classId,
                    term: term,
                    name: text(row["kcm"]),
                    credits: SafeJSON.double(row["xf"]),
                    teacher: text(row["skjs"]),
                    department: text(row["kkxsjc"]),
                    category: firstNonEmpty(text(row["kclbmc"]), text(row["kclbmc2"])),
                    examType: text(row["kslxmc"]),
                    campus: text(row["kkxqm"]),
                    remaining: SafeJSON.int(row["bkskyl"]),
                    capacity: SafeJSON.int(row["bkskrl"]),
                    modeCode: text(row["xkmsdm"]),
                    modeName: text(row["xkmssm"]),
                    restriction: restriction(text(row["xkxzsm"])),
                    sessions: [])
            }
            if let session = session(row), merged[key]?.sessions.contains(session) == false {
                merged[key]?.sessions.append(session)
            }
        }
        let selected: [SelectedCourse]?
        if let raw = root["yxkclist"] {
            selected = selectedCourses(raw)
        } else {
            selected = nil
        }
        return CourseListResult(classes: order.compactMap { merged[$0] }, selected: selected)
    }

    /// yxkclist：JSON 字符串（实测）或数组；元素同课表接口 xkxx 的课程对象
    static func selectedCourses(_ raw: Any) -> [SelectedCourse] {
        var list: [[String: Any]] = []
        if let array = raw as? [Any] {
            list = SafeJSON.objectList(array)
        } else if let text = raw as? String, !text.isEmpty,
                  let array = try? SafeJSON.parseAnyArray(text, api: "yxkclist") {
            list = SafeJSON.objectList(array)
        }
        return list.compactMap { item in
            let id = item["id"] as? [String: Any]
            let courseId = text(id?["coureNumber"])
            let classId = text(id?["coureSequenceNumber"])
            guard !courseId.isEmpty, !classId.isEmpty else { return nil }
            return SelectedCourse(
                courseId: courseId,
                classId: classId,
                term: text(id?["executiveEducationPlanNumber"]),
                name: text(item["courseName"]),
                teacher: text(item["attendClassTeacher"]),
                credits: SafeJSON.double(item["unit"]),
                property: text(item["coursePropertiesName"]),
                statusCode: text(item["selectCourseStatusCode"]),
                statusName: text(item["selectCourseStatusName"]),
                planNumber: text(item["programPlanNumber"]),
                sessions: selectedSessions(item["timeAndPlaceList"]))
        }
    }

    /// 已选课程的 timeAndPlaceList（2026-12-16 实测字段：classDay、classSessions 起始节、continuingSession 节数、
    /// classWeek 周次位串、weekDescription、campusName、teachingBuildingName、classroomName）
    private static func selectedSessions(_ raw: Any?) -> [ClassSession] {
        guard let list = raw as? [Any] else { return [] }
        var sessions: [ClassSession] = []
        for item in SafeJSON.objectList(list) {
            let weekday = SafeJSON.int(item["classDay"])
            let start = SafeJSON.int(item["classSessions"])
            guard (1...7).contains(weekday), start > 0 else { continue }
            let session = ClassSession(
                weekday: weekday,
                startSection: start,
                length: max(SafeJSON.int(item["continuingSession"], fallback: 1), 1),
                weeks: text(item["weekDescription"]),
                campus: text(item["campusName"]),
                building: text(item["teachingBuildingName"]),
                room: text(item["classroomName"]),
                weekMask: weekMask(item["classWeek"]))
            if !sessions.contains(session) { sessions.append(session) }
        }
        return sessions
    }

    /// 周次位串只认 0/1，别的（null、空）当作没有
    private static func weekMask(_ raw: Any?) -> String {
        let value = text(raw)
        return !value.isEmpty && value.allSatisfy({ $0 == "0" || $0 == "1" }) ? value : ""
    }

    /// 自由选课页的「开课院系」「课程类别」下拉框（去掉「全部」）。下拉框缺了就是空数组
    static func queryOptions(_ html: String) -> CourseQueryOptions {
        func options(_ name: String) -> [CourseQueryOptions.Option] {
            guard let block = RegexHelper.firstMatch(
                #"<select[^>]*name=["']\#(name)["'][^>]*>(.*?)</select>"#, in: html, dotAll: true)?[1] else { return [] }
            var seen = Set<String>()
            return RegexHelper.allMatches(#"<option[^>]*value=["']([^"']*)["'][^>]*>(.*?)</option>"#, in: block, dotAll: true)
                .compactMap { match in
                    let code = match[1].trimmingCharacters(in: .whitespaces)
                    let name = decodeEntities(stripTags(match[2]))
                    guard !code.isEmpty, !name.isEmpty, seen.insert(code).inserted else { return nil }
                    return CourseQueryOptions.Option(code: code, name: name)
                }
        }
        return CourseQueryOptions(departments: options("kkxsh"), categories: options("kclbdm"))
    }

    /// 下拉框文字里常见的几个实体
    static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// 选课首页 / 退课页：有 tokenValue 即开放；否则取提示框原文（实测「对不起，当前为非选课阶段！」）
    static func phase(_ html: String) -> CourseSelectPhase {
        if let token = tokenValue(html) {
            return .open(token: token, planNumber: planNumber(html))
        }
        return .closed(notice: alertText(html) ?? String(localized: "当前不在选课时间"))
    }

    /// `<input … name/id="tokenValue" … value="…">`，属性顺序不限
    static func tokenValue(_ html: String) -> String? {
        for tag in RegexHelper.allMatches(#"<input[^>]*tokenValue[^>]*>"#, in: html) {
            let element = tag[0]
            guard RegexHelper.matches(#"(name|id)\s*=\s*["']tokenValue["']"#, in: element),
                  let value = RegexHelper.firstMatch(#"value\s*=\s*["']([^"']*)["']"#, in: element)?[1],
                  !value.isEmpty else { continue }
            return value
        }
        return nil
    }

    /// 页面里的方案号：`fajhh=123` 链接参数或 `name="fajhh" value="123"`
    static func planNumber(_ html: String) -> String? {
        if let m = RegexHelper.firstMatch(#"fajhh=(\d+)"#, in: html) { return m[1] }
        for tag in RegexHelper.allMatches(#"<input[^>]*fajhh[^>]*>"#, in: html) {
            if let value = RegexHelper.firstMatch(#"value\s*=\s*["'](\d+)["']"#, in: tag[0])?[1] {
                return value
            }
        }
        return nil
    }

    /// 提示框（`class="alert …"`）去掉关闭按钮与标签后的文字
    static func alertText(_ html: String) -> String? {
        guard let block = RegexHelper.firstMatch(
            #"<div[^>]*class=["'][^"']*alert[^"']*["'][^>]*>(.*?)</div>"#, in: html, dotAll: true)?[1] else {
            return nil
        }
        let withoutButton = block.replacingOccurrences(
            of: #"<button[\s\S]*?</button>"#, with: "", options: .regularExpression)
        let text = stripTags(withoutButton)
        return text.isEmpty ? nil : text
    }

    /// 提交回包：JSON `{"result":"ok","redisKey":"学号:毫秒","token":"…"}`（2026-12-16 实测；token 是下一次可用的
    /// tokenValue，这里不用，每次提交前照旧取选课首页）；失败时 result 等字段是原话。
    /// 不是 JSON（比如被重定向到提示页）时取页面文字
    static func submitResponse(_ body: String) -> SubmitResponse {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = alertText(body) ?? stripTags(body)
            return .rejected(message: text.isEmpty ? String(localized: "教务未返回结果") : String(text.prefix(200)))
        }
        let result = text(object["result"])
        if result == "ok" {
            let key = text(object["redisKey"])
            if !key.isEmpty { return .accepted(redisKey: key) }
        }
        let message = firstNonEmpty(result == "ok" ? "" : result, text(object["msg"]), text(object["message"]))
        return .rejected(message: message.isEmpty ? String(localized: "教务未返回结果") : message)
    }

    /// 结果查询。实测（2026-12-16）：`{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}`，
    /// 拒绝时 `"316102010_02:对不起，您不满足课程学生院系的要求！"`（冒号后有无空格都见过）。
    /// result 是数组、首项为空串，每项「课程号_课序号:说明」；也兼容字符串与 msg/message
    static func resultStatus(_ body: String) -> SelectResultStatus {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SelectResultStatus(isFinished: false, messages: [])
        }
        var messages: [String] = []
        for key in ["result", "msg", "message"] {
            if let list = object[key] as? [Any] {
                messages += list.map { resultText(text($0)) }.filter { !$0.isEmpty }
            } else {
                let value = resultText(text(object[key]))
                if !value.isEmpty { messages.append(value) }
            }
        }
        return SelectResultStatus(isFinished: SafeJSON.bool(object["isFinish"]), messages: messages)
    }

    /// 去掉结果说明前的「课程号_课序号:」（前端按第一个冒号拆）
    static func resultText(_ raw: String) -> String {
        if let m = RegexHelper.firstMatch(#"^\s*[A-Za-z0-9]+_[A-Za-z0-9]+\s*[:：]\s*(.*)$"#, in: raw) {
            return m[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 退课回包。实测（2026-12-16）是纯文本「删除课程成功！」（content-type application/text）；
    /// 也兼容 JSON `result == "ok"`。最终以已选列表为准
    static func dropResponse(_ body: String) -> DropResponse {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = alertText(body) ?? stripTags(body)
            if text.isEmpty { return DropResponse(ok: false, message: String(localized: "教务未返回结果")) }
            return DropResponse(ok: text.contains("成功"), message: String(text.prefix(200)))
        }
        let result = text(object["result"])
        if result == "ok" { return DropResponse(ok: true, message: "") }
        let message = firstNonEmpty(result, text(object["msg"]), text(object["message"]))
        return DropResponse(ok: false, message: message.isEmpty ? String(localized: "教务未返回结果") : message)
    }

    // MARK: - 工具

    private static func session(_ row: [String: Any]) -> ClassSession? {
        let weekday = SafeJSON.int(row["skxq"])
        let start = SafeJSON.int(row["skjc"])
        guard (1...7).contains(weekday), start > 0 else { return nil }
        return ClassSession(
            weekday: weekday,
            startSection: start,
            length: max(SafeJSON.int(row["cxjc"], fallback: 1), 1),
            weeks: text(row["zcsm"]),
            campus: text(row["xqm"]),
            building: text(row["jxlm"]),
            room: text(row["jasm"]),
            weekMask: weekMask(row["skzc"]))
    }

    /// 限制说明：去掉末尾的「;」与空白行，逐行收拢空白
    private static func restriction(_ raw: String) -> String {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != ";" }
            .joined(separator: "\n")
    }

    /// null / NSNull / 数字统一成去首尾空白的字符串
    static func text(_ value: Any?) -> String {
        if value is NSNull { return "" }
        return SafeJSON.string(value).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstNonEmpty(_ values: String...) -> String {
        values.first { !$0.isEmpty } ?? ""
    }

    static func stripTags(_ html: String) -> String {
        html.replacingOccurrences(of: #"<script[\s\S]*?</script>|<style[\s\S]*?</style>"#, with: "",
                                  options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
