import SwiftUI
import Charts

/// 余额类型常量，与 SCU 缴费平台 API 一致
/// （对应 Flutter 版 kBalanceTypeElectric / kBalanceTypeAc）
enum BalanceType {
    /// 照明电费
    static let electric = 1
    /// 空调电费
    static let ac = 2
}

/// 房间绑定信息。
/// `cusNo` = 学号、`cusName` = 户名（真实姓名），均自动取自登录账号，
/// 与 Flutter 版 BindRoomDialog 一致，不询问用户（对应 bind_room_dialog.dart）。
struct RoomBinding: Equatable {
    var schoolCode = ""
    var schoolName = ""
    var regCode = ""
    var regName = ""
    var unitCode = ""
    var unitName = ""
    var roomNo = ""
    var cusNo = ""
    var cusName = ""

    /// 房间标识：仅由房间属性构成，与 Flutter 版 _roomKeyFor 一致（下划线分隔）。
    /// 余额是房间维度的公共数据，历史记录按房间共享，不包含账号信息。
    var roomKey: String { "\(schoolCode)_\(regCode)_\(unitCode)_\(roomNo)" }

    var displayName: String {
        [schoolName, regName, unitName, roomNo].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 电费页已持久化的绑定（与下方 @AppStorage 同键）；未绑定或旧格式为 nil。
    /// 供主页余额卡等无页面上下文处读取
    static func stored(in defaults: UserDefaults = .standard) -> RoomBinding? {
        let binding = RoomBinding(
            schoolCode: defaults.string(forKey: "balance_room_school_code") ?? "",
            schoolName: defaults.string(forKey: "balance_room_school_name") ?? "",
            regCode: defaults.string(forKey: "balance_room_reg_code") ?? "",
            regName: defaults.string(forKey: "balance_room_reg_name") ?? "",
            unitCode: defaults.string(forKey: "balance_room_unit_code") ?? "",
            unitName: defaults.string(forKey: "balance_room_unit_name") ?? "",
            roomNo: defaults.string(forKey: "balance_room_no") ?? "",
            cusNo: defaults.string(forKey: "balance_room_cus_no") ?? "",
            cusName: defaults.string(forKey: "balance_room_cus_name") ?? ""
        )
        guard defaults.integer(forKey: "balance_binding_version") >= 2,
              !binding.cusNo.isEmpty, !binding.roomNo.isEmpty else { return nil }
        return binding
    }

    /// 电费小组件按房间从共享库取采样：绑定/解绑后镜像到 App Group（nil = 未绑定）
    static func publishToWidgets(_ binding: RoomBinding?) {
        WidgetUpdateService.publishRoom(key: binding?.roomKey, name: binding?.displayName ?? "")
    }
}

/// 电费采样写入策略（电费页与主页余额卡共用）：每次成功查询记录一条历史快照，
/// 保留 365 天（与 Flutter 版一致；失败不影响主流程）。
/// M2 守护策略：开启守护且云端样本新鲜（≤1h）时不写——历史与图表只来自云端样本；
/// 云端异常/未开启时恢复写入（冗余兜底；本地与云端样本同为真实读数，曲线上并存，无需清理）
@MainActor
enum ElectricitySampler {
    static func record(
        _ info: PayAppApiService.RoomInfo, type: Int, roomKey: String,
        database: DatabaseService, guardian: GuardianManager
    ) async {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard guardian.shouldRecordLocalSample(nowMs: nowMs) else { return }
        let record = BalanceRecord(
            id: nil,
            roomKey: roomKey,
            balanceType: type,
            timestamp: nowMs,
            balance: info.balance,
            price: info.price
        )
        do {
            try await database.insertBalanceRecord(record)
            try await database.deleteBalanceRecordsBefore(
                threshold: nowMs - 365 * 24 * 3600 * 1000)
            WidgetUpdateService.reload(WidgetUpdateService.Kind.electricity)
        } catch {
            // 采样失败忽略
        }
    }
}

/// 电费查询页（对应 balance_query_page.dart + BalanceList）：
/// 绑定房间 + 照明/空调余额两张卡 + 历史趋势
struct BalanceQueryPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    // 绑定持久化。v2 语义：cusNo=学号、cusName=自动取自登录账号；
    // 旧格式（cusNo 为拼接房间串、type=0）一律视为未绑定。
    @AppStorage("balance_room_school_code") private var schoolCode = ""
    @AppStorage("balance_room_reg_code") private var regCode = ""
    @AppStorage("balance_room_unit_code") private var unitCode = ""
    @AppStorage("balance_room_no") private var roomNo = ""
    @AppStorage("balance_room_school_name") private var schoolName = ""
    @AppStorage("balance_room_reg_name") private var regName = ""
    @AppStorage("balance_room_unit_name") private var unitName = ""
    @AppStorage("balance_room_cus_no") private var cusNo = ""
    @AppStorage("balance_room_cus_name") private var cusName = ""
    @AppStorage("balance_binding_version") private var bindingVersion = 0

    @State private var infos: [Int: PayAppApiService.RoomInfo] = [:]
    @State private var errors: [Int: String] = [:]
    @State private var loadingTypes: Set<Int> = []
    @State private var needsLogin = false
    @State private var showBindSheet = false
    @State private var trendType = BalanceType.electric
    /// 趋势时间范围由用户选择（对应 Flutter BalanceTrendRangeSelector，默认近 7 天）
    @State private var trendRange = BalanceTrendRange.days7
    /// 自定义起止日期（仅年月日有效，按北京日历日解释），默认近 7 天
    @State private var customStart = BeijingTime.calendar.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var customEnd = Date()
    /// 各类型全部历史（数据库仅保留 365 天，按时间升序）。时间范围在内存中筛选：
    /// 切换 7/30/90 天时坐标域与数据同一帧更新，不会先按新坐标域画旧数据、
    /// 等异步读库回来再跳一次（图表「抽搐」的原因）
    @State private var histories: [Int: [BalanceRecord]] = [:]
    /// 采样记录展开时对应的查询条件；条件变化即自动收起（同帧生效，无需 onChange）
    @State private var expandedQuery: HistoryQuery?
    private let collapsedRecordCount = 5

    private var api: PayAppApiService {
        PayAppApiService(auth: environment.payappAuth)
    }

    private var binding: RoomBinding {
        RoomBinding(
            schoolCode: schoolCode, schoolName: schoolName,
            regCode: regCode, regName: regName,
            unitCode: unitCode, unitName: unitName,
            roomNo: roomNo, cusNo: cusNo, cusName: cusName
        )
    }

    private var isBound: Bool { bindingVersion >= 2 && !cusNo.isEmpty && !roomNo.isEmpty }

    /// 首次加载且尚无任何数据/错误时展示全屏 loading
    private var isInitialLoading: Bool {
        infos.isEmpty && errors.isEmpty
            && (loadingTypes.contains(BalanceType.electric) || loadingTypes.contains(BalanceType.ac))
    }

    var body: some View {
        Group {
            if !isBound {
                ContentUnavailableView {
                    Label("尚未绑定房间", systemImage: "bolt.badge.clock")
                } description: {
                    Text("绑定后可查看电费余额与用量趋势")
                } actions: {
                    Button("绑定房间") { showBindSheet = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if needsLogin {
                ContentUnavailableView("未登录", systemImage: "person.badge.key")
            } else if isInitialLoading {
                ProgressView("查询中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                balanceContent
            }
        }
        .navigationTitle("电费查询")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isBound {
                ToolbarItem(placement: .topBarTrailing) {
                    roomMenu
                }
            }
        }
        .task {
            if isBound {
                // 先读本地历史，查询结束展示内容时图表已有数据；新采样由 refresh 写入后回读
                await loadHistory()
                await syncCloudSamples()
                await loadAll()
            }
        }
        .refreshable {
            await syncCloudSamples()
            await loadAll()
        }
        .sheet(isPresented: $showBindSheet) {
            NavigationStack {
                BindRoomDialog(api: api, initial: isBound ? binding : RoomBinding()) { bound in
                    save(bound)
                    showBindSheet = false
                    infos = [:]
                    errors = [:]
                    histories = [:]
                    Task {
                        await loadHistory()
                        await loadAll()
                    }
                }
            }
        }
    }

    // MARK: - 内容

    /// 房间菜单：显示绑定信息 + 重新绑定 / 解绑
    private var roomMenu: some View {
        Menu {
            Section {
                Text(binding.displayName)
                Text("户名 \(cusName)")
            }
            Button("重新绑定") { showBindSheet = true }
            Button(role: .destructive) {
                Task { await unbind() }
            } label: {
                Text("解绑房间")
            }
        } label: {
            Label("房间", systemImage: "ellipsis")
        }
    }

    @ViewBuilder
    private var balanceContent: some View {
        // 一次算齐全部绘图派生数据：SwiftUI 计算属性每次访问都会重算，
        // 若在 body 多处直接访问，同一帧内范围筛选会重复执行多次
        let data = trendDisplayData
        List {
            Section {
                // 照明 / 空调余额并排大数字（与「我的」页标签行同一视觉语言），
                // 点击各自重新查询（同「我的」页校园卡余额）
                HStack(alignment: .top, spacing: 12) {
                    BalanceFigure(
                        title: "照明", icon: "bolt.fill", tint: .orange,
                        info: infos[BalanceType.electric],
                        isLoading: loadingTypes.contains(BalanceType.electric),
                        errorMessage: errors[BalanceType.electric]
                    ) {
                        Task { await refresh(type: BalanceType.electric) }
                    }
                    Divider()
                    BalanceFigure(
                        title: "空调", icon: "snowflake", tint: .blue,
                        info: infos[BalanceType.ac],
                        isLoading: loadingTypes.contains(BalanceType.ac),
                        errorMessage: errors[BalanceType.ac]
                    ) {
                        Task { await refresh(type: BalanceType.ac) }
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("余额")
            } footer: {
                Text(verbatim: binding.displayName)
            }

            trendSection(data)

            if !data.records.isEmpty {
                recordsSection(data.records)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func trendSection(_ data: TrendDisplayData) -> some View {
        Section {
            Picker("时间范围", selection: $trendRange) {
                Text("7 天").tag(BalanceTrendRange.days7)
                Text("30 天").tag(BalanceTrendRange.days30)
                Text("90 天").tag(BalanceTrendRange.days90)
                Text("自定义").tag(BalanceTrendRange.custom)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)

            if trendRange == .custom {
                // 系统标准「开始/结束」两行（同日历事件编辑）；互为边界，不会出现起晚于止；
                // 最早一年前（历史仅保留 365 天）
                DatePicker("开始", selection: $customStart,
                           in: earliestCustomDate...customEnd, displayedComponents: .date)
                DatePicker("结束", selection: $customEnd,
                           in: customStart...Date(), displayedComponents: .date)
            }

            // 图表与空态同高、用量两行常驻：切换范围时分区高度不变，列表不跳动
            Group {
                if data.records.isEmpty {
                    TrendEmptyPlaceholder()
                } else {
                    // 以查询条件为身份：切换范围/类型时拖动选中态随之清空，
                    // 不会把旧范围的选中时间套到新数据上闪一帧
                    BalanceTrendChart(data: data)
                        .id(historyQuery)
                }
            }
            .frame(height: 200)
            .padding(.vertical, 8)

            let consumed = data.consumed
            let price = infos[trendType]?.price ?? data.records.last?.price ?? 0
            LabeledContent("期间用量") {
                Text(verbatim: consumed.map { price > 0 ? String(format: String(localized: "%.2f 度"), $0 / price) : "—" } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("期间电费") {
                Text(verbatim: consumed.map { String(format: String(localized: "%.2f 元"), $0) } ?? "—")
                    .monospacedDigit()
            }
        } header: {
            // 照明/空调切换收进标题行菜单，分区内只保留时间范围一个分段控件
            HStack {
                Text("余额趋势")
                Spacer()
                Picker("类型", selection: $trendType) {
                    Text("照明").tag(BalanceType.electric)
                    Text("空调").tag(BalanceType.ac)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    /// 采样记录：默认最近几条，可展开全部（新→旧）
    private func recordsSection(_ records: [BalanceRecord]) -> some View {
        let expanded = expandedQuery == historyQuery
        let newestFirst = records.reversed()
        let visible = expanded ? Array(newestFirst) : Array(newestFirst.prefix(collapsedRecordCount))
        return Section {
            ForEach(visible, id: \.timestamp) { record in
                LabeledContent {
                    Text(verbatim: String(format: String(localized: "%.2f 元"), record.balance))
                        .monospacedDigit()
                } label: {
                    Text(verbatim: BeijingTime.format(record.date, pattern: "MM-dd HH:mm"))
                        .monospacedDigit()
                }
            }
            if records.count > collapsedRecordCount {
                Button {
                    withAnimation {
                        expandedQuery = expanded ? nil : historyQuery
                    }
                } label: {
                    expanded ? Text("收起") : Text("展开全部（\(records.count)）")
                }
            }
        } header: {
            Text("采样记录（\(records.count)）")
        }
    }

    // MARK: - 趋势图派生数据

    private var trendDisplayData: TrendDisplayData {
        let interval = trendInterval
        let records = BalanceTrendMath.records(histories[trendType] ?? [], in: interval)
        return TrendDisplayData(
            records: records,
            plotPoints: BalanceTrendMath.plotPoints(records),
            interval: interval,
            axisDates: BalanceTrendMath.axisDates(in: interval),
            axisPattern: BalanceTrendMath.axisPattern(span: interval.duration),
            yDomain: BalanceTrendMath.yDomain(for: records.map(\.balance))
        )
    }

    /// 当前所选趋势时间范围（UTC 即时区间）
    private var trendInterval: DateInterval {
        switch trendRange {
        case .days7: BalanceTrendMath.presetInterval(days: 7)
        case .days30: BalanceTrendMath.presetInterval(days: 30)
        case .days90: BalanceTrendMath.presetInterval(days: 90)
        case .custom: BalanceTrendMath.customInterval(from: customStart, to: customEnd)
        }
    }

    /// 自定义范围最早可选日：一年前（历史记录仅保留 365 天）
    private var earliestCustomDate: Date {
        BeijingTime.calendar.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    }

    /// 趋势查询条件：类型或时间范围变化即视为新查询（重置选中态与记录展开）
    private struct HistoryQuery: Hashable {
        var type: Int
        var interval: DateInterval
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(type: trendType, interval: trendInterval)
    }

    // MARK: - 查询与采样（对应 balance_query_provider.dart _loadBalanceFor/_recordHistory）

    private func ensureAuthReady() async -> Bool {
        if environment.authBus.scuState == .ready { return true }
        return await environment.scuAuth.isReady
    }

    private func loadAll() async {
        guard await ensureAuthReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        // 并发查询照明（type=1）与空调（type=2）
        async let e: Void = refresh(type: BalanceType.electric)
        async let a: Void = refresh(type: BalanceType.ac)
        _ = await (e, a)
    }

    /// 云端样本增量同步（未开启守护时为空操作）
    private func syncCloudSamples() async {
        guard environment.guardian.loggedIn, isBound else { return }
        let inserted = await environment.guardian.syncSamples(
            database: environment.database, roomKey: binding.roomKey)
        if inserted > 0 {
            await loadHistory()
        }
    }

    private func refresh(type: Int) async {
        guard await ensureAuthReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        // 点击刷新与下拉刷新可能重叠：同类型已在查询时不重复发起
        guard !loadingTypes.contains(type) else { return }
        loadingTypes.insert(type)
        defer { loadingTypes.remove(type) }
        do {
            let info = try await api.queryRoomInfo(cusNo: cusNo, type: type, cusName: cusName)
            infos[type] = info
            errors[type] = nil
            await record(info, type: type)
            await loadHistory(types: [type])
        } catch let error as SCUError where error.isUnauthenticated {
            needsLogin = true
        } catch {
            errors[type] = error.localizedDescription
        }
    }

    /// 记录一条历史快照（写入策略见 ElectricitySampler）
    private func record(_ info: PayAppApiService.RoomInfo, type: Int) async {
        await ElectricitySampler.record(
            info, type: type, roomKey: binding.roomKey,
            database: environment.database, guardian: environment.guardian)
    }

    /// 读取各类型全部历史（数据库只保留 365 天，量级为每日数条，整读无压力）；
    /// 时间范围由 trendDisplayData 在内存中筛选
    private func loadHistory(types: [Int] = [BalanceType.electric, BalanceType.ac]) async {
        let key = binding.roomKey
        for type in types {
            let records = (try? await environment.database.getBalanceRecords(
                roomKey: key, balanceType: type)) ?? []
            // 读取期间换绑/解绑了房间时丢弃过期结果
            guard key == binding.roomKey else { return }
            histories[type] = records
        }
    }

    // MARK: - 绑定持久化

    private func save(_ bound: RoomBinding) {
        schoolCode = bound.schoolCode
        regCode = bound.regCode
        unitCode = bound.unitCode
        roomNo = bound.roomNo
        schoolName = bound.schoolName
        regName = bound.regName
        unitName = bound.unitName
        cusNo = bound.cusNo
        cusName = bound.cusName
        bindingVersion = 2
        RoomBinding.publishToWidgets(bound)
    }

    private func unbind() async {
        let key = binding.roomKey
        schoolCode = ""; regCode = ""; unitCode = ""; roomNo = ""
        schoolName = ""; regName = ""; unitName = ""
        cusNo = ""; cusName = ""
        bindingVersion = 0
        RoomBinding.publishToWidgets(nil)
        infos = [:]
        errors = [:]
        histories = [:]
        // 同步删除该房间的历史记录，避免残留（对应 removeBinding）
        try? await environment.database.deleteBalanceRecordsByRoom(roomKey: key)
    }
}

// MARK: - 余额数字（对应 balance_card.dart）

/// 单类余额：类型标签 + 圆体大数字（低于 10 元标红）+ 单价；整块点击重新查询
///（同「我的」页校园卡余额，对应 Dart onTap: retry）。首次加载转圈；
/// 有旧值时刷新中数字显示为占位条，失败保留旧值并提示
private struct BalanceFigure: View {
    let title: LocalizedStringKey
    let icon: String
    let tint: Color
    let info: PayAppApiService.RoomInfo?
    let isLoading: Bool
    let errorMessage: String?
    let onRefresh: () -> Void

    /// 标题行固定高度：闪电与雪花图标高度不同，不固定会让两列数字上下错位
    @ScaledMetric(relativeTo: .subheadline) private var titleHeight: CGFloat = 22

    var body: some View {
        Button {
            if !isLoading { onRefresh() }
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                    Text(title)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
                .frame(height: titleHeight)
                if let info {
                    Text(verbatim: String(format: "%.2f", info.balance))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(info.balance < 10 ? .red : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .redacted(reason: isLoading ? .placeholder : [])
                    // 失败提示顶替单价行，行高不变
                    if errorMessage != nil && !isLoading {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.circle")
                            Text("刷新失败")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    } else if info.price > 0 {
                        Text(verbatim: String(format: String(localized: "单价 %.4f 元/度"), info.price))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if isLoading {
                    ProgressView()
                        .frame(minHeight: 40)
                } else if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    Text("点击重试")
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(verbatim: "—")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        // 非默认样式：同一行两个按钮各自响应点击，不会点一处触发整行
        .buttonStyle(.plain)
        .animation(.default, value: isLoading)
    }
}

// MARK: - 余额趋势图

/// 趋势图全部绘图输入，一次筛选生成，避免 body 求值期间重复计算
private struct TrendDisplayData {
    /// 所选范围内的全部采样（升序）：采样记录列表与期间用量用，不做日聚合
    var records: [BalanceRecord]
    /// 折线顶点：压掉余额未变的平台中段，分批扣费不再画成断崖（见 BalanceTrendMath.plotPoints）
    var plotPoints: [BalanceRecord]
    /// 横轴坐标域 = 用户所选时间范围（不随数据自动缩放）
    var interval: DateInterval
    /// 横轴刻度：范围内部的日界（单日范围为 6/12/18 点）
    var axisDates: [Date]
    /// 横轴标签格式：单日范围 HH:mm，否则 MM-dd
    var axisPattern: String
    /// 纵轴范围：贴合数据并留边距
    var yDomain: ClosedRange<Double>

    /// 期间用电金额：相邻采样降幅累加，充值不抵扣用电；不足 2 条采样时为 nil
    var consumed: Double? { BalanceTrendMath.consumption(of: records) }
}

/// 趋势折线：画所选范围内的余额变化点，纵轴贴合数据范围（不从 0 起），只画水平网格；
/// 按住拖动显示最近顶点的余额与时刻（对应 Flutter 版折线图 tooltip），
/// 只吸附折线顶点，选中圆点始终落在线上。
/// 拖动选中态放在本视图内：拖动时只重算图表，不牵动整页 body
private struct BalanceTrendChart: View {
    let data: TrendDisplayData

    @State private var selectedDate: Date?

    var body: some View {
        let selected = selectedDate.flatMap { BalanceTrendMath.nearest(in: data.plotPoints, to: $0) }
        Chart {
            // 矢量化整体绘制：定时采样量级为数千点，逐点 ForEach 出 Mark 拖动会卡顿。
            // 面积从 0 起、由绘图区裁剪掉纵轴下界以下部分；渐变对齐绘图区，
            // 不随各范围数据高度伸缩
            AreaPlot(data.plotPoints, x: .value("时间", \.date), y: .value("余额", \.balance))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.25), Color.accentColor.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .alignsMarkStylesWithPlotArea()
            LinePlot(data.plotPoints, x: .value("时间", \.date), y: .value("余额", \.balance))
                .foregroundStyle(Color.accentColor)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // 末点（或唯一点）标圆点，单点时也有可见标记
            if let last = data.plotPoints.last, selected == nil {
                PointMark(
                    x: .value("时间", last.date),
                    y: .value("余额", last.balance)
                )
                .foregroundStyle(Color.accentColor)
                .symbolSize(40)
            }
            if let selected {
                RuleMark(x: .value("时间", selected.date))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        VStack(spacing: 2) {
                            Text(verbatim: String(format: String(localized: "%.2f 元"), selected.balance))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            Text(verbatim: BeijingTime.format(selected.date, pattern: "MM-dd HH:mm"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    }
                PointMark(
                    x: .value("时间", selected.date),
                    y: .value("余额", selected.balance)
                )
                .foregroundStyle(Color.accentColor)
                .symbolSize(60)
            }
        }
        .chartXScale(domain: data.interval.start...data.interval.end)
        .chartYScale(domain: data.yDomain)
        // 坐标域外的标记裁掉，任何情况下都不会画出绘图区
        .chartPlotStyle { $0.clipped() }
        .chartXSelection(value: $selectedDate)
        .chartXAxis {
            AxisMarks(values: data.axisDates) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(BeijingTime.format(date, pattern: data.axisPattern))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) {
                AxisGridLine()
                AxisValueLabel()
            }
        }
    }
}

/// 趋势空态：与图表同高占位，切换到无数据的范围时分区高度不变
private struct TrendEmptyPlaceholder: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("暂无数据")
                .font(.headline)
            Text("所选时段内没有余额记录；每次查询余额会记录一次")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 绑定对话框（对应 bind_room_dialog.dart：校区→楼栋→单元（可选）→房间号；
// 户名/学号自动取自登录账号，不询问用户）

private struct BindRoomDialog: View {
    let api: PayAppApiService
    let initial: RoomBinding
    let onBound: (RoomBinding) -> Void

    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var campuses: [PayAppApiService.Option] = []
    @State private var buildings: [PayAppApiService.Option] = []
    @State private var units: [PayAppApiService.Option] = []
    /// 已加载单元列表后为 true；区分「加载中」与「该楼栋未划分单元」
    @State private var unitsLoaded = false
    @State private var state: RoomBinding
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(api: PayAppApiService, initial: RoomBinding, onBound: @escaping (RoomBinding) -> Void) {
        self.api = api
        self.initial = initial
        self.onBound = onBound
        _state = State(initialValue: initial)
    }

    /// 学号：优先 wfw 档案缓存，回退登录账号
    private var accountNumber: String {
        UserDefaults.standard.string(forKey: StorageKeys.scuUserNumber)
            ?? environment.authBus.username ?? ""
    }

    /// 户名（真实姓名）：自动取自登录账号
    private var accountRealname: String {
        UserDefaults.standard.string(forKey: StorageKeys.scuUserRealname)
            ?? environment.authBus.realname ?? ""
    }

    /// 是否需要选择单元（楼栋未划分单元时允许为空，对应 Flutter _hasUnits=false）
    private var unitRequired: Bool { !unitsLoaded || !units.isEmpty }

    private var canSubmit: Bool {
        !state.schoolCode.isEmpty && !state.regCode.isEmpty && !state.roomNo.isEmpty
            && (!unitRequired || !state.unitCode.isEmpty)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    if accountRealname.isEmpty && accountNumber.isEmpty {
                        Text("正在获取账号信息…")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(accountRealname.isEmpty ? "—" : accountRealname)
                            Text(accountNumber)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("缴费账户")
            } footer: {
                Text("户名与户号取自当前登录账号，房间需为本人寝室")
            }

            Section("位置") {
                Picker("校区", selection: $state.schoolCode) {
                    Text("请选择").tag("")
                    ForEach(campuses) { Text($0.name).tag($0.code) }
                }
                Picker("楼栋", selection: $state.regCode) {
                    (state.regCode.isEmpty ? Text("请先选校区") : Text("请选择")).tag("")
                    ForEach(buildings) { Text($0.name).tag($0.code) }
                }
                .disabled(state.schoolCode.isEmpty)
                if unitRequired {
                    Picker("单元", selection: $state.unitCode) {
                        (state.unitCode.isEmpty ? Text("请先选楼栋") : Text("请选择")).tag("")
                        ForEach(units) { Text($0.name).tag($0.code) }
                    }
                    .disabled(state.regCode.isEmpty)
                } else {
                    LabeledContent("单元", value: String(localized: "未划分"))
                }
                TextField("房间号", text: $state.roomNo)
                    .keyboardType(.numbersAndPunctuation)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("绑定房间")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isLoading {
                    ProgressView()
                } else {
                    Button("绑定") {
                        Task { await verify() }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        .task {
            // 冷启动档案未就绪时补拉一次（户名/学号来源）
            if accountRealname.isEmpty || accountNumber.isEmpty {
                await environment.fetchUserInfo()
            }
            campuses = (try? await api.fetchCampuses()) ?? []
            if !state.schoolCode.isEmpty {
                buildings = (try? await api.fetchBuildings(schoolCode: state.schoolCode)) ?? []
            }
            if !state.regCode.isEmpty {
                await loadUnits()
            }
        }
        .onChange(of: state.schoolCode) { _, code in
            state.regCode = ""
            state.unitCode = ""
            buildings = []
            units = []
            unitsLoaded = false
            Task {
                buildings = (try? await api.fetchBuildings(schoolCode: code)) ?? []
            }
        }
        .onChange(of: state.regCode) {
            state.unitCode = ""
            units = []
            unitsLoaded = false
            Task { await loadUnits() }
        }
    }

    private func loadUnits() async {
        let loaded = (try? await api.fetchUnits(
            schoolCode: state.schoolCode, regCode: state.regCode)) ?? []
        units = loaded
        unitsLoaded = true
    }

    private func verify() async {
        guard !accountNumber.isEmpty else {
            errorMessage = String(localized: "未获取到学号，请稍后重试或重新登录")
            return
        }
        guard !accountRealname.isEmpty else {
            errorMessage = String(localized: "未获取到姓名，请稍后重试或重新登录")
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 验证固定用照明（type=1），cusNo=学号、cusName=登录账号真实姓名
            let ok = try await api.verifyRoom(
                cusNo: accountNumber, type: BalanceType.electric, cusName: accountRealname,
                schoolCode: state.schoolCode, regCode: state.regCode,
                unitCode: state.unitCode, roomNo: state.roomNo
            )
            guard ok else {
                errorMessage = String(localized: "房间验证失败：请核对位置与房间号")
                return
            }
            var bound = state
            bound.cusNo = accountNumber
            bound.cusName = accountRealname
            bound.schoolName = campuses.first { $0.code == state.schoolCode }?.name ?? ""
            bound.regName = buildings.first { $0.code == state.regCode }?.name ?? ""
            bound.unitName = units.first { $0.code == state.unitCode }?.name ?? ""
            onBound(bound)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
