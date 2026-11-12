import Foundation
import XCTest
@testable import BugaoshanSwift

/// 校历页学期总览：一行一个教学周（周日起）、事件挂在开始那周、重叠日着色优先级、事件倒计时、默认学期
final class AcademicCalendarLayoutTests: XCTestCase {

    private var savedTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    private func day(_ s: String) -> Date {
        ScheduleConfig.parseDate(s)!
    }

    private func event(_ label: String, _ start: String, _ end: String? = nil, tag: String) -> AcademicCalendarEvent {
        AcademicCalendarEvent(date: day(start), endDate: end.map(day), label: label, tag: tag)
    }

    /// 2026 秋（内置校历原样）：08-31 周一开学，20 周，末日 2027-01-16 周六
    private var fall2026: AcademicCalendarSemester {
        AcademicCalendarSemester(
            name: "2026-2027学年秋季学期", startDate: day("2026-08-31"), totalWeeks: 20,
            events: [
                event("在校生报到时间", "2026-08-27", "2026-08-28", tag: "start"),
                event("本科生补缓考时间", "2026-08-28", "2026-08-30", tag: "exam"),
                event("教学第一周开始 / 正式行课", "2026-08-31", tag: "start"),
                event("中秋节假期", "2026-09-25", tag: "holiday"),
                event("国庆节假期", "2026-10-01", "2026-10-07", tag: "holiday"),
                event("元旦假期", "2027-01-01", tag: "holiday"),
                event("期末考试周", "2027-01-03", "2027-01-16", tag: "exam"),
                event("寒假", "2027-01-17", tag: "holiday"),
            ])
    }

    /// 2027 春：02-28 周日开学
    private var spring2027: AcademicCalendarSemester {
        AcademicCalendarSemester(
            name: "2026-2027学年春季学期", startDate: day("2027-02-28"), totalWeeks: 20,
            events: [
                event("在校生报到时间", "2027-02-25", "2027-02-26", tag: "start"),
                event("暑假开始", "2027-07-11", tag: "holiday"),
            ])
    }

    func testRowsAreSundayStartedTeachingWeeks() {
        let layout = AcademicCalendarLayout(semester: fall2026)
        // 报到周（08-23 行）→ 第 1…20 周 → 寒假开始那周（01-17 行）
        XCTAssertEqual(layout.weeks.count, 22)
        XCTAssertEqual(layout.weeks.first?.start, day("2026-08-23"))
        XCTAssertNil(layout.weeks.first?.number)
        XCTAssertEqual(Array(layout.weeks.map(\.number).dropFirst().dropLast()), (1...20).map { Optional($0) })
        XCTAssertNil(layout.weeks.last?.number)
        XCTAssertEqual(layout.weeks.last?.start, day("2027-01-17"))

        for week in layout.weeks {
            XCTAssertEqual(week.start.dartWeekday, 7, "每行从周日开始")
            // 行首周次与课表同一口径：本行每一天的教学周都相同
            if let number = week.number {
                for day in week.days {
                    XCTAssertEqual(ScheduleConfig.teachingWeek(of: day, semesterStart: fall2026.startDate), number)
                }
            }
        }
        // 周一开学：开学前一天的周日 08-30 已是第 1 周；末日 01-16 周六是第 20 周最后一格
        XCTAssertEqual(layout.week(containing: day("2026-08-30"))?.number, 1)
        XCTAssertEqual(layout.week(containing: day("2027-01-16"))?.number, 20)
        XCTAssertNil(layout.week(containing: day("2027-01-24")))
    }

    func testSundayStartSemester() {
        let layout = AcademicCalendarLayout(semester: spring2027)
        XCTAssertEqual(layout.weeks.first?.start, day("2027-02-21"))
        XCTAssertEqual(layout.week(containing: day("2027-02-28"))?.number, 1)
        XCTAssertEqual(layout.week(containing: day("2027-02-28"))?.start, day("2027-02-28"))
        // 末日 07-17（第 20 周周六）；暑假 07-11 在学期内，不再多加行
        XCTAssertEqual(layout.weeks.last?.number, 20)
        XCTAssertEqual(layout.weeks.last?.start, day("2027-07-11"))
    }

    func testMonthLabels() {
        let layout = AcademicCalendarLayout(semester: fall2026)
        let labeled = layout.weeks.compactMap(\.monthLabelDate).map(ScheduleConfig.formatDate)
        // 首行取本行周日；其余仅含 1 日的行
        XCTAssertEqual(labeled, [
            "2026-08-23", "2026-09-01", "2026-10-01", "2026-11-01", "2026-12-01", "2027-01-01",
        ])
    }

    func testEventsAttachToStartingWeek() {
        let layout = AcademicCalendarLayout(semester: fall2026)
        XCTAssertEqual(layout.weeks[0].events.map(\.label), ["在校生报到时间", "本科生补缓考时间"])
        XCTAssertEqual(layout.weeks[1].events.map(\.label), ["教学第一周开始 / 正式行课"])
        let national = layout.week(containing: day("2026-10-01"))
        XCTAssertEqual(national?.number, 5)
        XCTAssertEqual(national?.events.map(\.label), ["国庆节假期"])
        // 每个事件恰好出现一次
        XCTAssertEqual(layout.weeks.flatMap(\.events).count, fall2026.events.count)
    }

    func testDayColoringPriorityAndClipping() {
        let layout = AcademicCalendarLayout(semester: fall2026)
        XCTAssertEqual(layout.event(on: day("2026-08-27"))?.label, "在校生报到时间")
        // 报到与补缓考重叠：考试优先
        XCTAssertEqual(layout.event(on: day("2026-08-28"))?.label, "本科生补缓考时间")
        XCTAssertEqual(layout.event(on: day("2026-08-30"))?.label, "本科生补缓考时间")
        XCTAssertEqual(layout.event(on: day("2026-10-04"))?.label, "国庆节假期")
        XCTAssertNil(layout.event(on: day("2026-10-08")))
        // 传入任意时刻都按北京日取
        XCTAssertEqual(layout.event(on: BeijingTime.date(year: 2026, month: 10, day: 7, hour: 23, minute: 59))?.label, "国庆节假期")

        // 同级重叠保留先开始的；跨出网格的部分不着色
        let semester = AcademicCalendarSemester(
            name: "秋", startDate: day("2025-09-07"), totalWeeks: 20,
            events: [
                event("国庆节假期", "2025-10-01", "2025-10-07", tag: "holiday"),
                event("中秋节假期", "2025-10-06", tag: "holiday"),
                event("寒假", "2026-01-17", "2026-02-28", tag: "holiday"),
            ])
        let other = AcademicCalendarLayout(semester: semester)
        XCTAssertEqual(other.event(on: day("2025-10-06"))?.label, "国庆节假期")
        XCTAssertEqual(other.event(on: day("2026-01-24"))?.label, "寒假")
        XCTAssertNil(other.event(on: day("2026-01-25")))
    }

    /// 色条按行分段：单日一段、区间跨行时两行各一段并标出延续的那一端
    func testEventRuns() {
        let layout = AcademicCalendarLayout(semester: fall2026)
        func runs(_ date: String) -> [String] {
            layout.eventRuns(in: layout.week(containing: day(date))!).map {
                "\($0.continuesBefore ? "<" : "")\($0.event.label) \($0.start)-\($0.end)\($0.continuesAfter ? ">" : "")"
            }
        }
        // 08-23 行：报到的 28 日被补缓考盖住，只剩周四一天；补缓考周五、周六，延续到下一行
        XCTAssertEqual(runs("2026-08-23"), ["在校生报到时间 4-4", "本科生补缓考时间 5-6>"])
        XCTAssertEqual(runs("2026-08-30"), ["<本科生补缓考时间 0-0", "教学第一周开始 / 正式行课 1-1"])
        XCTAssertEqual(runs("2026-09-06"), [])
        XCTAssertEqual(runs("2026-10-01"), ["国庆节假期 4-6>"])
        XCTAssertEqual(runs("2026-10-04"), ["<国庆节假期 0-3"])
        // 考试周占满两行；01-16 周六结束，下一行周日是寒假，不算延续
        XCTAssertEqual(runs("2027-01-03"), ["期末考试周 0-6>"])
        XCTAssertEqual(runs("2027-01-10"), ["<期末考试周 0-6"])
        XCTAssertEqual(runs("2027-01-17"), ["寒假 0-0"])

        // 寒假 01-17（周六）开始、延续到网格之外：开始那行只有周六一天，
        // 最后一行（01-18…24）整行都是，周六那端仍算延续
        let semester = AcademicCalendarSemester(
            name: "秋", startDate: day("2025-09-07"), totalWeeks: 20,
            events: [event("寒假", "2026-01-17", "2026-02-28", tag: "holiday")])
        let other = AcademicCalendarLayout(semester: semester)
        let tail = other.weeks.suffix(2).map { other.eventRuns(in: $0) }
        XCTAssertEqual(tail.map { $0.map(\.start) }, [[6], [0]])
        XCTAssertEqual(tail.map { $0.map(\.end) }, [[6], [6]])
        XCTAssertEqual(tail.map { $0.map(\.continuesBefore) }, [[false], [true]])
        XCTAssertEqual(tail.map { $0.map(\.continuesAfter) }, [[true], [true]])
    }

    func testEventStatus() {
        let national = event("国庆节假期", "2026-10-01", "2026-10-07", tag: "holiday")
        XCTAssertEqual(national.dayCount, 7)
        XCTAssertEqual(national.status(on: day("2026-09-17")), .upcoming(daysUntil: 14))
        XCTAssertEqual(national.status(on: BeijingTime.date(year: 2026, month: 9, day: 30, hour: 23)), .upcoming(daysUntil: 1))
        XCTAssertEqual(national.status(on: day("2026-10-01")), .active(daysLeft: 7))
        XCTAssertEqual(national.status(on: BeijingTime.date(year: 2026, month: 10, day: 7, hour: 20)), .active(daysLeft: 1))
        XCTAssertEqual(national.status(on: day("2026-10-08")), .finished)

        let newYear = event("元旦假期", "2027-01-01", tag: "holiday")
        XCTAssertEqual(newYear.dayCount, 1)
        XCTAssertEqual(newYear.status(on: BeijingTime.date(year: 2027, month: 1, day: 1, hour: 12)), .active(daysLeft: 1))
    }

    func testDefaultSemester() {
        let semesters = [fall2026, spring2027]
        func defaultIndex(_ y: Int, _ m: Int, _ d: Int) -> Int? {
            AcademicCalendarLayout.defaultSemesterIndex(on: BeijingTime.date(year: y, month: m, day: d, hour: 12), in: semesters)
        }
        XCTAssertEqual(defaultIndex(2026, 10, 17), 0)
        // 报到周、寒假首周：网格里有今天
        XCTAssertEqual(defaultIndex(2026, 8, 27), 0)
        XCTAssertEqual(defaultIndex(2027, 1, 20), 0)
        XCTAssertEqual(AcademicCalendarLayout.semesterIndex(containing: BeijingTime.date(year: 2027, month: 1, day: 20), in: semesters), 0)
        // 寒假中段：不在任何网格里，看下学期；「今天」按钮不显示
        XCTAssertEqual(defaultIndex(2027, 2, 10), 1)
        XCTAssertNil(AcademicCalendarLayout.semesterIndex(containing: BeijingTime.date(year: 2027, month: 2, day: 10), in: semesters))
        // 全部结束：最后一个
        XCTAssertEqual(defaultIndex(2027, 9, 1), 1)
        // 更早：下一个开学的
        XCTAssertEqual(defaultIndex(2026, 7, 1), 0)
    }

    /// 设备在西/东半球时仍按北京日排行（洛杉矶的周六晚上已是北京周日）
    func testForeignDeviceTimeZone() {
        for id in ["America/Los_Angeles", "Pacific/Auckland"] {
            NSTimeZone.default = TimeZone(identifier: id)!
            let layout = AcademicCalendarLayout(semester: fall2026)
            XCTAssertEqual(layout.weeks.first?.start, day("2026-08-23"))
            // 北京 10-11 周日 00:30 属第 7 周那行
            let sundayEarly = BeijingTime.date(year: 2026, month: 10, day: 11, minute: 30)
            XCTAssertEqual(layout.week(containing: sundayEarly)?.number, 7)
            XCTAssertEqual(layout.week(containing: sundayEarly)?.start, day("2026-10-11"))
        }
    }
}
