import SwiftUI

/// 电费守护（守护页 → 电费守护）：服务器定时代查电费的状态与设置。
/// 守护概览（健康度 + 最近采样/提醒阈值/查询周期）→ 统一认证凭据 → 房间与提醒，
/// 各步骤分区标题右侧标注完成状态。服务器连接、通知与断开/删除数据在上级「守护」页
struct ElectricityGuardianPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        ElectricityGuardianContent(guardian: environment.guardian, scuUsername: environment.authBus.username)
    }
}

private struct ElectricityGuardianContent: View {
    @ObservedObject var guardian: GuardianManager
    let scuUsername: String?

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

    @State private var scuPassword = ""
    @State private var pending: Pending?
    @State private var refreshing = false
    @State private var actionError: String?

    var body: some View {
        Form {
            if guardian.loggedIn {
                overviewSection
                credentialsSection
                watchSection
            }
        }
        .overlay {
            // 页面内令牌失效（401 自动断开）：回上级重新连接
            if !guardian.loggedIn {
                ContentUnavailableView {
                    Label("未连接守护服务器", systemImage: "server.rack")
                } description: {
                    Text("请返回「守护」页重新连接。")
                }
                .stateOverlayBackground()
            }
        }
        .navigationTitle("电费守护")
        .navigationBarTitleDisplayMode(.inline)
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
        .task {
            await refresh()
        }
    }

    // MARK: - 概览

    private var health: ElectricityGuardHealth { ElectricityGuardHealth(guardian: guardian) }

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
                    if let date = ElectricityGuardHealth.lastSampleDate(status) {
                        TimelineView(.everyMinute) { _ in
                            Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        }
                        .foregroundStyle(ElectricityGuardHealth.isStale(status) ? Color.orange : Color.accentColor)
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
                Text("上传凭据并应用到服务器后自动开始")
            } else if status?.credentialsSet == false {
                Text("上传统一认证凭据后自动开始")
            } else {
                Text("把房间与提醒应用到服务器后自动开始")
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

    // MARK: - 步骤

    private var credentialsSection: some View {
        Section {
            LabeledContent("统一认证账号") {
                if let scuUsername {
                    Text(verbatim: scuUsername)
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
            StepHeader(title: "房间与提醒", badge: watchBadge)
        } footer: {
            Text("房间取自「电费查询」页的绑定，点按可前往换绑。余额低于阈值时推送提醒，充值回到阈值 5 元以上后恢复提醒；推送需在「守护」页开启通知。")
        }
        .animation(.default, value: watchState)
    }

    // MARK: - 状态推导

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

    // MARK: - 动作

    private func refresh() async {
        refreshing = true
        await guardian.refreshStatus()
        refreshing = false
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
}

private enum Pending {
    case credentials, watch
}

// MARK: - 健康度

/// 电费守护健康度：电费守护页头部与「守护」页功能行共用
enum ElectricityGuardHealth: Equatable {
    case loading, unreachable, incomplete, degraded, waiting, stale, running

    @MainActor
    init(guardian: GuardianManager) {
        guard let status = guardian.status else {
            self = guardian.lastError == nil ? .loading : .unreachable
            return
        }
        if !status.credentialsSet || !status.watchConfigured {
            self = .incomplete
        } else if status.sessionState == "degraded" {
            self = .degraded
        } else if Self.lastSampleDate(status) == nil {
            self = .waiting
        } else {
            self = Self.isStale(status) ? .stale : .running
        }
    }

    static func lastSampleDate(_ status: GuardianClient.Status) -> Date? {
        guard let ts = status.lastSampleTs, ts > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ts) / 1000)
    }

    /// 超过新鲜窗口（2 个轮询周期 + 5 分钟）没有新采样
    static func isStale(_ status: GuardianClient.Status) -> Bool {
        guard let ts = status.lastSampleTs, ts > 0 else { return false }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return nowMs - ts > GuardianManager.freshWindowMs(pollIntervalMs: status.pollIntervalMs)
    }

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
