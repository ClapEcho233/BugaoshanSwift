import SwiftUI

/// 成绩页（对应 grades_page.dart）：及格成绩（按学期分组）+ 方案成绩（统计 + 明细）。
/// 进页面先显示本地快照（`PageSnapshotCache`），再后台刷新；刷新失败、离线时保留上次的数据
struct GradesPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var tab = 0
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var needsLogin = false
    @State private var passingGroups: [PassingScoreGroup] = []
    @State private var summaries: [SchemeScoreSummary] = []
    @State private var searchText = ""
    @State private var selectedPlanIndex = 0
    /// 当前数据的拉取时刻与所属账号（来自本地快照或本次加载）
    @State private var fetchedAt: Date?
    @State private var dataOwner: String?
    @State private var didRestoreSnapshot = false
    /// 进页面后没能刷新（会话不可用）：列表末尾注明显示的是上次的数据
    @State private var isOutdated = false

    /// 本地快照：两组成绩解析后的模型
    private struct Snapshot: Codable, Sendable {
        var passingGroups: [PassingScoreGroup]
        var summaries: [SchemeScoreSummary]
    }

    /// 快照在这段时间内算新的：来回进出页面不重复请求（下拉刷新不受限）
    private static let freshInterval: TimeInterval = 60

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    private var hasData: Bool { !passingGroups.isEmpty || !summaries.isEmpty }

    private var defaultSummary: SchemeScoreSummary? {
        SchemeScoreSummary.defaultScheme(summaries)
    }

    var body: some View {
        // 两个视图共用同一个 List（按 tab 切换分组）：内容切换不替换滚动视图，
        // 分段控件与导航栏不会被重建，切换动画完整播放
        List {
            // 刷新中、刷新失败都保留旧数据（下拉刷新自带指示器）；只在没有数据时显示错误页
            if !needsLogin && (errorMessage == nil || hasData) {
                if tab == 0 {
                    passingSections
                } else {
                    schemeSections
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay }
        .listRefreshable {
            await load()
        }
        // 分段控件属于顶栏（原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            Picker("成绩类型", selection: $tab) {
                Text("及格成绩").tag(0)
                Text("方案成绩").tag(1)
            }
            .pickerStyle(.segmented)
            .selectionFeedback(trigger: tab)
            .labelsHidden()
        }
        .navigationTitle("成绩")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索课程")
        // 首帧前同步读本地快照：推入时就有内容，不先闪一次加载态
        .onAppear(perform: restoreSnapshot)
        .task {
            if !hasData || isSnapshotStale {
                await load()
            }
        }
        .onScuSignIn {
            if needsLogin || isOutdated { await load() }
        }
    }

    private var isSnapshotStale: Bool {
        guard let fetchedAt else { return true }
        return Date().timeIntervalSince(fetchedAt) > Self.freshInterval
    }

    private func restoreSnapshot() {
        guard !didRestoreSnapshot else { return }
        didRestoreSnapshot = true
        guard !hasData, let snapshot = environment.pageSnapshots.read(
            .grades, as: Snapshot.self, viewer: environment.authBus.username) else { return }
        passingGroups = snapshot.value.passingGroups
        summaries = snapshot.value.summaries
        fetchedAt = snapshot.fetchedAt
        dataOwner = snapshot.owner
        hasLoaded = true
    }

    /// 加载 / 未登录 / 失败 / 空态：覆盖在列表之上（此时列表无行、不画分组底色，覆盖层自带底色）
    @ViewBuilder
    private var stateOverlay: some View {
        if needsLogin {
            ScuLoginRequiredView("请先登录统一身份认证后查看成绩")
        } else if let errorMessage, !hasData {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") {
                    Task { await load() }
                }
                .buttonStyle(.borderedProminent)
            }
            .stateOverlayBackground()
        } else if !hasLoaded || (isLoading && !hasData) {
            ProgressView("加载中…")
                .stateOverlayBackground()
        } else if tab == 0 && filteredPassingGroups.isEmpty {
            Group {
                if searchText.isEmpty {
                    ContentUnavailableView("暂无成绩", systemImage: "chart.bar")
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .stateOverlayBackground()
        } else if tab == 1 && defaultSummary == nil {
            ContentUnavailableView("暂无方案成绩", systemImage: "chart.bar.xaxis")
                .stateOverlayBackground()
        }
    }

    private var filteredPassingGroups: [PassingScoreGroup] {
        guard !searchText.isEmpty else { return passingGroups }
        return passingGroups.map { group in
            PassingScoreGroup(label: group.label, items: group.items.filter {
                $0.courseName.localizedCaseInsensitiveContains(searchText)
            })
        }
        .filter { !$0.items.isEmpty }
    }

    @ViewBuilder
    private var passingSections: some View {
        ForEach(filteredPassingGroups) { group in
            Section {
                ForEach(group.items) { item in
                    scoreRow(item)
                }
            } header: {
                termHeader(group)
            }
        }
        if !filteredPassingGroups.isEmpty {
            SnapshotTimeSection(fetchedAt: fetchedAt, isOutdated: isOutdated)
        }
    }

    @ViewBuilder
    private var schemeSections: some View {
        if let summary = defaultSummary {
            Section {
                statsGrid(summary)
            }
            if summaries.count > 1 {
                Section("培养方案") {
                    Picker("方案", selection: $selectedPlanIndex) {
                        ForEach(summaries.indices, id: \.self) { index in
                            (summaries[index].planName.isEmpty ? Text("方案 \(index + 1)") : Text(verbatim: summaries[index].planName))
                                .tag(index)
                        }
                    }
                    .pickerStyle(.menu)
                }
                let selected = summaries[min(selectedPlanIndex, summaries.count - 1)]
                Section("\(selected.planName) · \(selected.items.count) 门") {
                    ForEach(selected.items) { item in
                        scoreRow(item)
                    }
                }
            } else {
                Section("\(summary.planName)") {
                    ForEach(summary.items) { item in
                        scoreRow(item)
                    }
                }
            }
            SnapshotTimeSection(fetchedAt: fetchedAt, isOutdated: isOutdated)
        }
    }

    /// 学期标题：学期名下面一行小结「9 门 · 21 学分 · 加权均分 88.6」（原先只有学期名，
    /// 默认分段看不到任何汇总）。搜索时各分区只剩命中的课，不写小结
    private func termHeader(_ group: PassingScoreGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: group.label)
            if searchText.isEmpty, let full = passingGroups.first(where: { $0.id == group.id }) {
                let summary = full.summary
                let credits = summary.credits.formatted(.number.precision(.fractionLength(0...1)))
                Group {
                    if let average = summary.weightedAverage {
                        Text("\(summary.count) 门 · \(credits) 学分 · 加权均分 \(String(format: "%.1f", average))")
                    } else {
                        Text("\(summary.count) 门 · \(credits) 学分")
                    }
                }
                .font(.footnote)
                .monospacedDigit()
                .textCase(nil)
            }
        }
    }

    /// 统计：两行三列数字（与「我的」页个人标签行同一视觉语言）
    private func statsGrid(_ summary: SchemeScoreSummary) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 16) {
            GridRow {
                statCell("GPA", String(format: "%.2f", summary.gpa))
                statCell("必修 GPA", String(format: "%.2f", summary.requiredGpa))
                statCell("加权平均分", String(format: "%.1f", summary.weightedAvgScore))
            }
            GridRow {
                statCell("已修学分", String(format: "%.1f", summary.earnedCredits))
                statCell("通过门数", "\(summary.passedCount)")
                statCell("未通过", "\(summary.failedCount)", highlight: summary.failedCount > 0 ? .red : nil)
            }
        }
        .padding(.vertical, 8)
    }

    private func statCell(_ title: LocalizedStringKey, _ value: String, highlight: Color? = nil) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value)
                .font(.title3.bold())
                .monospacedDigit()
                .foregroundStyle(highlight ?? Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func scoreRow(_ item: SchemeScoreItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.courseName)
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 6) {
                    Text(item.courseAttributeName)
                    Text("\(item.credit) 学分")
                    if !item.termName.isEmpty {
                        Text(item.termName)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(item.gradeName.isEmpty ? item.cj : item.gradeName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(item.passed ? Color.primary : Color.red)
                if !item.cj.isEmpty && item.cj != item.gradeName {
                    Text(item.cj)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard await environment.scuSessionReady() else {
            // 有上次的数据就继续显示（离线、自动登录没成功）；没有才写「未登录」
            needsLogin = !hasData
            isOutdated = hasData
            return
        }
        needsLogin = false
        let owner = await environment.scuAuth.principal
        if hasData, owner != dataOwner {
            // 登录的是另一个账号：不显示上一个账号的成绩
            passingGroups = []
            summaries = []
            fetchedAt = nil
            hasLoaded = false
        }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            // 并行拉两组成绩
            async let passing = api.fetchScores(kind: .passing)
            async let scheme = api.fetchScores(kind: .scheme)
            let (passingJson, schemeJson) = try await (passing, scheme)

            // 及格成绩：{lnList: [{cjlx, cjList}]}（allPassingScores，组内已带学期标签）
            passingGroups = PassingScoreGroup.parse(passingJson)

            summaries = SchemeScoreSummary.parseSummaries(schemeJson)
            // 后台刷新不打断正在看的方案；方案数变少才回到第一个
            if selectedPlanIndex >= summaries.count { selectedPlanIndex = 0 }
            fetchedAt = Date()
            dataOwner = owner
            isOutdated = false
            environment.pageSnapshots.write(
                Snapshot(passingGroups: passingGroups, summaries: summaries), for: .grades, owner: owner)
        } catch let error as SCUError where error.isUnauthenticated {
            // 统一认证仍可用（子系统 SSO 被拒等）时显示错误、可重试，不写「未登录」
            if await environment.isSignedOut(after: error) {
                needsLogin = !hasData
                isOutdated = hasData
            } else {
                errorMessage = error.localizedDescription
                isOutdated = hasData
            }
        } catch {
            // 有数据时错误页不显示（保留旧数据），由列表末尾的「未能刷新」说明
            errorMessage = error.localizedDescription
            isOutdated = hasData
        }
    }
}
