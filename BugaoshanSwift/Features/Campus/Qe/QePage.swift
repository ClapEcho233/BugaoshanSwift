import SwiftUI

// MARK: - 综测主页：待办 + 最新学年报告概览 + 五育活动统计 + 功能入口

struct QePage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var index: QeIndex?
    @State private var latestReport: QeReportYearItem?
    /// 按学年自算的五育活动统计（首页 FiveEduColumn 与实际不符，不再使用）
    @State private var tallies: [QeFiveEduTally] = []
    @State private var tallyYear = ""
    /// 已参与活动原始列表（学年页直接复用，不重复请求）
    @State private var participated: [QeActivityItem] = []
    /// 下一级页面里报名/取消了活动：回到首页时静默重拉已参与列表、重算五育统计。
    /// 不在下一级页面还开着时就改：学年统计没了，推出学年页的那一行跟着消失，会把它弹回
    @State private var participationChanged = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var needsLogin = false

    private var api: QeApiService {
        QeApiService(auth: environment.qeAuth)
    }

    var body: some View {
        // 单一稳定 List + 状态覆盖层：加载/失败切换不重建导航栏
        List {
            if !needsLogin, let index {
                if index.needsReportConfirm {
                    Section {
                        NavigationLink {
                            QeReportConfirmPage(api: api) { Task { await load() } }
                        } label: {
                            pendingConfirmRow
                        }
                    }
                }
                if let report = latestReport {
                    Section {
                        NavigationLink {
                            QeReportDetailPage(api: api, report: report)
                        } label: {
                            QeReportSummaryView(report: report)
                        }
                    } header: {
                        Text(verbatim: report.yearTime)
                    }
                }
                if let tally = selectedTally {
                    Section {
                        NavigationLink {
                            QeFiveEduYearPage(
                                api: api,
                                academicYear: tally.academicYear,
                                items: participated.filter { $0.academicYear == tally.academicYear }
                            ) {
                                participationChanged = true
                            }
                        } label: {
                            fiveEduTable(tally)
                        }
                    } header: {
                        fiveEduHeader
                    } footer: {
                        Text("已报名且按要求完成签到、签退的活动计入。")
                    }
                }
                Section {
                    NavigationLink {
                        QeActivitiesPage(api: api) {
                            participationChanged = true
                        }
                    } label: {
                        Label("活动报名", systemImage: "square.grid.2x2")
                    }
                    NavigationLink {
                        QeSignInListPage(api: api)
                    } label: {
                        Label("签到 / 签退", systemImage: "checkmark.circle")
                    }
                    NavigationLink {
                        QeReportPage(api: api)
                    } label: {
                        Label("历年综测报告", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if needsLogin {
                ScuLoginRequiredView("请先登录统一身份认证后查看综测")
            } else if index == nil {
                ListStateOverlay(
                    isLoading: isLoading || errorMessage == nil,
                    errorMessage: errorMessage,
                    loadingTitle: "正在登录综测…"
                ) { Task { await load() } }
            }
        }
        .listRefreshable { await load() }
        .navigationTitle("综测")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if index == nil {
                await load()
            } else {
                await refreshParticipatedIfChanged()
            }
        }
        .onScuSignIn {
            if !isLoading, needsLogin || index == nil { await load() }
        }
    }

    /// 报告待确认：醒目但不喧宾夺主（橙色图标 + 说明）
    private var pendingConfirmRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("综测报告待确认")
                    .font(.headline)
                Text("核对本学年各项成绩与活动后确认")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var selectedTally: QeFiveEduTally? {
        tallies.first { $0.academicYear == tallyYear } ?? tallies.first
    }

    /// 分区标题：左侧标题，右侧学年菜单（次要维度收进标题行）
    private var fiveEduHeader: some View {
        HStack {
            Text("五育活动")
            Spacer()
            if tallies.count > 1 {
                Picker("学年", selection: $tallyYear) {
                    ForEach(tallies, id: \.academicYear) { tally in
                        Text(verbatim: tally.academicYear).tag(tally.academicYear)
                    }
                }
                .pickerStyle(.menu)
                .textCase(nil)
                .font(.footnote)
            } else if let tally = selectedTally {
                Text(verbatim: tally.academicYear)
                    .textCase(nil)
            }
        }
    }

    /// 五育 × 活动数：大数字为已计入，其下橙色小字为已报名但缺签到/签退
    private func fiveEduTable(_ tally: QeFiveEduTally) -> some View {
        HStack(spacing: 4) {
            ForEach(QeFiveEduType.allCases) { type in
                let cell = tally.cells[type] ?? QeFiveEduTally.Cell()
                VStack(spacing: 4) {
                    Text(verbatim: "\(cell.counted)")
                        .font(.title2.bold())
                        .monospacedDigit()
                        .foregroundStyle(cell.counted == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    Text(LocalizedStringKey(type.label))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Group {
                        cell.incomplete > 0 ? Text("\(cell.incomplete) 个未签") : Text(" ")
                    }
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 6)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        // 冷启动自动登录中不当场判未登录：等会话恢复落地
        guard await environment.scuSessionReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        do {
            // 首页、最新学年报告、已参与活动并行；后两者失败不影响首页
            async let indexTask = api.getIndex()
            async let reportTask = try? api.getEvaluationReportList()
            async let participatedTask = try? api.getAllParticipatedActivities()
            index = try await indexTask
            if let reports = await reportTask {
                latestReport = reports.page.items.max { $0.yearTime < $1.yearTime }
            }
            if let participated = await participatedTask {
                applyParticipated(participated)
            }
        } catch {
            if await environment.isSignedOut(after: error) {
                needsLogin = true
            } else if index == nil {
                // 有旧数据时保留，仅首次失败显示错误页
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }

    private func applyParticipated(_ items: [QeActivityItem]) {
        participated = items
        participationChanged = false
        tallies = QeFiveEduTally.byAcademicYear(items)
        if !tallies.contains(where: { $0.academicYear == tallyYear }) {
            tallyYear = tallies.first?.academicYear ?? ""
        }
    }

    /// 从活动页回来、期间报名状态变过：静默重拉（不出加载态；失败保留旧统计，下次回来再试）
    private func refreshParticipatedIfChanged() async {
        guard participationChanged, !isLoading else { return }
        guard let items = try? await api.getAllParticipatedActivities() else { return }
        applyParticipated(items)
    }
}
