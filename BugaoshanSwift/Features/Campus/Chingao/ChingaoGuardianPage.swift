import SwiftUI

/// 校园跑设置（守护 → 校园跑，或校园跑页右上角齿轮）：保存在守护服务器上的校园跑账号与配置。
/// 创高账号（就地验证保存 / 更新密码）→ 跑步（跑步配置、定时，sheet 编辑）→ 清空创高数据。
/// 开始/取消跑步与记录在校园页的「校园跑」（ChingaoPage），这里不放状态卡与开始按钮——用户要求两个入口
/// 一个管使用、一个管配置；服务器连接、通知与断开在上级「守护」页
struct ChingaoGuardianPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    /// 调用方的模型（「守护」页取摘要用的那份 / 校园跑页的页面模型）：保存后上级页面立即回显
    let model: ChingaoModel

    var body: some View {
        ChingaoGuardianContent(
            guardian: environment.guardian, model: model, scuUsername: environment.authBus.username)
    }
}

private struct ChingaoGuardianContent: View {
    @ObservedObject var guardian: GuardianManager
    @ObservedObject var model: ChingaoModel
    let scuUsername: String?

    @State private var username = ""
    @State private var password = ""
    @State private var pending: Pending?
    @State private var actionError: String?
    @State private var confirmClear = false
    @State private var editor: Editor?

    private var connected: Bool { model.isMock || guardian.loggedIn }
    private var running: Bool { model.status?.activeRun != nil }

    var body: some View {
        Form {
            if connected, model.availability == .ready, let status = model.status {
                if let error = model.refreshError {
                    Section {
                        NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                            Text(verbatim: error)
                        }
                    }
                }
                accountSection(status)
                runSection(status)
                dataSection
            }
        }
        .overlay { gateOverlay }
        .navigationTitle("校园跑设置")
        .navigationBarTitleDisplayMode(.inline)
        .pageRefreshable {
            await model.load()
        }
        .task(id: connected) {
            guard connected else { return }
            await model.load()
        }
        .sheet(item: $editor) { editor in
            switch editor {
            case .config: ChingaoConfigEditor(model: model)
            case .schedule: ChingaoScheduleEditor(model: model)
            }
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionError ?? "")
        }
        .onAppear {
            if username.isEmpty { username = scuUsername ?? "" }
        }
    }

    // MARK: - 门

    @ViewBuilder
    private var gateOverlay: some View {
        if !connected {
            // 页面内连接失效（401 自动断开）：回「守护」页重新连接
            ContentUnavailableView {
                Label("未连接守护服务器", systemImage: "server.rack")
            } description: {
                Text("请在「守护」页重新连接。")
            }
            .stateOverlayBackground()
        } else {
            ChingaoAvailabilityOverlay(model: model)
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
                .submitLabel(.done)
                .onSubmit { if canUpload(status) { upload(status) } }
            Button {
                upload(status)
            } label: {
                ProgressButtonLabel(
                    title: status.credentialsSet ? "更新密码" : "验证并保存",
                    isLoading: pending == .credentials)
            }
            .disabled(!canUpload(status))
        } header: {
            StepHeader(title: "创高账号", badge: status.credentialsSet ? .done("已验证") : .todo("未上传"))
        } footer: {
            if running {
                Text("跑步进行中，暂时不能修改账号。")
            } else {
                Text("创高 App 的独立账号，不是统一身份认证。服务器登录验证后加密保存；更换账号需先清空创高数据。")
            }
        }
    }

    private func canUpload(_ status: ChingaoStatus) -> Bool {
        !password.isEmpty && pending == nil && !running
            && (status.credentialsSet || !username.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    // MARK: - 跑步

    private func runSection(_ status: ChingaoStatus) -> some View {
        Section {
            Button {
                editor = .config
            } label: {
                ChingaoSettingRow(title: "跑步配置") {
                    if status.config.isConfigured {
                        Text(verbatim: model.planSummary(status.config))
                    } else {
                        Text("未设置").foregroundStyle(.orange)
                    }
                }
            }
            Button {
                editor = .schedule
            } label: {
                ChingaoSettingRow(title: "定时") {
                    if !status.config.isConfigured {
                        Text("先完成跑步配置")
                    } else if status.config.schedule.enabled {
                        Text(verbatim: status.config.schedule.summary)
                    } else {
                        Text("未开启")
                    }
                }
            }
            .disabled(!status.config.isConfigured)
        } header: {
            StepHeader(title: "跑步", badge: status.config.isConfigured ? .done("已保存") : .todo("未设置"))
        } footer: {
            Text("场地、路线与跑步参数保存在服务器上。在校园页的「校园跑」手动开始，或开启定时由服务器按时自动跑步。")
        }
    }

    // MARK: - 数据

    private var dataSection: some View {
        Section {
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                ProgressButtonLabel(title: "清空创高数据", isLoading: pending == .clear)
            }
            .disabled(pending != nil)
            .confirmationDialog("清空服务器上的创高数据？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { clear() }
            } message: {
                Text("将删除创高账号、路线、配置与任务记录，进行中的跑步不再提交。电费守护不受影响，已提交到创高的成绩不会撤回。")
            }
        } footer: {
            Text("更换创高账号前需要先清空。")
        }
    }

    // MARK: - 动作

    private func upload(_ status: ChingaoStatus) {
        let account = status.credentialsSet ? status.username : username.trimmingCharacters(in: .whitespaces)
        let secret = password
        pending = .credentials
        Task {
            defer { pending = nil }
            do {
                try await model.uploadCredentials(username: account, password: secret)
                password = ""
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func clear() {
        pending = .clear
        Task {
            defer { pending = nil }
            do {
                try await model.clearAll()
                password = ""
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}

/// sheet 设置行：标题 + 右侧取值 + 手补的 chevron（与 push 行观感一致）。
/// 用 Color.primary/secondary 而非层级样式：Button 里的 .primary/.secondary 会解析成主题色；
/// 也因此禁用态要自己变灰
private struct ChingaoSettingRow<Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let value: Value
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            Spacer(minLength: 8)
            value
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .opacity(isEnabled ? 1 : 0.6)
        .contentShape(Rectangle())
    }
}

// MARK: - 页面状态类型

private enum Pending {
    case credentials, clear
}

private enum Editor: String, Identifiable {
    case config, schedule
    var id: String { rawValue }
}
