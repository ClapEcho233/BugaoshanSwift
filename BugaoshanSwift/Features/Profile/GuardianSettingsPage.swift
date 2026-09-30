import Combine
import SwiftUI
import UIKit
import UserNotifications

/// 电费守护设置页（单用户自建模式）：
/// - 未连接：功能介绍 + 服务器地址/配对令牌，底部通栏「连接并验证」
/// - 已连接：守护概览（健康度 + 最近采样/提醒阈值/查询周期）→ 统一认证凭据 → 守护配置 →
///   通知 → 服务器。各步骤分区标题右侧标注完成状态；断开/删除数据收在最底部并二次确认
struct GuardianSettingsPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("guardian_threshold") private var threshold = 20.0
    /// 最近一次成功应用到服务器的房间（roomKey）：电费页换绑房间后提示重新应用。
    /// 空 = 未记录（旧版本升级/换设备），视为与当前一致，不误报
    @AppStorage("guardian_applied_room_key") private var appliedRoomKey = ""
    // 电费页的房间绑定（同键读取）
    @AppStorage("balance_room_school_code") private var schoolCode = ""
    @AppStorage("balance_room_school_name") private var schoolName = ""
    @AppStorage("balance_room_reg_code") private var regCode = ""
    @AppStorage("balance_room_reg_name") private var regName = ""
    @AppStorage("balance_room_unit_code") private var unitCode = ""
    @AppStorage("balance_room_unit_name") private var unitName = ""
    // 键名与电费页 BalanceQueryPage 逐字一致（注意是 balance_room_no，无 room_ 前缀）
    @AppStorage("balance_room_no") private var roomNo = ""
    @AppStorage("balance_room_cus_no") private var cusNo = ""
    @AppStorage("balance_room_cus_name") private var cusName = ""
    @AppStorage("balance_binding_version") private var bindingVersion = 0

    @State private var serverField = ""
    @State private var tokenField = ""
    @State private var scuPassword = ""
    @State private var pending: PendingAction?
    @State private var refreshing = false
    @State private var connectError: String?
    @State private var actionError: String?
    @State private var confirmDisconnect = false
    @State private var confirmDelete = false
    @State private var push = PushState.unknown

    private var guardian: GuardianManager { environment.guardian }

    var body: some View {
        Form {
            if guardian.loggedIn {
                overviewSection
                credentialsSection
                watchSection
                pushSection
                serverSection
            } else {
                introSection
                connectSection
            }
        }
        .navigationTitle("电费守护")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            if !guardian.loggedIn {
                CcylPrimaryActionButton(isLoading: pending == .connect, isDestructive: false) {
                    connect()
                } label: {
                    Text("连接并验证")
                }
                .disabled(!canConnect)
            }
        }
        .refreshable {
            await refresh()
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task {
            serverField = guardian.serverURLString
            await refresh()
        }
        // 从系统设置改完通知权限回来 / APNs 注册成功后刷新通知状态
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await loadPushState() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .guardianDeviceToken)) { _ in
            Task { await loadPushState() }
        }
    }

    // MARK: - 未连接

    private var introSection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
                Text("电费守护")
                    .font(.title2.bold())
                Text("由你自己部署的服务器替你定时查电费。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            Label("定时查询照明与空调余额", systemImage: "clock.arrow.circlepath")
            Label("余额低于阈值时推送提醒", systemImage: "bell.badge")
            Label("趋势图采样连续，不必每天打开 App", systemImage: "chart.xyaxis.line")
            Label("密码加密保存在你自己的服务器", systemImage: "lock.shield")
        }
    }

    private var connectSection: some View {
        Section {
            TextField("服务器地址", text: $serverField, prompt: Text("服务器地址"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
            TextField("配对令牌", text: $tokenField, prompt: Text("配对令牌"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .fontDesign(.monospaced)
                .submitLabel(.go)
                .onSubmit {
                    if canConnect { connect() }
                }
        } header: {
            Text("连接服务器")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if let connectError {
                    Label(connectError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
                Text("填写部署脚本 setup.sh 输出的服务器地址与配对令牌，地址可省略 https://。")
                Link("查看部署指南", destination: Self.guideURL)
            }
        }
    }

    private var canConnect: Bool {
        !serverField.trimmingCharacters(in: .whitespaces).isEmpty
            && !tokenField.trimmingCharacters(in: .whitespaces).isEmpty
            && pending == nil
    }

    // MARK: - 概览

    private var overviewSection: some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(health.tint.gradient)
                    if health == .loading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: health.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 50, height: 50)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(health.title)
                        .font(.headline)
                    healthDetail
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)

            if let status = guardian.status {
                statsRow(status)
                // 服务端最近一轮查询失败的原因（成功后服务端会清空）
                if let err = status.lastError, !err.isEmpty {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text(verbatim: err)
                    }
                }
            }
            // 连接层错误（状态拉取失败等）：有缓存状态时保留旧数据，只在此提示
            if let err = guardian.lastError {
                NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                    Text(verbatim: err)
                }
            }
        }
    }

    /// 最近采样 / 提醒阈值 / 查询周期：大数字 + caption（同「我的」页标签行），点按刷新
    private func statsRow(_ status: GuardianClient.Status) -> some View {
        Button {
            guard !refreshing else { return }
            Task { await refresh() }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                statCell("最近采样") {
                    if let date = lastSampleDate(status) {
                        TimelineView(.everyMinute) { _ in
                            Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        }
                        .foregroundStyle(isStale(status) ? Color.orange : Color.accentColor)
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                    }
                }
                statCell("提醒阈值") {
                    if status.watchConfigured {
                        Text("\(Int(status.threshold.rounded())) 元")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                    }
                }
                statCell("查询周期") {
                    if let ms = status.pollIntervalMs, ms > 0 {
                        Text(Duration.milliseconds(ms),
                             format: .units(allowed: [.hours, .minutes], width: .abbreviated))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("点按刷新守护状态"))
    }

    private func statCell<Value: View>(
        _ caption: LocalizedStringKey, @ViewBuilder value: () -> Value
    ) -> some View {
        VStack(spacing: 4) {
            value()
                .font(.title3.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .redacted(reason: refreshing ? .placeholder : [])
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 步骤

    private var credentialsSection: some View {
        Section {
            LabeledContent("统一认证账号") {
                if let username = scuUsername {
                    Text(verbatim: username)
                } else {
                    Text("未登录")
                }
            }
            SecureField(
                "统一认证密码", text: $scuPassword,
                prompt: credentialsSet ? Text("输入新密码以更新") : Text("统一认证密码"))
                .textContentType(.password)
            Button {
                uploadCredentials()
            } label: {
                ProgressButtonLabel(
                    title: credentialsSet ? "更新凭据" : "上传凭据",
                    isLoading: pending == .credentials)
            }
            .disabled(scuPassword.isEmpty || scuUsername == nil || pending != nil)
        } header: {
            StepHeader(title: "统一认证凭据", badge: credentialsBadge)
        } footer: {
            if scuUsername == nil {
                Text("请先在「我的」页登录统一身份认证。")
            } else {
                Text("服务端以信封加密存储，仅用于登录查询电费。修改校园密码后需在此重新上传。")
            }
        }
    }

    private var watchSection: some View {
        Section {
            NavigationLink {
                BalanceQueryPage()
            } label: {
                LabeledContent("房间") {
                    if isBound {
                        Text(verbatim: roomDisplay)
                    } else {
                        Text("未绑定")
                    }
                }
            }
            Stepper(value: $threshold, in: 5...100, step: 5) {
                LabeledContent("低额提醒阈值") {
                    Text("\(Int(threshold)) 元")
                }
            }
            if watchState != .synced {
                Button {
                    uploadWatch()
                } label: {
                    ProgressButtonLabel(
                        title: watchState == .outdated ? "更新服务器配置" : "应用到服务器",
                        isLoading: pending == .watch)
                }
                .disabled(!isBound || pending != nil)
            }
        } header: {
            StepHeader(title: "守护配置", badge: watchBadge)
        } footer: {
            Text("房间取自「电费查询」页的绑定，点按可前往换绑；余额低于阈值时推送提醒，充值回到阈值 5 元以上后恢复提醒。")
        }
        .animation(.default, value: watchState)
    }

    private var pushSection: some View {
        Section {
            LabeledContent("低额推送提醒") {
                switch push {
                case .unknown:
                    ProgressView()
                case .notDetermined:
                    Button {
                        enablePush()
                    } label: {
                        ProgressButtonLabel(title: "开启", isLoading: pending == .push, trailing: false)
                    }
                    .buttonStyle(.bordered)
                    .disabled(pending != nil)
                case .denied:
                    Button("前往设置") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.bordered)
                case .authorized(registered: true):
                    Text("已开启")
                case .authorized(registered: false):
                    Button {
                        enablePush()
                    } label: {
                        ProgressButtonLabel(title: "重新注册", isLoading: pending == .push, trailing: false)
                    }
                    .buttonStyle(.bordered)
                    .disabled(pending != nil)
                }
            }
        } header: {
            StepHeader(title: "通知", badge: pushBadge)
        } footer: {
            switch push {
            case .denied:
                Text("通知权限已关闭，需在系统设置中允许「不高山下」发送通知。")
            case .authorized(registered: false):
                Text("已允许通知，但本机未能注册远程推送（当前安装包未开通推送能力）。守护照常运行，只是收不到提醒。")
            default:
                Text("余额低于阈值或守护连续异常时推送到本设备。")
            }
        }
    }

    private var serverSection: some View {
        Section {
            LabeledContent("地址") {
                Text(verbatim: guardian.serverURLString)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button("断开连接", role: .destructive) {
                confirmDisconnect = true
            }
            .disabled(pending != nil)
            .confirmationDialog("断开与守护服务器的连接？",
                                isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("断开连接", role: .destructive) {
                    disconnect()
                }
            } message: {
                Text("服务器上的数据会保留，重新填写配对令牌即可恢复。")
            }
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                ProgressButtonLabel(title: "删除服务器上的全部数据", isLoading: pending == .delete)
            }
            .disabled(pending != nil)
            .confirmationDialog("删除服务器上的全部数据？",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    deleteAll()
                }
            } message: {
                Text("将清空服务器保存的统一认证凭据、守护配置与采样历史并断开连接，此操作不可撤销。本机已同步的电费历史不受影响。")
            }
        } header: {
            Text("服务器")
        }
    }

    // MARK: - 状态推导

    private var scuUsername: String? {
        guard let name = environment.authBus.username, !name.isEmpty else { return nil }
        return name
    }

    private var credentialsSet: Bool { guardian.status?.credentialsSet ?? false }

    /// 与电费页 isBound 同口径：v2 绑定且学号/房间号齐全
    private var isBound: Bool { bindingVersion >= 2 && !cusNo.isEmpty && !roomNo.isEmpty }

    /// 与电费页 RoomBinding.roomKey 同口径
    private var roomKey: String { "\(schoolCode)_\(regCode)_\(unitCode)_\(roomNo)" }

    private var roomDisplay: String {
        [schoolName, regName, unitName, roomNo].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private enum WatchState: Equatable {
        case unbound, unknown, notApplied, outdated, synced
    }

    private var watchState: WatchState {
        guard isBound else { return .unbound }
        guard let status = guardian.status else { return .unknown }
        guard status.watchConfigured else { return .notApplied }
        let roomMatches = appliedRoomKey.isEmpty || appliedRoomKey == roomKey
        let thresholdMatches = abs(status.threshold - threshold) < 0.001
        return roomMatches && thresholdMatches ? .synced : .outdated
    }

    private var credentialsBadge: StepBadge? {
        guard guardian.status != nil else { return nil }
        return credentialsSet ? .done("已保存") : .todo("未上传")
    }

    private var watchBadge: StepBadge? {
        switch watchState {
        case .unbound: .todo("未绑定房间")
        case .unknown: nil
        case .notApplied: .todo("未应用")
        case .outdated: .todo("有改动未应用")
        case .synced: .done("已同步")
        }
    }

    private var pushBadge: StepBadge? {
        switch push {
        case .authorized(registered: true): .done("已开启")
        case .authorized(registered: false): .todo("未注册推送")
        case .denied: .off("已关闭")
        case .notDetermined: .off("未开启")
        case .unknown: nil
        }
    }

    private func lastSampleDate(_ status: GuardianClient.Status) -> Date? {
        guard let ts = status.lastSampleTs, ts > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ts) / 1000)
    }

    /// 超过新鲜窗口（2 个轮询周期 + 5 分钟）没有新采样
    private func isStale(_ status: GuardianClient.Status) -> Bool {
        guard let ts = status.lastSampleTs, ts > 0 else { return false }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return nowMs - ts > GuardianManager.freshWindowMs(pollIntervalMs: status.pollIntervalMs)
    }

    private var health: Health {
        guard let status = guardian.status else {
            return guardian.lastError == nil ? .loading : .unreachable
        }
        if !status.credentialsSet || !status.watchConfigured { return .incomplete }
        if status.sessionState == "degraded" { return .degraded }
        guard lastSampleDate(status) != nil else { return .waiting }
        return isStale(status) ? .stale : .running
    }

    @ViewBuilder
    private var healthDetail: some View {
        switch health {
        case .loading:
            Text(verbatim: guardian.serverURLString)
                .lineLimit(1)
                .truncationMode(.middle)
        case .unreachable:
            Text("下拉可重试")
        case .incomplete:
            let status = guardian.status
            if status?.credentialsSet == false && status?.watchConfigured == false {
                Text("上传凭据并应用守护配置后自动开始")
            } else if status?.credentialsSet == false {
                Text("上传统一认证凭据后自动开始")
            } else {
                Text("应用守护配置后自动开始")
            }
        case .degraded:
            Text("服务器连续登录失败，可能是校园密码已修改，请重新上传凭据")
        case .waiting:
            Text("正在进行首次查询")
        case .stale:
            Text("超过两个查询周期没有新的采样")
        case .running:
            Text("服务器正在定时代查电费")
        }
    }

    // MARK: - 动作

    private static let guideURL = URL(string: "\(Constants.appLink)/blob/main/docs/guardian-user-guide.md")!

    private func refresh() async {
        refreshing = true
        await guardian.refreshStatus()
        await loadPushState()
        refreshing = false
    }

    private func loadPushState() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            push = .notDetermined
        case .denied:
            push = .denied
        default:
            push = .authorized(registered: UIApplication.shared.isRegisteredForRemoteNotifications)
        }
    }

    private func connect() {
        pending = .connect
        connectError = nil
        Task {
            defer { pending = nil }
            do {
                try await guardian.configure(serverURL: serverField, token: tokenField)
                tokenField = ""
                serverField = guardian.serverURLString
                // 接入已有配置的服务器：本地阈值以服务器为准，避免误报「有改动未应用」
                if let status = guardian.status, status.watchConfigured, status.threshold > 0 {
                    threshold = status.threshold
                }
                await loadPushState()
            } catch GuardianClient.GuardianError.unauthorized {
                connectError = String(localized: "配对令牌不正确，请核对部署时输出的令牌")
            } catch {
                connectError = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        appliedRoomKey = ""
        Task { await guardian.logout() }
    }

    private func deleteAll() {
        pending = .delete
        Task {
            defer { pending = nil }
            do {
                try await guardian.deleteAccount()
                appliedRoomKey = ""
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func uploadCredentials() {
        guard let username = scuUsername else { return }
        pending = .credentials
        Task {
            defer { pending = nil }
            do {
                try await guardian.uploadCredentials(scuUsername: username, scuPassword: scuPassword)
                scuPassword = ""
                await guardian.refreshStatus()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func uploadWatch() {
        pending = .watch
        let appliedKey = roomKey
        Task {
            defer { pending = nil }
            do {
                try await guardian.uploadWatch(GuardianClient.WatchConfig(
                    cusNo: cusNo,
                    cusName: cusName,
                    schoolCode: schoolCode,
                    schoolName: schoolName,
                    regCode: regCode,
                    regName: regName,
                    unitCode: unitCode,
                    unitName: unitName,
                    roomNo: roomNo,
                    types: [1, 2],
                    thresholdYuan: threshold
                ))
                appliedRoomKey = appliedKey
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// 申请权限并注册远程推送；注册结果经 AppDelegate 异步回调，稍候再读状态
    private func enablePush() {
        pending = .push
        Task {
            await guardian.enablePush()
            try? await Task.sleep(for: .seconds(1))
            await loadPushState()
            pending = nil
        }
    }
}

// MARK: - 页面状态类型

private enum PendingAction {
    case connect, credentials, watch, push, delete
}

private enum PushState: Equatable {
    case unknown
    case notDetermined
    case denied
    /// registered：APNs 注册是否成功（免费个人团队签名无推送能力时恒为 false）
    case authorized(registered: Bool)
}

/// 守护健康度（概览头部）
private enum Health: Equatable {
    case loading, unreachable, incomplete, degraded, waiting, stale, running

    var title: LocalizedStringKey {
        switch self {
        case .loading: "正在获取守护状态"
        case .unreachable: "无法连接守护服务器"
        case .incomplete: "守护尚未开始"
        case .degraded: "统一认证登录失败"
        case .waiting: "守护已启动"
        case .stale: "查询已中断"
        case .running: "守护运行中"
        }
    }

    var symbol: String {
        switch self {
        case .loading: "ellipsis"
        case .unreachable: "icloud.slash.fill"
        case .incomplete: "bolt.shield.fill"
        case .degraded: "exclamationmark.shield.fill"
        case .waiting: "hourglass"
        case .stale: "exclamationmark.arrow.circlepath"
        case .running: "checkmark.shield.fill"
        }
    }

    var tint: Color {
        switch self {
        case .loading, .unreachable: .gray
        case .incomplete, .stale: .orange
        case .degraded: .red
        case .waiting: .blue
        case .running: .green
        }
    }
}

// MARK: - 小组件

/// 步骤完成状态（分区标题右侧）
private struct StepBadge {
    let text: LocalizedStringKey
    let symbol: String
    let tint: Color

    static func done(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "checkmark.circle.fill", tint: .green)
    }

    static func todo(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "exclamationmark.circle.fill", tint: .orange)
    }

    static func off(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "minus.circle.fill", tint: .secondary)
    }
}

private struct StepHeader: View {
    let title: LocalizedStringKey
    let badge: StepBadge?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let badge {
                HStack(spacing: 4) {
                    Image(systemName: badge.symbol)
                    Text(badge.text)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(badge.tint)
                .textCase(nil)
            }
        }
    }
}

/// 行内提示：图标 + 说明文字（手排 Image + Text，List 行内不用 Label）
private struct NoticeRow<Content: View>: View {
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            content
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

/// 按钮文字 + 进行中转圈（表单行内按钮：转圈靠右；紧凑按钮：转圈替换文字）
private struct ProgressButtonLabel: View {
    let title: LocalizedStringKey
    let isLoading: Bool
    var trailing = true

    var body: some View {
        if trailing {
            HStack {
                Text(title)
                Spacer()
                if isLoading {
                    ProgressView()
                }
            }
        } else {
            ZStack {
                Text(title)
                    .opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
    }
}
