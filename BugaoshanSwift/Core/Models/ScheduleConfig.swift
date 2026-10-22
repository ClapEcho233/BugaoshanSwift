import Foundation

/// 节次时间
struct TimeSlot: Codable, Equatable, Sendable {
    var startHour: Int
    var startMinute: Int
    var endHour: Int
    var endMinute: Int

    var startMinuteOfDay: Int { startHour * 60 + startMinute }
    var endMinuteOfDay: Int { endHour * 60 + endMinute }

    /// JSON 形如 {"startTime":{"hour":8,"minute":15},"endTime":{"hour":9,"minute":0}}
    enum CodingKeys: String, CodingKey {
        case startTime, endTime
    }

    init(startHour: Int, startMinute: Int, endHour: Int, endMinute: Int) {
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.nestedContainer(keyedBy: HMKeys.self, forKey: .startTime)
        let end = try container.nestedContainer(keyedBy: HMKeys.self, forKey: .endTime)
        startHour = try start.decodeIfPresent(Int.self, forKey: .hour) ?? 0
        startMinute = try start.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        endHour = try end.decodeIfPresent(Int.self, forKey: .hour) ?? 0
        endMinute = try end.decodeIfPresent(Int.self, forKey: .minute) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var start = container.nestedContainer(keyedBy: HMKeys.self, forKey: .startTime)
        try start.encode(startHour, forKey: .hour)
        try start.encode(startMinute, forKey: .minute)
        var end = container.nestedContainer(keyedBy: HMKeys.self, forKey: .endTime)
        try end.encode(endHour, forKey: .hour)
        try end.encode(endMinute, forKey: .minute)
    }

    private enum HMKeys: String, CodingKey { case hour, minute }

    /// 显示用 "HH:mm"
    func format(_ isStart: Bool) -> String {
        let h = isStart ? startHour : endHour
        let m = isStart ? startMinute : endMinute
        return String(format: "%02d:%02d", h, m)
    }
}

/// 课表配置（对应 lib/models/schedule_config.dart，含全部 fromJson 兼容逻辑）
struct ScheduleConfig: Codable, Equatable, Identifiable, Sendable {

    var id: String = "default"
    var semesterName: String = ""
    /// 学期第一教学周起点（允许是周日——教务周以周日为首日）
    var semesterStartDate: Date = Date()
    var totalWeeks: Int = 20
    var morningSections: Int = 4
    var afternoonSections: Int = 5
    var eveningSections: Int = 3
    var courseDuration: Int = 45
    var breakDuration: Int = 10
    var autoSyncTime: Bool = true
    var timeSlots: [TimeSlot] = []

    // MARK: - 派生

    var sectionsPerDay: Int { morningSections + afternoonSections + eveningSections }

    /// 当前时间所在的节次（1-based）：now 落在 [start, end) 区间内才算，
    /// 课间/课前/课后返回 nil。供课表节次列高亮当前节号（课程卡高亮按整段判断，见 courseProgress）。
    /// 节次表是北京钟面时间，now 按北京时间取分钟数（不看设备时区的钟面数字）
    func currentSection(at now: Date = Date()) -> Int? {
        let minuteOfDay = BeijingTime.minuteOfDay(now)
        for (index, slot) in timeSlots.enumerated()
        where minuteOfDay >= slot.startMinuteOfDay && minuteOfDay < slot.endMinuteOfDay {
            return index + 1
        }
        return nil
    }

    /// now 落在第 startSection…endSection 节整段 [首节上课, 末节下课) 内时的时间进度（0…1），否则 nil。
    /// 按整段而不是逐节判断：连堂课两小节之间的课间仍算在上这门课（课表「正在上」高亮不能在课间消失）。
    /// 只比较北京钟面分钟数，调用方负责确认是今天
    func courseProgress(startSection: Int, endSection: Int, at now: Date = Date()) -> Double? {
        guard startSection >= 1, endSection >= startSection, endSection <= timeSlots.count else { return nil }
        let start = timeSlots[startSection - 1].startMinuteOfDay
        let end = timeSlots[endSection - 1].endMinuteOfDay
        let minuteOfDay = BeijingTime.minuteOfDay(now)
        guard end > start, minuteOfDay >= start, minuteOfDay < end else { return nil }
        return Double(minuteOfDay - start) / Double(end - start)
    }

    var semesterEndDate: Date {
        Self.semesterEndDate(start: semesterStartDate, totalWeeks: totalWeeks)
    }

    /// day 所在北京日属于第几教学周（不钳制，可能 ≤0 或超过总周数）
    func teachingWeek(of day: Date) -> Int {
        Self.teachingWeek(of: day, semesterStart: semesterStartDate)
    }

    /// 「某天属于哪一周」的唯一口径（课表、主页、校历共用；小组件 computeTeachingWeek 是同一公式的复制）：
    /// `dateForCourseDay` 的逆映射——教务把周日挂在下一个周一所在的教学周。
    /// 周一开学的学期不能按「距开学天数 / 7」算：那会把周末的周日归到上一周，
    /// 课表「本周」、今天高亮、小组件周日的课都会错一周（取到另一天的课）。
    /// 周日开学的学期两种算法结果相同
    static func teachingWeek(of day: Date, semesterStart: Date) -> Int {
        let mondayOffset = ((1 - semesterStart.dartWeekday) % 7 + 7) % 7
        let weekday = day.dartWeekday
        let daysFromMonday = weekday == 7 ? -1 : weekday - 1
        // 星期已对齐，delta 恒为 7 的倍数，整除即精确（负数同样精确）
        let delta = day.days(since: semesterStart) - mondayOffset - daysFromMonday
        return delta / 7 + 1
    }

    /// 学期最后一天 = 第 totalWeeks 周的周六（该周最后一天；随后的周日已归第 totalWeeks+1 周）。
    /// 周日开学时即 start + totalWeeks*7 - 1；周一开学时比它早一天
    /// （2026 秋 08-31 开学、20 周 → 2027-01-16 周六，校历考试周同日结束、01-17 起寒假）
    static func semesterEndDate(start: Date, totalWeeks: Int) -> Date {
        dateForCourseDay(week: totalWeeks, dayOfWeek: 6, semesterStart: start)
    }

    /// 课表页是否显示放假页（Flutter CoursePageController._computeShowVacationPage；小组件不用这条，
    /// 学期外一律按主页口径显示「放假中/未开学」）：本学期已结束（day 的教学周超过 totalWeeks，即晚于末周周六
    /// semesterEndDate，与主页 HomeSchedule.status 的 afterTerm 同一边界），另有课表在本学期末日之后开学，
    /// 且 day 早于其中最早一个的开学日。没有后续课表时不知道假期何时结束，不算放假。
    /// 均按北京日比较（新建课表的开学日带当天时刻，不能直接比较 Date）
    func isOnVacation(on day: Date, schedules: [ScheduleConfig]) -> Bool {
        guard totalWeeks > 0, teachingWeek(of: day) > totalWeeks else { return false }
        let end = semesterEndDate
        let nextStart = schedules
            .filter { $0.id != id && $0.semesterStartDate.days(since: end) > 0 }
            .map(\.semesterStartDate)
            .min()
        guard let nextStart else { return false }
        return nextStart.days(since: day) > 0
    }

    /// 当前教学周（课表页「本周」）：teachingWeek 钳到 ≥1（学期前返回 1）；无 totalWeeks 上限钳制
    func getCurrentWeek(from now: Date = Date()) -> Int {
        max(1, teachingWeek(of: now))
    }

    /// 第 week 周 dayOfWeek（1=周一…7=周日）对应的日期。
    /// 周日语义：教务把周日挂在同一教学周内（周日=本周周一的前一天）。
    func dateForCourseDay(week: Int, dayOfWeek: Int) -> Date {
        Self.dateForCourseDay(week: week, dayOfWeek: dayOfWeek, semesterStart: semesterStartDate)
    }

    static func dateForCourseDay(week: Int, dayOfWeek: Int, semesterStart: Date) -> Date {
        let mondayOffset = ((1 - semesterStart.dartWeekday) % 7 + 7) % 7
        let daysFromMonday = dayOfWeek == 7 ? -1 : dayOfWeek - 1
        let offset = (week - 1) * 7 + mondayOffset + daysFromMonday
        return BeijingTime.calendar.date(byAdding: .day, value: offset, to: semesterStart)!
    }

    /// 某天第 section 节（1-based）的上课/下课绝对时刻；节次越界返回 nil
    func sectionInterval(on day: Date, startSection: Int, endSection: Int) -> DateInterval? {
        guard startSection >= 1, endSection >= startSection, endSection <= timeSlots.count else { return nil }
        let start = BeijingTime.date(on: day, minuteOfDay: timeSlots[startSection - 1].startMinuteOfDay)
        let end = BeijingTime.date(on: day, minuteOfDay: timeSlots[endSection - 1].endMinuteOfDay)
        return end > start ? DateInterval(start: start, end: end) : nil
    }

    // MARK: - Codable（键名与 Dart toJson 逐字一致）

    enum CodingKeys: String, CodingKey {
        case id, semesterName, semesterStartDate, totalWeeks
        case morningSections, afternoonSections, eveningSections
        case courseDuration, breakDuration, autoSyncTime, timeSlots
        case semesterEndDate   // 旧字段（仅读取）
        case sectionsPerDay    // 旧字段（仅读取）
    }

    init() {
        timeSlots = ScheduleConfig.defaultTimeSlots(morning: 4, afternoon: 5, evening: 3, courseDuration: 45, breakDuration: 10)
    }

    init(id: String) {
        self.init()
        self.id = id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "default"
        semesterName = try c.decodeIfPresent(String.self, forKey: .semesterName) ?? ""
        semesterStartDate = try c.decodeIfPresent(String.self, forKey: .semesterStartDate).flatMap(Self.parseDate) ?? Date()

        let legacyEndDate = try c.decodeIfPresent(String.self, forKey: .semesterEndDate).flatMap(Self.parseDate)
        if let weeks = try c.decodeIfPresent(Int.self, forKey: .totalWeeks) {
            totalWeeks = weeks
        } else if let endDate = legacyEndDate {
            // 兼容：totalWeeks 缺失但有 semesterEndDate → 天数/7 向上取整
            let days = endDate.days(since: semesterStartDate)
            totalWeeks = max(1, (days + 6) / 7)
        } else {
            totalWeeks = 20
        }

        if let morning = try c.decodeIfPresent(Int.self, forKey: .morningSections) {
            morningSections = morning
            afternoonSections = try c.decodeIfPresent(Int.self, forKey: .afternoonSections) ?? 5
            eveningSections = try c.decodeIfPresent(Int.self, forKey: .eveningSections) ?? 3
        } else if let legacyTotal = try c.decodeIfPresent(Int.self, forKey: .sectionsPerDay) {
            // 兼容：旧字段 sectionsPerDay（总节数）拆分
            morningSections = min(4, legacyTotal)
            afternoonSections = legacyTotal >= 9 ? 5 : (legacyTotal > 4 ? legacyTotal - 4 : 0)
            eveningSections = legacyTotal > 9 ? legacyTotal - 9 : 0
        } else {
            morningSections = 4
            afternoonSections = 5
            eveningSections = 3
        }

        courseDuration = try c.decodeIfPresent(Int.self, forKey: .courseDuration) ?? 45
        breakDuration = try c.decodeIfPresent(Int.self, forKey: .breakDuration) ?? 10
        autoSyncTime = try c.decodeIfPresent(Bool.self, forKey: .autoSyncTime) ?? true
        if let slots = try c.decodeIfPresent([TimeSlot].self, forKey: .timeSlots) {
            timeSlots = slots
        } else {
            // 4-5-3 直接返回江安预设拷贝；否则按节数/时长推导
            timeSlots = morningSections == 4 && afternoonSections == 5 && eveningSections == 3
                ? ScheduleConfig.jiangAnTimeSlots
                : ScheduleConfig.defaultTimeSlots(
                    morning: morningSections, afternoon: afternoonSections,
                    evening: eveningSections, courseDuration: courseDuration, breakDuration: breakDuration)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(semesterName, forKey: .semesterName)
        try c.encode(Self.formatDate(semesterStartDate), forKey: .semesterStartDate)
        try c.encode(totalWeeks, forKey: .totalWeeks)
        try c.encode(morningSections, forKey: .morningSections)
        try c.encode(afternoonSections, forKey: .afternoonSections)
        try c.encode(eveningSections, forKey: .eveningSections)
        try c.encode(courseDuration, forKey: .courseDuration)
        try c.encode(breakDuration, forKey: .breakDuration)
        try c.encode(autoSyncTime, forKey: .autoSyncTime)
        try c.encode(timeSlots, forKey: .timeSlots)
    }

    // MARK: - 日期编解码（yyyy-MM-dd，月/日 padLeft 2 位）
    //
    // 字符串是北京日历日：解析为北京零点的绝对时刻，格式化按北京日历取年月日。
    // 两侧同一时区，存库/读库往返不随设备时区漂移

    static func parseDate(_ string: String) -> Date? {
        let parts = string.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.timeZone = BeijingTime.timeZone
        return BeijingTime.calendar.date(from: components)
    }

    static func formatDate(_ date: Date) -> String {
        let comps = BeijingTime.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    // MARK: - 默认时间表推导

    /// 非 4-5-3 时的通用推导：上午 08:00 起、下午 14:00 起、晚上 19:00 起，
    /// 每节 +courseDuration，节间 +breakDuration
    static func defaultTimeSlots(
        morning: Int, afternoon: Int, evening: Int,
        courseDuration: Int, breakDuration: Int
    ) -> [TimeSlot] {
        var slots: [TimeSlot] = []
        func appendSessions(_ count: Int, startingAt startMinute: Int) {
            var minute = startMinute
            for _ in 0..<count {
                let end = minute + courseDuration
                slots.append(TimeSlot(
                    startHour: minute / 60, startMinute: minute % 60,
                    endHour: end / 60, endMinute: end % 60
                ))
                minute = end + breakDuration
            }
        }
        appendSessions(morning, startingAt: 8 * 60)
        appendSessions(afternoon, startingAt: 14 * 60)
        appendSessions(evening, startingAt: 19 * 60)
        return slots
    }

    // MARK: - 校区时间表预设（各 12 节，4-5-3）

    static let jiangAnTimeSlots: [TimeSlot] = [
        TimeSlot(startHour: 8, startMinute: 15, endHour: 9, endMinute: 0),
        TimeSlot(startHour: 9, startMinute: 10, endHour: 9, endMinute: 55),
        TimeSlot(startHour: 10, startMinute: 15, endHour: 11, endMinute: 0),
        TimeSlot(startHour: 11, startMinute: 10, endHour: 11, endMinute: 55),
        TimeSlot(startHour: 13, startMinute: 50, endHour: 14, endMinute: 35),
        TimeSlot(startHour: 14, startMinute: 45, endHour: 15, endMinute: 30),
        TimeSlot(startHour: 15, startMinute: 40, endHour: 16, endMinute: 25),
        TimeSlot(startHour: 16, startMinute: 45, endHour: 17, endMinute: 30),
        TimeSlot(startHour: 17, startMinute: 40, endHour: 18, endMinute: 25),
        TimeSlot(startHour: 19, startMinute: 20, endHour: 20, endMinute: 5),
        TimeSlot(startHour: 20, startMinute: 15, endHour: 21, endMinute: 0),
        TimeSlot(startHour: 21, startMinute: 10, endHour: 21, endMinute: 55),
    ]

    static let wangJiangHuaXiTimeSlots: [TimeSlot] = [
        TimeSlot(startHour: 8, startMinute: 0, endHour: 8, endMinute: 45),
        TimeSlot(startHour: 8, startMinute: 55, endHour: 9, endMinute: 40),
        TimeSlot(startHour: 10, startMinute: 0, endHour: 10, endMinute: 45),
        TimeSlot(startHour: 10, startMinute: 55, endHour: 11, endMinute: 40),
        TimeSlot(startHour: 14, startMinute: 0, endHour: 14, endMinute: 45),
        TimeSlot(startHour: 14, startMinute: 55, endHour: 15, endMinute: 40),
        TimeSlot(startHour: 15, startMinute: 50, endHour: 16, endMinute: 35),
        TimeSlot(startHour: 16, startMinute: 55, endHour: 17, endMinute: 40),
        TimeSlot(startHour: 17, startMinute: 50, endHour: 18, endMinute: 35),
        TimeSlot(startHour: 19, startMinute: 30, endHour: 20, endMinute: 15),
        TimeSlot(startHour: 20, startMinute: 25, endHour: 21, endMinute: 10),
        TimeSlot(startHour: 21, startMinute: 20, endHour: 22, endMinute: 5),
    ]

    static let campusKeywords = ["江安", "望江", "华西"]

    /// 名字含「江安」→江安表；含「望江」或「华西」→望江/华西表；否则 nil
    static func timeSlotsForCampusName(_ name: String) -> [TimeSlot]? {
        if name.contains("江安") { return jiangAnTimeSlots }
        if name.contains("望江") || name.contains("华西") { return wangJiangHuaXiTimeSlots }
        return nil
    }

    /// 先匹配 course.campus，未命中再匹配 course.location
    static func campusKeyword(of course: Course) -> String? {
        for keyword in campusKeywords {
            if course.campus.contains(keyword) { return keyword }
        }
        for keyword in campusKeywords {
            if course.location.contains(keyword) { return keyword }
        }
        return nil
    }

    /// 按 course.name 去重后统计校区关键词（同名多条取第一个命中）；
    /// 严格最多者胜，并列/为空返回 nil
    static func dominantCampus(ofCourses courses: [Course]) -> String? {
        var seen = Set<String>()
        var counts: [String: Int] = [:]
        for course in courses {
            guard !seen.contains(course.name) else { continue }
            seen.insert(course.name)
            if let keyword = campusKeyword(of: course) {
                counts[keyword, default: 0] += 1
            }
        }
        guard !counts.isEmpty else { return nil }
        let sorted = counts.sorted { $0.value > $1.value }
        guard sorted.count == 1 || sorted[0].value > sorted[1].value else { return nil }
        return sorted.first?.key
    }

    /// 仅当 4-5-3 且存在主导校区时替换为该校区预设（导入流程自动套时间表）
    static func applyCampusTimeSlots(
        _ config: inout ScheduleConfig,
        courses: [Course]
    ) {
        guard config.morningSections == 4, config.afternoonSections == 5, config.eveningSections == 3,
              let campus = dominantCampus(ofCourses: courses),
              let slots = timeSlotsForCampusName(campus) else {
            return
        }
        config.timeSlots = slots
    }

    /// 与任一预设完全一致 → 用户未自定义过
    static func isPresetTimeSlots(_ slots: [TimeSlot]) -> Bool {
        slots == jiangAnTimeSlots || slots == wangJiangHuaXiTimeSlots
    }
}
