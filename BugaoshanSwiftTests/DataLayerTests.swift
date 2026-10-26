import Foundation
import XCTest
@testable import BugaoshanSwift

/// 数据层测试：Course 冲突/周界、ScheduleConfig 兼容解析、周次解析、数据库 CRUD。
final class DataLayerTests: XCTestCase {

    // MARK: - WeekParser

    func testParseWeeks() {
        var r = WeekParser.parseWeeks("1-10周")
        XCTAssertEqual(r, WeekParser.WeekRange(startWeek: 1, endWeek: 10, weekType: .every))
        r = WeekParser.parseWeeks("1-10,12周")
        XCTAssertEqual(r.startWeek, 1)
        XCTAssertEqual(r.endWeek, 12)
        r = WeekParser.parseWeeks("1-16(单)")
        XCTAssertEqual(r.weekType, .odd)
        XCTAssertEqual(r.startWeek, 1)
        XCTAssertEqual(r.endWeek, 16)
        r = WeekParser.parseWeeks("1-16(双)")
        XCTAssertEqual(r.weekType, .even)
        r = WeekParser.parseWeeks("第16周")
        XCTAssertEqual(r.startWeek, 16)
        XCTAssertEqual(r.endWeek, 16)
        r = WeekParser.parseWeeks("")
        XCTAssertEqual(r, WeekParser.WeekRange(startWeek: 1, endWeek: 20, weekType: .every))
    }

    func testParseClassWeekSegments() {
        // 交替序列 → 单个 odd 区间
        var segs = ClassWeekParser.parseSegments("1010101010101010")
        XCTAssertEqual(segs.count, 1)
        XCTAssertEqual(segs[0].weekType, .odd)
        XCTAssertEqual(segs[0].startWeek, 1)
        XCTAssertEqual(segs[0].endWeek, 15)

        // 偶数周交替 → even
        segs = ClassWeekParser.parseSegments("0101010101010101")
        XCTAssertEqual(segs[0].weekType, .even)
        XCTAssertEqual(segs[0].startWeek, 2)

        // 连续 + 缺口 → 两个 every 段
        segs = ClassWeekParser.parseSegments("111111101111111")
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0], WeekParser.WeekRange(startWeek: 1, endWeek: 7, weekType: .every))
        XCTAssertEqual(segs[1], WeekParser.WeekRange(startWeek: 9, endWeek: 15, weekType: .every))

        // 全空 → []
        XCTAssertTrue(ClassWeekParser.parseSegments("0000").isEmpty)
        XCTAssertTrue(ClassWeekParser.parseSegments("").isEmpty)
    }

    // MARK: - Course

    func testCourseActiveInWeek() {
        let course = Course(
            id: "1", name: "测试", teacher: "", location: "", campus: "",
            startWeek: 2, endWeek: 10, dayOfWeek: 3,
            startSection: 1, endSection: 2,
            colorValue: 0, weekType: .odd
        )
        XCTAssertFalse(course.isActive(inWeek: 1))
        XCTAssertTrue(course.isActive(inWeek: 3))
        XCTAssertFalse(course.isActive(inWeek: 4))
        XCTAssertFalse(course.isActive(inWeek: 11))
    }

    func testCourseConflicts() {
        let base = Course(
            id: "a", name: "A", teacher: "", location: "", campus: "",
            startWeek: 1, endWeek: 16, dayOfWeek: 1,
            startSection: 1, endSection: 2, colorValue: 0, weekType: .every
        )
        // 同天同节 → 冲突
        let same = base.with(id: "b")
        XCTAssertTrue(base.conflicts(with: same))
        // 不同天 → 不冲突
        var otherDay = base.with(id: "c")
        otherDay.dayOfWeek = 2
        XCTAssertFalse(base.conflicts(with: otherDay))
        // 节次错开 → 不冲突
        var later = base.with(id: "d")
        later.startSection = 3
        later.endSection = 4
        XCTAssertFalse(base.conflicts(with: later))
        // 周不重叠 → 不冲突
        var nextSemester = base.with(id: "e")
        nextSemester.startWeek = 20
        nextSemester.endWeek = 22
        XCTAssertFalse(base.conflicts(with: nextSemester))
        // 单双周互斥 → 不冲突
        var odd = base.with(id: "f")
        odd.weekType = .odd
        var even = base.with(id: "g")
        even.weekType = .even
        XCTAssertFalse(odd.conflicts(with: even))
        // excludeId
        XCTAssertFalse(base.conflicts(with: base.with(id: "b"), excludeId: "b"))
    }

    // MARK: - ScheduleConfig 周计算（周日语义）

    func testGetCurrentWeek() {
        var config = ScheduleConfig()
        // 2026-09-14 是周一
        config.semesterStartDate = ScheduleConfig.parseDate("2026-09-14")!
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-14")!), 1)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-19")!), 1)  // 周六仍在第 1 周
        // 周日挂下一个周一所在的周（= dateForCourseDay 的周日列）：9-20 是第 2 周的周日，
        // 开学前一天的 9-13 是第 1 周的周日
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-20")!), 2)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-13")!), 1)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-21")!), 2)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-12-28")!), 16)
        // 学期前 → 1
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-01")!), 1)
    }

    private func makeConfig(start: String, totalWeeks: Int) -> ScheduleConfig {
        var config = ScheduleConfig()
        config.semesterStartDate = ScheduleConfig.parseDate(start)!
        config.totalWeeks = totalWeeks
        return config
    }

    /// teachingWeek 与 dateForCourseDay 互逆：课表网格某周某天的日期（取北京午后任意时刻），
    /// 归回同一教学周；getCurrentWeek 在学期内与之一致。2026 秋 08-31 周一开学、2026 春 03-08 周日开学
    func testTeachingWeekInvertsDateForCourseDay() {
        for config in [makeConfig(start: "2026-08-31", totalWeeks: 20), makeConfig(start: "2026-03-08", totalWeeks: 19)] {
            for week in 1...config.totalWeeks {
                for dow in 1...7 {
                    let date = config.dateForCourseDay(week: week, dayOfWeek: dow).addingTimeInterval(13 * 3600)
                    XCTAssertEqual(config.teachingWeek(of: date), week)
                    XCTAssertEqual(config.getCurrentWeek(from: date), week)
                }
            }
        }
    }

    /// 周一开学的学期，周日的周次与课表网格一致（旧算法「距开学天数 / 7」会少算一周）
    func testMondayStartSundayWeek() {
        let mondayStart = makeConfig(start: "2026-08-31", totalWeeks: 20)
        func bj(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
            BeijingTime.date(year: y, month: m, day: d, hour: h, minute: mi)
        }
        // 开学前一天的周日挂第 1 周；再往前是学期前（不钳制为 0，getCurrentWeek 钳为 1）
        XCTAssertEqual(mondayStart.teachingWeek(of: bj(2026, 8, 30)), 1)
        XCTAssertEqual(mondayStart.teachingWeek(of: bj(2026, 8, 29)), 0)
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2026, 8, 29)), 1)
        // 第一个周六仍是第 1 周，随后的周日（一天之初到一天之末）归第 2 周
        XCTAssertEqual(mondayStart.teachingWeek(of: bj(2026, 9, 5, 23, 59)), 1)
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2026, 9, 6)), 2)
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2026, 9, 6, 23, 59)), 2)
        XCTAssertEqual(ScheduleConfig.formatDate(mondayStart.dateForCourseDay(week: 2, dayOfWeek: 7)), "2026-09-06")
        // 2026-10-18 周日：第 8 周的周日列，不是第 7 周
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2026, 10, 18, 9)), 8)
        XCTAssertEqual(ScheduleConfig.formatDate(mondayStart.dateForCourseDay(week: 8, dayOfWeek: 7)), "2026-10-18")
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2026, 10, 14, 23, 59)), 7)
        // 第 20 周止于 2027-01-16（周六）；01-17 周日已是第 21 周（getCurrentWeek 不钳上限）
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2027, 1, 16, 12)), 20)
        XCTAssertEqual(mondayStart.getCurrentWeek(from: bj(2027, 1, 17, 12)), 21)
    }

    /// 起点为周日（2026-09-13 周日）：周日属于第 1 教学周
    func testSundayStartSemester() {
        var config = ScheduleConfig()
        config.semesterStartDate = ScheduleConfig.parseDate("2026-09-13")!
        // 周次与「距开学天数 / 7」一致：起点周日为第 1 周，周六仍是第 1 周，下一个周日进第 2 周
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-13")!), 1)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-19")!), 1)
        XCTAssertEqual(config.getCurrentWeek(from: ScheduleConfig.parseDate("2026-09-20")!), 2)
        XCTAssertEqual(config.teachingWeek(of: ScheduleConfig.parseDate("2026-09-12")!), 0)
        // 第 1 周的周一 = 9-14
        let monday = config.dateForCourseDay(week: 1, dayOfWeek: 1)
        XCTAssertEqual(ScheduleConfig.formatDate(monday), "2026-09-14")
        // 第 1 周的周日 = 9-13（起点当天）
        let sunday = config.dateForCourseDay(week: 1, dayOfWeek: 7)
        XCTAssertEqual(ScheduleConfig.formatDate(sunday), "2026-09-13")
        // 第 2 周的周日 = 9-20
        let sunday2 = config.dateForCourseDay(week: 2, dayOfWeek: 7)
        XCTAssertEqual(ScheduleConfig.formatDate(sunday2), "2026-09-20")
    }

    /// 起点为周一：周日挂在同一教学周（= 本周周一前一天）
    func testMondayStartSemester() {
        var config = ScheduleConfig()
        config.semesterStartDate = ScheduleConfig.parseDate("2026-09-14")!
        let sunday = config.dateForCourseDay(week: 1, dayOfWeek: 7)
        XCTAssertEqual(ScheduleConfig.formatDate(sunday), "2026-09-13")
        let wednesday = config.dateForCourseDay(week: 3, dayOfWeek: 3)
        XCTAssertEqual(ScheduleConfig.formatDate(wednesday), "2026-09-30")
    }

    // MARK: - ScheduleConfig 当前节次（课表「正在上」高亮）

    /// 默认时间表（8:00 起，45+10）：第 1 节 08:00-08:45、第 2 节 08:55-09:40…
    func testCurrentSection() {
        let config = ScheduleConfig()
        // 节次表是北京钟面时间：用北京时刻构造（与设备时区无关）
        func at(_ h: Int, _ m: Int) -> Date {
            BeijingTime.date(year: 2026, month: 9, day: 15, hour: h, minute: m)
        }
        XCTAssertEqual(config.currentSection(at: at(8, 0)), 1)    // 含开始时刻
        XCTAssertEqual(config.currentSection(at: at(8, 44)), 1)
        XCTAssertNil(config.currentSection(at: at(8, 45)))         // 结束时刻已下课
        XCTAssertNil(config.currentSection(at: at(8, 50)))         // 课间
        XCTAssertEqual(config.currentSection(at: at(8, 55)), 2)
        XCTAssertNil(config.currentSection(at: at(7, 59)))         // 课前
        XCTAssertNil(config.currentSection(at: at(12, 0)))         // 午休
        XCTAssertEqual(config.currentSection(at: at(21, 30)), 12)  // 晚间末节 20:50-21:35
        XCTAssertNil(config.currentSection(at: at(21, 36)))        // 课后
    }

    /// 课程卡「正在上」按整段 [首节上课, 末节下课) 判断：连堂课的小节课间不能丢高亮
    func testCourseProgressSpansBreaks() {
        let config = ScheduleConfig()
        func at(_ h: Int, _ m: Int) -> Date {
            BeijingTime.date(year: 2026, month: 9, day: 15, hour: h, minute: m)
        }
        // 第 1-2 节 08:00-09:40，共 100 分钟
        XCTAssertNil(config.courseProgress(startSection: 1, endSection: 2, at: at(7, 59)))
        XCTAssertEqual(config.courseProgress(startSection: 1, endSection: 2, at: at(8, 0)), 0)
        XCTAssertEqual(config.courseProgress(startSection: 1, endSection: 2, at: at(8, 50)), 0.5)  // 课间
        XCTAssertNil(config.currentSection(at: at(8, 50)))
        XCTAssertEqual(config.courseProgress(startSection: 1, endSection: 2, at: at(9, 39)), 0.99)
        XCTAssertNil(config.courseProgress(startSection: 1, endSection: 2, at: at(9, 40)))        // 下课
        // 单节课的课间已下课
        XCTAssertNil(config.courseProgress(startSection: 1, endSection: 1, at: at(8, 50)))
        // 节次越界
        XCTAssertNil(config.courseProgress(startSection: 12, endSection: 13, at: at(21, 0)))
    }

    // MARK: - ScheduleConfig JSON 兼容

    func testScheduleConfigRoundTrip() throws {
        var config = ScheduleConfig()
        config.id = "s1"
        config.semesterName = "2026-2027学年秋季学期"
        config.semesterStartDate = ScheduleConfig.parseDate("2026-09-14")!
        config.totalWeeks = 18
        let json = config.toJsonString()
        let decoded = try XCTUnwrap(ScheduleConfig.from(jsonString: json))
        XCTAssertEqual(decoded.id, "s1")
        XCTAssertEqual(decoded.semesterName, "2026-2027学年秋季学期")
        XCTAssertEqual(ScheduleConfig.formatDate(decoded.semesterStartDate), "2026-09-14")
        XCTAssertEqual(decoded.totalWeeks, 18)
        XCTAssertEqual(decoded.timeSlots, config.timeSlots)
    }

    func testScheduleConfigLegacyCompat() throws {
        // 旧格式：semesterEndDate + sectionsPerDay
        let legacy = """
        {"id":"old","semesterName":"旧","semesterStartDate":"2025-09-01",
         "semesterEndDate":"2026-01-11","sectionsPerDay":12,
         "courseDuration":45,"breakDuration":10,"autoSyncTime":true}
        """
        let decoded = try XCTUnwrap(ScheduleConfig.from(jsonString: legacy))
        // 2025-09-01 → 2026-01-11 = 132 天 = 19 周差 5 天 → ceil = 19
        XCTAssertEqual(decoded.totalWeeks, 19)
        XCTAssertEqual(decoded.morningSections, 4)
        XCTAssertEqual(decoded.afternoonSections, 5)
        XCTAssertEqual(decoded.eveningSections, 3)
        XCTAssertEqual(decoded.timeSlots.count, 12)
    }

    func testCampusPresetsAndDominant() {
        XCTAssertEqual(ScheduleConfig.jiangAnTimeSlots.count, 12)
        XCTAssertEqual(ScheduleConfig.wangJiangHuaXiTimeSlots.count, 12)
        XCTAssertTrue(ScheduleConfig.isPresetTimeSlots(ScheduleConfig.jiangAnTimeSlots))
        XCTAssertFalse(ScheduleConfig.isPresetTimeSlots([]))

        let courses = [
            Course(id: "1", name: "高数", teacher: "", location: "江安 一教", campus: "江安校区",
                   startWeek: 1, endWeek: 16, dayOfWeek: 1, startSection: 1, endSection: 2, colorValue: 0, weekType: .every),
            Course(id: "2", name: "高数", teacher: "", location: "江安 一教", campus: "江安校区",
                   startWeek: 1, endWeek: 16, dayOfWeek: 3, startSection: 1, endSection: 2, colorValue: 0, weekType: .every),
            Course(id: "3", name: "英语", teacher: "", location: "望江 东区", campus: "",
                   startWeek: 1, endWeek: 16, dayOfWeek: 5, startSection: 1, endSection: 2, colorValue: 0, weekType: .every),
        ]
        // 高数去重后只算一次 → 江安 1 : 望江 1 并列 → nil
        XCTAssertNil(ScheduleConfig.dominantCampus(ofCourses: courses))
        let moreJiangAn = courses + [
            Course(id: "4", name: "体育", teacher: "", location: "江安 体院", campus: "",
                   startWeek: 1, endWeek: 16, dayOfWeek: 2, startSection: 3, endSection: 4, colorValue: 0, weekType: .every),
        ]
        XCTAssertEqual(ScheduleConfig.dominantCampus(ofCourses: moreJiangAn), "江安")

        var config = ScheduleConfig()
        ScheduleConfig.applyCampusTimeSlots(&config, courses: moreJiangAn)
        XCTAssertEqual(config.timeSlots, ScheduleConfig.jiangAnTimeSlots)
    }

    // MARK: - AcademicCalendar

    func testAcademicCalendarSemester() {
        // 2026-09-14 周一开学，18 周：周次与课表同一口径（周日挂下一个周一所在的周）
        let semester = AcademicCalendarSemester(
            name: "2026-2027学年秋季学期",
            startDate: ScheduleConfig.parseDate("2026-09-14")!,
            totalWeeks: 18
        )
        XCTAssertEqual(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-14")!), 1)
        XCTAssertEqual(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-19")!), 1)
        XCTAssertEqual(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-20")!), 2)
        // 开学前一天的周日是第 1 周周日列；再往前是学期前
        XCTAssertEqual(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-13")!), 1)
        XCTAssertNil(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-12")!))
        XCTAssertNil(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2026-09-01")!))
        // 第 18 周止于 2027-01-16（周六）；01-17 周日已是第 19 周 → 学期外
        XCTAssertEqual(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2027-01-16")!), 18)
        XCTAssertNil(semester.getCurrentWeek(on: ScheduleConfig.parseDate("2027-01-17")!))
        XCTAssertEqual(ScheduleConfig.formatDate(semester.endDate), "2027-01-16")
        XCTAssertTrue(semester.isDateInSemester(ScheduleConfig.parseDate("2026-09-13")!))
        XCTAssertTrue(semester.isDateInSemester(ScheduleConfig.parseDate("2027-01-16")!))
        XCTAssertFalse(semester.isDateInSemester(ScheduleConfig.parseDate("2027-01-17")!))
    }

    /// 校历学期与课表配置逐日同口径：周次、学期内外、末日。周一开学（2026 秋 08-31）末日比
    /// 「start + 周数*7 - 1」早一天（周六），周日开学（2026 春 03-08）两种算法一致、结果不变
    func testAcademicCalendarSemesterMatchesScheduleConfig() {
        let cases: [(start: String, weeks: Int, end: String)] = [
            ("2026-08-31", 20, "2027-01-16"),
            ("2026-03-08", 19, "2026-07-18"),
            ("2027-02-28", 20, "2027-07-17"),
        ]
        for c in cases {
            let config = makeConfig(start: c.start, totalWeeks: c.weeks)
            let semester = AcademicCalendarSemester(name: c.start, startDate: config.semesterStartDate, totalWeeks: c.weeks)
            XCTAssertEqual(ScheduleConfig.formatDate(config.semesterEndDate), c.end)
            XCTAssertEqual(semester.endDate, config.semesterEndDate)
            // 末日 = 第 totalWeeks 周周六：当天仍在末周，次日（周日）已进入下一周
            XCTAssertEqual(config.semesterEndDate, config.dateForCourseDay(week: c.weeks, dayOfWeek: 6))
            XCTAssertEqual(config.teachingWeek(of: config.semesterEndDate.addingTimeInterval(23 * 3600)), c.weeks)
            XCTAssertEqual(config.teachingWeek(of: config.semesterEndDate.addingTimeInterval(25 * 3600)), c.weeks + 1)

            for offset in -10...(c.weeks * 7 + 10) {
                let day = BeijingTime.calendar.date(byAdding: .day, value: offset, to: config.semesterStartDate)!
                    .addingTimeInterval(13 * 3600)
                let week = config.teachingWeek(of: day)
                let inTerm = week >= 1 && week <= c.weeks
                XCTAssertEqual(semester.getCurrentWeek(on: day), inTerm ? week : nil, "\(c.start) +\(offset)")
                XCTAssertEqual(semester.isDateInSemester(day), inTerm, "\(c.start) +\(offset)")
            }
        }
        // 周日开学：学期内恰为 [开学日, start + 周数*7 - 1]（与旧算法一致）
        let sunday = AcademicCalendarSemester(name: "春", startDate: ScheduleConfig.parseDate("2026-03-08")!, totalWeeks: 19)
        XCTAssertFalse(sunday.isDateInSemester(ScheduleConfig.parseDate("2026-03-07")!))
        XCTAssertTrue(sunday.isDateInSemester(ScheduleConfig.parseDate("2026-03-08")!))
        XCTAssertEqual(sunday.getCurrentWeek(on: ScheduleConfig.parseDate("2026-07-18")!), 19)
        XCTAssertFalse(sunday.isDateInSemester(ScheduleConfig.parseDate("2026-07-19")!))
    }

    /// 周一开学学期的周日：校历页「当前第 N 周」与课表一致（旧算法「距开学天数 / 7」少一周）
    func testAcademicCalendarMondayStartSundays() {
        let semester = AcademicCalendarSemester(
            name: "2026-2027学年秋季学期", startDate: ScheduleConfig.parseDate("2026-08-31")!, totalWeeks: 20)
        let config = makeConfig(start: "2026-08-31", totalWeeks: 20)
        // 2026-10-18 周日是第 8 周周日列（全天，北京时间）
        for hour in [0, 9, 23] {
            let sunday = BeijingTime.date(year: 2026, month: 10, day: 18, hour: hour)
            XCTAssertEqual(semester.getCurrentWeek(on: sunday), 8)
            XCTAssertEqual(semester.getCurrentWeek(on: sunday), config.getCurrentWeek(from: sunday))
        }
        XCTAssertEqual(semester.getCurrentWeek(on: BeijingTime.date(year: 2026, month: 10, day: 17, hour: 23, minute: 59)), 7)
        // 每个周日都与课表网格的周日列一致
        for week in 1...20 {
            let sunday = config.dateForCourseDay(week: week, dayOfWeek: 7).addingTimeInterval(12 * 3600)
            XCTAssertEqual(semester.getCurrentWeek(on: sunday), week)
        }
        // 开学前一天 08-30 周日：已属本学期第 1 周（校历页默认选中本学期）
        let data = AcademicCalendarData(semesters: [
            AcademicCalendarSemester(name: "春", startDate: ScheduleConfig.parseDate("2026-03-08")!, totalWeeks: 19),
            semester,
        ])
        XCTAssertEqual(data.findCurrentSemester(on: BeijingTime.date(year: 2026, month: 8, day: 30, hour: 10))?.name, semester.name)
        XCTAssertNil(data.findCurrentSemester(on: BeijingTime.date(year: 2026, month: 8, day: 29, hour: 10)))
        // 末周周日 2027-01-17 已放寒假：不属于任何学期
        XCTAssertNil(data.findCurrentSemester(on: BeijingTime.date(year: 2027, month: 1, day: 17, hour: 10)))
    }

    func testAcademicCalendarJsonRoundTrip() throws {
        let json = """
        {"semesters":[{"name":"2026-2027学年秋季学期","startDate":"2026-09-14","totalWeeks":18,
          "events":[{"date":"2026-10-01","endDate":"2026-10-07","label":"国庆节假期","tag":"holiday"}]}]}
        """
        let data = try XCTUnwrap(AcademicCalendarData.from(jsonString: json))
        XCTAssertEqual(data.semesters.count, 1)
        XCTAssertEqual(data.semesters[0].events[0].label, "国庆节假期")
        XCTAssertTrue(data.semesters[0].events[0].isActive(on: ScheduleConfig.parseDate("2026-10-03")!))
    }

    // MARK: - DatabaseService

    func testDatabaseCrud() async throws {
        let service = DatabaseService()
        let tmp = NSTemporaryDirectory() + "test-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try await service.open(atPath: tmp)

        // 新安装：无课表，currentScheduleId 为空
        let empty = await service.getAllSchedules()
        XCTAssertTrue(empty.isEmpty)
        let currentNil = await service.getScheduleConfig()
        XCTAssertNil(currentNil)

        // 建两个课表
        var s1 = ScheduleConfig()
        s1.id = "s1"
        s1.semesterName = "学期一"
        try await service.addSchedule(s1)
        var s2 = ScheduleConfig()
        s2.id = "s2"
        try await service.addSchedule(s2)

        try await service.switchSchedule(id: "s1")
        let currentId = await service.currentScheduleId
        XCTAssertEqual(currentId, "s1")

        // 加课程
        let course = Course(
            id: Course.generateId(), name: "高数(1)", teacher: "张三", location: "一教B101",
            campus: "江安校区", startWeek: 1, endWeek: 16, dayOfWeek: 1,
            startSection: 1, endSection: 2, colorValue: 0xFF2196F3, weekType: .every
        )
        try await service.addCourse(course)
        var courses = await service.getCourses()
        XCTAssertEqual(courses.count, 1)
        XCTAssertEqual(courses[0].campus, "江安校区")

        // 冲突检测
        let conflicting = course.with(id: Course.generateId())
        let hasConflict = await service.hasConflict(conflicting)
        XCTAssertTrue(hasConflict)
        // excludeId（更新自身不冲突）
        let selfConflict = await service.hasConflict(courses[0], excludeId: courses[0].id)
        XCTAssertFalse(selfConflict)

        // 更新课程
        var updated = courses[0]
        updated.location = "二教C202"
        try await service.updateCourse(updated)
        courses = await service.getCourses()
        XCTAssertEqual(courses[0].location, "二教C202")

        // 整表替换
        try await service.replaceScheduleCourses(scheduleId: "s1", courses: [course, course.with(id: "x2")])
        courses = await service.getCourses()
        XCTAssertEqual(courses.count, 2)

        // 切换课表 → 当前课程缓存切换
        try await service.switchSchedule(id: "s2")
        courses = await service.getCourses()
        XCTAssertTrue(courses.isEmpty)
        // 跨课表读取
        let cross = try await service.getCoursesAsync(scheduleId: "s1")
        XCTAssertEqual(cross.count, 2)

        // 删除当前课表 → 自动切到剩余第一个
        try await service.deleteSchedule(id: "s2")
        let afterDelete = await service.currentScheduleId
        XCTAssertEqual(afterDelete, "s1")

        // 清空
        try await service.clearAllCourseData()
        let afterClear = await service.getAllSchedules()
        XCTAssertTrue(afterClear.isEmpty)
    }

    func testBalanceRecords() async throws {
        let service = DatabaseService()
        let tmp = NSTemporaryDirectory() + "test-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try await service.open(atPath: tmp)

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        try await service.insertBalanceRecord(BalanceRecord(
            id: nil, roomKey: "room1", balanceType: 0, timestamp: now - 1000, balance: 12.5, price: 0.55))
        try await service.insertBalanceRecord(BalanceRecord(
            id: nil, roomKey: "room1", balanceType: 0, timestamp: now, balance: 11.8, price: 0.55))
        try await service.insertBalanceRecord(BalanceRecord(
            id: nil, roomKey: "room2", balanceType: 0, timestamp: now, balance: 5.0, price: 0.55))

        let room1 = try await service.getBalanceRecords(roomKey: "room1", balanceType: 0)
        XCTAssertEqual(room1.count, 2)
        XCTAssertEqual(room1[0].balance, 12.5)  // ASC 排序

        let since = try await service.getBalanceRecords(roomKey: "room1", balanceType: 0, since: now - 500)
        XCTAssertEqual(since.count, 1)

        // 同步读（电费页首帧）与异步读同一结果
        XCTAssertEqual(service.balanceRecordsNow(roomKey: "room1", balanceType: 0), room1)
        XCTAssertTrue(DatabaseService().balanceRecordsNow(roomKey: "room1", balanceType: 0).isEmpty)  // 未打开

        // 最新一条按房间与类型隔离（主页余额卡）
        let latest = try await service.getLatestBalanceRecord(roomKey: "room1", balanceType: 0)
        XCTAssertEqual(latest?.balance, 11.8)
        let otherType = try await service.getLatestBalanceRecord(roomKey: "room1", balanceType: 1)
        XCTAssertNil(otherType)

        try await service.deleteBalanceRecordsBefore(threshold: now - 500)
        let afterDelete = try await service.getBalanceRecords(roomKey: "room1", balanceType: 0)
        XCTAssertEqual(afterDelete.count, 1)

        try await service.deleteBalanceRecordsByRoom(roomKey: "room1")
        let afterRoomDelete = try await service.getBalanceRecords(roomKey: "room1", balanceType: 0)
        XCTAssertTrue(afterRoomDelete.isEmpty)
    }
}

// MARK: - 测试辅助

extension Course {
    func with(id: String) -> Course {
        var copy = self
        copy.id = id
        return copy
    }
}
