import Foundation
import XCTest
@testable import BugaoshanSwift

/// 主页：学期状态、今日课程与主视觉编排、余额、校历提示、近期考试、考表缓存与 dock 迁移
final class HomeTests: XCTestCase {

    private func bj(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        BeijingTime.date(year: y, month: mo, day: d, hour: h, minute: mi)
    }

    private func day(_ s: String) -> Date {
        ScheduleConfig.parseDate(s)!
    }

    /// 2026 秋：08-31 周一开学
    private var mondayStart: ScheduleConfig {
        var c = ScheduleConfig()
        c.semesterStartDate = day("2026-08-31")
        c.totalWeeks = 20
        c.timeSlots = ScheduleConfig.jiangAnTimeSlots
        return c
    }

    /// 2026 春：03-08 周日开学（教务周以周日为首日）
    private var sundayStart: ScheduleConfig {
        var c = ScheduleConfig()
        c.semesterStartDate = day("2026-03-08")
        c.totalWeeks = 19
        return c
    }

    private func exam(_ name: String, _ date: String, _ range: String) -> ExamInfo {
        ExamInfo(courseName: name, week: "", date: date, weekday: "", timeRange: range,
                 location: "", seatNumber: "未知", ticketNumber: "", tip: "无")
    }

    // MARK: - 学期状态（教学周归属见 DataLayerTests 的 ScheduleConfig.teachingWeek 用例）

    func testTermStatus() {
        let config = mondayStart
        XCTAssertEqual(HomeSchedule.status(on: bj(2026, 10, 14, 9), config: config), .inTerm(week: 7, totalWeeks: 20))
        XCTAssertEqual(HomeSchedule.status(on: bj(2026, 8, 28, 9), config: config), .beforeTerm(daysUntilStart: 3))
        // 第 20 周止于 2027-01-16（周六）；之后放假，下学期 02-28 开学
        let calendar = AcademicCalendarData(semesters: [
            AcademicCalendarSemester(name: "2026-2027学年春季学期", startDate: day("2027-02-28")),
        ])
        XCTAssertEqual(
            HomeSchedule.status(on: bj(2027, 1, 16, 20), config: config, calendar: calendar),
            .inTerm(week: 20, totalWeeks: 20))
        // 末周周日 01-17 起即学期后，与学期末日（semesterEndDate = 01-16）同一边界
        XCTAssertEqual(ScheduleConfig.formatDate(config.semesterEndDate), "2027-01-16")
        XCTAssertEqual(
            HomeSchedule.status(on: bj(2027, 1, 17, 9), config: config, calendar: calendar),
            .afterTerm(daysUntilNextTerm: 42))
        XCTAssertEqual(
            HomeSchedule.status(on: bj(2027, 1, 18, 9), config: config, calendar: calendar),
            .afterTerm(daysUntilNextTerm: 41))
        XCTAssertEqual(HomeSchedule.status(on: bj(2027, 1, 18, 9), config: config), .afterTerm(daysUntilNextTerm: nil))
    }

    func testCalendarConfigFallsBackToNextSemester() {
        let calendar = AcademicCalendarData(semesters: [
            AcademicCalendarSemester(name: "秋", startDate: day("2026-08-31"), totalWeeks: 20),
            AcademicCalendarSemester(name: "春", startDate: day("2027-02-28"), totalWeeks: 20),
        ])
        XCTAssertEqual(HomeSchedule.calendarConfig(calendar, on: bj(2026, 10, 14))?.semesterName, "秋")
        XCTAssertEqual(HomeSchedule.calendarConfig(calendar, on: bj(2027, 2, 1))?.semesterName, "春")
        XCTAssertNil(HomeSchedule.calendarConfig(calendar, on: bj(2027, 9, 1)))
    }

    // MARK: - 今日课程

    func testTodayEntriesAndPhases() {
        let config = mondayStart
        let courses = [
            Course(id: "a", name: "高等数学", location: "一教A101", startWeek: 1, endWeek: 16,
                   dayOfWeek: 3, startSection: 3, endSection: 4),
            Course(id: "b", name: "大学英语", startWeek: 1, endWeek: 16,
                   dayOfWeek: 3, startSection: 1, endSection: 2, weekType: .odd),
            Course(id: "c", name: "体育", startWeek: 1, endWeek: 16,
                   dayOfWeek: 3, startSection: 5, endSection: 6, weekType: .even),
            Course(id: "d", name: "大学物理", startWeek: 1, endWeek: 16,
                   dayOfWeek: 4, startSection: 1, endSection: 2),
        ]
        // 第 7 周（单周）周三：英语、高数；体育双周不上，物理在周四
        let entries = HomeSchedule.entries(on: bj(2026, 10, 14, 9, 30), config: config, courses: courses)
        XCTAssertEqual(entries.map(\.id), ["b", "a"])
        XCTAssertEqual(entries[1].interval.start, bj(2026, 10, 14, 10, 15))
        XCTAssertEqual(entries[1].interval.end, bj(2026, 10, 14, 11, 55))

        let now = bj(2026, 10, 14, 10, 30)
        XCTAssertEqual(entries[0].phase(at: now), .finished)
        XCTAssertEqual(entries[1].phase(at: now), .ongoing)
        XCTAssertEqual(entries[1].progress(at: now), 15.0 / 100.0, accuracy: 1e-9)
        XCTAssertEqual(entries[1].phase(at: bj(2026, 10, 14, 10, 0)), .upcoming)
        XCTAssertEqual(entries[1].phase(at: bj(2026, 10, 14, 11, 55)), .finished)

        // 学期外没有课
        XCTAssertTrue(HomeSchedule.entries(on: bj(2027, 3, 3), config: config, courses: courses).isEmpty)
    }

    // MARK: - 主视觉与「之后」

    private func entry(_ id: String, _ start: (Int, Int), _ end: (Int, Int), day d: Int = 15) -> HomeCourseEntry {
        HomeCourseEntry(
            course: Course(id: id, name: id),
            interval: DateInterval(start: bj(2026, 10, d, start.0, start.1), end: bj(2026, 10, d, end.0, end.1))
        )
    }

    func testAgendaFocusAndLater() {
        let today = [
            entry("数电", (13, 50), (16, 25)),
            entry("游泳", (16, 45), (18, 25)),
            entry("音乐", (19, 20), (21, 55)),
        ]
        let tomorrow = [entry("形策", (13, 50), (15, 30), day: 16), entry("Web", (19, 20), (21, 55), day: 16)]

        // 上课中：首行为当前课，之后是今天其余两节（不混入明天的课）；课间 20 分钟不提示空档
        let ongoing = HomeAgenda(today: today, tomorrow: tomorrow, now: bj(2026, 10, 15, 14, 36))
        XCTAssertEqual(ongoing.focus, .ongoing(today[0]))
        XCTAssertEqual(ongoing.later.map(\.id), ["游泳", "音乐"])
        XCTAssertEqual(HomeAgenda.gaps(in: ongoing.later, after: nil), [nil, 55])

        // 课间：已下课的不再出现，下一节进主视觉
        let between = HomeAgenda(today: today, tomorrow: tomorrow, now: bj(2026, 10, 15, 16, 30))
        XCTAssertEqual(between.focus, .next(today[1]))
        XCTAssertEqual(between.later.map(\.id), ["音乐"])

        // 最后一节上课中：之后为空（卡片写明没有课了），不提前带出明天
        let last = HomeAgenda(today: today, tomorrow: tomorrow, now: bj(2026, 10, 15, 20))
        XCTAssertEqual(last.focus, .ongoing(today[2]))
        XCTAssertTrue(last.later.isEmpty)
        XCTAssertNil(last.tomorrowFirst)

        // 全部上完：今天已上完 + 单独给出明天第一节，明天其余的课不列
        let evening = HomeAgenda(today: today, tomorrow: tomorrow, now: bj(2026, 10, 15, 22))
        XCTAssertEqual(evening.focus, .free(todayHadClasses: true))
        XCTAssertTrue(evening.later.isEmpty)
        XCTAssertEqual(evening.tomorrowFirst, tomorrow[0])

        // 明天也没课：区分「已上完」与「今天没有课」
        let weekend = HomeAgenda(today: today, tomorrow: [], now: bj(2026, 10, 15, 22))
        XCTAssertEqual(weekend.focus, .free(todayHadClasses: true))
        XCTAssertNil(weekend.tomorrowFirst)
        XCTAssertEqual(
            HomeAgenda(today: [], tomorrow: [], now: bj(2026, 10, 15, 9)).focus,
            .free(todayHadClasses: false))
    }

    func testCourseDisplayTextDropsImportNoise() {
        // 导入时拼上的「 (课序号)」与主讲教师星号不展示；手动录入的「(2)」保留
        let imported = Course(name: "数字电子技术基础(II) (01)", teacher: "贺帅佳*")
        XCTAssertEqual(imported.homeDisplayName, "数字电子技术基础(II)")
        XCTAssertEqual(imported.homeDisplayTeacher, "贺帅佳")
        XCTAssertEqual(Course(name: "大学英语(2)").homeDisplayName, "大学英语(2)")
        XCTAssertEqual(Course(teacher: "张三*,李四,王五").homeDisplayTeacher, "张三等")
        XCTAssertEqual(Course(teacher: "").homeDisplayTeacher, "")
    }

    func testAgendaGapsUseLatestEndAcrossOverlaps() {
        // 冲突课：B 落在 A 时段内，C 的空档从 A 下课算起；首节无参照时不提示
        let entries = [
            entry("A", (8, 15), (11, 55)),
            entry("B", (10, 15), (11, 0)),
            entry("C", (14, 0), (15, 40)),
        ]
        XCTAssertEqual(HomeAgenda.gaps(in: entries, after: nil), [nil, nil, 125])
        XCTAssertEqual(HomeAgenda.gaps(in: entries, after: bj(2026, 10, 15, 7)), [75, nil, 125])
    }

    // MARK: - 余额

    func testBalanceItems() {
        XCTAssertEqual(HomeBalanceItem.amount(fromLabel: "52.30"), 52.3)
        XCTAssertEqual(HomeBalanceItem.amount(fromLabel: "12.5元"), 12.5)
        XCTAssertEqual(HomeBalanceItem.amount(fromLabel: "-3.20"), -3.2)
        XCTAssertNil(HomeBalanceItem.amount(fromLabel: "-"))

        let labels = [
            WfwApiService.ProfileLabel(name: "图书借阅量", value: "3"),
            WfwApiService.ProfileLabel(name: "网费余额", value: "0.00"),
            WfwApiService.ProfileLabel(name: "校园卡余额", value: "8.68"),
        ]
        let ac = BalanceRecord(id: nil, roomKey: "r", balanceType: BalanceType.ac, timestamp: 1_000, balance: 179.1, price: 0.5)
        let items = HomeBalanceItem.items(labels: labels, electricity: [BalanceType.ac: ac])
        // 固定顺序（校园卡 → 网费 → 照明 → 空调），缺数据的项不出现
        XCTAssertEqual(items.map(\.kind), [.campusCard, .network, .ac])
        XCTAssertEqual(items.map(\.level), [.low, .depleted, .normal])
        XCTAssertEqual(items[2].updatedAt, ac.date)
        // 网费只在用完时提示；电费 10 度、校园卡 10 元提醒线
        XCTAssertEqual(HomeBalanceItem(kind: .network, amount: 0.5).level, .normal)
        XCTAssertEqual(HomeBalanceItem(kind: .electric, amount: 9.99).level, .low)
        XCTAssertEqual(HomeBalanceItem(kind: .electric, amount: -1).level, .depleted)
        XCTAssertTrue(HomeBalanceItem.items(labels: nil, electricity: [:]).isEmpty)
    }

    func testStoredRoomBindingRequiresV2() {
        let suite = "room-binding-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (key, value) in [
            "balance_room_school_code": "1", "balance_room_reg_code": "2",
            "balance_room_unit_code": "3", "balance_room_no": "101",
            "balance_room_cus_no": "2023141460000", "balance_room_cus_name": "张三",
        ] {
            defaults.set(value, forKey: key)
        }
        // 旧格式（版本 < 2）视为未绑定，与电费页一致
        XCTAssertNil(RoomBinding.stored(in: defaults))
        defaults.set(2, forKey: "balance_binding_version")
        XCTAssertEqual(RoomBinding.stored(in: defaults)?.roomKey, "1_2_3_101")
    }

    // MARK: - 校历提示

    func testCalendarHighlights() {
        let data = AcademicCalendarData(semesters: [
            AcademicCalendarSemester(name: "秋", startDate: day("2026-08-31"), events: [
                AcademicCalendarEvent(date: day("2026-09-25"), label: "中秋节假期", tag: "holiday"),
                AcademicCalendarEvent(date: day("2026-10-01"), endDate: day("2026-10-07"), label: "国庆节假期", tag: "holiday"),
                AcademicCalendarEvent(date: day("2027-01-01"), label: "元旦假期", tag: "holiday"),
                AcademicCalendarEvent(date: day("2027-01-03"), endDate: day("2027-01-16"), label: "期末考试周", tag: "exam"),
            ]),
        ])
        // 国庆第 3 天：进行中、含当天还剩 5 天；其后是元旦
        let during = HomeCalendar.highlights(in: data, now: bj(2026, 10, 3, 15))
        XCTAssertEqual(during.map(\.event.label), ["国庆节假期", "元旦假期"])
        XCTAssertEqual(during[0].daysUntil, 0)
        XCTAssertEqual(during[0].daysLeft, 5)
        XCTAssertNil(during[1].daysLeft)
        XCTAssertEqual(during[1].daysUntil, 90)
        // 末日晚上仍在进行中
        XCTAssertEqual(HomeCalendar.highlights(in: data, now: bj(2026, 10, 7, 20)).first?.daysLeft, 1)

        let later = HomeCalendar.highlights(in: data, now: bj(2026, 10, 14, 9))
        XCTAssertEqual(later.map(\.event.label), ["元旦假期", "期末考试周"])
        XCTAssertEqual(later[0].daysUntil, 79)
    }

    // MARK: - 近期考试

    func testUpcomingExams() {
        let exams = [
            exam("C", "2026-10-22", "14:00-16:00"),
            exam("已考", "2026-10-10", "08:30-10:30"),
            exam("A", "2026-10-14", "08:30-10:30"),
            exam("时间未知", "未知", "未知"),
            exam("B", "2026-10-20", "08:30-10:30"),
        ]
        // 考试中的也算（未结束）
        XCTAssertEqual(HomeExams.upcoming(exams, now: bj(2026, 10, 14, 9)).map(\.exam.courseName), ["A", "B", "C"])
        XCTAssertEqual(HomeExams.upcoming(exams, now: bj(2026, 10, 14, 10, 31)).map(\.exam.courseName), ["B", "C"])
    }

    @MainActor
    func testExamStorePersistsAndIsolatesOwner() async {
        let suite = "exam-store-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = exam("A", "2026-10-20", "08:30-10:30")

        let store = ExamScheduleStore(defaults: defaults)
        XCTAssertTrue(store.needsRefresh())
        await store.refresh(owner: "u1") { return [a] }
        XCTAssertEqual(store.exams, [a])
        XCTAssertFalse(store.needsRefresh())
        // 冷启动从持久化缓存恢复
        XCTAssertEqual(ExamScheduleStore(defaults: defaults).exams, [a])

        // 刷新失败保留旧数据
        await store.refresh(owner: "u1") { throw URLError(.timedOut) }
        XCTAssertEqual(store.exams, [a])
        XCTAssertFalse(store.isRefreshing)

        // 换号：先丢弃上一个账号的数据（即使本次拉取失败）
        await store.refresh(owner: "u2") { throw URLError(.timedOut) }
        XCTAssertTrue(store.exams.isEmpty)
        XCTAssertTrue(ExamScheduleStore(defaults: defaults).exams.isEmpty)

        // 登出清空
        store.update([a], owner: "u2")
        XCTAssertEqual(ExamScheduleStore(defaults: defaults).exams, [a])
        store.clear()
        XCTAssertTrue(store.exams.isEmpty)
        XCTAssertTrue(ExamScheduleStore(defaults: defaults).exams.isEmpty)
    }

    // MARK: - Dock 迁移

    @MainActor
    func testDockMigrationInsertsHomeOnce() {
        let suite = "dock-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["course", "grades", "profile"], forKey: "visible_dock_ids")
        XCTAssertEqual(AppConfig(defaults: defaults).visibleDockIds, ["home", "course", "grades", "profile"])

        // 用户之后移除主页：不会再被加回
        let config = AppConfig(defaults: defaults)
        config.visibleDockIds = ["course", "grades", "profile"]
        XCTAssertEqual(AppConfig(defaults: defaults).visibleDockIds, ["course", "grades", "profile"])

        // 全新安装：默认含主页且在首位
        let freshSuite = "dock-fresh-\(UUID().uuidString)"
        let fresh = UserDefaults(suiteName: freshSuite)!
        defer { fresh.removePersistentDomain(forName: freshSuite) }
        XCTAssertEqual(AppConfig(defaults: fresh).visibleDockIds, AppConfig.defaultVisibleDockIds)
        XCTAssertEqual(AppConfig.defaultVisibleDockIds.first, "home")
    }
}
