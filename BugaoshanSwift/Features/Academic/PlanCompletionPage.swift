import SwiftUI

/// 方案修读情况页（对应 plan_completion_page.dart）：
/// 原生 insetGrouped 列表——摘要（圆环 Gauge）+ 根模块行，逐级 push 到模块详情
/// （大类/课程组/课程三级）；多方案经导航标题菜单切换（替代 Flutter 的左右滑动）。
struct PlanCompletionPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var plans: [PlanCompletionPlan] = []
    @State private var currentPlanIndex = 0
    @State private var isLoading = false
    @State private var isPullRefreshing = false
    @State private var hasLoaded = false
    @State private var needsLogin = false
    @State private var errorMessage: String?
    @State private var isRateLimited = false

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    var body: some View {
        Group {
            if needsLogin {
                ContentUnavailableView {
                    Label("未登录", systemImage: "person.badge.key")
                } description: {
                    Text("请先在「我的」页面完成统一身份认证登录")
                }
            } else if isLoading && !hasLoaded {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, !hasLoaded {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                } actions: {
                    Button("重试") { Task { await load(force: true) } }
                        .buttonStyle(.borderedProminent)
                }
            } else if plans.isEmpty {
                ContentUnavailableView("暂无方案修读数据", systemImage: "doc.text.magnifyingglass")
            } else {
                PlanOverviewList(
                    plan: currentPlan,
                    notice: errorMessage.map { PlanNotice(message: $0, isWarning: isRateLimited) }
                )
                // 切换方案时重建列表，滚动位置回顶部
                .id(currentPlan.uid)
                .refreshable {
                    isPullRefreshing = true
                    await load(force: true)
                    isPullRefreshing = false
                }
            }
        }
        .navigationTitle("计划完成度")
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PlanSwitcherMenu(plans: plans, selection: $currentPlanIndex))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await load(force: true) }
                } label: {
                    // 下拉刷新自带指示器，此处不再重复转圈
                    if isLoading && !isPullRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isLoading)
            }
        }
        .task {
            if !hasLoaded {
                await load(force: false)
            }
        }
    }

    private var currentPlan: PlanCompletionPlan {
        plans.indices.contains(currentPlanIndex) ? plans[currentPlanIndex] : plans[0]
    }

    /// 导航副标题：当前方案名（无数据时留空）
    private var subtitle: String {
        guard !plans.isEmpty else { return "" }
        return currentPlan.name.isEmpty ? String(localized: "培养方案") : currentPlan.name
    }

    private func load(force: Bool) async {
        var ready = environment.authBus.scuState == .ready
        if !ready {
            ready = await environment.scuAuth.isReady
        }
        guard ready else {
            needsLogin = true
            return
        }
        needsLogin = false
        if !force && hasLoaded { return }
        isLoading = true
        defer { isLoading = false }
        do {
            plans = try await api.fetchPlanCompletion()
            hasLoaded = true
            currentPlanIndex = 0
            errorMessage = nil
            isRateLimited = false
        } catch let error as SCUError where error.isUnauthenticated {
            needsLogin = true
        } catch let error as SCUError where error == .rateLimited {
            // 有缓存时保留旧数据，只提示
            errorMessage = String(localized: "请勿频繁刷新，请稍后再试")
            isRateLimited = true
        } catch {
            if hasLoaded {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "刷新失败，展示的是缓存数据")
                isRateLimited = false
            } else {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                isRateLimited = false
            }
        }
    }
}

/// 多方案（主修+辅修等）时在导航标题上挂切换菜单；单方案不显示菜单箭头
private struct PlanSwitcherMenu: ViewModifier {
    let plans: [PlanCompletionPlan]
    @Binding var selection: Int

    func body(content: Content) -> some View {
        if plans.count > 1 {
            content.toolbarTitleMenu {
                Picker("培养方案", selection: $selection) {
                    ForEach(Array(plans.enumerated()), id: \.element.uid) { index, plan in
                        (plan.name.isEmpty ? Text("方案 \(index + 1)") : Text(verbatim: plan.name))
                            .tag(index)
                    }
                }
            }
        } else {
            content
        }
    }
}

/// 有缓存时刷新失败的提示（限流为橙色警告，其余为红色错误）
private struct PlanNotice {
    let message: String
    let isWarning: Bool
}

// MARK: - 方案总览

/// 单份方案总览：提示 → 摘要 → 根模块列表
private struct PlanOverviewList: View {
    let plan: PlanCompletionPlan
    let notice: PlanNotice?

    var body: some View {
        let tree = PlanNodeTree(nodes: plan.nodes)
        let roots = tree.children(of: "-1")
        List {
            if let notice {
                Section {
                    Label {
                        Text(verbatim: notice.message)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.footnote)
                    .foregroundStyle(notice.isWarning ? .orange : .red)
                }
            }

            if roots.isEmpty {
                ContentUnavailableView("暂无方案修读数据", systemImage: "doc.text.magnifyingglass")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    PlanSummaryRow(stats: PlanCompletionSummaryStats.compute(plan.nodes))
                }
                Section("修读模块") {
                    ForEach(roots, id: \.id) { node in
                        PlanModuleNavigationRow(tree: tree, node: node)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// 摘要行：左侧已完成模块圆环，右侧已获学分大字
private struct PlanSummaryRow: View {
    let stats: PlanCompletionSummaryStats

    var body: some View {
        HStack(spacing: 16) {
            Gauge(value: Double(stats.completedCount), in: 0...Double(max(stats.moduleCount, 1))) {
                Text("已完成模块")
            } currentValueLabel: {
                Text(verbatim: "\(stats.completedCount)/\(stats.moduleCount)")
                    .monospacedDigit()
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("已获学分")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: String(format: "%.1f", stats.totalEarned))
                    .font(.largeTitle.weight(.bold))
                    .monospacedDigit()
                Text("已完成 \(stats.completedCount)/\(stats.moduleCount) 个模块")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 模块详情

/// 模块详情页：概况（学分进度、课程门数）→ 子模块 → 课程
private struct PlanModuleDetailPage: View {
    let tree: PlanNodeTree
    let node: PlanCompletionNode

    var body: some View {
        let children = tree.children(of: node.id)
        let modules = children.filter { !$0.isCourse }
        let courses = children.filter(\.isCourse)
        List {
            Section {
                creditOverview
                if let counts = node.courseCounts {
                    LabeledContent("已及格课程") {
                        Text("\(counts.passed) 门")
                    }
                    LabeledContent("必修课未修读") {
                        Text("\(counts.uncompleted) 门")
                    }
                }
            }

            if !modules.isEmpty {
                Section("子模块") {
                    ForEach(modules, id: \.id) { child in
                        PlanModuleNavigationRow(tree: tree, node: child)
                    }
                }
            }

            if !courses.isEmpty {
                Section {
                    ForEach(courses, id: \.id) { course in
                        PlanCourseRow(node: course)
                    }
                } header: {
                    HStack {
                        Text("课程")
                        Spacer()
                        Text("已通过 \(courses.filter(\.isPassed).count)/\(courses.count)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(node.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 学分大字 + 状态 + 进度条
    private var creditOverview: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    creditFigure
                    Spacer(minLength: 8)
                    statusBadge
                }
                VStack(alignment: .leading, spacing: 4) {
                    creditFigure
                    statusBadge
                }
            }
            ProgressView(value: node.creditProgress)
                .tint(node.completed ? Color.green : Color.accentColor)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// 32 / 40 学分
    private var creditFigure: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: node.earnedCredits)
                .font(.largeTitle.weight(.bold))
                .monospacedDigit()
            Text("/ \(node.requiredCredits) 学分")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if node.completed {
            Label("已完成", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
        } else if let remaining = node.remainingCredits {
            Text("还差 \(remaining.formatted(.number.precision(.fractionLength(0...1)))) 学分")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            // 学分已够但仍未完成（如门数等其他要求未满足）
            Text("未完成")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 行

/// 模块行：有子节点 → push 详情；叶子模块（美育、创新创业教育等）→ 仅展示
private struct PlanModuleNavigationRow: View {
    let tree: PlanNodeTree
    let node: PlanCompletionNode

    var body: some View {
        if tree.children(of: node.id).isEmpty {
            PlanModuleRow(node: node)
        } else {
            NavigationLink {
                PlanModuleDetailPage(tree: tree, node: node)
            } label: {
                PlanModuleRow(node: node)
            }
        }
    }
}

/// 模块行内容：状态图标 + 名称 + 学分 + 进度条
private struct PlanModuleRow: View {
    let node: PlanCompletionNode

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: node.completed ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title3)
                .foregroundStyle(node.completed ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 6) {
                // 一行放不下（长名称/辅助功能字号）时名称与学分改上下排
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        title
                        Spacer(minLength: 8)
                        credits
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        credits
                    }
                }
                ProgressView(value: node.creditProgress)
                    .tint(node.completed ? Color.green : Color.accentColor)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(verbatim: node.displayName)
    }

    private var credits: some View {
        Text("\(node.earnedCredits) / \(node.requiredCredits) 学分")
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

/// 课程行：状态图标 + 课名 + 课程号/学分/学期 + 成绩
private struct PlanCourseRow: View {
    let node: PlanCompletionNode

    var body: some View {
        HStack(spacing: 12) {
            statusIcon
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: node.courseName.isEmpty ? node.displayName : node.courseName)
                if !metaLine.isEmpty {
                    Text(verbatim: metaLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let grade = node.gradeDisplay {
                Text(verbatim: grade)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(node.isPassed ? Color.primary : Color.red)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// 已通过 ✓ / 有成绩未通过 ✕ / 未修读 虚线圈
    @ViewBuilder
    private var statusIcon: some View {
        if node.isPassed {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if node.gradeDisplay != nil {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        } else {
            Image(systemName: "circle.dashed")
                .foregroundStyle(.secondary)
        }
    }

    /// 304112010 · 1学分 · 2023-2024学年秋
    private var metaLine: String {
        var parts: [String] = []
        if !node.courseCode.isEmpty { parts.append(node.courseCode) }
        if !node.courseCredits.isEmpty { parts.append(String(localized: "\(node.courseCredits)学分")) }
        if !node.academicTerm.isEmpty { parts.append(node.academicTerm) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 树索引与展示派生

/// pId → 子节点索引（保持服务端原序），避免每行重复全量过滤
private struct PlanNodeTree {
    private let childrenByParent: [String: [PlanCompletionNode]]

    init(nodes: [PlanCompletionNode]) {
        childrenByParent = Dictionary(grouping: nodes, by: \.pId)
    }

    func children(of id: String) -> [PlanCompletionNode] {
        childrenByParent[id] ?? []
    }
}

private extension PlanCompletionNode {
    /// 公共基础课(最低修读学分:25,…) → 公共基础课
    var displayName: String {
        guard let idx = name.firstIndex(of: "("), idx > name.startIndex else { return name }
        return String(name[..<idx]).trimmingCharacters(in: .whitespaces)
    }

    var creditProgress: Double {
        let earned = Double(earnedCredits) ?? 0
        let required = Double(requiredCredits) ?? 0
        guard required > 0 else { return 0 }
        return min(max(earned / required, 0), 1)
    }

    /// 距最低修读学分的差额；已够或无法解析时为 nil
    var remainingCredits: Double? {
        guard let earned = Double(earnedCredits), let required = Double(requiredCredits),
              required > earned else { return nil }
        return required - earned
    }

    /// 已及格课程门数:17,必修课未修读:3 → (17, 3)
    var courseCounts: (passed: Int, uncompleted: Int)? {
        guard name.contains("已修课程门数"),
              let m = RegexHelper.firstMatch(#"已及格课程门数:(\d+)"#, in: name) else { return nil }
        let passed = Int(m[1]) ?? 0
        let uncompleted = Int(RegexHelper.firstMatch(#"必修课未修读:(\d+)"#, in: name)?[1] ?? "") ?? 0
        return (passed, uncompleted)
    }

    var isPassed: Bool {
        RegexHelper.matches(#"fa-smile-o.*green"#, in: rawName)
    }

    /// (必修,96.0(20240107)) → 96.0
    var gradeDisplay: String? {
        guard !gradeInfo.isEmpty else { return nil }
        return RegexHelper.firstMatch(#",([\d.]+)\("#, in: gradeInfo)?[1]
    }
}
