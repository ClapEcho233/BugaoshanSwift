import Foundation

// MARK: - 课表页的排课计算：节次时段、上课时刻、同一时段的课程、开学日期平移（单测 CourseScheduleLogicTests）

extension ScheduleConfig {
    /// 第 section 节所在的时段（上午 / 下午 / 晚上）的节次范围；越界返回 nil
    func period(containing section: Int) -> ClosedRange<Int>? {
        let morningEnd = morningSections
        let afternoonEnd = morningSections + afternoonSections
        let bounds = [(1, morningEnd), (morningEnd + 1, afternoonEnd), (afternoonEnd + 1, sectionsPerDay)]
        for (lower, upper) in bounds where lower <= upper && (lower...upper).contains(section) {
            return lower...upper
        }
        return nil
    }

    /// 第 startSection…endSection 节是否完整落在同一时段内（课程不能跨上午 / 下午 / 晚上）。
    /// 时段内任意起止都行：下午的 8-9 节、晚上的 11-12 节都合法
    func fitsInOnePeriod(startSection: Int, endSection: Int) -> Bool {
        guard startSection <= endSection, let period = period(containing: startSection) else { return false }
        return period.contains(endSection)
    }

    /// 让 day 落在第 week 周的开学日期：按整周平移，开学日的星期不变（周一开学仍是周一，教学周口径不受影响）
    func semesterStart(placing day: Date, inWeek week: Int) -> Date {
        semesterStartDate.adding(days: (teachingWeek(of: day) - week) * 7)
    }
}

/// 课程的一次上课（第几周 + 北京时间的上下课时刻）
struct CourseOccurrence: Equatable {
    let week: Int
    let interval: DateInterval
}

/// 课程在本学期的上课进度（课程详情的「共 N 次 · 还剩 M 次」与「下次上课」）
struct CourseAttendance: Equatable {
    let total: Int
    /// 还没下课的次数（含正在上的这一次）
    let remaining: Int
    /// 正在上或下一次上课；本学期已全部上完时为 nil
    let next: CourseOccurrence?
}

extension Course {
    /// 本学期全部上课时刻（按周次先后）：周次区间内、符合单双周，且只算 1...totalWeeks 内的周
    /// （与课表网格、主页、上课提醒同一范围）；节次时间缺失时为空
    func occurrences(in config: ScheduleConfig) -> [CourseOccurrence] {
        let lastWeek = min(endWeek, config.totalWeeks)
        guard startWeek <= lastWeek else { return [] }
        return (startWeek...lastWeek).compactMap { week in
            guard isActive(inWeek: week) else { return nil }
            let day = config.dateForCourseDay(week: week, dayOfWeek: dayOfWeek)
            guard let interval = config.sectionInterval(on: day, startSection: startSection, endSection: endSection)
            else { return nil }
            return CourseOccurrence(week: week, interval: interval)
        }
    }

    func attendance(in config: ScheduleConfig, now: Date = Date()) -> CourseAttendance {
        let all = occurrences(in: config)
        let upcoming = all.filter { $0.interval.end > now }
        return CourseAttendance(total: all.count, remaining: upcoming.count, next: upcoming.first)
    }

    /// 与 other 同一天、节次有重叠（不看周次）：网格里会叠放在同一处，点开时要能看到彼此
    func sharesSlot(with other: Course) -> Bool {
        dayOfWeek == other.dayOfWeek && startSection <= other.endSection && other.startSection <= endSection
    }
}

extension Course {
    /// 「1-16 周 · 单周」。组合文案逐段用 String(localized:) 取本地化值，避免拼接中文硬编码进 Text(String)
    var weekDescription: String {
        let base = startWeek == endWeek
            ? String(localized: "第 \(startWeek) 周")
            : String(localized: "\(startWeek)-\(endWeek) 周")
        switch weekType {
        case .every: return base
        case .odd: return base + String(localized: " · 单周")
        case .even: return base + String(localized: " · 双周")
        }
    }

    /// 「周三 · 第 5-7 节」（星期按系统语言）
    func slotDescription(in config: ScheduleConfig) -> String {
        let day = config.dateForCourseDay(week: 1, dayOfWeek: dayOfWeek)
        let weekday = day.formatted(Date.FormatStyle().weekday(.abbreviated).beijingTime)
        let sections = startSection == endSection
            ? String(localized: "第 \(startSection) 节")
            : String(localized: "第 \(startSection)-\(endSection) 节")
        return "\(weekday) · \(sections)"
    }

    /// 「13:50 – 16:25」（节次表的北京钟面时间，与网格节次列一致用 24 小时制）；节次时间缺失时 nil
    func timeRangeDescription(in config: ScheduleConfig) -> String? {
        guard startSection >= 1, endSection >= startSection, endSection <= config.timeSlots.count else { return nil }
        return "\(config.timeSlots[startSection - 1].format(true)) – \(config.timeSlots[endSection - 1].format(false))"
    }

    /// 教务课名末尾的课序号（JwxtParser 拼的「 (01)」里的 01）；手动录入的「大学英语(2)」不算
    var sequenceNumber: String? {
        name.firstMatch(of: #/ \((\d{2,})\)$/#).map { String($0.1) }
    }

    /// 详情页展示的全部教师：去掉主讲标记「*」，以顿号分隔
    var displayTeacherList: String {
        teacher.replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: { ",，、".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "、")
    }

    /// 课程卡上的地点：去掉教务「教学楼 + 教室」拼接里重复的部分，一行能写下（卡片只有五个字宽）。
    /// 「一教A座A411」→「一教A411」（座号与教室号首字母相同才去，「A座B101」这类保留原样）；
    /// 「未来游泳馆未来游泳馆」→「未来游泳馆」（教室名与楼名相同）。详情页仍显示完整地点
    var gridDisplayLocation: String {
        let half = location.count / 2
        if half > 0, location.count % 2 == 0, location.prefix(half) == location.suffix(half) {
            return String(location.prefix(half))
        }
        if let match = location.firstMatch(of: #/^(.+?)([A-Za-z])座([A-Za-z])(\d.*)$/#),
           match.2.uppercased() == match.3.uppercased() {
            return "\(match.1)\(match.3)\(match.4)"
        }
        return location
    }
}

extension AppConfig {
    /// 课程排在周六/周日而课表没显示周末时，打开「显示周末」：否则刚添加或导入的课在网格里看不到。
    /// 只在添加/编辑/导入课程时调用，用户之后手动关掉周末不会被再打开
    func revealWeekend(for courses: [Course]) {
        if !showWeekend, courses.contains(where: { $0.dayOfWeek >= 6 }) {
            showWeekend = true
        }
    }
}
