import Foundation

/// 学校时区（北京时间，固定 UTC+8，与 App 端 BeijingTime 一致）：开学日 yyyy-MM-dd、
/// 节次表 HH:mm、考试时间都是北京钟面时间。「今天/星期几/现在第几节/下次刷新时刻」一律按它换算，
/// 不用 Calendar.current（设备不在东八区时会整体错位）
let schoolTimeZone = TimeZone(secondsFromGMT: 8 * 3600)!

let schoolCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = schoolTimeZone
    return calendar
}()

/// "yyyy-MM-dd"（北京日历日）→ 北京零点；月/日可不补零
func parseSchoolDate(_ string: String) -> Date? {
    let parts = string.split(separator: "-")
    guard parts.count == 3,
          let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    return schoolCalendar.date(from: DateComponents(year: year, month: month, day: day))
}

func schoolStartOfDay(_ date: Date) -> Date {
    schoolCalendar.startOfDay(for: date)
}

/// 下一个北京零点
func nextSchoolMidnight(after date: Date) -> Date {
    schoolCalendar.date(byAdding: .day, value: 1, to: schoolStartOfDay(date))!
}

func schoolDay(_ date: Date, offset days: Int) -> Date {
    schoolCalendar.date(byAdding: .day, value: days, to: date)!
}

/// 两个北京日相差的天数（to − from，按日历日）
func schoolDays(from: Date, to: Date) -> Int {
    schoolCalendar.dateComponents([.day], from: schoolStartOfDay(from), to: schoolStartOfDay(to)).day ?? 0
}

/// 某北京日的第 minuteOfDay 分钟（北京无夏令时，直接加秒数即精确）
func schoolDate(on day: Date, minuteOfDay: Int) -> Date {
    schoolStartOfDay(day).addingTimeInterval(TimeInterval(minuteOfDay * 60))
}

func schoolMinuteOfDay(_ date: Date) -> Int {
    let components = schoolCalendar.dateComponents([.hour, .minute], from: date)
    return (components.hour ?? 0) * 60 + (components.minute ?? 0)
}

/// 北京日的星期：周一=1 … 周日=7
func schoolWeekday(_ date: Date) -> Int {
    (schoolCalendar.component(.weekday, from: date) + 5) % 7 + 1
}

/// 按北京时间格式化：pattern 为固定格式（如 "HH:mm"）
func schoolFormat(_ date: Date, pattern: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = schoolTimeZone
    formatter.dateFormat = pattern
    return formatter.string(from: date)
}

/// 按北京时间、当前语言格式化：template 如 "MdEEE"（中文「10月18日 周日」）
func schoolFormat(_ date: Date, template: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale.current
    formatter.timeZone = schoolTimeZone
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter.string(from: date)
}

/// date 所在北京日属于第几教学周（不钳制）。与 App 端 ScheduleConfig.teachingWeek(of:) 同一公式，
/// 是课表网格 dateForCourseDay 的逆映射：教务把周日挂在下一个周一所在的教学周。
/// 周一开学的学期不能按「距开学天数 / 7」算，否则周日归到上一周、取到另一天的课
func computeTeachingWeek(semesterStartDate: Date, date: Date) -> Int {
    let startOfSemester = schoolStartOfDay(semesterStartDate)
    let mondayOffset = ((1 - schoolWeekday(startOfSemester)) % 7 + 7) % 7
    let weekday = schoolWeekday(date)
    let daysFromMonday = weekday == 7 ? -1 : weekday - 1
    // 星期已对齐，delta 恒为 7 的倍数，整除即精确（负数同样精确）
    let delta = schoolDays(from: startOfSemester, to: date) - mondayOffset - daysFromMonday
    return delta / 7 + 1
}

/// 第 week 周 dayOfWeek（1=周一…7=周日）的北京日。与 App 端 ScheduleConfig.dateForCourseDay 同一公式：
/// 周日挂在同一教学周内（= 本周周一的前一天）
func dateForCourseDay(week: Int, dayOfWeek: Int, semesterStartDate: Date) -> Date {
    let startOfSemester = schoolStartOfDay(semesterStartDate)
    let mondayOffset = ((1 - schoolWeekday(startOfSemester)) % 7 + 7) % 7
    let daysFromMonday = dayOfWeek == 7 ? -1 : dayOfWeek - 1
    return schoolDay(startOfSemester, offset: (week - 1) * 7 + mondayOffset + daysFromMonday)
}

/// 学期结束日 = 第 totalWeeks 周的周六（随后的周日已归下一教学周）。与 App 端
/// ScheduleConfig.semesterEndDate(start:totalWeeks:) 同一公式（= dateForCourseDay(totalWeeks, 周六)），改一侧必须同步另一侧。
/// 周日开学即 start + totalWeeks*7 - 1，周一开学比它早一天。totalWeeks 非法时返回 nil
func computeSemesterEndDate(semesterStartDate: Date, totalWeeks: Int) -> Date? {
    guard totalWeeks > 0 else { return nil }
    return dateForCourseDay(week: totalWeeks, dayOfWeek: 6, semesterStartDate: semesterStartDate)
}
