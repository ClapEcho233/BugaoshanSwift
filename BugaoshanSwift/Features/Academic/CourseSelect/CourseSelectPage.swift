import SwiftUI

/// 选课：顶部分段「选课 | 抢课」（`CourseSelectMode`，记住上次的选择）。
/// 选课模式：状态卡（选课是否开放）→ 已选课程 → 日志；预选不限人数，直接选、当场换班，没有队列。
/// 抢课模式：状态卡（选课是否开放 + 抢课状态；卡内「开始抢课」二次确认、「停止抢课」）→ 查询间隔
/// → 抢课队列 → 已选课程 → 日志。已选课程左滑退课 + 弹窗确认（不放行内按钮，用户反馈太显眼容易误退）。
/// 搜课、选课在右上角搜索页。
/// 「开始抢课」不做底部通栏（同校园跑：用户反馈常驻通栏容易误触）。
/// 抢课只在守护服务器上跑（没有本机抢课，用户 2026-12-16 拍板）：队列在这里编辑，页面打开时每 3 秒拉一次进度；
/// 没连守护时队列照样能编辑，「开始抢课」换成「连接守护服务器」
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
    /// 退课弹窗标题里的课名：单独存，弹窗消失动画期间 pendingDrop 已清空，标题不会闪成「退掉「」？」
    @State private var dropTitleName = ""
    @State private var actionResult: CourseSelectModel.ActionResult?
    @AppStorage("course_select_mode") private var mode = CourseSelectMode.select

    /// 模拟数据模式配模拟服务器，不看真实连接
    private var connected: Bool { grab.isMock || guardian.loggedIn }

    init(grab: CourseGrabCenter, guardian: GuardianManager) {
        self.grab = grab
        self.guardian = guardian
        _model = StateObject(wrappedValue: CourseSelectModel(grab: grab))
    }

    var body: some View {
        List {
            if !needsLogin {
                statusSection
                if mode == .grab {
                    runSection
                    queueSection
                }
                selectedSection
                logSection
            }
        }
        .listStyle(.insetGrouped)
        .animation(.default, value: mode)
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
        // 分段控件属于顶栏（原生 safeAreaBar），同成绩页
        .pinnedTopBar {
            if !needsLogin {
                Picker("模式", selection: $mode) {
                    ForEach(CourseSelectMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .selectionFeedback(trigger: mode)
                .labelsHidden()
            }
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
            CourseSearchPage(model: model, grab: grab, mode: mode)
        }
        .sheet(item: $editor) { context in
            GrabTargetEditor(context: context, model: model, grab: grab)
        }
        // 退课确认用居中弹窗（比底部菜单更难误点）
        .alert(
            "退掉「\(dropTitleName)」？",
            isPresented: Binding(get: { pendingDrop != nil }, set: { if !$0 { pendingDrop = nil } }),
            presenting: pendingDrop
        ) { course in
            Button("退课", role: .destructive) { drop(course) }
            Button("取消", role: .cancel) {}
        } message: { course in
            // 置入 = 培养方案预置；教务通知：删掉预置课再选入会失去抽签优先级
            if course.statusCode == "016" {
                Text("这是培养方案预置的课程，退掉后再选入会失去抽签优先级。")
            } else {
                Text("退课后名额可能马上被别人选走。")
            }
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

            if grab.isRunning && mode == .select {
                // 选课模式不放抢课操作；守护服务器还在抢时给个入口切过去
                cardButton("查看抢课", prominent: false) {
                    mode = .grab
                }
            } else if grab.isRunning {
                cardButton("停止抢课", prominent: false) {
                    grab.stop()
                }
                .disabled(!connected || !grab.synced)
            } else if mode == .select {
                cardButton("搜索课程") {
                    showSearch = true
                }
                .disabled(needsLogin)
            } else if grab.activeCount > 0 && !connected {
                NavigationLink {
                    GuardianSettingsPage(returnsAfterConnecting: true)
                } label: {
                    Text("连接守护服务器")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.vertical, 4)
            } else if grab.activeCount > 0 {
                cardButton("开始抢课") {
                    confirmStart = true
                }
                .disabled(needsLogin || !grab.synced)
                .confirmationDialog("开始抢课？", isPresented: $confirmStart, titleVisibility: .visible) {
                    Button("开始抢课") { grab.start() }
                } message: {
                    Text("守护服务器每 \(CourseGrabCenter.formatInterval(grab.interval))查一次队列里 \(grab.activeCount) 门课的余量，有余量就自动提交。App 关掉、锁屏也照常进行，抢到或需要处理时经 Bark 推送。")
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
            if connected, mode == .grab || grab.isRunning, let error = grab.remoteError {
                NoticeRow(systemImage: "server.rack", tint: .red) {
                    Text(verbatim: error)
                }
            }
        } footer: {
            if mode == .select {
                Text("预选阶段不限人数、结束后统一抽签，搜到的课直接选；已选同一门课的别的班可以当场换班。正选、补退选先到先得，满员的课切到「抢课」加入队列，由守护服务器自动抢。")
            }
        }
    }

    private var overview: GrabOverview {
        GrabOverview(grab: grab, mode: mode, phase: model.phase, isLoading: model.isLoading, connected: connected)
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

    // MARK: - 查询间隔

    private var runSection: some View {
        Section {
            Picker("查询间隔", selection: Binding(get: { grab.interval }, set: { grab.setInterval($0) })) {
                ForEach(GrabPacing.intervals, id: \.self) { value in
                    Text(verbatim: CourseGrabCenter.formatInterval(value)).tag(value)
                }
            }
            .pickerStyle(.menu)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if connected {
                    Text("抢课由守护服务器用你的统一认证账号进行，App 关掉、锁屏也照常进行；抢到或需要处理时经 Bark 推送（「我的 → 守护 → 通知 → 选课」）。")
                } else {
                    Text("抢课由你自建的守护服务器进行（App 关掉、锁屏也照常），先在「我的 → 守护」中连接；没连接时队列照样可以编辑。")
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
            Text("正选与补退选按容量先到先得：满员的课加入队列后，有人退课时自动选上。预选阶段不限人数，切到「选课」直接选即可。左滑移出，长按拖动调整顺序。")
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
        } footer: {
            if model.selected?.isEmpty == false {
                Text("选课开放时左滑可以退课，退课前会再确认一次。")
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
            if model.busy.contains(course.id) {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text(verbatim: course.statusName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        // 退课收进左滑：不能一滑到底直接触发，点了还要在弹窗里确认；
        // 不用 destructive 角色（带这个角色时系统在确认前就把行划走，见 ui-course.md）
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if model.phase?.isOpen == true && !model.busy.contains(course.id) {
                Button {
                    dropTitleName = course.name
                    pendingDrop = course
                } label: {
                    Label("退课", systemImage: "minus.circle")
                }
                .tint(.red)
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

    /// 同一份日志（手动选退课 + 守护服务器），按模式叫法不同
    private var logTitle: LocalizedStringKey {
        mode == .select ? "选课日志" : "抢课日志"
    }

    @ViewBuilder
    private var logSection: some View {
        let log = grab.displayLog
        if !log.isEmpty {
            Section {
                ForEach(log.suffix(5).reversed()) { entry in
                    GrabLogRow(entry: entry)
                }
                NavigationLink("全部日志") {
                    GrabLogPage(grab: grab, title: logTitle)
                }
            } header: {
                Text(logTitle)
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
    init(grab: CourseGrabCenter, mode: CourseSelectMode, phase: CourseSelectPhase?, isLoading: Bool, connected: Bool) {
        if grab.isRunning {
            switch grab.phase {
            case .waitingForOpen(let notice):
                self.init(title: "等待选课开放", symbol: "clock", tint: .orange,
                          detail: String(localized: "\(notice) 每 \(Int(GrabPacing.closedCheckInterval)) 秒检查一次"))
            case .backingOff(let reason, let seconds):
                self.init(title: "暂时受限，稍后重试", symbol: "hourglass", tint: .orange,
                          detail: String(localized: "\(reason) · \(CourseGrabCenter.formatInterval(seconds))后重试"))
            case .running, .idle:
                self.init(title: "守护服务器正在抢课", symbol: "server.rack", tint: .green,
                          detail: String(localized: "已查 \(grab.rounds) 轮 · 每 \(CourseGrabCenter.formatInterval(grab.interval))一轮"))
            }
            return
        }
        switch phase {
        case .open where mode == .select:
            self.init(title: "选课开放中", symbol: "checklist", tint: .blue,
                      detail: String(localized: "搜索课程直接选课，换班当场退旧选新"))
        case .open:
            if grab.activeCount > 0 && !connected {
                self.init(title: "选课开放中", symbol: "checklist", tint: .blue,
                          detail: String(localized: "队列里有 \(grab.activeCount) 门课；抢课由守护服务器进行，连接后才能开始"))
            } else if grab.activeCount > 0 {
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
                      detail: mode == .grab && grab.activeCount > 0 ? String(localized: "队列里有 \(grab.activeCount) 门课") : "")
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
    var title: LocalizedStringKey = "抢课日志"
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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("清空") {
                    confirmClear = true
                }
                .disabled(grab.displayLog.isEmpty)
                .confirmationDialog("清空日志？", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("清空", role: .destructive) { grab.clearLog() }
                }
            }
        }
    }
}
