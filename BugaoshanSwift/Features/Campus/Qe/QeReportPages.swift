import SwiftUI

// MARK: - 历年综测报告（学年列表）

struct QeReportPage: View {
    let api: QeApiService

    @State private var items: [QeReportYearItem] = []
    @State private var yearOptions: [QeFilterOption] = []
    @State private var yearTime = ""
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    /// 切学年时旧请求可能后到：只采用最后一次请求的结果
    @State private var requestID = 0

    var body: some View {
        List {
            ForEach(items) { item in
                Section {
                    NavigationLink {
                        QeReportDetailPage(api: api, report: item)
                    } label: {
                        QeReportSummaryView(report: item)
                    }
                } header: {
                    Text(verbatim: item.yearTime)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: "暂无综测报告",
                emptyIcon: "doc.text"
            ) { Task { await load() } }
        }
        .listRefreshable { await load() }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(QeYearTitleMenu(options: yearOptions, selection: $yearTime))
        .onChange(of: yearTime) { _, _ in Task { await load() } }
        .task {
            if !hasLoaded { await load() }
        }
    }

    private var navigationTitle: String {
        yearOptions.first { $0.value == yearTime }?.text ?? String(localized: "历年综测报告")
    }

    private func load() async {
        requestID += 1
        let id = requestID
        isLoading = true
        errorMessage = nil
        defer {
            if id == requestID {
                isLoading = false
                hasLoaded = true
            }
        }
        do {
            let result = try await api.getEvaluationReportList(yearTime: yearTime)
            guard id == requestID else { return }
            items = result.page.items.sorted { $0.yearTime > $1.yearTime }
            if yearOptions.isEmpty { yearOptions = result.yearTime }
        } catch {
            guard id == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

/// 学年筛选挂在导航标题菜单上（无选项时不显示菜单箭头）
private struct QeYearTitleMenu: ViewModifier {
    let options: [QeFilterOption]
    @Binding var selection: String

    func body(content: Content) -> some View {
        // 条件放在工具栏内容里，不切修饰符分支（学年选项到达时会把整页视图重建，见 PlanSwitcherMenu）
        content.toolbar {
            if !options.isEmpty {
                ToolbarTitleMenu {
                    Picker("学年", selection: $selection) {
                        Text("全部学年").tag("")
                        ForEach(options) { option in
                            Text(verbatim: option.text).tag(option.value)
                        }
                    }
                }
            }
        }
    }
}

/// 学年报告概览：综合/学业/排名大数字 + 五育分一行
struct QeReportSummaryView: View {
    let report: QeReportYearItem

    var body: some View {
        VStack(spacing: 14) {
            Grid(horizontalSpacing: 8, verticalSpacing: 0) {
                GridRow {
                    QeStatCell(title: "综合", value: report.sumScore, highlight: .accentColor)
                    QeStatCell(title: "学业", value: report.studyScore)
                    QeStatCell(title: "班级排名", value: report.sumClassRank)
                    QeStatCell(title: "专业排名", value: report.sumSpecialtyRank)
                }
            }
            Divider()
            HStack(spacing: 4) {
                ForEach(Array(zip(QeFiveEduType.allCases, report.typeScores)), id: \.0) { type, score in
                    QeStatCell(title: LocalizedStringKey(type.label), value: score, font: .subheadline.weight(.semibold))
                }
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - 综测报告确认页

struct QeReportConfirmPage: View {
    let api: QeApiService
    var onConfirmed: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var order: QeReportOrder?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var resultMessage: String?
    @State private var showConfirmDialog = false
    @State private var confirmed = false

    private var needsConfirm: Bool {
        guard let order, !confirmed else { return false }
        return order.judgeScore.canConfirm
    }

    var body: some View {
        List {
            if let order {
                content(order)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if order == nil {
                ListStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .listRefreshable { await load() }
        .safeAreaBar(edge: .bottom) {
            if needsConfirm {
                CcylPrimaryActionButton(isLoading: isSubmitting, isDestructive: false) {
                    showConfirmDialog = true
                } label: {
                    Text("确认综测报告")
                }
                // 挂在按钮上，气泡从按钮弹出
                .confirmationDialog(
                    "确认后即视为对本学年综测结果无异议",
                    isPresented: $showConfirmDialog,
                    titleVisibility: .visible
                ) {
                    Button("确认报告") { Task { await confirm() } }
                    Button("取消", role: .cancel) {}
                }
            }
        }
        .navigationTitle("报告确认")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if order == nil { await load() }
        }
        .alert("操作结果", isPresented: .init(
            get: { resultMessage != nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) {
                if confirmed { dismiss() }
            }
        } message: {
            Text(verbatim: resultMessage ?? "")
        }
    }

    @ViewBuilder
    private func content(_ order: QeReportOrder) -> some View {
        let config = order.orderConfig
        let score = order.judgeScore
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: config.orderName)
                        .font(.headline)
                    Spacer(minLength: 8)
                    if confirmed || score.isConfirmed {
                        QeBadge(text: "已确认", tint: .green)
                    } else if score.canConfirm {
                        QeBadge(text: "未确认", tint: .orange)
                    }
                }
                if !config.beTime.isEmpty {
                    QeMetaLine(icon: "calendar", text: config.beTime)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            if !config.tip.isEmpty {
                Text(verbatim: config.tip.trimmingCharacters(in: .whitespaces))
            }
        }

        Section {
            VStack(spacing: 14) {
                Grid(horizontalSpacing: 8) {
                    GridRow {
                        QeStatCell(title: "综测成绩", value: score.sumScore, highlight: .accentColor)
                        QeStatCell(title: "学业成绩", value: score.studyScore)
                        // RankBL 实测各项恒为 "5"、与真实名次（如 3/11）不符，语义不明不展示
                        QeStatCell(title: "学业折算", value: studyConverted(score.studyFormula))
                    }
                }
                Divider()
                HStack(spacing: 4) {
                    ForEach(Array(zip(QeFiveEduType.allCases, score.typeScores)), id: \.0) { type, value in
                        QeStatCell(title: LocalizedStringKey(type.label), value: value, font: .subheadline.weight(.semibold))
                    }
                }
            }
            .padding(.vertical, 8)
        } header: {
            Text("成绩")
        } footer: {
            if !score.studyFormula.isEmpty {
                Text("学业折算 = \(score.studyFormula)")
            }
        }

        if !order.actionTypes.isEmpty {
            Section {
                ForEach(order.actionTypes) { type in
                    DisclosureGroup {
                        ForEach(type.added) { item in
                            actionItemRow(item, sign: "+")
                        }
                        ForEach(type.subtracted) { item in
                            actionItemRow(item, sign: "−")
                        }
                        if !type.formula.isEmpty {
                            Text("计分：\(type.formula)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        HStack {
                            Text(verbatim: type.typeName)
                            Spacer()
                            Text(verbatim: typeScore(type, in: score))
                                .font(.body.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.tint)
                        }
                    }
                }
            } header: {
                Text("五育明细")
            }
        }

        if !order.ksScore.isEmpty {
            Section {
                ForEach(QeCourseScore.groupedByTerm(order.ksScore)) { group in
                    DisclosureGroup {
                        ForEach(group.items) { course in
                            QeCourseScoreRow(course: course)
                        }
                    } label: {
                        HStack {
                            Text(verbatim: group.term)
                            Spacer()
                            Text("\(group.items.count) 门")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("课程成绩")
            }
        }

        Section("学生信息") {
            CcylInfoRow("姓名", icon: "person", value: order.studentInfo.name)
            CcylInfoRow("学号", icon: "number", value: order.studentInfo.studentId)
            CcylInfoRow("学院", icon: "building.columns", value: order.studentInfo.collegeName)
            CcylInfoRow("专业", icon: "graduationcap", value: order.studentInfo.specialtyName)
            if !order.studentInfo.className.isEmpty {
                CcylInfoRow("班级", icon: "person.3", value: order.studentInfo.className)
            }
        }
    }

    private func actionItemRow(_ item: QeReportActionType.Item, sign: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name)
                    .font(.subheadline)
                let meta = [item.project, item.yearTime].filter { !$0.isEmpty }.joined(separator: " · ")
                if !meta.isEmpty {
                    Text(verbatim: meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: "\(sign)\(item.score)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(sign == "+" ? Color.green : Color.red)
        }
    }

    /// 「88.74×80.00%=70.99」→「70.99」
    private func studyConverted(_ formula: String) -> String {
        formula.components(separatedBy: "=").last ?? ""
    }

    /// 该五育的最终得分：优先 JudgeScore.TypeScoreN，回退计分式等号右侧
    private func typeScore(_ type: QeReportActionType, in score: QeReportOrder.JudgeScore) -> String {
        if let i = QeFiveEduType.allCases.firstIndex(where: { $0.rawValue == type.typeId }),
           i < score.typeScores.count, !score.typeScores[i].isEmpty {
            return QeScoreText.trimmed(score.typeScores[i])
        }
        return type.formula.components(separatedBy: "=").last.map(QeScoreText.trimmed) ?? "-"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            order = try await api.getEvaluationReportPage()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func confirm() async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.saveReportConfirm()
            if result.isSuccess {
                confirmed = true
                onConfirmed?()
            }
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? String(localized: "已确认") : String(localized: "确认失败")) : result.errmsg
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 综测报告详情（学业 + 五育分段）

struct QeReportDetailPage: View {
    let api: QeApiService
    let report: QeReportYearItem

    private struct Tab: Identifiable, Hashable {
        let typeId: String
        let title: String
        /// 在学年报告五育分中的下标（学业为 nil）
        let scoreIndex: Int?
        var id: String { typeId }
    }

    private static let tabs: [Tab] = [Tab(typeId: "2", title: "学业", scoreIndex: nil)]
        + QeFiveEduType.allCases.enumerated().map { Tab(typeId: $1.rawValue, title: $1.label, scoreIndex: $0) }

    @State private var selectedTab: Tab = QeReportDetailPage.tabs[0]
    @State private var details: [String: QeReportDetail] = [:]
    @State private var loadingTabs: Set<String> = []
    @State private var errors: [String: String] = [:]

    private var detail: QeReportDetail? { details[selectedTab.typeId] }

    var body: some View {
        // 各分段共用一个 List：切换不重建导航栏与分段控件
        List {
            Section {
                header
            }
            if let detail {
                if selectedTab.scoreIndex == nil {
                    ForEach(QeCourseScore.groupedByTerm(detail.ksScore)) { group in
                        Section {
                            ForEach(group.items) { course in
                                QeCourseScoreRow(course: course)
                            }
                        } header: {
                            Text(verbatim: group.term)
                        }
                    }
                } else if !detail.actionScores.isEmpty {
                    Section {
                        ForEach(detail.actionScores) { score in
                            actionRow(score)
                        }
                    } header: {
                        Text("计分活动")
                    } footer: {
                        if !detail.allScore.isEmpty {
                            Text("活动分合计 \(detail.allScore)")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            contentState
        }
        .listRefreshable {
            // 刷新期间保留旧内容（先清空会让列表塌缩、刷新指示器下的内容跳动）
            await load(selectedTab, force: true)
        }
        // 同活动列表：分段控件属于顶栏（见 ListPageSupport）
        .pinnedTopBar {
            Picker("维度", selection: $selectedTab) {
                ForEach(Self.tabs) { Text(LocalizedStringKey($0.title)).tag($0) }
            }
            .pickerStyle(.segmented)
            .selectionFeedback(trigger: selectedTab)
            .labelsHidden()
        }
        .navigationTitle(report.yearTime)
        .navigationBarTitleDisplayMode(.inline)
        // GetEvaluationReport 服务端单次 2~4s（实测，与响应体大小无关）：进页即并行
        // 预取全部分段，切换时多半已就绪。非结构化 Task：切换分段不会取消在途请求
        .onChange(of: selectedTab) { _, tab in Task { await load(tab) } }
        .task {
            for tab in [selectedTab] + Self.tabs.filter({ $0 != selectedTab }) {
                Task { await load(tab) }
            }
        }
    }

    /// 顶部：该维度得分大字 + 班级
    private var header: some View {
        let value = selectedTab.scoreIndex.map { report.typeScores[$0] } ?? report.studyScore
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: QeScoreText.trimmed(value).isEmpty ? "-" : QeScoreText.trimmed(value))
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                    .foregroundStyle(.tint)
                Group {
                    selectedTab.scoreIndex == nil
                        ? Text("学业成绩")
                        : Text(LocalizedStringKey(selectedTab.title + "成绩"))
                }
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let className = detail?.className, !className.isEmpty {
                Text(verbatim: className)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var contentState: some View {
        let id = selectedTab.typeId
        if detail == nil {
            if let error = errors[id] {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: error)
                } actions: {
                    Button("重试") { Task { await load(selectedTab) } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
            }
        } else if let detail, detail.actionScores.isEmpty && detail.ksScore.isEmpty {
            ContentUnavailableView("暂无记录", systemImage: "tray")
        }
    }

    private func actionRow(_ score: QeReportDetail.ActionScore) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: score.name)
                    .font(.subheadline)
                let meta = [score.project, score.time].filter { !$0.isEmpty }.joined(separator: " · ")
                if !meta.isEmpty {
                    Text(verbatim: meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: score.score.isEmpty ? "-" : score.score)
                .font(.headline)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }

    private func load(_ tab: Tab, force: Bool = false) async {
        guard force || details[tab.typeId] == nil, !loadingTabs.contains(tab.typeId) else { return }
        if !force, let cached = QeReportDetailCache.get(reportId: report.id, typeId: tab.typeId) {
            details[tab.typeId] = cached
            return
        }
        loadingTabs.insert(tab.typeId)
        errors[tab.typeId] = nil
        defer { loadingTabs.remove(tab.typeId) }
        do {
            let detail = try await api.getEvaluationReport(id: report.id, typeId: tab.typeId)
            details[tab.typeId] = detail
            QeReportDetailCache.set(detail, reportId: report.id, typeId: tab.typeId)
        } catch {
            errors[tab.typeId] = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

/// 报告详情进程内缓存：往年报告基本不变，重进同一报告无需再等服务端 2~4s。
/// 仅内存、不落盘；下拉刷新按分段清除
@MainActor
enum QeReportDetailCache {
    private static var store: [String: QeReportDetail] = [:]

    private static func key(_ reportId: String, _ typeId: String) -> String { "\(reportId)|\(typeId)" }

    static func get(reportId: String, typeId: String) -> QeReportDetail? {
        store[key(reportId, typeId)]
    }

    static func set(_ detail: QeReportDetail, reportId: String, typeId: String) {
        store[key(reportId, typeId)] = detail
    }

    static func remove(reportId: String, typeId: String) {
        store[key(reportId, typeId)] = nil
    }

    static func removeAll() { store.removeAll() }
}
