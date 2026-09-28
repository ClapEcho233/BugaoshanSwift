import SwiftUI
import PhotosUI
import CoreLocation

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
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var api: QeApiService {
        QeApiService(auth: environment.qeAuth)
    }

    private var isLoggedIn: Bool { environment.authBus.scuState == .ready }

    var body: some View {
        // 单一稳定 List + 状态覆盖层：加载/失败切换不重建导航栏
        List {
            if isLoggedIn, let index {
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
                            )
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
                        QeActivitiesPage(api: api)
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
        .qeRefreshable { await load() }
        .overlay {
            if !isLoggedIn {
                ContentUnavailableView {
                    Label("未登录", systemImage: "person.badge.key")
                } description: {
                    Text("请先登录统一身份认证后查看综测")
                }
                .background(Color(.systemGroupedBackground))
            } else if index == nil {
                QeStateOverlay(
                    isLoading: isLoading || errorMessage == nil,
                    errorMessage: errorMessage,
                    loadingTitle: "正在登录综测…"
                ) { Task { await load() } }
            }
        }
        .navigationTitle("综测")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if index == nil { await load() }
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
                    Text(verbatim: type.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(cell.incomplete > 0 ? "\(cell.incomplete) 个未签" : " ")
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
        guard isLoggedIn else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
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
                self.participated = participated
                tallies = QeFiveEduTally.byAcademicYear(participated)
                if !tallies.contains(where: { $0.academicYear == tallyYear }) {
                    tallyYear = tallies.first?.academicYear ?? ""
                }
            }
        } catch {
            // 有旧数据时保留，仅首次失败显示错误页
            if index == nil {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }
}

// MARK: - 活动列表（状态分段 / 五育与学期筛选 / 搜索 / 自动翻页）

struct QeActivitiesPage: View {
    let api: QeApiService

    @State private var items: [QeActivityItem] = []
    @State private var fiveEdu: QeFiveEduType?
    /// H5 页签语义：可参与（可报名）/ 已参与（已报名的全部活动）
    @State private var status: QeActivityListStatus
    @State private var searchText = ""
    @State private var yearOptions: [QeFilterOption] = []
    @State private var yearTime = ""
    @State private var page = 1
    @State private var totalPages = 1
    @State private var totalItems = 0
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    /// 筛选连续切换时丢弃过期响应
    @State private var requestID = 0

    init(api: QeApiService, initialStatus: QeActivityListStatus = .available) {
        self.api = api
        _status = State(initialValue: initialStatus)
    }

    private var isFiltering: Bool { fiveEdu != nil || !yearTime.isEmpty }

    var body: some View {
        List {
            // 分段控件放在列表首行而非 safeAreaBar：系统下拉刷新指示器不认 safeAreaBar/
            // safeAreaInset 的顶部让位，会画在分段控件上、列表下沉错位（iOS 27 实测）
            Section {
                QeSegmentedRow {
                    Picker("状态", selection: $status) {
                        Text("可参与").tag(QeActivityListStatus.available)
                        Text("已参与").tag(QeActivityListStatus.participated)
                    }
                }
            }
            Section {
                ForEach(items) { item in
                    NavigationLink {
                        QeActivityDetailPage(api: api, activityId: item.id)
                    } label: {
                        QeActivityRow(item: item, showsDeadline: status == .available)
                    }
                }
                if page < totalPages {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await loadMore() } }
                }
            } header: {
                if !items.isEmpty {
                    Text(filterSummary)
                }
            }
        }
        .listStyle(.insetGrouped)
        // 首行是分段控件，收紧分组列表默认的顶部留白
        .contentMargins(.top, 8, for: .scrollContent)
        .qeRefreshable { await reload() }
        .overlay {
            QeStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: status == .available ? "暂无可参与的活动" : "暂无已参与的活动",
                emptyIcon: "calendar.badge.exclamationmark",
                searchText: searchText,
                // 列表始终有分段控件行（会画分组底色），覆盖层透明以免挡住分段控件
                opaque: false
            ) { Task { await reload() } }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                filterMenu
            }
        }
        .navigationTitle("活动报名")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索活动名称")
        .onSubmit(of: .search) { Task { await reload() } }
        .onChange(of: searchText) { _, text in
            // 清空搜索框即恢复全量
            if text.isEmpty { Task { await reload() } }
        }
        .onChange(of: status) { _, _ in Task { await reload() } }
        .onChange(of: fiveEdu) { _, _ in Task { await reload() } }
        .onChange(of: yearTime) { _, _ in Task { await reload() } }
        .task {
            if !hasLoaded { await reload() }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("五育", selection: $fiveEdu) {
                Text("全部").tag(QeFiveEduType?.none)
                ForEach(QeFiveEduType.allCases) { type in
                    Text(verbatim: type.label).tag(Optional(type))
                }
            }
            .pickerStyle(.inline)
            if !yearOptions.isEmpty {
                Picker("学期", selection: $yearTime) {
                    Text("全部学期").tag("")
                    ForEach(yearOptions) { option in
                        Text(verbatim: option.text).tag(option.value)
                    }
                }
                .pickerStyle(.menu)
            }
            if isFiltering {
                Button("清除筛选", systemImage: "xmark.circle", role: .destructive) {
                    fiveEdu = nil
                    yearTime = ""
                }
            }
        } label: {
            Label("筛选", systemImage: isFiltering
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
    }

    /// 列表分区标题：当前筛选 + 总数
    private var filterSummary: String {
        var parts: [String] = []
        if let fiveEdu { parts.append(fiveEdu.label) }
        if let year = yearOptions.first(where: { $0.value == yearTime }) { parts.append(year.text) }
        parts.append(String(localized: "共 \(totalItems) 项"))
        return parts.joined(separator: " · ")
    }

    private func reload() async {
        requestID += 1
        let id = requestID
        page = 1
        isLoading = true
        errorMessage = nil
        defer {
            if id == requestID {
                isLoading = false
                hasLoaded = true
            }
        }
        do {
            let result = try await api.getActivityPageList(
                status: status.rawValue,
                typeId: fiveEdu?.rawValue ?? "",
                pageIndex: 1,
                yearTime: yearTime,
                activityName: searchText
            )
            guard id == requestID else { return }
            items = result.page.items
            totalPages = max(result.page.totalPages, 1)
            totalItems = result.page.totalItems
            if yearOptions.isEmpty { yearOptions = result.yearTime }
        } catch {
            guard id == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard page < totalPages, !isLoadingMore, !isLoading else { return }
        let id = requestID
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let result = try await api.getActivityPageList(
                status: status.rawValue,
                typeId: fiveEdu?.rawValue ?? "",
                pageIndex: next,
                yearTime: yearTime,
                activityName: searchText
            )
            guard id == requestID else { return }
            page = next
            items += result.page.items
            totalPages = max(result.page.totalPages, 1)
        } catch {
            // 翻页失败：停止自动翻页，保留下拉刷新兜底
            totalPages = page
        }
    }
}

/// 活动列表行：标题 + 时间/地点 + 类别胶囊与签到要求
struct QeActivityRow: View {
    let item: QeActivityItem
    /// 进行中列表显示报名截止时间
    var showsDeadline = false
    /// 已参与语境下全部已报名，不必重复标注
    var showsSignUpBadge = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: item.actionName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if showsSignUpBadge && item.isSignedUp {
                    QeBadge(text: "已报名", tint: .green)
                }
            }
            if !item.actionTime.isEmpty {
                QeMetaLine(icon: "clock", text: QeTimeRange.display(item.actionTime))
            }
            if !item.actionField.isEmpty {
                QeMetaLine(icon: "mappin.and.ellipse", text: item.actionField)
            }
            HStack(spacing: 6) {
                if !item.actionType.isEmpty {
                    QeBadge(verbatim: item.actionType, tint: .accentColor)
                }
                if !item.actionLevel.isEmpty {
                    QeBadge(verbatim: item.actionLevel, tint: .secondary)
                }
                signRequirement
                Spacer(minLength: 0)
                if showsDeadline, !item.isSignedUp, let deadline = QeTimeRange.end(item.bmTime) {
                    Text("截止 \(deadline)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// 签到/签退要求；已报名时显示完成状态
    @ViewBuilder
    private var signRequirement: some View {
        if item.isQD == "1" {
            if !item.isSignedUp {
                QeBadge(text: "需签到", tint: .secondary)
            } else if item.missingSignIn {
                QeBadge(text: "未签到", tint: .orange)
            } else {
                QeBadge(text: "已签到", tint: .green)
            }
        }
        if item.isQT == "1" {
            if !item.isSignedUp {
                QeBadge(text: "需签退", tint: .secondary)
            } else if item.missingSignOut {
                QeBadge(text: "未签退", tint: .orange)
            } else {
                QeBadge(text: "已签退", tint: .green)
            }
        }
    }
}

// MARK: - 某学年五育活动明细（首页统计点入；按五育分组，标出未计入的）

struct QeFiveEduYearPage: View {
    let api: QeApiService
    let academicYear: String

    @State private var items: [QeActivityItem]
    @State private var errorMessage: String?

    init(api: QeApiService, academicYear: String, items: [QeActivityItem]) {
        self.api = api
        self.academicYear = academicYear
        _items = State(initialValue: items)
    }

    private var signedUp: [QeActivityItem] { items.filter(\.isSignedUp) }

    var body: some View {
        List {
            ForEach(QeFiveEduType.allCases) { type in
                let rows = signedUp.filter { $0.fiveEduType == type }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { item in
                            NavigationLink {
                                QeActivityDetailPage(api: api, activityId: item.id)
                            } label: {
                                QeActivityRow(item: item, showsSignUpBadge: false)
                            }
                        }
                    } header: {
                        sectionHeader(type, rows)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .qeRefreshable { await reload() }
        .overlay {
            QeStateOverlay(
                isLoading: false,
                errorMessage: signedUp.isEmpty ? errorMessage : nil,
                isEmpty: signedUp.isEmpty,
                emptyTitle: "本学年暂无已参与活动",
                emptyIcon: "calendar"
            ) { Task { await reload() } }
        }
        .navigationTitle(academicYear)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sectionHeader(_ type: QeFiveEduType, _ rows: [QeActivityItem]) -> some View {
        let counted = rows.filter(\.countsTowardQe).count
        let incomplete = rows.count - counted
        return HStack {
            Text(verbatim: type.label)
            Spacer()
            Text("计入 \(counted)")
            if incomplete > 0 {
                Text("· \(incomplete) 个未签")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func reload() async {
        errorMessage = nil
        do {
            items = try await api.getAllParticipatedActivities().filter { $0.academicYear == academicYear }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 活动详情 + 报名/取消报名

struct QeActivityDetailPage: View {
    let api: QeApiService
    let activityId: String

    @State private var detail: QeActivityDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var actionResult: String?
    @State private var isSubmitting = false
    @State private var showCancelConfirm = false
    @State private var showRolePicker = false

    var body: some View {
        List {
            if let detail {
                content(detail)
            }
        }
        .listStyle(.insetGrouped)
        .qeRefreshable { await load() }
        .overlay {
            if detail == nil {
                QeStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        // 主操作：底部通栏大按钮（与二课活动详情一致）。活动已结束时不再提供
        // 报名/取消报名，避免误把已记录的活动取消掉
        .safeAreaBar(edge: .bottom) {
            if let detail, !hasEnded(detail) {
                CcylPrimaryActionButton(isLoading: isSubmitting, isDestructive: detail.isSignedUp) {
                    if detail.isSignedUp {
                        showCancelConfirm = true
                    } else if !detail.actionRole.isEmpty {
                        showRolePicker = true
                    } else {
                        Task { await submitApply(userRole: "") }
                    }
                } label: {
                    detail.isSignedUp ? Text("取消报名") : Text("报名")
                }
                // 对话框挂在按钮上：iOS 26+ 以气泡形式从来源视图弹出，挂在页面根部会指向顶部
                .confirmationDialog("确定取消报名？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                    Button("取消报名", role: .destructive) {
                        Task { await submitCancel() }
                    }
                }
                .confirmationDialog("选择参与角色", isPresented: $showRolePicker, titleVisibility: .visible) {
                    ForEach(detail.actionRole) { role in
                        Button(role.text.isEmpty ? role.value : role.text) {
                            Task { await submitApply(userRole: role.value) }
                        }
                    }
                    Button("取消", role: .cancel) {}
                }
            }
        }
        .navigationTitle("活动详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if detail == nil { await load() }
        }
        .alert("操作结果", isPresented: .init(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionResult ?? "")
        }
    }

    @ViewBuilder
    private func content(_ detail: QeActivityDetail) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: detail.actionName)
                    .font(.headline)
                HStack(spacing: 6) {
                    if !detail.actionBigType.isEmpty {
                        QeBadge(verbatim: detail.actionBigType, tint: .accentColor)
                    }
                    if !detail.actionLevel.isEmpty {
                        QeBadge(verbatim: detail.actionLevel, tint: .secondary)
                    }
                    if detail.isSignedUp {
                        QeBadge(text: "已报名", tint: .green)
                    }
                }
            }
            .padding(.vertical, 4)
            CcylInfoRow("活动时间", icon: "clock", value: QeTimeRange.display(detail.activityTime))
            CcylInfoRow("报名时间", icon: "calendar.badge.plus", value: QeTimeRange.display(detail.bmTime))
            if !detail.actionField.isEmpty {
                CcylInfoRow("地点", icon: "mappin.and.ellipse", value: detail.actionField)
            }
            if !detail.limitNum.isEmpty {
                CcylInfoRow("名额", icon: "person.2", value: detail.limitNum)
            }
            if !detail.typeName.isEmpty {
                CcylInfoRow("类型", icon: "tag", value: detail.typeName)
            }
        }
        if detail.isQD == "1" || detail.isQT == "1" || !detail.qdTime.isEmpty {
            Section {
                if !detail.qdTypeName.isEmpty {
                    CcylInfoRow("方式", icon: "checkmark.seal", value: detail.qdTypeName)
                }
                if !detail.qdTime.isEmpty {
                    CcylInfoRow("签到", icon: "arrow.down.circle", value: QeTimeRange.display(detail.qdTime))
                }
                if !detail.qtTime.isEmpty {
                    CcylInfoRow("签退", icon: "arrow.up.circle", value: QeTimeRange.display(detail.qtTime))
                }
            } header: {
                Text("签到要求")
            } footer: {
                if !detail.qdMemo.isEmpty {
                    Text(verbatim: detail.qdMemo)
                }
            }
        }
        Section("组织信息") {
            if !detail.publishUnitName.isEmpty {
                CcylInfoRow("发布单位", icon: "building.2", value: detail.publishUnitName)
            }
            if !detail.applyMenName.isEmpty {
                CcylInfoRow("负责人", icon: "person", value: detail.applyMenName)
            }
            if !detail.yearTerm.isEmpty {
                CcylInfoRow("学期", icon: "calendar", value: detail.yearTerm)
            }
            if !detail.collegeNoLimit.isEmpty {
                CcylInfoRow("面向学院", icon: "graduationcap", value: detail.collegeNoLimit)
            }
            if !detail.specialtyNameLimit.isEmpty {
                CcylInfoRow("面向专业", icon: "books.vertical", value: detail.specialtyNameLimit)
            }
        }
        if !detail.actionIntro.isEmpty || !detail.memo.isEmpty {
            Section("活动介绍") {
                if !detail.actionIntro.isEmpty {
                    Text(verbatim: detail.actionIntro)
                        .font(.subheadline)
                }
                if !detail.memo.isEmpty {
                    Text(verbatim: detail.memo)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func hasEnded(_ detail: QeActivityDetail) -> Bool {
        QeTimeRange.endDate(detail.activityTime).map { $0 < Date() } ?? false
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await api.getActivityDetail(id: activityId)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func submitApply(userRole: String) async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.saveApplyActivity(actionId: id, userRole: userRole)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? "报名成功" : result.errmsg) : result.errmsg
            await load()
        } catch {
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func submitCancel() async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.cancelApply(actionId: id)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? "已取消报名" : result.errmsg) : result.errmsg
            await load()
        } catch {
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 待签到列表

struct QeSignInListPage: View {
    let api: QeApiService

    @State private var items: [QeSignItem] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    if item.canSign {
                        NavigationLink {
                            QeSignPage(api: api, signId: item.id, qdType: item.qdType)
                        } label: {
                            row(item)
                        }
                    } else {
                        row(item)
                    }
                }
                if page < totalPages {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await loadMore() } }
                }
            } footer: {
                if !items.isEmpty {
                    Text("仅在签到/签退时间段内可提交")
                }
            }
        }
        .listStyle(.insetGrouped)
        .qeRefreshable { await reload() }
        .overlay {
            QeStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: "暂无待签到活动",
                emptyIcon: "checkmark.seal",
                emptyDescription: "已报名且需要签到的活动会出现在这里"
            ) { Task { await reload() } }
        }
        .navigationTitle("签到 / 签退")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !hasLoaded { await reload() }
        }
    }

    private func row(_ item: QeSignItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: item.actionName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
                QeBadge(verbatim: item.statusText, tint: statusTint(item))
            }
            if !item.actionTime.isEmpty {
                QeMetaLine(icon: "clock", text: QeTimeRange.display(item.actionTime))
            }
            if !item.actionField.isEmpty {
                QeMetaLine(icon: "mappin.and.ellipse", text: item.actionField)
            }
            HStack(spacing: 6) {
                if !item.qdTypeName.isEmpty {
                    QeBadge(verbatim: item.qdTypeName, tint: .accentColor)
                }
                if !item.actionType.isEmpty {
                    QeBadge(verbatim: item.actionType, tint: .secondary)
                }
                Spacer(minLength: 0)
                if !item.fzr.isEmpty {
                    Text("负责人 \(item.fzr)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func statusTint(_ item: QeSignItem) -> Color {
        switch item.isSIgn {
        case "1": return .accentColor
        case "2", "3": return .green
        default: return .secondary
        }
    }

    private func reload() async {
        page = 1
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let result = try await api.getSignInActivityList(pageIndex: 1)
            items = result.items
            totalPages = max(result.totalPages, 1)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard page < totalPages, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let result = try await api.getSignInActivityList(pageIndex: next)
            page = next
            items += result.items
            totalPages = max(result.totalPages, 1)
        } catch {
            totalPages = page
        }
    }
}

// MARK: - 签到/签退提交页（按 QDType 分形态：验证码/照片/附件/位置/扫码）

struct QeSignPage: View {
    let api: QeApiService
    let signId: String
    let qdType: String

    @State private var info: QeSignInfo?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var resultMessage: String?
    @State private var isLocating = false

    // 输入态
    @State private var captchaText = ""
    @State private var qrContent = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var photoImage: UIImage?
    @State private var isUploading = false
    @State private var showCamera = false
    @State private var showFileImporter = false
    @State private var attachmentName: String?
    @State private var attachmentData: Data?
    @State private var uploadedCount = 0

    private var needsCaptcha: Bool { qdType == "1" }
    private var needsPhoto: Bool { qdType == "3" || qdType == "5" }
    private var needsAttachment: Bool { qdType == "4" }
    private var needsLocation: Bool { qdType == "5" || qdType == "6" || qdType == "8" }
    private var needsScan: Bool { !needsCaptcha && !needsPhoto && !needsAttachment && !needsLocation }

    var body: some View {
        List {
            if let info {
                form(info)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if info == nil {
                QeStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            if info != nil {
                VStack(spacing: 6) {
                    // 未满足提交条件时在按钮上方提示缺什么
                    if !canSubmit, let hint {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    CcylPrimaryActionButton(isLoading: isSubmitting, isDestructive: false) {
                        Task { await submit() }
                    } label: {
                        Text("提交签到 / 签退")
                    }
                    .disabled(!canSubmit || isUploading)
                }
            }
        }
        .navigationTitle("签到")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if info == nil { await load() }
        }
        .alert("签到结果", isPresented: .init(
            get: { resultMessage != nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: resultMessage ?? "")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    photoImage = image
                    await uploadPhoto(image)
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            QeCameraPicker { image in
                photoImage = image
                Task { await uploadPhoto(image) }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result {
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    attachmentName = url.lastPathComponent
                    attachmentData = data
                    Task { await uploadAttachment(data, name: url.lastPathComponent) }
                }
            }
        }
    }

    @ViewBuilder
    private func form(_ info: QeSignInfo) -> some View {
        Section {
            Text(verbatim: info.actionName)
                .font(.headline)
                .padding(.vertical, 2)
            if !info.qdTypeName.isEmpty {
                CcylInfoRow("方式", icon: "checkmark.seal", value: info.qdTypeName)
            }
            if !info.qdTime.isEmpty {
                CcylInfoRow("签到", icon: "arrow.down.circle", value: QeTimeRange.display(info.qdTime))
            }
            if !info.qtTime.isEmpty {
                CcylInfoRow("签退", icon: "arrow.up.circle", value: QeTimeRange.display(info.qtTime))
            }
        } footer: {
            if !info.qdMemo.isEmpty {
                Text(verbatim: info.qdMemo)
            }
        }

        if needsCaptcha {
            Section("验证码") {
                TextField("输入现场公布的验证码", text: $captchaText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.title3.monospaced())
            }
        }
        if needsPhoto {
            Section {
                if let photoImage {
                    Image(uiImage: photoImage)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 180)
                        .frame(maxWidth: .infinity)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            if isUploading {
                                ProgressView()
                                    .padding(8)
                                    .background(.regularMaterial, in: .circle)
                                    .padding(8)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
                // 成对操作并排
                HStack(spacing: 12) {
                    Button {
                        showCamera = true
                    } label: {
                        buttonLabel("拍照", icon: "camera")
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        buttonLabel("相册", icon: "photo.on.rectangle")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isUploading)
            } header: {
                Text("拍照")
            } footer: {
                uploadStatus(unit: "张")
            }
        }
        if needsAttachment {
            Section {
                Button {
                    showFileImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "paperclip")
                            .frame(width: 24)
                        if let attachmentName {
                            Text(verbatim: attachmentName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("选择附件")
                        }
                        Spacer(minLength: 0)
                        if isUploading { ProgressView() }
                    }
                }
                .disabled(isUploading)
            } header: {
                Text("附件")
            } footer: {
                uploadStatus(unit: "个")
            }
        }
        if needsLocation {
            Section {
                if !info.signPlcae.isEmpty {
                    CcylInfoRow("当前位置", icon: "location.fill", value: info.signPlcae)
                }
                Button {
                    Task { await locate() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "location")
                            .frame(width: 24)
                        Text(info.signPlcae.isEmpty ? "获取当前位置" : "重新定位")
                        Spacer(minLength: 0)
                        if isLocating { ProgressView() }
                    }
                }
                .disabled(isLocating)
            } header: {
                Text("位置")
            }
        }
        if needsScan {
            Section {
                TextField("输入二维码内容", text: $qrContent)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("扫码签到")
            } footer: {
                Text("现场扫码得到的内容可从组织方获取后手动输入。")
            }
        }
    }

    private func buttonLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func uploadStatus(unit: LocalizedStringKey) -> some View {
        if isUploading {
            Text("上传中…")
        } else if uploadedCount > 0 {
            Text("已上传 \(uploadedCount) \(Text(unit))")
                .foregroundStyle(.green)
        }
    }

    private var canSubmit: Bool {
        if needsCaptcha { return !captchaText.isEmpty }
        if needsPhoto { return uploadedCount > 0 && (!needsLocation || info?.signPlcae.isEmpty == false) }
        if needsAttachment { return uploadedCount > 0 }
        if needsLocation { return info?.signPlcae.isEmpty == false }
        return !qrContent.isEmpty
    }

    private var hint: LocalizedStringKey? {
        if needsCaptcha { return "请输入验证码" }
        if needsPhoto && uploadedCount == 0 { return "请拍照并上传" }
        if needsAttachment && uploadedCount == 0 { return "请选择并上传附件" }
        if needsLocation && info?.signPlcae.isEmpty != false { return "请获取位置" }
        if needsScan { return "请输入二维码内容" }
        return nil
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            info = try await api.getSignInActivityInfo(id: signId, qdType: qdType)
            uploadedCount = info?.fileList.count ?? 0
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func uploadPhoto(_ image: UIImage) async {
        guard let info, !info.serviceUploadUrl.isEmpty else {
            resultMessage = "上传端点缺失（ServiceUploadUrl）"
            return
        }
        // 与 H5 一致：压到 ~1280px、JPEG 0.5，data URL 提交
        let resized = image.resizedMaxDimension(1280)
        guard let data = resized.jpegData(compressionQuality: 0.5) else { return }
        let dataUrl = "data:image/jpeg;base64,\(data.base64EncodedString())"
        isUploading = true
        defer { isUploading = false }
        do {
            let address = try await api.uploadSignFile(uploadUrl: info.serviceUploadUrl, dataUrl: dataUrl)
            self.info?.appendFile(address: address)
            uploadedCount += 1
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "上传失败"
        }
    }

    private func uploadAttachment(_ data: Data, name: String) async {
        guard let info, !info.serviceUploadUrl.isEmpty else {
            resultMessage = "上传端点缺失（ServiceUploadUrl）"
            return
        }
        let ext = (name as NSString).pathExtension.lowercased()
        let mime = ["jpg": "jpeg", "jpeg": "jpeg", "png": "png", "pdf": "pdf"][ext] ?? "octet-stream"
        let dataUrl = "data:application/\(mime);base64,\(data.base64EncodedString())"
        isUploading = true
        defer { isUploading = false }
        do {
            let address = try await api.uploadSignFile(uploadUrl: info.serviceUploadUrl, dataUrl: dataUrl)
            self.info?.appendFile(address: address)
            uploadedCount += 1
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "上传失败"
        }
    }

    private func locate() async {
        isLocating = true
        defer { isLocating = false }
        do {
            let location = try await QeLocationFetcher.shared.requestOnce()
            guard var info else { return }
            // 服务端反查：坐标 → 规范化签到地址（与 H5 同一链路）
            let fixed = try await api.getActivityLocation(id: info.id, lng: location.coordinate.longitude, lat: location.coordinate.latitude)
            info.setLocation(lat: fixed.lat, lng: fixed.lng, place: fixed.addr)
            self.info = info
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "定位失败"
        }
    }

    private func submit() async {
        guard var info else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        if needsCaptcha { info.qdParam = captchaText }
        if needsScan { info.content = qrContent }
        do {
            let model = try info.serialized()
            let result = try await api.saveStuActivitySign(model: model)
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? "提交成功" : "提交失败") : result.errmsg
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 历年综测报告（学年列表）

struct QeReportPage: View {
    let api: QeApiService

    @State private var items: [QeReportYearItem] = []
    @State private var yearOptions: [QeFilterOption] = []
    @State private var yearTime = ""
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?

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
        .qeRefreshable { await load() }
        .overlay {
            QeStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: "暂无综测报告",
                emptyIcon: "doc.text"
            ) { Task { await load() } }
        }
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
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let result = try await api.getEvaluationReportList(yearTime: yearTime)
            items = result.page.items.sorted { $0.yearTime > $1.yearTime }
            if yearOptions.isEmpty { yearOptions = result.yearTime }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

/// 学年筛选挂在导航标题菜单上（无选项时不显示菜单箭头）
private struct QeYearTitleMenu: ViewModifier {
    let options: [QeFilterOption]
    @Binding var selection: String

    func body(content: Content) -> some View {
        if options.isEmpty {
            content
        } else {
            content.toolbarTitleMenu {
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
        .qeRefreshable { await load() }
        .overlay {
            if order == nil {
                QeStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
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
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? "已确认" : "确认失败") : result.errmsg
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
            // 同活动列表：分段控件放列表首行，避免与下拉刷新指示器重叠
            Section {
                QeSegmentedRow {
                    Picker("维度", selection: $selectedTab) {
                        ForEach(Self.tabs) { Text(verbatim: $0.title).tag($0) }
                    }
                }
            }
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
        // 首行是分段控件，收紧分组列表默认的顶部留白
        .contentMargins(.top, 8, for: .scrollContent)
        .qeRefreshable {
            // 刷新期间保留旧内容（先清空会让列表塌缩、刷新指示器下的内容跳动）
            await load(selectedTab, force: true)
        }
        .overlay {
            contentState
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
                Text(selectedTab.scoreIndex == nil ? "学业成绩" : "\(selectedTab.title)成绩")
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

// MARK: - 共用组件

/// 课程成绩行：课程名 + 类型/学分/绩点，右侧成绩（不及格标红）
struct QeCourseScoreRow: View {
    let course: QeCourseScore

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.courseName)
                    .font(.subheadline.weight(.medium))
                Text(verbatim: meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(verbatim: course.score.isEmpty ? "-" : course.score)
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(isFailing ? Color.red : Color.primary)
        }
        .padding(.vertical, 1)
    }

    private var meta: String {
        var parts: [String] = []
        if !course.courseTypeName.isEmpty { parts.append(course.courseTypeName) }
        if !course.credit.isEmpty { parts.append(String(localized: "\(course.credit) 学分")) }
        if !course.gradePoint.isEmpty { parts.append(String(localized: "绩点 \(course.gradePoint)")) }
        if !course.makeupScore.isEmpty { parts.append(String(localized: "补考 \(course.makeupScore)")) }
        return parts.joined(separator: " · ")
    }

    private var isFailing: Bool {
        guard let value = Double(course.score) else { return false }
        return value < 60
    }
}

/// 大数字统计格（与成绩页统计同一视觉语言）
struct QeStatCell: View {
    let title: LocalizedStringKey
    let value: String
    var highlight: Color? = nil
    var font: Font = .title3.bold()

    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: display)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(highlight ?? Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var display: String {
        let trimmed = QeScoreText.trimmed(value)
        return trimmed.isEmpty ? "-" : trimmed
    }
}

/// 列表卡片元信息行：固定宽度小图标 + 单行文字
/// （不用 Label：List 行内复合布局里 Label 图标会被放大、错位）
struct QeMetaLine: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .frame(width: 14)
            Text(verbatim: text)
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// 小胶囊徽标
struct QeBadge: View {
    private let text: Text
    let tint: Color

    init(text: LocalizedStringKey, tint: Color) {
        self.text = Text(text)
        self.tint = tint
    }

    init(verbatim: String, tint: Color) {
        self.text = Text(verbatim: verbatim)
        self.tint = tint
    }

    var body: some View {
        text
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: .capsule)
            .foregroundStyle(tint)
    }
}

/// 下拉刷新 + 刷新后重建 List。下拉/刷新期间若列表内容变化（如刚切页签的数据恰在
/// 下拉时落地、刷新后条数变化、并行加载的分区落地），系统刷新控件收回时把顶部 inset
/// 多减一个指示器高度，列表「顶部」永久上移、首行被压到导航栏下；scrollTo(edge: .top)
/// 也救不回（顶部本身已错，iOS 27 实测）。指示器收回后重建 List，换一个 inset 正确的
/// 滚动视图（刷新后本就停在顶部，重建无可见跳变）。须紧跟在 List 的样式修饰符之后使用，
/// 使 `.id` 只作用于 List 本身
private struct QeRefreshableList: ViewModifier {
    let action: @Sendable () async -> Void
    @State private var generation = 0

    func body(content: Content) -> some View {
        content
            .id(generation)
            .refreshable {
                await action()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    generation += 1
                }
            }
    }
}

extension View {
    func qeRefreshable(_ action: @escaping @Sendable () async -> Void) -> some View {
        modifier(QeRefreshableList(action: action))
    }
}

/// 列表首行的分段控件：透明行背景、与分组卡片左右对齐
struct QeSegmentedRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .pickerStyle(.segmented)
            .labelsHidden()
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }
}

/// 页面状态覆盖层：失败 → 加载中 → 空态（有数据时不显示）
struct QeStateOverlay: View {
    var isLoading: Bool
    var errorMessage: String?
    var isEmpty = false
    var loadingTitle: LocalizedStringKey = "加载中…"
    var emptyTitle: LocalizedStringKey = "暂无数据"
    var emptyIcon = "tray"
    var emptyDescription: LocalizedStringKey? = nil
    var searchText = ""
    /// 列表本身为空时需不透明底色（空 List 不画分组底色）；列表有固定行时传 false
    var opaque = true
    let retry: () -> Void

    /// 有数据时不渲染任何东西（否则下面的背景会整页盖住列表）
    private var isShowing: Bool {
        errorMessage != nil || isLoading || isEmpty
    }

    var body: some View {
        // 空 List 不绘制分组底色：状态视图自带同色背景，与有数据时观感一致。
        // 背景只能挂在「确实在显示」的分支上：对可空内容直接加 frame/background
        // 会渲染出整页底色，把列表盖住
        if isShowing {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(opaque ? Color(.systemGroupedBackground) : Color.clear)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("重试", action: retry)
                    .buttonStyle(.borderedProminent)
            }
        } else if isLoading {
            ProgressView(loadingTitle)
        } else if isEmpty {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: emptyIcon)
                } description: {
                    if let emptyDescription { Text(emptyDescription) }
                }
            }
        }
    }
}

// MARK: - 定位/相机辅助

/// 一次性定位（CLLocationManager 包装；超时 10s）
@MainActor
final class QeLocationFetcher: NSObject, CLLocationManagerDelegate {

    static let shared = QeLocationFetcher()

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestOnce() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let status = self.manager.authorizationStatus
            switch status {
            case .notDetermined:
                self.manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                continuation.resume(throwing: SCUError.service("定位权限被拒绝，请到系统设置中开启"))
                self.continuation = nil
                return
            default:
                break
            }
            self.manager.requestLocation()
            // 超时兜底
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(throwing: SCUError.service("定位超时，请重试"))
                }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                if self.continuation != nil { self.manager.requestLocation() }
            case .denied, .restricted:
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(throwing: SCUError.service("定位权限被拒绝，请到系统设置中开启"))
                }
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else { return }
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: location)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(throwing: SCUError.service("定位失败: \(error.localizedDescription)"))
            }
        }
    }
}

/// 相机拍照（模拟器无相机时调用方应只展示相册入口）
struct QeCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
        } else {
            picker.sourceType = .photoLibrary
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: QeCameraPicker
        init(_ parent: QeCameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - 图片压缩辅助（对齐 H5 $compress：超过 ~1MB 缩放 + JPEG 0.5）

extension UIImage {
    func resizedMaxDimension(_ maxDimension: CGFloat) -> UIImage {
        let largest = max(size.width, size.height)
        guard largest > maxDimension, largest > 0 else { return self }
        let scaleFactor = maxDimension / largest
        let newSize = CGSize(width: size.width * scaleFactor, height: size.height * scaleFactor)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
