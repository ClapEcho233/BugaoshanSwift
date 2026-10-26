import SwiftUI

/// 考表页（对应 exam_plan_page.dart）：考试卡片列表 + ICS 导出
struct ExamPlanPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var exams: [ExamInfo] = []
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var needsLogin = false
    @State private var errorMessage: String?
    @State private var showExportSheet = false

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    var body: some View {
        // 单一稳定列表 + 状态覆盖层：加载前后不替换视图，导航栏按钮不被重建
        examList
            .overlay {
                // 下拉刷新时空态保持不变，不再叠一个「加载中…」（刷新控件已在转）。
                // 此时列表无行、画的是白底，各分支自带分组底色（否则加载中白底、考试回来变灰底）
                PullRefreshReader { pulling in
                    if needsLogin {
                        ContentUnavailableView("未登录", systemImage: "person.badge.key")
                            .stateOverlayBackground()
                    } else if let errorMessage, exams.isEmpty {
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
                    } else if exams.isEmpty && (!hasLoaded || (isLoading && !pulling)) {
                        ProgressView("加载中…")
                            .stateOverlayBackground()
                    } else if exams.isEmpty {
                        ContentUnavailableView(
                            "暂无考试安排",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("考试周临近时会在这里显示"))
                            .stateOverlayBackground()
                    }
                }
            }
            .navigationTitle("考表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportIcs()
                    } label: {
                        Label("导出到日历", systemImage: "calendar.badge.plus")
                    }
                    .disabled(exams.isEmpty)
                }
            }
            .task {
                if exams.isEmpty {
                    // 先摆出缓存（主页后台拉过的考表），再刷新；失败时保留缓存
                    exams = environment.examSchedule.exams
                    await load()
                }
            }
            .pageRefreshable {
                await load()
            }
            .sheet(isPresented: $showExportSheet) {
                IcsPreviewSheet(
                    title: String(localized: "考表日历"),
                    fileName: "SCU_Exams.ics",
                    content: icsContent
                )
            }
    }

    private var examList: some View {
        List {
            ForEach(exams) { exam in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(exam.courseName)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if exam.isPast {
                            Text("已结束")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(.systemGray5), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Label("\(exam.date) \(exam.weekday) \(exam.timeRange)", systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label(exam.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if exam.seatNumber != "未知" {
                            Text("座位号 \(exam.seatNumber)")
                        }
                        if !exam.ticketNumber.isEmpty {
                            Text("准考证 \(exam.ticketNumber)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    if exam.tip != "无" && !exam.tip.isEmpty {
                        Text(exam.tip)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func load() async {
        var ready = environment.authBus.scuState == .ready
        if !ready {
            ready = await environment.scuAuth.isReady
        }
        guard ready else {
            needsLogin = true
            return
        }
        needsLogin = false
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            exams = try await api.fetchExamPlan()
            errorMessage = nil
            // 同步主页「近期考试」缓存
            environment.examSchedule.update(exams, owner: await environment.scuAuth.principal)
        } catch let error as SCUError where error.isUnauthenticated {
            needsLogin = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var icsContent: String {
        IcsBuilder.examIcs(exams: exams.map { exam in
            (name: exam.courseName, week: "第\(exam.week)周", date: exam.date,
             timeRange: exam.timeRange, location: exam.location,
             seatNumber: exam.seatNumber, ticketNumber: exam.ticketNumber, tip: exam.tip)
        })
    }

    private func exportIcs() {
        showExportSheet = true
    }
}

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

/// 体测页（成绩单页）：右上角菜单切换年份（入学学年 → 当前学年）+ 成绩列表
struct FitnessTestPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var score: FitnessApiService.FitnessScore?
    @State private var year = String(BeijingTime.calendar.component(.year, from: Date()))
    /// 初值 true：首次查询前显示加载中而非空态
    @State private var isScoreLoading = true
    @State private var needsLogin = false
    @State private var scoreError: String?
    @State private var scoreGeneration = 0
    @State private var showLogin = false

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
                totalScoreSection(score)
                itemsSection(score)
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
                        Picker("查询年份", selection: $year) {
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
        .task {
            await load()
        }
        .onChange(of: year) {
            Task { await loadScore(allowFallback: false) }
        }
    }

    /// pulling：下拉刷新中，刷新控件已在转，不再叠一个「查询中…」。
    /// 此时列表无行、画的是白底，各分支自带分组底色：否则推入时先整页白底「查询中…」，
    /// 成绩回来再变灰底，加载快时就是一次白闪
    @ViewBuilder
    private func stateOverlay(pulling: Bool) -> some View {
        if needsLogin {
            loginPrompt
                .stateOverlayBackground()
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
        let display = item.rawScore == "-" ? "-" : (unit.map { "\(item.rawScore) \($0)" } ?? item.rawScore)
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

    private var loginPrompt: some View {
        ContentUnavailableView {
            Label("未登录", systemImage: "person.badge.key")
        } actions: {
            Button("去登录") { showLogin = true }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $showLogin, onDismiss: {
            Task { await load() }
        }) {
            NavigationStack {
                ScuLoginPage()
            }
        }
    }

    // MARK: - 加载

    private func load() async {
        var ready = environment.authBus.scuState == .ready
        if !ready {
            ready = await environment.scuAuth.isReady
        }
        guard ready else {
            needsLogin = true
            return
        }
        needsLogin = false
        await loadScore(allowFallback: true)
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
            // 首次进入默认查当前历年；无数据（体测在秋季，年初尚未开测）时
            // 自动回退上一年（仍在滚轮范围内）。用户手动选年不回退。
            if result == nil, allowFallback, fetchedYear == String(currentYear),
               currentYear - 1 >= enrollmentYear {
                year = String(currentYear - 1)
            }
        } catch let error as SCUError where error.isUnauthenticated {
            guard generation == scoreGeneration else { return }
            needsLogin = true
        } catch {
            guard generation == scoreGeneration else { return }
            scoreError = error.localizedDescription
        }
    }
}
