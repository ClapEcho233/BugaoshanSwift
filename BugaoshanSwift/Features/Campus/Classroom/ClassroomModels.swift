import Foundation

// MARK: - 校区/楼栋/教室模型（对应 lib/pages/campus/models/classroom_model.dart）

/// 校区（zhjw 教室查询索引 xqList 项）
struct ClassroomCampus: Identifiable, Equatable, Sendable {
    let campusName: String
    let campusNumber: String

    var id: String { campusNumber }

    static func fromJson(_ json: [String: Any]) -> ClassroomCampus {
        ClassroomCampus(
            campusName: SafeJSON.string(json["campusName"]),
            campusNumber: SafeJSON.string(json["campusNumber"])
        )
    }
}

/// 教学楼（zhjw 教室查询索引 jxlList 项；编号在嵌套 id 内且可能为数值）
struct ClassroomBuilding: Identifiable, Equatable, Sendable {
    let campusNumber: String
    let teachingBuildingNumber: String
    let teachingBuildingName: String

    var id: String { "\(campusNumber)-\(teachingBuildingNumber)" }

    static func fromJson(_ json: [String: Any]) -> ClassroomBuilding {
        let id = json["id"] as? [String: Any] ?? [:]
        return ClassroomBuilding(
            campusNumber: SafeJSON.string(id["campusNumber"]),
            teachingBuildingNumber: SafeJSON.string(id["teachingBuildingNumber"]),
            teachingBuildingName: SafeJSON.string(json["teachingBuildingName"])
        )
    }
}

/// 教室（jasInfo 返回的 classrooms 项）
struct ClassroomInfo: Identifiable, Equatable, Sendable {
    let classroomName: String
    let classroomStatusCode: String
    let classroomTypeCode: String
    let campusNumber: String
    /// 教室编号（唯一，供占用表关联）
    let classroomNumber: String
    let teachingBuildingNumber: String
    /// 座位数
    let placeNum: Int
    let remark: String
    /// 是否可借用（"是"/"否"）
    let sfkjy: String

    var id: String { classroomNumber }

    static func fromJson(_ json: [String: Any]) -> ClassroomInfo {
        let id = json["id"] as? [String: Any] ?? [:]
        return ClassroomInfo(
            classroomName: SafeJSON.string(json["classroomName"]),
            classroomStatusCode: SafeJSON.string(json["classroomStatusCode"]),
            classroomTypeCode: SafeJSON.string(json["classroomTypeCode"]),
            campusNumber: SafeJSON.string(id["campusNumber"]),
            classroomNumber: SafeJSON.string(id["classroomNumber"]),
            teachingBuildingNumber: SafeJSON.string(id["teachingBuildingNumber"]),
            placeNum: SafeJSON.int(json["placeNum"]),
            remark: SafeJSON.string(json["remark"]),
            sfkjy: SafeJSON.string(json["sfkjy"])
        )
    }
}

// MARK: - 占用状态

/// 节次占用状态（由 occupancymoduleId 映射）
enum ClassroomPeriodStatus: CaseIterable, Equatable, Sendable {
    case free
    case inClass
    case exam
    case experiment
    case borrowed

    /// occupancymoduleId → 状态（06 上课 / 07 考试 / 14 实验 / room 借用 / 其余空闲）
    init(occupancymoduleId: String) {
        switch occupancymoduleId {
        case "06": self = .inClass
        case "07": self = .exam
        case "14": self = .experiment
        case "room": self = .borrowed
        default: self = .free
        }
    }
}

/// 教室某节次的占用时段（jasInfo 返回的 classroomTime 项）
struct ClassroomTimeSlot: Equatable, Sendable {
    let campusNumber: String
    let teachingBuildingNumber: String
    let classroomNumber: String
    /// 星期（1-7）
    let xq: Int
    /// 起始节次（1-12）
    let sessionstart: Int
    /// 连续节数
    let continuingsession: Int
    let timestatenumber: String
    let occupancymoduleId: String

    var status: ClassroomPeriodStatus {
        ClassroomPeriodStatus(occupancymoduleId: occupancymoduleId)
    }

    static func fromJson(_ json: [String: Any]) -> ClassroomTimeSlot {
        let id = json["id"] as? [String: Any] ?? [:]
        return ClassroomTimeSlot(
            campusNumber: SafeJSON.string(id["campusNumber"]),
            teachingBuildingNumber: SafeJSON.string(id["teachingBuildingNumber"]),
            classroomNumber: SafeJSON.string(id["classroomNumber"]),
            xq: SafeJSON.int(id["xq"]),
            sessionstart: SafeJSON.int(id["sessionstart"]),
            continuingsession: max(SafeJSON.int(json["continuingsession"], fallback: 1), 1),
            timestatenumber: SafeJSON.string(json["timestatenumber"]),
            occupancymoduleId: SafeJSON.string(json["occupancymoduleId"])
        )
    }
}

/// 占用时段列表 → {节次: 状态}（连续节次逐节展开；同节多次占用后者覆盖，与 Dart 版一致）
func classroomPeriodStatusMap(_ timeSlots: [ClassroomTimeSlot]) -> [Int: ClassroomPeriodStatus] {
    var map: [Int: ClassroomPeriodStatus] = [:]
    for slot in timeSlots {
        let duration = max(slot.continuingsession, 1)
        for offset in 0..<duration {
            map[slot.sessionstart + offset] = slot.status
        }
    }
    return map
}

// MARK: - 查询结果

/// 教室占用查询结果（jasInfo 解析产物）
struct ClassroomQueryResult: Sendable {
    let classrooms: [ClassroomInfo]
    let classroomTime: [ClassroomTimeSlot]
    /// 查询日期（yyyy-MM-dd，服务端回显）
    let date: String
    /// 教学周（jxzc；假期为 0）
    let jxzc: Int

    static func fromJson(_ json: [String: Any]) -> ClassroomQueryResult {
        let rooms = (json["classrooms"] as? [[String: Any]] ?? []).map(ClassroomInfo.fromJson)
        let times = (json["classroomTime"] as? [[String: Any]] ?? []).map(ClassroomTimeSlot.fromJson)
        return ClassroomQueryResult(
            classrooms: rooms,
            classroomTime: times,
            date: SafeJSON.string(json["date"]),
            jxzc: SafeJSON.int(json["jxzc"])
        )
    }

    func slotsFor(_ classroomNumber: String) -> [ClassroomTimeSlot] {
        classroomTime.filter { $0.classroomNumber == classroomNumber }
    }

    func periodStatusMap(_ classroomNumber: String) -> [Int: ClassroomPeriodStatus] {
        classroomPeriodStatusMap(slotsFor(classroomNumber))
    }

    /// [start, end] 区间内全部空闲的教室（节次筛选；仅当天数据有意义）
    func rooms(freeBetween start: Int, _ end: Int) -> [ClassroomInfo] {
        guard start <= end else { return classrooms }
        return classrooms.filter { room in
            let statusMap = periodStatusMap(room.classroomNumber)
            return (start...end).allSatisfy { (statusMap[$0] ?? .free) == .free }
        }
    }
}

// MARK: - 节次时间计算（对应 classroom_page.dart _currentPeriod）

enum ClassroomTimeMath {

    /// 当前节次（1-N；不在任何节次及其课间/预备期时返回 nil）。
    /// 语义与 Dart 版逐条一致：
    /// - 节次内 → 该节
    /// - 第一节前 15 分钟预备期 → 第 1 节
    /// - 课间（本节结束到下节开始）→ 下一节
    static func currentPeriod(
        timeSlots: [TimeSlot],
        minuteOfDay: Int,
        preClassLeadMinutes: Int = 15
    ) -> Int? {
        guard !timeSlots.isEmpty else { return nil }
        for (index, slot) in timeSlots.enumerated() {
            let start = slot.startMinuteOfDay
            let end = slot.endMinuteOfDay
            if minuteOfDay >= start && minuteOfDay < end {
                return index + 1
            }
            if index == 0,
               minuteOfDay >= start - preClassLeadMinutes,
               minuteOfDay < start {
                return 1
            }
            if index + 1 < timeSlots.count {
                let nextStart = timeSlots[index + 1].startMinuteOfDay
                if minuteOfDay >= end && minuteOfDay < nextStart {
                    return index + 2
                }
            }
        }
        return nil
    }

    /// 当前分钟数（设备本地时区，与日期选择器一致）
    static func minuteOfDay(of date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }
}
