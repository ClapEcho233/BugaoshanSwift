import SwiftUI

/// 课程详情弹层（对应 course_detail_sheet.dart）：原生导航栏（关闭 / 更多：创建副本、删除 / 编辑）+ 信息列表。
/// 课程名常很长，不放导航栏（会被截断），作为列表页眉完整换行显示，课序号单列一行。
/// 信息行：周次（共几次、还剩几次）、星期与节次时间、下次上课、教师、地点（点按看教室课前课后的占用）；
/// 同一天节次重叠的其他课程（不同周段、非本周课程在网格里叠在一处，点不到下面那张）列在末尾，点按就地切换
struct CourseDetailSheet: View {
    let config: ScheduleConfig
    /// 当前课表的全部课程：从中找出同一时段的其他课程
    let courses: [Course]
    /// 打开时课表页正在看的教学周
    let week: Int
    let onEdit: (Course) -> Void
    let onCopy: (Course) -> Void
    let onDelete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var course: Course
    @State private var confirmDelete = false
    /// sheet 自己的导航栈：「查看教室占用」推在这里，返回回到这门课
    @State private var path: [CourseOccurrence] = []
    @State private var detent: PresentationDetent = .medium
    /// 推入教室占用前的高度：返回时恢复（推入时升到全高）
    @State private var detentBeforePush: PresentationDetent?

    init(
        course: Course,
        config: ScheduleConfig,
        courses: [Course],
        week: Int,
        onEdit: @escaping (Course) -> Void,
        onCopy: @escaping (Course) -> Void,
        onDelete: @escaping (String) -> Void
    ) {
        _course = State(initialValue: course)
        self.config = config
        self.courses = courses
        self.week = week
        self.onEdit = onEdit
        self.onCopy = onCopy
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    let attendance = course.attendance(in: config)
                    infoRow(icon: "calendar", tint: .teal, title: course.weekDescription,
                            detail: attendanceText(attendance))
                    infoRow(icon: "clock", tint: .orange, title: course.slotDescription(in: config),
                            detail: course.timeRangeDescription(in: config))
                    if let next = attendance.next {
                        nextRow(next)
                    }
                    if !course.displayTeacherList.isEmpty {
                        infoRow(icon: "person", tint: .blue, title: course.displayTeacherList)
                    }
                    if !course.location.isEmpty {
                        // 地点行整行可点：推入下次上课那天这间教室的占用，看课前课后空不空。
                        // 不另起一行：半高 sheet 正好露到地点这一行，再加一行就被挡在下面了。
                        // 本学期已上完、场馆类地点（楼名与教室名相同）不给入口
                        if let next = attendance.next, ClassroomCourseLookup.isLookupCandidate(course.location) {
                            NavigationLink(value: next) {
                                infoRow(icon: "mappin.and.ellipse", tint: .red, title: course.location,
                                        detail: String(localized: "查看课前课后教室是否空闲"))
                            }
                        } else {
                            infoRow(icon: "mappin.and.ellipse", tint: .red, title: course.location)
                        }
                    }
                } header: {
                    header
                }
                .headerProminence(.increased)

                if !sameSlotCourses.isEmpty {
                    Section("同一时间的其他课程") {
                        ForEach(sameSlotCourses) { other in
                            Button {
                                withAnimation(.snappy) { course = other }
                            } label: {
                                sameSlotRow(other)
                            }
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: CourseOccurrence.self) { occurrence in
                CourseClassroomPage(course: course, occurrence: occurrence, scheduleTimeSlots: config.timeSlots)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button {
                            onCopy(course)
                        } label: {
                            Label("创建副本", systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                    .confirmationDialog("删除这门课？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            onDelete(course.id)
                        }
                    } message: {
                        Text(verbatim: deleteScopeText)
                    }
                    Button {
                        onEdit(course)
                    } label: {
                        Label("编辑", systemImage: "square.and.pencil")
                    }
                }
            }
        }
        // 推入教室占用时升到全高：12 节状态在半高里要再上拉才看得全（同教室详情直接全高弹出）；
        // 返回时回到推入前的高度
        .presentationDetents([.medium, .large], selection: $detent)
        .onChange(of: path.isEmpty) { _, isEmpty in
            if !isEmpty {
                detentBeforePush = detent
                detent = .large
            } else if let previous = detentBeforePush {
                detentBeforePush = nil
                detent = previous
            }
        }
    }

    // MARK: - 页眉

    /// 课程色竖条 + 课名（去掉课序号）+ 课序号
    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(course.colorValue.argbColor)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: course.homeDisplayName)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                if let sequence = course.sequenceNumber {
                    Text("课序号 \(sequence)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        // 色条取文字的高度
        .fixedSize(horizontal: false, vertical: true)
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(.horizontal, 0)
    }

    // MARK: - 信息行文案

    private func attendanceText(_ attendance: CourseAttendance) -> String? {
        guard attendance.total > 0 else { return nil }
        if attendance.remaining == 0 {
            return String(localized: "共 \(attendance.total) 次 · 已全部上完")
        }
        if attendance.remaining == attendance.total {
            return String(localized: "共 \(attendance.total) 次")
        }
        return String(localized: "共 \(attendance.total) 次 · 还剩 \(attendance.remaining) 次")
    }

    /// 下次上课：正在上 →「正在上课 · 还剩 N 分钟」；否则日期（今天/明天/几月几日）+ 时刻，第几周、几天后
    private func nextRow(_ next: CourseOccurrence) -> some View {
        let now = Date()
        let title: String
        let detail: String
        if next.interval.start <= now {
            let minutes = max(Int((next.interval.end.timeIntervalSince(now) / 60).rounded(.up)), 1)
            title = String(localized: "正在上课")
            detail = String(localized: "还剩 \(minutes) 分钟下课")
        } else {
            let days = next.interval.start.days(since: now)
            // 与节次列、上面的时间行一致，用节次表的 24 小时制时刻
            let time = config.timeSlots[course.startSection - 1].format(true)
            let date: String
            switch days {
            case 0: date = String(localized: "今天")
            case 1: date = String(localized: "明天")
            default:
                date = next.interval.start.formatted(
                    Date.FormatStyle().month().day().weekday(.abbreviated).beijingTime)
            }
            title = String(localized: "下次上课：\(date) \(time)")
            let weekLabel = String(localized: "第 \(next.week) 周")
            detail = days > 1 ? String(localized: "\(weekLabel) · \(days) 天后") : weekLabel
        }
        return infoRow(icon: "arrow.forward.circle", tint: .indigo, title: title, detail: detail)
    }

    /// 删除确认里的范围说明：同名课程还有别的时段时，说明只删这一条
    private var deleteScopeText: String {
        let others = courses.filter { $0.name == course.name && $0.id != course.id }.count
        guard others > 0 else { return String(localized: "删除后无法恢复。") }
        let slot = course.slotDescription(in: config)
        return String(localized: "只删除\(slot)这一时段，这门课的其他 \(others) 个时段不受影响。")
    }

    private func infoRow(icon: String, tint: Color, title: String, detail: String? = nil) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                if let detail {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(tint)
        }
    }

    // MARK: - 同一时间的其他课程

    /// 同一天节次重叠的其他课程：所看那周有课的在前，其余按开始周
    private var sameSlotCourses: [Course] {
        courses
            .filter { $0.id != course.id && $0.sharesSlot(with: course) }
            .sorted {
                let lhsActive = $0.isActive(inWeek: week)
                let rhsActive = $1.isActive(inWeek: week)
                if lhsActive != rhsActive { return lhsActive }
                return ($0.startWeek, $0.startSection) < ($1.startWeek, $1.startSection)
            }
    }

    private func sameSlotRow(_ other: Course) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(other.colorValue.argbColor)
                .frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: other.homeDisplayName)
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                Text(verbatim: other.weekDescription)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 8)
            if other.isActive(inWeek: week) {
                Text("第 \(week) 周有课")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
    }
}
