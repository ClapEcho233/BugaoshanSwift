import SwiftUI

/// 选课：状态卡（选课是否开放 + 抢课状态；卡内「开始抢课」二次确认、「停止抢课」）→ 运行（查询间隔）
/// → 抢课队列 → 已选课程（退课，按钮上二次确认）→ 抢课日志。搜课、选课在右上角搜索页。
/// 「开始抢课」不做底部通栏（同校园跑：用户反馈常驻通栏容易误触）。
/// 运行位置可选守护服务器：队列照样在这里编辑，抢课由服务器跑（页面打开时每 3 秒拉一次进度）
struct CourseSelectPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        CourseSelectPageContent(grab: environment.courseGrab, guardian: environment.guardian)
    }
}

private struct CourseSelectPageContent: View {
    @EnvironmentObject private var environment: AppEnvironment
    @ObservedObject var grab: CourseGrabCenter
    /// AppEnvironment 不转发 guardian 的变化：连接状态要直接观察（见 docs/agents/ui-guardian.md）
    @ObservedObject var guardian: GuardianManager
    @StateObject private var model: CourseSelectModel

    @State private var needsLogin = false
    @State private var showSearch = false
    @State private var confirmStart = false
    @State private var editor: GrabEditorContext?
    @State private var pendingDrop: SelectedCourse?
    @State private var actionResult: CourseSelectModel.ActionResult?

    init(grab: CourseGrabCenter, guardian: GuardianManager) {
        self.grab = grab
        self.guardian = guardian
        _model = StateObject(wrappedValue: CourseSelectModel(grab: grab))
    }

    var body: some View {
        List {
            if !needsLogin {
                statusSection
                runSection
                queueSection
                selectedSection
                logSection
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if needsLogin {
                ScuLoginRequiredView("请先登录统一身份认证后选课")
                    .stateOverlayBackground()
            }
        }
        .listRefreshable {
            await load()
            await grab.refreshRemote()
        }
        .navigationTitle("选课")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("搜索课程", systemImage: "magnifyingglass") {
                    showSearch = true
                }
                .disabled(needsLogin)
            }
        }
        .navigationDestination(isPresented: $showSearch) {
            CourseSearchPage(model: model, grab: grab)
        }
        .sheet(item: $editor) { context in
            GrabTargetEditor(context: context, model: model, grab: grab)
        }
        .alert(actionResult?.succeeded == true ? "操作成功" : "操作失败", isPresented: .init(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionResult?.message ?? "")
        }
        // 队列与日志是本地数据：首帧前同步读，推入时就有内容
        .onAppear {
            grab.loadIfNeeded(viewer: environment.authBus.username)
            grab.watch()
        }
        .onDisappear {
            grab.unwatch()
        }
        .task {
            await load()
        }
        .onScuSignIn {
            if needsLogin { await load() }
        }
    }

    private func load() async {
        if !grab.isMock {
            guard await environment.scuSessionReady() else {
                needsLogin = true
                return
            }
        }
        needsLogin = false
        if let error = await model.load(), await environment.isSignedOut(after: error) {
            needsLogin = true
        }
    }

    // MARK: - 状态卡

    private var statusSection: some View {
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
                    Text(verbatim: overview.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)

            if grab.isRunning {
                cardButton("停止抢课", prominent: false) {
                    grab.stop()
                }
            } else if grab.activeCount > 0 {
                cardButton("开始抢课") {
                    confirmStart = true
                }
                .disabled(needsLogin)
                .confirmationDialog("开始抢课？", isPresented: $confirmStart, titleVisibility: .visible) {
                    Button("开始抢课") { grab.start() }
                } message: {
                    if grab.location == .guardian {
                        Text("守护服务器每 \(CourseGrabCenter.formatInterval(grab.interval))查一次队列里 \(grab.activeCount) 门课的余量，有余量就自动提交。App 关掉、锁屏也照常进行，抢到或需要处理时经 Bark 推送。")
                    } else {
                        Text("每 \(CourseGrabCenter.formatInterval(grab.interval))查一次队列里 \(grab.activeCount) 门课的余量，有余量就自动提交。抢课时屏幕保持常亮；App 退到后台会暂停，回到前台继续。")
                    }
                }
            } else {
                cardButton("搜索课程") {
                    showSearch = true
                }
                .disabled(needsLogin)
            }

            if let error = model.loadError, model.selected != nil {
                NoticeRow(systemImage: "wifi.exclamationmark", tint: .red) {
                    Text(verbatim: error)
                }
            }
            if grab.location == .guardian, let error = grab.remoteError {
                NoticeRow(systemImage: "server.rack", tint: .red) {
                    Text(verbatim: error)
                }
            }
        }
    }

    private var overview: GrabOverview {
        GrabOverview(grab: grab, phase: model.phase, isLoading: model.isLoading)
    }

    /// 状态卡内的通栏胶囊按钮（开始 / 停止 / 搜索课程）
    @ViewBuilder
    private func cardButton(
        _ title: LocalizedStringKey, prominent: Bool = true, action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        Group {
            if prominent {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(.vertical, 4)
    }

    // MARK: - 运行

    private var runSection: some View {
        Section {
            if grab.supportsRemote {
                Picker("运行位置", selection: Binding(get: { grab.location }, set: { grab.setLocation($0) })) {
                    Text("本机").tag(CourseGrabCenter.RunLocation.device)
                    Text("守护服务器").tag(CourseGrabCenter.RunLocation.guardian)
                }
                .pickerStyle(.menu)
                .disabled(grab.isRunning || (grab.location == .device && !guardian.loggedIn))
            }
            Picker("查询间隔", selection: Binding(get: { grab.interval }, set: { grab.setInterval($0) })) {
                ForEach(GrabPacing.intervals, id: \.self) { value in
                    Text(verbatim: CourseGrabCenter.formatInterval(value)).tag(value)
                }
            }
            .pickerStyle(.menu)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if grab.supportsRemote {
                    if grab.location == .guardian {
                        Text("守护服务器用你的统一认证账号抢课，App 关掉、锁屏也照常进行；抢到或需要处理时经 Bark 推送（「我的 → 守护 → 通知 → 选课」）。")
                    } else if guardian.loggedIn {
                        Text("本机抢课只在 App 位于前台时进行；要锁屏后继续抢，把运行位置换成守护服务器。")
                    } else {
                        Text("本机抢课只在 App 位于前台时进行。连接守护服务器（「我的 → 守护」）后可以交给服务器抢，App 关掉也照常进行。")
                    }
                }
                Text("间隔越短越早发现余量，也越容易被教务限流（「请勿频繁刷新」）；限流或网络出错时自动加倍等待，最长 30 秒，恢复后回到设定间隔。")
            }
        }
    }

    // MARK: - 抢课队列

    private var queueSection: some View {
        Section {
            ForEach(grab.targets) { target in
                Button {
                    editor = GrabEditorContext(target: target, isNew: false)
                } label: {
                    GrabTargetRow(target: target, isRunning: grab.isRunning)
                }
                .swipeActions(edge: .trailing) {
                    Button("移出", role: .destructive) {
                        withAnimation { grab.remove(target.courseId) }
                    }
                    if !target.status.isActive {
                        Button("重新抢") {
                            grab.reactivate(target.courseId)
                        }
                        .tint(.blue)
                    }
                }
            }
            .onMove { from, to in
                grab.move(fromOffsets: from, toOffset: to)
            }
            Button {
                showSearch = true
            } label: {
                Label("添加课程", systemImage: "plus")
            }
            .disabled(needsLogin)
        } header: {
            Text("抢课队列 · \(grab.targets.count)")
        } footer: {
            Text("预选阶段不限人数、结束后统一抽签，直接选课即可；正选与补退选按容量先到先得，满员的课加入队列后，有人退课时自动选上。左滑移出，长按拖动调整顺序。")
        }
    }

    // MARK: - 已选课程

    @ViewBuilder
    private var selectedSection: some View {
        Section {
            if let selected = model.selected {
                if selected.isEmpty {
                    Text("还没有选课")
                        .foregroundStyle(.secondary)
                }
                ForEach(selected) { course in
                    selectedRow(course)
                }
            } else if let error = model.loadError, !model.isLoading {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: error)
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        Task { await load() }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取已选课程…")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            if let selected = model.selected {
                Text("已选课程 · \(selected.count)")
            } else {
                Text("已选课程")
            }
        }
    }

    private func selectedRow(_ course: SelectedCourse) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.name)
                Text(verbatim: [
                    "\(course.courseId)_\(course.classId)",
                    course.teacher.trimmingCharacters(in: .whitespaces),
                    CourseSelectFormat.credits(course.credits),
                    course.property,
                ].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(verbatim: course.statusName)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                pendingDrop = course
            } label: {
                ProgressButtonLabel(title: "退课", isLoading: model.busy.contains(course.id), trailing: false)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(.red)
            .disabled(model.busy.contains(course.id) || model.phase?.isOpen != true)
            .confirmationDialog(
                "退掉「\(course.name)」？",
                isPresented: Binding(
                    get: { pendingDrop?.id == course.id },
                    set: { if !$0 { pendingDrop = nil } }),
                titleVisibility: .visible
            ) {
                Button("退课", role: .destructive) { drop(course) }
            } message: {
                // 置入 = 培养方案预置；教务通知：删掉预置课再选入会失去抽签优先级
                if course.statusCode == "016" {
                    Text("这是培养方案预置的课程，退掉后再选入会失去抽签优先级。")
                } else {
                    Text("退课后名额可能马上被别人选走。")
                }
            }
        }
    }

    private func drop(_ course: SelectedCourse) {
        Task {
            let result = await model.drop(course)
            Haptics.outcome(result.succeeded)
            if !result.succeeded { actionResult = result }
        }
    }

    // MARK: - 日志

    @ViewBuilder
    private var logSection: some View {
        let log = grab.displayLog
        if !log.isEmpty {
            Section {
                ForEach(log.suffix(5).reversed()) { entry in
                    GrabLogRow(entry: entry)
                }
                NavigationLink("全部日志") {
                    GrabLogPage(grab: grab)
                }
            } header: {
                Text("抢课日志")
            }
        }
    }
}

/// 状态卡的口径：抢课在跑时看抢课状态，否则看选课是否开放
struct GrabOverview {
    var title: LocalizedStringKey
    var detail: String
    var symbol: String
    var tint: Color

    @MainActor
    init(grab: CourseGrabCenter, phase: CourseSelectPhase?, isLoading: Bool) {
        if grab.isRunning {
            switch grab.phase {
            case .waitingForOpen(let notice):
                self.init(title: "等待选课开放", symbol: "clock", tint: .orange,
                          detail: String(localized: "\(notice) 每 \(Int(GrabPacing.closedCheckInterval)) 秒检查一次"))
            case .backingOff(let reason, let seconds):
                self.init(title: "暂时受限，稍后重试", symbol: "hourglass", tint: .orange,
                          detail: String(localized: "\(reason) · \(CourseGrabCenter.formatInterval(seconds))后重试"))
            case .suspended:
                self.init(title: "抢课已暂停", symbol: "pause", tint: .gray,
                          detail: String(localized: "App 在后台时不能抢课，回到前台后继续"))
            case .running, .idle:
                if grab.location == .guardian {
                    self.init(title: "守护服务器正在抢课", symbol: "server.rack", tint: .green,
                              detail: String(localized: "已查 \(grab.rounds) 轮 · 每 \(CourseGrabCenter.formatInterval(grab.interval))一轮"))
                } else {
                    self.init(title: "正在抢课", symbol: "scope", tint: .green,
                              detail: String(localized: "已查 \(grab.rounds) 轮 · 每 \(CourseGrabCenter.formatInterval(grab.interval))一轮"))
                }
            }
            return
        }
        switch phase {
        case .open:
            if grab.activeCount > 0 {
                self.init(title: "选课开放中", symbol: "checklist", tint: .blue,
                          detail: String(localized: "队列里有 \(grab.activeCount) 门课等待抢课"))
            } else {
                self.init(title: "选课开放中", symbol: "checklist", tint: .blue,
                          detail: String(localized: "搜索课程直接选课，满员的课可以加入抢课队列"))
            }
        case .closed(let notice):
            self.init(title: "选课未开放", symbol: "lock", tint: .gray, detail: notice)
        case nil:
            self.init(title: isLoading ? "正在查询选课状态…" : "选课状态未知", symbol: "ellipsis", tint: .gray,
                      detail: grab.activeCount > 0 ? String(localized: "队列里有 \(grab.activeCount) 门课") : "")
        }
    }

    private init(title: LocalizedStringKey, symbol: String, tint: Color, detail: String) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
    }
}

/// 队列里的一门课：课名、优先级、余量、换课设置与状态
/// 整行是 Button（点开编辑）：Button 内 .secondary 会染成主题色，文字颜色都显式写
struct GrabTargetRow: View {
    let target: GrabTarget
    var isRunning = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: target.name)
                    .foregroundStyle(Color.primary)
                Text(verbatim: "\(target.courseId) · " + String(localized: "\(target.classIds.joined(separator: " › ")) 班"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                if !target.remaining.isEmpty {
                    Text(verbatim: remainingText)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .contentTransition(.numericText())
                }
                if let drop = target.dropFirst {
                    Text("抢到后先退「\(drop.name)」\(drop.classId) 班")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if case .needsAttention(let message) = target.status {
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer(minLength: 8)
            statusBadge
        }
        .padding(.vertical, 2)
    }

    /// 「余量 01: 0 · 02: 3」按优先级顺序
    private var remainingText: String {
        let parts = target.classIds.map { id in
            target.remaining[id].map { "\(id): \($0)" } ?? "\(id): —"
        }
        return String(localized: "余量 \(parts.joined(separator: " · "))")
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch target.status {
        case .active:
            Group {
                if isRunning {
                    Text("抢课中").foregroundStyle(Color.blue)
                } else {
                    Text("等待开始").foregroundStyle(Color.secondary)
                }
            }
            .font(.caption.weight(.medium))
        case .succeeded(let classId, _):
            // 行内复合布局不用 Label（见 docs/agents/ui-patterns.md）
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                Text("已选上 \(classId) 班")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.green)
        case .needsAttention:
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.circle.fill")
                Text("需处理")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.red)
        }
    }
}

/// 日志一行：图标 + 文字 + 时刻（连续重复的写次数）
struct GrabLogRow: View {
    let entry: GrabLogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.footnote)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.text)
                    .font(.subheadline)
                HStack(spacing: 6) {
                    Text(verbatim: CourseSelectFormat.logTime(entry.at))
                    if entry.count > 1 {
                        Text("共 \(entry.count) 次")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private var symbol: String {
        switch entry.kind {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle"
        case .failure: return "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .info: return .secondary
        case .success: return .green
        case .warning: return .orange
        case .failure: return .red
        }
    }
}

/// 全部日志（最新在前）
struct GrabLogPage: View {
    @ObservedObject var grab: CourseGrabCenter
    @State private var confirmClear = false

    var body: some View {
        List {
            ForEach(grab.displayLog.reversed()) { entry in
                GrabLogRow(entry: entry)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if grab.displayLog.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "list.bullet.rectangle")
                    .stateOverlayBackground()
            }
        }
        .navigationTitle("抢课日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("清空") {
                    confirmClear = true
                }
                .disabled(grab.displayLog.isEmpty)
                .confirmationDialog("清空抢课日志？", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("清空", role: .destructive) { grab.clearLog() }
                }
            }
        }
    }
}
