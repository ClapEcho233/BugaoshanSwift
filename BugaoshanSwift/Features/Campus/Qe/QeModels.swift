import Foundation

// MARK: - 综测（xsc.scu.edu.cn/QEPhone）数据模型
// 字段名与服务端 JSON 逐字对应（解析用 SafeJSON 宽松取值）；
// 端点语义见 docs/notes/qe-api-map.md。

/// 五育类型ID（服务端约定：0001 德育 … 0005 劳育）
enum QeFiveEduType: String, CaseIterable, Identifiable, Sendable {
    case deyu = "0001"
    case zhiyu = "0002"
    case tiyu = "0003"
    case meiyu = "0004"
    case laoyu = "0005"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .deyu: return "德育"
        case .zhiyu: return "智育"
        case .tiyu: return "体育"
        case .meiyu: return "美育"
        case .laoyu: return "劳育"
        }
    }
}

/// 首页五育统计列（GetIndex.FiveEduColumn）
struct QeFiveEduColumn: Identifiable, Sendable {
    var typeName: String
    var typeId: String
    var overNum: String
    var getScore: String
    var jlScore: String

    var id: String { typeId }

    static func fromJson(_ json: [String: Any]) -> QeFiveEduColumn {
        QeFiveEduColumn(
            typeName: SafeJSON.string(json["TypeName"]),
            typeId: SafeJSON.string(json["TypeId"]),
            overNum: SafeJSON.string(json["OverNum"]),
            getScore: SafeJSON.string(json["GetScore"]),
            jlScore: SafeJSON.string(json["JLScore"])
        )
    }
}

/// 课程成绩（各接口 KSScore[] 同形）。实测报告确认页/首页 `Score` 为空、
/// 成绩在 ZKScore（正考）/ BKScore（补考）/ HKScore（缓考）；报告详情页 `Score` 有值
struct QeCourseScore: Identifiable, Sendable {
    var id: String
    var termText: String
    var courseName: String
    /// 必修/选修…（可能为空）
    var courseTypeName: String
    var credit: String
    var gradePoint: String
    /// 展示成绩：Score → 缓考 → 补考 → 正考 依次取第一个非空
    var score: String
    /// 补考成绩（有补考时副标题提示）
    var makeupScore: String

    static func fromJson(_ json: [String: Any], index: Int) -> QeCourseScore {
        let candidates = ["Score", "HKScore", "BKScore", "ZKScore"].map { SafeJSON.string(json[$0]) }
        let id = SafeJSON.string(json["Id"])
        return QeCourseScore(
            id: id.isEmpty ? "ks-\(index)" : id,
            termText: SafeJSON.string(json["TermNoText"]),
            courseName: SafeJSON.string(json["CourseName"]),
            courseTypeName: SafeJSON.string(json["CourseTypeName"]),
            credit: QeScoreText.trimmed(SafeJSON.string(json["Credit"])),
            gradePoint: SafeJSON.string(json["GradePoint"]),
            score: QeScoreText.trimmed(candidates.first { !$0.isEmpty } ?? ""),
            makeupScore: QeScoreText.trimmed(SafeJSON.string(json["BKScore"]))
        )
    }

    static func list(_ any: Any?) -> [QeCourseScore] {
        SafeJSON.objectList(any as? [Any] ?? []).enumerated().map { fromJson($1, index: $0) }
    }

    /// 按学期分组（保持服务端出现顺序）
    static func groupedByTerm(_ scores: [QeCourseScore]) -> [QeTermGroup] {
        var order: [String] = []
        var groups: [String: [QeCourseScore]] = [:]
        for score in scores {
            if groups[score.termText] == nil { order.append(score.termText) }
            groups[score.termText, default: []].append(score)
        }
        return order.map { QeTermGroup(term: $0, items: groups[$0] ?? []) }
    }
}

/// 同一学期的课程成绩
struct QeTermGroup: Identifiable, Sendable {
    var term: String
    var items: [QeCourseScore]
    var id: String { term }
}

/// 分数/次数文本工具
enum QeScoreText {
    /// "88.00" → "88"、"32.50" → "32.5"；非数字原样返回
    static func trimmed(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.contains("."), Double(s) != nil else { return s }
        var t = s
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }

    /// "6 次" → "6"（五育统计列自带单位）
    static func count(_ raw: String) -> String {
        let digits = raw.filter { $0.isNumber || $0 == "." }
        return digits.isEmpty ? (raw.isEmpty ? "-" : raw) : digits
    }
}

/// 服务端时间段文本（「A至B」「A 到 B」）→ 紧凑显示（同日只显示一次日期、去秒）
enum QeTimeRange {
    static func display(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        // 纯日期段（如报告批次「2025-09-01 到 2026-09-29」）保留原文，避免补出 00:00 并丢年份
        guard !s.isEmpty, s.contains(":") else { return s }
        for sep in ["至", "到", "~"] {
            let parts = s.components(separatedBy: sep)
            if parts.count == 2 {
                return CcylTimeDisplay.range(
                    parts[0].trimmingCharacters(in: .whitespaces),
                    parts[1].trimmingCharacters(in: .whitespaces),
                    fallback: s
                )
            }
        }
        return s
    }

    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()

    /// 时间段的结束时刻；无法解析返回 nil
    static func endDate(_ raw: String) -> Date? {
        for sep in ["至", "到", "~"] {
            let parts = raw.components(separatedBy: sep)
            if parts.count == 2 {
                return CcylSignDate.parse(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// 时间段的结束时刻（如报名截止）→「09-29 19:00」
    static func end(_ raw: String) -> String? {
        endDate(raw).map(shortFormatter.string(from:))
    }
}

/// 首页（GetIndex）
struct QeIndex: Sendable {
    var stuName: String
    var fiveEdu: [QeFiveEduColumn]
    /// 课程成绩（首页展示最近学期）
    var ksScore: [QeCourseScore]
    /// 是否需要确认综测报告。服务端 `IsReportConfirm` 为 **true 时表示待确认**
    /// （H5 首页 `1==IsReportConfirm` 时弹「请确认我的评价报告！」），确认后变 false
    var needsReportConfirm: Bool

    static func fromJson(_ json: [String: Any]) -> QeIndex {
        let stuInfo = json["StuInfo"] as? [String: Any]
        return QeIndex(
            stuName: SafeJSON.string(stuInfo?["Name"]),
            fiveEdu: SafeJSON.objectList(json["FiveEduColumn"] as? [Any] ?? [])
                .map(QeFiveEduColumn.fromJson),
            ksScore: QeCourseScore.list(json["KSScore"]),
            needsReportConfirm: SafeJSON.bool(json["IsReportConfirm"], fallback: false)
        )
    }
}

/// 筛选字典项（GetActivityPageList.YearTime / ActionType / …）
struct QeFilterOption: Identifiable, Hashable, Sendable {
    var text: String
    var value: String

    var id: String { value }

    static func list(_ any: Any?) -> [QeFilterOption] {
        // 服务端首项是 {text:"", value:""} 的「全部」占位，由 UI 自行提供
        SafeJSON.objectList(any as? [Any] ?? []).map {
            QeFilterOption(text: SafeJSON.string($0["text"]), value: SafeJSON.string($0["value"]))
        }
        .filter { !$0.value.isEmpty && !$0.text.isEmpty }
    }
}

/// 活动列表项（GetActivityPageList.PageData.Items）
struct QeActivityItem: Identifiable, Sendable {
    var id: String
    var actionName: String
    var publishUnitName: String
    /// 活动时间「2026-09-16 15:30:00至2026-09-18 16:00:00」
    var actionTime: String
    /// 报名时间窗
    var bmTime: String
    var actionField: String
    /// 大类显示名（如「德育素质」）
    var actionType: String
    /// 具体类型名（如「班团会议」）
    var typeName: String
    var actionLevel: String
    /// 报名状态：0 未报名 / 1 已报名
    var signStatus: String
    /// 已签到 / 已签退（"1" = 是）
    var qdStatus: String
    var qtStatus: String
    /// 需要签到 / 需要签退
    var isQD: String
    var isQT: String
    var roleName: String
    /// 学期「2026-2027学年第1学期」
    var yearTime: String

    var isSignedUp: Bool { signStatus == "1" }
    var missingSignIn: Bool { isQD == "1" && qdStatus != "1" }
    var missingSignOut: Bool { isQT == "1" && qtStatus != "1" }

    /// 该活动是否实际计入五育：已报名，且需要签到的已签到、需要签退的已签退。
    /// 首页 FiveEduColumn 统计与实际对不上（如团日已签到却显示已获得 0），也没有
    /// 其他字段直接标明「已计入」（列表 Score 实测恒为空），故按签到状态自行判定
    var countsTowardQe: Bool { isSignedUp && !missingSignIn && !missingSignOut }

    /// 所属五育（ActionType「德育素质」→ 德育）
    var fiveEduType: QeFiveEduType? {
        guard let first = actionType.first else { return nil }
        return QeFiveEduType.allCases.first { $0.label.first == first }
    }

    /// 学年「2026-2027学年」（取自学期文本）
    var academicYear: String {
        guard let range = yearTime.range(of: "学年") else { return yearTime }
        return String(yearTime[..<range.upperBound])
    }

    static func fromJson(_ json: [String: Any]) -> QeActivityItem {
        QeActivityItem(
            id: SafeJSON.string(json["Id"]),
            actionName: SafeJSON.string(json["ActionName"]),
            publishUnitName: SafeJSON.string(json["PublishUnitName"]),
            actionTime: SafeJSON.string(json["ActionTime"]),
            bmTime: SafeJSON.string(json["BMTime"]),
            actionField: SafeJSON.string(json["ActionField"]),
            actionType: SafeJSON.string(json["ActionType"]),
            typeName: SafeJSON.string(json["TypeName"]),
            actionLevel: SafeJSON.string(json["ActionLevel"]),
            signStatus: SafeJSON.string(json["SignStatus"]),
            qdStatus: SafeJSON.string(json["QDStatus"]),
            qtStatus: SafeJSON.string(json["QTStatus"]),
            isQD: SafeJSON.string(json["IsQD"]),
            isQT: SafeJSON.string(json["IsQT"]),
            roleName: SafeJSON.string(json["RoleName"]),
            yearTime: SafeJSON.string(json["YearTime"])
        )
    }
}

/// 活动列表 status 参数（H5 页签：1 可参与 / 2 已参与）
enum QeActivityListStatus: Int, CaseIterable, Identifiable, Sendable {
    case available = 1
    case participated = 2

    var id: Int { rawValue }
}

/// 某学年五育活动的自算统计（来自「已参与」列表）
struct QeFiveEduTally: Sendable {
    struct Cell: Sendable {
        /// 已计入（签到/签退完整）
        var counted = 0
        /// 已报名但缺签到或签退
        var incomplete = 0
    }

    var academicYear: String
    var cells: [QeFiveEduType: Cell]

    /// 按学年分组统计，学年倒序（最新在前）
    static func byAcademicYear(_ items: [QeActivityItem]) -> [QeFiveEduTally] {
        var groups: [String: [QeFiveEduType: Cell]] = [:]
        for item in items where item.isSignedUp {
            guard let type = item.fiveEduType else { continue }
            var cell = groups[item.academicYear, default: [:]][type, default: Cell()]
            if item.countsTowardQe {
                cell.counted += 1
            } else {
                cell.incomplete += 1
            }
            groups[item.academicYear, default: [:]][type] = cell
        }
        return groups
            .map { QeFiveEduTally(academicYear: $0.key, cells: $0.value) }
            .sorted { $0.academicYear > $1.academicYear }
    }
}

/// 分页信封（列表接口共用形态）
struct QePageData<T: Sendable>: Sendable {
    var currentPage: Int
    var totalPages: Int
    var totalItems: Int
    var items: [T]
}

/// 活动列表响应（含筛选字典）
struct QeActivityListResult: Sendable {
    var yearTime: [QeFilterOption]
    var actionType: [QeFilterOption]
    var activityLevel: [QeFilterOption]
    var cyStatus: [QeFilterOption]
    var page: QePageData<QeActivityItem>

    static func fromJson(_ json: [String: Any]) -> QeActivityListResult {
        let pd = json["PageData"] as? [String: Any] ?? [:]
        return QeActivityListResult(
            yearTime: QeFilterOption.list(json["YearTime"]),
            actionType: QeFilterOption.list(json["ActionType"]),
            activityLevel: QeFilterOption.list(json["ActivityLevel"]),
            cyStatus: QeFilterOption.list(json["CYStatus"]),
            page: QePageData(
                currentPage: SafeJSON.int(pd["CurrentPage"], fallback: 1),
                totalPages: SafeJSON.int(pd["TotalPages"], fallback: 1),
                totalItems: SafeJSON.int(pd["TotalItems"]),
                items: SafeJSON.objectList(pd["Items"] as? [Any] ?? []).map(QeActivityItem.fromJson)
            )
        )
    }
}

/// 活动详情（GetActivityDetail.Data + ActionRole）
struct QeActivityDetail: Sendable {
    var id: String
    var yearTerm: String
    var actionName: String
    var publishUnitName: String
    var applyMenName: String
    var actionBigType: String
    var typeName: String
    var actionLevel: String
    var activityTime: String
    var bmTime: String
    /// 名额（"13"；空 = 不限）
    var limitNum: String
    var isQD: String
    var isQT: String
    var qdTime: String
    var qtTime: String
    var qdTypeName: String
    var qdMemo: String
    var actionField: String
    var actionIntro: String
    var memo: String
    var collegeNoLimit: String
    var specialtyNameLimit: String
    /// 0 未报名 / 1 已报名
    var signStatus: String
    /// 可选参与角色（picker 用）
    var actionRole: [QeFilterOption]

    var isSignedUp: Bool { signStatus == "1" }

    static func fromJson(_ json: [String: Any]) -> QeActivityDetail {
        let data = json["Data"] as? [String: Any] ?? [:]
        return QeActivityDetail(
            id: SafeJSON.string(data["Id"]),
            yearTerm: SafeJSON.string(data["YearTerm"]),
            actionName: SafeJSON.string(data["ActionName"]),
            publishUnitName: SafeJSON.string(data["PublishUnitName"]),
            applyMenName: SafeJSON.string(data["ApplyMenName"]),
            actionBigType: SafeJSON.string(data["ActionBigType"]),
            typeName: SafeJSON.string(data["TypeName"]),
            actionLevel: SafeJSON.string(data["ActionLevel"]),
            activityTime: SafeJSON.string(data["ActivityTime"]),
            bmTime: SafeJSON.string(data["BMTime"]),
            limitNum: SafeJSON.string(data["LimitNum"]),
            isQD: SafeJSON.string(data["IsQD"]),
            isQT: SafeJSON.string(data["IsQT"]),
            qdTime: SafeJSON.string(data["QDTime"]),
            qtTime: SafeJSON.string(data["QTTime"]),
            qdTypeName: SafeJSON.string(data["QDTypeName"]),
            qdMemo: SafeJSON.string(data["QDMemo"]),
            actionField: SafeJSON.string(data["ActionField"]),
            actionIntro: SafeJSON.string(data["ActionIntro"]),
            memo: SafeJSON.string(data["Memo"]),
            collegeNoLimit: SafeJSON.string(data["CollegeNoLimit"]),
            specialtyNameLimit: SafeJSON.string(data["SpecialtyNameLimit"]),
            signStatus: SafeJSON.string(data["SignStatus"]),
            actionRole: QeFilterOption.list(json["ActionRole"])
        )
    }
}

/// 动作接口统一响应 {errcode, errmsg}
struct QeActionResult: Sendable {
    var errcode: Int
    var errmsg: String

    var isSuccess: Bool { errcode == 0 }

    static func fromJson(_ json: [String: Any]) -> QeActionResult {
        QeActionResult(
            errcode: SafeJSON.int(json["errcode"]),
            errmsg: SafeJSON.string(json["errmsg"])
        )
    }
}

/// 待签到列表项（GetSignInActivityList.Items）
struct QeSignItem: Identifiable, Sendable {
    var id: String
    var actionName: String
    var actionType: String
    var actionTime: String
    var actionField: String
    /// 签到方式名（拍照签到/位置签到/验证码签到/扫码签到…）
    var qdTypeName: String
    /// 负责人
    var fzr: String
    /// 0 不在签到/签退时间段内 / 1 可签到 / 2 已签到 / 3 已签退
    var isSIgn: String
    /// 签到方式类型码：1 验证码 / 3·5 照片 / 4 附件 / 5·6·8 位置 / 其他 扫码等
    var qdType: String

    var statusText: String {
        switch isSIgn {
        case "1": return "可签到/签退"
        case "2": return "已签到"
        case "3": return "已签退"
        default: return "不在时间范围内"
        }
    }
    var canSign: Bool { isSIgn == "1" }

    static func fromJson(_ json: [String: Any]) -> QeSignItem {
        QeSignItem(
            id: SafeJSON.string(json["Id"]),
            actionName: SafeJSON.string(json["ActionName"]),
            actionType: SafeJSON.string(json["ActionType"]),
            actionTime: SafeJSON.string(json["ActionTime"]),
            actionField: SafeJSON.string(json["ActionField"]),
            qdTypeName: SafeJSON.string(json["QDTypeName"]),
            fzr: SafeJSON.string(json["FZR"]),
            isSIgn: SafeJSON.string(json["IsSIgn"]),
            qdType: SafeJSON.string(json["QDType"])
        )
    }
}

/// 签到信息（GetSignInActivityInfo 返回的 Info）。
/// 提交时须原样回传（补上用户输入字段），因此保留原始字典往返，
/// 仅对 UI 需要读写的字段做类型化存取。
/// raw 只装 JSONSerialization 解出的不可变值，按值语义跨并发域传递，故 @unchecked。
struct QeSignInfo: @unchecked Sendable {
    var raw: [String: Any]

    init(raw: [String: Any]) {
        self.raw = raw
    }

    var id: String { SafeJSON.string(raw["Id"]) }
    var actionName: String { SafeJSON.string(raw["ActionName"]) }
    var qdTypeName: String { SafeJSON.string(raw["QDTypeName"]) }
    var qdMemo: String { SafeJSON.string(raw["QDMemo"]) }
    var qdTime: String { SafeJSON.string(raw["QDTime"]) }
    var qtTime: String { SafeJSON.string(raw["QTTime"]) }
    /// 照片/附件上传端点（QDType 3/4/5）
    var serviceUploadUrl: String { SafeJSON.string(raw["ServiceUploadUrl"]) }
    /// 已上传文件（[{Address: "..."}]）
    var fileList: [[String: Any]] { SafeJSON.objectList(raw["FileList"] as? [Any] ?? []) }
    /// 验证码（QDType 1 用户输入）
    var qdParam: String {
        get { SafeJSON.string(raw["QDParam"]) }
        set { raw["QDParam"] = newValue }
    }
    /// 扫码内容（二维码签到；用户输入/扫码得到）
    var content: String {
        get { SafeJSON.string(raw["Content"]) }
        set { raw["Content"] = newValue }
    }
    var lat: Double { SafeJSON.double(raw["Lat"]) }
    var lng: Double { SafeJSON.double(raw["Lng"]) }
    var signPlcae: String {  // 服务端字段名即此拼写（SignPlcae）
        get { SafeJSON.string(raw["SignPlcae"]) }
        set { raw["SignPlcae"] = newValue }
    }

    mutating func setLocation(lat: Double, lng: Double, place: String) {
        raw["Lat"] = lat
        raw["Lng"] = lng
        raw["SignPlcae"] = place
    }

    mutating func appendFile(address: String) {
        var files = fileList
        files.append(["Address": address])
        raw["FileList"] = files
    }

    /// 提交用 JSON 序列化（SaveStuActivitySgin 的 model 字段）
    func serialized() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: raw)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// 报告确认页的单项五育明细（ActionTypeList[]）
struct QeReportActionType: Identifiable, Sendable {
    struct Item: Identifiable, Sendable {
        var id: Int
        var name: String
        var project: String
        var yearTime: String
        var score: String

        static func fromJson(_ json: [String: Any], index: Int) -> Item {
            Item(
                id: index,
                name: SafeJSON.string(json["ActiveThing"]),
                project: SafeJSON.string(json["ProjectName"]),
                yearTime: SafeJSON.string(json["YearTime"]),
                score: QeScoreText.trimmed(SafeJSON.string(json["StuScore"]))
            )
        }
    }

    var typeId: String
    var typeName: String
    /// 计分式「35.00-0.00+0.00=70.00」
    var formula: String
    var added: [Item]
    var subtracted: [Item]

    var id: String { typeId }

    static func fromJson(_ json: [String: Any]) -> QeReportActionType {
        QeReportActionType(
            typeId: SafeJSON.string(json["TypeId"]),
            typeName: SafeJSON.string(json["TypeName"]),
            formula: SafeJSON.string(json["LastScore"]),
            added: SafeJSON.objectList(json["AddActionList"] as? [Any] ?? [])
                .enumerated().map { Item.fromJson($1, index: $0) },
            subtracted: SafeJSON.objectList(json["SubActionList"] as? [Any] ?? [])
                .enumerated().map { Item.fromJson($1, index: $0) }
        )
    }
}

/// 综测报告确认页（GetEvaluationReportPage）
struct QeReportOrder: Sendable {
    struct OrderConfig: Sendable {
        var orderName: String
        var yearTime: String
        var judgeJc: String
        var statusName: String
        var beTime: String
        var tip: String
        var remark: String
    }
    struct StudentInfo: Sendable {
        var name: String
        var studentId: String
        var collegeName: String
        var specialtyName: String
        var className: String
    }
    struct JudgeScore: Sendable {
        var sumScore: String
        var studyScore: String
        /// 学业折算式「88.74×80.00%=70.99」（根级 StudyLastScore）
        var studyFormula: String
        /// 德/智/体/美/劳 五育分（TypeScore1~5）
        var typeScores: [String]
        var sumClassRankBL: String
        var sumSpecialtyRankBL: String
        var studyClassRankBL: String
        var studySpecialtyRankBL: String
        /// 本人确认状态："0" 未确认 / "1" 已确认（H5 以此决定是否显示确认按钮）；
        /// 注意 OrderConfig.StatusName 是批次级文案，确认后仍为「未确认」
        var statusName: String

        var isConfirmed: Bool { statusName == "1" }
        var canConfirm: Bool { statusName == "0" }
    }

    var orderConfig: OrderConfig
    var studentInfo: StudentInfo
    var judgeScore: JudgeScore
    /// 五育加减分明细（ActionTypeList）
    var actionTypes: [QeReportActionType]
    /// 课程成绩
    var ksScore: [QeCourseScore]

    static func fromJson(_ json: [String: Any]) -> QeReportOrder {
        let oc = json["OrderConfig"] as? [String: Any] ?? [:]
        let si = json["StudentInfo"] as? [String: Any] ?? [:]
        let js = json["JudgeScore"] as? [String: Any] ?? [:]
        return QeReportOrder(
            orderConfig: OrderConfig(
                orderName: SafeJSON.string(oc["OrderName"]),
                yearTime: SafeJSON.string(oc["YearTime"]),
                judgeJc: SafeJSON.string(oc["JudgeJc"]),
                statusName: SafeJSON.string(oc["StatusName"]),
                beTime: SafeJSON.string(oc["BETime"]),
                tip: SafeJSON.string(oc["Tip"]),
                remark: SafeJSON.string(oc["Remark"])
            ),
            studentInfo: StudentInfo(
                name: SafeJSON.string(si["Name"]),
                studentId: SafeJSON.string(si["StudentId"]),
                collegeName: SafeJSON.string(si["CollegeName"]),
                specialtyName: SafeJSON.string(si["SpecialtyName"]),
                className: SafeJSON.string(si["ClassName"])
            ),
            judgeScore: JudgeScore(
                sumScore: SafeJSON.string(js["SumScore"]),
                studyScore: SafeJSON.string(js["StudyScore"]),
                studyFormula: SafeJSON.string(json["StudyLastScore"]),
                typeScores: (1...5).map { SafeJSON.string(js["TypeScore\($0)"]) },
                sumClassRankBL: SafeJSON.string(js["SumClassRankBL"]),
                sumSpecialtyRankBL: SafeJSON.string(js["SumSpecialtyRankBL"]),
                studyClassRankBL: SafeJSON.string(js["StudyClassRankBL"]),
                studySpecialtyRankBL: SafeJSON.string(js["StudySpecialtyRankBL"]),
                statusName: SafeJSON.string(js["StatusName"])
            ),
            actionTypes: SafeJSON.objectList(json["ActionTypeList"] as? [Any] ?? [])
                .map(QeReportActionType.fromJson),
            ksScore: QeCourseScore.list(json["KSScore"])
        )
    }
}

/// 综测报告学年列表项（GetEvaluationReportList.PageData）
struct QeReportYearItem: Identifiable, Sendable {
    var id: String
    var yearTime: String
    var studyScore: String
    /// 德/智/体/美/劳
    var typeScore1: String
    var typeScore2: String
    var typeScore3: String
    var typeScore4: String
    var typeScore5: String
    var sumScore: String
    var sumClassRank: String
    var sumSpecialtyRank: String

    /// 德→劳 五育分
    var typeScores: [String] { [typeScore1, typeScore2, typeScore3, typeScore4, typeScore5] }

    static func fromJson(_ json: [String: Any]) -> QeReportYearItem {
        QeReportYearItem(
            id: SafeJSON.string(json["Id"]),
            yearTime: SafeJSON.string(json["YearTime"]),
            studyScore: SafeJSON.string(json["StudyScore"]),
            typeScore1: SafeJSON.string(json["TypeScore1"]),
            typeScore2: SafeJSON.string(json["TypeScore2"]),
            typeScore3: SafeJSON.string(json["TypeScore3"]),
            typeScore4: SafeJSON.string(json["TypeScore4"]),
            typeScore5: SafeJSON.string(json["TypeScore5"]),
            sumScore: SafeJSON.string(json["SumScore"]),
            sumClassRank: SafeJSON.string(json["SumClassRank"]),
            sumSpecialtyRank: SafeJSON.string(json["SumSpecialtyRank"])
        )
    }
}

/// 综测报告学年列表响应
struct QeReportListResult: Sendable {
    var yearTime: [QeFilterOption]
    var page: QePageData<QeReportYearItem>

    static func fromJson(_ json: [String: Any]) -> QeReportListResult {
        // 实测 PageData 直接是条目数组（非分页信封）；两种形态都兼容
        if let rows = json["PageData"] as? [Any] {
            let items = SafeJSON.objectList(rows).map(QeReportYearItem.fromJson)
            return QeReportListResult(
                yearTime: QeFilterOption.list(json["YearTime"]),
                page: QePageData(currentPage: 1, totalPages: 1, totalItems: items.count, items: items)
            )
        }
        let pd = json["PageData"] as? [String: Any] ?? [:]
        return QeReportListResult(
            yearTime: QeFilterOption.list(json["YearTime"]),
            page: QePageData(
                currentPage: SafeJSON.int(pd["CurrentPage"], fallback: 1),
                totalPages: SafeJSON.int(pd["TotalPages"], fallback: 1),
                totalItems: SafeJSON.int(pd["TotalItems"]),
                items: SafeJSON.objectList(pd["Items"] as? [Any] ?? []).map(QeReportYearItem.fromJson)
            )
        )
    }
}

/// 综测报告详情（GetEvaluationReport?Id=&typeId=；按页签逐五育/学业拉取）
struct QeReportDetail: Sendable {
    /// 实测字段：ActionThing / Credit / ProjectName / YearTerm；旧形态 ActionName / Score / ActionTime 兜底
    struct ActionScore: Identifiable, Sendable {
        var id: Int
        var name: String
        var project: String
        var score: String
        var time: String

        static func fromJson(_ json: [String: Any], index: Int) -> ActionScore {
            func first(_ keys: String...) -> String {
                keys.lazy.map { SafeJSON.string(json[$0]) }.first { !$0.isEmpty } ?? ""
            }
            return ActionScore(
                id: index,
                name: first("ActionThing", "ActionName"),
                project: first("ProjectName"),
                score: QeScoreText.trimmed(first("Credit", "Score")),
                time: first("YearTerm", "ActionTime")
            )
        }
    }

    /// 服务端标题，如「德育成绩排名(前5%)」（其中百分比实测与真实名次不符，UI 不展示）
    var titleName: String
    var className: String
    /// 该五育总分（学业页签无此字段）
    var allScore: String
    var actionScores: [ActionScore]
    var ksScore: [QeCourseScore]

    static func fromJson(_ json: [String: Any]) -> QeReportDetail {
        QeReportDetail(
            titleName: SafeJSON.string(json["TitleName"]),
            className: SafeJSON.string(json["ClassName"]),
            allScore: QeScoreText.trimmed(SafeJSON.string(json["FiveEduActionAllScore"])),
            actionScores: SafeJSON.objectList(json["FiveEduActionScore"] as? [Any] ?? [])
                .enumerated().map { ActionScore.fromJson($1, index: $0) },
            ksScore: QeCourseScore.list(json["KSScore"])
        )
    }
}

/// 定位反查结果（GetActivityLocation：服务端把经纬度规范化为签到地址）
struct QeLocationResult: Sendable {
    var lat: Double
    var lng: Double
    var addr: String
}
