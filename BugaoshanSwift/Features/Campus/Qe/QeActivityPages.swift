import SwiftUI

// MARK: - 活动列表（状态分段 / 五育与学期筛选 / 搜索 / 自动翻页）

struct QeActivitiesPage: View {
    let api: QeApiService
    /// 某个活动的报名状态变了（首页据此重算五育统计）
    var onParticipationChange: (@MainActor () -> Void)?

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

    init(
        api: QeApiService,
        initialStatus: QeActivityListStatus = .available,
        onParticipationChange: (@MainActor () -> Void)? = nil
    ) {
        self.api = api
        self.onParticipationChange = onParticipationChange
        _status = State(initialValue: initialStatus)
    }

    private var isFiltering: Bool { fiveEdu != nil || !yearTime.isEmpty }

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    NavigationLink {
                        QeActivityDetailPage(api: api, activityId: item.id) { signedUp in
                            setSignedUp(signedUp, id: item.id)
                        }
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
        .overlay {
            ListStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: status == .available ? "暂无可参与的活动" : "暂无已参与的活动",
                emptyIcon: "calendar.badge.exclamationmark",
                searchText: searchText
            ) { Task { await reload() } }
        }
        .listRefreshable { await reload() }
        // 分段控件属于顶栏（原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            Picker("状态", selection: $status) {
                Text("可参与").tag(QeActivityListStatus.available)
                Text("已参与").tag(QeActivityListStatus.participated)
            }
            .pickerStyle(.segmented)
            .selectionFeedback(trigger: status)
            .labelsHidden()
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
                    Text(LocalizedStringKey(type.label)).tag(Optional(type))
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
        if let fiveEdu { parts.append(String(localized: String.LocalizationValue(fiveEdu.label))) }
        if let year = yearOptions.first(where: { $0.value == yearTime }) { parts.append(year.text) }
        parts.append(String(localized: "共 \(totalItems) 项"))
        return parts.joined(separator: " · ")
    }

    /// 详情页报来的报名状态写回对应行。只改状态、不增删行（「已参与」里取消了的也留到下次刷新）：
    /// 详情页压在这一行上时把行移走，推出它的 NavigationLink 随之消失，详情页会被弹回
    private func setSignedUp(_ signedUp: Bool, id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].isSignedUp != signedUp else { return }
        items[index].signStatus = signedUp ? "1" : "0"
        onParticipationChange?()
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
    /// 某个活动的报名状态变了（首页据此重算五育统计）
    var onParticipationChange: (@MainActor () -> Void)?

    /// 列表行：加载时已报名的活动。之后在详情页取消报名只改该行状态，等本页再次出现才移走：
    /// 详情页压在这一行上时把行移走，推出它的 NavigationLink 随之消失，详情页会被弹回
    @State private var items: [QeActivityItem]
    @State private var errorMessage: String?

    init(
        api: QeApiService,
        academicYear: String,
        items: [QeActivityItem],
        onParticipationChange: (@MainActor () -> Void)? = nil
    ) {
        self.api = api
        self.academicYear = academicYear
        self.onParticipationChange = onParticipationChange
        _items = State(initialValue: items.filter(\.isSignedUp))
    }

    var body: some View {
        List {
            ForEach(QeFiveEduType.allCases) { type in
                let rows = items.filter { $0.fiveEduType == type }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { item in
                            NavigationLink {
                                QeActivityDetailPage(api: api, activityId: item.id) { signedUp in
                                    setSignedUp(signedUp, id: item.id)
                                }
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
        .overlay {
            ListStateOverlay(
                isLoading: false,
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: "本学年暂无已参与活动",
                emptyIcon: "calendar"
            ) { Task { await reload() } }
        }
        .listRefreshable { await reload() }
        .navigationTitle(academicYear)
        .navigationBarTitleDisplayMode(.inline)
        // 从详情页返回：取消了报名的不再属于「已参与」
        .onAppear {
            items.removeAll { !$0.isSignedUp }
        }
    }

    private func setSignedUp(_ signedUp: Bool, id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].isSignedUp != signedUp else { return }
        items[index].signStatus = signedUp ? "1" : "0"
        onParticipationChange?()
    }

    private func sectionHeader(_ type: QeFiveEduType, _ rows: [QeActivityItem]) -> some View {
        let counted = rows.filter(\.countsTowardQe).count
        let incomplete = rows.filter { $0.isSignedUp && !$0.countsTowardQe }.count
        return HStack {
            Text(LocalizedStringKey(type.label))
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
            items = try await api.getAllParticipatedActivities().filter { $0.academicYear == academicYear && $0.isSignedUp }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 活动详情 + 报名/取消报名

struct QeActivityDetailPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    let api: QeApiService
    let activityId: String
    /// 报名状态有了新结果就告知上一页（进页加载、报名/取消成功、刷新后都报）：列表行就地更新，
    /// 返回时不必再下拉刷新
    var onSignUpChange: (@MainActor (_ signedUp: Bool) -> Void)? = nil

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
        .overlay {
            if detail == nil {
                ListStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .listRefreshable { await load() }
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
            let loaded = try await api.getActivityDetail(id: activityId)
            detail = loaded
            onSignUpChange?(loaded.isSignedUp)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    /// 报名/取消成功后：先按结果改本页与上一页（随后的重新加载失败时也不会停在旧状态），
    /// 再请守护服务器尽快重查，签到提醒随之增删，不必等下一轮定时查询
    private func applySucceeded(signedUp: Bool) {
        detail?.signStatus = signedUp ? "1" : "0"
        onSignUpChange?(signedUp)
        let guardian = environment.guardian
        Task { await guardian.refreshQeReminders() }
    }

    private func submitApply(userRole: String) async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.saveApplyActivity(actionId: id, userRole: userRole)
            Haptics.outcome(result.isSuccess)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? String(localized: "报名成功") : result.errmsg) : result.errmsg
            if result.isSuccess {
                applySucceeded(signedUp: true)
            }
            await load()
        } catch {
            Haptics.failure()
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func submitCancel() async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.cancelApply(actionId: id)
            Haptics.outcome(result.isSuccess)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? String(localized: "已取消报名") : result.errmsg) : result.errmsg
            if result.isSuccess {
                applySucceeded(signedUp: false)
            }
            await load()
        } catch {
            Haptics.failure()
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}
