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
                VStack(spacing: 16) {
                    ContentUnavailableView("请先绑定第二课堂账号", systemImage: "link.badge.plus")
                    Button {
                        showBind = true
                    } label: {
                        Label("绑定第二课堂", systemImage: "arrow.right.circle")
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
            VStack(spacing: 20) {
                ContentUnavailableView("绑定第二课堂", systemImage: "link.badge.plus")
                    .padding(.top, 60)
                Text("绑定第二课堂账号后即可查看活动信息")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("点击按钮自动完成绑定")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Button {
                    Task { await doBind() }
                } label: {
                    HStack {
                        if isLoading {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "arrow.up.right.square")
                            Text("打开统一认证授权页")
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Spacer()
            }
            .navigationTitle("绑定第二课堂")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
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
            errorMessage = oauth.diagnostic ?? "获取授权码失败"
            return
        }
        do {
            try await api.loginWithOAuthCode(code)
            onBound()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "绑定失败"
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
        ZStack(alignment: .top) {
            list
                // 搜索胶囊（10 顶距 + 约 40 高）+ 18pt 呼吸间距，与导航栏→搜索的 10pt 节奏协调
                .contentMargins(.top, 68, for: .scrollContent)
                .scrollEdgeEffectStyle(.hard, for: .top)
            searchBar
                .padding(.horizontal, 16)
                .padding(.top, 10)
        }
        .autocorrectionDisabled()
        .task {
            // 首次进入默认展示全部活动（空关键字即全量首页，与兄弟 tab 一致）
            if activities.isEmpty {
                await load(loadMore: false)
            }
        }
    }

    /// 液态玻璃胶囊悬浮搜索框（不用 interactive：会随滚动边缘联动吸附）
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索活动名称", text: $searchText)
                .autocorrectionDisabled()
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
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
    }

    @ViewBuilder
    private var list: some View {
        if let errorMessage, activities.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { Task { await load(loadMore: false) } }
            }
        } else {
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
            .refreshable {
                await load(loadMore: false)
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
        Group {
            if let errorMessage, activities.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load(loadMore: false) } }
                }
            } else {
                List {
                    autoSignSection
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
                .listStyle(.insetGrouped)
                .refreshable { await load(loadMore: false) }
            }
        }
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
        Group {
            if let errorMessage, activities.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else {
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
                .refreshable { await load() }
            }
        }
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
            // 行1：主办方 + 状态（图标列固定 14pt，与时间/地点行左边界对齐）
            HStack(spacing: 6) {
                cardIcon("building.2")
                Text(activity.orgName)
                    .lineLimit(1)
                Spacer(minLength: 8)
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
            .font(.caption)
            .foregroundStyle(.secondary)
            // 时间行（对应 Flutter 卡片 startTime - endTime 行）
            if !timeText.isEmpty {
                HStack(spacing: 6) {
                    cardIcon("clock")
                    Text(verbatim: timeText)
                        .lineLimit(1)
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

    /// 信息行图标：统一尺寸与固定列宽（各行左边界对齐的关键）
    private func cardIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.caption2)
            .frame(width: 14, alignment: .center)
    }

    private var hourText: String {
        String(format: "%.1f 学时", activity.classHour)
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
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func range(_ start: String?, _ end: String?, fallback: String = "") -> String {
        let s = start ?? ""
        let e = end ?? ""
        guard !s.isEmpty || !e.isEmpty else { return fallback }
        guard let sd = CcylSignDate.parse(s), let ed = CcylSignDate.parse(e) else {
            return s.isEmpty ? e : (e.isEmpty ? s : "\(s) ~ \(e)")
        }
        if Calendar.current.isDate(sd, inSameDayAs: ed) {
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
                VStack(alignment: .leading, spacing: 8) {
                    Text(detail.activityLib.name)
                        .font(.headline)
                    infoRows(detail.activityLib)
                    Button {
                        Task { await toggleSubscription(detail) }
                    } label: {
                        HStack {
                            Spacer()
                            if actionLoading {
                                ProgressView().controlSize(.small)
                            } else {
                                detail.subscribed ? Text("取消预约") : Text("预约")
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(detail.subscribed ? .red : .accentColor)
                    .disabled(actionLoading)
                }
                .padding(.vertical, 4)
            }
            Section {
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
    }

    @ViewBuilder
    private func infoRows(_ lib: CyclActivityLib) -> some View {
        let rows: [(String, String)] = [
            ("主办方", lib.orgName),
            ("学时", String(format: "%.1f", lib.classHour)),
            ("星级", lib.starName ?? lib.star),
            ("性质", lib.qualityName ?? lib.quality.joined(separator: "、")),
            ("积分类型", lib.scoreTypeNames ?? ""),
            ("负责人", lib.liablePer.isEmpty ? "" : "\(lib.liablePer) \(lib.liablePerPhone)"),
        ]
        if let describe = lib.describe, !describe.isEmpty {
            Text(describe)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.0) { label, value in
                if !value.isEmpty {
                    HStack(alignment: .top) {
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .leading)
                        if label == "星级" {
                            CcylStarRating(starName: value, rawStar: lib.star, font: .footnote)
                        } else {
                            Text(value)
                                .font(.footnote)
                        }
                    }
                }
            }
        }
    }

    private func toggleSubscription(_ detail: CcylService.LibDetail) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            if detail.subscribed {
                try await api.cancelSubscribe(activityLibraryId: activityLibraryId)
                toastMessage = "取消预约成功"
            } else {
                try await api.subscribeActivity(activityLibraryId: activityLibraryId)
                toastMessage = "预约成功"
            }
            await load()
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败"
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
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    let activity = detail.activity
                    VStack(alignment: .leading, spacing: 8) {
                        Text(activity.activityName.isEmpty ? activity.name : activity.activityName)
                            .font(.headline)
                        sectionRows(activity, lib: detail.activityLib)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    signCard(activity)
                }
                .padding()
            }
            Button {
                Task { await toggleSignUp() }
            } label: {
                HStack {
                    Spacer()
                    if actionLoading {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        signedUp ? Text("取消报名") : Text("报名")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                }
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(signedUp ? .red : .accentColor)
            .disabled(actionLoading)
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func sectionRows(_ activity: CyclActivity, lib: CyclActivityLib?) -> some View {
        let libOrgName = lib?.orgName ?? ""
        let rows: [(String, String, String)] = [
            ("时间", "clock", CcylTimeDisplay.range(activity.startTime, activity.endTime, fallback: "—")),
            ("报名时间", "calendar.badge.plus", CcylTimeDisplay.range(activity.enrollStartTime, activity.enrollEndTime, fallback: "—")),
            ("地点", "mappin.and.ellipse", activity.activityAddress ?? "—"),
            // 主办方/性质：详情接口 activity 字段常为空，回退 activityLib
            // （对齐 Flutter detail 页 lib.orgName 优先、性质用 lib.qualityName）
            ("主办方", "building.2", !libOrgName.isEmpty ? libOrgName : activity.orgName),
            ("星级", "star.fill", activity.starName ?? lib?.starName ?? activity.star),
            ("性质", "tag", lib?.qualityName ?? activity.qualityName ?? ""),
            ("积分类型", "point.3.connected.trianglepath.dotted", lib?.scoreTypeNames ?? ""),
            ("学时", "hourglass", String(format: "%.1f", activity.classHour)),
            ("联系人", "phone", activity.mobile ?? ""),
        ]
        if let describe = activity.describe ?? lib?.describe, !describe.isEmpty {
            Text(describe)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)
        }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { label, icon, value in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .leading)
                    if label == "星级" {
                        // 五颗空星从左到右填星；解析失败回退原文字
                        CcylStarRating(
                            starName: value.isEmpty ? nil : value,
                            rawStar: activity.star,
                            font: .footnote
                        )
                    } else {
                        Text(value.isEmpty ? "—" : value)
                            .font(.footnote)
                    }
                }
            }
        }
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

    @ViewBuilder
    private func signCard(_ activity: CyclActivity) -> some View {
        let record = signManager.records[activityId]
        let showCard = activity.isSignIn == "1" || activity.isSignOut == "1" || record != nil
        if showCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("签到 / 签退", systemImage: "checkmark.seal")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(verbatim: signStatusText(record))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if signCoords == nil {
                    Label("活动未设置地点坐标，无法发起签到/签退", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    HStack(spacing: 10) {
                        if activity.isSignIn == "1" {
                            manualSignButton(.signIn, record: record)
                        }
                        if activity.isSignOut == "1" {
                            manualSignButton(.signOut, record: record)
                        }
                    }
                    if !signedUp {
                        Label("当前账号未报名此活动，服务端将拒绝签到", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !signTrace.isEmpty {
                    signTraceView(signTrace)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func manualSignTitle(kind: CcylAutoSignPlanner.Kind, done: Bool) -> String {
        switch (kind, done) {
        case (.signIn, false): return "模拟定位签到"
        case (.signIn, true): return "已签到，重新发起"
        case (.signOut, false): return "模拟定位签退"
        case (.signOut, true): return "已签退，重新发起"
        }
    }

    @ViewBuilder
    private func manualSignButton(_ kind: CcylAutoSignPlanner.Kind, record: CcylSignRecord?) -> some View {
        let isRunning = signRunning == kind
        let done = kind == .signIn ? record?.signInDone == true : record?.signOutDone == true
        Button {
            Task { await runManualSign(kind) }
        } label: {
            HStack(spacing: 6) {
                if isRunning {
                    ProgressView().controlSize(.small).tint(.white)
                } else if done {
                    Image(systemName: "checkmark.circle.fill")
                } else {
                    Image(systemName: "location.fill")
                }
                Text(verbatim: manualSignTitle(kind: kind, done: done))
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        .tint(kind == .signIn ? .green : .orange)
        .disabled(signRunning != nil)
    }

    private func signStatusText(_ record: CcylSignRecord?) -> String {
        let f = CcylAutoSignManager.checkTimeFormatter
        var parts: [String] = []
        if let r = record {
            parts.append(r.signInDone ? "已签到\(r.signInAt.map { " " + f.string(from: $0) } ?? "")" : "未签到")
            parts.append(r.signOutDone ? "已签退\(r.signOutAt.map { " " + f.string(from: $0) } ?? "")" : "未签退")
        } else {
            parts.append("未签到")
            parts.append("未签退")
        }
        return parts.joined(separator: " · ")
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

    private func signTraceView(_ lines: [CcylSignTraceLine]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("签到全流程", systemImage: "terminal")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(lines.count) 步")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: line.style.icon)
                        .font(.caption2)
                        .foregroundStyle(line.style.color)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.title)
                            .font(.caption.weight(.medium))
                        if let detail = line.detail {
                            Text(verbatim: detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 报名流程

    private func toggleSignUp() async {
        guard !actionLoading else { return }
        if signedUp {
            actionLoading = true
            defer { actionLoading = false }
            do {
                try await api.cancelSignUp(activityId: activityId)
                signedUp = false
                toastMessage = "取消报名成功"
            } catch {
                toastMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败"
            }
        } else {
            actionLoading = true
            defer { actionLoading = false }
            do {
                guard let libId = detail?.activity.activityLibraryId ?? detail?.activityLib?.activityLibraryId,
                      !libId.isEmpty else {
                    toastMessage = "操作失败"
                    return
                }
                let scoreTypes = try await api.getActivityScoreTypes(activityLibraryId: libId)
                if scoreTypes.isEmpty {
                    toastMessage = "暂无能力类型"
                    return
                }
                scoreTypePicker = scoreTypes
            } catch {
                toastMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败"
            }
        }
    }

    private func performSignUp(_ type: CyclScoreType) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await api.signUpActivity(activityId: activityId, scoreType: type.code ?? "")
            signedUp = true
            toastMessage = "报名成功"
        } catch {
            toastMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败"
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
        Group {
            if let errorMessage, credits.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load(loadMore: false) } }
                }
            } else {
                list
            }
        }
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
        List {
            if !statsByType.isEmpty {
                Section("学时统计") {
                    ForEach(statsByType, id: \.0) { name, hours in
                        HStack {
                            Text(name)
                            Spacer()
                            Text("\(hours, specifier: "%.1f") 学时")
                                .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            }
            Section {
                if !credits.isEmpty {
                    Button(selecting ? "取消选择" : "选择") {
                        selecting.toggle()
                        if !selecting { selectedIds.removeAll() }
                    }
                }
                if selecting, !credits.isEmpty {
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
            Section {
                ForEach(credits) { credit in
                    creditRow(credit)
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
        .refreshable { await load(loadMore: false) }
    }

    private func creditRow(_ credit: CyclCredit) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if selecting {
                Image(systemName: selectedIds.contains(credit.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedIds.contains(credit.id) ? Color.accentColor : Color(.systemGray3))
                    .onTapGesture { toggleSelection(credit.id) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(credit.activityName)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Text(credit.scoreTypeName)
                    Text("\(credit.classHour, specifier: "%.1f") 学时")
                    Text(credit.creditStatusName)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(credit.createTime)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if selecting { toggleSelection(credit.id) }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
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
                Section {
                    Button {
                        let email = emailText.trimmingCharacters(in: .whitespaces)
                        guard !email.isEmpty else { return }
                        showEmailDialog = false
                        Task { await exportTo(email) }
                    } label: {
                        if exporting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("确定")
                        }
                    }
                    .disabled(exporting || emailText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("导出到邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showEmailDialog = false }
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
            toastMessage = (error as? LocalizedError)?.errorDescription ?? "导出失败"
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
