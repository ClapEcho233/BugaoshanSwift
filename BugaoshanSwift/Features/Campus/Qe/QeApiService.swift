import Foundation

// MARK: - 综测 PhoneAPI 静态 HTTP 层
// Base https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api；纯 Bearer 无 Cookie；
// Referer 固定 H5 入口；UA 必须移动端（xsc 网关拦桌面 UA → 403）。

struct QeService {

    static let base = "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api"
    static let referer = "https://xsc.scu.edu.cn/QEPhone/Phone/index.html"

    /// 测试注入点（生产恒为 nil → URLSessionTransport；单测里换 StubTransport 打桩）
    nonisolated(unsafe) static var transportOverride: HTTPTransport?
    private static var transport: HTTPTransport { transportOverride ?? URLSessionTransport() }

    private static func authHeaders(_ token: String) -> [String: String] {
        [
            "Accept": "application/json, text/plain, */*",
            "Referer": referer,
            // 与 SSO/token 签发同源 UA（token 与 UA 绑定；xsc PhoneAPI 路径
            // 对桌面 UA 不拦截，仅 /QEPhone/ 根路径会被 WAF 拦）
            "User-Agent": Constants.userAgent,
            "Authorization": "Bearer \(token)",
        ]
    }

    private static func formHeaders(_ token: String) -> [String: String] {
        var headers = authHeaders(token)
        headers["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8"
        return headers
    }

    /// 表单体编码（a=1&b=2；值做 queryComponent 编码）
    private static func formBody(_ fields: [String: String]) -> Data {
        let pairs = fields
            .sorted { $0.key < $1.key }
            .map { "\(FormEncoding.encode($0.key))=\(FormEncoding.encode($0.value))" }
        return Data(pairs.joined(separator: "&").utf8)
    }

    private static func execute(_ api: String, _ request: HTTPRequest) async throws -> [String: Any] {
        let resp: HTTPResponse
        do {
            resp = try await transport.request(request)
        } catch {
            throw SCUError.service(String(localized: "[\(api)] 网络请求失败: \(error.localizedDescription)"))
        }
        // 综测 token 过期：HTTP 401（SPA 侧即清 token 重新登录）
        if resp.statusCode == 401 {
            throw SCUError.unauthenticated(String(localized: "综测登录已过期"))
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw SCUError.service(String(localized: "[\(api)] HTTP 错误: \(resp.statusCode)"), statusCode: resp.statusCode)
        }
        guard let json = try? SafeJSON.parseObject(resp.bodyString, api: api) else {
            throw SCUError.service(String(localized: "[\(api)] 响应解析失败"))
        }
        return json
    }

    private static func get(
        _ api: String, path: String, token: String,
        query: [String: String] = [:]
    ) async throws -> [String: Any] {
        var comps = URLComponents(string: "\(base)\(path)")!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        let request = HTTPRequest(method: "GET", url: comps.url!, headers: authHeaders(token))
        return try await execute(api, request)
    }

    private static func post(
        _ api: String, path: String, token: String,
        form: [String: String]
    ) async throws -> [String: Any] {
        try await post(api, path: path, token: token, body: formBody(form))
    }

    private static func post(
        _ api: String, path: String, token: String,
        body: Data
    ) async throws -> [String: Any] {
        let request = HTTPRequest(
            method: "POST", url: URL(string: "\(base)\(path)")!,
            headers: formHeaders(token), body: body
        )
        return try await execute(api, request)
    }

    // MARK: 端点

    /// 首页（五育统计 + 报告确认状态）
    static func getIndex(token: String) async throws -> QeIndex {
        let json = try await get("GetIndex", path: "/StudentJudge2/GetIndex", token: token)
        return QeIndex.fromJson(json)
    }

    /// 活动列表（五育筛选/进行中-已结束/名称搜索/分页）
    static func getActivityPageList(
        token: String,
        status: Int,               // 1 进行中（可报名）/ 2 已结束
        typeId: String,            // "" 全部 / 0001~0005 五育
        pageIndex: Int,
        yearTime: String = "",
        publishUnitNo: String = "",
        actionType: String = "",
        activityLevel: String = "",
        activityName: String = "",
        cyStatus: String = "",
        ddType: String = ""
    ) async throws -> QeActivityListResult {
        let json = try await get(
            "GetActivityPageList",
            path: "/StudentJudge2/GetActivityPageList",
            token: token,
            query: [
                "status": String(status),
                "yearTime": yearTime,
                "publishUnitNo": publishUnitNo,
                "actionType": actionType,
                "activityLevel": activityLevel,
                "activityName": activityName,
                "cyStatus": cyStatus,
                "ddType": ddType,
                "typeId": typeId,
                "pageIndex": String(pageIndex),
            ]
        )
        return QeActivityListResult.fromJson(json)
    }

    /// 活动详情
    static func getActivityDetail(token: String, id: String) async throws -> QeActivityDetail {
        let json = try await get(
            "GetActivityDetail", path: "/StudentJudge2/GetActivityDetail",
            token: token, query: ["id": id]
        )
        return QeActivityDetail.fromJson(json)
    }

    /// 报名（UserRole 可选；详情页有参与角色选择时传）
    static func saveApplyActivity(token: String, actionId: String, userRole: String = "")
    async throws -> QeActionResult {
        var form = ["ActionId": actionId]
        if !userRole.isEmpty { form["UserRole"] = userRole }
        let json = try await post(
            "SaveApplyActivity", path: "/StudentJudge2/SaveApplyActivity",
            token: token, form: form
        )
        return QeActionResult.fromJson(json)
    }

    /// 取消报名
    static func cancelApply(token: String, actionId: String) async throws -> QeActionResult {
        let json = try await get(
            "CancelApply", path: "/StudentJudge2/CancelApply",
            token: token, query: ["id": actionId]
        )
        return QeActionResult.fromJson(json)
    }

    /// 待签到列表
    static func getSignInActivityList(token: String, pageIndex: Int) async throws -> QePageData<QeSignItem> {
        let json = try await get(
            "GetSignInActivityList", path: "/StudentJudge/GetSignInActivityList",
            token: token, query: ["pageIndex": String(pageIndex)]
        )
        return QePageData(
            currentPage: SafeJSON.int(json["CurrentPage"], fallback: 1),
            totalPages: SafeJSON.int(json["TotalPages"], fallback: 1),
            totalItems: SafeJSON.int(json["TotalItems"]),
            items: SafeJSON.objectList(json["Items"] as? [Any] ?? []).map(QeSignItem.fromJson)
        )
    }

    /// 签到信息（进入签到页拉取；提交时原样回传补充字段）
    static func getSignInActivityInfo(token: String, id: String, qdType: String) async throws -> QeSignInfo {
        let json = try await get(
            "GetSignInActivityInfo", path: "/StudentJudge/GetSignInActivityInfo",
            token: token, query: ["Id": id, "QDType": qdType]
        )
        return QeSignInfo(raw: json)
    }

    /// 提交签到/签退：H5 为 `$qs.stringify({model: Info})`，Info 展开成
    /// `model[Id]=…&model[FileList][0][Address]=…` 方括号表单。
    /// 不能把 Info 序列化成 JSON 塞进单个 model 字段：服务端绑定不到 Id，回「没有活动信息」
    static func saveStuActivitySign(token: String, info: QeSignInfo) async throws -> QeActionResult {
        let json = try await post(
            "SaveStuActivitySgin", path: "/StudentJudge/SaveStuActivitySgin",
            token: token, body: QsFormEncoding.body(["model": info.raw])
        )
        return QeActionResult.fromJson(json)
    }

    /// 定位反查（服务端把坐标规范化为签到地址）
    static func getActivityLocation(token: String, id: String, lng: Double, lat: Double)
    async throws -> QeLocationResult {
        let json = try await post(
            "GetActivityLocation", path: "/StudentJudge/GetActivityLocation",
            token: token, form: ["Id": id, "lng": String(lng), "lat": String(lat)]
        )
        let data = json["data"] as? [String: Any] ?? [:]
        return QeLocationResult(
            lat: SafeJSON.double(data["lat"]),
            lng: SafeJSON.double(data["lng"]),
            addr: SafeJSON.string(data["addr"])
        )
    }

    /// 签到照片/附件上传（H5 实测：表单字段 bytes=base64 data URL, t=s, cf=ActionSign；
    /// 返回 {et:1, data:"路径|..."}，路径填回 FileList[].Address）
    static func uploadSignFile(token: String, uploadUrl: String, dataUrl: String)
    async throws -> String {
        let request = HTTPRequest(
            method: "POST",
            url: URL(string: uploadUrl)!,
            headers: formHeaders(token),
            body: formBody(["bytes": dataUrl, "t": "s", "cf": "ActionSign"])
        )
        let json = try await execute("upload-sign-file", request)
        guard SafeJSON.int(json["et"]) == 1 else {
            throw SCUError.service(SafeJSON.string(json["em"], fallback: String(localized: "文件上传失败")))
        }
        let data = SafeJSON.string(json["data"])
        let address = data.split(separator: "|").first.map(String.init) ?? data
        guard !address.isEmpty else {
            throw SCUError.service(String(localized: "上传响应缺少文件地址"))
        }
        return address
    }

    /// 综测报告确认页
    static func getEvaluationReportPage(token: String) async throws -> QeReportOrder {
        let json = try await get(
            "GetEvaluationReportPage", path: "/StudentJudge2/GetEvaluationReportPage", token: token
        )
        return QeReportOrder.fromJson(json)
    }

    /// 综测报告确认提交
    static func saveReportConfirm(token: String) async throws -> QeActionResult {
        let json = try await get(
            "SaveReportConfirm", path: "/StudentJudge2/SaveReportConfirm", token: token
        )
        return QeActionResult.fromJson(json)
    }

    /// 综测报告学年列表（yearTime 空 = 全部）
    static func getEvaluationReportList(token: String, yearTime: String = "") async throws -> QeReportListResult {
        let json = try await get(
            "GetEvaluationReportList", path: "/StudentJudge2/GetEvaluationReportList",
            token: token, query: ["yearTime": yearTime]
        )
        return QeReportListResult.fromJson(json)
    }

    /// 综测报告详情（typeId：2=专业学习；0001~0005 五育页签）
    static func getEvaluationReport(token: String, id: String, typeId: String) async throws -> QeReportDetail {
        let json = try await get(
            "GetEvaluationReport", path: "/StudentJudge2/GetEvaluationReport",
            token: token, query: ["Id": id, "typeId": typeId]
        )
        return QeReportDetail.fromJson(json)
    }
}

// MARK: - qs 表单编码

/// 复刻 H5 `this.$qs.stringify(obj)`（vendor 内置 qs，默认选项）：
/// 嵌套对象/数组展开为方括号键（arrayFormat=indices，不用点号）；null → 空值；
/// 空数组/空对象不产生任何键；键与值都按 RFC 3986 编码（空格 %20、方括号 %5B%5D）。
/// 综测服务端（ASP.NET）按这种形态绑定复杂参数。
enum QsFormEncoding {

    static func body(_ fields: [String: Any]) -> Data {
        let encoded = fields.keys.sorted()
            .flatMap { pairs(fields[$0], prefix: $0) }
            .map { "\(FormEncoding.encodeComponent($0.key))=\(FormEncoding.encodeComponent($0.value))" }
        return Data(encoded.joined(separator: "&").utf8)
    }

    /// 展开为未编码的键值对（qs 按 Object.keys 顺序，这里按键排序保证确定性，服务端不依赖顺序）
    static func pairs(_ value: Any?, prefix: String) -> [(key: String, value: String)] {
        switch value {
        case nil:
            return []  // JS undefined：qs 跳过
        case is NSNull:
            return [(prefix, "")]
        case let string as String:
            return [(prefix, string)]
        case let dict as [String: Any]:
            return dict.keys.sorted().flatMap { pairs(dict[$0], prefix: "\(prefix)[\($0)]") }
        case let array as [Any]:
            return array.enumerated().flatMap { pairs($1, prefix: "\(prefix)[\($0)]") }
        case let number as NSNumber:
            return [(prefix, jsString(number))]
        case let other?:
            return [(prefix, String(describing: other))]
        }
    }

    /// JS `String(value)`：布尔为 true/false；整数原样；浮点整值不带 .0（104.0 → "104"）
    private static func jsString(_ number: NSNumber) -> String {
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        switch UInt8(bitPattern: number.objCType.pointee) {
        case UInt8(ascii: "d"), UInt8(ascii: "f"):
            let double = number.doubleValue
            if double == double.rounded(), abs(double) < 1e15 {
                return String(Int64(double))
            }
            return "\(double)"
        default:
            return number.stringValue
        }
    }
}

// MARK: - 实例包装（token 获取 + 过期一次重试，对齐 CcylApiService.run 语义）

struct QeApiService {
    let auth: XscQeAuth

    init(auth: XscQeAuth) {
        self.auth = auth
    }

    private func run<T: Sendable>(_ fn: @Sendable (_ token: String) async throws -> T) async throws -> T {
        try await auth.ensureAuthenticated()
        guard let token = await auth.tokenIfBound() else {
            throw SCUError.unauthenticated(String(localized: "综测未登录"))
        }
        do {
            return try await fn(token)
        } catch let error as SCUError where error.isUnauthenticated {
            // token 过期：静默重走 SSO 后重放一次
            let ok = await auth.recoverExpiredSession(failedToken: token)
            guard ok else {
                throw SCUError.unauthenticated(String(localized: "综测登录已过期，重新登录失败"))
            }
            guard let newToken = await auth.tokenIfBound() else {
                throw SCUError.unauthenticated(String(localized: "综测未登录"))
            }
            return try await fn(newToken)
        }
    }

    // MARK: - API 表面

    func getIndex() async throws -> QeIndex {
        try await run { try await QeService.getIndex(token: $0) }
    }

    func getActivityPageList(
        status: Int, typeId: String, pageIndex: Int,
        yearTime: String = "", actionType: String = "", activityLevel: String = "",
        activityName: String = "", cyStatus: String = "", ddType: String = "", publishUnitNo: String = ""
    ) async throws -> QeActivityListResult {
        try await run {
            try await QeService.getActivityPageList(
                token: $0, status: status, typeId: typeId, pageIndex: pageIndex,
                yearTime: yearTime, publishUnitNo: publishUnitNo, actionType: actionType,
                activityLevel: activityLevel, activityName: activityName,
                cyStatus: cyStatus, ddType: ddType
            )
        }
    }

    /// 拉取全部「已参与」活动（逐页直到末页；上限 20 页防异常分页死循环）
    func getAllParticipatedActivities() async throws -> [QeActivityItem] {
        var items: [QeActivityItem] = []
        var page = 1
        var totalPages = 1
        repeat {
            let result = try await getActivityPageList(
                status: QeActivityListStatus.participated.rawValue, typeId: "", pageIndex: page
            )
            items += result.page.items
            totalPages = result.page.totalPages
            page += 1
        } while page <= totalPages && page <= 20
        return items
    }

    func getActivityDetail(id: String) async throws -> QeActivityDetail {
        try await run { try await QeService.getActivityDetail(token: $0, id: id) }
    }

    func saveApplyActivity(actionId: String, userRole: String = "") async throws -> QeActionResult {
        try await run { try await QeService.saveApplyActivity(token: $0, actionId: actionId, userRole: userRole) }
    }

    func cancelApply(actionId: String) async throws -> QeActionResult {
        try await run { try await QeService.cancelApply(token: $0, actionId: actionId) }
    }

    func getSignInActivityList(pageIndex: Int) async throws -> QePageData<QeSignItem> {
        try await run { try await QeService.getSignInActivityList(token: $0, pageIndex: pageIndex) }
    }

    func getSignInActivityInfo(id: String, qdType: String) async throws -> QeSignInfo {
        try await run { try await QeService.getSignInActivityInfo(token: $0, id: id, qdType: qdType) }
    }

    func saveStuActivitySign(info: QeSignInfo) async throws -> QeActionResult {
        try await run { try await QeService.saveStuActivitySign(token: $0, info: info) }
    }

    func getActivityLocation(id: String, lng: Double, lat: Double) async throws -> QeLocationResult {
        try await run { try await QeService.getActivityLocation(token: $0, id: id, lng: lng, lat: lat) }
    }

    func uploadSignFile(uploadUrl: String, dataUrl: String) async throws -> String {
        try await run { try await QeService.uploadSignFile(token: $0, uploadUrl: uploadUrl, dataUrl: dataUrl) }
    }

    func getEvaluationReportPage() async throws -> QeReportOrder {
        try await run { try await QeService.getEvaluationReportPage(token: $0) }
    }

    func saveReportConfirm() async throws -> QeActionResult {
        try await run { try await QeService.saveReportConfirm(token: $0) }
    }

    func getEvaluationReportList(yearTime: String = "") async throws -> QeReportListResult {
        try await run { try await QeService.getEvaluationReportList(token: $0, yearTime: yearTime) }
    }

    func getEvaluationReport(id: String, typeId: String) async throws -> QeReportDetail {
        try await run { try await QeService.getEvaluationReport(token: $0, id: id, typeId: typeId) }
    }
}
