import Foundation
import XCTest
@testable import BugaoshanSwift

/// 课表页放假页触发条件 ScheduleConfig.isOnVacation：本学期已结束（教学周 > totalWeeks）、
/// 另有课表在末日之后开学且今天早于其中最早一个的开学日（与小组件 isOnVacation、Flutter 同一规则）
final class CourseVacationTests: XCTestCase {

    private var savedTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    private func schedule(_ id: String, start: String, weeks: Int) -> ScheduleConfig {
        var config = ScheduleConfig(id: id)
        config.semesterStartDate = ScheduleConfig.parseDate(start)!
        config.totalWeeks = weeks
        return config
    }

    private func bj(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0) -> Date {
        BeijingTime.date(year: y, month: m, day: d, hour: h, minute: mi)
    }

    /// 周一开学（2026 秋 08-31、20 周）：末日是 2027-01-16 周六，次日周日起放假，直到下学期开学日
    func testMondayStartSemesterVacation() {
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        let spring = schedule("spring", start: "2027-02-28", weeks: 20)
        let all = [fall, spring]
        XCTAssertEqual(ScheduleConfig.formatDate(fall.semesterEndDate), "2027-01-16")

        // 学期内与末日全天：不放假
        XCTAssertFalse(fall.isOnVacation(on: bj(2026, 10, 14), schedules: all))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 16, 0), schedules: all))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 16, 23, 59), schedules: all))
        // 01-17 周日（第 21 周）一天之初起放假（旧公式 start + 周数*7 - 1 会把这天算作学期内）
        XCTAssertTrue(fall.isOnVacation(on: bj(2027, 1, 17, 0), schedules: all))
        XCTAssertTrue(fall.isOnVacation(on: bj(2027, 1, 17), schedules: all))
        // 放到下学期开学日前一天，开学日当天结束
        XCTAssertTrue(fall.isOnVacation(on: bj(2027, 2, 27, 23, 59), schedules: all))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 2, 28, 0), schedules: all))

        // 没有后续课表：不知道假期何时结束，不显示放假页（列表里的自己不算后续课表）
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 17), schedules: [fall]))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 17), schedules: []))
    }

    /// 周日开学（2026 春 03-08、19 周）：末日 07-18 周六与旧公式一致，放假区间不变
    func testSundayStartSemesterUnchanged() {
        let spring = schedule("spring", start: "2026-03-08", weeks: 19)
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        let all = [spring, fall]
        let legacyEnd = BeijingTime.calendar.date(byAdding: .day, value: 19 * 7 - 1, to: spring.semesterStartDate)!
        XCTAssertEqual(spring.semesterEndDate, legacyEnd)
        XCTAssertEqual(ScheduleConfig.formatDate(spring.semesterEndDate), "2026-07-18")

        XCTAssertFalse(spring.isOnVacation(on: bj(2026, 7, 18, 23, 59), schedules: all))
        XCTAssertTrue(spring.isOnVacation(on: bj(2026, 7, 19, 0), schedules: all))
        // 下学期按开学日结束放假（与小组件 isOnVacation、主页 afterTerm 开学倒计时一致）
        XCTAssertTrue(spring.isOnVacation(on: bj(2026, 8, 30), schedules: all))
        XCTAssertFalse(spring.isOnVacation(on: bj(2026, 8, 31, 0), schedules: all))
    }

    /// 后续课表取最早开学的那个：它开学后即使更晚的课表还没开学，也不再算放假
    func testEarliestNextScheduleDecides() {
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        let spring = schedule("spring", start: "2027-02-28", weeks: 20)
        let nextFall = schedule("nextFall", start: "2027-08-30", weeks: 20)
        let all = [nextFall, fall, spring]
        XCTAssertTrue(fall.isOnVacation(on: bj(2027, 2, 1), schedules: all))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 3, 10), schedules: all))
        // 看的是早已结束的旧课表、之后的学期都已过去：不显示放假页
        XCTAssertFalse(fall.isOnVacation(on: bj(2028, 7, 20), schedules: [fall, spring]))
    }

    /// 只有在本学期末日之后开学的课表才算下学期：更早的、与本学期重叠的都不算
    func testOnlySchedulesStartingAfterEndCount() {
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        let earlier = schedule("earlier", start: "2026-03-08", weeks: 19)
        let overlapping = schedule("overlap", start: "2027-01-11", weeks: 20)
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 17), schedules: [fall, earlier, overlapping]))
        // 末日次日（周日）开学也算下学期，但开学当天已不是假期
        let adjacent = schedule("adjacent", start: "2027-01-17", weeks: 20)
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 17), schedules: [fall, adjacent]))
    }

    /// 新建课表的开学日带当天时刻（ScheduleConfig() 取 Date()）：按北京日比较，开学日当天全天不算假期
    func testStartDateWithTimeOfDayComparedByBeijingDay() {
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        var spring = schedule("spring", start: "2027-02-28", weeks: 20)
        spring.semesterStartDate = bj(2027, 2, 28, 15, 30)
        XCTAssertTrue(fall.isOnVacation(on: bj(2027, 2, 27, 23, 59), schedules: [fall, spring]))
        XCTAssertFalse(fall.isOnVacation(on: bj(2027, 2, 28, 9), schedules: [fall, spring]))
    }

    /// 设备时区不在东八区时结果不变（北京 01-17 00:30 在洛杉矶仍是 01-16 上午）
    func testIndependentOfDeviceTimeZone() {
        let fall = schedule("fall", start: "2026-08-31", weeks: 20)
        let spring = schedule("spring", start: "2027-02-28", weeks: 20)
        for id in ["America/Los_Angeles", "Pacific/Auckland"] {
            NSTimeZone.default = TimeZone(identifier: id)!
            XCTAssertEqual(Calendar.current.timeZone.identifier, id)
            XCTAssertFalse(fall.isOnVacation(on: bj(2027, 1, 16, 23, 30), schedules: [fall, spring]), id)
            XCTAssertTrue(fall.isOnVacation(on: bj(2027, 1, 17, 0, 30), schedules: [fall, spring]), id)
            XCTAssertTrue(fall.isOnVacation(on: bj(2027, 2, 27, 23, 30), schedules: [fall, spring]), id)
            XCTAssertFalse(fall.isOnVacation(on: bj(2027, 2, 28, 0, 30), schedules: [fall, spring]), id)
        }
    }
}
