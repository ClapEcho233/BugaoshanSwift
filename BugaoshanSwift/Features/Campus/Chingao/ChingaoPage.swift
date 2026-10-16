import SwiftUI

/// 校园跑（创高守护）：由自建守护服务器代为跑步并提交创高成绩，与电费守护共用服务器和配对令牌。
/// 结构同电费守护页——概览（当前/最近一次运动）→ 记录入口 → 创高账号 → 路线与场地 → 跑步参数 →
/// 定时 → 清空数据。配置是一份草稿，改动后底部通栏变成「保存配置」，否则是「开始跑步」
struct ChingaoPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        ChingaoPageContent(guardian: environment.guardian, scuUsername: environment.authBus.username)
    }
}

private struct ChingaoPageContent: View {
    @ObservedObject var guardian: GuardianManager
    let scuUsername: String?
    @StateObject private var model: ChingaoModel

    @State private var username = ""
    @State private var password = ""
    @State private var pending: Pending?
    @State private var actionError: String?
    @State private var failedRun: ChingaoRun?
    @State private var confirmStart = false
    @State private var confirmCancel = false
    @State private var confirmClear = false
    @State private var showMap = false

    init(guardian: GuardianManager, scuUsername: String?) {
        self.guardian = guardian
        self.scuUsername = scuUsername
        _model = StateObject(wrappedValue: ChingaoModel.live(guardian: guardian))
    }

    private var connected: Bool { model.isMock || guardian.loggedIn }
    private var status: ChingaoStatus? { model.status }
    private var activeRun: ChingaoRun? { status?.activeRun }

    var body: some View {
        Form {
            if connected, model.availability == .ready, let status {
                overviewSection(status)
                historySection(status)
                accountSection(status)
                routeSection(status)
                optionsSection
                scheduleSection(status)
                clearSection
            }
        }
        .overlay { gateOverlay }
        .navigationTitle("校园跑")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.isDraftDirty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("撤销修改", systemImage: "arrow.uturn.backward") {
                        model.discardDraft()
                    }
                    .disabled(pending != nil)
                }
            }
        }
        .safeAreaBar(edge: .bottom) { bottomBar }
        .refreshable {
            await model.load()
        }
        .task(id: connected) {
            guard connected else { return }
            await model.load()
            if username.isEmpty { username = scuUsername ?? "" }
        }
        // 有活动任务时轮询，状态变化（准备 → 跑步 → 提交 → 确认）重新计时
        .task(id: activeRun.map { "\($0.id)/\($0.state.rawValue)" }) {
            await model.pollWhileActive()
        }
        .navigationDestination(isPresented: $showMap) {
            if let route = model.selectedRoute {
                ChingaoMapPage(route: route, field: model.selectedField)
            }
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionError ?? "")
        }
        .alert("未能开始跑步", isPresented: .init(
            get: { failedRun != nil },
            set: { if !$0 { failedRun = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: failedRun?.error ?? "")
        }
        .animation(.default, value: model.isDraftDirty)
        .animation(.default, value: activeRun?.state)
    }

    // MARK: - 门：未连接 / 旧服务器 / 加载

    @ViewBuilder
    private var gateOverlay: some View {
        if !connected {
            ContentUnavailableView {
                Label("未连接守护服务器", systemImage: "server.rack")
            } description: {
                Text("校园跑由你自建的守护服务器代为执行，与电费守护共用同一台服务器。")
            } actions: {
                NavigationLink("连接服务器") {
                    GuardianSettingsPage()
                }
                .buttonStyle(.borderedProminent)
            }
            .stateOverlayBackground()
        } else {
            switch model.availability {
            case .loading:
                ProgressView()
                    .stateOverlayBackground()
            case .unsupported:
                ContentUnavailableView {
                    Label("服务器未提供校园跑", systemImage: "arrow.up.circle")
                } description: {
                    Text("请把守护服务器更新到最新镜像后重试。")
                } actions: {
                    Button("重试") { Task { await model.load() } }
                        .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            case .failed(let message):
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("重试") { Task { await model.load() } }
                        .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            case .ready:
                EmptyView()
            }
        }
    }

    // MARK: - 概览

    private func overviewSection(_ status: ChingaoStatus) -> some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(overview.tint.gradient)
                    Image(systemName: overview.symbol)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 50, height: 50)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(overview.title)
                        .font(.headline)
                    overviewDetail(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)

            if let run = activeRun {
                if run.state == .running, let begin = run.beginDate, let end = run.endDate {
                    runProgress(begin: begin, end: end)
                    Button(role: .destructive) {
                        confirmCancel = true
                    } label: {
                        ProgressButtonLabel(title: "取消本次运动", isLoading: pending == .cancel)
                    }
                    .disabled(pending != nil)
                    .confirmationDialog("取消本次运动？", isPresented: $confirmCancel, titleVisibility: .visible) {
                        Button("取消运动", role: .destructive) { cancel(run) }
                        Button("继续跑步", role: .cancel) {}
                    } message: {
                        Text("取消后不会提交这次成绩。")
                    }
                }
            } else if let latest = status.latestRun {
                NavigationLink {
                    ChingaoRunDetailPage(model: model, run: latest)
                } label: {
                    ChingaoRunRow(run: latest)
                }
            }

            if let error = model.refreshError {
                NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                    Text(verbatim: error)
                }
            }
        }
    }

    /// 跑步进度：已跑/剩余，每秒刷新（结束时刻由服务端给出，按绝对时刻计算）
    private func runProgress(begin: Date, end: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let total = max(1, end.timeIntervalSince(begin))
            let elapsed = min(total, max(0, context.date.timeIntervalSince(begin)))
            VStack(spacing: 6) {
                ProgressView(value: elapsed, total: total)
                    .tint(.green)
                HStack {
                    Text(verbatim: ChingaoFormat.clock(elapsed))
                    Spacer()
                    // 剩余向上取整：与已跑（向下取整）相加恰为总时长
                    Text("剩余 \(ChingaoFormat.clock((total - elapsed).rounded(.up)))")
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var overview: Overview {
        guard let status else { return .idle }
        if let run = status.activeRun {
            switch run.state {
            case .preparing: return .preparing
            case .running: return .running
            case .submitting: return .submitting
            default: return .verifying
            }
        }
        if !status.credentialsSet || !status.config.isConfigured { return .incomplete }
        if status.config.schedule.enabled, status.nextRunDate != nil { return .scheduled }
        return .idle
    }

    @ViewBuilder
    private func overviewDetail(_ status: ChingaoStatus) -> some View {
        switch overview {
        case .incomplete:
            if !status.credentialsSet && !status.config.isConfigured {
                Text("上传创高账号并保存跑步配置后即可开始")
            } else if !status.credentialsSet {
                Text("上传创高账号后即可开始")
            } else {
                Text("保存跑步配置后即可开始")
            }
        case .preparing:
            Text("正在登录创高、生成轨迹并申请运动")
        case .running:
            if let end = activeRun?.endDate {
                Text("预计 \(ChingaoFormat.time(end)) 提交成绩")
            }
        case .submitting:
            Text("正在向创高提交成绩与传感器数据")
        case .verifying:
            Text("已提交，正在运动列表中确认")
        case .scheduled:
            if let next = status.nextRunDate {
                Text("下次 \(ChingaoFormat.dateTime(next))")
            }
        case .idle:
            Text("可以手动开始，或开启定时自动跑步")
        }
    }

    // MARK: - 记录

    private func historySection(_ status: ChingaoStatus) -> some View {
        Section {
            NavigationLink {
                ChingaoRunsPage(model: model)
            } label: {
                Label("跑步任务", systemImage: "list.bullet.rectangle")
            }
            NavigationLink {
                ChingaoRecordsPage(model: model)
            } label: {
                Label("创高成绩", systemImage: "medal")
            }
            .disabled(!status.credentialsSet)
        } footer: {
            Text("跑步任务是服务器上的执行记录；创高成绩是创高 App 里的运动记录与学期统计。")
        }
    }

    // MARK: - 创高账号

    private func accountSection(_ status: ChingaoStatus) -> some View {
        Section {
            if status.credentialsSet {
                LabeledContent("账号") {
                    if let user = model.verifiedUser {
                        Text(verbatim: "\(user.xm) · \(user.xh)")
                    } else {
                        Text(verbatim: status.username)
                    }
                }
            } else {
                TextField("学号", text: $username, prompt: Text("创高账号（学号）"))
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
            }
            SecureField(
                "创高密码", text: $password,
                prompt: status.credentialsSet ? Text("输入新密码以更新") : Text("创高密码"))
                .textContentType(.password)
            Button {
                uploadCredentials(status)
            } label: {
                ProgressButtonLabel(
                    title: status.credentialsSet ? "更新密码" : "验证并保存",
                    isLoading: pending == .credentials)
            }
            .disabled(password.isEmpty || (!status.credentialsSet && username.trimmingCharacters(in: .whitespaces).isEmpty)
                      || pending != nil || activeRun != nil)
        } header: {
            StepHeader(title: "创高账号", badge: status.credentialsSet ? .done("已验证") : .todo("未上传"))
        } footer: {
            if activeRun != nil {
                Text("跑步进行中，暂时不能修改账号。")
            } else {
                Text("创高 App 的独立账号，不是统一身份认证。服务器登录验证后加密保存；更换账号需先清空创高数据。")
            }
        }
    }

    // MARK: - 路线与场地

    private func routeSection(_ status: ChingaoStatus) -> some View {
        Section {
            fieldRow(status)
            NavigationLink {
                ChingaoRoutesPage(model: model)
            } label: {
                LabeledContent("路线") {
                    if let route = model.selectedRoute {
                        Text(verbatim: route.name)
                    } else if !model.draft.routeID.isEmpty && !model.routesLoaded {
                        ProgressView()
                    } else {
                        Text("未选择")
                    }
                }
            }
            if model.selectedRoute != nil || (model.selectedField?.boundaryPolygon.count ?? 0) >= 3 {
                ChingaoRouteMap(route: model.selectedRoute, field: model.selectedField)
                    // 换路线/场地时重建地图，使 .automatic 重新框住新内容
                    .id("\(model.draft.routeID)/\(model.draft.fieldID)")
                    .frame(height: 180)
                    .listRowInsets(EdgeInsets())
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if model.selectedRoute != nil { showMap = true }
                    }
                    .accessibilityLabel(Text("路线地图"))
                    .accessibilityAddTraits(.isButton)
            }
            if let route = model.selectedRoute, let field = model.selectedField {
                let outside = ChingaoGeo.pointsOutside(route: route, field: field)
                if outside > 0 {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text("路线有 \(outside) 个关键点在场地围栏外，开始时会被服务器拒绝。请检查场地与路线坐标系。")
                    }
                }
            }
        } header: {
            StepHeader(title: "路线与场地", badge: routeBadge(status))
        } footer: {
            if let field = model.selectedField {
                Text(fieldLimits(field))
            } else {
                Text("路线需位于场地围栏内：闭环路线循环绕圈，开放路线往返。")
            }
        }
    }

    @ViewBuilder
    private func fieldRow(_ status: ChingaoStatus) -> some View {
        if !status.credentialsSet {
            LabeledContent("运动场地") {
                Text("上传账号后可选")
            }
            .foregroundStyle(.secondary)
        } else if model.fields.isEmpty {
            LabeledContent("运动场地") {
                if model.fieldsLoading {
                    ProgressView()
                } else {
                    Button("重新加载") { Task { await model.loadFields() } }
                }
            }
            if let error = model.fieldsError {
                NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                    Text(verbatim: error)
                }
            }
        } else {
            Picker("运动场地", selection: $model.draft.fieldID) {
                if model.selectedField == nil {
                    Text("未选择").tag(model.draft.fieldID)
                }
                ForEach(model.fields) { field in
                    Text(verbatim: field.name).tag(field.id)
                }
            }
            .pickerStyle(.navigationLink)
        }
    }

    /// 江安校区：至少 3 公里、20 分钟，时速 1–17 km/h（场地没有时长要求时省略分钟）
    private func fieldLimits(_ field: ChingaoField) -> String {
        let km = ChingaoFormat.number(field.minDistanceKm, digits: 0...2)
        let low = ChingaoFormat.number(field.speedRange.lowerBound)
        let high = ChingaoFormat.number(field.speedRange.upperBound)
        if field.minMinutes > 0 {
            let minutes = ChingaoFormat.number(field.minMinutes)
            return String(localized: "\(field.name)：至少 \(km) 公里、\(minutes) 分钟，时速 \(low)–\(high) km/h。")
        }
        return String(localized: "\(field.name)：至少 \(km) 公里，时速 \(low)–\(high) km/h。")
    }

    private func routeBadge(_ status: ChingaoStatus) -> StepBadge? {
        if model.draft.routeID.isEmpty || model.draft.fieldID <= 0 { return .todo("未选择") }
        let saved = status.config
        if saved.routeID != model.draft.routeID || saved.fieldID != model.draft.fieldID { return .todo("未保存") }
        return .done("已保存")
    }

    // MARK: - 跑步参数

    private var optionsSection: some View {
        Section {
            Stepper(value: $model.draft.options.speedKmh, in: 4...20, step: 0.5) {
                LabeledContent("起步速度") {
                    Text("\(ChingaoFormat.number(model.draft.options.speedKmh)) km/h")
                }
            }
            Stepper(value: $model.draft.options.cadence, in: 120...220, step: 5) {
                LabeledContent("起步步频") {
                    Text("\(Int(model.draft.options.cadence)) 步/分")
                }
            }
            Stepper(value: durationMinutes, in: 1...120) {
                LabeledContent("时长") {
                    Text("\(durationMinutes.wrappedValue) 分钟")
                }
            }
            if let field = model.selectedField {
                let estimate = ChingaoEstimate.distanceMeters(options: model.draft.options, field: field, conservative: false)
                LabeledContent("预计里程") {
                    Text("约 \(ChingaoFormat.number(estimate / 1000, digits: 2...2)) 公里")
                }
                if let problem = ChingaoEstimate.problem(options: model.draft.options, field: field) {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text(verbatim: problem)
                    }
                }
            }
        } header: {
            Text("跑步参数")
        } footer: {
            Text("速度与步频会随时间逐渐衰减，实际里程低于按起步速度直接推算的结果。")
        }
    }

    /// 时长按分钟编辑（服务端要求偶数秒，整分钟恒满足）
    private var durationMinutes: Binding<Int> {
        Binding {
            max(1, model.draft.options.durationSeconds / 60)
        } set: {
            model.draft.options.durationSeconds = $0 * 60
        }
    }

    // MARK: - 定时

    private func scheduleSection(_ status: ChingaoStatus) -> some View {
        Section {
            Toggle("定时自动跑步", isOn: scheduleEnabled)
            if model.draft.schedule.enabled {
                DatePicker("开始时间", selection: scheduleTime, displayedComponents: .hourAndMinute)
                ChingaoWeekdayPicker(selection: $model.draft.schedule.weekdays)
                Toggle("限定日期范围", isOn: dateRangeEnabled)
                if dateRangeEnabled.wrappedValue {
                    DatePicker("开始", selection: scheduleDate(\.startDate), displayedComponents: .date)
                    DatePicker("结束", selection: scheduleDate(\.endDate), displayedComponents: .date)
                }
            }
        } header: {
            StepHeader(
                title: "定时",
                badge: status.config.schedule.enabled ? .done("已开启") : .off("未开启"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !model.isDraftDirty, status.config.schedule.enabled, let next = status.nextRunDate {
                    Text("下次自动开始：\(ChingaoFormat.dateTime(next))")
                }
                Text("按北京时间在所选日子的该时刻开始，每天最多一次，错过不补；修改配置不影响正在进行的跑步。")
            }
        }
    }

    private var scheduleEnabled: Binding<Bool> {
        Binding {
            model.draft.schedule.enabled
        } set: { enabled in
            var schedule = model.draft.schedule
            schedule.enabled = enabled
            // 首次打开给出可直接保存的默认值
            if enabled && schedule.time.isEmpty { schedule.time = "19:00" }
            if enabled && schedule.weekdays.isEmpty { schedule.weekdays = [1, 3, 5] }
            model.draft.schedule = schedule
        }
    }

    /// HH:mm（北京时间）↔ DatePicker：根视图已注入北京时区，取固定日期上的时分
    private var scheduleTime: Binding<Date> {
        Binding {
            let parts = model.draft.schedule.time.split(separator: ":").compactMap { Int($0) }
            let hour = parts.count == 2 ? parts[0] : 19
            let minute = parts.count == 2 ? parts[1] : 0
            return BeijingTime.date(year: 2026, month: 1, day: 1, hour: hour, minute: minute)
        } set: { date in
            let comps = BeijingTime.calendar.dateComponents([.hour, .minute], from: date)
            model.draft.schedule.time = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
        }
    }

    private var dateRangeEnabled: Binding<Bool> {
        Binding {
            model.draft.schedule.startDate != nil || model.draft.schedule.endDate != nil
        } set: { enabled in
            if enabled {
                let today = Date()
                model.draft.schedule.startDate = ScheduleConfig.formatDate(today)
                model.draft.schedule.endDate = ScheduleConfig.formatDate(
                    BeijingTime.calendar.date(byAdding: .day, value: 90, to: today) ?? today)
            } else {
                model.draft.schedule.startDate = nil
                model.draft.schedule.endDate = nil
            }
        }
    }

    private func scheduleDate(_ keyPath: WritableKeyPath<ChingaoConfig.Schedule, String?>) -> Binding<Date> {
        Binding {
            model.draft.schedule[keyPath: keyPath].flatMap(ScheduleConfig.parseDate) ?? Date()
        } set: {
            model.draft.schedule[keyPath: keyPath] = ScheduleConfig.formatDate($0)
        }
    }

    // MARK: - 清空

    private var clearSection: some View {
        Section {
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                ProgressButtonLabel(title: "清空创高数据", isLoading: pending == .clear)
            }
            .disabled(pending != nil)
            .confirmationDialog("清空服务器上的创高数据？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { clearAll() }
            } message: {
                Text("将删除创高账号、路线、配置与任务记录，进行中的跑步不再提交。电费守护不受影响，已提交到创高的成绩不会撤回。")
            }
        } footer: {
            Text("更换创高账号前需要先清空。")
        }
    }

    // MARK: - 底部通栏

    @ViewBuilder
    private var bottomBar: some View {
        if connected, model.availability == .ready, let status {
            if model.isDraftDirty {
                CcylPrimaryActionButton(isLoading: pending == .save, isDestructive: false) {
                    save()
                } label: {
                    Text("保存配置")
                }
                .disabled(model.draftBlockingProblem != nil || pending != nil)
            } else if status.activeRun == nil {
                CcylPrimaryActionButton(isLoading: pending == .start, isDestructive: false) {
                    confirmStart = true
                } label: {
                    Label("开始跑步", systemImage: "figure.run")
                }
                .disabled(!status.credentialsSet || !status.config.isConfigured || pending != nil)
                .confirmationDialog("现在开始跑步？", isPresented: $confirmStart, titleVisibility: .visible) {
                    Button("开始跑步") { start() }
                } message: {
                    Text(startMessage(status))
                }
            }
        }
    }

    private func startMessage(_ status: ChingaoStatus) -> String {
        let minutes = status.config.options.durationSeconds / 60
        let field = model.fields.first { $0.id == status.config.fieldID }?.name ?? String(localized: "所选场地")
        let route = model.routes.first { $0.id == status.config.routeID }?.name ?? String(localized: "所选路线")
        return String(localized: "服务器将按已保存的配置在「\(field)」沿「\(route)」跑 \(minutes) 分钟，跑满后自动提交成绩，提交前可以取消。")
    }

    // MARK: - 动作

    private func perform(_ action: Pending, _ work: @escaping () async throws -> Void) {
        pending = action
        Task {
            defer { pending = nil }
            do {
                try await work()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func uploadCredentials(_ status: ChingaoStatus) {
        let account = status.credentialsSet ? status.username : username.trimmingCharacters(in: .whitespaces)
        let secret = password
        perform(.credentials) {
            try await model.uploadCredentials(username: account, password: secret)
            password = ""
        }
    }

    private func save() {
        perform(.save) { try await model.saveDraft() }
    }

    private func start() {
        perform(.start) {
            let run = try await model.startRun()
            if run.state == .failed || run.state == .interrupted {
                failedRun = run
            }
        }
    }

    private func cancel(_ run: ChingaoRun) {
        perform(.cancel) { _ = try await model.cancel(run) }
    }

    private func clearAll() {
        perform(.clear) {
            try await model.clearAll()
            password = ""
        }
    }
}

// MARK: - 页面状态类型

private enum Pending {
    case credentials, save, start, cancel, clear
}

/// 概览头部
private enum Overview {
    case incomplete, preparing, running, submitting, verifying, scheduled, idle

    var title: LocalizedStringKey {
        switch self {
        case .incomplete: "尚未完成设置"
        case .preparing: "正在准备"
        case .running: "正在跑步"
        case .submitting: "正在提交成绩"
        case .verifying: "等待入库确认"
        case .scheduled: "定时已开启"
        case .idle: "准备就绪"
        }
    }

    var symbol: String {
        switch self {
        case .incomplete: "figure.run"
        case .preparing: "hourglass"
        case .running: "figure.run"
        case .submitting: "arrow.up"
        case .verifying: "magnifyingglass"
        case .scheduled: "alarm.fill"
        case .idle: "checkmark"
        }
    }

    var tint: Color {
        switch self {
        case .incomplete: .orange
        case .preparing, .submitting, .verifying: .blue
        case .running, .idle: .green
        case .scheduled: .accentColor
        }
    }
}
