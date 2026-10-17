import SwiftUI

/// 校园跑（创高守护）：由自建守护服务器代为跑步并提交创高成绩，与电费守护共用服务器和设备连接凭证。
/// 主页只放状态与操作：状态卡（进行中任务的进度/取消；就绪时卡内「开始跑步」，二次确认）→
/// 设置（创高账号 push、跑步配置 / 定时 sheet 编辑）→ 记录（最近一次、跑步任务、创高成绩）。
/// 「开始跑步」不放底部通栏（用户反馈容易误触），也不在页面上画地图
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

    @State private var pending: Pending?
    @State private var actionError: String?
    @State private var failedRun: ChingaoRun?
    @State private var confirmStart = false
    @State private var confirmCancel = false
    @State private var editor: Editor?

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
                statusSection(status)
                settingsSection(status)
                historySection(status)
            }
        }
        .overlay { gateOverlay }
        .navigationTitle("校园跑")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await model.load()
        }
        .task(id: connected) {
            guard connected else { return }
            await model.load()
        }
        // 有活动任务时轮询，状态变化（准备 → 跑步 → 提交 → 确认）重新计时
        .task(id: activeRun.map { "\($0.id)/\($0.state.rawValue)" }) {
            await model.pollWhileActive()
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
        .alert("未能开始跑步", isPresented: .init(
            get: { failedRun != nil },
            set: { if !$0 { failedRun = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: failedRun?.error ?? "")
        }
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
                    GuardianSettingsPage(returnsAfterConnecting: true)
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

    // MARK: - 状态卡

    private func statusSection(_ status: ChingaoStatus) -> some View {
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
            } else if status.credentialsSet && status.config.isConfigured {
                startButton(status)
            }

            if let error = model.refreshError {
                NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                    Text(verbatim: error)
                }
            }
        }
    }

    /// 卡内的开始按钮：只在就绪且没有进行中任务时出现，点按后二次确认（不做常驻底部通栏，防误触）
    private func startButton(_ status: ChingaoStatus) -> some View {
        Button {
            confirmStart = true
        } label: {
            ZStack {
                Text("开始跑步")
                    .opacity(pending == .start ? 0 : 1)
                if pending == .start {
                    ProgressView()
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(pending != nil)
        .padding(.vertical, 4)
        .confirmationDialog("现在开始跑步？", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("开始跑步") { start() }
        } message: {
            Text(startMessage(status))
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

    private var overview: ChingaoOverview { ChingaoOverview(status) }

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

    // MARK: - 设置

    private func settingsSection(_ status: ChingaoStatus) -> some View {
        Section("设置") {
            NavigationLink {
                ChingaoAccountPage(model: model, scuUsername: scuUsername)
            } label: {
                settingLabel("创高账号", systemImage: "person.crop.circle") {
                    if status.credentialsSet {
                        Text(verbatim: status.username)
                    } else {
                        Text("未上传").foregroundStyle(.orange)
                    }
                }
            }
            Button {
                editor = .config
            } label: {
                settingLabel("跑步配置", systemImage: "slider.horizontal.3", chevron: true) {
                    if status.config.isConfigured {
                        Text(verbatim: configSummary(status.config))
                    } else {
                        Text("未设置").foregroundStyle(.orange)
                    }
                }
            }
            Button {
                editor = .schedule
            } label: {
                settingLabel("定时", systemImage: "alarm", chevron: true) {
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
        }
    }

    private func settingLabel<Value: View>(
        _ title: LocalizedStringKey, systemImage: String, chevron: Bool = false,
        @ViewBuilder value: () -> Value
    ) -> some View {
        ChingaoSettingRow(title: title, systemImage: systemImage, chevron: chevron, value: value())
    }

    /// 预计结束里程 · 场地；场地未加载时先显示距离驱动模式
    private func configSummary(_ config: ChingaoConfig) -> String {
        let target: String
        if let field = model.field(id: config.fieldID) {
            let km = ChingaoFormat.number(ChingaoEstimate.distanceMeters(options: config.options, field: field, conservative: false) / 1000, digits: 2...2)
            target = String(localized: "约 \(km) 公里")
        } else {
            target = String(localized: "按距离结束")
        }
        let place = model.field(id: config.fieldID)?.name ?? model.route(id: config.routeID)?.name
        return [target, place].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - 记录

    private func historySection(_ status: ChingaoStatus) -> some View {
        Section {
            if activeRun == nil, let latest = status.latestRun {
                NavigationLink {
                    ChingaoRunDetailPage(model: model, run: latest)
                } label: {
                    ChingaoRunRow(run: latest)
                }
            }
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
        } header: {
            Text("记录")
        } footer: {
            Text("跑步任务是服务器上的执行记录；创高成绩是创高 App 里的运动记录与学期统计。")
        }
    }

    // MARK: - 动作

    private func startMessage(_ status: ChingaoStatus) -> String {
        let minutes = status.config.options.durationSeconds / 60
        let field = model.field(id: status.config.fieldID)?.name ?? String(localized: "所选场地")
        let route = model.route(id: status.config.routeID)?.name ?? String(localized: "所选路线")
        return String(localized: "服务器将在「\(field)」沿「\(route)」跑步，略超最低里程并满足最短时长后结束，最多运行 \(minutes) 分钟。提交前可以取消。")
    }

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
}

/// 设置行：图标 + 标题 + 右侧取值（sheet 行手动补 chevron，与 push 行观感一致）。
/// 用 Color.primary/secondary 而非层级样式：Button 里的 .primary/.secondary 会解析成主题色；
/// 也因此禁用态要自己变灰
private struct ChingaoSettingRow<Value: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    let chevron: Bool
    let value: Value
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            Text(title)
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            Spacer(minLength: 8)
            value
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        }
        .opacity(isEnabled ? 1 : 0.6)
        .contentShape(Rectangle())
    }
}

// MARK: - 页面状态类型

private enum Pending {
    case start, cancel
}

private enum Editor: String, Identifiable {
    case config, schedule
    var id: String { rawValue }
}

/// 状态卡头部（「守护」页的校园跑功能行同口径）
enum ChingaoOverview {
    case incomplete, preparing, running, submitting, verifying, scheduled, idle

    init(_ status: ChingaoStatus?) {
        guard let status else {
            self = .idle
            return
        }
        if let run = status.activeRun {
            switch run.state {
            case .preparing: self = .preparing
            case .running: self = .running
            case .submitting: self = .submitting
            default: self = .verifying
            }
        } else if !status.credentialsSet || !status.config.isConfigured {
            self = .incomplete
        } else if status.config.schedule.enabled, status.nextRunDate != nil {
            self = .scheduled
        } else {
            self = .idle
        }
    }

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
