import SwiftUI
import Combine

/// 主页（默认首个 tab）：不走原生 List，用自绘卡片做成仪表盘式布局（用户拍板：主页可以不拘泥于
/// 原生 iOS 列表样式），按「此刻 → 今天 → 近期 → 其他」排布：
/// 日期大标题 + 教学周 → 课程卡片（白卡：上半此刻那节课，状态标签、倒计时、课程色竖条、课名、
/// 地点、进度条；下半「之后」时间轴列今天其余的课，没有也占位）→ 近期考试（有则显示）→
/// 余额（2×2 小卡片）→ 校历。
/// 标题位置与「校园」页一致（ScrollView 顶部内容内大标题；根级导航栏透明、无标题且不占版面，见 MainTabView）。
/// 课表/校历/电费采样全在本地，秒开；考表、校园卡/网费、电费实时值走缓存 + 后台刷新。
/// 所有时刻按北京时间换算成绝对时间再比较（见 BeijingTime），倒计时随 TimelineView 每分钟刷新
struct HomePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus
    @EnvironmentObject private var config: AppConfig
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var model = HomeModel()

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: displayDate(context.date), realNow: context.date)
        }
        .background {
            // 「课程样式 → 主页也显示背景图」打开时铺在页面底色之上（默认关，只有页面底色）
            ZStack {
                Color(.systemGroupedBackground)
                if config.backgroundImageOnHome {
                    ScheduleBackgroundLayer()
                }
            }
            .ignoresSafeArea()
        }
        .pageRefreshable {
            await model.reloadSchedule(from: environment.database)
            async let exams: Void = refreshExams(force: true)
            async let userInfo: Void = environment.fetchUserInfo()
            async let electricity: Void = refreshElectricity(force: true)
            _ = await (exams, userInfo, electricity)
        }
        // TabView 切回本 tab 时 task 会重跑：课表可能刚在课表页改过，每次都重读（本地 DB，开销很小）
        .task {
            await model.reloadSchedule(from: environment.database)
            await model.loadCalendarIfNeeded()
            Task { await refreshExams(force: false) }
            Task { await refreshElectricity(force: false) }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await model.reloadSchedule(from: environment.database)
                await refreshExams(force: false)
            }
            Task { await refreshElectricity(force: false) }
        }
        .onChange(of: authBus.scuState) { _, state in
            guard state == .ready else { return }
            Task { await refreshExams(force: false) }
            Task { await refreshElectricity(force: false) }
        }
        // 守护前台同步（RootView）写入云端新样本后回读
        .onReceive(environment.guardian.$syncing.dropFirst()) { syncing in
            guard !syncing else { return }
            Task { await model.reloadElectricity(from: environment.database) }
        }
    }

    /// now 是页面展示的「此刻」（Debug 模拟场景下为固定时刻），realNow 恒为真实时间——
    /// 电费读数新旧只跟真实时间比
    private func content(now: Date, realNow: Date) -> some View {
        // 有课表按课表算周次；没有课表时退回校历学期
        let termConfig = model.config ?? model.calendar.flatMap { HomeSchedule.calendarConfig($0, on: now) }
        let status = termConfig.map { HomeSchedule.status(on: now, config: $0, calendar: model.calendar) }
        let agenda = model.config.map { config in
            let tomorrow = BeijingTime.calendar.date(byAdding: .day, value: 1, to: now)!
            return HomeAgenda(
                today: HomeSchedule.entries(on: now, config: config, courses: model.courses),
                tomorrow: HomeSchedule.entries(on: tomorrow, config: config, courses: model.courses),
                now: now
            )
        }
        let highlights = model.calendar.map { HomeCalendar.highlights(in: $0, now: now) } ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HomeHeader(now: now, status: status)
                    // 与「校园」「我的」页标题同一高度，切换 tab 时标题不跳动
                    .padding(.top, 10)

                // 首次读库完成前不出课程卡片，避免「还没有课表」闪现
                if agenda != nil || model.hasLoaded {
                    VStack(alignment: .leading, spacing: 8) {
                        HomeScheduleCard(agenda: agenda, status: status, now: now) {
                            environment.pendingRoute = AppRoute(dockId: "course")
                        }
                        if agenda?.focus.entry != nil, BeijingTime.deviceDiffers(at: now) {
                            Text("时间均为北京时间")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                        }
                    }
                }

                // 其余分区的顺序与显隐来自「我的 → 主页卡片」（默认：考试 → 余额 → 校历，全部显示）
                ForEach(config.visibleHomeSections) { section in
                    switch section {
                    case .exams:
                        HomeExamSection(store: environment.examSchedule, now: now)
                    case .balance:
                        HomeBalanceSection(labels: environment.profileLabels, model: model, now: realNow,
                                           hiddenKinds: config.hiddenHomeBalanceKinds)
                    case .calendar:
                        if !highlights.isEmpty {
                            HomeCalendarSection(highlights: highlights)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
    }

    /// 页面用的「此刻」：Debug 下有模拟场景时固定为场景时刻（见 HomeMockScenario）
    private func displayDate(_ date: Date) -> Date {
        #if DEBUG
        if let mock = HomeMockScenario.current { return mock.now }
        #endif
        return date
    }

    // MARK: 电费

    /// 主页显示着的电费类型：余额分区或对应卡片被隐藏的不再自动查询（默认照明、空调都查）
    private var visibleElectricityTypes: [Int] {
        guard !config.hiddenHomeSections.contains(.balance) else { return [] }
        return HomeModel.electricityTypes.filter { type in
            !config.hiddenHomeBalanceKinds.contains(type == BalanceType.electric ? .electric : .ac)
        }
    }

    private func refreshElectricity(force: Bool) async {
        let types = visibleElectricityTypes
        guard !types.isEmpty else { return }
        _ = await model.refreshElectricity(environment: environment, force: force, types: types)
    }

    // MARK: 考表

    /// 已登录才拉取；未到刷新间隔且非下拉刷新时跳过。失败保留缓存（静默）
    private func refreshExams(force: Bool) async {
        let store = environment.examSchedule
        guard force || store.needsRefresh() else { return }
        guard await environment.scuAuth.isReady else { return }
        let owner = await environment.scuAuth.principal
        let api = ZhjwApiService(auth: environment.zhjwAuth)
        await store.refresh(owner: owner) {
            try await api.fetchExamPlan()
        }
    }
}

/// 主页本地数据：当前课表、校历与电费最新采样（课表页各自持有 CourseProvider，
/// 这里只读同一个 DatabaseService）
@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var config: ScheduleConfig?
    @Published private(set) var courses: [Course] = []
    /// 首次读库完成前不显示「还没有课表」，避免空态闪现
    @Published private(set) var hasLoaded = false
    @Published private(set) var calendar: AcademicCalendarData?
    /// 电费各类型最新读数（BalanceType → 采样）；房间未绑定时为空
    @Published private(set) var electricity: [Int: BalanceRecord] = [:]
    /// 正在实时查询的电费类型（余额卡按类型显示占位，点哪张刷新哪张）
    @Published private(set) var refreshingElectricity: Set<Int> = []

    /// 电费自动实时查询的最小间隔：最新采样比这更旧才查（下拉刷新不受限）。
    /// 开启守护时云端每小时一条样本，前台同步即可保鲜，基本不会触发
    static let electricityRefreshInterval: TimeInterval = 60 * 60

    nonisolated static let electricityTypes = [BalanceType.electric, BalanceType.ac]

    func reloadSchedule(from database: DatabaseService) async {
        #if DEBUG
        if HomeMockScenario.current != nil {
            config = HomeMockScenario.config
            courses = HomeMockScenario.courses
            hasLoaded = true
            return
        }
        #endif
        let config = await database.getScheduleConfig()
        let courses = await database.getCourses()
        if config != self.config { self.config = config }
        if courses != self.courses { self.courses = courses }
        hasLoaded = true
    }

    /// 校历只取一次（loadCalendar 每次都会触发远程更新，不随 tab 切换重复请求）
    func loadCalendarIfNeeded() async {
        guard calendar == nil else { return }
        let data = await AcademicCalendarService().loadCalendar()
        calendar = data.semesters.isEmpty ? nil : data
    }

    /// 读本地最新采样。实时查询的读数在守护云端新鲜时不落库（见 ElectricitySampler），
    /// 所以与内存中的读数取较新的一条
    func reloadElectricity(from database: DatabaseService) async {
        guard let room = RoomBinding.stored() else {
            if !electricity.isEmpty { electricity = [:] }
            return
        }
        var latest: [Int: BalanceRecord] = [:]
        for type in Self.electricityTypes {
            let stored = try? await database.getLatestBalanceRecord(roomKey: room.roomKey, balanceType: type)
            let current = electricity[type].flatMap { $0.roomKey == room.roomKey ? $0 : nil }
            latest[type] = [stored, current].compactMap { $0 }.max { $0.timestamp < $1.timestamp }
        }
        if latest != electricity { electricity = latest }
    }

    /// 已绑定房间且已登录时，最新读数超过刷新间隔（或下拉刷新、点击余额卡）则实时查询所给类型
    /// （默认照明 + 空调）；同类型已在查询时不重复发起（同电费页）。采样按电费页同一策略落库。
    /// 失败静默保留旧读数（余额页脚注明「电费读数更新于 N 小时前」）
    ///
    /// 返回这次查询的结果：true 全部查到，false 有没查到的（含未登录），nil 没有发起查询
    /// （没绑房间、读数还新、同类型已在查）——点余额卡时据此给触感反馈
    @discardableResult
    func refreshElectricity(
        environment: AppEnvironment, force: Bool, types: [Int] = HomeModel.electricityTypes
    ) async -> Bool? {
        await reloadElectricity(from: environment.database)
        guard let room = RoomBinding.stored() else { return nil }
        let oldest = types.map { electricity[$0]?.date ?? .distantPast }.min() ?? .distantPast
        guard force || Date().timeIntervalSince(oldest) > Self.electricityRefreshInterval else { return nil }
        guard await environment.scuAuth.isReady else { return false }

        let types = types.filter { !refreshingElectricity.contains($0) }
        guard !types.isEmpty else { return nil }
        refreshingElectricity.formUnion(types)
        defer { refreshingElectricity.subtract(types) }
        let api = PayAppApiService(auth: environment.payappAuth)
        var results: [Int: PayAppApiService.RoomInfo] = [:]
        for type in types {
            results[type] = try? await api.queryRoomInfo(cusNo: room.cusNo, type: type, cusName: room.cusName)
        }
        // 查询期间换绑/解绑了房间时丢弃结果
        guard RoomBinding.stored()?.roomKey == room.roomKey else { return nil }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for (type, info) in results {
            await ElectricitySampler.record(
                info, type: type, roomKey: room.roomKey,
                database: environment.database, guardian: environment.guardian)
            electricity[type] = BalanceRecord(
                id: nil, roomKey: room.roomKey, balanceType: type,
                timestamp: nowMs, balance: info.balance, price: info.price)
        }
        return results.count == types.count
    }
}
