import Foundation

/// ICS 生成（对应 lib/services/ics_service.dart）：
/// 伪 VTIMEZONE 固定 +0800；课程逐周 VEVENT；UID 方案支撑跨版本去重。
enum IcsBuilder {

    // MARK: - VCALENDAR 头

    static func header(productName: String) -> String {
        """
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//Bugaoshan//\(productName)//EN
        CALSCALE:GREGORIAN
        METHOD:PUBLISH
        X-WR-TIMEZONE:Asia/Shanghai
        BEGIN:VTIMEZONE
        TZID:Asia/Shanghai
        BEGIN:STANDARD
        TZOFFSETFROM:+0800
        TZOFFSETTO:+0800
        TZNAME:CST
        DTSTART:19700101T000000
        RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=3
        END:STANDARD
        BEGIN:DAYLIGHT
        TZOFFSETFROM:+0800
        TZOFFSETTO:+0800
        TZNAME:CST
        DTSTART:19700101T000000
        RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=11
        END:DAYLIGHT
        END:VTIMEZONE

        """
    }

    static let footer = "END:VCALENDAR"

    // MARK: - 课程 ICS

    /// 文件名：{semesterName sanitize}.ics
    static func courseScheduleIcs(config: ScheduleConfig, courses: [Course]) -> String {
        var lines = [header(productName: "Course Schedule")]
        // 课程日是北京日历日（dateForCourseDay 返回北京零点），按北京日历取年月日
        let calendar = BeijingTime.calendar
        for course in courses {
            for week in course.startWeek...course.endWeek where course.isActive(inWeek: week) {
                let date = config.dateForCourseDay(week: week, dayOfWeek: course.dayOfWeek)
                guard course.startSection <= config.timeSlots.count,
                      course.endSection <= config.timeSlots.count else { continue }
                let start = config.timeSlots[course.startSection - 1]
                let end = config.timeSlots[course.endSection - 1]
                let day = calendar.dateComponents([.year, .month, .day], from: date)
                let dayString = String(format: "%04d%02d%02d", day.year!, day.month!, day.day!)
                lines.append("BEGIN:VEVENT")
                lines.append("DTSTART;TZID=Asia/Shanghai:\(dayString)T\(hm(start.startHour, start.startMinute))00")
                lines.append("DTEND;TZID=Asia/Shanghai:\(dayString)T\(hm(end.endHour, end.endMinute))00")
                lines.append("SUMMARY:\(escape(course.name))")
                let resolvedLocation = CalendarLocationMapper.resolve(course.location, campusName: course.campus).title
                if !resolvedLocation.isEmpty {
                    lines.append("LOCATION:\(escape(resolvedLocation))")
                }
                if !course.teacher.isEmpty {
                    lines.append("DESCRIPTION:\(escape("教师: \(course.teacher)"))")
                }
                lines.append("UID:\(course.id)_\(week)@bugaoshan")
                lines.append("END:VEVENT")
            }
        }
        lines.append(footer)
        return lines.joined(separator: "\n")
    }

    /// 考试 ICS。标题用去掉课序号前缀的课名 + 考试名称（「概率统计（理工）期中考试」）；
    /// UID 仍按教务原课名算（与旧版导出一致），有考试名称时再拼上它，同一门课的期中、期末不会合并成一个事件
    static func examIcs(exams: [ExamInfo]) -> String {
        var lines = [header(productName: "Exam Schedule")]
        for exam in exams {
            // 日期时间解析：不匹配则跳过该考试
            guard let dayString = normalizedDate(exam.date),
                  let (startHM, endHM) = normalizedTimeRange(exam.timeRange) else {
                continue
            }
            var summary = exam.displayName
            if let kind = exam.examName, !kind.isEmpty {
                summary += kind
            } else if !summary.hasSuffix("考试") {
                summary += "考试"
            }
            var descriptionParts: [String] = []
            if !exam.week.isEmpty {
                descriptionParts.append("第\(exam.week)周")
            }
            if let seat = exam.seat {
                descriptionParts.append("座位号: \(seat)")
            }
            if let ticket = exam.ticket {
                descriptionParts.append("准考证号: \(ticket)")
            }
            if let notice = exam.notice {
                descriptionParts.append("提示: \(notice)")
            }
            lines.append("BEGIN:VEVENT")
            lines.append("DTSTART;TZID=Asia/Shanghai:\(dayString)T\(startHM)00")
            lines.append("DTEND;TZID=Asia/Shanghai:\(dayString)T\(endHM)00")
            lines.append("SUMMARY:\(escape(summary))")
            let resolvedExamLocation = CalendarLocationMapper.resolve(exam.location).title
            if !resolvedExamLocation.isEmpty {
                lines.append("LOCATION:\(escape(resolvedExamLocation))")
            }
            lines.append("DESCRIPTION:\(escape(descriptionParts.joined(separator: "\\n")))")
            var uidKey = "exam|\(normalizeExamName(exam.courseName))"
            if let kind = exam.examName, !kind.isEmpty {
                uidKey += "|\(kind)"
            }
            lines.append("UID:exam-\(uidHash(uidKey))@bugaoshan")
            lines.append("END:VEVENT")
        }
        lines.append(footer)
        return lines.joined(separator: "\n")
    }

    // MARK: - 校历 ICS

    static func academicCalendarIcs(semester: AcademicCalendarSemester) -> String {
        var lines = [header(productName: "Academic Calendar")]
        let calendar = BeijingTime.calendar
        for event in semester.events {
            let startComps = calendar.dateComponents([.year, .month, .day], from: event.date)
            let endComps = calendar.dateComponents([.year, .month, .day], from: event.endDate ?? event.date)
            let start = String(format: "%04d%02d%02dT080000", startComps.year!, startComps.month!, startComps.day!)
            let end = String(format: "%04d%02d%02dT180000", endComps.year!, endComps.month!, endComps.day!)
            let millis = Int(event.date.timeIntervalSince1970 * 1000)
            lines.append("BEGIN:VEVENT")
            lines.append("DTSTART;TZID=Asia/Shanghai:\(start)")
            lines.append("DTEND;TZID=Asia/Shanghai:\(end)")
            lines.append("SUMMARY:\(escape(event.label))")
            lines.append("LOCATION:\(escape("四川大学"))")
            lines.append("DESCRIPTION:\(escape("四川大学官方校历日程\\n类型: \(event.tag)"))")
            lines.append("UID:acad-\(semester.name.replacingOccurrences(of: " ", with: "_"))-\(event.label.replacingOccurrences(of: " ", with: "_"))-\(millis)@bugaoshan")
            lines.append("END:VEVENT")
        }
        lines.append(footer)
        return lines.joined(separator: "\n")
    }

    static func calendarFileName(semesterName: String) -> String {
        "\(safeFileName(semesterName)).ics"
    }

    // MARK: - 工具

    private static func hm(_ hour: Int, _ minute: Int) -> String {
        String(format: "%02d%02d", hour, minute)
    }

    private static func normalizedDate(_ date: String) -> String? {
        let parts = date.split(separator: "-")
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 || $0.count == 4 }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return String(format: "%04d%02d%02d", year, month, day)
    }

    private static func normalizedTimeRange(_ range: String) -> (String, String)? {
        let parts = range.split(separator: "-")
        guard parts.count == 2 else { return nil }
        let startParts = parts[0].split(separator: ":")
        let endParts = parts[1].split(separator: ":")
        guard startParts.count == 2, endParts.count == 2,
              let sh = Int(startParts[0]), let sm = Int(startParts[1]),
              let eh = Int(endParts[0]), let em = Int(endParts[1]) else {
            return nil
        }
        return (String(format: "%02d%02d", sh, sm), String(format: "%02d%02d", eh, em))
    }

    /// 去掉「（已结束）/(已结束)」标记、折叠空白
    static func normalizeExamName(_ name: String) -> String {
        name
            .replacingOccurrences(of: "（已结束）", with: "")
            .replacingOccurrences(of: "(已结束)", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func uidHash(_ input: String) -> String {
        // sha1 hex 前 24 字符
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(24).description
    }

    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }

    /// 非 [A-Za-z0-9_一-鿿.] 替换为 _；空回退 calendar
    static func safeFileName(_ value: String, allowHyphen: Bool = false) -> String {
        let result = value.unicodeScalars.map { scalar -> Character in
            let allowed: Bool
            if scalar.isASCII {
                allowed = CharacterSet.alphanumerics.contains(scalar)
                    || scalar == "_" || scalar == "."
                    || (allowHyphen && scalar == "-")
            } else {
                // CJK 统一表意文字 一(U+4E00)..鿿(U+9FFF)
                allowed = scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
            }
            return allowed ? Character(scalar) : "_"
        }
        let string = String(result)
        return string.isEmpty ? "calendar" : string
    }
}

import CryptoKit
