import SwiftUI

// MARK: - 状态展示辅助（颜色/图标/文案；对应 Dart 版五状态五色）

extension ClassroomPeriodStatus {
    /// 界面文案：经 String(localized:) 取本地化值，避免经 String 属性漏斗 verbatim 进 Text/Label
    var label: String {
        switch self {
        case .free: return String(localized: "空闲")
        case .inClass: return String(localized: "上课中")
        case .exam: return String(localized: "考试中")
        case .experiment: return String(localized: "实验中")
        case .borrowed: return String(localized: "已借用")
        }
    }

    var icon: String {
        switch self {
        case .free: return "checkmark.circle"
        case .inClass: return "graduationcap.fill"
        case .exam: return "doc.text.fill"
        case .experiment: return "flask.fill"
        case .borrowed: return "lock.fill"
        }
    }

    var color: Color {
        switch self {
        case .free: return .green
        case .inClass: return .red
        case .exam: return .orange
        case .experiment: return .purple
        case .borrowed: return Color(red: 0.72, green: 0.45, blue: 0.0)  // 深琥珀，浅色背景可读
        }
    }
}

// MARK: - 教室查询：选楼页（顶部校区分段 + 该校区的楼）→ push 教室列表页 → 教室详情 sheet

/// 原先是 校区 → 教学楼 → 教室列表 → 详情 四层 push（照搬 Flutter 三级下钻）。现在校区是选楼页顶部的
/// 分段、详情是 sheet：进来点一次楼就看到教室，返回两次离开（用户认可「两次点击和返回」；
/// 单页就地换成教室列表 + 导航标题菜单换楼被否决）
struct ClassroomPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus
    @StateObject private var store = ClassroomStore()
    @State private var needsLogin = false

    /// 选楼时看的校区（nil = 江安）：望江一个校区就有约 50 栋楼，各校区铺在一个列表里要滚很久
    @State private var pickerCampusNumber: String?
    // 日期、排序、空闲时段放在选楼页：返回换一栋楼时保持不变
    @State private var selectedDate = Date()
    @State private var periodFilter: ClassroomPeriodFilter = .all
    @State private var sortOrder: ClassroomSortOrder = .roomNumber

    var body: some View {
        List {
            buildingSections
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay }
        .listRefreshable {
            await store.ensureIndexLoaded(forceRefresh: true)
        }
        // 校区分段属于顶栏（原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            if store.campuses.count > 1 {
                campusPicker
            }
        }
        .navigationTitle("教室查询")
        .navigationBarTitleDisplayMode(.inline)
        .task { await initialLoad() }
        .onChange(of: authBus.scuState) {
            Task { await initialLoad() }
        }
    }

    // MARK: 选楼（顶部分段选校区，列表只列该校区的楼）

    /// 江安排第一（用户要求），其余按教务索引顺序
    private var orderedCampuses: [ClassroomCampus] {
        ClassroomListLogic.orderedCampuses(store.campuses)
    }

    private var pickerCampus: ClassroomCampus? {
        store.campuses.first { $0.campusNumber == pickerCampusNumber } ?? orderedCampuses.first
    }

    private var campusPicker: some View {
        Picker("校区", selection: Binding(
            get: { pickerCampus?.campusNumber ?? "" },
            set: { pickerCampusNumber = $0 }
        )) {
            ForEach(orderedCampuses) { campus in
                Text(verbatim: campus.campusName).tag(campus.campusNumber)
            }
        }
        .pickerStyle(.segmented)
        .selectionFeedback(trigger: pickerCampus?.campusNumber)
    }

    @ViewBuilder
    private var buildingSections: some View {
        if let campus = pickerCampus {
            let buildings = store.buildings.filter { $0.campusNumber == campus.campusNumber }
            if !buildings.isEmpty {
                Section {
                    ForEach(buildings) { building in
                        NavigationLink {
                            ClassroomRoomsPage(
                                campus: campus,
                                building: building,
                                store: store,
                                selectedDate: $selectedDate,
                                periodFilter: $periodFilter,
                                sortOrder: $sortOrder
                            )
                        } label: {
                            // 只写楼名：原先每行前面都是同一个楼房图标，没有信息量
                            Text(verbatim: building.teachingBuildingName)
                        }
                    }
                }
            }
        }
    }

    /// 未登录 / 首次加载 / 失败（无旧数据时）：此时列表无行、不画分组底色，覆盖层自带底色
    @ViewBuilder
    private var stateOverlay: some View {
        if needsLogin || store.indexNeedsLogin {
            ScuLoginRequiredView("请先登录统一身份认证后查询教室")
        } else if store.campuses.isEmpty {
            if let error = store.indexError {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") {
                        Task { await store.ensureIndexLoaded(forceRefresh: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            } else if store.indexLoading {
                ProgressView("加载校区列表…")
                    .stateOverlayBackground()
            }
        } else if !store.buildings.contains(where: { $0.campusNumber == pickerCampus?.campusNumber }) {
            ContentUnavailableView("暂无教学楼", systemImage: "building.2")
                .stateOverlayBackground()
        }
    }

    private func initialLoad() async {
        guard await environment.scuSessionReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        store.attach(auth: environment.zhjwAuth) { [environment] in
            await environment.isSignedOut(after: $0)
        }
        // 已加载时内部自动跳过；登录态变化后首次加载在此触发
        await store.ensureIndexLoaded()
    }
}

// MARK: - 教室列表页（一栋楼某天的教室；日期、排序、空闲时段在右上角菜单，点教室弹全高详情 sheet）

struct ClassroomRoomsPage: View {
    let campus: ClassroomCampus
    let building: ClassroomBuilding
    @ObservedObject var store: ClassroomStore
    @Binding var selectedDate: Date
    @Binding var periodFilter: ClassroomPeriodFilter
    @Binding var sortOrder: ClassroomSortOrder

    @State private var showPeriodSheet = false
    @State private var showDateSheet = false
    @State private var detailRoom: ClassroomInfo?

    /// 各校区上课时间表不同，优先用当前查询校区的时间表
    private var campusTimeSlots: [TimeSlot] {
        ScheduleConfig.timeSlotsForCampusName(campus.campusName) ?? []
    }

    /// 可选日期范围：过去 7 天 ~ 未来 30 天（与 Dart 版一致）
    private var dateRange: ClosedRange<Date> {
        let today = BeijingTime.startOfTodayUtc()
        let start = BeijingTime.calendar.date(byAdding: .day, value: -7, to: today)!
        let end = BeijingTime.calendar.date(byAdding: .day, value: 30, to: today)!
        return start...end
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            page(clock: clock(at: timeline.date))
        }
        .navigationTitle(building.teachingBuildingName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPeriodSheet) {
            let current: ClosedRange<Int>? = if case .custom(let start, let end) = periodFilter {
                min(start, end)...max(start, end)
            } else {
                nil
            }
            ClassroomPeriodSheet(
                initialStart: current?.lowerBound ?? 1,
                initialEnd: current?.upperBound ?? ClassroomListLogic.periodCount
            ) { start, end in
                periodFilter = .custom(start: start, end: end)
            }
        }
        .sheet(isPresented: $showDateSheet) {
            ClassroomDateSheet(date: selectedDate, range: dateRange) { selectedDate = $0 }
        }
        // 直接全高弹出（用户要求；半高时下面一大半节次要再上拉才看得到）
        .sheet(item: $detailRoom) { room in
            if let result = store.queryResult {
                ClassroomDetailPage(
                    campus: campus,
                    building: building,
                    room: room,
                    timeSlots: result.slotsFor(room.classroomNumber),
                    queryDate: result.date,
                    teachingWeek: result.jxzc
                )
            }
        }
        .task { query() }
        .onChange(of: selectedDate) { query() }
        .onScuSignIn {
            if store.queryNeedsLogin { query(forceRefresh: true) }
        }
    }

    // MARK: 时钟（每分钟重算：当前节次、「能空多久」的参考节次）

    private struct Clock {
        var isToday: Bool
        /// 今天的当前节次（课间取下一节）：占用条高亮
        var currentPeriod: Int?
        /// 今天「现在」筛选、「能空多久」排序与行尾提示的起点（第一节前按第 1 节）
        var referencePeriod: Int?
    }

    private func clock(at now: Date) -> Clock {
        guard BeijingTime.isSameDay(selectedDate, now) else {
            return Clock(isToday: false)
        }
        let minute = ClassroomTimeMath.minuteOfDay(of: now)
        return Clock(
            isToday: true,
            currentPeriod: ClassroomTimeMath.currentPeriod(timeSlots: campusTimeSlots, minuteOfDay: minute),
            referencePeriod: ClassroomListLogic.referencePeriod(timeSlots: campusTimeSlots, minuteOfDay: minute)
        )
    }

    /// 「现在」在别的日期、今天课后不生效，按「全天」显示
    private func effectiveFilter(_ clock: Clock) -> ClassroomPeriodFilter {
        periodFilter == .now && clock.referencePeriod == nil ? .all : periodFilter
    }

    // MARK: 页面（单一稳定 List：加载/失败走覆盖层，不切换整个视图）

    private func page(clock: Clock) -> some View {
        List {
            roomSections(clock: clock)
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay }
        .listRefreshable {
            await store.refresh(campus: campus, building: building, date: selectedDate)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                filterMenu(clock: clock)
            }
        }
    }

    // MARK: 教室列表

    @ViewBuilder
    private func roomSections(clock: Clock) -> some View {
        if !store.queryNeedsLogin, let result = store.queryResult {
            let rooms = ClassroomListLogic.rooms(
                in: result,
                freeDuring: effectiveFilter(clock).periods(currentPeriod: clock.referencePeriod),
                sort: sortOrder,
                referencePeriod: clock.referencePeriod
            )
            let statusMaps = result.statusMapsByRoom()
            // 有旧数据时刷新失败：保留列表，仅提示错误
            if let error = store.queryError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if rooms.isEmpty {
                Group {
                    // 分开写两个字面量：三元表达式会推断成 String、不本地化
                    if effectiveFilter(clock) == .all {
                        ContentUnavailableView("暂无教室数据", systemImage: "door.left.hand.open")
                    } else {
                        ContentUnavailableView("所选节次没有空闲教室", systemImage: "door.left.hand.open")
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(rooms) { room in
                        Button {
                            detailRoom = room
                        } label: {
                            roomRow(room, statusMap: statusMaps[room.classroomNumber] ?? [:], clock: clock)
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: listSummary(teachingWeek: result.jxzc, roomCount: rooms.count, clock: clock))
                        legend
                    }
                    .textCase(nil)
                }
            }
        }
    }

    /// 未登录 / 首次加载 / 失败（无旧数据时）：此时列表无行、不画分组底色，覆盖层自带底色
    @ViewBuilder
    private var stateOverlay: some View {
        if store.queryNeedsLogin {
            ScuLoginRequiredView("登录已过期，请重新登录后查询")
        } else if store.queryResult == nil {
            if let error = store.queryError {
                ContentUnavailableView {
                    Label("查询失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { query(forceRefresh: true) }
                        .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            } else if store.queryLoading {
                ProgressView("查询教室占用…")
                    .stateOverlayBackground()
            }
        }
    }

    /// 教室名 + 行尾「空到 17:20 · 120 座」（今天才有「能空多久」），下方 12 节占用条
    private func roomRow(
        _ room: ClassroomInfo,
        statusMap: [Int: ClassroomPeriodStatus],
        clock: Clock
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: room.classroomName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    if let reference = clock.referencePeriod {
                        let availability = ClassroomListLogic.availability(statusMap, from: reference)
                        availabilityText(availability)
                            .foregroundStyle(availability.isFree ? ClassroomPeriodStatus.free.color : Color.secondary)
                        Text(verbatim: "·")
                            .foregroundStyle(Color.secondary)
                    }
                    Text("\(room.placeNum) 座")
                        .foregroundStyle(Color.secondary)
                }
                .font(.caption)
                PeriodStatusStrip(statusMap: statusMap, currentPeriod: clock.currentPeriod)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// 空闲：空到下一次占用的上课时刻；占用：最后一节被占的下课时刻后空闲（不认识的校区退回节次）
    private func availabilityText(_ availability: ClassroomAvailability) -> Text {
        let slots = campusTimeSlots
        switch availability {
        case .free(let through) where through >= ClassroomListLogic.periodCount:
            return Text("之后都空闲")
        case .free(let through):
            guard slots.count > through else { return Text("空到第 \(through) 节") }
            return Text("空到 \(slots[through].format(true))")
        case .busy(let through) where through >= ClassroomListLogic.periodCount:
            return Text("今天不再空闲")
        case .busy(let through):
            guard slots.count >= through else { return Text("第 \(through + 1) 节起空闲") }
            return Text("\(slots[through - 1].format(false)) 后空闲")
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(ClassroomPeriodStatus.allCases, id: \.self) { status in
                HStack(spacing: 4) {
                    Circle()
                        .fill(status.color)
                        .frame(width: 6, height: 6)
                    Text(status.label)
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
    }

    // MARK: 日期、排序与空闲时段都在导航栏右上角的菜单里，教室列表上方不再有控件栏
    //（先后被否决：日期 + 「↑↓ 教室号」胶囊一行、节次胶囊一行——太拥挤，且文字胶囊在菜单
    // 展开/收起的玻璃变形里会缩小、偏到一边再弹回；只剩左边一个日期、右边空着——「好蠢」）

    private func filterMenu(clock: Clock) -> some View {
        let sort = ClassroomListLogic.effectiveSort(sortOrder, referencePeriod: clock.referencePeriod)
        let filter = effectiveFilter(clock)
        let isCustomized = !clock.isToday || sort != .roomNumber || filter != .all
        let isCustom = if case .custom = filter { true } else { false }
        let isTomorrow = BeijingTime.isSameDay(selectedDate, Date().addingTimeInterval(24 * 3600))
        return Menu {
            Section("日期") {
                Button {
                    selectedDate = Date()
                } label: {
                    checkLabel(Text("今天"), selected: clock.isToday)
                    Text(verbatim: dayText(Date()))
                }
                Button {
                    selectedDate = Date().addingTimeInterval(24 * 3600)
                } label: {
                    checkLabel(Text("明天"), selected: isTomorrow)
                    Text(verbatim: dayText(Date().addingTimeInterval(24 * 3600)))
                }
                Button {
                    showDateSheet = true
                } label: {
                    checkLabel(Text("其他日期…"), selected: !clock.isToday && !isTomorrow)
                    if !clock.isToday && !isTomorrow {
                        Text(verbatim: dayText(selectedDate))
                    }
                }
            }
            Section {
                Menu {
                    ForEach(ClassroomSortOrder.allCases, id: \.self) { order in
                        let unavailable = order == .freeLongest && clock.referencePeriod == nil
                        Button {
                            sortOrder = order
                        } label: {
                            checkLabel(sortTitle(order), selected: order == sort)
                            if unavailable {
                                Text("只在今天上课时段可用")
                            }
                        }
                        .disabled(unavailable)
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                    sortTitle(sort)
                }
            }
            // 只列出所选节次全部空闲的教室；「现在」只在今天上课时段出现
            Section("空闲时段") {
                filterButton(.all, title: Text("不限"), selected: filter == .all)
                if let now = clock.referencePeriod {
                    filterButton(.now, title: Text("现在"), detail: Text("第 \(now) 节"), selected: filter == .now)
                }
                Button {
                    showPeriodSheet = true
                } label: {
                    checkLabel(Text("自定义…"), selected: isCustom)
                    if let range = filter.periods(currentPeriod: nil), isCustom {
                        periodsText(range)
                    }
                }
            }
            if isCustomized {
                Section {
                    Button("恢复默认", systemImage: "arrow.counterclockwise") {
                        selectedDate = Date()
                        sortOrder = .roomNumber
                        periodFilter = .all
                    }
                }
            }
        } label: {
            Label("筛选", systemImage: isCustomized
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
    }

    /// 「10月26日 周一」（北京日历）
    private func dayText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime)
    }

    private func filterButton(
        _ value: ClassroomPeriodFilter,
        title: Text,
        detail: Text? = nil,
        selected: Bool
    ) -> some View {
        Button {
            periodFilter = value
        } label: {
            checkLabel(title, selected: selected)
            if let detail { detail }
        }
    }

    /// 菜单单选项：选中项前置勾号
    @ViewBuilder
    private func checkLabel(_ title: Text, selected: Bool) -> some View {
        if selected {
            Label { title } icon: { Image(systemName: "checkmark") }
        } else {
            title
        }
    }

    private func sortTitle(_ order: ClassroomSortOrder) -> Text {
        switch order {
        case .roomNumber: Text("教室号")
        case .freeLongest: Text("能空多久")
        case .mostFree: Text("空闲最多")
        case .mostSeats: Text("座位最多")
        }
    }

    private func periodsText(_ range: ClosedRange<Int>) -> Text {
        range.count == 1
            ? Text("第 \(range.lowerBound) 节")
            : Text("第 \(range.lowerBound)-\(range.upperBound) 节")
    }

    /// 分区标题：日期（非今天）· 教学周 · 空闲时段 · 排序（非默认时）· 教室数
    private func listSummary(teachingWeek: Int, roomCount: Int, clock: Clock) -> String {
        var parts: [String] = []
        // 日期不在页面上常驻：看别的日期时写在最前面
        if !clock.isToday {
            parts.append(dayText(selectedDate))
        }
        if teachingWeek > 0 {
            parts.append(String(localized: "第 \(teachingWeek) 教学周"))
        }
        switch effectiveFilter(clock) {
        case .all: break
        case .now: parts.append(String(localized: "现在空闲"))
        case .custom(let start, let end):
            let range = min(start, end)...max(start, end)
            if range.count == 1 {
                parts.append(String(localized: "第 \(range.lowerBound) 节空闲"))
            } else {
                parts.append(String(localized: "第 \(range.lowerBound)-\(range.upperBound) 节空闲"))
            }
        }
        switch ClassroomListLogic.effectiveSort(sortOrder, referencePeriod: clock.referencePeriod) {
        case .roomNumber: break
        case .freeLongest: parts.append(String(localized: "按能空多久"))
        case .mostFree: parts.append(String(localized: "按空闲最多"))
        case .mostSeats: parts.append(String(localized: "按座位最多"))
        }
        parts.append(String(localized: "\(roomCount) 间教室"))
        return parts.joined(separator: " · ")
    }

    // MARK: 加载

    private func query(forceRefresh: Bool = false) {
        store.query(campus: campus, building: building, date: selectedDate, forceRefresh: forceRefresh)
    }
}

private extension ClassroomAvailability {
    var isFree: Bool {
        if case .free = self { true } else { false }
    }
}

// MARK: - 12 节次占用条

/// 一行 12 格的占用状态条：空闲淡色、占用浓色，当前节次描边高亮
struct PeriodStatusStrip: View {
    let statusMap: [Int: ClassroomPeriodStatus]
    let currentPeriod: Int?

    private var freeCount: Int {
        (1...12).filter { (statusMap[$0] ?? .free) == .free }.count
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...12, id: \.self) { period in
                let status = statusMap[period] ?? .free
                Capsule()
                    .fill(status == .free ? status.color.opacity(0.25) : status.color.opacity(0.85))
                    .frame(height: 10)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if period == currentPeriod {
                            Capsule()
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .frame(height: 14)
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "12 节中 \(freeCount) 节空闲"))
    }
}

// MARK: - 选日期 sheet（右上角菜单「其他日期…」；点一天即生效并收起）

private struct ClassroomDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    let range: ClosedRange<Date>
    let onPick: (Date) -> Void

    init(date: Date, range: ClosedRange<Date>, onPick: @escaping (Date) -> Void) {
        _date = State(initialValue: date)
        self.range = range
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            DatePicker("查询日期", selection: $date, in: range, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .navigationTitle("查询日期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
                .onChange(of: date) {
                    onPick(date)
                    dismiss()
                }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 节次范围 sheet（双滚轮，起点不超过终点）

private struct ClassroomPeriodSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var start: Int
    @State private var end: Int
    private let onConfirm: (Int, Int) -> Void

    init(initialStart: Int, initialEnd: Int, onConfirm: @escaping (Int, Int) -> Void) {
        _start = State(initialValue: initialStart)
        _end = State(initialValue: initialEnd)
        self.onConfirm = onConfirm
    }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                Picker("起始节次", selection: $start) {
                    ForEach(1...12, id: \.self) { Text("第 \($0) 节").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
                Picker("结束节次", selection: $end) {
                    ForEach(1...12, id: \.self) { Text("第 \($0) 节").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
            }
            .navigationTitle("节次筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onConfirm(start, end)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onChange(of: start) {
                if start > end { end = start }
            }
            .onChange(of: end) {
                if end < start { start = end }
            }
        }
        .presentationDetents([.height(340)])
    }
}

// MARK: - 教室详情 sheet（对应 classroom_detail_page.dart）

/// 从教室列表以全高 sheet 弹出（下滑即关），原先是第四层 push。
/// 先看各节次状态与时间，属性放在后面
struct ClassroomDetailPage: View {
    let campus: ClassroomCampus
    let building: ClassroomBuilding
    let room: ClassroomInfo
    let timeSlots: [ClassroomTimeSlot]
    let queryDate: String
    let teachingWeek: Int

    @Environment(\.dismiss) private var dismiss

    private var statusMap: [Int: ClassroomPeriodStatus] {
        classroomPeriodStatusMap(timeSlots)
    }

    /// 校区时间表（展示各节次上下课时间）
    private var campusSlots: [TimeSlot]? {
        ScheduleConfig.timeSlotsForCampusName(campus.campusName)
    }

    private var isQueryToday: Bool {
        queryDate == ScheduleConfig.formatDate(Date())
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let currentPeriod = isQueryToday
                    ? ClassroomTimeMath.currentPeriod(
                        timeSlots: campusSlots ?? [],
                        minuteOfDay: ClassroomTimeMath.minuteOfDay(of: timeline.date)
                    )
                    : nil
                detailList(currentPeriod: currentPeriod)
            }
            .navigationTitle(room.classroomName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private func detailList(currentPeriod: Int?) -> some View {
        List {
            Section {
                statusCounts
            }
            Section("节次状态") {
                ForEach(1...12, id: \.self) { period in
                    ClassroomPeriodRow(
                        period: period,
                        status: statusMap[period] ?? .free,
                        timeSlots: campusSlots,
                        isCurrent: period == currentPeriod
                    )
                }
            }
            Section("属性") {
                attributeRows
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private var attributeRows: some View {
        LabeledContent("位置", value: String(localized: "\(building.teachingBuildingName) · \(campus.campusName)校区"))
        LabeledContent("座位数", value: "\(room.placeNum)")
        if room.sfkjy == "是" {
            LabeledContent("可借用") {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
            }
        }
        if !room.remark.isEmpty {
            LabeledContent("备注", value: room.remark)
        }
        if teachingWeek > 0 && isQueryToday {
            LabeledContent("教学周", value: String(localized: "第 \(teachingWeek) 周"))
        }
        if !queryDate.isEmpty {
            LabeledContent("查询日期", value: queryDate)
        }
    }

    /// 全天 12 节五状态计数：数字用状态色，等分一行
    private var statusCounts: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(ClassroomPeriodStatus.allCases, id: \.self) { status in
                let count = (1...12).filter { (statusMap[$0] ?? .free) == status }.count
                VStack(spacing: 4) {
                    Text(verbatim: "\(count)")
                        .font(.title3.bold())
                        .monospacedDigit()
                        .foregroundStyle(count > 0 ? status.color : Color.secondary)
                    Text(status.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 6)
    }

}

// MARK: - 节次行（教室详情、课程的教室占用页共用）

/// 节次 + 上下课时间两行在左，状态在右；当前节次加「现在」，课程自己的那几节加「本课」
struct ClassroomPeriodRow: View {
    let period: Int
    let status: ClassroomPeriodStatus
    /// 校区时间表；认不出校区时为 nil，只写节次
    let timeSlots: [TimeSlot]?
    var isCurrent = false
    var isThisClass = false

    private var timeText: String? {
        guard let timeSlots, timeSlots.count >= period else { return nil }
        return "\(timeSlots[period - 1].format(true)) – \(timeSlots[period - 1].format(false))"
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("第 \(period) 节")
                        .font(.body.monospacedDigit())
                    if isThisClass {
                        Text("本课")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if isCurrent {
                        Text("现在")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                if let timeText {
                    Text(verbatim: timeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Image(systemName: status.icon)
                Text(status.label)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(status.color)
        }
        .accessibilityElement(children: .combine)
    }
}

