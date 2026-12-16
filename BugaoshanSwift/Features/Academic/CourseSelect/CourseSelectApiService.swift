import Foundation

/// 选课接口（教务 zhjw「自由选课」，经 SSO 中继的会话）。拆成协议是为了让抢课逻辑能用假接口测试、
/// 模拟数据模式不发请求
protocol CourseSelectAPI: Sendable {
    /// 选课首页：开放与否 + 提交用的 tokenValue
    func fetchPhase() async throws -> CourseSelectPhase
    /// 退课页：退课用的 tokenValue
    func fetchDropPhase() async throws -> CourseSelectPhase
    /// 课程列表查询；回包同时带已选课程
    func queryCourses(_ query: CourseQuery) async throws -> CourseListResult
    /// 查询条件的下拉选项（开课院系、课程类别）：自由选课页要带培养方案号才有查询表单
    func fetchQueryOptions(planNumber: String) async throws -> CourseQueryOptions
    /// 选课验证码图片
    func fetchCaptcha() async throws -> Data
    func submit(form: String) async throws -> SubmitResponse
    func queryResult(redisKey: String, courseCount: Int) async throws -> SelectResultStatus
    func drop(form: String) async throws -> DropResponse
}

extension CourseSelectAPI {
    /// 只按课程号或课名查（抢课、拉已选课程）
    func queryCourses(keyword: String) async throws -> CourseListResult {
        try await queryCourses(CourseQuery(keyword: keyword))
    }
}

/// 生产实现：路径与表单见 docs/agents/reverse-apis.md「选课」
struct ZhjwCourseSelectService: CourseSelectAPI {

    private let getClient: @Sendable () async throws -> CookieClient
    private let invalidate: @Sendable () async -> Void
    private let log: AuthLogger

    init(auth: SsoRelayAuth, log: AuthLogger = .shared) {
        self.getClient = { try await auth.getClient() }
        self.invalidate = { await auth.invalidate() }
        self.log = log
    }

    /// 测试注入：直接给 CookieClient（StubURLProtocol 打桩）
    init(
        getClient: @escaping @Sendable () async throws -> CookieClient,
        invalidate: @escaping @Sendable () async -> Void = {},
        log: AuthLogger = .shared
    ) {
        self.getClient = getClient
        self.invalidate = invalidate
        self.log = log
    }

    private static let base = Constants.zhjwBase
    private static let indexReferer = "\(Constants.zhjwBase)/student/courseSelect/courseSelect/index"

    private static func url(_ path: String) -> URL {
        URL(string: base + path)!
    }

    private static let htmlHeaders: [String: String] = [
        "Accept": "text/html,*/*",
        "Referer": "\(Constants.zhjwBase)/",
        "User-Agent": Constants.userAgent,
    ]

    private static let ajaxHeaders: [String: String] = [
        "Accept": "application/json, text/javascript, */*; q=0.01",
        "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
        "Referer": indexReferer,
        "User-Agent": Constants.userAgent,
        "X-Requested-With": "XMLHttpRequest",
    ]

    private func run<T>(_ fn: @escaping (CookieClient) async throws -> T) async throws -> T {
        try await withAuthRetry(getClient, invalidate: invalidate, fn)
    }

    private func getPage(_ path: String, referer: String? = nil) async throws -> String {
        var headers = Self.htmlHeaders
        if let referer { headers["Referer"] = referer }
        return try await run { client in
            let resp = try await client.send(HTTPRequest(method: "GET", url: Self.url(path), headers: headers))
            let body = resp.bodyString
            try ZhjwApiService.checkRateLimit(body)
            try ZhjwApiService.checkSessionExpiry(body: body, statusCode: resp.statusCode)
            return body
        }
    }

    private func post(_ path: String, form: String) async throws -> String {
        try await run { client in
            let resp = try await client.send(HTTPRequest(
                method: "POST", url: Self.url(path), headers: Self.ajaxHeaders, body: Data(form.utf8)))
            let body = resp.bodyString
            try ZhjwApiService.checkRateLimit(body)
            try ZhjwApiService.checkSessionExpiry(body: body, statusCode: resp.statusCode)
            guard (200..<400).contains(resp.statusCode) else {
                throw SCUError.service(String(localized: "教务请求失败（HTTP \(resp.statusCode)）"), statusCode: resp.statusCode)
            }
            return body
        }
    }

    func fetchPhase() async throws -> CourseSelectPhase {
        CourseSelectParser.phase(try await getPage("/student/courseSelect/courseSelect/index"))
    }

    func fetchDropPhase() async throws -> CourseSelectPhase {
        CourseSelectParser.phase(try await getPage("/student/courseSelect/quitCourse/index"))
    }

    func queryCourses(_ query: CourseQuery) async throws -> CourseListResult {
        let body = try await post("/student/courseSelect/freeCourse/courseList",
                                  form: CourseSelectCodec.queryForm(query))
        return try CourseSelectParser.courseList(body)
    }

    /// 选课首页里「自由选课」页签的地址带 fajhh；不带方案号时这页没有查询表单（实测）
    func fetchQueryOptions(planNumber: String) async throws -> CourseQueryOptions {
        let plan = planNumber.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let html = try await getPage("/student/courseSelect/freeCourse/index?fajhh=\(plan)&fj=0", referer: Self.indexReferer)
        return CourseSelectParser.queryOptions(html)
    }

    func fetchCaptcha() async throws -> Data {
        try await run { client in
            let resp = try await client.send(HTTPRequest(
                method: "GET", url: Self.url("/student/courseSelect/selectCourse/getYzmPic"),
                headers: ["Accept": "image/*,*/*", "Referer": Self.indexReferer, "User-Agent": Constants.userAgent]))
            if resp.header("content-type")?.contains("text/html") == true {
                try ZhjwApiService.checkSessionExpiry(body: resp.bodyString, statusCode: resp.statusCode)
            }
            guard resp.statusCode == 200, !resp.body.isEmpty else {
                throw SCUError.service(String(localized: "选课验证码获取失败"), statusCode: resp.statusCode)
            }
            return resp.body
        }
    }

    func submit(form: String) async throws -> SubmitResponse {
        let body = try await post("/student/courseSelect/selectCourse/checkInputCodeAndSubmit", form: form)
        let response = CourseSelectParser.submitResponse(body)
        if case .rejected(let message) = response {
            log.i("XK", "submit rejected: \(message.prefix(80))")
        } else {
            log.i("XK", "submit accepted")
        }
        return response
    }

    func queryResult(redisKey: String, courseCount: Int) async throws -> SelectResultStatus {
        let body = try await post("/student/courseSelect/selectResult/query",
                                  form: CourseSelectCodec.resultForm(redisKey: redisKey, courseCount: courseCount))
        return CourseSelectParser.resultStatus(body)
    }

    func drop(form: String) async throws -> DropResponse {
        let body = try await post("/student/courseSelect/delCourse/deleteOne", form: form)
        let response = CourseSelectParser.dropResponse(body)
        log.i("XK", response.ok ? "drop accepted" : "drop rejected: \(response.message.prefix(80))")
        return response
    }
}

// MARK: - 组合操作：选一门、退一门（手动操作与抢课循环共用）

struct CourseSelector: Sendable {

    enum SelectOutcome: Equatable, Sendable {
        /// 已在已选课程里确认（附那一条，含「拟选」等状态）
        case selected(SelectedCourse)
        /// 选课未开放（教务原话）
        case closed(String)
        /// 被拒（教务原话 + 处理方式）
        case failed(String, SelectFailureKind)
        /// 提交被受理，但轮询后没在已选课程里找到（附结果说明）
        case unconfirmed(String)

        /// 没选上的原因（选上时是选课状态名）
        var message: String {
            switch self {
            case .selected(let hit): return hit.statusName
            case .closed(let message), .failed(let message, _): return message
            case .unconfirmed(let note): return CourseSelector.unconfirmedText(note)
            }
        }
    }

    enum DropOutcome: Equatable, Sendable {
        case dropped
        case closed(String)
        case failed(String)
    }

    enum SwapOutcome: Equatable, Sendable {
        /// 换成了（新班那一条）
        case swapped(SelectedCourse)
        /// 原来的班没退掉，什么都没变（closed = 选课未开放）
        case dropFailed(String, closed: Bool)
        /// 新班没选上（原因），原来的班已选回
        case restored(String)
        /// 新班没选上，原来的班也没选回（原因、选不回的原因）
        case lost(String, rollback: String)
    }

    struct Report<Outcome: Sendable>: Sendable {
        var outcome: Outcome
        /// 确认时拉到的最新已选课程（拉取失败为 nil）
        var selected: [SelectedCourse]?
    }

    let api: any CourseSelectAPI
    /// 原样识别结果（可能多出干扰线认成的字符），这里取末 4 位
    let ocr: @Sendable (Data) async -> String?
    let sleep: @Sendable (Duration) async throws -> Void

    static let captchaAttempts = 3
    static let resultPolls = 10

    init(
        api: any CourseSelectAPI,
        ocr: @escaping @Sendable (Data) async -> String?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.ocr = ocr
        self.sleep = sleep
    }

    /// 识别结果只留数字与小写字母、取末 4 位（参考脚本同样取 [-4:]：干扰线偶尔被认成多出的字符）
    static func normalizeCaptcha(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let chars = raw.lowercased().filter { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "z") }
        guard chars.count >= 4 else { return nil }
        return String(chars.suffix(4))
    }

    private func recognizeCaptcha() async throws -> String? {
        for _ in 0..<Self.captchaAttempts {
            let image = try await api.fetchCaptcha()
            if let code = Self.normalizeCaptcha(await ocr(image)) { return code }
        }
        return nil
    }

    /// 选一门：取 token → 识别验证码 → 提交（验证码错换一张，共 3 次）→ 轮询结果 → 查已选课程确认
    func select(_ target: ClassRef, planNumber: String?) async throws -> Report<SelectOutcome> {
        var lastCaptchaMessage = String(localized: "验证码识别失败")
        for attempt in 1...Self.captchaAttempts {
            let phase = try await api.fetchPhase()
            guard case .open(let token, let pagePlan) = phase else {
                if case .closed(let notice) = phase { return Report(outcome: .closed(notice), selected: nil) }
                break
            }
            guard let code = try await recognizeCaptcha() else {
                return Report(outcome: .failed(lastCaptchaMessage, .captcha), selected: nil)
            }
            let form = CourseSelectCodec.submitForm(
                courseId: target.courseId, classId: target.classId, term: target.term, name: target.name,
                planNumber: Self.nonEmpty(planNumber) ?? pagePlan ?? "", captcha: code, token: token)
            switch try await api.submit(form: form) {
            case .rejected(let message):
                let kind = SelectFailureKind.classify(message)
                if kind == .captcha && attempt < Self.captchaAttempts {
                    lastCaptchaMessage = message
                    continue
                }
                if kind == .closed { return Report(outcome: .closed(message), selected: nil) }
                return Report(outcome: .failed(message, kind), selected: nil)
            case .accepted(let redisKey):
                var messages: [String] = []
                var rejection: String?
                for _ in 0..<Self.resultPolls {
                    try await sleep(.seconds(1))
                    let status = try await api.queryResult(redisKey: redisKey, courseCount: 1)
                    if !status.messages.isEmpty { messages = status.messages }
                    if status.isFinished {
                        rejection = status.rejection
                        break
                    }
                }
                let list = try await api.queryCourses(keyword: target.courseId)
                if let hit = list.selected?.first(where: { $0.courseId == target.courseId && $0.classId == target.classId }) {
                    return Report(outcome: .selected(hit), selected: list.selected)
                }
                // 教务处理完并给了拒绝原话：按原话分类（院系限制等不再重试，余量不足下一轮再试）
                if let rejection {
                    let kind = SelectFailureKind.classify(rejection)
                    if kind == .closed { return Report(outcome: .closed(rejection), selected: list.selected) }
                    return Report(outcome: .failed(rejection, kind), selected: list.selected)
                }
                let note = messages.joined(separator: "；")
                return Report(
                    outcome: .unconfirmed(note.isEmpty ? String(localized: "提交后没有在已选课程里找到") : note),
                    selected: list.selected)
            }
        }
        return Report(outcome: .failed(lastCaptchaMessage, .captcha), selected: nil)
    }

    /// 当场换班（选课模式）：先退现在的班、再选新班（教务不让同一门课同时选两个班）；新班没选上
    /// （被拒、出错、未确认都算）就把原来的班选回来，同守护服务器换课的回滚（`xkguard` rollback）。
    /// 选回放在不继承取消的任务里：退掉的课必须尽力选回
    func swap(dropping current: SelectedCourse, for target: ClassRef, planNumber: String?) async throws -> Report<SwapOutcome> {
        let dropped = try await drop(current, planNumber: planNumber)
        switch dropped.outcome {
        case .dropped:
            break
        case .closed(let notice):
            return Report(outcome: .dropFailed(notice, closed: true), selected: dropped.selected)
        case .failed(let message):
            return Report(outcome: .dropFailed(message, closed: false), selected: dropped.selected)
        }
        var latest = dropped.selected
        let reason: String
        do {
            let report = try await select(target, planNumber: planNumber)
            if let list = report.selected { latest = list }
            if case .selected(let hit) = report.outcome {
                return Report(outcome: .swapped(hit), selected: latest)
            }
            reason = report.outcome.message
        } catch {
            reason = error.localizedDescription
        }
        let selector = self
        do {
            let back = try await Task { try await selector.select(current.ref, planNumber: planNumber) }.value
            if let list = back.selected { latest = list }
            if case .selected = back.outcome {
                return Report(outcome: .restored(reason), selected: latest)
            }
            return Report(outcome: .lost(reason, rollback: back.outcome.message), selected: latest)
        } catch {
            return Report(outcome: .lost(reason, rollback: error.localizedDescription), selected: latest)
        }
    }

    /// 「提交后没有在已选课程里找到：选课成功！」；结果里没有说明时只说前半句
    static func unconfirmedText(_ note: String) -> String {
        let lead = String(localized: "提交后没有在已选课程里找到")
        return note.isEmpty || note == lead ? lead : String(localized: "提交后没有在已选课程里找到：\(note)")
    }

    /// 退一门：取退课页 token → 退课 → 查已选课程确认已不在
    func drop(_ course: SelectedCourse, planNumber: String?) async throws -> Report<DropOutcome> {
        let phase = try await api.fetchDropPhase()
        guard case .open(let token, let pagePlan) = phase else {
            if case .closed(let notice) = phase { return Report(outcome: .closed(notice), selected: nil) }
            return Report(outcome: .closed(String(localized: "当前不在选课时间")), selected: nil)
        }
        let plan = Self.nonEmpty(course.planNumber) ?? Self.nonEmpty(planNumber) ?? pagePlan ?? ""
        let response = try await api.drop(form: CourseSelectCodec.dropForm(
            courseId: course.courseId, classId: course.classId, planNumber: plan, token: token))
        let list = try await api.queryCourses(keyword: course.courseId)
        let stillThere = list.selected?.contains { $0.courseId == course.courseId && $0.classId == course.classId }
        if stillThere == false {
            return Report(outcome: .dropped, selected: list.selected)
        }
        if SelectFailureKind.classify(response.message) == .closed {
            return Report(outcome: .closed(response.message), selected: list.selected)
        }
        let message = response.ok ? String(localized: "退课后仍在已选课程里") : response.message
        return Report(outcome: .failed(message), selected: list.selected)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
