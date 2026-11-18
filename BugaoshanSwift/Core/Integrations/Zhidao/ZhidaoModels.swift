import Foundation
import CoreFoundation

enum ZhidaoError: LocalizedError, Equatable, Sendable {
    case loginRequired
    case captchaRequired
    case invalidInput
    case invalidResponse
    case network
    case http(Int)
    case rejected(code: Int?, message: String)
    case busy
    case sessionChanged
    case signInUnavailable
    /// 扫到的不是签到二维码（加课、加群、直播等其他码）
    case qrCodeUnsupported
    /// 是签到码，但属于别的签到（原生「请从课堂中进入扫对应的课堂二维码」）
    case qrCodeMismatch
    /// 服务端解析不出签到信息：动态码过期或已失效（原生提示「二维码已过期」）
    case qrCodeExpired

    var errorDescription: String? {
        switch self {
        case .loginRequired: String(localized: "请先登录知到")
        case .captchaRequired: String(localized: "请先完成知到滑动验证码")
        case .invalidInput: String(localized: "知到请求参数不完整或无效")
        case .invalidResponse: String(localized: "知到返回了无法识别的数据")
        case .network: String(localized: "知到网络请求失败，请稍后重试")
        case .http(let status): String(localized: "知到请求失败（HTTP \(status)）")
        case .rejected(_, let message): message
        case .busy: String(localized: "知到操作正在进行，请稍后重试")
        case .sessionChanged: String(localized: "知到账号已变更，请重新加载")
        case .signInUnavailable: String(localized: "此知到签到当前无法提交，请刷新签到详情")
        case .qrCodeUnsupported: String(localized: "这不是知到签到二维码")
        case .qrCodeMismatch: String(localized: "这个二维码不属于本次签到，请扫老师当前投屏的签到码")
        case .qrCodeExpired: String(localized: "二维码已过期，请重新扫描")
        }
    }
}

struct ZhidaoLoginInput: Equatable, Sendable {
    var account: String
    var password: String
    var areaCode = "86"
    /// 验证码 H5 交互完成得到的原始票据；后端不生成、不复用票据。
    var validate: String? = nil

    var normalizedAccount: String {
        account.replacingOccurrences(of: " ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        !normalizedAccount.isEmpty && !password.isEmpty &&
            (normalizedAccount.contains("@") || !areaCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

/// 原生 WTWYSliderVerificationView 与官方 base2 H5 的协议，不包含 WebView/UI。
enum ZhidaoCaptcha {
    static let successHandlerName = "verifySuccess"
    static let closeHandlerName = "verifyClose"
    static let failureHandlerName = "verifyFailed"

    /// 参数是 verifySuccess 的 data 对象序列化结果；不是整个桥消息或随机 randstr。
    static func validationTicket(from data: Data) throws -> String {
        let payload = try ZhidaoPayload.object(data)
        guard let validate = payload["validate"] as? String,
              !validate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZhidaoError.invalidResponse
        }
        return validate
    }
}

/// 只持久化原生业务所需的身份和 JWT，不保存密码、原始登录回包或推送 token。
struct ZhidaoSession: Codable, Equatable, Sendable {
    let userID: String
    let uuid: String
    let authorization: String
    let displayName: String?
    let grayTag: String?
}

/// 不把 courseId、recruitId、classId、groupId 混作一个 ID。
struct ZhidaoCourse: Identifiable, Equatable, Sendable {
    let courseID: String
    let recruitID: String
    let classID: String?
    let name: String
    let imageURL: URL?
    let schoolName: String?
    let teacherName: String?
    /// 原生模型枚举未经完整核实，保留原值，不猜测中文标签。
    let courseType: Int?
    let startDate: Date?
    let endDate: Date?
    var id: String { "\(courseID):\(recruitID):\(classID ?? "")" }
}

/// 原生「学习」页的课程列表（app_2c/studyv2/queryStudingListV3 的 rt[]）。2026-11-16 用户真实账号核对：
/// 知识图谱课（type 7，带 mapUid/scMapUid/mastery，如大学物理、马原）与 AI 课（带 courseId/classId/className/
/// teacherName）都在这里；在学课程（共享课）与群聊里都没有。上课时的互动与签到在知到的 H5 课堂页里，未接
struct ZhidaoStudyCourse: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// 7 = 知识图谱课（真实账号核对）；其余值原样保留
    let type: Int?
    let imageURL: URL?
    let teacherName: String?
    let className: String?
}

/// 学生所在的课程群聊（commonChat/group/chatGroupList 的 rt.groups，原生 WTTCustomChatGroupModel）。
/// 老师在课堂群里发起的签到按 groupId 查；知识图谱课（如大学物理）不一定有群（见 `ZhidaoStudyCourse`）
struct ZhidaoChatGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let creatorName: String?
    let termName: String?
    let courseID: String?
    let recruitID: String?
    let classID: String?
    let isClassGroup: Bool
    let isCourseGroup: Bool
    let imageURL: URL?
}

struct ZhidaoSignIn: Identifiable, Equatable, Sendable {
    let id: String
    let type: Int
    /// 原生界面：1=结束未考勤，2=已签到，3=可签到，0=已删除。
    let status: Int?
    let locationName: String?
    let createdAt: Date?
    let checkedAt: Date?
    let durationMilliseconds: Double?
    let rangeMetres: Double?
    let serverTime: Date?

    var endsAt: Date? {
        guard let createdAt, let durationMilliseconds else { return nil }
        return createdAt.addingTimeInterval(durationMilliseconds / 1_000)
    }
    /// 1 定位、2 手势、3 二维码（原生 WTTRCConversationVC.gotoSignVC: 按 checkType 分发到三个页面）
    var canSubmit: Bool { status == 3 && (1...3).contains(type) }
}

/// 扫码后服务端解析出的签到票据（findVideoQrcodeMapDtoByQRCode 的 rt.signInfo）。
/// expireTime 原样回传给提交接口，动态码靠它判过期；不在本机推算或改写
struct ZhidaoQRSignTicket: Equatable, Sendable {
    let checkID: String
    let expireTime: String
}

/// 原生用百度定位 coordinateType=0（BD-09 经纬度）。调用方须提供本人现场定位，
/// 不能直接传 CoreLocation 的 WGS-84；不从教师签到中心或 IP 查询结果构造位置。
struct ZhidaoSignLocation: Equatable, Sendable {
    let bd09Latitude: Double
    let bd09Longitude: Double
}

enum ZhidaoSignInEvidence: Equatable, Sendable {
    case location(ZhidaoSignLocation)
    /// 用户手动画出的原始轨迹字符串；不使用详情返回的教师手势自动作答。
    case gesture(String)
    /// 用户本人扫老师投屏的签到二维码后解析出的票据（`ZhidaoClient.resolveQRCode`）
    case qrCode(ZhidaoQRSignTicket)
}

struct ZhidaoSignInReceipt: Equatable, Sendable {
    let checkID: String
    let message: String?
    let serverTime: Date?
}

struct ZhidaoSignInRecord: Identifiable, Equatable, Sendable {
    let id: String
    let status: Int?
    let type: Int?
    let checkedAt: Date?
    let reason: String?
    let remark: String?
}

struct ZhidaoSignInHistory: Equatable, Sendable {
    let checkedTimes: Int?
    let uncheckedTimes: Int?
    let checkedRate: String?
    let records: [ZhidaoSignInRecord]
}

/// JSON 字典只在同步解析函数内部使用，不把非 Sendable 的 Any 跨 actor 传递。
enum ZhidaoPayload {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZhidaoError.invalidResponse
        }
        return object
    }

    static func string(_ value: Any?) -> String? {
        let result: String
        if let string = value as? String { result = string }
        else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            result = number.stringValue
        } else { return nil }
        return result.isEmpty ? nil : result
    }

    static func integer(_ value: Any?) -> Int? {
        guard let string = string(value) else { return nil }
        return Int(string)
    }

    static func number(_ value: Any?) -> Double? {
        guard let string = string(value), let number = Double(string), number.isFinite else { return nil }
        return number
    }

    static func date(_ value: Any?) -> Date? {
        guard let milliseconds = number(value), milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    /// 课程 startTime/endTime 是北京钟面字符串，签到 createTime/checkTime 才是毫秒时间戳。
    static func courseDate(_ value: Any?) -> Date? {
        guard let value = value as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = BeijingTime.calendar
        formatter.timeZone = BeijingTime.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        return formatter.date(from: value)
    }

    static func required(_ value: Any?) throws -> String {
        guard let string = string(value), !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZhidaoError.invalidResponse
        }
        return string
    }

    static func message(_ value: Any?, fallback: String) -> String {
        // 不把回包或带票据的 URL 原样带进 UI 错误/日志。
        guard let string = value as? String, !string.isEmpty else { return fallback }
        guard let expression = try? NSRegularExpression(pattern: "https?://[^\\s<>\"']+") else { return fallback }
        var redacted = string
        for match in expression.matches(in: string, range: NSRange(string.startIndex..., in: string)).reversed() {
            guard let range = Range(match.range, in: redacted), let url = URL(string: String(redacted[range])) else { continue }
            redacted.replaceSubrange(range, with: AuthLogRedactor.redactURL(url))
        }
        return AuthLogRedactor.apply(redacted)
    }
}
