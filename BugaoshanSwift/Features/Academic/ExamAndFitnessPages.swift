import SwiftUI

/// ICS 预览/分享弹层
struct IcsPreviewSheet: View {
    let title: String
    let fileName: String
    let content: String
    var events: [CalendarEventPayload] = []

    @Environment(\.dismiss) private var dismiss
    @State private var showCalendarPicker = false
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(content)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    ShareLink(item: content, subject: Text(title), preview: SharePreview(fileName)) {
                        Text("分享")
                    }
                }
            }
            .toolbar {
                if !events.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        Button {
                            Task { await startImport() }
                        } label: {
                            Label("添加到系统日历", systemImage: "calendar.badge.plus")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .sheet(isPresented: $showCalendarPicker) {
                calendarPickerSheet
            }
            .alert("提示", isPresented: Binding(
                get: { importMessage != nil }, set: { if !$0 { importMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importMessage ?? "")
            }
        }
    }

    @State private var calendars: [CalendarImportService.Destination] = []
    @State private var importService = CalendarImportService()

    private func startImport() async {
        do {
            try await importService.requestWriteAccess()
            let list = importService.writableCalendars()
            guard !list.isEmpty else {
                importMessage = String(localized: "没有可写的日历")
                return
            }
            calendars = list
            showCalendarPicker = true
        } catch {
            importMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private var calendarPickerSheet: some View {
        NavigationStack {
            List(calendars) { calendar in
                Button {
                    showCalendarPicker = false
                    Task {
                        do {
                            try importService.importEvents(events, calendarIdentifier: calendar.identifier)
                            importMessage = String(localized: "已添加到系统日历（\(events.count) 个事件）")
                        } catch {
                            importMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "导入失败")
                        }
                    }
                } label: {
                    HStack {
                        Image(systemName: calendar.isDefault ? "star.circle" : "calendar")
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(calendar.title).foregroundStyle(.primary)
                            if calendar.isDefault || !calendar.sourceTitle.isEmpty {
                                Text([calendar.isDefault ? String(localized: "默认") : nil, calendar.sourceTitle.isEmpty ? nil : calendar.sourceTitle]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("选择日历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showCalendarPicker = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 体测页（成绩单页）：右上角菜单切换年份（入学学年 → 当前学年）+ 成绩列表。
/// 查过的年份存本地快照（`PageSnapshotCache`）：进页面先显示当年（当年还没有成绩时显示上一年），
/// 超过半小时才后台刷新；切到查过的年份立即显示、再静默核对
struct FitnessTestPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var score: FitnessApiService.FitnessScore?
    @State private var year = String(BeijingTime.calendar.component(.year, from: Date()))
    /// 初值 true：首次查询前显示加载中而非空态
    @State private var isScoreLoading = true
    @State private var needsLogin = false
    @State private var scoreError: String?
    @State private var scoreGeneration = 0
    /// 各年份查到的成绩（来自本地快照与本次查询）
    @State private var cachedScores: [String: FitnessApiService.FitnessScore] = [:]
    /// 当前显示的成绩的拉取时刻与所属账号
    @State private var fetchedAt: Date?
    @State private var dataOwner: String?
    @State private var didRestoreSnapshot = false
    /// 进页面后没能刷新（会话不可用）：列表末尾注明显示的是上次的数据
    @State private var isOutdated = false

    /// 本地快照的内容：年份 → 该年查到的成绩
    private typealias Snapshot = [String: FitnessApiService.FitnessScore]

    /// 快照超过这段时间，进页面时后台刷新一次（下拉刷新不受限）
    private static let refreshInterval: TimeInterval = 30 * 60

    private var api: FitnessApiService {
        FitnessApiService(auth: environment.fitnessAuth)
    }

    private var currentYear: Int {
        BeijingTime.calendar.component(.year, from: Date())
    }

    /// 入学年：学号前 4 位（2025141530009 → 2025）；取不到时按本科四年回退
    private var enrollmentYear: Int {
        let number = UserDefaults.standard.string(forKey: StorageKeys.scuUserNumber)
            ?? environment.authBus.username ?? ""
        guard number.count >= 4,
              let parsed = Int(number.prefix(4)),
              (1990...currentYear).contains(parsed) else {
            return max(currentYear - 4, 2000)
        }
        return parsed
    }

    private var availableYears: [String] {
        (enrollmentYear...currentYear).map(String.init)
    }

    var body: some View {
        // 单一稳定列表 + 状态覆盖层：切换年份重新查询时不替换视图，导航栏不被重建
        List {
            if let score, !needsLogin {
                if score.isUntested {
                    untestedSections
                } else {
                    totalScoreSection(score)
                    itemsSection(score)
                }
                SnapshotTimeSection(fetchedAt: fetchedAt, isOutdated: isOutdated)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            PullRefreshReader { pulling in stateOverlay(pulling: pulling) }
        }
        .pageRefreshable {
            // 下拉刷新保留当前成绩，新数据回来再替换（先清空会整页闪成「查询中…」）
            await loadScore(allowFallback: false, keepingScore: true)
        }
        .navigationTitle("体测")
        .navigationSubtitle(needsLogin ? "" : String(localized: "\(year) 年"))
        .navigationBarTitleDisplayMode(.inline)
        // 年份经右上角菜单切换（与考表导出按钮同一位置）；未登录时不显示
        .toolbar {
            if !needsLogin {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // 自定义 Binding：选年即查询。不用 onChange(of: year)——恢复快照、
                        // 当年无成绩回退上一年也会改 year，那些情形各自决定怎么查
                        Picker("查询年份", selection: Binding(
                            get: { year },
                            set: { selectYear($0) }
                        )) {
                            ForEach(availableYears.reversed(), id: \.self) { year in
                                Text(verbatim: year).tag(year)
                            }
                        }
                    } label: {
                        Label("切换年份", systemImage: "calendar")
                    }
                }
            }
        }
        // 首帧前同步读本地快照：推入时就有内容，不先闪一次「查询中…」
        .onAppear(perform: restoreSnapshot)
        .task {
            await load()
        }
        .onScuSignIn {
            if needsLogin || isOutdated { await load() }
        }
    }

    private func restoreSnapshot() {
        guard !didRestoreSnapshot else { return }
        didRestoreSnapshot = true
        guard score == nil, let snapshot = environment.pageSnapshots.read(
            .fitness, as: Snapshot.self, viewer: environment.authBus.username) else { return }
        cachedScores = snapshot.value
        dataOwner = snapshot.owner
        // 与首次查询同一口径：先看当年，当年没有成绩再看上一年（上次手动切到的更早年份不算）
        let candidates = [String(currentYear), String(currentYear - 1)]
        guard let shown = candidates.first(where: { cachedScores[$0] != nil }) else { return }
        year = shown
        score = cachedScores[shown]
        fetchedAt = snapshot.fetchedAt
        isScoreLoading = false
    }

    /// 右上角菜单选年份：查过的年份先显示快照再静默核对，没查过的照常查询
    private func selectYear(_ newYear: String) {
        guard newYear != year else { return }
        year = newYear
        if let cached = cachedScores[newYear] {
            score = cached
            Task { await loadScore(allowFallback: false, keepingScore: true) }
        } else {
            Task { await loadScore(allowFallback: false) }
        }
    }

    /// pulling：下拉刷新中，刷新控件已在转，不再叠一个「查询中…」。
    /// 此时列表无行、画的是白底，各分支自带分组底色：否则推入时先整页白底「查询中…」，
    /// 成绩回来再变灰底，加载快时就是一次白闪
    @ViewBuilder
    private func stateOverlay(pulling: Bool) -> some View {
        if needsLogin {
            ScuLoginRequiredView()
        } else if isScoreLoading && score == nil && !pulling {
            ProgressView("查询中…")
                .stateOverlayBackground()
        } else if let scoreError, score == nil {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(scoreError)
            } actions: {
                Button("重试") {
                    Task { await loadScore(allowFallback: false) }
                }
                .buttonStyle(.borderedProminent)
            }
            .stateOverlayBackground()
        } else if score == nil {
            ContentUnavailableView {
                Label("\(year) 年暂无体测成绩", systemImage: "figure.run")
            } description: {
                Text("点击右上角可切换查询年份")
            }
            .stateOverlayBackground()
        }
    }

    /// 上一年（不早于入学年）；整年未测时给一个直达按钮
    private var previousYear: String? {
        guard let shown = Int(year), shown - 1 >= enrollmentYear else { return nil }
        return String(shown - 1)
    }

    /// 整年未测（服务端对当年会返回一条总分「-」、各项都没有成绩的记录）：不逐项罗列
    /// 「0 分 · 缺项」，收成一句说明。仍是列表里的行——可以下拉重查，末尾照常注明更新时刻
    @ViewBuilder
    private var untestedSections: some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: "figure.run")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("\(year) 年还没有体测成绩")
                    .font(.headline)
                Text("测试完成、成绩录入后会显示在这里。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .accessibilityElement(children: .combine)
        }
        if let previousYear {
            Section {
                Button("查看 \(previousYear) 年成绩") {
                    selectYear(previousYear)
                }
            }
        }
    }

    private func totalScoreSection(_ score: FitnessApiService.FitnessScore) -> some View {
        let color = gradeColor(score.totalGrade)
        return Section {
            HStack(spacing: 16) {
                Gauge(value: min(max(Double(score.totalScore) ?? 0, 0), 100), in: 0...100) {
                    Text("总分")
                } currentValueLabel: {
                    Text(verbatim: score.totalScore)
                        .monospacedDigit()
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text("总分")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(verbatim: score.totalGrade)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(color)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        }
    }

    private func itemsSection(_ score: FitnessApiService.FitnessScore) -> some View {
        Section("单项成绩") {
            scoreItemRow(label: "身高/体重", item: score.bmi, unit: nil)
            scoreItemRow(label: "肺活量", item: score.vitalCapacity, unit: nil)
            scoreItemRow(label: "立定跳远", item: score.jump, unit: "cm")
            scoreItemRow(label: "坐位体前屈", item: score.sitAndReach, unit: "cm")
            scoreItemRow(
                label: score.sex == "女" ? "仰卧起坐" : "引体向上",
                item: score.pullAndSit, unit: nil)
            scoreItemRow(label: "50米跑", item: score.fiftyM, unit: "s")
            scoreItemRow(label: "800/1000米跑", item: score.run, unit: nil)
        }
    }

    private func scoreItemRow(
        label: LocalizedStringKey, item: FitnessApiService.FitnessScoreItem, unit: String?
    ) -> some View {
        let color = item.isFail ? Color.red : Color.green
        // 这一项没测（服务端给空串或「-」）：只写「—」，不带单位（原先会剩一个悬空的「cm」）
        let display = item.hasRawScore ? (unit.map { "\(item.rawScore) \($0)" } ?? item.rawScore) : "—"
        return HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(display)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                Text("\(item.gradedScore) 分 · \(item.grade)")
                    .font(.caption)
                    .foregroundStyle(color)
            }
        }
        .padding(.vertical, 2)
    }

    /// 等级 → 颜色（不及格须先于及格判断，"不及格"包含"及格"）
    private func gradeColor(_ grade: String) -> Color {
        if grade.contains("优秀") { return .blue }
        if grade.contains("良好") { return .green }
        if grade.contains("不及格") { return .red }
        if grade.contains("及格") { return .orange }
        return .secondary
    }

    // MARK: - 加载

    private func load() async {
        guard await environment.scuSessionReady() else {
            // 有上次的数据就继续显示（离线、自动登录没成功）；没有才写「未登录」
            needsLogin = score == nil
            isOutdated = score != nil
            return
        }
        needsLogin = false
        let owner = await environment.scuAuth.principal
        if score != nil, owner != dataOwner {
            // 登录的是另一个账号：不显示上一个账号的成绩
            score = nil
            cachedScores = [:]
            fetchedAt = nil
            year = String(currentYear)
        }
        dataOwner = owner
        guard score != nil else {
            await loadScore(allowFallback: true)
            return
        }
        // 显示的是本地快照：够新就不再查
        if let fetchedAt, Date().timeIntervalSince(fetchedAt) <= Self.refreshInterval, !isOutdated {
            return
        }
        if year == String(currentYear) {
            await loadScore(allowFallback: false, keepingScore: true)
        } else {
            await probeCurrentYear()
        }
    }

    /// 上次当年还没有成绩、停在了往年：静默看一眼当年出了没有，出了就切过去；
    /// 没出就保持现状（往年成绩不会再变，不必重查），只把「更新于」记成这次核对的时刻
    private func probeCurrentYear() async {
        scoreGeneration += 1
        let generation = scoreGeneration
        let current = String(currentYear)
        do {
            let result = try await api.fetchScore(year: current)
            guard generation == scoreGeneration else { return }
            if let result {
                year = current
                score = result
                remember(result, year: current)
            } else if let shown = score {
                remember(shown, year: year)
            }
        } catch {
            guard generation == scoreGeneration else { return }
            isOutdated = true
        }
    }

    /// 记下某年的查询结果（nil = 该年没有成绩）；是当前显示的年份时同步本地快照
    private func remember(_ result: FitnessApiService.FitnessScore?, year fetchedYear: String) {
        cachedScores[fetchedYear] = result
        guard fetchedYear == year else { return }
        isOutdated = false
        fetchedAt = result == nil ? nil : Date()
        if cachedScores.isEmpty {
            environment.pageSnapshots.remove(.fitness)
        } else {
            environment.pageSnapshots.write(cachedScores, for: .fitness, owner: dataOwner)
        }
    }

    /// keepingScore：下拉刷新同一年时保留旧成绩到新数据回来；切换年份要先清空
    private func loadScore(allowFallback: Bool, keepingScore: Bool = false) async {
        scoreGeneration += 1
        let generation = scoreGeneration
        isScoreLoading = true
        if !keepingScore {
            score = nil
        }
        scoreError = nil
        defer {
            if generation == scoreGeneration {
                isScoreLoading = false
            }
        }
        let fetchedYear = year
        do {
            let result = try await api.fetchScore(year: fetchedYear)
            guard generation == scoreGeneration else { return }
            score = result
            remember(result, year: fetchedYear)
            // 首次进入默认查当前历年；无数据（体测在秋季，年初尚未开测）时
            // 自动回退上一年（仍在滚轮范围内）。用户手动选年不回退。
            if result == nil, allowFallback, fetchedYear == String(currentYear),
               currentYear - 1 >= enrollmentYear {
                year = String(currentYear - 1)
                await loadScore(allowFallback: false)
            }
        } catch {
            // 统一认证仍可用（体测 SSO 被拒等）时显示错误、可重试，不写「未登录」
            let signedOut = await environment.isSignedOut(after: error)
            guard generation == scoreGeneration else { return }
            // 有旧成绩时保留（错误页只在没有成绩时显示），由列表末尾的「未能刷新」说明
            isOutdated = score != nil
            if signedOut {
                needsLogin = score == nil
            } else {
                scoreError = error.localizedDescription
            }
        }
    }
}
