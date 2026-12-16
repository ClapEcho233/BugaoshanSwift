import Foundation

/// 课程列表的查询条件（搜课页的高级搜索）。
/// 交给教务筛的（courseList 表单，2026-12-16 只读实测）：课程号 / 课名 kch/kcm、上课教师 skjs（包含匹配）、
/// 开课院系 kkxsh、课程类别 kclbdm、上课时间 xq + jc（星期与节次**两个都给才生效**，只给星期教务照样回全校）。
/// 其余在回包里本地筛：校区、选课方式、考试类型、学分、只看有余量、不与已选课程冲突、只按星期不限节次
struct CourseQuery: Equatable, Sendable {
    /// 课程号或课程名（含数字的纯数字字母按课程号查，否则按课名包含匹配）
    var keyword = ""
    var teacher = ""
    /// 开课院系代码 kkxsh（选项来自自由选课页的下拉框）
    var department = ""
    /// 课程类别代码 kclbdm
    var category = ""
    /// 星期 1–7（周一 = 1）；0 = 不限
    var weekday = 0
    /// 节次 1–12；0 = 不限。只在选了星期时生效
    var section = 0
    /// 本地筛：开课校区名（望江 / 江安 / 华西）；空 = 不限
    var campus = ""
    /// 本地筛：选课方式代码 xkmsdm（01 直选式 / 02 志愿式）；空 = 不限
    var mode = ""
    /// 本地筛：考试类型名 kslxmc（考试 / 考查）；空 = 不限
    var examType = ""
    /// 本地筛：学分（等于）；nil = 不限
    var credits: Double?
    /// 本地筛：只看有余量（志愿式超额的课预选阶段照样能选，开着这项会被筛掉）
    var onlyWithSeats = false
    /// 本地筛：不与已选课程撞时间（见 `CourseConflict`）
    var noConflict = false

    static let campuses = ["望江", "江安", "华西"]
    static let sections = Array(1...12)
    /// 选课方式：代码 → 教务的叫法（xkmssm）
    static let modes = [("01", "直选式"), ("02", "志愿式")]
    static let examTypes = ["考试", "考查"]

    var trimmedKeyword: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedTeacher: String { teacher.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 星期 + 节次一起交给教务
    var timeSlot: (weekday: Int, section: Int)? {
        weekday > 0 && section > 0 ? (weekday, section) : nil
    }

    /// 有交给教务的条件才查（一个条件都没有会拉回全校 9000 多行、8 MB）
    var hasServerCondition: Bool {
        !trimmedKeyword.isEmpty || !trimmedTeacher.isEmpty || !department.isEmpty || !category.isEmpty || timeSlot != nil
    }

    /// 交给教务的部分相同（关键字、教师、院系、类别、星期 + 节次）：相同就不用重查，只在结果里重新筛
    func sameServerQuery(as other: CourseQuery) -> Bool {
        trimmedKeyword == other.trimmedKeyword && trimmedTeacher == other.trimmedTeacher
            && department == other.department && category == other.category
            && timeSlot?.weekday == other.timeSlot?.weekday && timeSlot?.section == other.timeSlot?.section
    }

    /// 关键字以外的条件个数（搜索页的高级搜索按钮据此显示为已启用）
    var filterCount: Int {
        [!trimmedTeacher.isEmpty, !department.isEmpty, !category.isEmpty, weekday > 0, !campus.isEmpty,
         !mode.isEmpty, !examType.isEmpty, credits != nil, onlyWithSeats, noConflict]
            .filter { $0 }.count
    }

    /// 本地筛。`conflicting`：这个课堂是否与已选课程撞时间（由页面按已选课程算好传进来）
    func matches(_ offered: OfferedClass, conflicting: Bool = false) -> Bool {
        if onlyWithSeats && !offered.hasSeat { return false }
        if noConflict && conflicting { return false }
        if !mode.isEmpty && offered.modeCode != mode { return false }
        if !examType.isEmpty && offered.examType != examType { return false }
        if let credits, abs(offered.credits - credits) > 0.01 { return false }
        if !campus.isEmpty {
            let campuses = [offered.campus] + offered.sessions.map(\.campus)
            if !campuses.contains(where: { $0.contains(campus) }) { return false }
        }
        if weekday > 0 && section == 0 && !offered.sessions.contains(where: { $0.weekday == weekday }) {
            return false
        }
        return true
    }

    /// 学分的可选值：查到的课堂里出现过的学分，从小到大；当前选着的值即使不在里面也保留
    static func creditOptions(in classes: [OfferedClass], keeping current: Double?) -> [Double] {
        var values = Set(classes.map(\.credits))
        if let current { values.insert(current) }
        return values.sorted()
    }
}

/// 查询条件的下拉选项（自由选课页 freeCourse/index?fajhh=… 里的 kkxsh / kclbdm 下拉框）
struct CourseQueryOptions: Equatable, Sendable {
    struct Option: Identifiable, Hashable, Sendable {
        var code: String
        var name: String
        var id: String { code }
    }

    var departments: [Option]
    var categories: [Option]
}

/// 撞时间：搜到的课堂与已选课程比对星期、节次与周次
enum CourseConflict {
    /// 与这个课堂撞时间的已选课程。同一门课的其他班不算（换班会先退掉原来的）；没排时间的课不算
    static func conflicts(_ offered: OfferedClass, with selected: [SelectedCourse]) -> [SelectedCourse] {
        selected.filter { course in
            course.courseId != offered.courseId
                && course.sessions.contains { mine in offered.sessions.contains { $0.overlaps(mine) } }
        }
    }
}

/// 搜课结果的排序
enum CourseResultSort: String, CaseIterable, Identifiable, Sendable {
    /// 教务返回的顺序
    case standard
    /// 余量从多到少（课程按其中余量最多的班排）
    case seats
    /// 上课时间从早到晚（周一第 1 节最前，没排时间的最后）
    case time
    /// 学分从高到低
    case credits

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .standard: "默认顺序"
        case .seats: "余量从多到少"
        case .time: "上课时间"
        case .credits: "学分从高到低"
        }
    }
}

/// 搜课结果的一组：同一门课的课堂
struct CourseResultGroup: Equatable, Sendable {
    var courseId: String
    var classes: [OfferedClass]

    /// 按课程号分组（组和组内课堂先保持回包顺序），再按排序方式排组与组内课堂；并列时保持原顺序
    static func make(_ classes: [OfferedClass], sort: CourseResultSort) -> [CourseResultGroup] {
        var order: [String] = []
        var map: [String: [OfferedClass]] = [:]
        for offered in classes {
            if map[offered.courseId] == nil { order.append(offered.courseId) }
            map[offered.courseId, default: []].append(offered)
        }
        let groups = order.map { CourseResultGroup(courseId: $0, classes: map[$0] ?? []) }
        switch sort {
        case .standard:
            return groups
        case .seats:
            return stableSorted(groups.map { group in
                CourseResultGroup(courseId: group.courseId,
                                  classes: stableSorted(group.classes) { $0.remaining > $1.remaining })
            }) { ($0.classes.first?.remaining ?? 0) > ($1.classes.first?.remaining ?? 0) }
        case .time:
            return stableSorted(groups.map { group in
                CourseResultGroup(courseId: group.courseId,
                                  classes: stableSorted(group.classes) { timeKey($0) < timeKey($1) })
            }) { timeKey($0.classes.first) < timeKey($1.classes.first) }
        case .credits:
            return stableSorted(groups) { ($0.classes.first?.credits ?? 0) > ($1.classes.first?.credits ?? 0) }
        }
    }

    /// 最早一次课的（星期, 节次）编成一个数；没排时间的排最后
    private static func timeKey(_ offered: OfferedClass?) -> Int {
        guard let first = offered?.sessions.map({ $0.weekday * 100 + $0.startSection }).min() else { return .max }
        return first
    }

    /// 稳定排序：并列的保持原来的先后
    private static func stableSorted<T>(_ items: [T], by areInIncreasingOrder: (T, T) -> Bool) -> [T] {
        items.enumerated()
            .sorted { lhs, rhs in
                if areInIncreasingOrder(lhs.element, rhs.element) { return true }
                if areInIncreasingOrder(rhs.element, lhs.element) { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
