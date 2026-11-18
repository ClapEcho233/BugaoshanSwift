#if DEBUG
import Foundation

/// 调试场景：启动参数 `-ZhidaoMock signedOut|ready|expired`。`AppEnvironment.zhidao` 换成接内存桩的客户端：
/// 会话只在内存（不读写钥匙串），登录、课程、群组、签到回包全由本地生成，不向知到发任何请求。
/// - signedOut：未登录；第一次登录回 -4 要验证码（验证码 sheet 加载的是真实的官方页面，拖滑块要真人），
///   之后再点「登录」直接成功，用来看登录后的界面
/// - ready：已登录；课程群聊两个（校内课「大学物理」当前没有签到；「心理健康」群同下）+ 在学课程两门，
///   「心理健康」有手势、位置、二维码签到各一个在进行中（约 10 分钟后截止）。
///   手势画「Z」（1235789）才算对，其余回「手势错误」；位置签到总是成功；二维码签到在扫码页点
///   「模拟扫码（调试）」交回 `qrContent`，解析成本场签到（模拟器没有相机）
/// - expired：已登录但课程接口回 401，看登录失效回到登录门
/// **不要拿真实或编造的账号去打真实登录接口**，真实联调要用户本人当次授权
enum ZhidaoMock {
    static var scenario: String? {
        UserDefaults.standard.string(forKey: "ZhidaoMock")
    }

    /// 扫码页「模拟扫码（调试）」交回的二维码原文
    static let qrContent = "bugaoshan-mock-qr-s3"

    static func client() -> ZhidaoClient? {
        guard let scenario else { return nil }
        var initial: [String: String] = [:]
        if scenario != "signedOut" {
            let session = ZhidaoSession(userID: "10001", uuid: "mock-uuid", authorization: "mock-jwt",
                                        displayName: nil, grayTag: nil)
            initial[ZhidaoClient.sessionStorageKey] = (try? JSONEncoder().encode(session))
                .map { String(decoding: $0, as: UTF8.self) }
        }
        return ZhidaoClient(secure: MemorySecureStore(initial: initial),
                            api: ZhidaoAPI(transport: Transport(scenario: scenario)))
    }

    private actor Transport: HTTPTransport {
        let scenario: String
        private var loginAttempts = 0
        private var signed: [String: Date] = [:]
        private let createdAt = Date().addingTimeInterval(-120)

        init(scenario: String) { self.scenario = scenario }

        func request(_ request: HTTPRequest) async throws -> HTTPResponse {
            try? await Task.sleep(for: .milliseconds(450))
            let path = request.url.path
            let fields = Self.form(request.body)
            var status = 200
            let body: String
            if path.hasSuffix("byAccountV5") {
                loginAttempts += 1
                body = loginAttempts == 1
                    ? #"{"status":"200","msg":"请求成功","rt":{"status":-4,"msg":"滑动验证码错误"}}"#
                    : Self.loginSuccess()
            } else if scenario == "expired" {
                status = 401
                body = "{}"
            } else if path.hasSuffix("getStudyingCourseListV6") {
                body = Self.courses
            } else if path.hasSuffix("queryStudingListV3") {
                body = #"{"status":"200","msg":"请求成功","rt":[{"id":"9001","name":"大学物理（理工）（模拟）","type":7,"mapUid":"9002","isdelete":0},{"id":"9003","name":"虚拟仿真实验（模拟）","className":"虚拟仿真实验班","teacherName":"王老师","isdelete":0}]}"#
            } else if path.hasSuffix("chatGroupList") {
                body = Self.groups
            } else if path.hasSuffix("findStudentGroupId") {
                body = #"{"status":200,"rt":{"resultStatus":1,"groupId":"\#(fields["recruitId"] == "201" ? "g1" : "g2")"}}"#
            } else if path.hasSuffix("checkSigninList") {
                body = fields["groupId"] == "g1"
                    ? #"{"status":200,"rt":{"resultStatus":1,"signinList":[{"checkId":"s1","checkType":2},{"checkId":"s2","checkType":1},{"checkId":"s3","checkType":3}]}}"#
                    : #"{"status":200,"rt":{"resultStatus":1,"signinList":[]}}"#
            } else if path.hasSuffix("findVideoQrcodeMapDtoByQRCode") {
                let expire = Self.ms(Date().addingTimeInterval(10))
                body = fields["url"] == ZhidaoMock.qrContent
                    ? #"{"status":200,"currentTime":\#(Self.ms(Date())),"rt":{"codeType":"QR_SIGN","signInfo":{"signId":"s3","expireTime":\#(expire),"signType":3}}}"#
                    : #"{"status":200,"rt":{"codeType":"COURSE"}}"#
            } else if path.hasSuffix("chatCheckInfo") {
                body = detail(fields["checkId"] ?? "")
            } else if path.hasSuffix("chatStudentCheck") {
                let id = fields["checkId"] ?? ""
                if id == "s1", fields["checkGesture"] != "1235789" {
                    body = #"{"status":200,"rt":{"resultStatus":false,"resultMessage":"手势错误（模拟）"}}"#
                } else {
                    signed[id] = Date()
                    body = #"{"status":200,"currentTime":\#(Self.ms(Date())),"rt":{"resultStatus":true,"resultMessage":"签到成功（模拟）"}}"#
                }
            } else if path.hasSuffix("chatCheckStudentHistory") {
                body = history(groupID: fields["groupId"] ?? "")
            } else {
                status = 404
                body = "{}"
            }
            return HTTPResponse(statusCode: status, headers: [:], body: Data(body.utf8), finalURL: request.url)
        }

        private func detail(_ id: String) -> String {
            let type = Self.type(of: id)
            let checkedAt = signed[id]
            let status = checkedAt == nil ? 3 : 2
            let checkTime = checkedAt.map { #","checkTime":\#(Self.ms($0))"# } ?? ""
            let location = type == 1 ? #","locationName":"望江校区 第一教学楼","checkRangeMetre":200"# : ""
            return #"{"status":200,"currentTime":\#(Self.ms(Date())),"rt":{"resultStatus":true,"checkId":"\#(id)","checkType":\#(type),"checkStatus":\#(status),"createTime":\#(Self.ms(createdAt)),"checkDurationTime":720000\#(checkTime)\#(location)}}"#
        }

        private func history(groupID: String) -> String {
            let day: TimeInterval = 86_400
            var records = [
                #"{"checkId":"h1","checkStatus":2,"checkType":2,"checkTime":\#(Self.ms(Date().addingTimeInterval(-7 * day)))}"#,
                #"{"checkId":"h2","checkStatus":1,"checkType":1,"checkReason":"病假"}"#,
                #"{"checkId":"h3","checkStatus":2,"checkType":1,"checkTime":\#(Self.ms(Date().addingTimeInterval(-21 * day)))}"#,
            ]
            for (id, date) in signed.sorted(by: { $0.value > $1.value }) {
                records.insert(#"{"checkId":"\#(id)","checkStatus":2,"checkType":\#(Self.type(of: id)),"checkTime":\#(Self.ms(date))}"#, at: 0)
            }
            if groupID == "g9" {
                records = [#"{"checkId":"p1","checkStatus":2,"checkType":3,"checkTime":\#(Self.ms(Date().addingTimeInterval(-2 * day)))}"#]
            } else if groupID != "g1" {
                records = []
            }
            let checked = records.filter { $0.contains(#""checkStatus":2"#) }.count
            let unchecked = records.count - checked
            let rate = records.isEmpty ? "0%" : "\(checked * 100 / records.count)%"
            return #"{"status":200,"rt":{"resultStatus":1,"checkedTimes":\#(checked),"unCheckedTimes":\#(unchecked),"checkedRate":"\#(rate)","checkStudentHistory":[\#(records.joined(separator: ","))]}}"#
        }

        private static func type(of id: String) -> Int {
            switch id {
            case "s2": 1
            case "s3": 3
            default: 2
            }
        }

        private static func loginSuccess() -> String {
            let jinfo = (try? ZhidaoCrypto.encrypt(#"{"jwt":"mock-jwt"}"#)) ?? ""
            return #"{"status":"200","rt":{"status":1,"userId":10001,"userUUID":"mock-uuid","jinfo":"\#(jinfo)"}}"#
        }

        /// 校内课「大学物理」只在课程群聊里（不在在学课程），当前没有进行中的签到
        private static let groups = #"{"status":200,"rt":{"groups":[{"groupId":"g9","groupName":"大学物理（下）（模拟）","groupCreatorName":"王老师","termName":"2026-2027 第一学期","isClassGroup":1,"isCourseGroup":0},{"groupId":"g1","groupName":"大学生心理健康教育（模拟）","groupCreatorName":"张老师","isCourseGroup":1,"recruitId":"201"},{"groupId":"g0","groupName":"已解散（模拟）","isDismssed":true}]}}"#

        private static let courses = #"{"status":"200","rt":[{"courseId":101,"recruitId":"201","classId":301,"courseName":"大学生心理健康教育（模拟）","teacherName":"张老师","schoolName":"四川大学","startTime":"2026-09-01 00:00:00","endTime":"2027-01-10 23:59:59"},{"courseId":102,"recruitId":"202","courseName":"中华诗词之美（模拟）","teacherName":"李老师","schoolName":"四川大学","startTime":"2026-09-08 00:00:00","endTime":"2026-12-31 23:59:59"}]}"#

        private static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

        private static func form(_ body: Data?) -> [String: String] {
            guard let body else { return [:] }
            var result: [String: String] = [:]
            for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
                let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pieces.count == 2 else { continue }
                result[String(pieces[0]).removingPercentEncoding ?? ""] = String(pieces[1]).removingPercentEncoding
            }
            return result
        }
    }

    /// 预置内容的内存存储；字典由锁保护，故 @unchecked Sendable
    private final class MemorySecureStore: SecureStore, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String]

        init(initial: [String: String]) {
            storage = initial
        }

        func read(_ key: String) async -> String? { lock.withLock { storage[key] } }
        func write(_ key: String, _ value: String) async { lock.withLock { storage[key] = value } }
        func delete(_ key: String) async { _ = lock.withLock { storage.removeValue(forKey: key) } }
    }
}
#endif
