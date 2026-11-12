import SwiftUI
import PhotosUI
import Combine

/// 宿舍报修页（对应 repair_page.dart）：提交报修 / 我的工单 双 Tab
struct RepairPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var tab = 0
    // 两个 tab 的状态提升到页面：共用一个 Form 按 tab 换分区，切走再切回不丢表单
    @StateObject private var submitForm = RepairSubmitModel()
    @StateObject private var ticketList = RepairTicketsModel()

    private var api: ZhhqApiService {
        ZhhqApiService(auth: environment.zhhqAuth)
    }

    var body: some View {
        // 两个 tab 共用同一个 Form（按 tab 切换分区），状态由页面持有
        Form {
            if tab == 0 {
                RepairSubmitSections(model: submitForm)
            } else {
                RepairTicketSections(model: ticketList)
            }
        }
        .overlay {
            if tab == 1 {
                ticketsOverlay
            }
        }
        .listRefreshable { await refresh() }
        // 分段控件属于顶栏（原生 safeAreaBar），挂在 Form 外、不随 tab 重建（胶囊滑动动画
        // 完整）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            Picker("模式", selection: $tab) {
                Text("提交报修").tag(0)
                Text("我的工单").tag(1)
            }
            .pickerStyle(.segmented)
            .selectionFeedback(trigger: tab)
            .labelsHidden()
        }
        .toolbar {
            if tab == 0 {
                ToolbarItem(placement: .confirmationAction) {
                    // 只在提交时转圈：下拉刷新地址/区域时按钮不变成第二个转圈
                    if submitForm.isSubmitting {
                        ProgressView()
                    } else {
                        Button("提交") {
                            Task { await submitForm.submit(api: api) }
                        }
                        .disabled(!submitForm.canSubmit || submitForm.isLoading)
                    }
                }
            }
        }
        .navigationTitle("宿舍报修")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadIfNeeded()
        }
        .onScuSignIn {
            if ticketList.needsLogin { await loadTickets() }
        }
        .onChange(of: tab) {
            Task { await loadIfNeeded() }
        }
        .onChange(of: submitForm.pickedItems) { _, items in
            Task { await submitForm.uploadImages(items, api: api) }
        }
        .onChange(of: submitForm.selectedAreaId) {
            Task { await submitForm.loadProjectsForSelectedArea(api: api) }
        }
    }

    /// 我的工单：未登录 / 首次加载 / 失败 / 空态
    @ViewBuilder
    private var ticketsOverlay: some View {
        if ticketList.needsLogin {
            ScuLoginRequiredView()
        } else {
            ListStateOverlay(
                isLoading: ticketList.tickets.isEmpty && (!ticketList.hasLoaded || ticketList.isLoading),
                errorMessage: ticketList.tickets.isEmpty ? ticketList.errorMessage : nil,
                isEmpty: ticketList.tickets.isEmpty,
                emptyTitle: "暂无工单",
                emptyIcon: "wrench.and.screwdriver"
            ) { Task { await loadTickets() } }
        }
    }

    /// 进入页面/切换 tab：当前 tab 尚无数据时加载
    private func loadIfNeeded() async {
        if tab == 0 {
            guard submitForm.addresses.isEmpty, !submitForm.isLoading else { return }
            await submitForm.loadInitial(api: api)
        } else {
            guard ticketList.tickets.isEmpty, !ticketList.isLoading else { return }
            await loadTickets()
        }
    }

    private func refresh() async {
        if tab == 0 {
            await submitForm.loadInitial(api: api)
        } else {
            await loadTickets()
        }
    }

    private func loadTickets() async {
        await ticketList.load(api: api, environment: environment)
    }
}

// MARK: - 提交报修

/// 提交报修表单状态（RepairPage 持有）
@MainActor
final class RepairSubmitModel: ObservableObject {
    @Published var addresses: [RepairAddress] = []
    @Published var areas: [RepairAreaNode] = []
    @Published var projectsByArea: [String: [RepairProject]] = [:]
    @Published var selectedAddressId = ""
    @Published var selectedAreaId = ""
    @Published var selectedProjectId = ""
    @Published var faultDescription = ""
    @Published var phone = ""
    @Published var bookDates: [String] = []
    @Published var bookDate = ""
    @Published var bookTimes: [String] = []
    @Published var bookTime = ""
    @Published var pickedItems: [PhotosPickerItem] = []
    @Published var uploadedPaths: [String] = []
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    var flatAreas: [RepairAreaNode] {
        areas.flatMap { [ $0 ] + $0.children }
    }

    var selectedAddress: RepairAddress? {
        addresses.first { $0.id == selectedAddressId }
    }

    var selectedArea: RepairAreaNode? {
        flatAreas.first { $0.id == selectedAreaId }
    }

    var leafProjects: [RepairProject] {
        guard let area = selectedArea else { return [] }
        return (projectsByArea[area.id] ?? []).flatMap { [$0] + $0.children }
    }

    var canSubmit: Bool {
        selectedAddress != nil && selectedArea != nil && !selectedProjectId.isEmpty
            && !faultDescription.isEmpty && !phone.isEmpty
    }

    func loadInitial(api: ZhhqApiService) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let addressesTask = api.fetchCommonAddresses()
            async let areasTask = api.fetchAreaTree()
            async let datesTask = api.fetchBookDates()
            let (loadedAddresses, loadedAreas, dates) = try await (addressesTask, areasTask, datesTask)
            addresses = loadedAddresses
            areas = loadedAreas
            bookDates = dates
            let preferred = loadedAddresses.first { $0.isCommon } ?? loadedAddresses.first
            selectedAddressId = preferred?.id ?? ""
            selectedAreaId = flatAreas.first { $0.id == preferred?.areaId }?.id ?? ""
            if phone.isEmpty {
                phone = selectedAddress?.phone ?? ""
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 选中区域后按需拉取其维修项目（已拉过的区域不重复请求）
    func loadProjectsForSelectedArea(api: ZhhqApiService) async {
        guard let area = selectedArea, projectsByArea[area.id] == nil else { return }
        projectsByArea[area.id] = (try? await api.fetchProjects(areaId: area.id)) ?? []
        selectedProjectId = ""
    }

    func uploadImages(_ items: [PhotosPickerItem], api: ZhhqApiService) async {
        for item in items.prefix(3) {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            if let path = try? await api.uploadImage(
                data: data, mimeType: "image/jpeg", fileName: "photo.jpg") {
                uploadedPaths.append(path)
            }
        }
    }

    func submit(api: ZhhqApiService) async {
        guard let address = selectedAddress, let area = selectedArea,
              let project = leafProjects.first(where: { $0.value == selectedProjectId }) else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            // 受理部门预取（可失败——后端兜底）
            let dept = try await api.fetchAcceptDept(areaId: area.id, projectId: project.value)
            var payload: [String: Any] = [
                "areaId": area.id,
                "areaName": address.areaName,
                "addressDetail": address.addressDetail,
                "phone": phone,
                "projectId": project.value,
                "projectName": project.label,
                "content": faultDescription,
                "systemCode": "newRepair",
            ]
            if let dept {
                payload["acceptDeptId"] = dept.deptId
                payload["acceptDeptName"] = dept.deptName
                payload["payName"] = dept.payName
            }
            if !bookDate.isEmpty {
                payload["bookDate"] = bookDate
                payload["bookTime"] = bookTime
            }
            if !uploadedPaths.isEmpty {
                payload["resourcesVOS"] = uploadedPaths.map { ["fileUrl": $0] }
            }
            try await api.submitTicket(payload: payload)
            Haptics.success()
            successMessage = String(localized: "提交成功")
            faultDescription = ""
            uploadedPaths = []
            pickedItems = []
        } catch {
            Haptics.failure()
            errorMessage = error.localizedDescription
        }
    }
}

/// 提交报修的表单分区（嵌在 RepairPage 的 Form 里）
private struct RepairSubmitSections: View {
    @ObservedObject var model: RepairSubmitModel

    var body: some View {
        addressSection
        projectSection
        descriptionSection
        bookTimeSection
        imageSection
        messageSection
    }

    @ViewBuilder
    private var addressSection: some View {
        Section("报修地址") {
            if model.addresses.isEmpty {
                addressPlaceholder
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Picker("地址", selection: $model.selectedAddressId) {
                    ForEach(model.addresses) { address in
                        Text(address.displayName).tag(address.id)
                    }
                }
            }
            // 联系电话默认取所选地址登记的号码，与地址同组
            LabeledContent("联系电话") {
                TextField("联系电话", text: $model.phone)
                    .keyboardType(.phonePad)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var addressPlaceholder: Text {
        if model.isLoading { return Text("加载中…") }
        if let errorMessage = model.errorMessage { return Text(verbatim: errorMessage) }
        return Text("暂无常用地址，请下拉刷新")
    }

    private var projectSection: some View {
        Section("维修项目") {
            Picker("区域", selection: $model.selectedAreaId) {
                Text("请选择").tag("")
                ForEach(model.flatAreas) { area in
                    Text(area.fullName).tag(area.id)
                }
            }
            Picker("项目", selection: $model.selectedProjectId) {
                Text("请选择").tag("")
                ForEach(model.leafProjects) { project in
                    Text(project.label).tag(project.value)
                }
            }
            .disabled(model.selectedAreaId.isEmpty)
        }
    }

    private var descriptionSection: some View {
        Section("故障描述") {
            TextField("请描述故障详细情况，便于维修师傅携带工具", text: $model.faultDescription, axis: .vertical)
                .lineLimit(4, reservesSpace: true)
        }
    }

    private var bookTimeSection: some View {
        Section("预约时间") {
            Picker("日期", selection: $model.bookDate) {
                Text("不预约").tag("")
                ForEach(model.bookDates, id: \.self) { date in
                    Text(date).tag(date)
                }
            }
            Picker("时段", selection: $model.bookTime) {
                Text("不限").tag("")
                ForEach(model.bookTimes, id: \.self) { time in
                    Text(time).tag(time)
                }
            }
            .disabled(model.bookDate.isEmpty)
        }
    }

    private var imageSection: some View {
        Section("图片（最多 3 张）") {
            PhotosPicker(selection: $model.pickedItems, maxSelectionCount: 3, matching: .images) {
                Label("选择图片", systemImage: "photo.on.rectangle")
            }
            if !model.uploadedPaths.isEmpty {
                Text("已上传 \(model.uploadedPaths.count) 张")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var messageSection: some View {
        if let errorMessage = model.errorMessage {
            Section {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        if let successMessage = model.successMessage {
            Section {
                Label(successMessage, systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            }
        }
    }
}

// MARK: - 我的工单

/// 我的工单列表状态（RepairPage 持有）
@MainActor
final class RepairTicketsModel: ObservableObject {
    @Published var tickets: [RepairTicket] = []
    @Published var isLoading = false
    @Published var hasLoaded = false
    @Published var needsLogin = false
    @Published var errorMessage: String?

    func load(api: ZhhqApiService, environment: AppEnvironment) async {
        guard await environment.scuSessionReady() else {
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
            // userId 从常用地址取（getCommonAddress 返回带 userId）
            let addresses = try await api.fetchCommonAddresses()
            let userId = addresses.first?.userId ?? ""
            tickets = try await api.fetchMyTickets(userId: userId)
            errorMessage = nil
        } catch {
            // 统一认证仍可用（后勤 SSO 被拒等）时显示错误、可重试，不写「未登录」
            if await environment.isSignedOut(after: error) {
                needsLogin = true
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 我的工单分区（嵌在 RepairPage 的 Form 里；加载/空态由页面覆盖层负责）
private struct RepairTicketSections: View {
    @ObservedObject var model: RepairTicketsModel

    var body: some View {
        if !model.needsLogin {
            Section {
                ForEach(model.tickets) { ticket in
                    NavigationLink {
                        RepairDetailPage(ticketId: ticket.activeId)
                    } label: {
                        ticketRow(ticket)
                    }
                }
            }
        }
    }

    private func ticketRow(_ ticket: RepairTicket) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                (ticket.projectName.isEmpty ? Text("报修工单") : Text(verbatim: ticket.projectName))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(ticket.status)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(statusColor(ticket.status).opacity(0.12), in: Capsule())
                    .foregroundStyle(statusColor(ticket.status))
            }
            if !ticket.content.isEmpty {
                Text(ticket.content)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(ticket.activeTime.isEmpty
                 ? timestampText(ticket.createTime)
                 : ticket.activeTime)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "已关闭": return .gray
        case "待完工", "待处理": return .orange
        case "待评价": return .blue
        case "已撤回": return .red
        default: return .secondary
        }
    }

    private func timestampText(_ millis: Int) -> String {
        guard millis > 0 else { return "" }
        return BeijingTime.format(Date(timeIntervalSince1970: Double(millis) / 1000), pattern: "yyyy-MM-dd HH:mm")
    }
}

// MARK: - 工单详情（时间线 + 撤回/评价）

struct RepairDetailPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    let ticketId: String

    @State private var detail: RepairTicketDetail?
    /// 初值 true：首次查询前显示加载中，而不是先闪一帧「暂无数据」
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var canWithdraw = false
    @State private var showWithdrawConfirm = false
    @State private var evaluateProjects: [RepairEvaluateProject] = []
    @State private var showEvaluate = false
    @State private var evaluateContent = ""

    private var api: ZhhqApiService {
        ZhhqApiService(auth: environment.zhhqAuth)
    }

    var body: some View {
        Group {
            if let detail {
                List {
                    Section("工单信息") {
                        infoRow("报修编号", detail.serialNumber)
                        infoRow("项目", detail.projectName)
                        infoRow("状态", detail.status)
                        infoRow("区域", detail.areaName)
                        if !detail.address.isEmpty {
                            infoRow("地址", detail.address)
                        }
                        infoRow("受理部门", detail.acceptDeptName)
                        if !detail.bookTimeString.isEmpty {
                            infoRow("预约时间", detail.bookTimeString)
                        }
                        if !detail.content.isEmpty {
                            infoRow("描述", detail.content)
                        }
                    }
                    if !detail.logs.isEmpty {
                        Section("处理进度") {
                            ForEach(detail.logs) { log in
                                HStack(alignment: .top, spacing: 12) {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 8, height: 8)
                                        .padding(.top, 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(log.statusName)
                                            .font(.subheadline.weight(.medium))
                                        if !log.content.isEmpty {
                                            Text(log.content)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if log.createTime > 0 {
                                            Text(BeijingTime.format(
                                                Date(timeIntervalSince1970: Double(log.createTime) / 1000),
                                                pattern: "yyyy-MM-dd HH:mm"))
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    Section {
                        if canWithdraw {
                            Button(role: .destructive) {
                                showWithdrawConfirm = true
                            } label: {
                                Label("撤回工单", systemImage: "arrow.uturn.backward")
                            }
                            // 挂在按钮上，气泡从按钮弹出
                            .confirmationDialog("撤回该工单？", isPresented: $showWithdrawConfirm, titleVisibility: .visible) {
                                Button("撤回", role: .destructive) {
                                    Task {
                                        try? await api.withdrawTicket(id: ticketId)
                                        await load()
                                    }
                                }
                            }
                        }
                        if detail.canEvaluate {
                            Button {
                                Task { await openEvaluate() }
                            } label: {
                                Label("评价", systemImage: "star")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else if isLoading {
                // 非列表状态都铺分组底色：白底加载页换成灰底列表时会白闪一下
                ProgressView("加载中…")
                    .stateOverlayBackground()
            } else if let errorMessage {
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
            } else {
                // 兜底：detail 为空且无错误时不留纯空白页
                ContentUnavailableView("暂无数据", systemImage: "doc.questionmark")
                    .stateOverlayBackground()
            }
        }
        .navigationTitle("工单详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
        .sheet(isPresented: $showEvaluate) {
            NavigationStack {
                Form {
                    ForEach($evaluateProjects) { $project in
                        HStack {
                            Text(project.name)
                            Spacer()
                            Stepper("评分 \(project.star)", value: $project.star, in: 1...5)
                                .labelsHidden()
                            Text("\(project.star) 星")
                                .monospacedDigit()
                        }
                    }
                    Section("评价内容") {
                        TextEditor(text: $evaluateContent)
                            .frame(minHeight: 80)
                    }
                    Section {
                        Button("提交评价") {
                            Task {
                                try? await api.submitEvaluation(
                                    projects: evaluateProjects,
                                    content: evaluateContent,
                                    repairId: detail?.finishedInfoRepairId ?? ""
                                )
                                showEvaluate = false
                                await load()
                            }
                        }
                    }
                }
                .navigationTitle("评价工单")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showEvaluate = false }
                    }
                }
            }
        }
    }

    private func infoRow(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            detail = try await api.fetchTicketDetail(id: ticketId)
            errorMessage = nil
            canWithdraw = (try? await api.fetchWithdrawAllowed(id: ticketId)) ?? false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openEvaluate() async {
        evaluateProjects = (try? await api.fetchEvaluateProjects()) ?? []
        evaluateContent = ""
        showEvaluate = true
    }
}
