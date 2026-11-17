import SwiftUI
import CoreLocation

// MARK: - 知到页面的展示口径（后端模型见 Core/Integrations/Zhidao，协议见 docs/notes/zhidao-integration.md）

/// 签到类型：1 定位、2 手势、3 二维码（原生 WTTRCConversationVC.gotoSignVC: 只分发这三种）；
/// 其他值原样保留，不猜测含义
enum ZhidaoSignInKind: Equatable {
    case location
    case gesture
    case qrCode
    case other(Int)

    init(type: Int) {
        switch type {
        case 1: self = .location
        case 2: self = .gesture
        case 3: self = .qrCode
        default: self = .other(type)
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .location: "位置签到"
        case .gesture: "手势签到"
        case .qrCode: "二维码签到"
        case .other: "签到"
        }
    }

    var icon: String {
        switch self {
        case .location: "location"
        case .gesture: "hand.draw"
        case .qrCode: "qrcode"
        case .other: "checkmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .location: .blue
        case .gesture: .purple
        case .qrCode: .teal
        case .other: .gray
        }
    }
}

/// 当前用户在一次签到里的状态（详情 `checkStatus`，原生 WTTLocationSignInVC/WTTGestureSignInVC 的分支）：
/// 0 已删除、1 已结束未考勤、2 已签到、3 可以签到；其余值与 nil 不展示
enum ZhidaoSignInState: Equatable {
    case deleted
    case missed
    case signed
    case open

    init?(status: Int?) {
        switch status {
        case 0: self = .deleted
        case 1: self = .missed
        case 2: self = .signed
        case 3: self = .open
        default: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .deleted: "已删除"
        case .missed: "未签到"
        case .signed: "已签到"
        case .open: "待签到"
        }
    }

    var tint: Color {
        switch self {
        case .deleted: .gray
        case .missed: .red
        case .signed: .green
        case .open: .orange
        }
    }
}

extension ZhidaoSignIn {
    var kind: ZhidaoSignInKind { ZhidaoSignInKind(type: type) }
    var state: ZhidaoSignInState? { ZhidaoSignInState(status: status) }
}

extension ZhidaoSignInRecord {
    /// 考勤记录沿用详情的 checkStatus 口径（同一 commonChat/sign 服务、同名字段；未拿真实回包核对），
    /// 只展示「已签到 / 未签到」两种，其余不展示
    var state: ZhidaoSignInState? {
        switch ZhidaoSignInState(status: status) {
        case .signed: .signed
        case .missed: .missed
        default: nil
        }
    }
}

// MARK: - 时间

enum ZhidaoTimeDisplay {
    /// 「11月16日 08:00」，今天只写时刻（北京时间；同 `SnapshotTimeSection.timeText`，那个随视图隔离在主线程）
    static func dayTime(_ date: Date, now: Date = Date()) -> String {
        let time = BeijingTime.format(date, pattern: "HH:mm")
        if BeijingTime.isSameDay(date, now) { return time }
        let day = date.formatted(Date.FormatStyle.dateTime.month().day().beijingTime)
        return "\(day) \(time)"
    }

    /// 课程起止日期「2026.09.01 – 2027.01.10」（北京时间）
    static func courseRange(start: Date?, end: Date?) -> String? {
        switch (start, end) {
        case let (start?, end?):
            "\(BeijingTime.format(start, pattern: "yyyy.MM.dd")) – \(BeijingTime.format(end, pattern: "yyyy.MM.dd"))"
        case let (start?, nil):
            BeijingTime.format(start, pattern: "yyyy.MM.dd")
        case let (nil, end?):
            BeijingTime.format(end, pattern: "yyyy.MM.dd")
        case (nil, nil):
            nil
        }
    }

    /// 倒计时「mm:ss」或「h:mm:ss」（同原生「距离签到结束 %.2d:%.2d」）
    static func countdown(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded(.down)))
        let hours = total / 3600, minutes = total % 3600 / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }
}

// MARK: - 坐标

enum ZhidaoGeo {
    private static let xPi = Double.pi * 3000 / 180

    /// CoreLocation 的 WGS-84 → 原生百度定位 coordinateType=0 的 BD-09 经纬度。
    /// 先转 GCJ-02（与校园跑同一实现，境外坐标原样返回），再按百度公开的 bd_encrypt 加偏
    static func bd09(fromWGS84 point: CLLocationCoordinate2D) -> ZhidaoSignLocation {
        bd09(fromGCJ02: ChingaoGeo.wgs84ToGCJ02(point))
    }

    static func bd09(fromGCJ02 point: CLLocationCoordinate2D) -> ZhidaoSignLocation {
        let x = point.longitude, y = point.latitude
        let z = (x * x + y * y).squareRoot() + 0.00002 * sin(y * xPi)
        let theta = atan2(y, x) + 0.000003 * cos(x * xPi)
        return ZhidaoSignLocation(bd09Latitude: z * sin(theta) + 0.006, bd09Longitude: z * cos(theta) + 0.0065)
    }
}

// MARK: - 手势

/// 原生手势签到用 PCGestureUnlock 的 3×3 九宫格：点号 1–9 按行排列（tag = 下标 + 1），
/// 轨迹是依次经过的点号拼成的字符串，至少 4 个点（原生「请至少选择4个点」）。
/// 直接从一点划到另一点、中间隔着一个没选过的点时，中间点自动补进轨迹（同原生与系统图案锁）
struct ZhidaoGesturePath: Equatable {
    static let minimumCount = 4

    private(set) var points: [Int] = []

    var isComplete: Bool { points.count >= Self.minimumCount }
    var string: String { points.map(String.init).joined() }

    func contains(_ point: Int) -> Bool { points.contains(point) }

    /// 手指进入点 `point`（1–9）：已选过的忽略；与上一点之间隔着的未选中间点先补上
    mutating func append(_ point: Int) {
        guard (1...9).contains(point), !points.contains(point) else { return }
        if let last = points.last, let middle = Self.middle(between: last, and: point), !points.contains(middle) {
            points.append(middle)
        }
        points.append(point)
    }

    mutating func reset() { points.removeAll() }

    /// 两点正好隔着一个格点（同行、同列或对角线隔一格）时返回中间点
    static func middle(between a: Int, and b: Int) -> Int? {
        let (rowA, columnA) = ((a - 1) / 3, (a - 1) % 3)
        let (rowB, columnB) = ((b - 1) / 3, (b - 1) % 3)
        let rowSum = rowA + rowB, columnSum = columnA + columnB
        guard rowSum % 2 == 0, columnSum % 2 == 0 else { return nil }
        let middle = rowSum / 2 * 3 + columnSum / 2 + 1
        return middle == a || middle == b ? nil : middle
    }
}
