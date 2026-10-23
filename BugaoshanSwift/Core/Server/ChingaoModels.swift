import CoreLocation
import Foundation

// MARK: - 创高守护（校园跑）接口模型
//
// 对应 server/internal/chingaoguard 与 docs/chingao-guardian.md。服务端 JSON 时间戳均为 Unix 毫秒；
// 上游创高字段（运动列表、学期统计）原样透传，字符串/数字混用，按 scalar 宽松解码。

/// 守护配置。PUT /v1/chingao/config 整体替换，且服务端 DisallowUnknownFields——只能编码已知字段：
/// options 里的 coordinate_system 由路线决定、填了会被拒，这里不编码（解码时忽略）
struct ChingaoConfig: Codable, Equatable {
    var routeID: String
    var fieldID: Int
    var options: Options
    var schedule: Schedule

    struct Options: Codable, Equatable {
        /// 起步速度（km/h），之后逐渐衰减
        var speedKmh: Double
        /// 起步步频（步/分）
        var cadence: Double
        /// 最长运动时限（秒，2...7200 的偶数）；达到距离目标后可以提前结束
        var durationSeconds: Int

        enum CodingKeys: String, CodingKey {
            case speedKmh = "speed_kmh"
            case cadence
            case durationSeconds = "duration_seconds"
        }

        /// 新配置的默认值（与服务端文档示例一致；20 分钟在常见 3 公里场地有余量）
        static let suggested = Options(speedKmh: 11.5, cadence: 170, durationSeconds: 1200)
    }

    /// 定时：北京时间 HH:mm、周一=1…周日=7，起止日期 yyyy-MM-dd（含边界，可空）
    struct Schedule: Codable, Equatable {
        var enabled: Bool
        var time: String
        /// 每天在 time 前后各 N 分钟内随机开始（服务端按秒选定，0 = 准点）。
        /// nil = 服务端旧版不支持波动：新版状态回包总带此键（零值也不省略），旧版没有且会以未知字段拒收，所以 nil 时不编码
        var jitterMinutes: Int?
        var weekdays: [Int]
        var startDate: String?
        var endDate: String?

        enum CodingKeys: String, CodingKey {
            case enabled, time, weekdays
            case jitterMinutes = "jitter_minutes"
            case startDate = "start_date"
            case endDate = "end_date"
        }

        static let off = Schedule(enabled: false, time: "", weekdays: [], startDate: nil, endDate: nil)

        /// 服务端 MaxJitterMinutes
        static let maxJitterMinutes = 60

        init(enabled: Bool, time: String, jitterMinutes: Int? = nil, weekdays: [Int], startDate: String?, endDate: String?) {
            self.enabled = enabled
            self.time = time
            self.jitterMinutes = jitterMinutes
            self.weekdays = weekdays
            self.startDate = startDate
            self.endDate = endDate
        }

        // Go 零值：time 为空串、weekdays 为 null
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
            time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
            jitterMinutes = try c.decodeIfPresent(Int.self, forKey: .jitterMinutes)
            weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
            startDate = try c.decodeIfPresent(String.self, forKey: .startDate).flatMap { $0.isEmpty ? nil : $0 }
            endDate = try c.decodeIfPresent(String.self, forKey: .endDate).flatMap { $0.isEmpty ? nil : $0 }
        }

        var supportsJitter: Bool { jitterMinutes != nil }

        /// 波动窗口跨过午夜（服务端 Validate 同口径：time ± N 须在同一北京日内）
        var jitterCrossesMidnight: Bool {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            guard let jitter = jitterMinutes, jitter > 0, parts.count == 2 else { return false }
            let minute = parts[0] * 60 + parts[1]
            return minute - jitter < 0 || minute + jitter > 23 * 60 + 59
        }
    }

    enum CodingKeys: String, CodingKey {
        case routeID = "route_id"
        case fieldID = "field_id"
        case options, schedule
    }

    /// 服务端尚无配置时 GET 返回零值配置
    var isConfigured: Bool { !routeID.isEmpty && fieldID > 0 }

    /// 阻止保存的问题（服务端 Validate 同口径；场地相关的速度/里程问题只提示不阻止）
    var blockingProblem: String? {
        if routeID.isEmpty { return String(localized: "请选择路线") }
        if fieldID <= 0 { return String(localized: "请选择运动场地") }
        if schedule.enabled && schedule.weekdays.isEmpty { return String(localized: "定时至少选择一天") }
        if schedule.jitterCrossesMidnight { return String(localized: "开始时间加减波动后不能跨过午夜") }
        if let start = schedule.startDate, let end = schedule.endDate, end < start {
            return String(localized: "结束日期不能早于开始日期")
        }
        return nil
    }

    /// 两份配置上传形态是否不同（编辑表单据此判断有无未保存的修改）
    func differs(from other: ChingaoConfig) -> Bool {
        normalizedForUpload() != other.normalizedForUpload()
    }

    /// 上传形态：关闭定时且没选星期时整体清空（服务端对「部分填写」的定时报参数错误）；
    /// 关闭但已选过时间/星期则保留，下次打开沿用。星期升序去重，便于比较是否有改动
    func normalizedForUpload() -> ChingaoConfig {
        var config = self
        var schedule = config.schedule
        schedule.weekdays = Array(Set(schedule.weekdays)).sorted()
        if !schedule.enabled && (schedule.weekdays.isEmpty || schedule.time.isEmpty) {
            schedule = .off
        }
        config.schedule = schedule
        return config
    }
}

struct ChingaoUserInfo: Decodable, Equatable {
    /// 学号
    var xh: String
    /// 姓名
    var xm: String
}

/// GET /v1/chingao/status
struct ChingaoStatus: Decodable, Equatable {
    var credentialsSet: Bool
    var username: String
    var config: ChingaoConfig
    var activeRun: ChingaoRun?
    var latestRun: ChingaoRun?
    /// 下一次定时开始时刻（毫秒），0 = 没有下一次
    var nextRunAt: Int64
    var serverTime: Int64

    enum CodingKeys: String, CodingKey {
        case credentialsSet = "credentials_set"
        case username, config
        case activeRun = "active_run"
        case latestRun = "latest_run"
        case nextRunAt = "next_run_at"
        case serverTime = "server_time"
    }

    var nextRunDate: Date? { nextRunAt > 0 ? Date(milliseconds: nextRunAt) : nil }
}

// MARK: - 任务

enum ChingaoRunState: String, Decodable, Equatable {
    case preparing, running, submitting, verifying
    case completed, invalid, unconfirmed, unknown, failed, cancelled, interrupted, skipped
    /// 新版服务端可能增加的状态
    case unrecognized

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChingaoRunState(rawValue: raw) ?? .unrecognized
    }

    /// 服务端单活动任务约束的四个状态
    var isActive: Bool {
        switch self {
        case .preparing, .running, .submitting, .verifying: true
        default: false
        }
    }
}

/// 服务端本地任务（不含上传载荷）
struct ChingaoRun: Decodable, Equatable, Identifiable {
    var id: String
    /// manual / schedule
    var source: String
    var state: ChingaoRunState
    var sportID: String
    var createdAt: Int64
    var beginAt: Int64
    var endAt: Int64
    var updatedAt: Int64
    var error: String
    /// pending / zip / form / failed（空 = 尚未到传感器阶段）
    var sensorState: String
    /// 已入库待审核时服务器下一次自动查询运动列表的时刻（毫秒），0 = 不再自动跟进
    var nextReviewAt: Int64
    /// 运动列表里找到的上游记录（completed/invalid 才有；待审核期间由服务器跟进更新）
    var result: ChingaoRecord?
    var diagnostics: Diagnostics?

    enum CodingKeys: String, CodingKey {
        case id, source, state
        case sportID = "sport_id"
        case createdAt = "created_at"
        case beginAt = "begin_at"
        case endAt = "end_at"
        case updatedAt = "updated_at"
        case error
        case sensorState = "sensor_state"
        case nextReviewAt = "next_review_at"
        case result, diagnostics
    }

    init(id: String, source: String, state: ChingaoRunState, sportID: String = "",
         createdAt: Int64, beginAt: Int64 = 0, endAt: Int64 = 0, updatedAt: Int64 = 0,
         error: String = "", sensorState: String = "", nextReviewAt: Int64 = 0,
         result: ChingaoRecord? = nil, diagnostics: Diagnostics? = nil) {
        self.id = id
        self.source = source
        self.state = state
        self.sportID = sportID
        self.createdAt = createdAt
        self.beginAt = beginAt
        self.endAt = endAt
        self.updatedAt = updatedAt
        self.error = error
        self.sensorState = sensorState
        self.nextReviewAt = nextReviewAt
        self.result = result
        self.diagnostics = diagnostics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        state = try c.decode(ChingaoRunState.self, forKey: .state)
        sportID = try c.decodeIfPresent(String.self, forKey: .sportID) ?? ""
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        beginAt = try c.decodeIfPresent(Int64.self, forKey: .beginAt) ?? 0
        endAt = try c.decodeIfPresent(Int64.self, forKey: .endAt) ?? 0
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
        sensorState = try c.decodeIfPresent(String.self, forKey: .sensorState) ?? ""
        nextReviewAt = try c.decodeIfPresent(Int64.self, forKey: .nextReviewAt) ?? 0
        // 上游记录形态不受服务端控制：解析失败不影响任务本身
        result = try? c.decodeIfPresent(ChingaoRecord.self, forKey: .result)
        diagnostics = try? c.decodeIfPresent(Diagnostics.self, forKey: .diagnostics)
    }

    var isScheduled: Bool { source == "schedule" }
    var createdDate: Date { Date(milliseconds: createdAt) }
    var beginDate: Date? { beginAt > 0 ? Date(milliseconds: beginAt) : nil }
    var endDate: Date? { endAt > 0 ? Date(milliseconds: endAt) : nil }
    /// 服务器仍在自动跟进审核结果
    var isFollowingReview: Bool { nextReviewAt > 0 && result?.verdict == .pendingReview }

    /// 各阶段时间与预判/保存/传感器错误（服务端不含密码、令牌与载荷）
    struct Diagnostics: Decodable, Equatable {
        var prejudgeFinishedAt: Int64?
        var prejudgeError: String?
        var saveFinishedAt: Int64?
        var saveError: String?
        var sensorFinishedAt: Int64?
        var sensorError: String?
        var firstRecordObservedAt: Int64?
        /// 服务器（或手动查询）首次查到审核结果的时刻
        var reviewObservedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case prejudgeFinishedAt = "prejudge_finished_at"
            case prejudgeError = "prejudge_error"
            case saveFinishedAt = "save_finished_at"
            case saveError = "save_error"
            case sensorFinishedAt = "sensor_finished_at"
            case sensorError = "sensor_error"
            case firstRecordObservedAt = "first_record_observed_at"
            case reviewObservedAt = "review_observed_at"
        }
    }
}

// MARK: - 上游记录（运动列表 / 学期统计）

/// 创高运动列表的一条记录（GET /v1/chingao/records 的 data 元素，也是任务 result）。
/// 时间为北京钟面 yyyy-MM-dd HH:mm:ss，数值均为字符串
struct ChingaoRecord: Decodable, Equatable, Identifiable {
    var sportID: String
    var routeName: String
    var beginTime: String
    var endTime: String
    /// 里程（km）
    var odometer: String
    /// HH:mm:ss
    var activeTime: String
    /// km/h
    var avgSpeed: String
    var stepCount: String
    /// "1" 有效、"-1" 无效，其余视为未定
    var isValid: String
    /// 实测字段为 isValidReason，兼容旧资料的 inValidReason
    var invalidReason: String
    /// 审核状态（见 verdict）
    var checkStatus: String
    /// 上游摘要文案（「提交成功，待审核」「有效，纳入考核的跑步次数1次」「数据异常」），原样展示、不翻译
    var tip: String

    var id: String { sportID.isEmpty ? beginTime : sportID }

    init(sportID: String, routeName: String, beginTime: String, endTime: String,
         odometer: String, activeTime: String, avgSpeed: String, stepCount: String,
         isValid: String, invalidReason: String = "", checkStatus: String = "", tip: String = "") {
        self.sportID = sportID
        self.routeName = routeName
        self.beginTime = beginTime
        self.endTime = endTime
        self.odometer = odometer
        self.activeTime = activeTime
        self.avgSpeed = avgSpeed
        self.stepCount = stepCount
        self.isValid = isValid
        self.invalidReason = invalidReason
        self.checkStatus = checkStatus
        self.tip = tip
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ChingaoScalarKey.self)
        sportID = c.scalar("sportId")
        routeName = c.scalar("planRouteName")
        beginTime = c.scalar("beginTime")
        endTime = c.scalar("endTime")
        odometer = c.scalar("odometer")
        activeTime = c.scalar("activeTime")
        avgSpeed = c.scalar("avgSpeed")
        stepCount = c.scalar("stepCount")
        isValid = c.scalar("isValid")
        let reason = c.scalar("isValidReason")
        invalidReason = reason.isEmpty ? c.scalar("inValidReason") : reason
        checkStatus = c.scalar("checkStatus")
        tip = c.scalar("tip")
    }

    /// 创高判定（2026-10 实测）：isValid「-1」无效（checkStatus 为「-2」）；isValid「1」时再看 checkStatus——
    /// 保存后为「0」（tip「提交成功，待审核」），审核通过后为「1」（tip「有效，纳入考核的跑步次数1次」）。
    /// 其他审核状态码未收录，按「有效」展示并原样显示代码，不猜含义
    enum Verdict { case pendingReview, approved, valid, invalid, undetermined }

    var verdict: Verdict {
        switch (isValid, checkStatus) {
        case ("1", "0"): .pendingReview
        case ("1", "1"): .approved
        case ("1", _): .valid
        case ("-1", _): .invalid
        default: .undetermined
        }
    }

    /// 审核状态码已收录（否则详情页原样展示「审核状态码」）
    var isCheckStatusKnown: Bool {
        switch verdict {
        case .pendingReview, .approved: true
        case .invalid: checkStatus == "-2" || checkStatus.isEmpty
        case .valid, .undetermined: checkStatus.isEmpty
        }
    }

    /// 上游列表按时间升序；界面上最新在前（时间串为 yyyy-MM-dd HH:mm:ss，可直接按字符串比较）
    static func newestFirst(_ records: [ChingaoRecord]) -> [ChingaoRecord] {
        records.sorted { $0.beginTime > $1.beginTime }
    }

    /// 开始时刻（按北京时间解析）
    var beginDate: Date? { Self.parseBeijing(beginTime) }

    static func parseBeijing(_ text: String) -> Date? {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        guard parts.count >= 5 else { return nil }
        return BeijingTime.date(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
            .addingTimeInterval(TimeInterval(parts.count > 5 ? parts[5] : 0))
    }

    /// 无效原因代码的说明（cg-api 资料附录；未收录的代码返回 nil，界面只显示代码）
    static func reasonText(code: String) -> String? {
        switch code {
        case "1": String(localized: "未达到指定的公里数")
        case "2": String(localized: "超过指定运动时长")
        case "3": String(localized: "小于指定运动时长")
        case "4": String(localized: "不在指定运动时段内")
        case "5": String(localized: "未经过全部途经点")
        case "6": String(localized: "未上传有效照片")
        case "7", "8": String(localized: "锻炼作弊")
        case "9": String(localized: "运动类型有变动")
        case "10": String(localized: "上课期间不记锻炼次数")
        case "11": String(localized: "多次锻炼只计一次")
        case "12": String(localized: "超过每周最大有效锻炼次数")
        case "13": String(localized: "自由锻炼不纳入考核")
        case "14": String(localized: "步频不满足规定要求")
        case "17": String(localized: "身份核验失败")
        default: nil
        }
    }
}

/// 学期统计的一项（termSportTotal 的 datas 元素：如「跑步次数 30 次」）
struct ChingaoTermStat: Decodable, Equatable, Identifiable {
    var title: String
    var value: String
    var unit: String

    var id: String { title }

    init(title: String, value: String, unit: String) {
        self.title = title
        self.value = value
        self.unit = unit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ChingaoScalarKey.self)
        title = c.scalar("des")
        value = c.scalar("value")
        unit = c.scalar("unit")
    }
}

/// 上游字段的宽松读取：字符串、数字都转成字符串，缺失/null 为空串（同服务端 scalar()）
struct ChingaoScalarKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key == ChingaoScalarKey {
    func scalar(_ name: String) -> String {
        let key = ChingaoScalarKey(stringValue: name)
        if let text = try? decodeIfPresent(String.self, forKey: key) { return text }
        if let int = try? decodeIfPresent(Int64.self, forKey: key) { return String(int) }
        if let double = try? decodeIfPresent(Double.self, forKey: key) {
            return double.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        }
        return ""
    }
}

// MARK: - 场地与路线

/// 运动场地（服务端已把上游 sporttype 转成本地字段名）
struct ChingaoField: Decodable, Equatable, Identifiable {
    var id: Int
    /// 2 = 跑步
    var sportType: Int
    var name: String
    var minDistanceKm: Double
    var minMinutes: Double
    var minSpeedKmh: Double
    var maxSpeedKmh: Double
    /// 随机打卡场地暂不支持
    var randomWaypoints: Bool
    /// 围栏：分号分隔的 "lat,lng"（GCJ-02）
    var boundary: String
    var tips: String

    init(id: Int, sportType: Int, name: String, minDistanceKm: Double, minMinutes: Double,
         minSpeedKmh: Double, maxSpeedKmh: Double, randomWaypoints: Bool = false,
         boundary: String = "", tips: String = "") {
        self.id = id
        self.sportType = sportType
        self.name = name
        self.minDistanceKm = minDistanceKm
        self.minMinutes = minMinutes
        self.minSpeedKmh = minSpeedKmh
        self.maxSpeedKmh = maxSpeedKmh
        self.randomWaypoints = randomWaypoints
        self.boundary = boundary
        self.tips = tips
    }

    enum CodingKeys: String, CodingKey {
        case id, sportType, name, minDistanceKm, minMinutes, minSpeedKmh, maxSpeedKmh
        case randomWaypoints, boundary, tips
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        sportType = try c.decodeIfPresent(Int.self, forKey: .sportType) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        minDistanceKm = try c.decodeIfPresent(Double.self, forKey: .minDistanceKm) ?? 0
        minMinutes = try c.decodeIfPresent(Double.self, forKey: .minMinutes) ?? 0
        minSpeedKmh = try c.decodeIfPresent(Double.self, forKey: .minSpeedKmh) ?? 0
        maxSpeedKmh = try c.decodeIfPresent(Double.self, forKey: .maxSpeedKmh) ?? 0
        randomWaypoints = try c.decodeIfPresent(Bool.self, forKey: .randomWaypoints) ?? false
        boundary = try c.decodeIfPresent(String.self, forKey: .boundary) ?? ""
        tips = try c.decodeIfPresent(String.self, forKey: .tips) ?? ""
    }

    var isRunning: Bool { sportType == 2 }

    /// 服务端 speedLimits：最高时速为 0 视为 40
    var speedRange: ClosedRange<Double> {
        let maximum = maxSpeedKmh > 0 ? maxSpeedKmh : 40
        return minSpeedKmh...max(minSpeedKmh, maximum)
    }

    /// 围栏多边形；格式不对时为空（不画、不校验）
    var boundaryPolygon: [CLLocationCoordinate2D] {
        boundary.split(separator: ";").compactMap { pair in
            let parts = pair.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }
}

struct ChingaoPoint: Decodable, Equatable {
    var lat: Double
    var lon: Double
}

/// 上传的路线（关键点保持上传时的坐标系）
struct ChingaoRoute: Decodable, Equatable, Identifiable {
    var id: String
    var name: String
    /// wgs84 / gcj02
    var coordinateSystem: String
    var points: [ChingaoPoint]
    var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name
        case coordinateSystem = "coordinate_system"
        case points
        case createdAt = "created_at"
    }

    /// 转成 GCJ-02（与服务端生成轨迹、场地围栏同一坐标系；国内 Apple 地图底图也是 GCJ-02）
    var gcjCoordinates: [CLLocationCoordinate2D] {
        points.map { point in
            let coordinate = CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
            return coordinateSystem == "gcj02" ? coordinate : ChingaoGeo.wgs84ToGCJ02(coordinate)
        }
    }

    /// 路线全长（米）
    var lengthMeters: Double { ChingaoGeo.length(of: gcjCoordinates) }

    /// 首尾相距 1 米内为闭环（循环绕圈），否则往返（同服务端 prepareRoute）
    var isClosed: Bool {
        let coordinates = gcjCoordinates
        guard coordinates.count >= 3, let first = coordinates.first, let last = coordinates.last else { return false }
        return ChingaoGeo.distance(first, last) <= 1
    }
}

// MARK: - 计算

enum ChingaoGeo {
    /// 与服务端 wgs84ToGCJ02 逐式一致（境外坐标原样返回）
    static func wgs84ToGCJ02(_ point: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let latitude = point.latitude, longitude = point.longitude
        if latitude <= 0.8246 || latitude >= 55.8272 || longitude <= 72.004 || longitude >= 137.8347 {
            return point
        }
        let x = longitude - 105, y = latitude - 35
        var lat = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * abs(x).squareRoot()
        lat += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        lat += (20 * sin(y * .pi) + 40 * sin(y / 3 * .pi)) * 2 / 3
        lat += (160 * sin(y / 12 * .pi) + 320 * sin(y * .pi / 30)) * 2 / 3
        var lon = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * abs(x).squareRoot()
        lon += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        lon += (20 * sin(x * .pi) + 40 * sin(x / 3 * .pi)) * 2 / 3
        lon += (160 * sin(x / 12 * .pi) + 320 * sin(x / 30 * .pi)) * 2 / 3
        let radLat = latitude * .pi / 180
        let magic = 1 - 0.00669342162296594323 * sin(radLat) * sin(radLat)
        let root = magic.squareRoot()
        lat = lat * 180 / ((6378245 * (1 - 0.00669342162296594323)) / (magic * root) * .pi)
        lon = lon * 180 / (6378245 / root * cos(radLat) * .pi)
        return CLLocationCoordinate2D(latitude: latitude + lat, longitude: longitude + lon)
    }

    /// 球面距离（米，地球半径同服务端 6371000）
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1, dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_000 * atan2(h.squareRoot(), (1 - h).squareRoot())
    }

    static func length(of coordinates: [CLLocationCoordinate2D]) -> Double {
        zip(coordinates, coordinates.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// 射线法判断点是否在多边形内（只用于提示，最终以服务端逐段校验为准）
    static func contains(_ polygon: [CLLocationCoordinate2D], _ point: CLLocationCoordinate2D) -> Bool {
        guard polygon.count >= 3 else { return true }
        var inside = false
        for (i, a) in polygon.enumerated() {
            let b = polygon[(i + 1) % polygon.count]
            if (a.latitude > point.latitude) != (b.latitude > point.latitude),
               point.longitude < (b.longitude - a.longitude) * (point.latitude - a.latitude)
                / (b.latitude - a.latitude) + a.longitude {
                inside.toggle()
            }
        }
        return inside
    }

    /// 落在围栏外的路线关键点个数（围栏缺失时为 0）
    static func pointsOutside(route: ChingaoRoute, field: ChingaoField) -> Int {
        let polygon = field.boundaryPolygon
        guard polygon.count >= 3 else { return 0 }
        return route.gcjCoordinates.filter { !contains(polygon, $0) }.count
    }
}

/// 里程估算：移植服务端 track.go 的 targetSpeed 与 validate 里的保守估算——起步速度按
/// start×(1−0.12·progress^1.2) 衰减，并夹在场地时速范围内（各留 0.2 km/h）。
/// 时长是安全上限；正常估算显示距离停止目标，保守估算用于检查时限内能否达到目标。
enum ChingaoEstimate {
    /// 与 Go speedNoiseLimitKMH 同步：长期漂移和短期扰动合计不超过 ±1 km/h。
    static let speedNoiseLimitKmh = 1.0

    static func targetSpeed(start: Double, progress: Double, noise: Double, field: ChingaoField) -> Double {
        let range = field.speedRange
        return max(range.lowerBound + 0.2, min(range.upperBound - 0.2, start * (1 - 0.12 * pow(progress, 1.2)) + noise))
    }

    /// 预计结束里程（米）；conservative 时返回时限内的最不利可达距离
    static func distanceMeters(options: ChingaoConfig.Options, field: ChingaoField, conservative: Bool) -> Double {
        let duration = options.durationSeconds
        guard duration >= 2 else { return 0 }
        var total = 0.0
        var minimumTimeDistance = 0.0
        let minimumSeconds = min(duration, Int(ceil(field.minMinutes * 30)) * 2)
        for elapsed in stride(from: 2, through: duration, by: 2) {
            let progress = Double(elapsed) / Double(duration)
            total += targetSpeed(start: options.speedKmh, progress: progress,
                                 noise: conservative ? -speedNoiseLimitKmh : 0, field: field) / 3.6 * 2
            if elapsed <= minimumSeconds { minimumTimeDistance = total }
        }
        if conservative {
            total -= Double(duration / 2) * 0.085
            return total
        }
        let lower = minimumTargetMeters(field: field)
        let upper = min(lower + 30, floor(distanceMeters(options: options, field: field, conservative: true)))
        guard upper >= lower else { return total }
        return min(total, max((lower + upper) / 2, minimumTimeDistance))
    }

    /// 与服务端 distanceTargetRange 一致：最低里程上增加 20...50 米，无规定时以 3 公里为基准。
    static func minimumTargetMeters(field: ChingaoField) -> Double {
        (field.minDistanceKm > 0 ? field.minDistanceKm : 3) * 1000 + 20
    }

    /// 本地可判定的参数问题（与服务端 validate 同口径），没有问题返回 nil
    static func problem(options: ChingaoConfig.Options, field: ChingaoField) -> String? {
        if field.randomWaypoints {
            return String(localized: "该场地开启了随机打卡，暂不支持")
        }
        let range = field.speedRange
        if options.speedKmh < range.lowerBound || options.speedKmh > range.upperBound {
            let lower = range.lowerBound.formatted(.number.precision(.fractionLength(0...1)))
            let upper = range.upperBound.formatted(.number.precision(.fractionLength(0...1)))
            return String(localized: "起步速度需在场地允许的 \(lower)–\(upper) km/h 之间")
        }
        if Double(options.durationSeconds) < field.minMinutes * 60 {
            let minutes = field.minMinutes.formatted(.number.precision(.fractionLength(0...1)))
            return String(localized: "时长不能少于场地要求的 \(minutes) 分钟")
        }
        if distanceMeters(options: options, field: field, conservative: true) < minimumTargetMeters(field: field) {
            let km = (minimumTargetMeters(field: field) / 1000).formatted(.number.precision(.fractionLength(0...2)))
            return String(localized: "按当前速度和时长可能跑不满 \(km) 公里，请增加时长")
        }
        return nil
    }
}

extension Date {
    /// Unix 毫秒 → Date
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}
