import Foundation

// MARK: - 方案修读模型（对应 plan_completion.dart）

/// 一份培养方案的修读数据。
/// 多方案用户（主修+辅修等）index 页是选择页，树数据在 getPyfaIndex/<ID> 详情页；
/// 单方案用户 index 页直接返回。id 为空串表示数据直接来自 index 页。
struct PlanCompletionPlan: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var name: String
    var nodes: [PlanCompletionNode]

    /// 单方案（id 为空）与多方案详情共用 uid 命名空间时的稳定标识
    var uid: String { id.isEmpty ? "plan-index" : "plan-\(id)" }
}

struct PlanCompletionNode: Equatable, Codable, Sendable {
    var id: String
    var pId: String
    var flagId: String
    var flagType: String   // "001" 大类 / "002" 课程组 / "kch" 课程
    var name: String       // 纯文本（HTML 已剥）
    var rawName: String    // 原始 HTML
    var completed: Bool    // sfwc == "是"
    var earnedCredits: String   // yxxf
    var requiredCredits: String // zsxf
    // 课程节点（flagType == "kch"）专有
    var courseCode: String
    var courseName: String
    var courseCredits: String
    var academicTerm: String
    var gradeInfo: String

    var isCategory: Bool { flagType == "001" }
    var isSubCategory: Bool { flagType == "002" }
    var isCourse: Bool { flagType == "kch" }

    static func fromJson(_ json: [String: Any]) -> PlanCompletionNode {
        let rawName = SafeJSON.string(json["name"])
        let plainName = stripHtml(rawName)
        let flagType = SafeJSON.string(json["flagType"])

        var courseCode = ""
        var courseName = ""
        var courseCredits = ""
        var academicTerm = ""
        var gradeInfo = ""

        if flagType == "kch" {
            // 形如 [304112010]新生研讨课[1学分,2023-2024学年秋](必修,96.0(20240107))
            if let m = RegexHelper.firstMatch(#"\[([^\]]+)\](.*?)\[([^\]]+)\](.*)"#, in: plainName) {
                courseCode = m[1]
                courseName = m[2]
                let creditsTerm = m[3]
                gradeInfo = m[4].trimmingCharacters(in: .whitespacesAndNewlines)
                if let cm = RegexHelper.firstMatch(#"([\d.]+)学分"#, in: creditsTerm) {
                    courseCredits = cm[1]
                }
                if let tm = RegexHelper.firstMatch(#"学分,(.+)"#, in: creditsTerm) {
                    academicTerm = tm[1]
                }
            }
        }

        return PlanCompletionNode(
            id: SafeJSON.string(json["id"]),
            pId: SafeJSON.string(json["pId"]),
            flagId: SafeJSON.string(json["flagId"]),
            flagType: flagType,
            name: plainName,
            rawName: rawName,
            completed: SafeJSON.string(json["sfwc"]) == "是",
            earnedCredits: SafeJSON.string(json["yxxf"]),
            requiredCredits: SafeJSON.string(json["zsxf"]),
            courseCode: courseCode,
            courseName: courseName,
            courseCredits: courseCredits,
            academicTerm: academicTerm,
            gradeInfo: gradeInfo
        )
    }

    /// 剥 HTML 标签 + 常见实体 + 折叠空白
    static func stripHtml(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 展示派生

extension PlanCompletionNode {
    /// 公共基础课(最低修读学分:25,…) → 公共基础课
    var displayName: String {
        guard let idx = name.firstIndex(of: "("), idx > name.startIndex else { return name }
        return String(name[..<idx]).trimmingCharacters(in: .whitespaces)
    }

    var earnedValue: Double { Double(earnedCredits) ?? 0 }
    var requiredValue: Double { Double(requiredCredits) ?? 0 }

    var creditProgress: Double {
        guard requiredValue > 0 else { return 0 }
        return min(max(earnedValue / requiredValue, 0), 1)
    }

    /// 距最低修读学分的差额；已够或无法解析时为 nil
    var remainingCredits: Double? {
        guard let earned = Double(earnedCredits), let required = Double(requiredCredits),
              required > earned else { return nil }
        return required - earned
    }

    /// 课程已通过：教务用笑脸图标标记（fa-smile-o green）
    var isPassed: Bool {
        RegexHelper.matches(#"fa-smile-o.*green"#, in: rawName)
    }

    /// (必修,96.0(20240107)) → 96.0
    var gradeDisplay: String? {
        guard !gradeInfo.isEmpty else { return nil }
        return RegexHelper.firstMatch(#",([\d.]+)\("#, in: gradeInfo)?[1]
    }

    /// 有成绩但未通过
    var isFailed: Bool { !isPassed && gradeDisplay != nil }

    /// 学分展示：24.0 → 24，36.5 → 36.5
    static func formatCredits(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }
}

// MARK: - 大纲（页面一屏展开用）

/// 计划完成度页的大纲：根模块 → 展开后的课程分组。
///
/// 真实数据（2026-10 网安方案）的层级是：根级既有课程组 002（通用英语、美育等，直接挂课程），
/// 也有大类 001（学科基础课等），大类下通常只有一个与父级数字完全相同的「必修」/「选修」
/// 课程组再挂课程，另有「选修(最低修读学分:0)」这类无课程的空组。展开时跳过这种唯一的中间层、
/// 丢掉 0 学分空组，课程直接列在根模块下；确有多个子组时才以小标题分组。
struct PlanOutline: Sendable {
    struct Module: Identifiable, Sendable {
        let node: PlanCompletionNode
        /// 展开内容；空表示该模块下没有课程（美育、创新创业教育等认定类）
        let groups: [CourseGroup]
        let courses: [PlanCompletionNode]
        let passedCount: Int
        let failedCount: Int

        var id: String { node.id }

        init(node: PlanCompletionNode, groups: [CourseGroup]) {
            self.node = node
            self.groups = groups
            courses = groups.flatMap(\.courses)
            passedCount = courses.filter(\.isPassed).count
            failedCount = courses.filter(\.isFailed).count
        }
    }

    struct CourseGroup: Identifiable, Sendable {
        /// 子组标题节点；nil 表示直接挂在模块下的课程（不显示小标题）
        let header: PlanCompletionNode?
        let courses: [PlanCompletionNode]
        let id: String
    }

    struct SearchHit: Identifiable, Sendable {
        let module: Module
        let course: PlanCompletionNode
        var id: String { course.id }
    }

    let modules: [Module]
    let stats: PlanCompletionSummaryStats

    var pending: [Module] { modules.filter { !$0.node.completed } }
    var completed: [Module] { modules.filter(\.node.completed) }

    init(nodes: [PlanCompletionNode]) {
        let tree = Tree(nodes: nodes)
        modules = tree.children(of: "-1")
            .filter { !$0.isCourse && !tree.isEmptyModule($0) }
            .map { Module(node: $0, groups: tree.groups(of: $0)) }
        stats = .compute(nodes)
    }

    /// 按课名/课程号搜索全部模块下的课程（服务端原序）
    func search(_ query: String) -> [SearchHit] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return modules.flatMap { module in
            module.courses
                .filter {
                    $0.courseName.localizedCaseInsensitiveContains(query)
                        || $0.courseCode.contains(query)
                        || ($0.courseName.isEmpty && $0.name.localizedCaseInsensitiveContains(query))
                }
                .map { SearchHit(module: module, course: $0) }
        }
    }

    /// pId → 子节点索引（保持服务端原序）
    private struct Tree {
        let childrenByParent: [String: [PlanCompletionNode]]

        init(nodes: [PlanCompletionNode]) {
            childrenByParent = Dictionary(grouping: nodes, by: \.pId)
        }

        func children(of id: String) -> [PlanCompletionNode] {
            childrenByParent[id] ?? []
        }

        /// 不挂任何东西、最低学分为 0 的模块（如实践教育下的「选修(最低修读学分:0)」）
        func isEmptyModule(_ node: PlanCompletionNode) -> Bool {
            !node.isCourse && children(of: node.id).isEmpty && node.requiredValue == 0
        }

        func groups(of node: PlanCompletionNode) -> [CourseGroup] {
            let children = children(of: node.id).filter { !isEmptyModule($0) }
            let courses = children.filter(\.isCourse)
            let modules = children.filter { !$0.isCourse }
            // 唯一的中间层（如大类下仅有的「必修」组）：直接取它的内容
            if courses.isEmpty && modules.count == 1 {
                return groups(of: modules[0])
            }
            var result: [CourseGroup] = []
            if !courses.isEmpty {
                result.append(CourseGroup(header: nil, courses: courses, id: "\(node.id)#courses"))
            }
            for module in modules {
                result.append(CourseGroup(header: module, courses: descendantCourses(of: module), id: module.id))
            }
            return result
        }

        /// 子组内更深的层级不再分组，课程按服务端原序平铺
        func descendantCourses(of node: PlanCompletionNode) -> [PlanCompletionNode] {
            children(of: node.id).flatMap { $0.isCourse ? [$0] : descendantCourses(of: $0) }
        }
    }
}

// MARK: - 摘要统计

/// 摘要卡统计：只统计根级模块（pId == "-1" 的大类 001 与课程组 002，不含 0 学分空组），
/// 已获学分取各根级模块自身 yxxf 之和（与教务处方案层级一致）。
struct PlanCompletionSummaryStats: Equatable, Sendable {
    var totalEarned: Double
    /// 各根模块 min(已获, 最低) 之和：超出某模块最低要求的学分不抵其他模块的缺口
    var countedEarned: Double
    /// 各根模块最低修读学分之和
    var totalRequired: Double
    var completedCount: Int
    var moduleCount: Int
    var passedCourseCount: Int

    /// 各模块缺口之和（= totalRequired - countedEarned）
    var remaining: Double { max(totalRequired - countedEarned, 0) }

    var progress: Double {
        guard totalRequired > 0 else { return 0 }
        return min(countedEarned / totalRequired, 1)
    }

    static func compute(_ nodes: [PlanCompletionNode]) -> PlanCompletionSummaryStats {
        let hasChildren = Set(nodes.map(\.pId))
        let roots = nodes.filter {
            $0.pId == "-1" && ($0.isCategory || $0.isSubCategory)
                && !(!hasChildren.contains($0.id) && $0.requiredValue == 0)
        }
        return PlanCompletionSummaryStats(
            totalEarned: roots.reduce(0) { $0 + $1.earnedValue },
            countedEarned: roots.reduce(0) { $0 + min($1.earnedValue, $1.requiredValue) },
            totalRequired: roots.reduce(0) { $0 + $1.requiredValue },
            completedCount: roots.filter(\.completed).count,
            moduleCount: roots.count,
            passedCourseCount: nodes.filter { $0.isCourse && $0.isPassed }.count
        )
    }
}
