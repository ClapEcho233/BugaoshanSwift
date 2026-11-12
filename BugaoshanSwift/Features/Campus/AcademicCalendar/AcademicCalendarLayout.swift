import Foundation

// MARK: - 校历事件状态

/// 校历事件相对某天的状态（倒计时文案用），按北京日比较
enum AcademicCalendarEventStatus: Equatable {
    case finished
    /// 进行中；剩余天数含当天（末日当天为 1）
    case active(daysLeft: Int)
    /// 未开始；距开始的天数（明天为 1）
    case upcoming(daysUntil: Int)
}

extension AcademicCalendarEvent {
    func status(on day: Date) -> AcademicCalendarEventStatus {
        if isFinished(on: day) { return .finished }
        if isActive(on: day) { return .active(daysLeft: (endDate ?? date).days(since: day) + 1) }
        return .upcoming(daysUntil: date.days(since: day))
    }

    /// 持续天数（含首尾两天）
    var dayCount: Int {
        (endDate ?? date).days(since: date) + 1
    }

    /// 同一天有多个事件时着色取优先级高的：假期 > 考试 > 开学 > 实践周 > 其它
    /// （如补缓考与报到重叠的那天显示考试色）
    var colorPriority: Int {
        switch tag {
        case "holiday": 4
        case "exam": 3
        case "start": 2
        case "course": 1
        default: 0
        }
    }
}

// MARK: - 学期总览排版

/// 校历页的学期总览：一行 = 一个教学周。教务周以周日为首日（`ScheduleConfig.teachingWeek`
/// 把周日挂到下一个周一所在的周），所以行从周日排到周六，每行恰好对应一个教学周，行首直接标周次。
/// 开学前的报到/补缓考、学期后的寒暑假开始日也各占一行（无周次），保证本学期每个事件都落在某一行，
/// 事件说明列在它开始的那一行下方
struct AcademicCalendarLayout {

    struct Week: Identifiable, Equatable {
        /// 本行周日（北京零点），兼作滚动定位 id
        let start: Date
        /// 教学周；开学前、学期后的行为 nil
        let number: Int?
        /// 行首月份标签取哪天的月份：首行取本行周日，其余行仅在含某月 1 日时取那天
        let monthLabelDate: Date?
        /// 开始于本行的事件（按开始日排序）
        let events: [AcademicCalendarEvent]

        var id: Date { start }

        var days: [Date] {
            (0..<7).map { start.adding(days: $0) }
        }

        func contains(_ day: Date) -> Bool {
            (0..<7).contains(day.days(since: start))
        }
    }

    let weeks: [Week]
    /// 每天着色用的事件（重叠时按 `colorPriority` 取一个），键为北京零点
    let dayEvents: [Date: AcademicCalendarEvent]

    init(semester: AcademicCalendarSemester) {
        let events = semester.events.sorted { $0.date < $1.date }
        let first = min(semester.startDate, events.first?.date ?? semester.startDate).startOfDay.dartSunday
        let last = max(semester.endDate, events.last?.date ?? semester.endDate).startOfDay.dartSunday
        let rowCount = max(last.days(since: first) / 7 + 1, 1)

        var weeks: [Week] = []
        for row in 0..<rowCount {
            let start = first.adding(days: row * 7)
            let teachingWeek = ScheduleConfig.teachingWeek(of: start, semesterStart: semester.startDate)
            let days = (0..<7).map { start.adding(days: $0) }
            let monthStart = days.first { BeijingTime.calendar.component(.day, from: $0) == 1 }
            weeks.append(Week(
                start: start,
                number: (1...max(semester.totalWeeks, 1)).contains(teachingWeek) ? teachingWeek : nil,
                monthLabelDate: monthStart ?? (row == 0 ? start : nil),
                events: events.filter { (0..<7).contains($0.date.days(since: start)) }
            ))
        }
        self.weeks = weeks

        // 只给网格内的日子着色（寒暑假往往延续到网格之外）
        let gridEnd = first.adding(days: rowCount * 7 - 1)
        var dayEvents: [Date: AcademicCalendarEvent] = [:]
        for event in events {
            var day = max(event.date.startOfDay, first)
            let end = min((event.endDate ?? event.date).startOfDay, gridEnd)
            while day <= end {
                // 同级时保留先开始的事件
                if dayEvents[day].map({ $0.colorPriority < event.colorPriority }) ?? true {
                    dayEvents[day] = event
                }
                day = day.adding(days: 1)
            }
        }
        self.dayEvents = dayEvents
    }

    func event(on day: Date) -> AcademicCalendarEvent? {
        dayEvents[day.startOfDay]
    }

    func week(containing day: Date) -> Week? {
        weeks.first { $0.contains(day) }
    }

    // MARK: 事件色条

    /// 一行里同一事件连着的几天：色条按它画成一段
    struct EventRun: Identifiable, Equatable {
        let event: AcademicCalendarEvent
        /// 首末列（0 = 周日 … 6 = 周六）
        let start: Int
        let end: Int
        /// 事件在本行之前就开始了 / 过了本行还没结束：色条那一端不收圆头，表示延续
        let continuesBefore: Bool
        let continuesAfter: Bool

        var id: Int { start }
    }

    /// 某一行的事件色条分段（按 `event(on:)` 的着色结果切）。延续看事件自己的起止日，
    /// 所以寒暑假在网格最后一行也算延续（网格外不着色，但假期并没有在周六结束）；
    /// 行边另一侧被更高优先级的事件盖住时不算延续
    func eventRuns(in week: Week) -> [EventRun] {
        let days = week.days
        var runs: [EventRun] = []
        var index = 0
        while index < days.count {
            guard let event = event(on: days[index]) else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < days.count, self.event(on: days[end + 1]) == event {
                end += 1
            }
            let before = self.event(on: days[0].adding(days: -1))
            let after = self.event(on: days[days.count - 1].adding(days: 1))
            runs.append(EventRun(
                event: event, start: index, end: end,
                continuesBefore: index == 0 && event.date.startOfDay < days[0]
                    && (before == nil || before == event),
                continuesAfter: end == days.count - 1
                    && (event.endDate ?? event.date).startOfDay > days[days.count - 1]
                    && (after == nil || after == event)
            ))
            index = end + 1
        }
        return runs
    }

    // MARK: 学期选择

    /// 今天所在的学期：优先教学周内的学期，其次总览网格含今天的（开学前报到周、寒暑假首周）
    static func semesterIndex(containing day: Date, in semesters: [AcademicCalendarSemester]) -> Int? {
        if let index = semesters.firstIndex(where: { $0.isDateInSemester(day) }) {
            return index
        }
        return semesters.firstIndex { AcademicCalendarLayout(semester: $0).week(containing: day) != nil }
    }

    /// 进页面默认显示的学期：今天所在的学期 → 下一个开学的学期（寒暑假中看下学期） → 最后一个
    static func defaultSemesterIndex(on day: Date, in semesters: [AcademicCalendarSemester]) -> Int? {
        if let index = semesterIndex(containing: day, in: semesters) {
            return index
        }
        if let next = semesters.indices
            .filter({ semesters[$0].startDate.days(since: day) > 0 })
            .min(by: { semesters[$0].startDate < semesters[$1].startDate }) {
            return next
        }
        return semesters.indices.last
    }
}
