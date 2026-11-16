import SwiftUI

// MARK: - 课程的教室占用（课程详情「查看教室占用」推入）

/// 下次上课那天这间教室各节次的占用：顶部「课前 / 课后」一眼看出这节课前后教室空不空，
/// 下面是 12 节状态（本课那几节铺课程色）。数据与教室查询同一接口（先拉索引找到楼，再查这栋楼那天）。
/// 推在课程详情 sheet 自己的导航栈里，返回回到这门课；不跳去 校园 → 教室查询：那样要先关 sheet、
/// 切走课表、再推两层，看完回不到这门课
struct CourseClassroomPage: View {
    let course: Course
    /// 要看的那一次上课（课程详情的「下次上课」，正在上时就是这一次）
    let occurrence: CourseOccurrence
    /// 课表的节次时间：教室所在校区认不出时用它
    let scheduleTimeSlots: [TimeSlot]

    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var store = ClassroomStore()
    @State private var needsLogin = false

    private var queryDate: Date { occurrence.interval.start }

    private var sections: ClosedRange<Int> {
        course.startSection...max(course.endSection, course.startSection)
    }

    private var target: ClassroomLookupTarget? {
        ClassroomCourseLookup.target(
            location: course.location,
            campusName: course.campus,
            campuses: store.campuses,
            buildings: store.buildings
        )
    }

    private var showsLoginGate: Bool {
        needsLogin || store.indexNeedsLogin || store.queryNeedsLogin
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            page(now: timeline.date)
        }
        .navigationTitle(Text(verbatim: course.location))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onScuSignIn {
            if showsLoginGate { await load(forceRefresh: true) }
        }
    }

    // MARK: 页面（单一稳定 List：登录门/加载/失败/没找到走覆盖层）

    private func page(now: Date) -> some View {
        List {
            if !showsLoginGate, let target, let result = store.queryResult,
               let room = ClassroomCourseLookup.room(for: target, location: course.location, in: result) {
                content(target: target, room: room, statusMap: result.periodStatusMap(room.classroomNumber), now: now)
            }
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay }
        .listRefreshable {
            if let target {
                await store.refresh(campus: target.campus, building: target.building, date: queryDate)
            } else {
                await load(forceRefresh: true)
            }
        }
    }

    @ViewBuilder
    private func content(
        target: ClassroomLookupTarget,
        room: ClassroomInfo,
        statusMap: [Int: ClassroomPeriodStatus],
        now: Date
    ) -> some View {
        let slots = ScheduleConfig.timeSlotsForCampusName(target.campus.campusName) ?? scheduleTimeSlots
        let currentPeriod = BeijingTime.isSameDay(queryDate, now)
            ? ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: ClassroomTimeMath.minuteOfDay(of: now))
            : nil
        let tint = course.colorValue.argbColor
        Section {
            neighborSummary(statusMap: statusMap, slots: slots)
        } header: {
            Text(verbatim: summaryHeader(now: now))
                .textCase(nil)
        }
        Section {
            ForEach(1...ClassroomListLogic.periodCount, id: \.self) { period in
                let isThisClass = sections.contains(period)
                ClassroomPeriodRow(
                    period: period,
                    status: statusMap[period] ?? .free,
                    timeSlots: slots,
                    isCurrent: period == currentPeriod,
                    isThisClass: isThisClass
                )
                // 本课那几节铺课程色浅底（同课程卡）
                .listRowBackground(
                    Color(.secondarySystemGroupedBackground)
                        .overlay(tint.opacity(isThisClass ? 0.18 : 0))
                )
            }
        } header: {
            Text("节次状态")
        } footer: {
            Text(verbatim: roomFooter(target: target, room: room))
        }
    }

    // MARK: 课前 / 课后

    /// 两栏：课前、课后各自紧挨着的那一段是空闲还是被占用、到什么时候（同教室列表行尾的说法）
    private func neighborSummary(statusMap: [Int: ClassroomPeriodStatus], slots: [TimeSlot]) -> some View {
        let neighbors = ClassroomCourseLookup.neighbors(of: sections, statusMap: statusMap)
        return HStack(alignment: .top, spacing: 12) {
            neighborCell(title: Text("课前"), neighbor: neighbors.before, detail: beforeText(neighbors.before, slots: slots))
            neighborCell(title: Text("课后"), neighbor: neighbors.after, detail: afterText(neighbors.after, slots: slots))
        }
        .padding(.vertical, 6)
    }

    private func neighborCell(title: Text, neighbor: ClassroomNeighbor, detail: Text) -> some View {
        VStack(spacing: 4) {
            title
                .font(.caption)
                .foregroundStyle(.secondary)
            switch neighbor {
            case .none:
                Text(verbatim: "—")
                    .font(.title3.bold())
                    .foregroundStyle(.secondary)
            case .free:
                Text(ClassroomPeriodStatus.free.label)
                    .font(.title3.bold())
                    .foregroundStyle(ClassroomPeriodStatus.free.color)
            case .busy(let status, _, _):
                Text(status.label)
                    .font(.title3.bold())
                    .foregroundStyle(status.color)
            }
            detail
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// 课前：空闲从什么时候起（上一段占用的下课时刻）；被占用到什么时候（紧挨着的那节下课时刻）
    private func beforeText(_ neighbor: ClassroomNeighbor, slots: [TimeSlot]) -> Text {
        switch neighbor {
        case .none:
            return Text("没有更早的节次")
        case .free(let from, _) where from <= 1:
            return Text("之前都空闲")
        case .free(let from, _):
            guard slots.count >= from - 1 else { return Text("第 \(from) 节起空闲") }
            return Text("\(slots[from - 2].format(false)) 起空闲")
        case .busy(_, _, let through):
            guard slots.count >= through else { return Text("到第 \(through) 节") }
            return Text("到 \(slots[through - 1].format(false))")
        }
    }

    /// 课后：空闲空到什么时候（下一次占用的上课时刻）；被占用到什么时候后空闲
    private func afterText(_ neighbor: ClassroomNeighbor, slots: [TimeSlot]) -> Text {
        switch neighbor {
        case .none:
            return Text("没有更晚的节次")
        case .free(_, let through) where through >= ClassroomListLogic.periodCount:
            return Text("之后都空闲")
        case .free(_, let through):
            guard slots.count > through else { return Text("空到第 \(through) 节") }
            return Text("空到 \(slots[through].format(true))")
        case .busy(_, _, let through) where through >= ClassroomListLogic.periodCount:
            return Text("之后都被占用")
        case .busy(_, _, let through):
            guard slots.count >= through else { return Text("第 \(through + 1) 节起空闲") }
            return Text("\(slots[through - 1].format(false)) 后空闲")
        }
    }

    // MARK: 文案

    /// 「明天 · 第 12 周 · 第 3-4 节」：今天/明天，其余写日期与星期（北京日历）
    private func summaryHeader(now: Date) -> String {
        let day: String
        switch queryDate.days(since: now) {
        case 0: day = String(localized: "今天")
        case 1: day = String(localized: "明天")
        default:
            day = queryDate.formatted(Date.FormatStyle().month().day().weekday(.abbreviated).beijingTime)
        }
        let week = String(localized: "第 \(occurrence.week) 周")
        let periods = sections.count == 1
            ? String(localized: "第 \(sections.lowerBound) 节")
            : String(localized: "第 \(sections.lowerBound)-\(sections.upperBound) 节")
        return [day, week, periods].joined(separator: " · ")
    }

    /// 「一教A座 · 江安校区 · 83 座」
    private func roomFooter(target: ClassroomLookupTarget, room: ClassroomInfo) -> String {
        let place = String(localized: "\(target.building.teachingBuildingName) · \(target.campus.campusName)校区")
        let seats = String(localized: "\(room.placeNum) 座")
        return "\(place) · \(seats)"
    }

    // MARK: 状态覆盖层

    /// 未登录 / 首次加载 / 失败 / 教室查询里没有这间教室：此时列表无行、不画分组底色，覆盖层自带底色
    @ViewBuilder
    private var stateOverlay: some View {
        if showsLoginGate {
            ScuLoginRequiredView("请先登录统一身份认证后查询教室")
        } else if store.campuses.isEmpty {
            if let error = store.indexError {
                failure(error) { Task { await load(forceRefresh: true) } }
            } else {
                // 首帧（.task 还没开始）也是加载态
                ProgressView("查询教室占用…")
                    .stateOverlayBackground()
            }
        } else if let target {
            if let result = store.queryResult {
                if ClassroomCourseLookup.room(for: target, location: course.location, in: result) == nil {
                    notFound
                }
            } else if let error = store.queryError {
                failure(error) { query(forceRefresh: true) }
            } else {
                ProgressView("查询教室占用…")
                    .stateOverlayBackground()
            }
        } else {
            notFound
        }
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label("查询失败", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: message)
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .stateOverlayBackground()
    }

    private var notFound: some View {
        ContentUnavailableView {
            Label("没找到这间教室", systemImage: "door.left.hand.open")
        } description: {
            Text("教室查询里没有「\(course.location)」")
        }
        .stateOverlayBackground()
    }

    // MARK: 加载

    private func load(forceRefresh: Bool = false) async {
        guard await environment.scuSessionReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        store.attach(auth: environment.zhjwAuth) { [environment] in
            await environment.isSignedOut(after: $0)
        }
        // 索引已加载时内部跳过；上次失败了（或登录态刚恢复）才强制重拉
        await store.ensureIndexLoaded(forceRefresh: forceRefresh && store.campuses.isEmpty)
        query(forceRefresh: forceRefresh)
    }

    private func query(forceRefresh: Bool = false) {
        guard let target else { return }
        store.query(campus: target.campus, building: target.building, date: queryDate, forceRefresh: forceRefresh)
    }
}
