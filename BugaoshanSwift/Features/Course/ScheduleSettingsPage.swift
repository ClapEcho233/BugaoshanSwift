import SwiftUI

/// 课表设置（对应 course_schedule_setting.dart + time_slot_setting_page.dart 的子集）：名称、开学日期 / 当前周、
/// 总周数、各节上下课时间。草稿式取消/保存（`DraftEditorChrome`）。
/// 不提供改上午/下午/晚上的节数：课程按绝对节号存储，改节数会让已有课程整体错位
struct ScheduleSettingsPage: View {
    @Environment(\.dismiss) private var dismiss

    let provider: CourseProvider

    private let original: ScheduleConfig
    @State private var draft: ScheduleConfig
    /// 该课表的课程：总周数不能少于它们排到的最后一周
    @State private var courses: [Course] = []
    @State private var saving = false
    @State private var saveError: String?

    /// 节次时间 DatePicker 的参照日（只取钟面时分）
    private let referenceDay = BeijingTime.startOfTodayUtc()

    init(provider: CourseProvider, schedule: ScheduleConfig) {
        self.provider = provider
        original = schedule
        _draft = State(initialValue: schedule)
    }

    var body: some View {
        Form {
            Section("名称") {
                TextField("课表名称", text: $draft.semesterName, prompt: Text("默认课表"))
            }

            Section {
                DatePicker("开学日期", selection: $draft.semesterStartDate, displayedComponents: .date)
                Picker("当前周", selection: todayWeekBinding) {
                    if todayWeek < 1 {
                        Text("未开学").tag(todayWeek)
                    }
                    ForEach(1...max(draft.totalWeeks, 1), id: \.self) { week in
                        Text("第 \(week) 周").tag(week)
                    }
                    if todayWeek > draft.totalWeeks {
                        Text("学期已结束").tag(todayWeek)
                    }
                }
                .pickerStyle(.menu)
                Stepper(value: $draft.totalWeeks, in: totalWeeksRange) {
                    LabeledContent("总周数") {
                        Text("\(draft.totalWeeks) 周")
                    }
                }
            } header: {
                Text("学期")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("第 1 周从开学日期所在的那一周算起。选择「当前周」会按整周平移开学日期。")
                    if courseLastWeek > 1, draft.totalWeeks == totalWeeksRange.lowerBound {
                        Text("已有课程排到第 \(courseLastWeek) 周，总周数不能再少。")
                    }
                }
            }

            Section {
                if hasCampusPresets {
                    Picker("作息", selection: presetBinding) {
                        Text("江安校区").tag(TimePreset.jiangAn)
                        Text("望江、华西校区").tag(TimePreset.wangJiangHuaXi)
                        Text("自定义").tag(TimePreset.custom)
                    }
                }
                ForEach(draft.timeSlots.indices, id: \.self) { index in
                    slotRow(index)
                }
            } header: {
                Text("节次时间")
            } footer: {
                if let slotProblem {
                    Label(slotProblem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else {
                    Text("改上课时间时，下课时间随之平移、保持每节时长。")
                }
            }

            if let saveError {
                Section {
                    Label(saveError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
        }
        // 开学日期、节次时间都是北京时间
        .environment(\.timeZone, BeijingTime.timeZone)
        .modifier(DraftEditorChrome(
            title: "课表设置",
            isDirty: draft != original,
            canSave: slotProblem == nil,
            saving: saving,
            save: { Task { await save() } }
        ))
        .task {
            courses = await provider.courses(ofSchedule: original.id)
        }
    }

    // MARK: - 学期

    /// 今天在草稿里属于第几周（不钳制：≤0 未开学，> 总周数已结束）
    private var todayWeek: Int { draft.teachingWeek(of: Date()) }

    /// 选「当前周」= 平移开学日期让今天落在那一周
    private var todayWeekBinding: Binding<Int> {
        Binding(
            get: { todayWeek },
            set: { week in
                guard week != todayWeek else { return }
                draft.semesterStartDate = draft.semesterStart(placing: Date(), inWeek: week)
            }
        )
    }

    private var courseLastWeek: Int { courses.map(\.endWeek).max() ?? 1 }

    /// 总周数下限 = 课程排到的最后一周（已经比它少的旧课表，以原值为下限）
    private var totalWeeksRange: ClosedRange<Int> {
        let lower = min(max(courseLastWeek, 1), original.totalWeeks)
        return lower...max(30, original.totalWeeks)
    }

    // MARK: - 节次时间

    private enum TimePreset: Hashable {
        case jiangAn
        case wangJiangHuaXi
        case custom
    }

    /// 校区预设只适用于 4-5-3 共 12 节的课表
    private var hasCampusPresets: Bool {
        draft.morningSections == 4 && draft.afternoonSections == 5 && draft.eveningSections == 3
    }

    private var presetBinding: Binding<TimePreset> {
        Binding(
            get: {
                if draft.timeSlots == ScheduleConfig.jiangAnTimeSlots { return .jiangAn }
                if draft.timeSlots == ScheduleConfig.wangJiangHuaXiTimeSlots { return .wangJiangHuaXi }
                return .custom
            },
            set: { preset in
                switch preset {
                case .jiangAn: draft.timeSlots = ScheduleConfig.jiangAnTimeSlots
                case .wangJiangHuaXi: draft.timeSlots = ScheduleConfig.wangJiangHuaXiTimeSlots
                // 「自定义」只是改过时间后的状态，选它不改动
                case .custom: break
                }
            }
        )
    }

    private func slotRow(_ index: Int) -> some View {
        HStack(spacing: 6) {
            Text("第\(index + 1)节")
            Spacer(minLength: 8)
            DatePicker("上课时间", selection: slotBinding(index, isStart: true), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Text(verbatim: "–")
                .foregroundStyle(.secondary)
            DatePicker("下课时间", selection: slotBinding(index, isStart: false), displayedComponents: .hourAndMinute)
                .labelsHidden()
        }
    }

    /// 节次时间 ↔ 参照日上的时刻；改上课时间时下课时间一起平移（不越过当天 23:59）
    private func slotBinding(_ index: Int, isStart: Bool) -> Binding<Date> {
        Binding(
            get: {
                let slot = draft.timeSlots[index]
                let minute = isStart ? slot.startMinuteOfDay : slot.endMinuteOfDay
                return BeijingTime.date(on: referenceDay, minuteOfDay: minute)
            },
            set: { date in
                let minute = BeijingTime.minuteOfDay(date)
                var slot = draft.timeSlots[index]
                if isStart {
                    let end = min(minute + (slot.endMinuteOfDay - slot.startMinuteOfDay), 24 * 60 - 1)
                    slot = TimeSlot(startHour: minute / 60, startMinute: minute % 60, endHour: end / 60, endMinute: end % 60)
                } else {
                    slot.endHour = minute / 60
                    slot.endMinute = minute % 60
                }
                draft.timeSlots[index] = slot
            }
        )
    }

    /// 第一处不合理的节次时间：下课不晚于上课，或与上一节重叠
    private var slotProblem: String? {
        for (index, slot) in draft.timeSlots.enumerated() {
            let section = index + 1
            if slot.endMinuteOfDay <= slot.startMinuteOfDay {
                return String(localized: "第\(section)节的下课时间要晚于上课时间")
            }
            if index > 0, slot.startMinuteOfDay < draft.timeSlots[index - 1].endMinuteOfDay {
                return String(localized: "第\(section)节与上一节的时间重叠")
            }
        }
        return nil
    }

    // MARK: - 保存

    private func save() async {
        saving = true
        defer { saving = false }
        var config = draft
        config.semesterName = config.semesterName.trimmingCharacters(in: .whitespacesAndNewlines)
        await provider.saveConfig(config)
        if let error = provider.loadError {
            Haptics.failure()
            saveError = error
        } else {
            Haptics.success()
            dismiss()
        }
    }
}
