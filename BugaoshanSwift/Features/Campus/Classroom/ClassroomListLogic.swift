import Foundation

// MARK: - 教室列表的节次筛选、排序与「能空多久」（纯逻辑，单测 ClassroomListLogicTests）

/// 节次筛选：只列出所选节次全部空闲的教室
enum ClassroomPeriodFilter: Hashable, Sendable {
    case all
    /// 当前节次（课间取下一节）：只对今天的上课时段有意义
    case now
    case custom(start: Int, end: Int)

    /// 实际生效的节次区间，nil = 不筛选。`currentPeriod` 为今天的当前节次（别的日期、课后为 nil），
    /// 此时「现在」不生效
    func periods(currentPeriod: Int?) -> ClosedRange<Int>? {
        switch self {
        case .all: nil
        case .now: currentPeriod.map { $0...$0 }
        case .custom(let start, let end): min(start, end)...max(start, end)
        }
    }
}

/// 教室列表排序（默认教室号从小到大）
enum ClassroomSortOrder: CaseIterable, Hashable, Sendable {
    case roomNumber
    /// 从现在起能连续空闲多久：只对今天的上课时段有意义，其余时候退回教室号
    case freeLongest
    /// 全天空闲节数最多
    case mostFree
    /// 座位最多
    case mostSeats
}

/// 教室从参考节次起的状态
enum ClassroomAvailability: Equatable, Sendable {
    /// 参考节次空闲，连续空到第 `through` 节（= 末节即之后都空）
    case free(through: Int)
    /// 参考节次被占用，连续占到第 `through` 节（= 末节即之后都被占用）
    case busy(through: Int)
}

enum ClassroomListLogic {

    /// 每天 12 节（与 jasInfo 占用表、占用条一致）
    static let periodCount = 12

    /// 校区顺序：江安排第一（用户要求），其余按教务索引顺序
    static func orderedCampuses(_ campuses: [ClassroomCampus]) -> [ClassroomCampus] {
        let isJiangAn = { (campus: ClassroomCampus) in campus.campusName.contains("江安") }
        return campuses.filter(isJiangAn) + campuses.filter { !isJiangAn($0) }
    }

    /// 「能空多久」的参考节次：今天上课时段内取当前节次（课间取下一节，同 `currentPeriod`），
    /// 第一节之前按第 1 节算，最后一节结束后为 nil
    static func referencePeriod(timeSlots: [TimeSlot], minuteOfDay: Int) -> Int? {
        if let current = ClassroomTimeMath.currentPeriod(timeSlots: timeSlots, minuteOfDay: minuteOfDay) {
            return current
        }
        guard let first = timeSlots.first, minuteOfDay < first.startMinuteOfDay else { return nil }
        return 1
    }

    static func availability(_ statusMap: [Int: ClassroomPeriodStatus], from period: Int) -> ClassroomAvailability {
        let isFree = { (statusMap[$0] ?? .free) == .free }
        let freeAtStart = isFree(period)
        var through = period
        while through < periodCount && isFree(through + 1) == freeAtStart {
            through += 1
        }
        return freeAtStart ? .free(through: through) : .busy(through: through)
    }

    /// 「能空多久」排不了（别的日期、今天课后）时退回教室号
    static func effectiveSort(_ sort: ClassroomSortOrder, referencePeriod: Int?) -> ClassroomSortOrder {
        sort == .freeLongest && referencePeriod == nil ? .roomNumber : sort
    }

    /// 筛选 + 排序。同序时按教室号
    static func rooms(
        in result: ClassroomQueryResult,
        freeDuring periods: ClosedRange<Int>?,
        sort: ClassroomSortOrder,
        referencePeriod: Int?
    ) -> [ClassroomInfo] {
        let statusMaps = result.statusMapsByRoom()
        let statusMap = { (room: ClassroomInfo) in statusMaps[room.classroomNumber] ?? [:] }

        var rooms = result.classrooms
        if let periods {
            rooms = rooms.filter { room in
                let map = statusMap(room)
                return periods.allSatisfy { (map[$0] ?? .free) == .free }
            }
        }

        // 每间教室的排序键先算好，比较时不再重复展开占用表（编号重复时取第一条，不崩）
        let keys: [String: (Int, Int)] = Dictionary(rooms.map { room in
            (room.classroomNumber, sortKey(room, statusMap: statusMap(room), sort: sort, referencePeriod: referencePeriod))
        }, uniquingKeysWith: { first, _ in first })
        return rooms.sorted { a, b in
            let keyA = keys[a.classroomNumber] ?? (0, 0)
            let keyB = keys[b.classroomNumber] ?? (0, 0)
            if keyA != keyB { return keyA < keyB }
            return roomNumberAscending(a, b)
        }
    }

    /// 教室号从小到大：按名称数字感知比较（B205 在 B1001 之前），名称相同再比编号
    static func roomNumberAscending(_ a: ClassroomInfo, _ b: ClassroomInfo) -> Bool {
        switch a.classroomName.localizedStandardCompare(b.classroomName) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: a.classroomNumber.localizedStandardCompare(b.classroomNumber) == .orderedAscending
        }
    }

    /// 升序比较的键（小的在前）；教室号排序全为 (0, 0)，交给同序比较
    private static func sortKey(
        _ room: ClassroomInfo,
        statusMap: [Int: ClassroomPeriodStatus],
        sort: ClassroomSortOrder,
        referencePeriod: Int?
    ) -> (Int, Int) {
        switch effectiveSort(sort, referencePeriod: referencePeriod) {
        case .roomNumber:
            return (0, 0)
        case .freeLongest:
            guard let referencePeriod else { return (0, 0) }
            switch availability(statusMap, from: referencePeriod) {
            // 现在空闲的在前，空得越久越前
            case .free(let through): return (0, -through)
            // 现在占用的按多久后空出来，之后一直被占用的垫底
            case .busy(let through): return through < periodCount ? (1, through) : (2, 0)
            }
        case .mostFree:
            let free = (1...periodCount).filter { (statusMap[$0] ?? .free) == .free }.count
            return (0, -free)
        case .mostSeats:
            return (0, -room.placeNum)
        }
    }
}

extension ClassroomQueryResult {
    /// 全部教室的 {教室编号: {节次: 状态}}（一次分组，供排序/筛选批量使用）
    func statusMapsByRoom() -> [String: [Int: ClassroomPeriodStatus]] {
        Dictionary(grouping: classroomTime, by: \.classroomNumber)
            .mapValues(classroomPeriodStatusMap)
    }
}
