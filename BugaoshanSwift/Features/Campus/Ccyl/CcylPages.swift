import SwiftUI
import Combine

// MARK: - 第二课堂主页（ccyl_page.dart）：绑定门 + 4 个 tab（活动 / 已报名 / 已预约 / 成绩单）

enum CcylTab: Hashable {
    case activities, mine, ordered, credits
}

struct CcylPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    /// 直接观察 AuthBus：经 environment.authBus 读登录态不会随之刷新（AppEnvironment 不转发 AuthBus 的变化），
    /// 冷启动自动登录完成后页面会一直停在「未登录」
    @EnvironmentObject private var authBus: AuthBus
    /// 各 tab 共用的数据：已报名列表要用成绩单标「学时已发放」，成绩单的多选按钮在导航栏
    @StateObject private var store = CcylStore()

    @State private var tab: CcylTab = .activities
    /// nil = 正在检查本机是否已绑定
    @State private var ccylBound: Bool?
    @State private var isBinding = false
    @State private var bindError: String?

    private var api: CcylApiService {
        CcylApiService(auth: environment.ccylAuth)
    }

    var body: some View {
        // 各状态都铺分组底色，与 tab 里的列表一致：检查绑定要 await 一次，推入转场中约 0.25 秒，
        // 原先这期间是白底转圈，随后换成灰底列表，加载快时就是一次白闪
        Group {
            if authBus.scuState != .ready {
                ScuLoginRequiredView("登录统一身份认证后即可使用第二课堂")
            } else if ccylBound == nil {
                // 与随后活动 tab 的加载态同样子，换到 tab 时只多出搜索栏与 tab bar
                ProgressView("加载中…")
                    .stateOverlayBackground()
            } else if ccylBound == false {
                bindPrompt
                    .stateOverlayBackground()
            } else {
                tabs
            }
        }
        .navigationTitle("第二课堂")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // tab 内容的导航偏好传不到这层导航栏，所以成绩单的「选择」挂在页面上
            if ccylBound == true && tab == .credits && !store.credits.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy) { store.setSelecting(!store.selecting) }
                    } label: {
                        // 两段文字叠放只换透明度：标签是纯 Text 时导航栏按标题换字处理，
                        // 胶囊里的字会先整个淡出再淡入
                        ZStack {
                            Text("选择").opacity(store.selecting ? 0 : 1)
                            Text("完成").opacity(store.selecting ? 1 : 0)
                        }
                    }
                }
            }
        }
        .onChange(of: tab) {
            if store.selecting { store.setSelecting(false) }
        }
        // 成绩单的导出 sheet 与结果提示挂在页面上（导出状态在 CcylStore）
        .sheet(isPresented: $store.showsExportSheet) {
            CcylExportSheet(credits: store.credits.filter { store.selectedCreditIds.contains($0.id) }) { email in
                Task { await store.exportSelected(api, to: email) }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { store.exportMessage != nil }, set: { if !$0 { store.exportMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: store.exportMessage ?? "")
        }
        // 绑定与否要对照当前统一认证账号：等会话恢复落地再查，登录态变化（自动登录完成、换号）后重查
        .task(id: authBus.scuState) {
            guard await environment.scuSessionReady() else { return }
            ccylBound = await environment.ccylAuth.isLoggedIn()
        }
    }

    private var tabs: some View {
        // 原生 TabView：液态玻璃底栏由系统托管。signManager / store 显式传参：
        // TabView/NavigationStack 的 environmentObject 注入对页内容/push 页均不可靠（曾致崩溃）
        TabView(selection: $tab) {
            Tab("活动", systemImage: "magnifyingglass", value: CcylTab.activities) {
                CcylActivitiesTab(api: api, signManager: environment.ccylAutoSign, store: store)
            }
            Tab("已报名", systemImage: "checkmark.circle", value: CcylTab.mine) {
                CcylMyActivitiesTab(api: api, store: store, signManager: environment.ccylAutoSign)
            }
            Tab("已预约", systemImage: "bookmark", value: CcylTab.ordered) {
                CcylOrderedActivitiesTab(api: api, signManager: environment.ccylAutoSign, store: store)
            }
            Tab("成绩单", systemImage: "doc.text", value: CcylTab.credits) {
                CcylCreditListPage(api: api, store: store)
            }
        }
    }

    /// 未绑定：一步完成（授权码由统一认证登录态在后台换取，不需要打开网页）
    private var bindPrompt: some View {
        ContentUnavailableView {
            Label("绑定第二课堂", systemImage: "link.badge.plus")
        } description: {
            Text("用统一身份认证授权一次，即可在这里报名活动、签到和查看学时")
            if let bindError {
                Text(verbatim: bindError)
                    .foregroundStyle(.red)
            }
        } actions: {
            Button {
                Task { await bind() }
            } label: {
                ZStack {
                    Text("绑定第二课堂").opacity(isBinding ? 0 : 1)
                    if isBinding { ProgressView() }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBinding)
        }
    }

    private func bind() async {
        isBinding = true
        bindError = nil
        defer { isBinding = false }
        let oauth = await CcylOAuthService.getOAuthCode(scuAuth: environment.scuAuth)
        guard let code = oauth.code else {
            Haptics.failure()
            bindError = oauth.diagnostic ?? String(localized: "获取授权码失败")
            return
        }
        do {
            try await api.loginWithOAuthCode(code)
            Haptics.success()
            withAnimation { ccylBound = true }
        } catch {
            Haptics.failure()
            bindError = (error as? LocalizedError)?.errorDescription ?? String(localized: "绑定失败")
        }
    }
}

// MARK: - 共用数据

/// 已报名列表与成绩单：两个 tab 交叉引用，且都要拉全（接口无总数），放在页面级共用
@MainActor
final class CcylStore: ObservableObject {
    @Published private(set) var mine: [CyclActivity] = []
    @Published private(set) var mineLoaded = false
    @Published private(set) var mineLoading = false
    @Published private(set) var mineError: String?

    @Published private(set) var credits: [CyclCredit] = []
    @Published private(set) var creditsLoaded = false
    @Published private(set) var creditsLoading = false
    @Published private(set) var creditsError: String?

    /// 能力类型 / 活动级别字典（活动筛选、成绩单统计用）；拉取失败为空，界面相应隐去
    @Published private(set) var scoreTypes: [CyclDict] = []
    @Published private(set) var levels: [CyclDict] = []
    private var dictsLoaded = false

    /// 成绩单多选导出
    @Published private(set) var selecting = false
    @Published var selectedCreditIds = Set<String>()
    @Published var showsExportSheet = false
    @Published private(set) var exporting = false
    /// 导出结果（服务端 msg 或错误），页面弹提示
    @Published var exportMessage: String?

    /// 有已发放学时的活动：已报名列表标「学时已发放」
    var creditedActivityIds: Set<String> {
        Set(credits.filter(CcylCreditSummary.counts).map(\.activityId).filter { !$0.isEmpty })
    }

    /// 进入选择时才清空上次的勾选：退出时清空会让已勾选行的圈在淡出动画开始前就跳回「+N」
    func setSelecting(_ on: Bool) {
        if on { selectedCreditIds.removeAll() }
        selecting = on
    }

    func exportSelected(_ api: CcylApiService, to email: String) async {
        exporting = true
        defer { exporting = false }
        do {
            exportMessage = try await api.exportCreditsToEmail(creditIds: Array(selectedCreditIds), email: email)
            withAnimation(.snappy) { setSelecting(false) }
        } catch {
            exportMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "导出失败")
        }
    }

    /// 详情页里报名/取消成功的次数，与 `mine` 已同步到的次数：前者大时「已报名」tab 出现就重拉
    private var signUpChanges = 0
    private var mineSyncedChanges = 0
    /// 详情页里报名/取消成功、`mine` 还没同步到的活动（activityId → 现在是否已报名）
    @Published private(set) var pendingSignUps: [String: Bool] = [:]

    /// 已报名的活动 id：「已报名」列表，叠加详情页里刚报名/取消、列表还没同步到的。
    /// 系列详情的活动行据此标「已报名」（系列详情接口没有逐场的报名字段）
    var signedUpActivityIds: Set<String> {
        var ids = Set(mine.map { $0.activityId ?? $0.id })
        for (id, signedUp) in pendingSignUps {
            if signedUp { ids.insert(id) } else { ids.remove(id) }
        }
        return ids
    }

    /// 详情页报名/取消成功后调用。只记下、不当场改 `mine`：详情页从「已报名」列表推入时，
    /// 把那一行移走会让推出它的 NavigationLink 消失，详情页随之被弹回
    func noteSignUpChange(activityId: String, signedUp: Bool) {
        signUpChanges += 1
        pendingSignUps[activityId] = signedUp
    }

    /// 系列详情要知道哪些场次已报名：「已报名」tab 还没打开过时先拉一次
    func loadMineIfNeeded(_ api: CcylApiService) async {
        guard !mineLoaded else { return }
        await loadMine(api)
    }

    /// 「已报名」tab 出现时调用：期间有报名/取消就先移走取消了的（不等网络），再静默重拉
    func syncMineIfChanged(_ api: CcylApiService) async {
        await syncMineIfChanged { try await api.getMyActivities(pageNum: $0) }
    }

    /// 刷新失败保留旧数据，只在没有数据时显示错误
    func loadMine(_ api: CcylApiService) async {
        await loadMine { try await api.getMyActivities(pageNum: $0) }
    }

    /// 同上，按页拉取的闭包可替换（单测不经网络）
    func syncMineIfChanged(fetchPage: @escaping @Sendable (_ page: Int) async throws -> [CyclActivity]) async {
        guard mineSyncedChanges < signUpChanges else { return }
        let cancelled = Set(pendingSignUps.filter { !$0.value }.keys)
        if !cancelled.isEmpty {
            mine.removeAll { cancelled.contains($0.activityId ?? $0.id) }
        }
        await loadMine(fetchPage: fetchPage)
    }

    func loadMine(fetchPage: @escaping @Sendable (_ page: Int) async throws -> [CyclActivity]) async {
        guard !mineLoading else { return }
        mineLoading = true
        mineError = nil
        // 拉取途中又有报名/取消时，这次的结果不算同步到最新
        let changes = signUpChanges
        defer {
            mineLoading = false
            mineLoaded = true
        }
        do {
            mine = try await CcylPaging.fetchAll(fetchPage)
            mineSyncedChanges = changes
            // 拉取开始前的报名/取消都已反映在列表里
            if changes == signUpChanges {
                pendingSignUps.removeAll()
            }
        } catch {
            mineError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    func loadCredits(_ api: CcylApiService) async {
        guard !creditsLoading else { return }
        creditsLoading = true
        creditsError = nil
        defer {
            creditsLoading = false
            creditsLoaded = true
        }
        do {
            credits = try await CcylPaging.fetchAll { try await api.getCreditList(pageNum: $0) }
            selectedCreditIds.formIntersection(credits.map(\.id))
        } catch {
            creditsError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    func loadDictsIfNeeded(_ api: CcylApiService) async {
        guard !dictsLoaded else { return }
        dictsLoaded = true
        guard let dicts = try? await api.getDicts(groupCodes: ["SCORE_TYPE", "ACTIVITY_LEVEL"]) else {
            dictsLoaded = false
            return
        }
        // 实测劳动教育 S99 排在字典最前，按代码排到末尾
        scoreTypes = (dicts["SCORE_TYPE"] ?? []).filter { !$0.code.isEmpty }.sorted { $0.code < $1.code }
        levels = (dicts["ACTIVITY_LEVEL"] ?? []).filter { !$0.code.isEmpty }.sorted { $0.code < $1.code }
    }
}

// MARK: - 活动 tab：搜索活动系列（状态分段 + 五育/能力类型/级别筛选 + 排序 + 自动翻页）

/// 活动库状态筛选（H5 statusList；「未预约」不常用，省去）
enum CcylSeriesStatus: String, CaseIterable, Identifiable {
    case all = ""
    case signingUp = "SIGNUPING"
    case doing = "DOING"

    var id: String { rawValue }

    var label: Text {
        switch self {
        case .all: Text("全部")
        case .signingUp: Text("报名中")
        case .doing: Text("进行中")
        }
    }
}

/// 排序（H5 sorts；评分 avgRank 实测全为空，省去）。默认即按发布时间倒序
enum CcylSeriesOrder: String, CaseIterable, Identifiable {
    case latest = ""
    case star = "star"
    case classHour = "classHour"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .latest: String(localized: "最新发布")
        case .star: String(localized: "星级最高")
        case .classHour: String(localized: "学时最多")
        }
    }
}

struct CcylActivitiesTab: View {
    let api: CcylApiService
    /// 传给活动系列详情页（手动签到用；本页不直接使用）
    let signManager: CcylAutoSignManager
    @ObservedObject var store: CcylStore

    @State private var activities: [CyclActivity] = []
    @State private var searchText = ""
    @State private var status: CcylSeriesStatus = .all
    @State private var quality: CcylQuality?
    @State private var scoreType = ""
    @State private var level = ""
    @State private var order: CcylSeriesOrder = .latest
    @State private var page = 1
    @State private var hasMore = false
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    /// 筛选连续切换时丢弃过期响应
    @State private var requestID = 0

    private var isFiltering: Bool {
        quality != nil || !scoreType.isEmpty || !level.isEmpty || order != .latest
    }

    var body: some View {
        // 单一稳定 List：失败/加载/空态走覆盖层（切换整个视图会连刷新状态一起换掉）
        List {
            Section {
                ForEach(activities) { series in
                    NavigationLink {
                        CcylActivityLibDetailPage(
                            api: api,
                            signManager: signManager,
                            activityLibraryId: series.activityLibraryId,
                            store: store
                        )
                    } label: {
                        CcylSeriesRow(series: series)
                    }
                }
                if hasMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await loadMore() } }
                }
            } header: {
                if isFiltering && !activities.isEmpty {
                    Text(verbatim: filterSummary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            ListStateOverlay(
                isLoading: !hasLoaded || (isLoading && activities.isEmpty),
                errorMessage: activities.isEmpty ? errorMessage : nil,
                isEmpty: hasLoaded && activities.isEmpty,
                emptyTitle: "没有符合条件的活动",
                emptyIcon: "calendar.badge.exclamationmark",
                emptyDescription: isFiltering || status != .all ? "换个筛选条件试试" : nil,
                searchText: searchText
            ) { Task { await reload() } }
        }
        .listRefreshable { await reload() }
        // 二课 TabView 嵌在二级页内，searchable 无处挂载，故页内放搜索框，作为顶栏
        // （原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar { topBar }
        .onChange(of: searchText) { _, text in
            // 清空搜索框即恢复全量
            if text.isEmpty { Task { await reload() } }
        }
        .onChange(of: status) { Task { await reload() } }
        .onChange(of: quality) { Task { await reload() } }
        .onChange(of: scoreType) { Task { await reload() } }
        .onChange(of: level) { Task { await reload() } }
        .onChange(of: order) { Task { await reload() } }
        .task {
            if !hasLoaded { await reload() }
            await store.loadDictsIfNeeded(api)
        }
    }

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                searchField
                filterMenu
            }
            Picker("状态", selection: $status) {
                ForEach(CcylSeriesStatus.allCases) { option in
                    option.label.tag(option)
                }
            }
            .pickerStyle(.segmented)
            .selectionFeedback(trigger: status)
            .labelsHidden()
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
                    Task { await reload() }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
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

    private var filterMenu: some View {
        Menu {
            Picker("五育", selection: $quality) {
                Text("全部五育").tag(CcylQuality?.none)
                ForEach(CcylQuality.allCases) { option in
                    Text(verbatim: option.label).tag(Optional(option))
                }
            }
            .pickerStyle(.inline)
            if !store.scoreTypes.isEmpty {
                Picker("能力类型", selection: $scoreType) {
                    Text("全部能力类型").tag("")
                    ForEach(store.scoreTypes) { type in
                        Text(verbatim: type.name).tag(type.code)
                    }
                }
                .pickerStyle(.menu)
            }
            if !store.levels.isEmpty {
                Picker("级别", selection: $level) {
                    Text("全部级别").tag("")
                    ForEach(store.levels) { option in
                        Text(verbatim: CcylLevel.name(code: option.code, fallback: option.name) ?? option.name).tag(option.code)
                    }
                }
                .pickerStyle(.menu)
            }
            Picker("排序", selection: $order) {
                ForEach(CcylSeriesOrder.allCases) { option in
                    Text(verbatim: option.label).tag(option)
                }
            }
            .pickerStyle(.menu)
            if isFiltering {
                Button("清除筛选", systemImage: "xmark.circle", role: .destructive) {
                    quality = nil
                    scoreType = ""
                    level = ""
                    order = .latest
                }
            }
        } label: {
            Image(systemName: isFiltering
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityLabel(Text("筛选"))
    }

    /// 列表分区标题：当前筛选与排序
    private var filterSummary: String {
        var parts: [String] = []
        if let quality { parts.append(quality.label) }
        if let type = store.scoreTypes.first(where: { $0.code == scoreType }) { parts.append(type.name) }
        if let option = store.levels.first(where: { $0.code == level }) {
            parts.append(CcylLevel.name(code: option.code, fallback: option.name) ?? option.name)
        }
        if order != .latest { parts.append(order.label) }
        return parts.joined(separator: " · ")
    }

    private func fetch(page: Int) async throws -> [CyclActivity] {
        try await api.searchActivities(
            pageNum: page, name: searchText.trimmingCharacters(in: .whitespaces),
            status: status.rawValue, quality: quality?.rawValue ?? "",
            scoreType: scoreType, level: level, order: order.rawValue
        )
    }

    private func reload() async {
        requestID += 1
        let id = requestID
        isLoading = true
        errorMessage = nil
        defer {
            if id == requestID {
                isLoading = false
                hasLoaded = true
            }
        }
        do {
            let results = try await fetch(page: 1)
            guard id == requestID else { return }
            activities = results
            page = 1
            hasMore = results.count >= 10
        } catch {
            guard id == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoadingMore, !isLoading else { return }
        let id = requestID
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let results = try await fetch(page: next)
            guard id == requestID else { return }
            let known = Set(activities.map(\.id))
            activities += results.filter { !known.contains($0.id) }
            page = next
            hasMore = results.count >= 10
        } catch {
            // 翻页失败：停止自动翻页，保留下拉刷新兜底
            hasMore = false
        }
    }
}

// MARK: - 已报名 tab（my_activities_tab.dart）：自动签到签退 + 进行中 / 即将开始 / 已结束

struct CcylMyActivitiesTab: View {
    let api: CcylApiService
    @ObservedObject var store: CcylStore
    /// 自动签到签退调度器（CcylPage 显式传入；行内签到状态同源）
    @ObservedObject var signManager: CcylAutoSignManager

    private var autoSignBinding: Binding<Bool> {
        Binding(
            get: { signManager.enabled },
            set: { on in Task { await signManager.setEnabled(on) } }
        )
    }

    var body: some View {
        let now = Date()
        let groups = CcylSessionOrder.grouped(store.mine, now: now)
        let credited = store.creditedActivityIds
        // 单一稳定 List + 覆盖层：刷新失败时不整体换成错误页（下拉途中替换滚动视图会错位）
        List {
            autoSignSection
            ForEach(groups, id: \.group) { group in
                Section {
                    ForEach(group.activities) { activity in
                        NavigationLink {
                            CcylActivityDetailPage(
                                api: api,
                                activityId: activity.activityId ?? activity.id,
                                signManager: signManager,
                                onSignUpChange: store.noteSignUpChange
                            )
                        } label: {
                            CcylSessionRow(
                                activity: activity,
                                now: now,
                                signRecord: activity.activityId.flatMap { signManager.records[$0] },
                                credited: activity.activityId.map(credited.contains) ?? false,
                                hidesEndedBadge: true
                            )
                        }
                    }
                } header: {
                    HStack {
                        groupTitle(group.group)
                        Spacer()
                        Text("\(group.activities.count) 场")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: !store.mineLoaded || (store.mineLoading && store.mine.isEmpty),
                errorMessage: store.mine.isEmpty ? store.mineError : nil,
                isEmpty: store.mineLoaded && store.mine.isEmpty,
                emptyTitle: "还没有报名的活动",
                emptyIcon: "calendar.badge.plus",
                emptyDescription: "在「活动」里报名后会显示在这里",
                // 列表始终有自动签到分区，覆盖层透明以免挡住它
                opaque: false
            ) { Task { await store.loadMine(api) } }
        }
        .listRefreshable {
            async let mine: Void = store.loadMine(api)
            async let credits: Void = store.loadCredits(api)
            _ = await (mine, credits)
        }
        // 每次出现都跑（切到本 tab、从详情页返回）：首次加载，或同步期间的报名/取消
        .task {
            if store.mineLoaded {
                await store.syncMineIfChanged(api)
            }
            await signManager.startIfNeeded()
            if !store.mineLoaded { await store.loadMine(api) }
            if !store.creditsLoaded { await store.loadCredits(api) }
        }
    }

    private func groupTitle(_ group: CcylSessionOrder.Group) -> Text {
        switch group {
        case .ongoing: Text("进行中")
        case .upcoming: Text("即将开始")
        case .ended: Text("已结束")
        }
    }

    /// 自动签到签退：开关两行文字（标题 + 触发说明），开启后一行状态 + 立即检查
    private var autoSignSection: some View {
        Section {
            Toggle(isOn: autoSignBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动签到签退")
                    Text("活动开始后自动签到，结束后自动签退")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if signManager.enabled {
                HStack(spacing: 8) {
                    if signManager.isEvaluating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Group {
                        if let summary = signManager.lastSummary {
                            Text(verbatim: summary)
                        } else {
                            Text("每分钟检查一次已报名的活动")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("立即检查") {
                        Task { await signManager.evaluateNow() }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(signManager.isEvaluating)
                }
            }
        } footer: {
            Text("只在 App 打开时运行，进入后台即暂停。签到位置取活动地点，与扫码签到等效。")
        }
    }
}

// MARK: - 已预约 tab（ordered_activities_tab.dart）

struct CcylOrderedActivitiesTab: View {
    let api: CcylApiService
    /// 传给活动系列详情页（手动签到用；本页不直接使用）
    let signManager: CcylAutoSignManager
    /// 传给活动系列详情页：标出已报名的场次；在其下的活动里报名/取消后，「已报名」tab 据此重拉
    let store: CcylStore

    @State private var activities: [CyclActivity] = []
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        // 单一稳定 List + 覆盖层：刷新失败时不整体换成错误页（下拉途中替换滚动视图会错位）
        List {
            ForEach(activities) { series in
                NavigationLink {
                    CcylActivityLibDetailPage(
                        api: api,
                        signManager: signManager,
                        activityLibraryId: series.activityLibraryId,
                        store: store
                    )
                } label: {
                    CcylSeriesRow(series: series)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: !hasLoaded || (isLoading && activities.isEmpty),
                errorMessage: activities.isEmpty ? errorMessage : nil,
                isEmpty: hasLoaded && activities.isEmpty,
                emptyTitle: "没有预约的活动系列",
                emptyIcon: "bookmark",
                emptyDescription: "在活动系列详情里预约后，本系列发布新活动时第二课堂会通知你"
            ) { Task { await load() } }
        }
        .listRefreshable { await load() }
        .task {
            if !hasLoaded { await load() }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            activities = try await CcylPaging.fetchAll { try await api.getOrderedActivities(pageNum: $0) }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}
