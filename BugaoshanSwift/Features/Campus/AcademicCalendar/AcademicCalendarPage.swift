import SwiftUI

/// 事件类型 → 颜色（月历圆点与图例共用；五类五色相，区分明显）
extension AcademicCalendarEvent {
    var tint: Color {
        switch tag {
        case "holiday": return .red       // 假期
        case "exam": return .orange       // 考试
        case "start": return .green       // 开学/行课
        case "course": return .purple     // 实践/课程周
        default: return .indigo           // 其它活动
        }
    }
}

/// 校历页（对应 academic_calendar_page.dart）：紧凑月历（今天高亮、事件日圆点）
/// + 学期信息 + 本学期特殊事件；学期经导航标题菜单切换
struct AcademicCalendarPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var calendar: AcademicCalendarData?
    @State private var selectedSemesterIndex: Int = 0
    @State private var displayedMonth: Date = Date()
    @State private var showExportSheet = false
    @State private var isLoading = true
    @State private var loadError: String?

    private var currentSemester: AcademicCalendarSemester? {
        guard let calendar, selectedSemesterIndex < calendar.semesters.count else { return nil }
        return calendar.semesters[selectedSemesterIndex]
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("加载校历…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                ContentUnavailableView {
                    Label("校历加载失败", systemImage: "calendar.badge.exclamationmark")
                } description: {
                    Text(loadError)
                }
            } else if let semester = currentSemester {
                calendarList(semester)
            }
        }
        .navigationTitle("校历")
        .navigationSubtitle(currentSemester?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SemesterSwitcherMenu(semesters: calendar?.semesters ?? [], selection: $selectedSemesterIndex))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let semester = currentSemester, !semester.events.isEmpty {
                    Button {
                        showExportSheet = true
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .sheet(isPresented: $showExportSheet) {
            if let semester = currentSemester {
                CalendarExportSheet(
                    title: "校历导出",
                    icsContent: IcsBuilder.academicCalendarIcs(semester: semester),
                    icsFileName: IcsBuilder.calendarFileName(semesterName: semester.name),
                    events: CalendarEventBuilder.academicEvents(semester: semester)
                )
            }
        }
        .task {
            let service = AcademicCalendarService()
            calendar = await service.loadCalendar()
            // 默认选当前学期（否则最后一个）；定位到今天所在月份（否则学期首月）
            if let index = calendar?.semesters.firstIndex(where: { $0.isDateInSemester(Date()) }) {
                selectedSemesterIndex = index
                displayedMonth = Date()
            } else if let last = calendar?.semesters.indices.last {
                selectedSemesterIndex = last
                displayedMonth = calendar!.semesters[last].startDate
            }
            isLoading = false
        }
        .onChange(of: selectedSemesterIndex) {
            if let semester = currentSemester {
                displayedMonth = semester.isDateInSemester(Date()) ? Date() : semester.startDate
            }
        }
    }

    private func calendarList(_ semester: AcademicCalendarSemester) -> some View {
        List {
            Section {
                VStack(spacing: 8) {
                    monthHeader
                    weekdayHeader
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                        ForEach(monthGrid, id: \.self) { day in
                            dayCell(day, semester: semester)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("学期信息") {
                LabeledContent("起止日期", value: "\(ScheduleConfig.formatDate(semester.startDate)) — \(ScheduleConfig.formatDate(semester.endDate))")
                LabeledContent("总周数", value: String(localized: "共 \(semester.totalWeeks) 周"))
                if let week = semester.getCurrentWeek(on: Date()) {
                    LabeledContent("当前", value: String(localized: "第 \(week) 周"))
                }
            }

            // 图例：本学期全部特殊事件（不只当前月）
            if !semester.events.isEmpty {
                Section("本学期特殊事件") {
                    ForEach(semester.events, id: \.label) { event in
                        LabeledContent {
                            Text(verbatim: eventDateText(event))
                                .monospacedDigit()
                        } label: {
                            Label {
                                Text(verbatim: event.label)
                            } icon: {
                                Image(systemName: "circle.fill")
                                    .imageScale(.small)
                                    .foregroundStyle(event.tint)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: 月历

    /// 当月日期网格（周一为首列，前后月补位到整周；行数按月份所需 4–6 行）
    private var monthGrid: [Date] {
        let cal = BeijingTime.calendar
        guard let interval = cal.dateInterval(of: .month, for: displayedMonth),
              let dayCount = cal.range(of: .day, in: .month, for: displayedMonth)?.count else { return [] }
        let first = interval.start
        let leading = first.dartWeekday - 1
        let cellCount = Int((Double(leading + dayCount) / 7).rounded(.up)) * 7
        guard let gridStart = cal.date(byAdding: .day, value: -leading, to: first) else { return [] }
        return (0..<cellCount).compactMap { cal.date(byAdding: .day, value: $0, to: gridStart) }
    }

    private var monthHeader: some View {
        HStack {
            Text(monthTitle)
                .font(.headline)
            Spacer()
            Button {
                displayedMonth = BeijingTime.calendar.date(byAdding: .month, value: -1, to: displayedMonth)!
            } label: {
                Label("上个月", systemImage: "chevron.left")
            }
            Button {
                displayedMonth = BeijingTime.calendar.date(byAdding: .month, value: 1, to: displayedMonth)!
            } label: {
                Label("下个月", systemImage: "chevron.right")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    /// 月份标题随 App 语言本地化（en: Sep 2026；zh: 2026年9月），时区固定北京时间。
    /// 不用 BeijingTime.format（其 DateFormatter 无 locale，按 pattern 缓存）。
    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.timeZone = BeijingTime.timeZone
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMM")
        return formatter.string(from: displayedMonth)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { day in
                Text(LocalizedStringKey(day))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// 日期格：今天实心圆高亮，非本月淡色，有特殊事件时下方加事件色圆点
    private func dayCell(_ day: Date, semester: AcademicCalendarSemester) -> some View {
        let events = semester.events.filter { $0.isActive(on: day) }
        let isToday = BeijingTime.isSameDay(day, Date())
        let inMonth = BeijingTime.calendar.isDate(day, equalTo: displayedMonth, toGranularity: .month)
        return VStack(spacing: 2) {
            Text(verbatim: "\(BeijingTime.calendar.component(.day, from: day))")
                .font(.callout.weight(isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary : Color(.tertiaryLabel)))
                .frame(width: 30, height: 30)
                .background(isToday ? Color.accentColor : Color.clear, in: .circle)
            Circle()
                .fill(events.first?.tint ?? Color.clear)
                .frame(width: 5, height: 5)
        }
        .frame(maxWidth: .infinity)
    }

    /// 图例日期文案：单日「9月10日」，区间「9月10日–10月7日」
    private func eventDateText(_ event: AcademicCalendarEvent) -> String {
        let start = BeijingTime.format(event.date, pattern: "M月d日")
        guard let end = event.endDate, end != event.date else { return start }
        return "\(start)–\(BeijingTime.format(end, pattern: "M月d日"))"
    }
}

/// 学期切换：挂在导航标题菜单（与计划完成度页的方案切换同一交互）
private struct SemesterSwitcherMenu: ViewModifier {
    let semesters: [AcademicCalendarSemester]
    @Binding var selection: Int

    func body(content: Content) -> some View {
        if semesters.count > 1 {
            content.toolbarTitleMenu {
                Picker("学期", selection: $selection) {
                    ForEach(Array(semesters.enumerated()).reversed(), id: \.offset) { index, semester in
                        Text(verbatim: semester.name).tag(index)
                    }
                }
            }
        } else {
            content
        }
    }
}
