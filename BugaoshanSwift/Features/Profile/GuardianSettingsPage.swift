import Combine
import SwiftUI
import UIKit
import UserNotifications

/// 守护设置页（设置 → 守护，单用户自建模式）：一台自建服务器提供多种守护（电费守护、校园跑），
/// 本页只管服务器这一层，各项守护的设置在各自页面。
/// - 未连接：功能介绍 + 服务器地址/配对令牌，底部通栏「连接并验证」
/// - 已连接：连接状态 → 守护功能（各项状态摘要，点按进入）→ 通知 → 服务器（断开/删除数据，二次确认）
struct GuardianSettingsPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    /// 从功能页进入（校园跑未连接时的「连接服务器」）：连接成功后直接返回该页
    var returnsAfterConnecting = false

    var body: some View {
        GuardianHubContent(guardian: environment.guardian, returnsAfterConnecting: returnsAfterConnecting)
    }
}

private struct GuardianHubContent: View {
    @ObservedObject var guardian: GuardianManager
    let returnsAfterConnecting: Bool
    /// 只用来取校园跑状态摘要；校园跑页自己另持一份
    @StateObject private var chingao: ChingaoModel

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    // 与电费守护页同键：接入已有配置的服务器时以服务器阈值为准；断开/删除时清掉已应用房间
    @AppStorage("guardian_threshold") private var threshold = 20.0
    @AppStorage("guardian_applied_room_key") private var appliedRoomKey = ""

    @State private var serverField = ""
    @State private var tokenField = ""
    @State private var pending: Pending?
    @State private var connectError: String?
    @State private var actionError: String?
    @State private var confirmDisconnect = false
    @State private var confirmDelete = false
    @State private var push = PushState.unknown

    init(guardian: GuardianManager, returnsAfterConnecting: Bool) {
        self.guardian = guardian
        self.returnsAfterConnecting = returnsAfterConnecting
        _chingao = StateObject(wrappedValue: ChingaoModel.live(guardian: guardian))
    }

    var body: some View {
        Form {
            if guardian.loggedIn {
                connectionSection
                featuresSection
                pushSection
                serverSection
            } else {
                introSection
                connectSection
            }
        }
        .navigationTitle("守护")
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
            Text(verbatim: actionError ?? "")
        }
        // 每次回到本页（含从电费守护/校园跑返回）都刷新各项摘要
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
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
                Text("守护")
                    .font(.title2.bold())
                Text("由你自己部署的服务器在后台代办，不打开 App 也照常运行。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            // 居中文字会把分隔线起点带到正文中间，与下方功能行的分隔线错位
            .listRowSeparator(.hidden)
            GuardianFeatureRow(dockId: "balance_query", title: "电费守护") {
                Text("定时查询照明与空调余额，低于阈值时推送提醒")
            }
            GuardianFeatureRow(dockId: "chingao", title: "校园跑") {
                Text("按你的配置代为跑步并提交创高成绩，可定时自动进行")
            }
        } footer: {
            Text("统一认证与创高密码加密保存在你自己的服务器上。")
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

    // MARK: - 连接状态

    private var connection: Connection {
        if guardian.lastError != nil { return .unreachable }
        return guardian.status == nil ? .connecting : .connected
    }

    private var connectionSection: some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(connection.tint.gradient)
                    if connection == .connecting {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: connection.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 50, height: 50)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(connection.title)
                        .font(.headline)
                    Text(verbatim: guardian.serverURLString)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)

            // 状态拉取失败等连接层错误；下拉重试
            if let err = guardian.lastError {
                NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                    Text(verbatim: err)
                }
            }
        }
    }

    // MARK: - 守护功能

    private var featuresSection: some View {
        Section {
            NavigationLink {
                ElectricityGuardianPage()
            } label: {
                GuardianFeatureRow(dockId: "balance_query", title: "电费守护", statusTint: electricityTint) {
                    electricityStatus
                }
            }
            NavigationLink {
                ChingaoPage()
            } label: {
                GuardianFeatureRow(dockId: "chingao", title: "校园跑", statusTint: chingaoTint) {
                    chingaoStatus
                }
            }
        } header: {
            Text("守护功能")
        } footer: {
            Text("同一台服务器提供以上守护，各项在各自页面中设置，互不影响。")
        }
    }

    private var electricityHealth: ElectricityGuardHealth { ElectricityGuardHealth(guardian: guardian) }

    private var electricityTint: Color { electricityHealth.tint }

    @ViewBuilder
    private var electricityStatus: some View {
        switch electricityHealth {
        case .loading:
            Text("正在获取状态")
        case .unreachable:
            Text("无法获取状态")
        case .incomplete:
            Text("尚未完成设置")
        case .degraded:
            Text("统一认证登录失败")
        case .waiting:
            Text("正在进行首次查询")
        case .stale:
            Text("查询已中断")
        case .running:
            if let status = guardian.status, let date = ElectricityGuardHealth.lastSampleDate(status) {
                TimelineView(.everyMinute) { _ in
                    Text("运行中 · 最近采样 \(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))")
                }
            } else {
                Text("运行中")
            }
        }
    }

    private var chingaoTint: Color {
        chingao.availability == .ready ? ChingaoOverview(chingao.status).tint : .gray
    }

    @ViewBuilder
    private var chingaoStatus: some View {
        switch chingao.availability {
        case .loading:
            Text("正在获取状态")
        case .unsupported:
            Text("服务器版本过旧，需更新镜像")
        case .failed:
            Text("无法获取状态")
        case .ready:
            let overview = ChingaoOverview(chingao.status)
            if overview == .scheduled, let next = chingao.status?.nextRunDate {
                Text("定时已开启 · 下次 \(ChingaoFormat.dateTime(next))")
            } else if overview == .running, let end = chingao.status?.activeRun?.endDate {
                Text("正在跑步 · 预计 \(ChingaoFormat.time(end)) 提交")
            } else {
                Text(overview.title)
            }
        }
    }

    // MARK: - 通知

    private var pushSection: some View {
        Section {
            LabeledContent("推送提醒") {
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
            Text("通知")
        } footer: {
            switch push {
            case .denied:
                Text("通知权限已关闭，需在系统设置中允许「不高山下」发送通知。")
            case .authorized(registered: false):
                Text("已允许通知，但本机未能注册远程推送（当前安装包未开通推送能力）。守护照常运行，只是收不到提醒。")
            default:
                Text("电费低于提醒阈值、电费守护连续异常、校园跑成绩入库时推送到本设备。")
            }
        }
    }

    // MARK: - 服务器

    private var serverSection: some View {
        Section {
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
                Text("将清空服务器保存的统一认证凭据、守护配置与采样历史，以及校园跑的创高账号、路线与任务，并断开连接，此操作不可撤销。本机已同步的电费历史不受影响。")
            }
        } header: {
            Text("服务器")
        } footer: {
            Text("断开连接只清除本机保存的配对令牌，服务器上的守护照常运行。")
        }
    }

    // MARK: - 动作

    private static let guideURL = URL(string: "\(Constants.appLink)/blob/main/docs/guardian-user-guide.md")!

    private func refresh() async {
        guard guardian.loggedIn else { return }
        async let status: Void = guardian.refreshStatus()
        async let run: Void = chingao.refresh()
        _ = await (status, run)
        await loadPushState()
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
                if returnsAfterConnecting {
                    dismiss()
                    return
                }
                await chingao.refresh()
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

/// 守护功能行：功能图标（与校园页同款）+ 名称 + 第二行状态摘要（带状态色点）或功能说明
private struct GuardianFeatureRow<Detail: View>: View {
    let dockId: String
    let title: LocalizedStringKey
    /// nil = 第二行是功能说明（未连接时的介绍），不画状态点
    var statusTint: Color?
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: 12) {
            if let item = DockRegistry.item(id: dockId) {
                DockItemIcon(item: item)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let statusTint {
                        Circle()
                            .fill(statusTint)
                            .frame(width: 7, height: 7)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    }
                    detail
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 页面状态类型

private enum Pending {
    case connect, push, delete
}

private enum PushState: Equatable {
    case unknown
    case notDetermined
    case denied
    /// registered：APNs 注册是否成功（免费个人团队签名无推送能力时恒为 false）
    case authorized(registered: Bool)
}

/// 与守护服务器的连接状态（页头）
private enum Connection: Equatable {
    case connecting, connected, unreachable

    var title: LocalizedStringKey {
        switch self {
        case .connecting: "正在连接守护服务器"
        case .connected: "已连接守护服务器"
        case .unreachable: "无法连接守护服务器"
        }
    }

    var symbol: String {
        switch self {
        case .connecting: "ellipsis"
        case .connected: "checkmark"
        case .unreachable: "icloud.slash.fill"
        }
    }

    var tint: Color {
        switch self {
        case .connecting, .unreachable: .gray
        case .connected: .green
        }
    }
}
