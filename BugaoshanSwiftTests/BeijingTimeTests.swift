import Foundation
import XCTest
@testable import BugaoshanSwift

/// 北京时间换算：设备时区不在东八区时，学校日期 / 节次 / 星期 / 考试与活动时刻
/// 仍按北京时间换算成绝对时刻，不随设备钟面数字漂移
final class BeijingTimeTests: XCTestCase {

    private var savedTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    /// 东西两侧各跑一遍：洛杉矶（北京日常落在前一天）、奥克兰（北京日常落在后一天）
    private func inForeignTimeZones(_ body: () -> Void) {
        for id in ["America/Los_Angeles", "Pacific/Auckland"] {
            NSTimeZone.default = TimeZone(identifier: id)!
            // 前提：默认日历/格式化器确实切到了该时区，否则下面的断言不能说明问题
            XCTAssertEqual(Calendar.current.timeZone.identifier, id)
            XCTAssertEqual(DateFormatter().timeZone.identifier, id)
            body()
        }
    }

    func testDateStringRoundTripIsBeijingDay() {
        inForeignTimeZones {
            let date = ScheduleConfig.parseDate("2026-09-14")!
            // 北京 2026-09-14 00:00 = UTC 2026-09-13 16:00
            XCTAssertEqual(date, Date(timeIntervalSince1970: 1_789_315_200))
            XCTAssertEqual(ScheduleConfig.formatDate(date), "2026-09-14")
            XCTAssertEqual(date.dartWeekday, 1)
        }
    }

    func testCurrentSectionUsesBeijingClock() {
        var config = ScheduleConfig()
        config.timeSlots = ScheduleConfig.jiangAnTimeSlots
        inForeignTimeZones {
            // 北京 08:20 → 第 1 节（08:15-09:00）；此刻洛杉矶钟面是前一天 17:20
            XCTAssertEqual(config.currentSection(at: BeijingTime.date(year: 2026, month: 10, day: 14, hour: 8, minute: 20)), 1)
            XCTAssertNil(config.currentSection(at: BeijingTime.date(year: 2026, month: 10, day: 14, hour: 12)))
        }
    }

    func testCurrentWeekAndCourseDayUseBeijingDate() {
        inForeignTimeZones {
            var config = ScheduleConfig()
            config.semesterStartDate = ScheduleConfig.parseDate("2026-08-31")!
            // 北京 10-14（周三）00:30：洛杉矶仍是 10-13，奥克兰已是 10-14 05:30
            let now = BeijingTime.date(year: 2026, month: 10, day: 14, hour: 0, minute: 30)
            XCTAssertEqual(config.getCurrentWeek(from: now), 7)
            XCTAssertEqual(now.dartWeekday, 3)
            XCTAssertEqual(ScheduleConfig.formatDate(config.dateForCourseDay(week: 7, dayOfWeek: 3)), "2026-10-14")
            // 北京 23:30 仍是同一天
            let late = BeijingTime.date(year: 2026, month: 10, day: 14, hour: 23, minute: 30)
            XCTAssertTrue(BeijingTime.isSameDay(now, late))
            XCTAssertEqual(late.dartWeekday, 3)
            XCTAssertEqual(config.getCurrentWeek(from: late), 7)
            // 北京 10-18（周日）00:30：洛杉矶仍是周六 10-17。按北京日是第 8 周的周日（课表周日列 10-18）
            let sunday = BeijingTime.date(year: 2026, month: 10, day: 18, hour: 0, minute: 30)
            XCTAssertEqual(sunday.dartWeekday, 7)
            XCTAssertEqual(config.getCurrentWeek(from: sunday), 8)
            XCTAssertEqual(ScheduleConfig.formatDate(config.dateForCourseDay(week: 8, dayOfWeek: 7)), "2026-10-18")
        }
    }

    func testSectionIntervalIsAbsoluteInstant() {
        var config = ScheduleConfig()
        config.timeSlots = ScheduleConfig.jiangAnTimeSlots
        inForeignTimeZones {
            let day = ScheduleConfig.parseDate("2026-10-14")!
            let interval = config.sectionInterval(on: day, startSection: 1, endSection: 2)!
            XCTAssertEqual(interval.start, BeijingTime.date(year: 2026, month: 10, day: 14, hour: 8, minute: 15))
            XCTAssertEqual(interval.end, BeijingTime.date(year: 2026, month: 10, day: 14, hour: 9, minute: 55))
            XCTAssertNil(config.sectionInterval(on: day, startSection: 12, endSection: 13))
        }
    }

    func testExamIntervalAndIsPast() {
        let exam = ExamInfo(
            courseName: "高等数学", week: "8", date: "2026-10-20", weekday: "星期二",
            timeRange: "08:30-10:30", location: "一教A101", seatNumber: "12", ticketNumber: "", tip: "无")
        inForeignTimeZones {
            let interval = exam.interval!
            XCTAssertEqual(interval.start, BeijingTime.date(year: 2026, month: 10, day: 20, hour: 8, minute: 30))
            XCTAssertEqual(interval.end, BeijingTime.date(year: 2026, month: 10, day: 20, hour: 10, minute: 30))
            XCTAssertFalse(exam.isPast(at: BeijingTime.date(year: 2026, month: 10, day: 20, hour: 10, minute: 29)))
            XCTAssertTrue(exam.isPast(at: BeijingTime.date(year: 2026, month: 10, day: 20, hour: 10, minute: 31)))
        }
        var unknown = exam
        unknown.timeRange = "未知"
        XCTAssertNil(unknown.interval)
        XCTAssertFalse(unknown.isPast(at: .distantFuture))
    }

    func testCcylServerTimeParsedAsBeijing() {
        inForeignTimeZones {
            XCTAssertEqual(
                CcylSignDate.parse("2025-09-27 10:00:00"),
                BeijingTime.date(year: 2025, month: 9, day: 27, hour: 10))
        }
    }

    func testCalendarEventActiveThroughLastDay() {
        let event = AcademicCalendarEvent(
            date: ScheduleConfig.parseDate("2026-10-01")!,
            endDate: ScheduleConfig.parseDate("2026-10-07")!,
            label: "国庆节假期", tag: "holiday")
        inForeignTimeZones {
            // 末日白天仍在假期中（原先与末日零点比较，末日白天被误判为已结束）
            let lastDayNoon = BeijingTime.date(year: 2026, month: 10, day: 7, hour: 12)
            XCTAssertTrue(event.isActive(on: lastDayNoon))
            XCTAssertFalse(event.isFinished(on: lastDayNoon))
            XCTAssertTrue(event.isFinished(on: BeijingTime.date(year: 2026, month: 10, day: 8)))
            XCTAssertFalse(event.isActive(on: BeijingTime.date(year: 2026, month: 9, day: 30, hour: 23, minute: 59)))
        }
    }

    func testSemesterIncludesWholeLastDay() {
        let semester = AcademicCalendarSemester(
            name: "2026-2027学年秋季学期", startDate: ScheduleConfig.parseDate("2026-08-31")!, totalWeeks: 20)
        inForeignTimeZones {
            // 周一开学：末日是第 20 周周六（01-17 周日已归第 21 周）
            XCTAssertEqual(ScheduleConfig.formatDate(semester.endDate), "2027-01-16")
            XCTAssertTrue(semester.isDateInSemester(BeijingTime.date(year: 2027, month: 1, day: 16, hour: 20)))
            XCTAssertEqual(semester.getCurrentWeek(on: BeijingTime.date(year: 2027, month: 1, day: 16, hour: 23, minute: 59)), 20)
            XCTAssertFalse(semester.isDateInSemester(BeijingTime.date(year: 2027, month: 1, day: 17)))
            // 周日：北京日一整天都按第 8 周算，不随设备时区落到前后一天
            XCTAssertEqual(semester.getCurrentWeek(on: BeijingTime.date(year: 2026, month: 10, day: 18)), 8)
            XCTAssertEqual(semester.getCurrentWeek(on: BeijingTime.date(year: 2026, month: 10, day: 18, hour: 23, minute: 59)), 8)
        }
    }

    func testDeviceDiffers() {
        XCTAssertFalse(BeijingTime.deviceDiffers(deviceTimeZone: TimeZone(identifier: "Asia/Shanghai")!))
        XCTAssertTrue(BeijingTime.deviceDiffers(deviceTimeZone: TimeZone(identifier: "Europe/London")!))
        XCTAssertTrue(BeijingTime.deviceDiffers(deviceTimeZone: TimeZone(identifier: "America/Los_Angeles")!))
    }
}
