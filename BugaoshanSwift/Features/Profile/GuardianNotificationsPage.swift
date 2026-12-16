import Combine
import SwiftUI

/// 守护 → 通知：所有提醒由守护服务器经用户自己的 Bark 推送（App 不发本地通知）。
/// 推送方式（Bark，子页配置）→ 电费守护 → 课程（上课提醒 + 提前时间 + 同步状态）→ 综测 → 校园跑。
/// 开关即改即存（整体 PUT 到服务器，失败回滚并提示）；设置保存在服务器，换设备也一致
struct GuardianNotificationsPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model: GuardianNotifyModel
    @State private var confirmAutoApply = false

    init(guardian: GuardianManager) {
        _model = StateObject(wrappedValue: GuardianNotifyModel(service: GuardianNotifyModel.service(guardian)))
    }

    var body: some View {
        Form {
            switch model.phase {
            case .loading:
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取通知设置")
                            .foregroundStyle(.secondary)
                    }
                }
            case .unsupported:
                Section {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text("服务器版本过旧，不支持 Bark 通知，请先更新服务器镜像。")
                    }
                }
            case .failed(let message):
                Section {
                    NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                        Text(verbatim: message)
                    }
                    Button("重试") {
                        Task { await model.load() }
                    }
                }
            case .loaded:
                if let settings = model.settings, let overview = model.overview {
                    barkSection(settings, delivery: overview.delivery)
                    electricitySection
                    courseSection(settings, course: overview.course)
                    qeSection(settings, qe: overview.qe)
                    chingaoSection
                    if settings.categories.courseSelect != nil {
                        courseSelectSection
                    }
                }
            }
        }
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .pageRefreshable {
            await model.load()
        }
        .task {
            await model.load()
            await model.syncCoursesIfNeeded(database: environment.database)
        }
        .alert("保存失败", isPresented: .init(
            get: { model.saveError != nil },
            set: { if !$0 { model.saveError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: model.saveError ?? "")
        }
    }

    // MARK: - 推送方式

    private func barkSection(_ settings: NotifySettings, delivery: NotifyOverview.Delivery) -> some View {
        Section {
            NavigationLink {
                BarkSettingsPage(model: model)
            } label: {
                LabeledContent("Bark") {
                    if settings.bark.isConfigured {
                        Text(verbatim: BarkAddress.displayServer(settings.bark.serverURL))
                    } else {
                        Text("未配置")
                    }
                }
            }
            if !settings.bark.isConfigured {
                NoticeRow(systemImage: "bell.slash.fill", tint: .orange) {
                    Text("配置 Bark 后才会收到下面的提醒。")
                }
            } else if delivery.failing {
                NoticeRow(systemImage: "exclamationmark.circle.fill", tint: .red) {
                    Text("最近一次推送失败：\(delivery.lastError)")
                }
            }
        } header: {
            Text("推送方式")
        } footer: {
            Text("提醒由你的守护服务器通过 Bark 推送到 iPhone，不打开本 App 也能收到。")
        }
    }

    // MARK: - 各类提醒

    private func toggle(_ keyPath: WritableKeyPath<NotifySettings.Categories, Bool>) -> Binding<Bool> {
        Binding {
            model.settings?.categories[keyPath: keyPath] ?? false
        } set: { value in
            model.update { $0.categories[keyPath: keyPath] = value }
        }
    }

    private var electricitySection: some View {
        Section("电费守护") {
            Toggle(isOn: toggle(\.electricityLow)) {
                Text("余额不足")
                Text("照明或空调余额低于提醒阈值时")
            }
            Toggle(isOn: toggle(\.electricityGuard)) {
                Text("守护异常")
                Text("查询连续失败、统一认证登录失败及恢复时")
            }
        }
    }

    private static let leadOptions = [5, 10, 15, 20, 30, 45, 60]

    private func courseSection(_ settings: NotifySettings, course: NotifyOverview.Course) -> some View {
        Section {
            Toggle(isOn: Binding {
                model.settings?.categories.course ?? false
            } set: { value in
                model.update { $0.categories.course = value }
                if value {
                    Task { await model.syncCourses(database: environment.database) }
                }
            }) {
                Text("上课提醒")
                Text("按「课表」页当前课表，在每节课开始前提醒")
            }
            if settings.categories.course {
                Picker("提前", selection: Binding {
                    settings.courseLeadMinutes
                } set: { minutes in
                    model.update { $0.courseLeadMinutes = minutes }
                }) {
                    ForEach(Self.leadOptions.contains(settings.courseLeadMinutes)
                            ? Self.leadOptions
                            : (Self.leadOptions + [settings.courseLeadMinutes]).sorted(), id: \.self) { minutes in
                        Text("\(minutes) 分钟").tag(minutes)
                    }
                }
                LabeledContent("下一次提醒") {
                    if let next = course.nextStartDate {
                        Text(next.addingTimeInterval(-Double(settings.courseLeadMinutes) * 60),
                             format: Date.FormatStyle.dateTime.month().day().hour().minute().beijingTime)
                    } else {
                        Text("没有待上的课")
                    }
                }
                Button {
                    Task { await model.syncCourses(database: environment.database) }
                } label: {
                    ProgressButtonLabel(title: "立即同步课表", isLoading: model.syncingCourses)
                }
                .disabled(model.syncingCourses)
            }
        } header: {
            Text("课程")
        } footer: {
            if settings.categories.course {
                if let uploaded = course.uploadedDate {
                    if Date().timeIntervalSince(uploaded) < 60 {
                        Text("服务器上有 \(course.upcoming) 节待上的课，刚刚已同步；课表变动后会自动同步。")
                    } else {
                        Text("服务器上有 \(course.upcoming) 节待上的课，上次同步于\(uploaded, format: .relative(presentation: .named))；课表变动后会自动同步。")
                    }
                } else {
                    Text("课表变动后自动同步到服务器。")
                }
            }
        }
    }

    /// 综测查询间隔（分钟）：都能整除一天，网格每天一样
    private static let qePollOptions = [1, 2, 3, 5, 10, 15, 20, 30, 60, 120]

    private func qePollLabel(_ minutes: Int) -> Text {
        minutes >= 60 && minutes % 60 == 0 ? Text("\(minutes / 60) 小时") : Text("\(minutes) 分钟")
    }

    private func qeSection(_ settings: NotifySettings, qe: NotifyOverview.Qe) -> some View {
        Section {
            Toggle(isOn: toggle(\.qeActivity)) {
                Text("新活动")
                Text("「活动报名」里出现新的可参与活动时")
            }
            Toggle(isOn: toggle(\.qeSign)) {
                Text("签到签退")
                Text("已报名活动的签到、签退开始时；截止前 10 分钟仍未签再提醒一次")
            }
            if let autoApply = settings.qeAutoApply, let minutes = settings.qePollMinutes {
                Toggle(isOn: Binding {
                    autoApply
                } set: { value in
                    if value {
                        confirmAutoApply = true
                    } else {
                        model.update { $0.qeAutoApply = false }
                    }
                }) {
                    Text("自动报名")
                    Text("新活动、尚未开始报名的活动，一开放报名就替你报名")
                }
                // 对话框挂在开关上：iOS 26+ 从来源视图以气泡弹出
                .confirmationDialog("开启自动报名？", isPresented: $confirmAutoApply, titleVisibility: .visible) {
                    Button("开启") {
                        model.update { $0.qeAutoApply = true }
                    }
                } message: {
                    Text("之后出现的新活动，以及还没开始报名的活动，会在开放报名后由服务器替你报名，结果经 Bark 推送。开启前已经可以报名的活动不会自动报名。")
                }
                Picker("查询间隔", selection: Binding {
                    minutes
                } set: { value in
                    model.update { $0.qePollMinutes = value }
                }) {
                    ForEach(Self.qePollOptions.contains(minutes)
                            ? Self.qePollOptions
                            : (Self.qePollOptions + [minutes]).sorted(), id: \.self) { option in
                        qePollLabel(option).tag(option)
                    }
                }
            }
            if qe.active {
                if !qe.lastError.isEmpty {
                    NoticeRow(systemImage: "exclamationmark.circle.fill", tint: .red) {
                        Text("最近一次查询失败：\(qe.lastError)")
                    }
                } else if let checked = qe.lastSuccessDate {
                    LabeledContent("上次查询") {
                        Text(checked, format: .relative(presentation: .named))
                    }
                }
                if let next = qe.nextPollDate {
                    LabeledContent("下次查询") {
                        Text(next, format: Date.FormatStyle.dateTime.hour().minute().second().beijingTime)
                    }
                }
                if qe.lastError.isEmpty, settings.categories.qeSign, let next = qe.nextSignDate {
                    LabeledContent("下一签到时段") {
                        Text(next, format: Date.FormatStyle.dateTime.month().day().hour().minute().beijingTime)
                    }
                }
                if settings.qeAutoApply == true, let pending = qe.pendingApplies, pending > 0 {
                    // 值是最早一个活动开始报名（服务器届时报名）的时刻
                    LabeledContent {
                        if let start = qe.nextApplyDate {
                            Text(start, format: Date.FormatStyle.dateTime.month().day().hour().minute().beijingTime)
                        }
                    } label: {
                        Text("待自动报名 \(pending) 个")
                    }
                }
            }
        } header: {
            Text("综测")
        } footer: {
            if let minutes = settings.qePollMinutes {
                VStack(alignment: .leading, spacing: 6) {
                    if minutes == 1 {
                        Text("服务器每分钟第 2–3 秒用你的统一认证账号查询一次综测（活动多在整点开放报名，整点后稍等几秒才查得到）。")
                    } else {
                        Text("服务器按查询间隔，在每个间隔的整点之后 2–3 秒用你的统一认证账号查询综测（活动多在整点开放报名，整点后稍等几秒才查得到）。")
                    }
                    if settings.qeAutoApply == true {
                        Text("自动报名的活动不需要的话，记得在「综测 → 活动报名」里取消报名。服务器不会替你签到。")
                    } else {
                        Text("只读取活动，不会替你报名或签到。首次开启「新活动」只记录现有活动，之后出现的才提醒。")
                    }
                }
            } else {
                Text("服务器每 15 分钟用你的统一认证账号查询一次综测，只读取活动，不会替你报名或签到。首次开启「新活动」只记录现有活动，之后出现的才提醒。")
            }
        }
    }

    private var chingaoSection: some View {
        Section("校园跑") {
            Toggle(isOn: toggle(\.chingao)) {
                Text("校园跑")
                Text("定时跑步开始或未能开始、提交结果与审核结果")
            }
        }
    }

    private var courseSelectSection: some View {
        Section {
            Toggle(isOn: Binding {
                model.settings?.categories.courseSelect ?? false
            } set: { value in
                model.update { $0.categories.courseSelect = value }
            }) {
                Text("选课")
                Text("守护服务器抢到课、需要处理或登录失效停止")
            }
        } header: {
            Text("选课")
        } footer: {
            Text("在选课页开始抢课后，抢课由守护服务器进行，结果经这里推送。")
        }
    }
}

// MARK: - Bark 配置

/// Bark 子页：粘贴 Bark 首页的推送地址（自动拆出服务器与 Key）或分别填写；
/// 保存前先用草稿发一条测试通知，Key 无效时服务器直接报错、不保存
private struct BarkSettingsPage: View {
    @ObservedObject var model: GuardianNotifyModel
    @Environment(\.dismiss) private var dismiss

    @State private var keyField = ""
    @State private var serverField = ""
    @State private var saving = false
    @State private var removing = false
    @State private var error: String?
    @State private var sent = false
    @State private var confirmRemove = false

    private static let appStoreURL = URL(string: "https://apps.apple.com/app/id1403753865")!

    var body: some View {
        Form {
            Section {
                LabeledContent("Device Key") {
                    TextField("Device Key", text: $keyField, prompt: Text("粘贴推送地址"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        // 粘贴整条推送地址（一次变化多个字符）时拆成服务器 + Key；逐字输入网址时
                        // 中途就能解析出半截 Key，所以手输的网址等提交/保存时再拆
                        .onChange(of: keyField) { old, value in
                            if value.count - old.count > 1 { splitAddress() }
                        }
                        .onSubmit { splitAddress() }
                }
                LabeledContent("服务器") {
                    TextField("服务器", text: $serverField, prompt: Text(verbatim: NotifySettings.Bark.defaultServer))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                    Text("打开 Bark，复制首页的推送地址，整条粘贴到 Device Key 一栏即可，会自动识别服务器与 Key。")
                    Text("使用官方服务器时，推送内容经 Bark 的服务器转发；也可以填写自建的 bark-server 地址。")
                }
            }
            Section {
                Link(destination: Self.appStoreURL) {
                    Text("在 App Store 获取 Bark")
                }
            }
            if model.settings?.bark.isConfigured == true {
                Section {
                    Button(role: .destructive) {
                        confirmRemove = true
                    } label: {
                        ProgressButtonLabel(title: "移除 Bark", isLoading: removing)
                    }
                    .disabled(saving || removing)
                    .confirmationDialog("移除 Bark？", isPresented: $confirmRemove, titleVisibility: .visible) {
                        Button("移除", role: .destructive) {
                            remove()
                        }
                    } message: {
                        Text("移除后服务器不再推送任何提醒，各类提醒的开关保留。")
                    }
                }
            }
        }
        .navigationTitle("Bark")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            CcylPrimaryActionButton(isLoading: saving, isDestructive: false) {
                save()
            } label: {
                Text("保存并发送测试通知")
            }
            .disabled(!BarkAddress.isKey(trimmedKey) || removing)
        }
        .alert("测试通知已发送", isPresented: $sent) {
            Button("好") { dismiss() }
        } message: {
            Text("请在 iPhone 上确认收到了 Bark 推送。")
        }
        .onAppear {
            guard let bark = model.settings?.bark else { return }
            keyField = bark.deviceKey
            serverField = bark.serverURL == NotifySettings.Bark.defaultServer ? "" : bark.serverURL
        }
    }

    private func splitAddress() {
        if let parsed = BarkAddress.parse(keyField), let server = parsed.server {
            keyField = parsed.key
            serverField = server
        }
    }

    /// 输入框里还是整条网址时（手输后直接保存）按网址拆出的 Key
    private var trimmedKey: String {
        let text = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
        return BarkAddress.parse(text)?.key ?? text
    }

    /// 空 = 官方服务器；缺协议头时补 https://
    private var normalizedServer: String {
        let value = serverField.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? NotifySettings.Bark.defaultServer : GuardianManager.normalizedServerURL(value)
    }

    private func save() {
        splitAddress()
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.saveBark(.init(serverURL: normalizedServer, deviceKey: trimmedKey))
                Haptics.success()
                sent = true
            } catch {
                Haptics.failure()
                self.error = error.localizedDescription
            }
        }
    }

    private func remove() {
        removing = true
        error = nil
        Task {
            defer { removing = false }
            do {
                try await model.removeBark()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - 推送测试（开发者页）

/// 开发者 → 推送测试：逐类发送示例提醒，检查 Bark 上的标题、正文、分组与点按跳转。
/// 示例由服务器用正式提醒的同一文案模板生成（标题带「【测试】」），经已保存的 Bark 配置发送，不受各类提醒开关影响
struct GuardianPushTestPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        // guardian 的变化不经 AppEnvironment 转发：内层直接观察
        GuardianPushTestContent(guardian: environment.guardian, service: GuardianNotifyModel.service(environment.guardian))
    }
}

private struct GuardianPushTestContent: View {
    @ObservedObject var guardian: GuardianManager
    let service: any GuardianNotifyService

    /// Debug 模拟服务不需要真实连接
    private var connected: Bool { guardian.loggedIn || !(service is GuardianManager) }

    private enum Outcome: Equatable {
        case sent
        case failed(String)
    }

    @State private var outcomes: [NotifyTestKind: Outcome] = [:]
    @State private var sending: NotifyTestKind?
    @State private var sendingAll = false

    private static let groups: [(title: LocalizedStringKey, kinds: [NotifyTestKind])] = [
        ("通用", [.generic]),
        ("电费守护", [.electricityLow, .electricityGuard]),
        ("课程", [.course]),
        ("综测", [.qeActivity, .qeApply, .qeSignOpen, .qeSignDue]),
        ("校园跑", [.chingaoStarted, .chingaoResult, .chingaoReview]),
        ("选课", [.courseSelectSuccess, .courseSelectAttention]),
    ]

    var body: some View {
        List {
            if !connected {
                Section {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text("未连接守护服务器，请先在「我的 → 守护」中连接并配置 Bark。")
                    }
                }
            } else {
                ForEach(Self.groups.indices, id: \.self) { index in
                    let group = Self.groups[index]
                    Section {
                        ForEach(group.kinds) { kind in
                            row(kind)
                        }
                    } header: {
                        Text(group.title)
                    } footer: {
                        if index == Self.groups.count - 1 {
                            Text("示例由守护服务器用正式提醒的同一文案模板生成，标题带「【测试】」，分组与点按跳转也同正式提醒；经已保存的 Bark 配置发送，不受各类提醒开关影响。")
                        }
                    }
                }
            }
        }
        .navigationTitle("推送测试")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("全部发送") {
                    sendAll()
                }
                .disabled(!connected || sending != nil || sendingAll)
            }
        }
    }

    private func row(_ kind: NotifyTestKind) -> some View {
        Button {
            Task { await send(kind) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title(kind))
                        .foregroundStyle(Color.primary)
                    Spacer()
                    if sending == kind {
                        ProgressView()
                    } else if outcomes[kind] == .sent {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if case .failed = outcomes[kind] {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if case .failed(let message) = outcomes[kind] {
                    Text(verbatim: message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .disabled(sending != nil || sendingAll)
    }

    private func title(_ kind: NotifyTestKind) -> LocalizedStringKey {
        switch kind {
        case .generic: "测试通知"
        case .electricityLow: "余额不足"
        case .electricityGuard: "守护异常"
        case .course: "上课提醒"
        case .qeActivity: "新活动"
        case .qeApply: "自动报名"
        case .qeSignOpen: "签到开始"
        case .qeSignDue: "签到即将截止"
        case .chingaoStarted: "定时跑步开始"
        case .chingaoResult: "提交结果"
        case .chingaoReview: "审核结果"
        case .courseSelectSuccess: "抢到课"
        case .courseSelectAttention: "抢课需要处理"
        }
    }

    private func send(_ kind: NotifyTestKind) async {
        sending = kind
        defer { sending = nil }
        do {
            try await service.sendTestNotification(bark: nil, kind: kind)
            outcomes[kind] = .sent
        } catch {
            outcomes[kind] = .failed(error.localizedDescription)
        }
    }

    /// 逐条发送（间隔 1 秒，Bark 里按发送顺序排列）
    private func sendAll() {
        guard !sendingAll else { return }
        sendingAll = true
        Task {
            defer { sendingAll = false }
            for kind in NotifyTestKind.allCases {
                await send(kind)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

// MARK: - 页面模型

/// 通知页用到的守护接口（GuardianManager 实现；Debug 启动参数 -NotifyMock 换成内存模拟，见 NotifyMockService）
@MainActor
protocol GuardianNotifyService: AnyObject {
    func notifyOverview() async throws -> NotifyOverview
    func saveNotifySettings(_ settings: NotifySettings) async throws -> NotifyOverview
    func sendTestNotification(bark: NotifySettings.Bark?, kind: NotifyTestKind?) async throws
    func syncCourseReminders(database: DatabaseService, force: Bool) async -> Int?
}

extension GuardianManager: GuardianNotifyService {}

@MainActor
final class GuardianNotifyModel: ObservableObject {

    static func service(_ guardian: GuardianManager) -> any GuardianNotifyService {
        #if DEBUG
        if let mock = NotifyMockService.fromLaunchArguments() { return mock }
        #endif
        return guardian
    }

    enum Phase: Equatable {
        case loading, loaded, unsupported
        case failed(String)
    }

    @Published private(set) var phase = Phase.loading
    /// 服务器确认过的状态
    @Published private(set) var overview: NotifyOverview?
    /// 界面上的设置（开关先改这里再保存，失败回滚到 overview.settings）
    @Published private(set) var settings: NotifySettings?
    @Published var saveError: String?
    @Published private(set) var syncingCourses = false

    private let guardian: any GuardianNotifyService
    /// 只采用最后一次保存的回包：快速连点两个开关时，先发出的请求晚到不能覆盖后一次
    private var saveGeneration = 0

    init(service: any GuardianNotifyService) {
        self.guardian = service
    }

    func load() async {
        do {
            apply(try await guardian.notifyOverview())
            phase = .loaded
        } catch GuardianClient.GuardianError.unsupported {
            phase = .unsupported
        } catch {
            // 已有数据时下拉刷新失败保留旧数据
            if overview == nil {
                phase = .failed(error.localizedDescription)
            } else {
                saveError = error.localizedDescription
            }
        }
    }

    private func apply(_ overview: NotifyOverview) {
        self.overview = overview
        settings = overview.settings
    }

    func update(_ change: (inout NotifySettings) -> Void) {
        guard var draft = settings else { return }
        change(&draft)
        guard draft != settings else { return }
        settings = draft
        saveGeneration += 1
        let generation = saveGeneration
        Task {
            do {
                let saved = try await guardian.saveNotifySettings(draft)
                guard generation == saveGeneration else { return }
                apply(saved)
            } catch {
                guard generation == saveGeneration else { return }
                Haptics.failure()
                settings = overview?.settings
                saveError = error.localizedDescription
            }
        }
    }

    /// 先用草稿发测试通知（Key 无效时服务器直接报错），通过后保存
    func saveBark(_ bark: NotifySettings.Bark) async throws {
        try await guardian.sendTestNotification(bark: bark, kind: nil)
        try await saveBarkConfig(bark)
    }

    func removeBark() async throws {
        guard var bark = settings?.bark else { return }
        bark.deviceKey = ""
        try await saveBarkConfig(bark)
    }

    private func saveBarkConfig(_ bark: NotifySettings.Bark) async throws {
        guard var draft = overview?.settings else { return }
        draft.bark = bark
        // 开关、综测间隔与自动报名以界面上的为准（可能有尚未确认的修改）
        if let settings {
            draft.categories = settings.categories
            draft.qePollMinutes = settings.qePollMinutes
            draft.qeAutoApply = settings.qeAutoApply
        }
        saveGeneration += 1
        apply(try await guardian.saveNotifySettings(draft))
    }

    /// 打开页面时：课表变了就顺便同步（不变时不上传），同步后刷新课程状态
    func syncCoursesIfNeeded(database: DatabaseService) async {
        guard phase == .loaded, settings?.categories.course == true else { return }
        if await guardian.syncCourseReminders(database: database, force: false) != nil {
            await refreshCourseStatus()
        }
    }

    func syncCourses(database: DatabaseService) async {
        syncingCourses = true
        defer { syncingCourses = false }
        guard await guardian.syncCourseReminders(database: database, force: true) != nil else {
            saveError = String(localized: "课表同步失败，请检查与守护服务器的连接后重试")
            return
        }
        await refreshCourseStatus()
    }

    /// 只更新课程状态，不覆盖界面上尚未确认的开关修改
    private func refreshCourseStatus() async {
        if let fresh = try? await guardian.notifyOverview() {
            overview?.course = fresh.course
        }
    }
}
