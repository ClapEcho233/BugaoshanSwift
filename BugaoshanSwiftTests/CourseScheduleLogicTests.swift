import Foundation
import XCTest
@testable import BugaoshanSwift

/// 课表页的排课计算（CourseScheduleLogic）：节次时段、开学日期平移、上课进度、同一时段、
/// 编辑时的冲突判定
final class CourseScheduleLogicTests: XCTestCase {

    /// 2026 秋：08-31 周一开学、20 周、4-5-3 江安作息
    private var fall: ScheduleConfig {
        var config = ScheduleConfig(id: "fall")
        config.semesterStartDate = ScheduleConfig.parseDate("2026-08-31")!
        config.totalWeeks = 20
        config.timeSlots = ScheduleConfig.jiangAnTimeSlots
        return config
    }

    private func bj(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0) -> Date {
        BeijingTime.date(year: y, month: m, day: d, hour: h, minute: mi)
    }

    private func course(
        _ id: String, day: Int = 3, sections: ClosedRange<Int> = 5...7,
        weeks: ClosedRange<Int> = 1...14, type: WeekType = .every, name: String = "数据库系统及安全 (02)"
    ) -> Course {
        Course(id: id, name: name, startWeek: weeks.lowerBound, endWeek: weeks.upperBound,
               dayOfWeek: day, startSection: sections.lowerBound, endSection: sections.upperBound,
               weekType: type)
    }

    // MARK: - 时段

    func testPeriods() {
        let config = fall
        XCTAssertEqual(config.period(containing: 1), 1...4)
        XCTAssertEqual(config.period(containing: 4), 1...4)
        XCTAssertEqual(config.period(containing: 5), 5...9)
        XCTAssertEqual(config.period(containing: 12), 10...12)
        XCTAssertNil(config.period(containing: 0))
        XCTAssertNil(config.period(containing: 13))
    }

    /// 时段内任意起止都合法：旧实现要求下午课必须从第 5 节开始，8-9 节的课保存时被误报「跨时段」
    func testFitsInOnePeriod() {
        let config = fall
        XCTAssertTrue(config.fitsInOnePeriod(startSection: 8, endSection: 9))
        XCTAssertTrue(config.fitsInOnePeriod(startSection: 6, endSection: 7))
        XCTAssertTrue(config.fitsInOnePeriod(startSection: 11, endSection: 12))
        XCTAssertTrue(config.fitsInOnePeriod(startSection: 3, endSection: 3))
        XCTAssertFalse(config.fitsInOnePeriod(startSection: 4, endSection: 5))
        XCTAssertFalse(config.fitsInOnePeriod(startSection: 9, endSection: 10))
        XCTAssertFalse(config.fitsInOnePeriod(startSection: 3, endSection: 2))
    }

    // MARK: - 开学日期平移

    /// 设「当前周」按整周平移开学日期：今天落在所选周，开学日仍是周一
    func testSemesterStartPlacingWeek() {
        var config = fall
        let today = bj(2026, 10, 23)   // 第 8 周周五
        XCTAssertEqual(config.teachingWeek(of: today), 8)

        config.semesterStartDate = config.semesterStart(placing: today, inWeek: 10)
        XCTAssertEqual(ScheduleConfig.formatDate(config.semesterStartDate), "2026-08-17")
        XCTAssertEqual(config.semesterStartDate.dartWeekday, 1)
        XCTAssertEqual(config.teachingWeek(of: today), 10)

        // 周日属下一个周一所在的周：周日把它设为第 1 周，第二天周一仍是第 1 周
        let sunday = bj(2026, 10, 25)
        config.semesterStartDate = config.semesterStart(placing: sunday, inWeek: 1)
        XCTAssertEqual(config.teachingWeek(of: sunday), 1)
        XCTAssertEqual(config.teachingWeek(of: bj(2026, 10, 26)), 1)
    }

    // MARK: - 上课进度

    func testOccurrencesRespectWeekTypeAndTotalWeeks() {
        let config = fall
        let odd = course("a", weeks: 1...16, type: .odd)
        XCTAssertEqual(odd.occurrences(in: config).map(\.week), [1, 3, 5, 7, 9, 11, 13, 15])

        // 超出总周数的周不算（网格、主页、提醒都不显示）
        let long = course("b", weeks: 18...24)
        XCTAssertEqual(long.occurrences(in: config).map(\.week), [18, 19, 20])

        // 第 1 周周三第 5-7 节 = 09-02 13:50–16:25（北京时间）
        let first = course("c").occurrences(in: config)[0]
        XCTAssertEqual(first.interval.start, bj(2026, 9, 2, 13, 50))
        XCTAssertEqual(first.interval.end, bj(2026, 9, 2, 16, 25))
    }

    func testAttendance() {
        let config = fall
        let db = course("db")   // 1-14 周周三 5-7 节

        // 第 8 周周五：已上 1-8 周，下次是第 9 周周三
        let friday = db.attendance(in: config, now: bj(2026, 10, 23))
        XCTAssertEqual(friday.total, 14)
        XCTAssertEqual(friday.remaining, 6)
        XCTAssertEqual(friday.next?.week, 9)
        XCTAssertEqual(friday.next?.interval.start, bj(2026, 10, 28, 13, 50))

        // 第 8 周周三课上：正在上的这次算在剩余里
        let during = db.attendance(in: config, now: bj(2026, 10, 21, 15, 0))
        XCTAssertEqual(during.remaining, 7)
        XCTAssertEqual(during.next?.week, 8)

        // 全部上完
        let after = db.attendance(in: config, now: bj(2027, 1, 1))
        XCTAssertEqual(after.remaining, 0)
        XCTAssertNil(after.next)
    }

    // MARK: - 同一时段 / 冲突

    func testSharesSlot() {
        let base = course("a", sections: 5...7)
        XCTAssertTrue(base.sharesSlot(with: course("b", sections: 7...8, weeks: 15...16)))
        XCTAssertFalse(base.sharesSlot(with: course("c", sections: 8...9)))
        XCTAssertFalse(base.sharesSlot(with: course("d", day: 4, sections: 5...7)))
    }

    /// 编辑时排除的是已有课程中的自身；旧实现比较的是传入课程的 id，编辑模式永远判不出冲突
    func testHasConflictExcludesExistingCourseOnly() async throws {
        let service = DatabaseService()
        let path = NSTemporaryDirectory() + "test-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await service.open(atPath: path)
        var config = ScheduleConfig(id: "s")
        config.semesterName = "测试"
        try await service.addSchedule(config)
        try await service.switchSchedule(id: "s")
        let a = course("a", sections: 1...2)
        let b = course("b", sections: 3...4)
        try await service.addCourse(a)
        try await service.addCourse(b)

        // 把 b 改到 a 的时段：冲突
        var moved = b
        moved.startSection = 1
        moved.endSection = 2
        let movedConflict = await service.hasConflict(moved, excludeId: b.id)
        XCTAssertTrue(movedConflict)
        // b 原地编辑：不与自身冲突
        let selfConflict = await service.hasConflict(b, excludeId: b.id)
        XCTAssertFalse(selfConflict)
    }

    // MARK: - 展示

    func testDisplayHelpers() {
        XCTAssertEqual(course("a").sequenceNumber, "02")
        XCTAssertNil(course("b", name: "大学英语(2)").sequenceNumber)

        var multi = course("c")
        multi.teacher = "陈岚*,陈春华,陈鸿"
        XCTAssertEqual(multi.displayTeacherList, "陈岚、陈春华、陈鸿")
    }

    /// 课程卡上的地点只去掉重复的部分，信息不丢
    func testGridDisplayLocation() {
        func compact(_ location: String) -> String {
            var c = course("a")
            c.location = location
            return c.gridDisplayLocation
        }
        XCTAssertEqual(compact("一教A座A411"), "一教A411")
        XCTAssertEqual(compact("综合楼C座C307"), "综合楼C307")
        XCTAssertEqual(compact("未来游泳馆未来游泳馆"), "未来游泳馆")
        // 座号与教室号对不上、没有座号、手动录入的地点都原样保留
        XCTAssertEqual(compact("一教A座B101"), "一教A座B101")
        XCTAssertEqual(compact("实验室二基楼A503"), "实验室二基楼A503")
        XCTAssertEqual(compact("一教A座"), "一教A座")
        XCTAssertEqual(compact("体育馆"), "体育馆")
        XCTAssertEqual(compact(""), "")
    }
}
