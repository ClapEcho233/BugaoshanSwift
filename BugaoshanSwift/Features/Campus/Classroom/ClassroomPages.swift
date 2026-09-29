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

// MARK: - 教室查询入口（校区 → 教学楼 → 教室列表 → 教室详情，原生导航栈逐级 push）

/// 校区选择页（对应 classroom_page.dart 的 campus 视图）
struct ClassroomPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus
    @StateObject private var store = ClassroomStore()
    @State private var needsLogin = false

    var body: some View {
        Group {
            if needsLogin || store.indexNeedsLogin {
                ContentUnavailableView {
                    Label("未登录", systemImage: "person.badge.key")
                } description: {
                    Text("请先登录统一身份认证后查询教室")
                }
            } else if store.indexLoading && store.campuses.isEmpty {
                ProgressView("加载校区列表…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = store.indexError, store.campuses.isEmpty {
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
            } else {
                campusList
            }
        }
        .navigationTitle("教室查询")
        .navigationBarTitleDisplayMode(.inline)
        .task { await initialLoad() }
        .onChange(of: authBus.scuState) {
            Task { await initialLoad() }
        }
    }

    private var campusList: some View {
        List {
            Section("选择校区") {
                ForEach(store.campuses) { campus in
                    NavigationLink {
                        ClassroomBuildingsPage(campus: campus, store: store)
                    } label: {
                        Label("\(campus.campusName)校区", systemImage: "building.2")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listRefreshable {
            await store.ensureIndexLoaded(forceRefresh: true)
        }
    }

    private func initialLoad() async {
        var ready = authBus.scuState == .ready
        if !ready {
            ready = await environment.scuAuth.isReady
        }
        guard ready else {
            needsLogin = true
            return
        }
        needsLogin = false
        store.attach(auth: environment.zhjwAuth)
        // 已加载时内部自动跳过；登录态变化后首次加载在此触发
        await store.ensureIndexLoaded()
    }
}

// MARK: - 教学楼列表页（对应 building 视图）

struct ClassroomBuildingsPage: View {
    let campus: ClassroomCampus
    @ObservedObject var store: ClassroomStore

    private var buildings: [ClassroomBuilding] {
        store.buildings.filter { $0.campusNumber == campus.campusNumber }
    }

    var body: some View {
        Group {
            if buildings.isEmpty {
                ContentUnavailableView("暂无教学楼", systemImage: "building.2")
            } else {
                List {
                    Section("选择教学楼") {
                        ForEach(buildings) { building in
                            NavigationLink {
                                ClassroomRoomsPage(campus: campus, building: building, store: store)
                            } label: {
                                Label(building.teachingBuildingName, systemImage: "door.left.hand.open")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("\(campus.campusName)校区")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 教室列表页（对应 room 视图：日期行 + 导航栏节次筛选菜单 + 占用条）

struct ClassroomRoomsPage: View {
    let campus: ClassroomCampus
    let building: ClassroomBuilding
    @ObservedObject var store: ClassroomStore

    @State private var selectedDate = Date()
    @State private var filterPeriodStart: Int?
    @State private var filterPeriodEnd: Int?
    @State private var showPeriodSheet = false

    private var isToday: Bool { Calendar.current.isDateInToday(selectedDate) }
    private var hasFilter: Bool { filterPeriodStart != nil && filterPeriodEnd != nil }

    /// 各校区上课时间表不同，优先用当前查询校区的时间表
    private var campusTimeSlots: [TimeSlot] {
        ScheduleConfig.timeSlotsForCampusName(campus.campusName) ?? []
    }

    /// 可选日期范围：过去 7 天 ~ 未来 30 天（与 Dart 版一致）
    private var dateRange: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -7, to: today)!
        let end = Calendar.current.date(byAdding: .day, value: 30, to: today)!
        return start...end
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let currentPeriod = ClassroomTimeMath.currentPeriod(
                timeSlots: campusTimeSlots,
                minuteOfDay: ClassroomTimeMath.minuteOfDay(of: timeline.date)
            )
            roomList(currentPeriod: currentPeriod)
                .sheet(isPresented: $showPeriodSheet) {
                    ClassroomPeriodSheet(
                        initialStart: filterPeriodStart ?? 1,
                        initialEnd: filterPeriodEnd ?? 12
                    ) { start, end in
                        filterPeriodStart = start
                        filterPeriodEnd = end
                    }
                }
        }
        .navigationTitle(building.teachingBuildingName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            store.query(campus: campus, building: building, date: selectedDate)
        }
        .onChange(of: selectedDate) {
            store.query(campus: campus, building: building, date: selectedDate)
        }
    }

    // MARK: 教室列表

    /// 单一稳定 List：未登录/首次加载/失败走覆盖层（切换整个视图会连刷新状态一起换掉）
    private func roomList(currentPeriod: Int?) -> some View {
        let result = store.queryNeedsLogin ? nil : store.queryResult
        let rooms = result.map { visibleRooms(in: $0) } ?? []
        return List {
            if let result {
                // 有旧数据时刷新失败：保留列表，仅提示错误
                if let error = store.queryError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if rooms.isEmpty {
                    ContentUnavailableView(
                        hasFilter ? "当前没有空闲教室" : "暂无教室数据",
                        systemImage: "door.left.hand.open"
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(rooms) { room in
                            NavigationLink {
                                ClassroomDetailPage(
                                    campus: campus,
                                    building: building,
                                    room: room,
                                    timeSlots: result.slotsFor(room.classroomNumber),
                                    queryDate: result.date,
                                    teachingWeek: result.jxzc
                                )
                            } label: {
                                roomRow(room, result: result, currentPeriod: currentPeriod)
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 6) {
                            if isToday && result.jxzc > 0 {
                                Text("第 \(result.jxzc) 教学周 · \(rooms.count) 间教室")
                            } else {
                                Text("\(rooms.count) 间教室")
                            }
                            legend
                        }
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listRefreshable {
            await store.refresh(campus: campus, building: building, date: selectedDate)
        }
        .overlay { stateOverlay }
        // 日期与节次筛选属于顶栏（原生 safeAreaBar）；下拉刷新用 listRefreshable 才不会压在它上面
        .pinnedTopBar {
            filterBar(currentPeriod: currentPeriod)
        }
    }

    /// 未登录 / 首次加载 / 失败（无旧数据时）：此时列表无行、不画分组底色，覆盖层自带底色
    @ViewBuilder
    private var stateOverlay: some View {
        if store.queryNeedsLogin {
            ContentUnavailableView {
                Label("未登录", systemImage: "person.badge.key")
            } description: {
                Text("登录已过期，请重新登录后查询")
            }
            .stateOverlayBackground()
        } else if store.queryResult == nil {
            if let error = store.queryError {
                ContentUnavailableView {
                    Label("查询失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") {
                        store.query(campus: campus, building: building, date: selectedDate, forceRefresh: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .stateOverlayBackground()
            } else if store.queryLoading {
                ProgressView("查询教室占用…")
                    .stateOverlayBackground()
            }
        }
    }

    private func roomRow(
        _ room: ClassroomInfo,
        result: ClassroomQueryResult,
        currentPeriod: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(room.classroomName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(room.placeNum) 座")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            PeriodStatusStrip(
                statusMap: result.periodStatusMap(room.classroomNumber),
                currentPeriod: isToday ? currentPeriod : nil
            )
        }
        .padding(.vertical, 4)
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

    // MARK: 筛选栏（日期 + 节次；节次筛选仅对当天生效）

    private func filterBar(currentPeriod: Int?) -> some View {
        HStack(spacing: 8) {
            DatePicker("查询日期", selection: $selectedDate, in: dateRange, displayedComponents: .date)
                .labelsHidden()
            Spacer(minLength: 0)
            periodMenu(currentPeriod: currentPeriod)
        }
    }

    private func periodMenu(currentPeriod: Int?) -> some View {
        let isCurrentFilter = currentPeriod != nil
            && filterPeriodStart == currentPeriod && filterPeriodEnd == currentPeriod
        let active = isToday && hasFilter
        return Menu {
            if isToday {
                Button {
                    clearFilter()
                } label: {
                    checkLabel("节次不限", selected: !hasFilter)
                }
                if let currentPeriod {
                    Button {
                        filterPeriodStart = currentPeriod
                        filterPeriodEnd = currentPeriod
                    } label: {
                        checkLabel("当前空闲（第 \(currentPeriod) 节）", selected: isCurrentFilter)
                    }
                }
                Button {
                    showPeriodSheet = true
                } label: {
                    checkLabel("自定义节次…", selected: hasFilter && !isCurrentFilter)
                    if hasFilter && !isCurrentFilter {
                        Text(verbatim: periodFilterLabel)
                    }
                }
            } else {
                Text("空闲筛选仅对当天生效")
            }
        } label: {
            Label {
                Text(verbatim: active ? periodFilterLabel : String(localized: "节次不限"))
            } icon: {
                Image(systemName: "line.3.horizontal.decrease")
            }
            .labelStyle(.titleAndIcon)
            // 未激活时只把文字压成 primary、不染底色：tint(.primary) 会把 bordered 底色
            // 变成 primary 低透明度填充，比旁边 DatePicker 的灰底深一档
            .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(active ? Color.accentColor : nil)
    }

    /// 菜单单选项：选中项前置勾号
    @ViewBuilder
    private func checkLabel(_ title: LocalizedStringKey, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func clearFilter() {
        filterPeriodStart = nil
        filterPeriodEnd = nil
    }

    /// 组合文案逐段 String(localized:)，避免拼接中文硬编码进 Text(String)
    private var periodFilterLabel: String {
        switch (filterPeriodStart, filterPeriodEnd) {
        case (nil, _), (_, nil):
            return String(localized: "节次不限")
        case (let start?, let end?) where start == end:
            return String(localized: "第 \(start) 节")
        case (let start?, let end?):
            return String(localized: "第 \(start)-\(end) 节")
        default:
            return String(localized: "节次不限")
        }
    }

    /// 筛选仅对当天生效（对应 Dart _visibleRooms 语义）
    private func visibleRooms(in result: ClassroomQueryResult) -> [ClassroomInfo] {
        guard isToday, let start = filterPeriodStart, let end = filterPeriodEnd else {
            return result.classrooms
        }
        return result.rooms(freeBetween: start, end)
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

// MARK: - 教室详情页（对应 classroom_detail_page.dart）

struct ClassroomDetailPage: View {
    let campus: ClassroomCampus
    let building: ClassroomBuilding
    let room: ClassroomInfo
    let timeSlots: [ClassroomTimeSlot]
    let queryDate: String
    let teachingWeek: Int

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
    }

    private func detailList(currentPeriod: Int?) -> some View {
        List {
            Section {
                statusCounts
            }
            Section("属性") {
                attributeRows
            }
            Section("节次状态") {
                ForEach(1...12, id: \.self) { period in
                    periodRow(period, currentPeriod: currentPeriod)
                }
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

    /// 节次行：节次 + 上下课时间两行在左，状态在右；当前节次加「现在」
    private func periodRow(_ period: Int, currentPeriod: Int?) -> some View {
        let status = statusMap[period] ?? .free
        let timeText: String? = campusSlots.flatMap {
            $0.count >= period
                ? "\($0[period - 1].format(true)) – \($0[period - 1].format(false))"
                : nil
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("第 \(period) 节")
                        .font(.body.monospacedDigit())
                    if period == currentPeriod {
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

