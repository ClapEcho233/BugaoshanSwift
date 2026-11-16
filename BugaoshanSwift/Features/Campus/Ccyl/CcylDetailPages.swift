import SwiftUI

/// 详情页报名/取消成功后告知列表页（`CcylStore.noteSignUpChange`）
typealias CcylSignUpChangeHandler = @MainActor (_ activityId: String, _ signedUp: Bool) -> Void

// MARK: - 活动详情 + 报名（activity_detail_page.dart）

struct CcylActivityDetailPage: View {
    let api: CcylApiService
    let activityId: String
    /// 自动签调度器（调用方显式传入；手动签到/签退与状态展示用）
    @ObservedObject var signManager: CcylAutoSignManager
    /// 报名/取消成功后调用：「已报名」tab 再出现时据此更新，返回后不必下拉刷新
    var onSignUpChange: CcylSignUpChangeHandler? = nil

    @State private var detail: CcylService.ActivityDetail?
    @State private var signedUp = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var actionLoading = false
    @State private var toastMessage: String?
    @State private var scoreTypePicker: [CyclScoreType]?
    @State private var showCancelConfirm = false
    @State private var posterFailed = false
    /// 手动签到/签退全流程追踪（每次点击重置）
    @State private var signTrace: [CcylSignTraceLine] = []
    @State private var signRunning: CcylAutoSignPlanner.Kind?

    var body: some View {
        // 单一稳定 List + 状态覆盖层：加载/失败切换不重建导航栏
        List {
            if let detail {
                content(detail)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if detail == nil {
                ListStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .listRefreshable { await load() }
        // 主操作「报名」：底部通栏大按钮。报名期外改为不可点的说明；已报名时不占底栏：
        // 取消报名在列表末尾并二次确认（原红色通栏紧贴签到按钮，易误触）
        .safeAreaBar(edge: .bottom) {
            if let detail {
                signUpBar(detail.activity)
            }
        }
        .navigationTitle("活动详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if detail == nil { await load() }
        }
        .alert("提示", isPresented: Binding(
            get: { toastMessage != nil }, set: { if !$0 { toastMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: toastMessage ?? "")
        }
        .sheet(isPresented: Binding(
            get: { scoreTypePicker != nil }, set: { if !$0 { scoreTypePicker = nil } }
        )) {
            if let scoreTypes = scoreTypePicker {
                scoreTypeSheet(scoreTypes)
            }
        }
    }

    @ViewBuilder
    private func content(_ detail: CcylService.ActivityDetail) -> some View {
        let activity = detail.activity
        let lib = detail.activityLib
        if !posterFailed, let url = URL(string: activity.poster), !activity.poster.isEmpty {
            Section {
                CcylPoster(url: url) { posterFailed = true }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        Section {
            header(activity, lib: lib)
            stats(activity, lib: lib)
        }
        Section("时间地点") {
            CcylInfoRow("活动时间", icon: "clock", value: CcylTimeDisplay.friendly(activity.startTime, activity.endTime))
            CcylInfoRow("报名时间", icon: "calendar.badge.plus", value: CcylTimeDisplay.friendly(activity.enrollStartTime, activity.enrollEndTime))
            locationRow(activity)
            if !showsSignPanel(activity) {
                CcylInfoRow("签到要求", icon: "checkmark.seal") {
                    signRequirementText(activity)
                }
            }
        }
        if showsSignPanel(activity) {
            signSection(activity)
        }
        if !signTrace.isEmpty {
            signTraceSection(signTrace)
        }
        infoSection(activity, lib: lib)
        if let describe = [activity.describe, lib?.describe].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            Section("活动介绍") {
                CcylExpandableText(text: describe)
            }
        }
        if CcylSignUpState.canCancel(activity, signedUp: signedUp) {
            cancelSignUpSection
        }
    }

    /// 标题 + 阶段/已报名/级别/五育徽标
    private func header(_ activity: CyclActivity, lib: CyclActivityLib?) -> some View {
        let phase = CcylPhase.of(activity)
        let quality = CcylQuality.first(of: lib?.quality ?? activity.quality)
        let level = CcylLevel.name(code: activity.level.isEmpty ? lib?.level ?? "" : activity.level, fallback: lib?.levelName)
        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: activity.displayName)
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if signedUp {
                    CcylBadge(Text("已报名"), tint: .green)
                }
                if let phase {
                    CcylBadge(phase.label, tint: phase.tint)
                }
                if let level {
                    CcylBadge(Text(verbatim: level), tint: .secondary)
                }
                if let quality {
                    CcylBadge(Text(verbatim: quality.label), tint: quality.tint)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// 学时 | 星级 | 名额 三个并列数字
    private func stats(_ activity: CyclActivity, lib: CyclActivityLib?) -> some View {
        let starName = activity.starName ?? lib?.starName
        let rawStar = activity.star.isEmpty ? lib?.star : activity.star
        return HStack(spacing: 4) {
            CcylStatCell(title: "学时") {
                Text(verbatim: CcylHours.text(activity.classHour))
            }
            Divider()
            CcylStatCell(title: "星级") {
                if CcylStarRating.parse(starName: starName, raw: rawStar) != nil || starName?.isEmpty == false {
                    CcylStarRating(starName: starName, rawStar: rawStar, font: .footnote)
                } else {
                    Text(verbatim: "—")
                }
            }
            Divider()
            CcylStatCell(title: "名额") {
                // 99999 是组织方填的「不限」
                if activity.quota >= 9999 {
                    Text("不限")
                } else {
                    Text(verbatim: activity.quota > 0 ? "\(activity.quota)" : "—")
                }
            }
        }
        .padding(.vertical, 6)
    }

    /// 地点：有坐标时点按在地图中打开
    @ViewBuilder
    private func locationRow(_ activity: CyclActivity) -> some View {
        let address = activity.activityAddress ?? ""
        if let coordinate = activity.coordinate,
           let url = CcylLinkInfoRow.mapURL(lon: coordinate.lon, lat: coordinate.lat, name: address.isEmpty ? activity.displayName : address) {
            CcylLinkInfoRow(title: "地点", icon: "mappin.and.ellipse", value: address.isEmpty ? "—" : address, url: url)
        } else {
            CcylInfoRow("地点", icon: "mappin.and.ellipse", value: address)
        }
    }

    /// 主办方/性质：详情接口 activity 字段常为空，回退 activityLib（同 Flutter detail 页）
    private func infoSection(_ activity: CyclActivity, lib: CyclActivityLib?) -> some View {
        let libOrgName = lib?.orgName ?? ""
        let organizer = libOrgName.isEmpty ? activity.orgName : libOrgName
        let target = activity.activityTargetName ?? ""
        let mobile = activity.mobile ?? ""
        return Section("活动信息") {
            CcylInfoRow("主办方", icon: "building.2", value: organizer)
            CcylInfoRow("能力类型", icon: "point.3.connected.trianglepath.dotted", value: lib?.scoreTypeNames ?? "")
            if !target.isEmpty {
                CcylInfoRow("参与对象", icon: "person.2", value: target)
            }
            if let url = CcylLinkInfoRow.phoneURL(mobile) {
                CcylLinkInfoRow(title: "联系电话", icon: "phone", value: mobile, url: url)
            } else {
                CcylInfoRow("联系电话", icon: "phone", value: mobile)
            }
        }
    }

    // MARK: 报名 / 取消报名

    @ViewBuilder
    private func signUpBar(_ activity: CyclActivity) -> some View {
        switch CcylSignUpState.of(activity, signedUp: signedUp) {
        case .available:
            CcylPrimaryActionButton(isLoading: actionLoading, isDestructive: false) {
                Task { await startSignUp() }
            } label: {
                Text("报名")
            }
        case .notStarted(let start):
            let time = CcylTimeDisplay.friendly(start: start, end: nil)
            CcylPrimaryActionButton(isLoading: false, isDestructive: false, isDisabled: true) {} label: {
                Text("\(time) 开始报名")
            }
        case .closed:
            CcylPrimaryActionButton(isLoading: false, isDestructive: false, isDisabled: true) {} label: {
                Text("报名已截止")
            }
        case .hidden:
            EmptyView()
        }
    }

    /// 取消报名：列表末尾的红字行 + 从该行弹出的二次确认
    private var cancelSignUpSection: some View {
        Section {
            Button(role: .destructive) {
                showCancelConfirm = true
            } label: {
                ZStack {
                    Text("取消报名")
                        .opacity(actionLoading ? 0 : 1)
                    if actionLoading {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(actionLoading)
            // 对话框挂在按钮上：iOS 26+ 以气泡形式从来源视图弹出
            .confirmationDialog("确定取消报名？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                Button("取消报名", role: .destructive) {
                    Task { await cancelSignUp() }
                }
                Button("暂不取消", role: .cancel) {}
            } message: {
                Text("取消后如需参加，要在报名时间内重新报名")
            }
        }
    }

    private func scoreTypeSheet(_ scoreTypes: [CyclScoreType]) -> some View {
        NavigationStack {
            List {
                Section {
                    ForEach(scoreTypes) { type in
                        Button {
                            scoreTypePicker = nil
                            Task { await performSignUp(type) }
                        } label: {
                            HStack {
                                Text(verbatim: type.name)
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                Text("当前 \(type.value)")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("报名成功后，这场活动的学时计入所选能力类型")
                }
            }
            .navigationTitle("选择希望提升的能力类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        scoreTypePicker = nil
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 手动签到/签退（模拟活动地点坐标，全流程可视化）

    /// 签到区只在已报名（或本机签过）时出现：未报名时服务端必然拒绝，两列按钮只是噪音，
    /// 改为「时间地点」里一行签到要求
    private func showsSignPanel(_ activity: CyclActivity) -> Bool {
        let record = signManager.records[activityId]
        return signedUp || record?.signInDone == true || record?.signOutDone == true
    }

    private func signRequirementText(_ activity: CyclActivity) -> Text {
        switch (activity.isSignIn == "1", activity.isSignOut == "1") {
        case (true, true): Text("签到和签退")
        case (true, false): Text("只需签到")
        case (false, true): Text("只需签退")
        case (false, false): Text("无需签到")
        }
    }

    /// 活动有效坐标（gcj02；组织方建活动时经 chooseLocation 设置）
    private var signCoords: (lon: Double, lat: Double)? {
        detail?.activity.coordinate
    }

    /// 签到、签退并排两列（成对操作同一行）：每列上为完成状态，下为该项的模拟定位按钮。
    /// 活动不要求、本机也没签过的一项不占列；按钮用浅色描边样式，不与主操作抢视觉
    @ViewBuilder
    private func signSection(_ activity: CyclActivity) -> some View {
        let record = signManager.records[activityId]
        let needsSignIn = activity.isSignIn == "1"
        let needsSignOut = activity.isSignOut == "1"
        let showsSignIn = needsSignIn || record?.signInDone == true
        let showsSignOut = needsSignOut || record?.signOutDone == true
        if showsSignIn || showsSignOut {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if showsSignIn {
                        signColumn(.signIn, record: record, canSign: needsSignIn && signCoords != nil)
                    }
                    if showsSignIn && showsSignOut {
                        Divider()
                    }
                    if showsSignOut {
                        signColumn(.signOut, record: record, canSign: needsSignOut && signCoords != nil)
                    }
                }
                .padding(.vertical, 6)
                if signCoords == nil && (needsSignIn || needsSignOut) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                        Text("活动未设置地点坐标，无法发起签到/签退")
                    }
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            } header: {
                Text("签到 / 签退")
            } footer: {
                if signCoords != nil && !signedUp {
                    Text("当前账号未报名此活动，服务端将拒绝签到")
                } else if needsSignIn || needsSignOut {
                    Text("模拟定位用活动地点的坐标提交，与扫码签到等效；也可在「已报名」开启自动签到签退")
                }
            }
        }
    }

    private func signColumn(_ kind: CcylAutoSignPlanner.Kind, record: CcylSignRecord?, canSign: Bool) -> some View {
        let isSignIn = kind == .signIn
        let done = isSignIn ? record?.signInDone == true : record?.signOutDone == true
        let doneAt = isSignIn ? record?.signInAt : record?.signOutAt
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: done ? "checkmark" : (isSignIn ? "figure.walk.arrival" : "figure.walk.departure"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(done ? Color.green : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(done ? Color.green.opacity(0.15) : Color(.tertiarySystemFill), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    (isSignIn ? Text("签到") : Text("签退"))
                        .font(.subheadline.weight(.semibold))
                    signStatusText(isSignIn: isSignIn, done: done, at: doneAt)
                        .font(.caption)
                        .foregroundStyle(done ? Color.green : Color.secondary)
                }
            }
            if canSign {
                manualSignButton(kind, done: done)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 本机记录的完成状态：「已签到 09:32」/「未签到」（时刻按北京时间）
    private func signStatusText(isSignIn: Bool, done: Bool, at: Date?) -> Text {
        guard done else { return isSignIn ? Text("未签到") : Text("未签退") }
        guard let at else { return isSignIn ? Text("已签到") : Text("已签退") }
        let time = CcylAutoSignManager.checkTimeFormatter.string(from: at)
        return isSignIn ? Text("已签到 \(time)") : Text("已签退 \(time)")
    }

    private func manualSignButton(_ kind: CcylAutoSignPlanner.Kind, done: Bool) -> some View {
        Button {
            Task { await runManualSign(kind) }
        } label: {
            HStack(spacing: 6) {
                if signRunning == kind {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "location.fill")
                        .font(.footnote)
                }
                manualSignTitle(kind, done: done)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
        }
        // 非 plain 样式：同一行两个按钮各自响应，不会整行点击同时触发
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(kind == .signIn ? .green : .orange)
        .disabled(signRunning != nil)
    }

    private func manualSignTitle(_ kind: CcylAutoSignPlanner.Kind, done: Bool) -> Text {
        switch (kind, done) {
        case (.signIn, false): Text("模拟定位签到")
        case (.signIn, true): Text("重新签到")
        case (.signOut, false): Text("模拟定位签退")
        case (.signOut, true): Text("重新签退")
        }
    }

    private func runManualSign(_ kind: CcylAutoSignPlanner.Kind) async {
        guard signRunning == nil else { return }
        guard let coords = signCoords else {
            signTrace = [CcylSignTraceLine(style: .error, title: "无法发起", detail: "活动未设置地点坐标（组织方建活动时未选点），服务端签到需要坐标")]
            return
        }
        signRunning = kind
        defer { signRunning = nil }
        signTrace = []

        let path = kind == .signIn ? "/app/activity/sign-in-act" : "/app/activity/sign-out-act"
        appendTrace(.step, "准备", "活动 \(activityId)\n\(detail?.activity.displayName ?? "")")
        appendTrace(.step, "定位（模拟活动地点）",
                    "不使用设备 GPS，直接采用活动自身坐标（gcj02）：\nlon=\(coords.lon)  lat=\(coords.lat)\n与扫码签到等价：服务端距离校验以活动地点为原点计算，此坐标必然通过")
        if let account = await signManager.accountLabel() {
            appendTrace(.step, "账号", account)
        } else {
            appendTrace(.step, "账号", "第二课堂未登录，将自动走统一认证重新登录")
        }
        appendTrace(.step, "请求",
                    "POST \(CcylService.apiBase)\(path)\nHeader: token=***\nBody: {\"id\":\"\(activityId)\",\"lon\":\(coords.lon),\"lat\":\(coords.lat)}")

        let outcome = kind == .signIn
            ? await signManager.manualSignIn(activityId: activityId, lon: coords.lon, lat: coords.lat)
            : await signManager.manualSignOut(activityId: activityId, lon: coords.lon, lat: coords.lat)
        Haptics.outcome(outcome.success)

        appendTrace(
            outcome.success ? .success : .error,
            "响应（\(outcome.elapsedMs)ms）",
            "\(outcome.success ? "code=0 成功" : "code≠0 业务失败")\nmsg=\"\(outcome.message)\""
        )
        let conclusion: String
        if outcome.success && outcome.terminal {
            conclusion = "服务端返回终态文案（\(outcome.message)），视为已\(kind == .signIn ? "签到" : "签退")，状态已同步到「已报名」列表"
        } else if outcome.success {
            conclusion = "\(kind == .signIn ? "签到" : "签退")成功，状态已同步到「已报名」列表"
        } else {
            conclusion = "失败：\(outcome.message)。可稍后重试，或开启「已报名」页的自动签到签退"
        }
        appendTrace(outcome.success ? .success : .warning, "结论", conclusion)
    }

    private func appendTrace(_ style: CcylSignTraceLine.Style, _ title: String, _ detail: String) {
        signTrace.append(CcylSignTraceLine(style: style, title: title, detail: detail))
    }

    private func signTraceSection(_ lines: [CcylSignTraceLine]) -> some View {
        Section {
            ForEach(lines) { line in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.title)
                            .font(.subheadline.weight(.medium))
                        if let detail = line.detail {
                            Text(verbatim: detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                } icon: {
                    Image(systemName: line.style.icon)
                        .foregroundStyle(line.style.color)
                }
            }
        } header: {
            Text("签到全流程（\(lines.count) 步）")
        }
    }

    // MARK: - 报名流程

    /// 报名：先取能力类型，再由用户在 sheet 里选一项提交
    private func startSignUp() async {
        guard !actionLoading else { return }
        actionLoading = true
        defer { actionLoading = false }
        do {
            guard let libId = detail?.activity.activityLibraryId ?? detail?.activityLib?.activityLibraryId,
                  !libId.isEmpty else {
                toastMessage = String(localized: "操作失败")
                return
            }
            let scoreTypes = try await api.getActivityScoreTypes(activityLibraryId: libId)
            if scoreTypes.isEmpty {
                toastMessage = String(localized: "暂无能力类型")
                return
            }
            scoreTypePicker = scoreTypes
        } catch {
            Haptics.failure()
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    /// 取消报名（只由二次确认对话框调用）
    private func cancelSignUp() async {
        guard !actionLoading else { return }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.cancelSignUp(activityId: activityId)
            signedUp = false
            onSignUpChange?(activityId, false)
            Haptics.success()
            toastMessage = String(localized: "取消报名成功")
        } catch {
            Haptics.failure()
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func performSignUp(_ type: CyclScoreType) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.signUpActivity(activityId: activityId, scoreType: type.code ?? "")
            signedUp = true
            onSignUpChange?(activityId, true)
            Haptics.success()
            toastMessage = String(localized: "报名成功")
        } catch {
            Haptics.failure()
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let d = try await api.getActivityDetail(activityId: activityId)
            detail = d
            signedUp = d.signUp
        } catch {
            // 有旧数据时保留，只在首次失败显示错误
            if detail == nil {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }
}

// MARK: - 活动系列详情（activity_lib_detail_page.dart）

struct CcylActivityLibDetailPage: View {
    let api: CcylApiService
    let signManager: CcylAutoSignManager
    let activityLibraryId: String
    /// 哪些场次已报名（标在活动行上）；其下活动详情里报名/取消也记到这里
    @ObservedObject var store: CcylStore

    @State private var detail: CcylService.LibDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var actionLoading = false
    @State private var toastMessage: String?
    @State private var showCancelConfirm = false

    var body: some View {
        List {
            if let detail {
                content(detail)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if detail == nil {
                ListStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .listRefreshable { await load() }
        // 「预约」= 本系列发布新活动时通知（H5 只在系列还没有活动时提供）。没有活动时它是
        // 唯一的操作，放底部通栏；已有活动时主操作是去活动里报名，预约退到列表末尾一行
        .safeAreaBar(edge: .bottom) {
            if let detail, !detail.subscribed, detail.activities.isEmpty {
                CcylPrimaryActionButton(isLoading: actionLoading, isDestructive: false) {
                    Task { await subscribe() }
                } label: {
                    Text("预约")
                }
            }
        }
        .navigationTitle("活动系列")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if detail == nil { await load() }
        }
        // 与系列详情并行：活动行的「已报名」来自「已报名」列表
        .task {
            await store.loadMineIfNeeded(api)
        }
        .alert("提示", isPresented: Binding(
            get: { toastMessage != nil }, set: { if !$0 { toastMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: toastMessage ?? "")
        }
    }

    @ViewBuilder
    private func content(_ detail: CcylService.LibDetail) -> some View {
        let lib = detail.activityLib
        let now = Date()
        let signedUpIds = store.signedUpActivityIds
        Section {
            header(lib, subscribed: detail.subscribed)
            stats(lib, sessions: detail.activities.count)
        }
        Section {
            if detail.activities.isEmpty {
                Text("本系列还没有发布活动")
                    .foregroundStyle(.secondary)
            }
            ForEach(CcylSessionOrder.sorted(detail.activities, now: now)) { activity in
                let activityId = activity.activityId ?? activity.id
                NavigationLink {
                    CcylActivityDetailPage(
                        api: api,
                        activityId: activityId,
                        signManager: signManager,
                        onSignUpChange: store.noteSignUpChange
                    )
                } label: {
                    CcylSessionRow(activity: activity, now: now, signedUp: signedUpIds.contains(activityId))
                }
            }
        } header: {
            Text("活动安排")
        } footer: {
            if detail.activities.isEmpty && !detail.subscribed {
                Text("预约后，本系列发布新活动时第二课堂会通知你")
            }
        }
        if let describe = lib.describe, !describe.isEmpty {
            Section("活动介绍") {
                CcylExpandableText(text: describe)
            }
        }
        infoSection(lib)
        subscriptionSection(detail)
    }

    private func header(_ lib: CyclActivityLib, subscribed: Bool) -> some View {
        let organizer = [lib.orgName, CcylLevel.name(code: lib.level, fallback: lib.levelName) ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return HStack(alignment: .top, spacing: 12) {
            CcylQualityIcon(quality: CcylQuality.first(of: lib.quality))
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: lib.name)
                    .font(.title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                if !organizer.isEmpty {
                    Text(verbatim: organizer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if subscribed {
                    CcylBadge(Text("已预约"), tint: .accentColor)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// 学时 | 星级 | 活动场数
    private func stats(_ lib: CyclActivityLib, sessions: Int) -> some View {
        HStack(spacing: 4) {
            CcylStatCell(title: "学时") {
                Text(verbatim: CcylHours.text(lib.classHour))
            }
            Divider()
            CcylStatCell(title: "星级") {
                if CcylStarRating.parse(starName: lib.starName, raw: lib.star) != nil || lib.starName?.isEmpty == false {
                    CcylStarRating(starName: lib.starName, rawStar: lib.star, font: .footnote)
                } else {
                    Text(verbatim: "—")
                }
            }
            Divider()
            CcylStatCell(title: "活动") {
                Text("\(sessions) 场")
            }
        }
        .padding(.vertical, 6)
    }

    /// 系列信息：空值不显示该行
    @ViewBuilder
    private func infoSection(_ lib: CyclActivityLib) -> some View {
        let quality = CcylQuality.first(of: lib.quality)?.label ?? lib.qualityName ?? ""
        let scoreTypes = lib.scoreTypeNames ?? ""
        let hasPerson = !lib.liablePer.isEmpty || !lib.liableTer.isEmpty
        if !quality.isEmpty || !scoreTypes.isEmpty || hasPerson {
            Section("系列信息") {
                if !quality.isEmpty {
                    CcylInfoRow("五育", icon: "tag", value: quality)
                }
                if !scoreTypes.isEmpty {
                    CcylInfoRow("能力类型", icon: "point.3.connected.trianglepath.dotted", value: scoreTypes)
                }
                if !lib.liablePer.isEmpty {
                    personRow("负责人", icon: "person", name: lib.liablePer, phone: lib.liablePerPhone)
                }
                if !lib.liableTer.isEmpty {
                    personRow("指导老师", icon: "person.crop.square", name: lib.liableTer, phone: lib.liableTerPhone)
                }
            }
        }
    }

    @ViewBuilder
    private func personRow(_ title: LocalizedStringKey, icon: String, name: String, phone: String) -> some View {
        let value = [name, phone].filter { !$0.isEmpty }.joined(separator: " ")
        if let url = CcylLinkInfoRow.phoneURL(phone) {
            CcylLinkInfoRow(title: title, icon: icon, value: value, url: url)
        } else {
            CcylInfoRow(title, icon: icon, value: value)
        }
    }

    /// 已预约：末尾红字「取消预约」+ 二次确认（撤销型操作不占底栏）；
    /// 未预约且已有活动：末尾一行「预约」（没有活动时预约在底部通栏）
    @ViewBuilder
    private func subscriptionSection(_ detail: CcylService.LibDetail) -> some View {
        if detail.subscribed {
            Section {
                Button(role: .destructive) {
                    showCancelConfirm = true
                } label: {
                    actionLabel(Text("取消预约"))
                }
                .disabled(actionLoading)
                .confirmationDialog("确定取消预约？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                    Button("取消预约", role: .destructive) {
                        Task { await cancelSubscription() }
                    }
                    Button("暂不取消", role: .cancel) {}
                } message: {
                    Text("取消后，本系列发布新活动时不再通知你")
                }
            }
        } else if !detail.activities.isEmpty {
            Section {
                Button {
                    Task { await subscribe() }
                } label: {
                    actionLabel(Text("预约本系列"))
                }
                .disabled(actionLoading)
            } footer: {
                Text("预约后，本系列发布新活动时第二课堂会通知你")
            }
        }
    }

    private func actionLabel(_ text: Text) -> some View {
        ZStack {
            text.opacity(actionLoading ? 0 : 1)
            if actionLoading {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func subscribe() async {
        guard !actionLoading else { return }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.subscribeActivity(activityLibraryId: activityLibraryId)
            Haptics.success()
            toastMessage = String(localized: "预约成功")
            await load()
        } catch {
            Haptics.failure()
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func cancelSubscription() async {
        guard !actionLoading else { return }
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.cancelSubscribe(activityLibraryId: activityLibraryId)
            Haptics.success()
            toastMessage = String(localized: "取消预约成功")
            await load()
        } catch {
            Haptics.failure()
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await api.getActivityLibDetail(activityLibraryId: activityLibraryId)
        } catch {
            if detail == nil {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }
}
