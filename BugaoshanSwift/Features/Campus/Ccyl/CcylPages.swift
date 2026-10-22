import SwiftUI

// MARK: - 第二课堂主页（ccyl_page.dart）：4 Tab + 绑定门

struct CcylPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var currentIndex = 0
    @State private var showBind = false
    @State private var ccylBound = false

    private var api: CcylApiService {
        CcylApiService(auth: environment.ccylAuth)
    }

    var body: some View {
        Group {
            if environment.authBus.scuState != .ready {
                ContentUnavailableView("未登录", systemImage: "person.badge.key")
            } else if !ccylBound {
                ContentUnavailableView {
                    Label("请先绑定第二课堂账号", systemImage: "link.badge.plus")
                } description: {
                    Text("绑定第二课堂账号后即可查看活动信息")
                } actions: {
                    Button("绑定第二课堂") {
                        showBind = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                tabs
            }
        }
        .navigationTitle("第二课堂")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            ccylBound = await environment.ccylAuth.isLoggedIn()
        }
        .sheet(isPresented: $showBind) {
            CcylBindPage(api: api, scuAuth: environment.scuAuth) {
                ccylBound = true
            }
        }
    }

    private var tabs: some View {
        // 原生 TabView：iOS 26 自动液态玻璃胶囊底栏（选中胶囊高亮、
        // 滚动自动最小化/恢复均由系统托管），不用自绘
        TabView(selection: $currentIndex) {
            CcylActivitiesTab(api: api, signManager: environment.ccylAutoSign)
                .tabItem { Label("活动搜索", systemImage: "magnifyingglass") }
                .tag(0)
            CcylMyActivitiesTab(api: api, signManager: environment.ccylAutoSign)
                .tabItem { Label("我参与的活动", systemImage: "person") }
                .tag(1)
            CcylOrderedActivitiesTab(api: api, signManager: environment.ccylAutoSign)
                .tabItem { Label("预约的活动", systemImage: "bookmark") }
                .tag(2)
            CcylCreditListPage(api: api)
                .tabItem { Label("成绩单", systemImage: "doc.plaintext") }
                .tag(3)
        }
        // signManager 显式传参到各级页面：TabView/NavigationStack 的
        // environmentObject 注入对页内容/push 页均不可靠（曾致崩溃）
    }
}

// MARK: - 绑定页（ccyl_bind_page.dart）

struct CcylBindPage: View {
    let api: CcylApiService
    let scuAuth: ScuAuth
    let onBound: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("绑定第二课堂", systemImage: "link.badge.plus")
            } description: {
                Text("绑定第二课堂账号后即可查看活动信息")
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .foregroundStyle(.red)
                }
            } actions: {
                Button {
                    Task { await doBind() }
                } label: {
                    if isLoading {
                        ProgressView()
                    } else {
                        Label("打开统一认证授权页", systemImage: "arrow.up.right.square")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading)
            }
            .navigationTitle("绑定第二课堂")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func doBind() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let oauth = await CcylOAuthService.getOAuthCode(scuAuth: scuAuth)
        guard let code = oauth.code else {
            errorMessage = oauth.diagnostic ?? String(localized: "获取授权码失败")
            return
        }
        do {
            try await api.loginWithOAuthCode(code)
            onBound()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "绑定失败")
        }
    }
}

// MARK: - 活动搜索 Tab（activities_tab.dart）

struct CcylActivitiesTab: View {
    let api: CcylApiService
    /// 传递给活动系列详情页（手动签到用；本页不直接使用）
    let signManager: CcylAutoSignManager

    @State private var activities: [CyclActivity] = []
    @State private var searchText = ""
    @State private var pageNum = 1
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        list
            .task {
                // 首次进入默认展示全部活动（空关键字即全量首页，与兄弟 tab 一致）
                if activities.isEmpty {
                    await load(loadMore: false)
                }
            }
    }

    /// 液态玻璃胶囊搜索框（样式对齐系统搜索栏）
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索活动名称", text: $searchText)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    Task { await load(loadMore: false) }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    Task { await load(loadMore: false) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("清除"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }

    private var list: some View {
        // 单一稳定 List：失败/加载/空态走覆盖层（切换整个视图会连刷新状态一起换掉）
        List {
            ForEach(activities) { activity in
                NavigationLink {
                    CcylActivityLibDetailPage(api: api, signManager: signManager, activityLibraryId: activity.activityLibraryId)
                } label: {
                    CcylActivityCard(activity: activity)
                }
            }
            if hasMore {
                Button("加载更多") {
                    Task { await load(loadMore: true) }
                }
                .disabled(isLoading)
                .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            ListStateOverlay(
                isLoading: isLoading && activities.isEmpty,
                errorMessage: activities.isEmpty ? errorMessage : nil,
                // 仅搜索无结果时提示空态（空关键字即全量，不会为空）
                isEmpty: activities.isEmpty && !searchText.isEmpty,
                searchText: searchText
            ) { Task { await load(loadMore: false) } }
        }
        .listRefreshable {
            await load(loadMore: false)
        }
        // 二课 TabView 嵌在二级页内，searchable 无处挂载，故页内放搜索框，作为顶栏
        // （原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            searchField
        }
    }

    private func load(loadMore: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = loadMore ? pageNum + 1 : 1
            let results = try await api.searchActivities(pageNum: page, name: searchText)
            if loadMore {
                activities += results
                pageNum = page
            } else {
                activities = results
                pageNum = 1
            }
            hasMore = results.count >= 10
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 我参与的活动（my_activities_tab.dart）

struct CcylMyActivitiesTab: View {
    let api: CcylApiService
    /// 自动签到签退调度器（CcylPage 显式传入；卡片状态徽标同源）
    @ObservedObject var signManager: CcylAutoSignManager

    @State private var activities: [CyclActivity] = []
    @State private var pageNum = 1
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var autoSignBinding: Binding<Bool> {
        Binding(
            get: { signManager.enabled },
            set: { on in Task { await signManager.setEnabled(on) } }
        )
    }

    var body: some View {
        // 单一稳定 List + 覆盖层：刷新失败时不整体换成错误页（下拉途中替换滚动视图会错位）
        List {
            autoSignSection
            Section {
                ForEach(activities) { activity in
                    NavigationLink {
                        CcylActivityDetailPage(api: api, activityId: activity.activityId ?? activity.id, signManager: signManager)
                    } label: {
                        CcylActivityCard(
                            activity: activity,
                            signRecord: activity.activityId.flatMap { signManager.records[$0] }
                        )
                    }
                }
                if hasMore {
                    Button("加载更多") {
                        Task { await load(loadMore: true) }
                    }
                    .disabled(isLoading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: isLoading && activities.isEmpty,
                errorMessage: activities.isEmpty ? errorMessage : nil,
                // 列表始终有自动签到分区，覆盖层透明以免挡住它
                opaque: false
            ) { Task { await load(loadMore: false) } }
        }
        .listRefreshable { await load(loadMore: false) }
        .task {
            await signManager.startIfNeeded()
            if activities.isEmpty {
                await load(loadMore: false)
            }
        }
    }

    /// 自动签到签退控制区
    private var autoSignSection: some View {
        Section {
            Toggle(isOn: autoSignBinding) {
                Label("自动签到签退", systemImage: "checkmark.seal")
            }
            if signManager.enabled {
                HStack(spacing: 8) {
                    if signManager.isEvaluating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    (signManager.lastSummary.map { Text(verbatim: $0) } ?? Text("按活动开始/结束时间自动签到、签退已报名的活动"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("立即检查") {
                        Task { await signManager.evaluateNow() }
                    }
                    .font(.caption)
                    .disabled(signManager.isEvaluating)
                }
            }
        }
    }

    private func load(loadMore: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = loadMore ? pageNum + 1 : 1
            let results = try await api.getMyActivities(pageNum: page)
            if loadMore {
                activities += results
                pageNum = page
            } else {
                activities = results
                pageNum = 1
            }
            hasMore = results.count >= 10
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 预约的活动（ordered_activities_tab.dart）

struct CcylOrderedActivitiesTab: View {
    let api: CcylApiService
    /// 传递给活动系列详情页（手动签到用；本页不直接使用）
    let signManager: CcylAutoSignManager

    @State private var activities: [CyclActivity] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        // 单一稳定 List + 覆盖层：刷新失败时不整体换成错误页（下拉途中替换滚动视图会错位）
        List {
            ForEach(activities) { activity in
                NavigationLink {
                    CcylActivityLibDetailPage(api: api, signManager: signManager, activityLibraryId: activity.activityLibraryId)
                } label: {
                    CcylActivityCard(activity: activity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: isLoading && activities.isEmpty,
                errorMessage: activities.isEmpty ? errorMessage : nil
            ) { Task { await load() } }
        }
        .listRefreshable { await load() }
        .task {
            if activities.isEmpty {
                await load()
            }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            activities = try await api.getOrderedActivities()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 活动卡片

struct CcylActivityCard: View {
    let activity: CyclActivity
    /// 自动签状态（仅"我参与的活动"传入；其他列表保持 nil）
    var signRecord: CcylSignRecord? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(activity.activityName.isEmpty ? activity.name : activity.activityName)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
            // 行1：主办方 + 状态（图标列固定 14pt，与时间/地点行左边界对齐）。
            // 系列内活动无主办方：状态挂到时间行；两者皆无时状态独占一行
            if !activity.orgName.isEmpty || timeText.isEmpty {
                HStack(spacing: 6) {
                    if !activity.orgName.isEmpty {
                        cardIcon("building.2")
                        Text(activity.orgName)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    statusBadge
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            // 时间行（对应 Flutter 卡片 startTime - endTime 行）
            if !timeText.isEmpty {
                HStack(spacing: 6) {
                    cardIcon("clock")
                    Text(verbatim: timeText)
                        .lineLimit(1)
                    if activity.orgName.isEmpty {
                        Spacer(minLength: 8)
                        statusBadge
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            // 地点行（对应 Flutter 卡片 activityAddress 行）
            if let address = activity.activityAddress, !address.isEmpty {
                HStack(spacing: 6) {
                    cardIcon("mappin.and.ellipse")
                    Text(verbatim: address)
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let record = signRecord {
                signBadges(record)
            }
            // 行2：级别胶囊 + 五颗星 + 学时（统一 caption2，垂直居中对齐）
            HStack(spacing: 8) {
                if let levelName = activity.levelName, !levelName.isEmpty {
                    Text(levelName)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                CcylStarRating(starName: activity.starName, rawStar: activity.star)
                Spacer(minLength: 8)
                Text(verbatim: hourText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var statusBadge: some View {
        Text(activity.statusText)
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                (activity.doing ? Color.green : Color.gray).opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(activity.doing ? .green : .secondary)
    }

    /// 信息行图标：统一尺寸与固定列宽（各行左边界对齐的关键）
    private func cardIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.caption2)
            .frame(width: 14, alignment: .center)
    }

    private var hourText: String {
        String(format: String(localized: "%.1f 学时"), activity.classHour)
    }

    /// "startTime ~ endTime"（两侧全空则不显示）
    private var timeText: String {
        CcylTimeDisplay.range(activity.startTime, activity.endTime)
    }

    /// 自动签状态徽标（仅成功态；失败原因不往列表展示，详情页流程区查看）
    @ViewBuilder
    private func signBadges(_ record: CcylSignRecord) -> some View {
        HStack(spacing: 6) {
            if record.signInDone {
                Label("已签到", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
            if record.signOutDone {
                Label("已签退", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
    }
}

/// 活动时间短格式：同日 "MM-dd HH:mm~HH:mm"；跨日 "MM-dd HH:mm ~ MM-dd HH:mm"；
/// 解析失败或单侧缺失回退原文拼接（fallback 用于详情页空值显示"—"）
enum CcylTimeDisplay {

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()

    static func range(_ start: String?, _ end: String?, fallback: String = "") -> String {
        let s = start ?? ""
        let e = end ?? ""
        guard !s.isEmpty || !e.isEmpty else { return fallback }
        guard let sd = CcylSignDate.parse(s), let ed = CcylSignDate.parse(e) else {
            return s.isEmpty ? e : (e.isEmpty ? s : "\(s) ~ \(e)")
        }
        if BeijingTime.isSameDay(sd, ed) {
            return "\(dayFormatter.string(from: sd))~\(timeFormatter.string(from: ed))"
        }
        return "\(dayFormatter.string(from: sd)) ~ \(dayFormatter.string(from: ed))"
    }
}

/// 五颗星按填充数显示（三星 → ★★★☆☆）；解析失败回退原文字
struct CcylStarRating: View {
    var starName: String?
    var rawStar: String? = nil
    /// 与所在行的文字字号匹配（列表卡片 caption2 / 详情行 footnote）
    var font: Font = .caption2

    var body: some View {
        if let filled = Self.parse(starName: starName, raw: rawStar) {
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: i <= filled ? "star.fill" : "star")
                        .font(font)
                        .foregroundStyle(.orange)
                }
            }
        } else if let name = starName, !name.isEmpty {
            Text(verbatim: name)
                .font(font)
                .foregroundStyle(.orange)
        }
    }

    /// 解析填充数：优先原始数字字段（"3"），其次名称里的中文/阿拉伯数字（"三星级"/"3星级"）
    static func parse(starName: String?, raw: String?) -> Int? {
        if let r = raw?.trimmingCharacters(in: .whitespaces),
           let n = Int(r), (1...5).contains(n) {
            return n
        }
        let name = starName ?? ""
        let cn: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5]
        for (k, v) in cn where name.contains(k) { return v }
        if let d = name.first(where: { $0.isNumber }), let n = d.wholeNumberValue, (1...5).contains(n) {
            return n
        }
        return nil
    }
}

/// 手动签到/签退全流程追踪行（详情页展示；均为动态串，Text(verbatim:) 渲染）
struct CcylSignTraceLine: Identifiable {
    enum Style {
        case step, success, warning, error

        var icon: String {
            switch self {
            case .step: return "circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .step: return .secondary
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
                       }
        }
    }

    let id = UUID()
    let style: Style
    let title: String
    var detail: String?
}

// MARK: - 活动系列详情（activity_lib_detail_page.dart）

struct CcylActivityLibDetailPage: View {
    let api: CcylApiService
    let signManager: CcylAutoSignManager
    let activityLibraryId: String

    @State private var detail: CcylService.LibDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var actionLoading = false
    @State private var toastMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else if let detail {
                content(detail)
            }
        }
        .navigationTitle("活动系列")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("提示", isPresented: Binding(
            get: { toastMessage != nil }, set: { if !$0 { toastMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(toastMessage ?? "")
        }
    }

    private func content(_ detail: CcylService.LibDetail) -> some View {
        List {
            Section {
                Text(verbatim: detail.activityLib.name)
                    .font(.headline)
                if let describe = detail.activityLib.describe, !describe.isEmpty {
                    Text(verbatim: describe)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                infoRows(detail.activityLib)
            }
            Section("系列活动") {
                ForEach(detail.activities) { activity in
                    NavigationLink {
                        CcylActivityDetailPage(api: api, activityId: activity.activityId ?? activity.id, signManager: signManager)
                    } label: {
                        CcylActivityCard(activity: activity)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        // 主操作：底部通栏大按钮（系统自定义栏，随内容滚动边缘自动模糊）
        .safeAreaBar(edge: .bottom) {
            CcylPrimaryActionButton(
                isLoading: actionLoading,
                isDestructive: detail.subscribed
            ) {
                Task { await toggleSubscription(detail) }
            } label: {
                detail.subscribed ? Text("取消预约") : Text("预约")
            }
        }
    }

    /// 系列信息：空值不显示该行
    @ViewBuilder
    private func infoRows(_ lib: CyclActivityLib) -> some View {
        let quality = lib.qualityName ?? lib.quality.joined(separator: "、")
        let star = lib.starName ?? lib.star
        if !lib.orgName.isEmpty {
            CcylInfoRow("主办方", icon: "building.2", value: lib.orgName)
        }
        CcylInfoRow("学时", icon: "hourglass", value: String(format: "%.1f", lib.classHour))
        if !star.isEmpty {
            CcylInfoRow("星级", icon: "star") {
                CcylStarRating(starName: star, rawStar: lib.star, font: .footnote)
            }
        }
        if !quality.isEmpty {
            CcylInfoRow("性质", icon: "tag", value: quality)
        }
        if let scoreTypes = lib.scoreTypeNames, !scoreTypes.isEmpty {
            CcylInfoRow("积分类型", icon: "point.3.connected.trianglepath.dotted", value: scoreTypes)
        }
        if !lib.liablePer.isEmpty {
            CcylInfoRow("负责人", icon: "person", value: "\(lib.liablePer) \(lib.liablePerPhone)")
        }
    }

    private func toggleSubscription(_ detail: CcylService.LibDetail) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            if detail.subscribed {
                try await api.cancelSubscribe(activityLibraryId: activityLibraryId)
                toastMessage = String(localized: "取消预约成功")
            } else {
                try await api.subscribeActivity(activityLibraryId: activityLibraryId)
                toastMessage = String(localized: "预约成功")
            }
            await load()
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func load() async {
        isLoading = detail == nil
        errorMessage = nil
        if detail != nil { isLoading = false }
        defer { isLoading = false }
        do {
            detail = try await api.getActivityLibDetail(activityLibraryId: activityLibraryId)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 活动详情 + 报名（activity_detail_page.dart）

struct CcylActivityDetailPage: View {
    let api: CcylApiService
    let activityId: String
    /// 自动签调度器（调用方显式传入；手动签到/签退与状态展示用）
    let signManager: CcylAutoSignManager

    @State private var detail: CcylService.ActivityDetail?
    @State private var signedUp = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var actionLoading = false
    @State private var toastMessage: String?
    @State private var scoreTypePicker: [CyclScoreType]?
    @State private var showCancelConfirm = false
    /// 手动签到/签退全流程追踪（每次点击重置）
    @State private var signTrace: [CcylSignTraceLine] = []
    @State private var signRunning: CcylAutoSignPlanner.Kind?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else if let detail {
                content(detail)
            }
        }
        .navigationTitle("活动详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("提示", isPresented: Binding(
            get: { toastMessage != nil }, set: { if !$0 { toastMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(toastMessage ?? "")
        }
        .sheet(isPresented: Binding(
            get: { scoreTypePicker != nil }, set: { if !$0 { scoreTypePicker = nil } }
        )) {
            if let scoreTypes = scoreTypePicker {
                scoreTypeSheet(scoreTypes)
            }
        }
    }

    private func content(_ detail: CcylService.ActivityDetail) -> some View {
        let activity = detail.activity
        return List {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: activity.activityName.isEmpty ? activity.name : activity.activityName)
                        .font(.headline)
                    if signedUp {
                        Spacer(minLength: 0)
                        signedUpBadge
                    }
                }
                if let describe = activity.describe ?? detail.activityLib?.describe, !describe.isEmpty {
                    Text(verbatim: describe)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                sectionRows(activity, lib: detail.activityLib)
            }
            signSection(activity)
            if !signTrace.isEmpty {
                signTraceSection(signTrace)
            }
            if signedUp && !hasEnded(activity) {
                cancelSignUpSection
            }
        }
        .listStyle(.insetGrouped)
        // 主操作「报名」：底部通栏大按钮（系统自定义栏，随内容滚动边缘自动模糊）。
        // 已报名时不占底栏：取消报名改到列表末尾并二次确认（原红色通栏紧贴签到按钮，易误触）
        .safeAreaBar(edge: .bottom) {
            if !signedUp {
                CcylPrimaryActionButton(isLoading: actionLoading, isDestructive: false) {
                    Task { await startSignUp() }
                } label: {
                    Text("报名")
                }
            }
        }
    }

    private var signedUpBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark")
                .font(.caption2.weight(.bold))
            Text("已报名")
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.green.opacity(0.12), in: Capsule())
        .foregroundStyle(.green)
    }

    /// 活动已结束（结束时间解析失败按未结束处理）：不再提供取消报名，避免误把已记录的活动取消掉（同综测活动详情）
    private func hasEnded(_ activity: CyclActivity) -> Bool {
        guard let end = CcylSignDate.parse(activity.endTime) else { return false }
        return end < Date()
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

    @ViewBuilder
    private func sectionRows(_ activity: CyclActivity, lib: CyclActivityLib?) -> some View {
        let libOrgName = lib?.orgName ?? ""
        CcylInfoRow("时间", icon: "clock", value: CcylTimeDisplay.range(activity.startTime, activity.endTime, fallback: "—"))
        CcylInfoRow("报名时间", icon: "calendar.badge.plus", value: CcylTimeDisplay.range(activity.enrollStartTime, activity.enrollEndTime, fallback: "—"))
        CcylInfoRow("地点", icon: "mappin.and.ellipse", value: activity.activityAddress ?? "")
        // 主办方/性质：详情接口 activity 字段常为空，回退 activityLib
        // （对齐 Flutter detail 页 lib.orgName 优先、性质用 lib.qualityName）
        CcylInfoRow("主办方", icon: "building.2", value: !libOrgName.isEmpty ? libOrgName : activity.orgName)
        let star = activity.starName ?? lib?.starName ?? activity.star
        CcylInfoRow("星级", icon: "star") {
            // 五颗空星从左到右填星；解析失败回退原文字
            CcylStarRating(starName: star.isEmpty ? nil : star, rawStar: activity.star, font: .footnote)
        }
        CcylInfoRow("性质", icon: "tag", value: lib?.qualityName ?? activity.qualityName ?? "")
        CcylInfoRow("积分类型", icon: "point.3.connected.trianglepath.dotted", value: lib?.scoreTypeNames ?? "")
        CcylInfoRow("学时", icon: "hourglass", value: String(format: "%.1f", activity.classHour))
        CcylInfoRow("联系人", icon: "phone", value: activity.mobile ?? "")
    }

    private func scoreTypeSheet(_ scoreTypes: [CyclScoreType]) -> some View {
        NavigationStack {
            List {
                ForEach(scoreTypes) { type in
                    Button {
                        scoreTypePicker = nil
                        Task { await performSignUp(type) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(type.name)
                                .foregroundStyle(.primary)
                            Text("当前值: \(type.value)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("选择希望提升的能力类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        scoreTypePicker = nil
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 手动签到/签退（模拟活动地点坐标，全流程可视化）

    /// 活动有效坐标（gcj02；组织方建活动时经 chooseLocation 设置）
    private var signCoords: (lon: Double, lat: Double)? {
        guard let activity = detail?.activity,
              let lon = Double(activity.activityLon ?? ""),
              let lat = Double(activity.activityLat ?? ""),
              !(lon == 0 && lat == 0) else { return nil }
        return (lon, lat)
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
        appendTrace(.step, "准备", "活动 \(activityId)\n\(detail?.activity.activityName.isEmpty == false ? detail!.activity.activityName : detail?.activity.name ?? "")")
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

        appendTrace(
            outcome.success ? .success : .error,
            "响应（\(outcome.elapsedMs)ms）",
            "\(outcome.success ? "code=0 成功" : "code≠0 业务失败")\nmsg=\"\(outcome.message)\""
        )
        let conclusion: String
        if outcome.success && outcome.terminal {
            conclusion = "服务端返回终态文案（\(outcome.message)），视为已\(kind == .signIn ? "签到" : "签退")，状态已同步到「我参与的活动」卡片徽标"
        } else if outcome.success {
            conclusion = "\(kind == .signIn ? "签到" : "签退")成功，状态已同步到「我参与的活动」卡片徽标"
        } else {
            conclusion = "失败：\(outcome.message)。可稍后重试，或开启「我参与的活动」页的自动签到签退"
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
            toastMessage = String(localized: "取消报名成功")
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func performSignUp(_ type: CyclScoreType) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.signUpActivity(activityId: activityId, scoreType: type.code ?? "")
            signedUp = true
            toastMessage = String(localized: "报名成功")
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "操作失败")
        }
    }

    private func load() async {
        isLoading = detail == nil
        defer { isLoading = false }
        do {
            let d = try await api.getActivityDetail(activityId: activityId)
            detail = d
            signedUp = d.signUp
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 成绩单（credit_list_page.dart）

struct CcylCreditListPage: View {
    let api: CcylApiService

    @State private var credits: [CyclCredit] = []
    @State private var pageNum = 1
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selecting = false
    @State private var selectedIds = Set<String>()
    @State private var showEmailDialog = false
    @State private var emailText = ""
    @State private var toastMessage: String?
    @State private var exporting = false

    /// 按积分类型聚合学时
    private var statsByType: [(String, Double)] {
        var stats: [String: Double] = [:]
        for credit in credits {
            stats[credit.scoreTypeName, default: 0] += credit.classHour
        }
        return stats.sorted { $0.key < $1.key }
    }

    var body: some View {
        // 单一稳定 List + 覆盖层：刷新失败时不整体换成错误页（下拉途中替换滚动视图会错位）
        list
            .overlay {
                ListStateOverlay(
                    isLoading: isLoading && credits.isEmpty,
                    errorMessage: credits.isEmpty ? errorMessage : nil
                ) { Task { await load(loadMore: false) } }
            }
            .listRefreshable { await load(loadMore: false) }
            .task {
                if credits.isEmpty {
                    await load(loadMore: false)
                }
            }
            .alert("提示", isPresented: Binding(
                get: { toastMessage != nil }, set: { if !$0 { toastMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(toastMessage ?? "")
            }
            .sheet(isPresented: $showEmailDialog) {
                emailSheet
            }
    }

    private var list: some View {
        // 原生多选：选择模式下进入编辑态，系统在行首绘制勾选圈
        List(selection: $selectedIds) {
            if !statsByType.isEmpty {
                Section("学时统计") {
                    ForEach(statsByType, id: \.0) { name, hours in
                        LabeledContent {
                            Text("\(hours, specifier: "%.1f") 学时")
                        } label: {
                            Text(verbatim: name)
                        }
                    }
                }
            }
            if !credits.isEmpty {
                Section {
                    Button(selecting ? "取消选择" : "选择") {
                        withAnimation {
                            selecting.toggle()
                            if !selecting { selectedIds.removeAll() }
                        }
                    }
                    if selecting {
                        Button(credits.count == selectedIds.count ? "取消全选" : "全选") {
                            if credits.count == selectedIds.count {
                                selectedIds.removeAll()
                            } else {
                                selectedIds = Set(credits.map(\.id))
                            }
                        }
                        Button {
                            showEmailDialog = true
                        } label: {
                            Label("导出到邮箱", systemImage: "envelope")
                        }
                        .disabled(selectedIds.isEmpty || exporting)
                    }
                }
            }
            Section {
                ForEach(credits) { credit in
                    creditRow(credit)
                        .tag(credit.id)
                }
                if hasMore {
                    Button("加载更多") {
                        Task { await load(loadMore: true) }
                    }
                    .disabled(isLoading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
    }

    private func creditRow(_ credit: CyclCredit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: credit.activityName)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                Text(verbatim: credit.scoreTypeName)
                Text("\(credit.classHour, specifier: "%.1f") 学时")
                Text(verbatim: credit.creditStatusName)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(verbatim: credit.createTime)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private var emailSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("请输入接收成绩单的QQ邮箱", text: $emailText)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("QQ邮箱")
                }
            }
            .navigationTitle("导出到邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showEmailDialog = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导出") {
                        let email = emailText.trimmingCharacters(in: .whitespaces)
                        guard !email.isEmpty else { return }
                        showEmailDialog = false
                        Task { await exportTo(email) }
                    }
                    .disabled(exporting || emailText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func exportTo(_ email: String) async {
        exporting = true
        defer { exporting = false }
        do {
            let message = try await api.exportCreditsToEmail(creditIds: Array(selectedIds), email: email)
            toastMessage = message
            selecting = false
            selectedIds.removeAll()
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "导出失败")
        }
    }

    private func load(loadMore: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = loadMore ? pageNum + 1 : 1
            let results = try await api.getCreditList(pageNum: page)
            if loadMore {
                credits += results
                pageNum = page
            } else {
                credits = results
                pageNum = 1
            }
            hasMore = results.count >= 10
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 详情页共用组件

/// 信息行：图标 + 标签固定在左，值占据剩余宽度右对齐；值过长时在右侧列内
/// 换行（不整体折到标签下方）
struct CcylInfoRow<Value: View>: View {
    let title: LocalizedStringKey
    let icon: String
    @ViewBuilder let value: Value

    init(_ title: LocalizedStringKey, icon: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.icon = icon
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            // 不用 Label：List 行内的 Label 样式在 HStack 中会吞掉标题文字
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                Text(title)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
            .fixedSize()
            value
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension CcylInfoRow where Value == Text {
    /// 文本值为服务端数据（verbatim），空值显示「—」
    init(_ title: LocalizedStringKey, icon: String, value: String) {
        self.init(title, icon: icon) {
            Text(verbatim: value.isEmpty ? "—" : value)
        }
    }
}

/// 详情页底部主操作按钮：通栏、系统液态玻璃强调样式；进行中显示转圈
struct CcylPrimaryActionButton<Label: View>: View {
    let isLoading: Bool
    let isDestructive: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            ZStack {
                label.opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView()
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .tint(isDestructive ? .red : Color.accentColor)
        .disabled(isLoading)
        .scenePadding(.horizontal)
        .padding(.bottom, 8)
    }
}
