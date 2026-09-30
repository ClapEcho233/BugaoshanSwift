import SwiftUI

/// 电费守护设置页（单用户自建模式）：
/// 服务器配置（地址 + 配对令牌）→ 上传统一认证凭据 → 使用电费页绑定的房间 →
/// 申请推送权限。状态区展示守护健康度（最近采样/会话状态）。
struct GuardianSettingsPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @AppStorage("guardian_threshold") private var threshold = 20.0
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

    @State private var serverField = ""
    @State private var tokenField = ""
    @State private var scuPassword = ""
    @State private var actionError: String?
    @State private var busy = false
    @State private var configUploaded = false

    private var guardian: GuardianManager { environment.guardian }

    var body: some View {
        Form {
            serverSection
            if guardian.loggedIn {
                credentialsSection
                watchSection
                statusSection
                pushSection
            }
        }
        .navigationTitle("电费守护")
        .navigationBarTitleDisplayMode(.inline)
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .task {
            serverField = guardian.serverURLString
            if tokenField.isEmpty {
                tokenField = ""
            }
            await guardian.refreshStatus()
        }
    }

    // MARK: - 分区

    /// 服务器配置：自建服务地址 + 配对令牌（部署时 `guardian token` 生成）
    private var serverSection: some View {
        Section {
            if guardian.loggedIn {
                LabeledContent("服务器") {
                    Text(verbatim: guardian.serverURLString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button(role: .destructive) {
                    Task { await guardian.logout() }
                } label: {
                    Text("断开连接")
                }
                Button(role: .destructive) {
                    busy = true
                    Task {
                        try? await guardian.deleteAccount()
                        busy = false
                    }
                } label: {
                    Text("删除服务器全部数据")
                }
            } else {
                TextField("服务器地址", text: $serverField, prompt: Text(verbatim: "https://your.domain.com"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("配对令牌", text: $tokenField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    connect()
                } label: {
                    if busy {
                        HStack { ProgressView().padding(.trailing, 4); Text("请稍候…") }
                    } else {
                        Text("连接并验证")
                    }
                }
                .disabled(serverField.trimmingCharacters(in: .whitespaces).isEmpty ||
                          tokenField.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                if let err = guardian.lastError {
                    Text(verbatim: err)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("服务器")
        } footer: {
            Text("电费守护为自建增强服务：按仓库 server/README.md 部署（约 10 分钟），部署时生成的配对令牌填在这里。服务器保存统一认证密码（加密存储），用于定时代查电费（默认每 1 小时）。")
        }
    }

    private var credentialsSection: some View {
        Section {
            LabeledContent("统一认证账号") {
                Text(verbatim: environment.authBus.username ?? "未登录校园账号")
                    .foregroundStyle(.secondary)
            }
            SecureField("统一认证密码", text: $scuPassword)
            Button {
                uploadCredentials()
            } label: {
                if busy {
                    HStack { ProgressView().padding(.trailing, 4); Text("上传中…") }
                } else {
                    Text("上传凭据")
                }
            }
            .disabled(scuPassword.isEmpty || busy)
        } header: {
            Text("统一认证凭据")
        } footer: {
            Text("服务端以信封加密存储（独立数据密钥，主密钥不落盘），仅用于登录查询电费。修改校园密码后需重新上传。")
        }
    }

    private var watchSection: some View {
        Section {
            LabeledContent("房间") {
                Text(verbatim: roomDisplay)
                    .foregroundStyle(.secondary)
            }
            Stepper(value: $threshold, in: 5...100, step: 5) {
                LabeledContent("低额提醒阈值") {
                    Text("\(Int(threshold)) 元")
                }
            }
            Button {
                uploadWatch()
            } label: {
                if configUploaded {
                    Text("已应用")
                } else {
                    Text("应用到服务器")
                }
            }
            .disabled(roomNo.isEmpty || busy)
            .onChange(of: threshold) {
                configUploaded = false
            }
        } header: {
            Text("守护配置")
        } footer: {
            Text("房间取自「电费查询」页的绑定；余额低于阈值时推送提醒，充值回到阈值 5 元以上后恢复提醒。")
        }
    }

    private var statusSection: some View {
        Section("守护状态") {
            if let status = guardian.status {
                LabeledContent("守护") {
                    Label(
                        status.active ? "运行中" : "未配置完成",
                        systemImage: status.active ? "checkmark.circle.fill" : "exclamationmark.circle"
                    )
                    .foregroundStyle(status.active ? Color.green : Color.orange)
                }
                LabeledContent("会话") {
                    Text(verbatim: sessionStateText(status.sessionState))
                }
                if let ts = status.lastSampleTs, ts > 0 {
                    LabeledContent("最近采样") {
                        Text(verbatim: Self.timeText(ts))
                    }
                }
                if let err = status.lastError, !err.isEmpty {
                    Text(verbatim: "最近错误：\(err)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("尚未获取状态")
                    .foregroundStyle(.secondary)
            }
            // 连接层错误（状态拉取失败等）——此前登录态下完全不可见，静默失败难排查
            if let err = guardian.lastError {
                Text(verbatim: err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private var pushSection: some View {
        Section {
            Button {
                Task { await guardian.enablePush() }
            } label: {
                Text("开启低额推送提醒")
            }
        } header: {
            Text("通知")
        } footer: {
            Text("申请系统通知权限并绑定本设备；余额不足与守护异常时推送。")
        }
    }

    // MARK: - 动作

    private var roomDisplay: String {
        let parts = [schoolName, regName, unitName, roomNo].filter { !$0.isEmpty }
        return parts.isEmpty ? "未绑定（先去电费查询页绑定）" : parts.joined(separator: " ")
    }

    private func connect() {
        busy = true
        actionError = nil
        Task {
            do {
                try await guardian.configure(serverURL: serverField, token: tokenField)
                tokenField = ""
            } catch {
                actionError = error.localizedDescription
            }
            busy = false
        }
    }

    private func uploadCredentials() {
        busy = true
        actionError = nil
        Task {
            do {
                let username = environment.authBus.username ?? ""
                try await guardian.uploadCredentials(
                    scuUsername: username, scuPassword: scuPassword)
                scuPassword = ""
                await guardian.refreshStatus()
            } catch {
                actionError = error.localizedDescription
            }
            busy = false
        }
    }

    private func uploadWatch() {
        busy = true
        actionError = nil
        Task {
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
                configUploaded = true
            } catch {
                actionError = error.localizedDescription
            }
            busy = false
        }
    }

    private func sessionStateText(_ state: String) -> String {
        switch state {
        case "ok": "正常"
        case "degraded": "登录异常（需检查凭据）"
        default: "待机"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private static func timeText(_ tsMs: Int64) -> String {
        timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000))
    }
}
