import SwiftUI

/// 方案修读情况页（对应 plan_completion_page.dart）：一页看全——总进度 → 未完成 / 已完成模块
/// （每行直接给出学分进度与缺口）→ 点模块就地展开课程（跳过冗余中间层，见 `PlanOutline`）；
/// 导航栏搜索直接查课，「全部展开」一次看全部课程；多方案经导航标题菜单切换。
/// 2026-10-17 用户反馈旧版逐级 push（模块 → 「必修」→ 课程，看完再一层层返回）「要点好多下
/// 才能看到」后重做。进页面先显示本地快照（`PageSnapshotCache`），超过半小时才后台刷新
/// （教务对这个接口限流，不能每次进页面都查）
struct PlanCompletionPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var plans: [PlanCompletionPlan] = []
    @State private var outline: PlanOutline?
    @State private var currentPlanIndex = 0
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var needsLogin = false
    @State private var errorMessage: String?
    @State private var isRateLimited = false
    @State private var searchText = ""
    @State private var expanded: Set<String> = []
    /// 当前数据的拉取时刻与所属账号（来自本地快照或本次加载）
    @State private var fetchedAt: Date?
    @State private var dataOwner: String?
    @State private var didRestoreSnapshot = false
    /// 进页面后没能刷新（会话不可用）：列表末尾注明显示的是上次的数据
    @State private var isOutdated = false

    /// 快照超过这段时间，进页面时后台刷新一次（下拉刷新不受限）
    private static let refreshInterval: TimeInterval = 30 * 60
    /// 展开的课程行左缩进 = 模块行图标列宽：课程图标与模块名对齐
    @ScaledMetric(relativeTo: .title3) private var courseIndent = PlanModuleRow.iconColumnWidth

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        let hits = isSearching ? outline?.search(searchText) ?? [] : []
        List {
            if let outline, !outline.modules.isEmpty {
                if let errorMessage, hasLoaded {
                    noticeSection(errorMessage)
                }
                if isSearching {
                    searchSection(hits)
                } else {
                    overviewSections(outline)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay(hits: hits) }
        .listRefreshable {
            await load(force: true)
        }
        .navigationTitle("计划完成度")
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PlanSwitcherMenu(plans: plans, selection: $currentPlanIndex))
        // 「全部展开」常驻、没有可展开模块时置灰：数据恰在推入转场中途到达时，导航栏中途插入按钮
        // 会把返回键从页面上拉开再弹回（搜索中隐藏是用户操作触发，不受影响）
        .toolbar {
            if !isSearching {
                ToolbarItem(placement: .topBarTrailing) {
                    expandAllButton(outline)
                }
            }
        }
        .searchable(text: $searchText, prompt: "搜索课程")
        .onChange(of: currentPlanIndex) {
            rebuildOutline()
            expanded = []
        }
        // 首帧前同步读本地快照：推入时就有内容，不先闪一次加载态
        .onAppear(perform: restoreSnapshot)
        .task {
            if !hasLoaded {
                await load(force: false)
            } else if isSnapshotStale {
                await load(force: true)
            }
        }
        .onScuSignIn {
            if needsLogin || isOutdated { await load(force: true) }
        }
    }

    private var isSnapshotStale: Bool {
        guard let fetchedAt else { return true }
        return Date().timeIntervalSince(fetchedAt) > Self.refreshInterval
    }

    private func restoreSnapshot() {
        guard !didRestoreSnapshot else { return }
        didRestoreSnapshot = true
        guard !hasLoaded, let snapshot = environment.pageSnapshots.read(
            .planCompletion, as: [PlanCompletionPlan].self, viewer: environment.authBus.username) else { return }
        plans = snapshot.value
        currentPlanIndex = 0
        rebuildOutline()
        fetchedAt = snapshot.fetchedAt
        dataOwner = snapshot.owner
        hasLoaded = true
    }

    // MARK: 分区

    @ViewBuilder
    private func overviewSections(_ outline: PlanOutline) -> some View {
        Section {
            PlanSummaryRow(stats: outline.stats)
        }
        let pending = outline.pending
        if !pending.isEmpty {
            Section {
                ForEach(pending) { module in
                    moduleRow(module)
                }
            } header: {
                Text("未完成 · \(pending.count)")
            }
        }
        let completed = outline.completed
        if !completed.isEmpty {
            Section {
                ForEach(completed) { module in
                    moduleRow(module)
                }
            } header: {
                Text("已完成 · \(completed.count)")
            }
        }
        SnapshotTimeSection(fetchedAt: fetchedAt, isOutdated: isOutdated)
    }

    /// 有课程的模块点按整行就地展开；没有课程的（美育等认定类）只展示进度。
    /// 不用系统 DisclosureGroup：它只给可展开行加箭头，与不可展开行的学分、进度条右端对不齐
    @ViewBuilder
    private func moduleRow(_ module: PlanOutline.Module) -> some View {
        if module.groups.isEmpty {
            PlanModuleRow(module: module, disclosure: nil)
        } else {
            let isExpanded = expanded.contains(module.id)
            Button {
                withAnimation {
                    if isExpanded {
                        expanded.remove(module.id)
                    } else {
                        expanded.insert(module.id)
                    }
                }
            } label: {
                PlanModuleRow(module: module, disclosure: isExpanded)
            }
            if isExpanded {
                ForEach(module.groups) { group in
                    if let header = group.header {
                        PlanSubgroupRow(node: header)
                            .padding(.leading, courseIndent)
                    }
                    ForEach(group.courses, id: \.id) { course in
                        PlanCourseRow(node: course)
                            .padding(.leading, courseIndent)
                    }
                }
            }
        }
    }

    private func searchSection(_ hits: [PlanOutline.SearchHit]) -> some View {
        Section {
            ForEach(hits) { hit in
                PlanCourseRow(node: hit.course, moduleName: hit.module.node.displayName)
            }
        } header: {
            Text("\(hits.count) 门课程")
        }
    }

    /// 有缓存时刷新失败的提示（限流为橙色警告，其余为红色错误）
    private func noticeSection(_ message: String) -> some View {
        Section {
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.footnote)
            .foregroundStyle(isRateLimited ? .orange : .red)
        }
    }

    /// 未登录 / 加载中 / 失败 / 空态 / 搜索无结果：覆盖在列表之上（此时列表无行，覆盖层自带底色）
    @ViewBuilder
    private func stateOverlay(hits: [PlanOutline.SearchHit]) -> some View {
        if needsLogin {
            ScuLoginRequiredView()
        } else if !hasLoaded {
            if let errorMessage, !isLoading {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                } actions: {
                    Button("重试") { Task { await load(force: true) } }
                        .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            } else {
                ProgressView("加载中…")
                    .stateOverlayBackground()
            }
        } else if outline?.modules.isEmpty ?? true {
            ContentUnavailableView("暂无方案修读数据", systemImage: "doc.text.magnifyingglass")
                .stateOverlayBackground()
        } else if isSearching && hits.isEmpty {
            ContentUnavailableView.search(text: searchText)
                .stateOverlayBackground()
        }
    }

    // MARK: 展开

    private func expandableIds(_ outline: PlanOutline) -> Set<String> {
        Set(outline.modules.filter { !$0.groups.isEmpty }.map(\.id))
    }

    private func expandAllButton(_ outline: PlanOutline?) -> some View {
        let ids = outline.map(expandableIds) ?? []
        let allExpanded = !ids.isEmpty && ids.isSubset(of: expanded)
        return Button {
            withAnimation {
                expanded = allExpanded ? [] : ids
            }
        } label: {
            if allExpanded {
                Label("全部收起", systemImage: "rectangle.compress.vertical")
            } else {
                Label("全部展开", systemImage: "rectangle.expand.vertical")
            }
        }
        .disabled(ids.isEmpty)
    }

    // MARK: 数据

    private var currentPlan: PlanCompletionPlan? {
        guard !plans.isEmpty else { return nil }
        return plans.indices.contains(currentPlanIndex) ? plans[currentPlanIndex] : plans[0]
    }

    /// 导航副标题：当前方案名（无数据时留空）
    private var subtitle: String {
        guard let currentPlan else { return "" }
        return currentPlan.name.isEmpty ? String(localized: "培养方案") : currentPlan.name
    }

    private func rebuildOutline() {
        outline = currentPlan.map { PlanOutline(nodes: $0.nodes) }
    }

    private func load(force: Bool) async {
        guard await environment.scuSessionReady() else {
            // 有上次的数据就继续显示（离线、自动登录没成功）；没有才写「未登录」
            needsLogin = !hasLoaded
            isOutdated = hasLoaded
            return
        }
        needsLogin = false
        if !force && hasLoaded { return }
        let owner = await environment.scuAuth.principal
        if hasLoaded, owner != dataOwner {
            // 登录的是另一个账号：不显示上一个账号的修读数据
            plans = []
            outline = nil
            expanded = []
            fetchedAt = nil
            errorMessage = nil
            hasLoaded = false
        }
        isLoading = true
        defer { isLoading = false }
        do {
            plans = try await api.fetchPlanCompletion()
            // 后台刷新不打断正在看的方案；方案数变少才回到第一个
            if currentPlanIndex >= plans.count { currentPlanIndex = 0 }
            rebuildOutline()
            hasLoaded = true
            errorMessage = nil
            isRateLimited = false
            fetchedAt = Date()
            dataOwner = owner
            isOutdated = false
            environment.pageSnapshots.write(plans, for: .planCompletion, owner: owner)
        } catch let error as SCUError where error.isUnauthenticated {
            // 统一认证仍可用（子系统 SSO 被拒等）时显示错误、可重试，不写「未登录」
            if await environment.isSignedOut(after: error) {
                needsLogin = !hasLoaded
                isOutdated = hasLoaded
            } else {
                errorMessage = error.localizedDescription
            }
        } catch let error as SCUError where error == .rateLimited {
            // 有缓存时保留旧数据，只提示
            errorMessage = String(localized: "请勿频繁刷新，请稍后再试")
            isRateLimited = true
        } catch {
            if hasLoaded {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "刷新失败，展示的是缓存数据")
            } else {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            isRateLimited = false
        }
    }
}

/// 多方案（主修+辅修等）时在导航标题上挂切换菜单；单方案不显示菜单箭头
private struct PlanSwitcherMenu: ViewModifier {
    let plans: [PlanCompletionPlan]
    @Binding var selection: Int

    func body(content: Content) -> some View {
        // 条件放在工具栏内容里（ToolbarTitleMenu）：在 content 与 content.toolbarTitleMenu 之间切分支，
        // 方案数据到达时整页视图会被销毁重建；空的 toolbarTitleMenu 又照样显示箭头
        content.toolbar {
            if plans.count > 1 {
                ToolbarTitleMenu {
                    Picker("培养方案", selection: $selection) {
                        ForEach(Array(plans.enumerated()), id: \.element.uid) { index, plan in
                            (plan.name.isEmpty ? Text("方案 \(index + 1)") : Text(verbatim: plan.name))
                                .tag(index)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 行

/// 总进度：计入学分 / 各模块最低学分合计 + 进度条 + 还差 / 完成模块 / 通过课程三个数字
private struct PlanSummaryRow: View {
    let stats: PlanCompletionSummaryStats

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: PlanCompletionNode.formatCredits(stats.countedEarned))
                        .font(.largeTitle.weight(.bold))
                        .monospacedDigit()
                    Text("/ \(PlanCompletionNode.formatCredits(stats.totalRequired)) 学分")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(stats.progress, format: .percent.precision(.fractionLength(0)))
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: stats.progress)
                .tint(Color.accentColor)
            HStack(spacing: 8) {
                statCell("还差学分", PlanCompletionNode.formatCredits(stats.remaining))
                statCell("完成模块", "\(stats.completedCount)/\(stats.moduleCount)")
                statCell("通过课程", "\(stats.passedCourseCount)")
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
    }

    private func statCell(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value)
                .font(.title3.bold())
                .monospacedDigit()
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 模块行：状态图标 + 名称 + 学分 + 进度条 + 缺口与课程概况（不用展开就能看到这一模块的情况）。
/// 可展开行在 Button 里：文字一律显式 `Color.primary/secondary`（`.secondary` 会解析成主题色）
private struct PlanModuleRow: View {
    /// 图标列宽（含与名称的间距），展开的课程行按它缩进
    static let iconColumnWidth: CGFloat = 36

    let module: PlanOutline.Module
    /// nil = 不可展开（仍占住箭头列，学分与进度条右端与可展开行对齐）
    let disclosure: Bool?

    @ScaledMetric(relativeTo: .title3) private var iconColumn = Self.iconColumnWidth

    private var node: PlanCompletionNode { module.node }

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Image(systemName: node.completed ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.title3)
                    .foregroundStyle(node.completed ? Color.green : Color.secondary)
                    .frame(width: iconColumn, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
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
                    statusLine
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
            chevron
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityState)
    }

    private var title: some View {
        Text(verbatim: node.displayName)
            .font(.body.weight(.medium))
            .foregroundStyle(Color.primary)
    }

    private var credits: some View {
        Text("\(PlanCompletionNode.formatCredits(node.earnedValue)) / \(PlanCompletionNode.formatCredits(node.requiredValue)) 学分")
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(Color.secondary)
    }

    /// 与导航行同款的小箭头，展开时转向下；不可展开时隐藏但占位
    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(.tertiaryLabel))
            .rotationEffect(.degrees(disclosure == true ? 90 : 0))
            .opacity(disclosure == nil ? 0 : 1)
            .accessibilityHidden(true)
    }

    private var accessibilityState: Text {
        switch disclosure {
        case true?: Text("已展开")
        case false?: Text("已收起")
        case nil: Text(verbatim: "")
        }
    }

    /// 还差 12.5 学分 · 已过 7 门 · 未及格 1 门
    private var statusLine: some View {
        HStack(spacing: 6) {
            if node.completed {
                Text("已完成")
                    .foregroundStyle(Color.green)
            } else if let remaining = node.remainingCredits {
                Text("还差 \(PlanCompletionNode.formatCredits(remaining)) 学分")
            } else {
                // 学分已够但仍未完成（如门数等其他要求未满足）
                Text("未完成")
            }
            if module.passedCount > 0 {
                separator
                Text("已过 \(module.passedCount) 门")
            } else if !module.courses.isEmpty {
                separator
                Text("共 \(module.courses.count) 门")
            }
            if module.failedCount > 0 {
                separator
                Text("未及格 \(module.failedCount) 门")
                    .foregroundStyle(Color.red)
            }
        }
        .font(.caption)
        .foregroundStyle(Color.secondary)
    }

    private var separator: some View {
        Text(verbatim: "·")
    }
}

/// 模块展开后的子组小标题（同一模块下确有多个子组时才出现）
private struct PlanSubgroupRow: View {
    let node: PlanCompletionNode

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: node.displayName)
                .font(.subheadline.weight(.semibold))
            if node.completed {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
            }
            Spacer(minLength: 8)
            Text("\(PlanCompletionNode.formatCredits(node.earnedValue)) / \(PlanCompletionNode.formatCredits(node.requiredValue)) 学分")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// 课程行：状态图标 + 课名 + 学分/学期/课程号（搜索结果前置所属模块）+ 成绩
private struct PlanCourseRow: View {
    let node: PlanCompletionNode
    var moduleName: String?

    var body: some View {
        HStack(spacing: 12) {
            statusIcon
                .font(.body)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: node.courseName.isEmpty ? node.displayName : node.courseName)
                    .font(.subheadline)
                if !metaLine(includingCode: true).isEmpty {
                    // 课程号放不下时省掉（仍可按课程号搜索），不截断学期
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: metaLine(includingCode: true))
                        Text(verbatim: metaLine(includingCode: false))
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        } else if node.isFailed {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        } else {
            Image(systemName: "circle.dashed")
                .foregroundStyle(.secondary)
        }
    }

    /// 学科基础课 · 3学分 · 2026-2027学年秋 · 314092030（学期是培养方案的计划学期）
    private func metaLine(includingCode: Bool) -> String {
        var parts: [String] = []
        if let moduleName, !moduleName.isEmpty { parts.append(moduleName) }
        if !node.courseCredits.isEmpty { parts.append(String(localized: "\(node.courseCredits)学分")) }
        if !node.academicTerm.isEmpty { parts.append(node.academicTerm) }
        if includingCode && !node.courseCode.isEmpty { parts.append(node.courseCode) }
        return parts.joined(separator: " · ")
    }
}
