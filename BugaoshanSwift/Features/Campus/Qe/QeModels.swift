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

/// 首页（GetIndex）
struct QeIndex: Sendable {
    var stuName: String
    var fiveEdu: [QeFiveEduColumn]
    /// 课程成绩（首页展示最近学期）
    var ksScore: [[String: String]]
    /// 综测报告是否已确认（false = 待确认）
    var isReportConfirm: Bool

    static func fromJson(_ json: [String: Any]) -> QeIndex {
        let stuInfo = json["StuInfo"] as? [String: Any]
        return QeIndex(
            stuName: SafeJSON.string(stuInfo?["Name"]),
            fiveEdu: SafeJSON.objectList(json["FiveEduColumn"] as? [Any] ?? [])
                .map(QeFiveEduColumn.fromJson),
            ksScore: SafeJSON.objectList(json["KSScore"] as? [Any] ?? []).map { item in
                var row: [String: String] = [:]
                for (k, v) in item { row[k] = SafeJSON.string(v) }
                return row
            },
            isReportConfirm: SafeJSON.bool(json["IsReportConfirm"], fallback: true)
        )
    }
}

/// 筛选字典项（GetActivityPageList.YearTime / ActionType / …）
struct QeFilterOption: Identifiable, Hashable, Sendable {
    var text: String
    var value: String

    var id: String { value }

    static func list(_ any: Any?) -> [QeFilterOption] {
        SafeJSON.objectList(any as? [Any] ?? []).map {
            QeFilterOption(text: SafeJSON.string($0["text"]), value: SafeJSON.string($0["value"]))
        }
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

    var isSignedUp: Bool { signStatus == "1" }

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
            roleName: SafeJSON.string(json["RoleName"])
        )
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
struct QeSignInfo: Sendable {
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
        var typeScore: String
        var type: String
        var sumClassRankBL: String
        var sumSpecialtyRankBL: String
        var studyClassRankBL: String
        var studySpecialtyRankBL: String
        var statusName: String
    }

    var orderConfig: OrderConfig
    var studentInfo: StudentInfo
    var judgeScore: JudgeScore
    /// 课程成绩
    var ksScore: [[String: String]]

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
                typeScore: SafeJSON.string(js["TypeScore"]),
                type: SafeJSON.string(js["Type"]),
                sumClassRankBL: SafeJSON.string(js["SumClassRankBL"]),
                sumSpecialtyRankBL: SafeJSON.string(js["SumSpecialtyRankBL"]),
                studyClassRankBL: SafeJSON.string(js["StudyClassRankBL"]),
                studySpecialtyRankBL: SafeJSON.string(js["StudySpecialtyRankBL"]),
                statusName: SafeJSON.string(js["StatusName"])
            ),
            ksScore: SafeJSON.objectList(json["KSScore"] as? [Any] ?? []).map { item in
                var row: [String: String] = [:]
                for (k, v) in item { row[k] = SafeJSON.string(v) }
                return row
            }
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
    struct ActionScore: Identifiable, Sendable {
        var id = UUID()
        var name: String
        var score: String
        var time: String

        static func fromJson(_ json: [String: Any]) -> ActionScore {
            ActionScore(
                name: SafeJSON.string(json["ActionName"]),
                score: SafeJSON.string(json["Score"]),
                time: SafeJSON.string(json["ActionTime"])
            )
        }
    }

    var titleName: String
    var className: String
    /// 该五育（或学业）总分
    var allScore: String
    var actionScores: [ActionScore]
    var ksScore: [[String: String]]

    static func fromJson(_ json: [String: Any]) -> QeReportDetail {
        QeReportDetail(
            titleName: SafeJSON.string(json["TitleName"]),
            className: SafeJSON.string(json["ClassName"]),
            allScore: SafeJSON.string(json["FiveEduActionAllScore"]),
            actionScores: SafeJSON.objectList(json["FiveEduActionScore"] as? [Any] ?? [])
                .map(ActionScore.fromJson),
            ksScore: SafeJSON.objectList(json["KSScore"] as? [Any] ?? []).map { item in
                var row: [String: String] = [:]
                for (k, v) in item { row[k] = SafeJSON.string(v) }
                return row
            }
        )
    }
}

/// 定位反查结果（GetActivityLocation：服务端把经纬度规范化为签到地址）
struct QeLocationResult: Sendable {
    var lat: Double
    var lng: Double
    var addr: String
}
