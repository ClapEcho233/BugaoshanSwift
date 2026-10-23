import Foundation

// MARK: - 第二课堂数据模型（ccyl_models.dart）

/// 同一含义在不同接口里键名不同时，取第一个非空值
private func ccylFirstNonEmpty(_ values: Any?...) -> String {
    for value in values {
        let s = SafeJSON.string(value)
        if !s.isEmpty { return s }
    }
    return ""
}

struct CyclActivity: Identifiable, Equatable, Sendable {
    var id: String { activityId ?? activityLibraryId }
    var activityId: String?
    var activityLibraryId: String
    var orgNo: String
    var name: String
    var activityName: String
    var level: String
    var star: String
    var quality: [String]
    var classHour: Double
    var describe: String?
    var poster: String
    var startTime: String?
    var endTime: String?
    var enrollStartTime: String?
    var enrollEndTime: String?
    var quota: Int
    var activityTarget: String
    var activityTargetName: String?
    var isSignIn: String
    var isSignOut: String
    var mobile: String?
    var activityAddress: String?
    var activityLon: String?
    var activityLat: String?
    var status: String
    var statusName: String?
    var orgName: String
    var levelName: String?
    var starName: String?
    var qualityName: String?
    var doing: Bool
    var subscribed: Bool

    static func fromJson(_ json: [String: Any]) -> CyclActivity {
        CyclActivity(
            activityId: json["activityId"].map { SafeJSON.string($0, fallback: "") }.flatMap { $0.isEmpty ? nil : $0 },
            activityLibraryId: SafeJSON.string(json["activityLibraryId"]),
            orgNo: SafeJSON.string(json["orgNo"]),
            name: SafeJSON.string(json["name"]),
            activityName: SafeJSON.string(json["activityName"]),
            // 活动系列（list-activity-library）叫 level/star，具体活动（list-mine、get-detail、
            // 系列下的活动）叫 activityLevel/activityStar
            level: ccylFirstNonEmpty(json["level"], json["activityLevel"]),
            star: ccylFirstNonEmpty(json["star"], json["activityStar"]),
            quality: (json["quality"] as? [Any])?.map { SafeJSON.string($0, fallback: "") } ?? [],
            classHour: SafeJSON.double(json["classHour"]),
            describe: json["describe"].map { SafeJSON.string($0, fallback: "") },
            poster: SafeJSON.string(json["poster"]),
            startTime: json["startTime"].map { SafeJSON.string($0, fallback: "") },
            endTime: json["endTime"].map { SafeJSON.string($0, fallback: "") },
            enrollStartTime: json["enrollStartTime"].map { SafeJSON.string($0, fallback: "") },
            enrollEndTime: json["enrollEndTime"].map { SafeJSON.string($0, fallback: "") },
            quota: SafeJSON.int(json["quota"]),
            activityTarget: SafeJSON.string(json["activityTarget"]),
            activityTargetName: json["activityTargetName"].map { SafeJSON.string($0, fallback: "") },
            isSignIn: SafeJSON.string(json["isSignIn"], fallback: "0"),
            isSignOut: SafeJSON.string(json["isSignOut"], fallback: "0"),
            mobile: json["mobile"].map { SafeJSON.string($0, fallback: "") },
            activityAddress: json["activityAddress"].map { SafeJSON.string($0, fallback: "") },
            activityLon: json["activityLon"].map { SafeJSON.string($0, fallback: "") },
            activityLat: json["activityLat"].map { SafeJSON.string($0, fallback: "") },
            status: SafeJSON.string(json["status"]),
            statusName: json["statusName"].map { SafeJSON.string($0, fallback: "") },
            orgName: SafeJSON.string(json["orgName"]),
            levelName: json["levelName"].map { SafeJSON.string($0, fallback: "") },
            starName: json["starName"].map { SafeJSON.string($0, fallback: "") },
            qualityName: json["qualityName"].map { SafeJSON.string($0, fallback: "") },
            doing: json["doing"] as? Bool == true,
            subscribed: json["subscribed"] as? Bool == true
        )
    }
}

struct CyclOrg: Identifiable, Equatable, Sendable {
    var id: String { orgNo }
    var orgNo: String
    var orgName: String
    var parentNo: String?

    static func fromJson(_ json: [String: Any]) -> CyclOrg {
        CyclOrg(
            orgNo: SafeJSON.string(json["orgNo"]),
            orgName: SafeJSON.string(json["orgName"]),
            parentNo: json["parentNo"].map { SafeJSON.string($0, fallback: "") }
        )
    }
}

struct CyclScoreType: Identifiable, Equatable, Sendable {
    var id: String { "\(name)-\(value)" }
    var scoreTypeId: String?
    var groupId: String?
    var name: String
    var value: String
    var code: String?

    static func fromJson(_ json: [String: Any]) -> CyclScoreType {
        CyclScoreType(
            scoreTypeId: json["id"].map { SafeJSON.string($0, fallback: "") },
            groupId: json["groupId"].map { SafeJSON.string($0, fallback: "") },
            name: SafeJSON.string(json["name"]),
            value: SafeJSON.string(json["value"]),
            code: json["code"].map { SafeJSON.string($0, fallback: "") }
        )
    }
}

struct CyclDict: Identifiable, Equatable, Sendable {
    var id: String { code }
    var code: String
    var name: String
    var groupCode: String?

    static func fromJson(_ json: [String: Any]) -> CyclDict {
        // 实测字典项是 {name, value}，code 恒为 null（H5 筛选也取 value）
        CyclDict(
            code: ccylFirstNonEmpty(json["value"], json["code"]),
            name: SafeJSON.string(json["name"]),
            groupCode: json["groupCode"].map { SafeJSON.string($0, fallback: "") }
        )
    }
}

struct CyclCredit: Identifiable, Equatable, Sendable {
    var id: String { creditId }
    var creditId: String
    var reportId: String?
    var userId: String
    var userName: String
    var activityName: String
    /// 对应 list-mine / get-detail 的 activityId（实测同一 ID 空间）
    var activityId: String
    var activityType: String?
    var classHour: Double
    var scoreType: String
    var classCredit: String?
    var creditStatus: String
    var comment: String?
    var createTime: String
    var updateTime: String?
    var scoreTypeName: String
    var activityLevel: String?
    var activityLevelName: String?
    var activityStar: String?
    var creditStatusName: String

    static func fromJson(_ json: [String: Any]) -> CyclCredit {
        CyclCredit(
            creditId: SafeJSON.string(json["creditId"]),
            reportId: json["reportId"].map { SafeJSON.string($0, fallback: "") },
            userId: SafeJSON.string(json["userId"]),
            userName: SafeJSON.string(json["userName"]),
            activityName: SafeJSON.string(json["activityName"]),
            activityId: SafeJSON.string(json["activityId"]),
            activityType: json["activityType"].map { SafeJSON.string($0, fallback: "") },
            classHour: SafeJSON.double(json["classHour"]),
            scoreType: SafeJSON.string(json["scoreType"]),
            classCredit: json["classCredit"].map { SafeJSON.string($0, fallback: "") },
            creditStatus: SafeJSON.string(json["creditStatus"]),
            comment: json["comment"].map { SafeJSON.string($0, fallback: "") },
            createTime: SafeJSON.string(json["createTime"]),
            updateTime: json["updateTime"].map { SafeJSON.string($0, fallback: "") },
            scoreTypeName: SafeJSON.string(json["scoreTypeName"]),
            activityLevel: json["activityLevel"].map { SafeJSON.string($0, fallback: "") },
            activityLevelName: json["activityLevelName"].map { SafeJSON.string($0, fallback: "") },
            activityStar: json["activityStar"].map { SafeJSON.string($0, fallback: "") },
            creditStatusName: SafeJSON.string(json["creditStatusName"])
        )
    }
}

struct CyclActivityLib: Identifiable, Equatable, Sendable {
    var id: String { activityLibraryId }
    var activityLibraryId: String
    var orgNo: String
    var name: String
    var level: String
    var star: String
    var activityType: String?
    var quality: [String]
    var classHour: Double
    var classCredit: String?
    var avgRank: String?
    var isPrize: String?
    var prizeClassHour: Int
    var describe: String?
    var scoringMode: String
    var creator: String
    var createTime: String
    var updater: String?
    var updateTime: String?
    var isDelete: Bool
    var liablePer: String
    var liablePerPhone: String
    var liableTer: String
    var liableTerPhone: String
    var instructorHour: Double
    var orgName: String
    var levelName: String?
    var starName: String?
    var activityTypeName: String?
    var doing: String?
    var subscribed: String?
    var scoreTypeNames: String?
    var qualityName: String?

    static func fromJson(_ json: [String: Any]) -> CyclActivityLib {
        CyclActivityLib(
            activityLibraryId: SafeJSON.string(json["activityLibraryId"]),
            orgNo: SafeJSON.string(json["orgNo"]),
            name: SafeJSON.string(json["name"]),
            level: SafeJSON.string(json["level"]),
            star: SafeJSON.string(json["star"]),
            activityType: json["activityType"].map { SafeJSON.string($0, fallback: "") },
            quality: (json["quality"] as? [Any])?.map { SafeJSON.string($0, fallback: "") } ?? [],
            classHour: SafeJSON.double(json["classHour"]),
            classCredit: json["classCredit"].map { SafeJSON.string($0, fallback: "") },
            avgRank: json["avgRank"].map { SafeJSON.string($0, fallback: "") },
            isPrize: json["isPrize"].map { SafeJSON.string($0, fallback: "") },
            prizeClassHour: SafeJSON.int(json["prizeClassHour"]),
            describe: json["describe"].map { SafeJSON.string($0, fallback: "") },
            scoringMode: SafeJSON.string(json["scoringMode"]),
            creator: SafeJSON.string(json["creator"]),
            createTime: SafeJSON.string(json["createTime"]),
            updater: json["updater"].map { SafeJSON.string($0, fallback: "") },
            updateTime: json["updateTime"].map { SafeJSON.string($0, fallback: "") },
            isDelete: json["isDelete"] as? Bool == true,
            liablePer: SafeJSON.string(json["liablePer"]),
            liablePerPhone: SafeJSON.string(json["liablePerPhone"]),
            liableTer: SafeJSON.string(json["liableTer"]),
            liableTerPhone: SafeJSON.string(json["liableTerPhone"]),
            instructorHour: SafeJSON.double(json["instructorHour"]),
            orgName: SafeJSON.string(json["orgName"]),
            levelName: json["levelName"].map { SafeJSON.string($0, fallback: "") },
            starName: json["starName"].map { SafeJSON.string($0, fallback: "") },
            activityTypeName: json["activityTypeName"].map { SafeJSON.string($0, fallback: "") },
            doing: json["doing"].map { SafeJSON.string($0, fallback: "") },
            subscribed: json["subscribed"].map { SafeJSON.string($0, fallback: "") },
            scoreTypeNames: json["scoreTypeNames"].map { SafeJSON.string($0, fallback: "") },
            qualityName: json["qualityName"].map { SafeJSON.string($0, fallback: "") }
        )
    }
}

// MARK: - 展示口径（纯逻辑，单测见 CcylDisplayTests）

/// 具体活动（有 activityId 的场次）所处阶段。实测 status：A03 报名中、A04 进行中（组织方点了
/// 「开始」）、A05 已结束，statusName 是对应中文。组织方常不点开始/结束，状态码会滞后，
/// 所以除 A05 外按北京时间的报名/活动时段判断
enum CcylPhase: Equatable, Sendable {
    /// 报名未开始
    case notOpen
    case enrolling
    /// 报名已截止、活动还没开始
    case closed
    case ongoing
    case ended
    /// 未收录的状态码（学生端没见过）：原样显示 statusName
    case other(String)

    static func of(_ activity: CyclActivity, now: Date = Date()) -> CcylPhase? {
        of(
            status: activity.status,
            statusName: activity.statusName,
            start: CcylSignDate.parse(activity.startTime),
            end: CcylSignDate.parse(activity.endTime),
            enrollStart: CcylSignDate.parse(activity.enrollStartTime),
            enrollEnd: CcylSignDate.parse(activity.enrollEndTime),
            now: now
        )
    }

    static func of(
        status: String, statusName: String?,
        start: Date?, end: Date?, enrollStart: Date?, enrollEnd: Date?,
        now: Date
    ) -> CcylPhase? {
        switch status {
        case "A05": return .ended
        case "", "A03", "A04": break
        default:
            if let statusName, !statusName.isEmpty { return .other(statusName) }
        }
        if let end, now > end { return .ended }
        if let start, now >= start { return .ongoing }
        if status == "A04" { return .ongoing }
        if let enrollStart, now < enrollStart { return .notOpen }
        if let enrollEnd, now > enrollEnd { return .closed }
        if enrollStart != nil || enrollEnd != nil || status == "A03" { return .enrolling }
        return nil
    }
}

/// 活动详情底栏的报名入口。H5 activity-detail：未报名且状态 A03，或 A04 且在报名期内，才显示
/// 「报名」；这里把报名期外的 A03 也拦下来，改为说明何时开始/已截止（服务端同样会拒绝）
enum CcylSignUpState: Equatable, Sendable {
    case available
    case notStarted(Date)
    case closed
    /// 已报名、活动已结束或状态不允许报名：不显示底栏
    case hidden

    static func of(_ activity: CyclActivity, signedUp: Bool, now: Date = Date()) -> CcylSignUpState {
        guard !signedUp, CcylPhase.of(activity, now: now) != .ended else { return .hidden }
        guard ["", "A03", "A04"].contains(activity.status) else { return .hidden }
        if let start = CcylSignDate.parse(activity.enrollStartTime), now < start { return .notStarted(start) }
        if let end = CcylSignDate.parse(activity.enrollEndTime), now > end { return .closed }
        return .available
    }

    /// 取消报名：H5 只在 A03/A04 提供；活动已结束不再提供，免得把已记录的活动取消掉
    static func canCancel(_ activity: CyclActivity, signedUp: Bool, now: Date = Date()) -> Bool {
        signedUp && ["", "A03", "A04"].contains(activity.status) && CcylPhase.of(activity, now: now) != .ended
    }
}

/// 场次排序与分组：没结束的按开始时间正序排在前，已结束的按开始时间倒序（最近的在前）
enum CcylSessionOrder {
    enum Group: Sendable {
        case ongoing, upcoming, ended
    }

    static func group(of phase: CcylPhase?) -> Group {
        switch phase {
        case .ongoing: .ongoing
        case .notOpen, .enrolling, .closed: .upcoming
        case .ended, .other, nil: .ended
        }
    }

    static func sorted(_ activities: [CyclActivity], now: Date = Date()) -> [CyclActivity] {
        grouped(activities, now: now).flatMap(\.activities)
    }

    /// 已报名列表：进行中 / 即将开始 / 已结束三组（空组不返回），同一场次只保留一次
    static func grouped(_ activities: [CyclActivity], now: Date = Date()) -> [(group: Group, activities: [CyclActivity])] {
        var seen = Set<String>()
        var buckets: [Group: [(CyclActivity, Date?)]] = [:]
        for activity in activities where seen.insert(activity.id).inserted {
            let kind = Self.group(of: CcylPhase.of(activity, now: now))
            buckets[kind, default: []].append((activity, CcylSignDate.parse(activity.startTime)))
        }
        let distantFuture = Date.distantFuture
        return [Group.ongoing, .upcoming, .ended].compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            let sorted: [(CyclActivity, Date?)]
            if group == .ended {
                // 无开始时间的排最后
                sorted = items.sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
            } else {
                sorted = items.sorted { ($0.1 ?? distantFuture) < ($1.1 ?? distantFuture) }
            }
            return (group, sorted.map(\.0))
        }
    }
}

/// 逐页拉全：这几个列表接口都不给总数，一页不满即末页。已报名、成绩单要整体排序/统计，
/// 只拿第一页会让学时统计少算（旧版统计只覆盖已加载的 10 条）
enum CcylPaging {
    static func fetchAll<T: Sendable>(
        pageSize: Int = 10,
        maxPages: Int = 30,
        _ fetch: @Sendable (_ page: Int) async throws -> [T]
    ) async throws -> [T] {
        var all: [T] = []
        for page in 1...maxPages {
            let batch = try await fetch(page)
            all += batch
            if batch.count < pageSize { break }
        }
        return all
    }
}

/// 成绩单汇总：只统计已发放（C0）的学时，按能力类型与学年分组
struct CcylCreditSummary: Sendable {
    struct TypeTotal: Identifiable, Sendable {
        let name: String
        let hours: Double
        var id: String { name }
    }

    struct YearGroup: Identifiable, Sendable {
        /// 学年起始年（2026 = 2026–2027 学年）；时间解析失败为 nil，排最后
        let startYear: Int?
        let credits: [CyclCredit]
        let hours: Double
        var id: Int { startYear ?? Int.min }
    }

    let total: Double
    let countedRecords: Int
    let byType: [TypeTotal]
    let years: [YearGroup]
    /// 有未发放的记录（审核中等）：页面注明不计入
    let hasUncounted: Bool

    /// 已发放的才计入：实测 creditStatus=C0、creditStatusName=发放；没有状态码的旧数据也算
    static func counts(_ credit: CyclCredit) -> Bool {
        credit.creditStatus.isEmpty || credit.creditStatus == "C0"
    }

    /// 9 月起算新学年（川大秋季学期 8 月底/9 月初开学，学时多在活动后数日发放）
    static func academicYear(of time: String) -> Int? {
        guard let date = CcylSignDate.parse(time) else { return nil }
        let comps = BeijingTime.calendar.dateComponents([.year, .month], from: date)
        guard let year = comps.year, let month = comps.month else { return nil }
        return month >= 9 ? year : year - 1
    }

    init(_ credits: [CyclCredit]) {
        var seen = Set<String>()
        let unique = credits.filter { seen.insert($0.id).inserted }
        let counted = unique.filter(Self.counts)
        total = counted.reduce(0) { $0 + $1.classHour }
        countedRecords = counted.count
        hasUncounted = counted.count < unique.count

        var types: [String: Double] = [:]
        for credit in counted {
            let name = credit.scoreTypeName.isEmpty ? credit.scoreType : credit.scoreTypeName
            types[name, default: 0] += credit.classHour
        }
        byType = types
            .map { TypeTotal(name: $0.key, hours: $0.value) }
            .sorted { $0.hours != $1.hours ? $0.hours > $1.hours : $0.name < $1.name }

        var buckets: [Int?: [CyclCredit]] = [:]
        for credit in unique {
            buckets[Self.academicYear(of: credit.createTime), default: []].append(credit)
        }
        years = buckets
            .map { year, items in
                YearGroup(
                    startYear: year,
                    credits: items.sorted {
                        (CcylSignDate.parse($0.createTime) ?? .distantPast) > (CcylSignDate.parse($1.createTime) ?? .distantPast)
                    },
                    hours: items.filter(Self.counts).reduce(0) { $0 + $1.classHour }
                )
            }
            .sorted { ($0.startYear ?? Int.min) > ($1.startYear ?? Int.min) }
    }
}

/// 列表里的地点去掉「四川省成都市XX区」前缀：同城活动都一样，占掉整行还把关键部分挤成省略号。
/// 详情页仍显示全称
enum CcylAddress {
    static func short(_ address: String) -> String {
        let original = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = Substring(original)
        if s.hasPrefix("四川省") { s = s.dropFirst(3) }
        guard s.hasPrefix("成都市") else { return original }
        s = s.dropFirst(3)
        // 区县（双流区、郫都区、金堂县…）：只在去掉「成都市」后才认，免得把「江安校区」当成区名
        if let range = s.range(of: #"^[^\s区县市]{1,4}[区县]"#, options: .regularExpression),
           range.upperBound < s.endIndex {
            s = s[range.upperBound...]
        }
        let result = s.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? original : result
    }
}

/// 学时数字：整数不带小数（「2 学时」），否则保留一位
enum CcylHours {
    static func text(_ hours: Double) -> String {
        hours.formatted(.number.precision(.fractionLength(0...1)))
    }
}
