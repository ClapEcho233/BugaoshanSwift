import Foundation
import SQLite3

// MARK: - 与 App 共享的约定

/// App Group 共享数据的键与文件名（App 端 WidgetUpdateService 写入，改一侧必须同步另一侧）。
/// 课表与电费采样直接读 App 的 SQLite；考表、电费房间、校历、主题色由 App 另行镜像
enum WidgetShared {
    static let appGroupId = "group.io.github.ClapEcho233.BugaoshanSwift"
    static let databaseFileName = "bugaoshan.db"
    static let calendarFileName = "widget_academic_calendar.json"
    static let examsKey = "widget_exams_v1"
    static let roomKeyKey = "widget_balance_room_key"
    static let roomNameKey = "widget_balance_room_name"
    static let themeColorKey = "widget_theme_color_argb"

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroupId)
    }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
    }
}

/// 小组件 kind（App 端 WidgetUpdateService.Kind 同值；CourseWidget 沿用旧值，已添加的小组件不丢）
enum WidgetKind {
    static let course = "CourseWidget"
    static let weekSchedule = "WeekScheduleWidget"
    static let exam = "ExamWidget"
    static let electricity = "ElectricityWidget"
    static let term = "TermWidget"
}

/// 点按小组件打开 App 对应页面：bugaoshan://open/<Dock id>（App 端 RootView.onOpenURL 处理）
enum WidgetLink {
    static func open(_ dockId: String) -> URL {
        URL(string: "bugaoshan://open/\(dockId)")!
    }

    /// 电费页直接展示照明/空调（App 端 WidgetUpdateService.route 解析 type）
    static func balance(_ kind: ElectricityKind) -> URL {
        URL(string: "bugaoshan://open/balance_query?type=\(kind.rawValue)")!
    }
}

// MARK: - SQLite

/// App Group 内的 SQLite（App 端 DatabaseService 写入，schema 与 Flutter 版一致；小组件只读）
final class WidgetDatabase {
    private let handle: OpaquePointer

    private init(handle: OpaquePointer) {
        self.handle = handle
    }

    deinit {
        sqlite3_close(handle)
    }

    static func open() -> WidgetDatabase? {
        guard let url = WidgetShared.containerURL?.appendingPathComponent(WidgetShared.databaseFileName),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        for flags in [SQLITE_OPEN_READONLY, SQLITE_OPEN_READWRITE] {
            var handle: OpaquePointer?
            if sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle {
                // App 正在写库时稍等，不直接失败
                sqlite3_busy_timeout(handle, 500)
                return WidgetDatabase(handle: handle)
            }
            sqlite3_close(handle)
        }
        return nil
    }

    /// 逐行回调；参数支持 String / Int / Int64
    private func query(_ sql: String, _ arguments: [Any] = [], row: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        // SQLITE_TRANSIENT：让 SQLite 自行拷贝绑定的字符串
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            switch argument {
                case let value as String:
                    sqlite3_bind_text(statement, position, value, -1, transient)
                case let value as Int:
                    sqlite3_bind_int64(statement, position, Int64(value))
                case let value as Int64:
                    sqlite3_bind_int64(statement, position, value)
                default:
                    sqlite3_bind_null(statement, position)
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW {
            row(statement)
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    func metadata(_ key: String) -> String? {
        var value: String?
        query("SELECT value FROM metadata WHERE key = ?", [key]) { value = Self.text($0, 0) }
        return value
    }

    func schedules() -> [WidgetSchedule] {
        var result: [WidgetSchedule] = []
        query("SELECT id, config_json FROM schedules") { statement in
            if let schedule = WidgetSchedule(id: Self.text(statement, 0), json: Self.text(statement, 1)) {
                result.append(schedule)
            }
        }
        return result
    }

    func courses(scheduleId: String) -> [WidgetCourse] {
        var result: [WidgetCourse] = []
        let sql = """
        SELECT name, teacher, location, start_week, end_week, day_of_week,
               start_section, end_section, color_value, week_type
        FROM courses WHERE schedule_id = ?
        """
        query(sql, [scheduleId]) { statement in
            result.append(WidgetCourse(
                name: Self.text(statement, 0),
                teacher: Self.text(statement, 1),
                location: Self.text(statement, 2),
                startWeek: Int(sqlite3_column_int(statement, 3)),
                endWeek: Int(sqlite3_column_int(statement, 4)),
                dayOfWeek: Int(sqlite3_column_int(statement, 5)),
                startSection: Int(sqlite3_column_int(statement, 6)),
                endSection: Int(sqlite3_column_int(statement, 7)),
                colorValue: Int(sqlite3_column_int64(statement, 8)),
                weekType: Int(sqlite3_column_int(statement, 9))
            ))
        }
        return result
    }

    /// 某房间某类型的余额采样（按时间升序）；since 为 nil 时只取最新一条
    func balanceSamples(roomKey: String, type: Int, since: Date?) -> [BalanceSample] {
        var result: [BalanceSample] = []
        let sql: String
        var arguments: [Any] = [roomKey, type]
        if let since {
            sql = """
            SELECT timestamp, balance FROM balance_records
            WHERE room_key = ? AND balance_type = ? AND timestamp >= ? ORDER BY timestamp ASC
            """
            arguments.append(Int64(since.timeIntervalSince1970 * 1000))
        } else {
            sql = """
            SELECT timestamp, balance FROM balance_records
            WHERE room_key = ? AND balance_type = ? ORDER BY timestamp DESC LIMIT 1
            """
        }
        query(sql, arguments) { statement in
            result.append(BalanceSample(
                date: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1000),
                balance: sqlite3_column_double(statement, 1)
            ))
        }
        return result
    }
}

// MARK: - 课表模型

struct WidgetTimeSlot {
    let startMinute: Int
    let endMinute: Int
}

/// schedules.config_json（App 端 ScheduleConfig 的 JSON，键名与 Flutter 版一致）
struct WidgetSchedule {
    let id: String
    let name: String
    let startDate: Date
    let totalWeeks: Int
    let timeSlots: [WidgetTimeSlot]
    let morningSections: Int
    let afternoonSections: Int

    init?(id: String, json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let start = (object["semesterStartDate"] as? String).flatMap(parseSchoolDate)
        else { return nil }
        self.id = id
        name = object["semesterName"] as? String ?? ""
        startDate = start
        totalWeeks = object["totalWeeks"] as? Int ?? 20
        morningSections = object["morningSections"] as? Int ?? 4
        afternoonSections = object["afternoonSections"] as? Int ?? 5
        let slots = object["timeSlots"] as? [[String: Any]] ?? []
        timeSlots = slots.compactMap { slot in
            guard let start = slot["startTime"] as? [String: Int],
                  let end = slot["endTime"] as? [String: Int]
            else { return nil }
            return WidgetTimeSlot(
                startMinute: (start["hour"] ?? 0) * 60 + (start["minute"] ?? 0),
                endMinute: (end["hour"] ?? 0) * 60 + (end["minute"] ?? 0)
            )
        }
    }

    func teachingWeek(of day: Date) -> Int {
        computeTeachingWeek(semesterStartDate: startDate, date: day)
    }

    /// 某天第 start–end 节的上课/下课绝对时刻；节次越界返回 nil
    func interval(on day: Date, startSection: Int, endSection: Int) -> DateInterval? {
        guard startSection >= 1, endSection >= startSection, endSection <= timeSlots.count else { return nil }
        let start = schoolDate(on: day, minuteOfDay: timeSlots[startSection - 1].startMinute)
        let end = schoolDate(on: day, minuteOfDay: timeSlots[endSection - 1].endMinute)
        return end > start ? DateInterval(start: start, end: end) : nil
    }
}

struct WidgetCourse: Hashable {
    let name: String
    let teacher: String
    let location: String
    let startWeek: Int
    let endWeek: Int
    let dayOfWeek: Int
    let startSection: Int
    let endSection: Int
    let colorValue: Int
    /// 0=每周 1=单周 2=双周（App 端 WeekType 序号）
    let weekType: Int

    func isActive(inWeek week: Int) -> Bool {
        guard week >= startWeek, week <= endWeek else { return false }
        switch weekType {
            case 1: return week % 2 == 1
            case 2: return week % 2 == 0
            default: return true
        }
    }

    /// 展示用课名：去掉导入时拼上的「 (课序号)」（同 App 端 Course.homeDisplayName），
    /// 手动录入的「大学英语(2)」不受影响
    var displayName: String {
        name.replacing(#/ \(\d{2,}\)$/#, with: "")
    }

    var trimmedLocation: String {
        location.trimmingCharacters(in: .whitespaces)
    }
}

/// 某天的一次排课，节次已换算成绝对时刻（节次表缺失时 interval 为 nil）
struct ScheduledClass: Hashable {
    enum Phase {
        case finished, ongoing, upcoming
    }

    let course: WidgetCourse
    let day: Date
    let interval: DateInterval?

    func phase(at now: Date) -> Phase {
        guard let interval else {
            return schoolStartOfDay(now) > schoolStartOfDay(day) ? .finished : .upcoming
        }
        if now >= interval.end { return .finished }
        if now >= interval.start { return .ongoing }
        return .upcoming
    }

    /// 「08:15–09:55」；节次表缺失时「第1-2节」
    var timeText: String {
        guard let interval else {
            if course.startSection == course.endSection {
                return String(localized: "第\(course.startSection)节")
            }
            return String(localized: "第\(course.startSection)-\(course.endSection)节")
        }
        return "\(schoolFormat(interval.start, pattern: "HH:mm"))–\(schoolFormat(interval.end, pattern: "HH:mm"))"
    }

    var startTimeText: String {
        interval.map { schoolFormat($0.start, pattern: "HH:mm") } ?? timeText
    }
}

/// 某天在学期中的位置（同 App 端 HomeTermStatus）
enum TermStatus: Equatable {
    case beforeTerm(daysUntilStart: Int)
    case inTerm(week: Int, totalWeeks: Int)
    /// 学期已结束；daysUntilNextTerm 来自下一份课表或校历（未知为 nil）
    case afterTerm(daysUntilNextTerm: Int?)
}

/// 一次时间线所需的课表数据：当前课表 + 全部课程（一次读库，按任意时刻在内存里推算）
struct ScheduleContext {
    let schedule: WidgetSchedule
    let allSchedules: [WidgetSchedule]
    let courses: [WidgetCourse]

    /// 当前课表：metadata.currentScheduleId，找不到时回退第一份（同 App 端 getScheduleConfig）
    static func load(from database: WidgetDatabase) -> ScheduleContext? {
        let schedules = database.schedules()
        let currentId = database.metadata("currentScheduleId") ?? ""
        guard let schedule = schedules.first(where: { $0.id == currentId }) ?? schedules.first else { return nil }
        return ScheduleContext(
            schedule: schedule,
            allSchedules: schedules,
            courses: database.courses(scheduleId: schedule.id)
        )
    }

    /// day 当天（北京日）要上的课：学期范围内、该周有课、星期匹配；按上课时刻排序。
    /// 学期外不推算（与主页 HomeSchedule.entries 一致，不再把第 1 周/末周的课钳到假期里）
    func classes(on day: Date) -> [ScheduledClass] {
        let week = schedule.teachingWeek(of: day)
        guard week >= 1, week <= schedule.totalWeeks else { return [] }
        let weekday = schoolWeekday(day)
        return courses
            .filter { $0.dayOfWeek == weekday && $0.isActive(inWeek: week) }
            .map { course in
                ScheduledClass(
                    course: course,
                    day: schoolStartOfDay(day),
                    interval: schedule.interval(on: day, startSection: course.startSection, endSection: course.endSection)
                )
            }
            .sorted {
                $0.course.startSection == $1.course.startSection
                    ? $0.course.name < $1.course.name
                    : $0.course.startSection < $1.course.startSection
            }
    }

    /// 学期内外（同主页 HomeSchedule.status）。学期结束后下学期开学日取「末日之后开学的课表」，
    /// 没有再看校历
    func termStatus(on day: Date, calendar: WidgetAcademicCalendar?) -> TermStatus {
        let week = schedule.teachingWeek(of: day)
        if week < 1 {
            return .beforeTerm(daysUntilStart: max(1, schoolDays(from: day, to: schedule.startDate)))
        }
        if week > schedule.totalWeeks {
            let end = computeSemesterEndDate(semesterStartDate: schedule.startDate, totalWeeks: schedule.totalWeeks) ?? day
            let nextStart = allSchedules
                .filter { $0.id != schedule.id && schoolDays(from: end, to: $0.startDate) > 0 }
                .map(\.startDate)
                .min()
                ?? calendar?.nextSemester(after: day)?.startDate
            return .afterTerm(daysUntilNextTerm: nextStart.map { max(1, schoolDays(from: day, to: $0)) })
        }
        return .inTerm(week: week, totalWeeks: schedule.totalWeeks)
    }

    /// day 当天所有上课/下课时刻（时间线在这些时刻切换「正在上课 / 下一节」）
    func transitions(on day: Date) -> [Date] {
        classes(on: day)
            .compactMap(\.interval)
            .flatMap { [$0.start, $0.end] }
    }
}

// MARK: - 校历（App 镜像到 App Group 的展开格式）

struct WidgetCalendarEvent: Decodable, Hashable {
    let label: String
    /// holiday / exam / start / course / event
    let tag: String
    let start: Date
    let end: Date?

    private enum CodingKeys: String, CodingKey {
        case label, tag, date, endDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        tag = try container.decodeIfPresent(String.self, forKey: .tag) ?? "event"
        guard let start = parseSchoolDate(try container.decode(String.self, forKey: .date)) else {
            throw DecodingError.dataCorruptedError(forKey: .date, in: container, debugDescription: "bad date")
        }
        self.start = start
        end = try container.decodeIfPresent(String.self, forKey: .endDate).flatMap(parseSchoolDate)
    }

    var lastDay: Date { end ?? start }

    /// 按北京日比较（同 App 端 AcademicCalendarEvent.isActive/isFinished）
    func isActive(on day: Date) -> Bool {
        schoolDays(from: start, to: day) >= 0 && schoolDays(from: day, to: lastDay) >= 0
    }

    func isFinished(on day: Date) -> Bool {
        schoolDays(from: lastDay, to: day) > 0
    }
}

struct WidgetCalendarSemester: Decodable {
    let name: String
    let startDate: Date
    let totalWeeks: Int
    let events: [WidgetCalendarEvent]

    private enum CodingKeys: String, CodingKey {
        case name, startDate, totalWeeks, events
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        guard let start = parseSchoolDate(try container.decode(String.self, forKey: .startDate)) else {
            throw DecodingError.dataCorruptedError(forKey: .startDate, in: container, debugDescription: "bad date")
        }
        startDate = start
        totalWeeks = try container.decodeIfPresent(Int.self, forKey: .totalWeeks) ?? 20
        events = (try? container.decodeIfPresent([FailableEvent].self, forKey: .events))?.compactMap(\.event) ?? []
    }

    /// 单个事件解析失败只丢这一条
    private struct FailableEvent: Decodable {
        let event: WidgetCalendarEvent?

        init(from decoder: Decoder) throws {
            event = try? WidgetCalendarEvent(from: decoder)
        }
    }

    /// 学期内 ⟺ 教学周在 1...totalWeeks（同 App 端 AcademicCalendarSemester.isDateInSemester）
    func week(on day: Date) -> Int? {
        let week = computeTeachingWeek(semesterStartDate: startDate, date: day)
        return week >= 1 && week <= totalWeeks ? week : nil
    }
}

/// App 端 AcademicCalendarData 的 JSON（semesters: [{name, startDate, totalWeeks, events: [{date, endDate, label, tag}]}]）
struct WidgetAcademicCalendar: Decodable {
    let semesters: [WidgetCalendarSemester]

    static func load() -> WidgetAcademicCalendar? {
        guard let url = WidgetShared.containerURL?.appendingPathComponent(WidgetShared.calendarFileName),
              let data = try? Data(contentsOf: url),
              let calendar = try? JSONDecoder().decode(WidgetAcademicCalendar.self, from: data),
              !calendar.semesters.isEmpty
        else { return nil }
        return calendar
    }

    func currentSemester(on day: Date) -> WidgetCalendarSemester? {
        semesters.first { $0.week(on: day) != nil }
    }

    /// 第一个开学日晚于 day 的学期
    func nextSemester(after day: Date) -> WidgetCalendarSemester? {
        semesters
            .filter { schoolDays(from: day, to: $0.startDate) > 0 }
            .min { $0.startDate < $1.startDate }
    }

    /// 未结束的事件按开始日排序（跨学期：寒暑假里能看到下学期的报到/开学）
    func upcomingEvents(on day: Date, limit: Int) -> [WidgetCalendarEvent] {
        Array(
            semesters.flatMap(\.events)
                .filter { !$0.isFinished(on: day) }
                .sorted { $0.start < $1.start }
                .prefix(limit)
        )
    }

    /// 没有课表时判断是否处于两个已知学期之间（校历范围外不推断，避免把长期无数据误显示为假期）
    func isBetweenSemesters(on day: Date) -> Bool {
        // 按教学周判定学期内外（同 App 端 isDateInSemester）：1...w 学期内，> w 已结束，< 1 未开始
        let states = semesters
            .filter { $0.totalWeeks > 0 }
            .map { (week: computeTeachingWeek(semesterStartDate: $0.startDate, date: day), total: $0.totalWeeks) }
        if states.contains(where: { $0.week >= 1 && $0.week <= $0.total }) { return false }
        return states.contains(where: { $0.week > $0.total }) && states.contains(where: { $0.week < 1 })
    }
}

// MARK: - 考表（App 镜像到 App Group）

struct WidgetExam: Decodable, Hashable {
    let courseName: String
    let date: String
    let timeRange: String
    let location: String
    let seatNumber: String

    /// 起止的绝对时刻：date + timeRange 是北京钟面时间；无法解析（「未知」）为 nil
    var interval: DateInterval? {
        let parts = timeRange.split(separator: "-")
        guard parts.count == 2,
              let day = parseSchoolDate(date),
              let start = Self.minuteOfDay(parts[0]),
              let end = Self.minuteOfDay(parts[1]),
              end > start
        else { return nil }
        return DateInterval(start: schoolDate(on: day, minuteOfDay: start), end: schoolDate(on: day, minuteOfDay: end))
    }

    private static func minuteOfDay(_ text: Substring) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return hour * 60 + minute
    }

    var trimmedLocation: String {
        location.trimmingCharacters(in: .whitespaces)
    }

    /// 座位号（「未知」/空不显示）
    var seat: String? {
        let seat = seatNumber.trimmingCharacters(in: .whitespaces)
        return seat.isEmpty || seat == "未知" ? nil : seat
    }
}

struct WidgetExamSnapshot: Decodable {
    let fetchedAt: Date
    let exams: [WidgetExam]

    /// nil = App 尚未同步过考表（未登录 / 已登出）
    static func load() -> WidgetExamSnapshot? {
        guard let data = WidgetShared.defaults?.data(forKey: WidgetShared.examsKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetExamSnapshot.self, from: data)
    }
}

/// 一场考试及其绝对时刻
struct UpcomingExam: Hashable {
    let exam: WidgetExam
    let interval: DateInterval

    /// 距开考的北京日天数（今天 0）
    func daysUntil(from now: Date) -> Int {
        schoolDays(from: now, to: interval.start)
    }

    /// 未结束且时间可解析的考试，按开考时刻排序（同主页 HomeExams.upcoming）
    static func list(_ exams: [WidgetExam], now: Date) -> [UpcomingExam] {
        exams
            .compactMap { exam in exam.interval.map { UpcomingExam(exam: exam, interval: $0) } }
            .filter { $0.interval.end > now }
            .sorted { $0.interval.start < $1.interval.start }
    }
}

// MARK: - 电费

struct BalanceSample: Hashable {
    let date: Date
    let balance: Double
}

/// 电费页绑定的房间（App 镜像到 App Group）
struct WidgetRoom {
    let key: String
    let name: String

    static func load() -> WidgetRoom? {
        guard let defaults = WidgetShared.defaults,
              let key = defaults.string(forKey: WidgetShared.roomKeyKey), !key.isEmpty
        else { return nil }
        return WidgetRoom(key: key, name: defaults.string(forKey: WidgetShared.roomNameKey) ?? "")
    }
}

/// 余额类型（与缴费平台 API、App 端 BalanceType 一致）
enum ElectricityKind: Int, CaseIterable {
    case lighting = 1
    case airConditioner = 2
}
