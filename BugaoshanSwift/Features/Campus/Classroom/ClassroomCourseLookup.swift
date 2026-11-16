import Foundation

// MARK: - 课程地点 → 教室查询里的那间教室，以及这节课前后的占用（纯逻辑，单测 ClassroomCourseLookupTests）

/// 课程地点在教室查询里的位置：校区 + 楼 + 教室名
struct ClassroomLookupTarget: Equatable, Sendable {
    let campus: ClassroomCampus
    let building: ClassroomBuilding
    /// 地点去掉楼名后剩下的教室名（「一教A座A411」→「A411」）
    let roomName: String
}

/// 这节课紧挨着的前一段 / 后一段节次
enum ClassroomNeighbor: Equatable, Sendable {
    /// 课前 / 课后已经没有节次（第 1 节就上课 / 上到最后一节）
    case none
    /// 第 from…through 节连续空闲
    case free(from: Int, through: Int)
    /// 第 from…through 节连续被占用；status 是紧挨着这节课的那一节的状态
    case busy(ClassroomPeriodStatus, from: Int, through: Int)
}

enum ClassroomCourseLookup {

    /// 课程详情给不给「查看教室占用」入口：地点为空不给；「未来游泳馆未来游泳馆」这种楼名与教室名相同的
    /// 是场馆、不是教室，也不给。不按「带不带编号」判断：一教A座的「水上报告厅」没有编号，也是教室
    static func isLookupCandidate(_ location: String) -> Bool {
        let place = normalized(location)
        guard !place.isEmpty else { return false }
        let half = place.count / 2
        return !(place.count % 2 == 0 && place.prefix(half) == place.suffix(half))
    }

    /// 在教室查询的索引里找课程所在的楼。教务导入的地点就是 jxlList 的楼名 + jasInfo 的教室名直接拼接
    ///（「一教A座」+「A411」、「实验室」+「二基楼A503」，2026-11-16 模拟器真实数据核对），
    /// 所以楼名取地点最长的前缀，剩下的就是教室名。校区先按课程的校区名找，空或在那里找不到时
    /// 再在所有校区里找（江安在前，同教室查询的校区顺序）
    static func target(
        location: String,
        campusName: String,
        campuses: [ClassroomCampus],
        buildings: [ClassroomBuilding]
    ) -> ClassroomLookupTarget? {
        let place = normalized(location)
        guard !place.isEmpty else { return nil }
        let ordered = ClassroomListLogic.orderedCampuses(campuses)
        let courseCampus = normalized(campusName)
        let sameCampus = courseCampus.isEmpty ? [] : ordered.filter { campus in
            let name = normalized(campus.campusName)
            return !name.isEmpty && (name.contains(courseCampus) || courseCampus.contains(name))
        }
        if !sameCampus.isEmpty, let found = longestPrefixBuilding(place, in: sameCampus, buildings: buildings) {
            return found
        }
        return longestPrefixBuilding(place, in: ordered, buildings: buildings)
    }

    /// 楼名是地点前缀（且后面还剩教室名）的楼里取最长的；一样长时排在前面的校区优先
    private static func longestPrefixBuilding(
        _ place: String,
        in campuses: [ClassroomCampus],
        buildings: [ClassroomBuilding]
    ) -> ClassroomLookupTarget? {
        var best: ClassroomLookupTarget?
        var bestLength = 0
        for campus in campuses {
            for building in buildings where building.campusNumber == campus.campusNumber {
                let name = normalized(building.teachingBuildingName)
                guard !name.isEmpty, name.count > bestLength, place.count > name.count,
                      place.hasPrefix(name) else { continue }
                best = ClassroomLookupTarget(
                    campus: campus,
                    building: building,
                    roomName: String(place.dropFirst(name.count))
                )
                bestLength = name.count
            }
        }
        return best
    }

    /// 在这栋楼某天的查询结果里找教室：教室名与地点去掉楼名后剩下的相同；
    /// 兜底再按整个地点比（以防有的楼教室名本身就带着楼名）
    static func room(
        for target: ClassroomLookupTarget,
        location: String,
        in result: ClassroomQueryResult
    ) -> ClassroomInfo? {
        let roomName = normalized(target.roomName)
        let place = normalized(location)
        return result.classrooms.first { normalized($0.classroomName) == roomName }
            ?? result.classrooms.first { normalized($0.classroomName) == place }
    }

    /// 这节课（第 sections 节）前后紧挨着的那一段：空闲 / 被占用连着几节
    static func neighbors(
        of sections: ClosedRange<Int>,
        statusMap: [Int: ClassroomPeriodStatus],
        periodCount: Int = ClassroomListLogic.periodCount
    ) -> (before: ClassroomNeighbor, after: ClassroomNeighbor) {
        let periods = 1...max(periodCount, 1)
        let isFree = { (statusMap[$0] ?? .free) == .free }
        func run(from start: Int, step: Int) -> ClassroomNeighbor {
            guard periods.contains(start) else { return .none }
            let free = isFree(start)
            var end = start
            while periods.contains(end + step), isFree(end + step) == free {
                end += step
            }
            let range = min(start, end)...max(start, end)
            return free
                ? .free(from: range.lowerBound, through: range.upperBound)
                : .busy(statusMap[start] ?? .free, from: range.lowerBound, through: range.upperBound)
        }
        return (run(from: sections.lowerBound - 1, step: -1), run(from: sections.upperBound + 1, step: 1))
    }

    /// 比较用：去掉空白（手动录入的地点可能带空格），全角字母数字转半角，字母统一大写
    static func normalized(_ text: String) -> String {
        let halfWidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        return halfWidth.filter { !$0.isWhitespace }.uppercased()
    }
}
