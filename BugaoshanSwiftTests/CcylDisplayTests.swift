import XCTest
@testable import BugaoshanSwift

/// 二课展示口径：真实响应字段、活动阶段与报名入口、已报名分组、逐页拉全、成绩单汇总、
/// 地点/时间文案（字段形态取自 2026-10 线上实测响应，已去掉个人信息）
final class CcylDisplayTests: XCTestCase {

    private func bj(_ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, year: Int = 2026) -> Date {
        BeijingTime.date(year: year, month: mo, day: d, hour: h, minute: mi)
    }

    /// 系列下的活动 / list-mine / get-detail 的活动形态（星级、级别叫 activityStar / activityLevel）
    private func session(
        id: String = "a1",
        status: String = "A03",
        start: String = "2026-10-25 18:30:00",
        end: String = "2026-10-25 23:00:00",
        enrollStart: String = "2026-10-20 09:38:00",
        enrollEnd: String = "2026-10-25 23:00:00"
    ) -> CyclActivity {
        CyclActivity.fromJson([
            "activityId": id,
            "activityLibraryId": "lib",
            "activityName": "诗美·中国合唱导赏音乐会",
            "classHour": 2.0,
            "activityLevel": "A2",
            "activityStar": "A04",
            "startTime": start,
            "endTime": end,
            "enrollStartTime": enrollStart,
            "enrollEndTime": enrollEnd,
            "quota": 200,
            "isSignIn": "1",
            "isSignOut": "1",
            "activityAddress": "四川省成都市双流区川大路一段30号(川大江安校区地铁站A口步行430米)",
            "activityLon": "104.006141",
            "activityLat": "30.559131",
            "status": status,
            "statusName": status == "A05" ? "已结束" : "报名中",
            "activityTargetName": "全体学生",
        ])
    }

    // MARK: - 字段解析

    func testSessionReadsActivityStarAndLevel() {
        let a = session()
        XCTAssertEqual(a.star, "A04")
        XCTAssertEqual(a.level, "A2")
        XCTAssertEqual(a.starCount, 4)
        XCTAssertEqual(a.coordinate?.lat ?? 0, 30.559131, accuracy: 1e-6)
        XCTAssertEqual(a.displayName, "诗美·中国合唱导赏音乐会")
    }

    func testSeriesKeepsStarAndDoingFlags() {
        // list-activity-library：star/level 原名，doing/subscribed 为布尔，无 activityId
        let lib = CyclActivity.fromJson([
            "activityLibraryId": "ae31",
            "name": "诗美·中国合唱导赏音乐会",
            "level": "A2",
            "star": "A04",
            "quality": ["PRETTY"],
            "classHour": 2.0,
            "levelName": "校级",
            "starName": "四星级",
            "doing": true,
            "subscribed": false,
        ])
        XCTAssertNil(lib.activityId)
        XCTAssertEqual(lib.id, "ae31")
        XCTAssertEqual(lib.starCount, 4)
        XCTAssertTrue(lib.doing)
        XCTAssertEqual(CcylQuality.first(of: lib.quality), .pretty)
    }

    func testDictUsesValueAndCreditKeepsActivityId() {
        // 字典项实测 {name, value}，code 恒为 null
        let dict = CyclDict.fromJson(["name": "理想信念", "value": "S01", "code": NSNull()])
        XCTAssertEqual(dict.code, "S01")
        let credit = CyclCredit.fromJson([
            "creditId": "c1", "activityId": "21d9", "activityName": "缤纷川大", "classHour": 3.0,
            "scoreType": "S09", "scoreTypeName": "身心健康", "creditStatus": "C0", "creditStatusName": "发放",
            "createTime": "2026-09-18 16:53:52",
        ])
        XCTAssertEqual(credit.activityId, "21d9")
    }

    func testStarCodeParsing() {
        XCTAssertEqual(CcylStarRating.parse(starName: nil, raw: "A03"), 3)
        XCTAssertEqual(CcylStarRating.parse(starName: nil, raw: "A05"), 5)
        XCTAssertNil(CcylStarRating.parse(starName: nil, raw: "A09"))
        XCTAssertNil(CcylStarRating.parse(starName: nil, raw: "A1"))
    }

    // MARK: - 阶段与报名入口

    func testPhaseFollowsTimeWindows() {
        let a = session()
        XCTAssertEqual(CcylPhase.of(a, now: bj(10, 19, 12)), .notOpen)
        XCTAssertEqual(CcylPhase.of(a, now: bj(10, 23, 11)), .enrolling)
        XCTAssertEqual(CcylPhase.of(a, now: bj(10, 25, 19)), .ongoing)
        XCTAssertEqual(CcylPhase.of(a, now: bj(10, 26, 0)), .ended)
        // 报名先截止、活动还没开始
        let early = session(enrollEnd: "2026-10-24 12:00:00")
        XCTAssertEqual(CcylPhase.of(early, now: bj(10, 24, 20)), .closed)
    }

    func testPhaseStatusCodes() {
        // A05：组织方点了结束，时间没到也算结束
        XCTAssertEqual(CcylPhase.of(session(status: "A05"), now: bj(10, 23)), .ended)
        // A04：组织方提前点了开始
        XCTAssertEqual(CcylPhase.of(session(status: "A04"), now: bj(10, 24)), .ongoing)
        // 状态码滞后（仍是 A03），时间已过按时间算
        XCTAssertEqual(CcylPhase.of(session(status: "A03"), now: bj(11, 1)), .ended)
        // 未收录的状态码原样显示
        var odd = session(status: "A06")
        odd.statusName = "已取消"
        XCTAssertEqual(CcylPhase.of(odd, now: bj(10, 23)), .other("已取消"))
    }

    func testSignUpState() {
        let a = session()
        XCTAssertEqual(CcylSignUpState.of(a, signedUp: false, now: bj(10, 23)), .available)
        XCTAssertEqual(CcylSignUpState.of(a, signedUp: true, now: bj(10, 23)), .hidden)
        XCTAssertEqual(CcylSignUpState.of(a, signedUp: false, now: bj(10, 19)), .notStarted(bj(10, 20, 9, 38)))
        let early = session(enrollEnd: "2026-10-24 12:00:00")
        XCTAssertEqual(CcylSignUpState.of(early, signedUp: false, now: bj(10, 24, 20)), .closed)
        XCTAssertEqual(CcylSignUpState.of(a, signedUp: false, now: bj(10, 26)), .hidden)
        XCTAssertEqual(CcylSignUpState.of(session(status: "A05"), signedUp: false, now: bj(10, 23)), .hidden)

        XCTAssertTrue(CcylSignUpState.canCancel(a, signedUp: true, now: bj(10, 23)))
        XCTAssertFalse(CcylSignUpState.canCancel(a, signedUp: false, now: bj(10, 23)))
        XCTAssertFalse(CcylSignUpState.canCancel(a, signedUp: true, now: bj(10, 26)))
        XCTAssertFalse(CcylSignUpState.canCancel(session(status: "A05"), signedUp: true, now: bj(10, 23)))
    }

    // MARK: - 已报名分组

    func testMineGroupingOrderAndDedup() {
        let now = bj(10, 23, 12)
        let ended1 = session(id: "e1", status: "A05", start: "2026-06-05 13:50:00", end: "2026-06-05 16:30:00")
        let ended2 = session(id: "e2", status: "A05", start: "2026-10-18 13:30:00", end: "2026-10-18 17:00:00")
        let upcomingLate = session(id: "u2", start: "2026-11-02 18:00:00", end: "2026-11-02 20:00:00",
                                   enrollEnd: "2026-11-02 18:00:00")
        let upcomingSoon = session(id: "u1")
        let ongoing = session(id: "o1", start: "2026-10-23 08:00:00", end: "2026-10-23 18:00:00")
        // 服务端顺序无规律，且翻页可能重复
        let groups = CcylSessionOrder.grouped([ended1, upcomingLate, ended2, ongoing, upcomingSoon, ended1], now: now)
        XCTAssertEqual(groups.map(\.group), [.ongoing, .upcoming, .ended])
        XCTAssertEqual(groups[0].activities.map(\.id), ["o1"])
        XCTAssertEqual(groups[1].activities.map(\.id), ["u1", "u2"])
        XCTAssertEqual(groups[2].activities.map(\.id), ["e2", "e1"])
        XCTAssertEqual(CcylSessionOrder.sorted([ended1, upcomingSoon], now: now).map(\.id), ["u1", "e1"])
    }

    // MARK: - 逐页拉全

    func testFetchAllStopsAtShortPage() async throws {
        let pages: [Int: [Int]] = [1: Array(0..<10), 2: Array(10..<20), 3: [20, 21]]
        let all = try await CcylPaging.fetchAll { page in pages[page] ?? [] }
        XCTAssertEqual(all.count, 22)

        let exact = try await CcylPaging.fetchAll { page in page == 1 ? Array(0..<10) : [] }
        XCTAssertEqual(exact.count, 10)

        let capped = try await CcylPaging.fetchAll(maxPages: 3) { _ in Array(0..<10) }
        XCTAssertEqual(capped.count, 30)
    }

    // MARK: - 成绩单汇总

    private func credit(_ id: String, _ hours: Double, _ type: String, _ time: String, status: String = "C0") -> CyclCredit {
        CyclCredit.fromJson([
            "creditId": id, "activityId": "act-\(id)", "activityName": id, "classHour": hours,
            "scoreTypeName": type, "creditStatus": status, "creditStatusName": status == "C0" ? "发放" : "审核中",
            "createTime": time,
        ])
    }

    func testCreditSummary() {
        let credits = [
            credit("a", 2, "理想信念", "2026-10-18 16:56:34"),
            credit("b", 5, "团队协作", "2026-10-18 11:35:41"),
            credit("c", 5, "团队协作", "2026-09-01 08:00:00"),
            credit("d", 3, "身心健康", "2026-03-27 19:17:57"),
            credit("e", 5, "创新创业", "2025-12-14 18:38:32"),
            credit("f", 4, "沟通表达", "2026-10-20 10:00:00", status: "C1"),
            credit("a", 2, "理想信念", "2026-10-18 16:56:34"),
        ]
        let summary = CcylCreditSummary(credits)
        // 去重、只计已发放
        XCTAssertEqual(summary.total, 20)
        XCTAssertEqual(summary.countedRecords, 5)
        XCTAssertTrue(summary.hasUncounted)
        XCTAssertEqual(summary.byType.map(\.name), ["团队协作", "创新创业", "身心健康", "理想信念"])
        XCTAssertEqual(summary.byType.first?.hours, 10)
        // 9 月起算新学年，学年倒序，组内时间倒序
        XCTAssertEqual(summary.years.map(\.startYear), [2026, 2025])
        XCTAssertEqual(summary.years[0].credits.map(\.id), ["f", "a", "b", "c"])
        XCTAssertEqual(summary.years[0].hours, 12)
        XCTAssertEqual(summary.years[1].credits.map(\.id), ["d", "e"])
        XCTAssertEqual(summary.years[1].hours, 8)

        XCTAssertEqual(CcylCreditSummary.academicYear(of: "2026-08-31 23:00:00"), 2025)
        XCTAssertEqual(CcylCreditSummary.academicYear(of: "2026-09-01 00:00:00"), 2026)
        XCTAssertNil(CcylCreditSummary.academicYear(of: ""))
    }

    // MARK: - 文案

    func testShortAddress() {
        XCTAssertEqual(CcylAddress.short("四川省成都市双流区川大路二段四川大学(江安校区)"), "川大路二段四川大学(江安校区)")
        XCTAssertEqual(CcylAddress.short("四川省成都市双流区西航港街道川大路二段2号四川大学江安校区"), "西航港街道川大路二段2号四川大学江安校区")
        XCTAssertEqual(CcylAddress.short("成都市武侯区一环路南一段24号"), "一环路南一段24号")
        // 没有省市前缀的不动，「江安校区」不能当成区名
        XCTAssertEqual(CcylAddress.short("江安校区一教B座"), "江安校区一教B座")
        XCTAssertEqual(CcylAddress.short("四川大学江安校区白石桥与江安河旁"), "四川大学江安校区白石桥与江安河旁")
        // 区县后面没有内容时保留区县名
        XCTAssertEqual(CcylAddress.short("四川省成都市双流区"), "双流区")
    }

    func testFriendlyTimeText() {
        let zh = Locale(identifier: "zh_Hans_CN")
        let now = bj(10, 23)
        XCTAssertEqual(CcylTimeDisplay.friendly("2026-10-25 18:30:00", "2026-10-25 23:00:00", now: now, locale: zh),
                       "10月25日 周日 18:30–23:00")
        XCTAssertEqual(CcylTimeDisplay.friendly("2026-10-17 08:00:00", "2026-10-18 23:50:00", now: now, locale: zh),
                       "10月17日 08:00 – 10月18日 23:50")
        // 不在今年带年份
        XCTAssertEqual(CcylTimeDisplay.friendly("2025-12-12 19:00:00", "2025-12-12 21:00:00", now: now, locale: zh),
                       "2025年12月12日 周五 19:00–21:00")
        // 解析失败回退原文
        XCTAssertEqual(CcylTimeDisplay.friendly(nil, nil, now: now, locale: zh), "—")

        XCTAssertEqual(CcylTimeDisplay.rowLine("2026-10-25 18:30:00", "2026-10-25 23:00:00", now: now, locale: zh),
                       "周日 18:30–23:00")
        XCTAssertEqual(CcylTimeDisplay.rowLine("2026-10-17 08:00:00", "2026-10-18 23:50:00", now: now, locale: zh),
                       "周六 08:00 – 10月18日 23:50")
        XCTAssertEqual(CcylTimeDisplay.rowLine("2025-12-12 19:00:00", "2025-12-12 21:00:00", now: now, locale: zh),
                       "2025年 周五 19:00–21:00")

        let en = Locale(identifier: "en_US")
        XCTAssertEqual(CcylTimeDisplay.friendly("2026-10-25 18:30:00", "2026-10-25 23:00:00", now: now, locale: en),
                       "Sun, Oct 25 18:30–23:00")
    }
}
