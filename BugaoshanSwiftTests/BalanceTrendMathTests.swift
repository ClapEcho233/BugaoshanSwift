import XCTest
@testable import BugaoshanSwift

/// 电费趋势图纯函数测试（模拟数据：云端每小时采样、一年期长期使用）
final class BalanceTrendMathTests: XCTestCase {

    private func record(
        _ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0,
        balance: Double, price: Double = 0.55
    ) -> BalanceRecord {
        BalanceRecord(
            id: nil,
            roomKey: "test_room",
            balanceType: 1,
            timestamp: Int64(BeijingTime.date(year: y, month: mo, day: d, hour: h, minute: mi).timeIntervalSince1970 * 1000),
            balance: balance,
            price: price
        )
    }

    // MARK: - 全量采样绘图（不做日聚合）

    func testRecordsKeepEverySampleWithinDay() {
        // 云端每小时采样 10 天 → 近 7 天范围保留全部 7 × 24 条，而非每日 1 条
        var history: [BalanceRecord] = []
        for day in 19...28 {
            for hour in 0..<24 {
                history.append(record(2026, 9, day, hour, balance: 300 - Double(history.count) * 0.1))
            }
        }
        let now = BeijingTime.date(year: 2026, month: 9, day: 28, hour: 12)
        let week = BalanceTrendMath.presetInterval(days: 7, now: now)
        let inRange = BalanceTrendMath.records(history, in: week)
        XCTAssertEqual(inRange.count, 7 * 24)
        XCTAssertEqual(inRange.first?.timestamp, record(2026, 9, 22, 0, balance: 0).timestamp)
        XCTAssertEqual(inRange.last?.timestamp, record(2026, 9, 28, 23, balance: 0).timestamp)
    }

    func testPlotPointsSlopeDropFromPlateauStart() {
        // 截图场景：9-28 起每小时 221.40，9-30 07:00 扣到 220.80，之后保持
        var history: [BalanceRecord] = []
        for day in 28...30 {
            for hour in 0..<24 {
                let isAfterDrop = day == 30 && hour >= 7
                history.append(record(2026, 9, day, hour, balance: isAfterDrop ? 220.80 : 221.40))
            }
        }
        let points = BalanceTrendMath.plotPoints(history)
        // 平台起点直连扣费点（斜线而非断崖），末段平台保留首尾
        XCTAssertEqual(points.map(\.timestamp), [
            record(2026, 9, 28, 0, balance: 0).timestamp,
            record(2026, 9, 30, 7, balance: 0).timestamp,
            record(2026, 9, 30, 23, balance: 0).timestamp,
        ])
        XCTAssertEqual(points.map(\.balance), [221.40, 220.80, 220.80])
        // 压缩不影响期间用量
        XCTAssertEqual(
            try XCTUnwrap(BalanceTrendMath.consumption(of: points)),
            try XCTUnwrap(BalanceTrendMath.consumption(of: history)),
            accuracy: 1e-9
        )
    }

    func testPlotPointsKeepRechargeMoment() {
        let history = [
            record(2026, 9, 1, 8, balance: 50),
            record(2026, 9, 1, 9, balance: 50),
            record(2026, 9, 1, 10, balance: 50),   // 充值前的平台终点：保留，跳变落在真实时刻
            record(2026, 9, 1, 11, balance: 150),
            record(2026, 9, 1, 12, balance: 150),
            record(2026, 9, 1, 13, balance: 149.4),
        ]
        XCTAssertEqual(BalanceTrendMath.plotPoints(history).map(\.balance), [50, 50, 150, 149.4])
        XCTAssertEqual(BalanceTrendMath.plotPoints(history)[1].timestamp, history[2].timestamp)
    }

    func testPlotPointsKeepEveryChangingSample() {
        // 每小时都在扣费（开空调）：原样返回，日内细节不丢
        let falling = (0..<24).map { record(2026, 9, 20, $0, balance: 100 - Double($0) * 0.6) }
        XCTAssertEqual(BalanceTrendMath.plotPoints(falling), falling)
        // 浮点误差内视为同值；不足 3 条原样返回
        let noisy = [
            record(2026, 9, 20, 1, balance: 10),
            record(2026, 9, 20, 2, balance: 10.000_000_1),
            record(2026, 9, 20, 3, balance: 9.4),
        ]
        XCTAssertEqual(BalanceTrendMath.plotPoints(noisy).map(\.balance), [10, 9.4])
        XCTAssertEqual(BalanceTrendMath.plotPoints(Array(falling.prefix(2))).count, 2)
        XCTAssertTrue(BalanceTrendMath.plotPoints([]).isEmpty)
    }

    func testConsumptionSumsDropsAcrossRecharge() {
        let records = [
            record(2026, 9, 1, 8, balance: 50),
            record(2026, 9, 1, 22, balance: 40),
            record(2026, 9, 2, 9, balance: 100),   // 充值：上升区间不计
            record(2026, 9, 2, 23, balance: 90),
            record(2026, 9, 3, 7, balance: 80),
        ]
        // 10 + 10 + 10；首尾差值口径下此时余额上升，只能显示「—」
        XCTAssertEqual(try XCTUnwrap(BalanceTrendMath.consumption(of: records)), 30, accuracy: 1e-9)
    }

    func testConsumptionEdgeCases() {
        let falling = [
            record(2026, 9, 1, 8, balance: 100),
            record(2026, 9, 1, 9, balance: 99.5),
            record(2026, 9, 1, 10, balance: 98),
        ]
        XCTAssertEqual(try XCTUnwrap(BalanceTrendMath.consumption(of: falling)), 2, accuracy: 1e-9)
        // 余额不变：有采样可比，用量为 0 而非未知
        let flat = (0..<13).map { record(2026, 9, 20, 19, 30 + $0, balance: 237.36) }
        XCTAssertEqual(BalanceTrendMath.consumption(of: flat), 0)
        // 不足 2 条无从比较
        XCTAssertNil(BalanceTrendMath.consumption(of: [falling[0]]))
        XCTAssertNil(BalanceTrendMath.consumption(of: []))
    }

    func testNearestPicksClosestSample() {
        let records = [
            record(2026, 9, 20, 8, 0, balance: 50),
            record(2026, 9, 20, 9, 0, balance: 49),
            record(2026, 9, 20, 12, 0, balance: 47),
        ]
        func nearest(_ h: Int, _ mi: Int) -> Double? {
            BalanceTrendMath.nearest(
                in: records, to: BeijingTime.date(year: 2026, month: 9, day: 20, hour: h, minute: mi)
            )?.balance
        }
        XCTAssertEqual(nearest(9, 0), 49)     // 恰好命中
        XCTAssertEqual(nearest(9, 20), 49)    // 更靠近前一条
        XCTAssertEqual(nearest(11, 0), 47)    // 更靠近后一条
        XCTAssertEqual(nearest(10, 30), 49)   // 等距取较早者
        XCTAssertEqual(nearest(6, 0), 50)     // 早于首条 → 首条
        XCTAssertEqual(nearest(23, 0), 47)    // 晚于末条 → 末条
        XCTAssertNil(BalanceTrendMath.nearest(in: [], to: Date()))
    }

    func testNearestMatchesLinearScanOnDenseYear() {
        // 一年每小时一条（8760 条）：二分结果与线性最小距离一致
        let base = BeijingTime.date(year: 2025, month: 9, day: 29)
        let records = (0..<(365 * 24)).map { i in
            BalanceRecord(
                id: nil, roomKey: "test_room", balanceType: 1,
                timestamp: Int64((base.timeIntervalSince1970 + Double(i) * 3600) * 1000),
                balance: 200 - Double(i) * 0.01, price: 0.55
            )
        }
        for offset in stride(from: -7200.0, through: 366 * 24 * 3600, by: 86_413) {
            let date = base.addingTimeInterval(offset)
            let linear = records.min {
                abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
            }
            XCTAssertEqual(BalanceTrendMath.nearest(in: records, to: date)?.timestamp, linear?.timestamp)
        }
    }

    // MARK: - 用户所选时间范围

    func testPresetIntervalCoversLastNBeijingDaysIncludingToday() {
        // 北京 9-28 01:00（UTC 9-27 17:00）→ 近 7 天 = 9-22 00:00 ~ 9-29 00:00
        let now = BeijingTime.date(year: 2026, month: 9, day: 28, hour: 1)
        let interval = BalanceTrendMath.presetInterval(days: 7, now: now)
        XCTAssertEqual(interval.start, BeijingTime.date(year: 2026, month: 9, day: 22))
        XCTAssertEqual(interval.end, BeijingTime.date(year: 2026, month: 9, day: 29))
        // 同一天内任意时刻求值结果一致（onChange 不会被反复触发）
        let later = BeijingTime.date(year: 2026, month: 9, day: 28, hour: 23, minute: 59)
        XCTAssertEqual(BalanceTrendMath.presetInterval(days: 7, now: later), interval)
    }

    func testRecordsInIntervalIsHalfOpen() {
        // 全量历史在内存中按范围筛选：含起点 00:00，不含终点 00:00
        let history = [
            record(2026, 9, 21, 23, 59, balance: 60),
            record(2026, 9, 22, 0, 0, balance: 55),
            record(2026, 9, 25, 12, 0, balance: 50),
            record(2026, 9, 28, 23, 59, balance: 45),
            record(2026, 9, 29, 0, 0, balance: 40),
        ]
        let now = BeijingTime.date(year: 2026, month: 9, day: 28, hour: 1)
        let week = BalanceTrendMath.presetInterval(days: 7, now: now)
        XCTAssertEqual(BalanceTrendMath.records(history, in: week).map(\.balance), [55, 50, 45])
        // 更宽的范围包含更多，保持升序
        let month = BalanceTrendMath.presetInterval(days: 30, now: now)
        XCTAssertEqual(BalanceTrendMath.records(history, in: month).map(\.balance), [60, 55, 50, 45])
        XCTAssertTrue(BalanceTrendMath.records([], in: week).isEmpty)
    }

    func testCustomIntervalUsesPickerDayAndSwapsReversedEnds() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        // 设备在纽约：选择器上的 9-01 / 9-03 仍按北京日历日解释
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 1, hour: 22))!
        let end = cal.date(from: DateComponents(year: 2026, month: 9, day: 3, hour: 1))!
        let interval = BalanceTrendMath.customInterval(from: start, to: end, calendar: cal)
        XCTAssertEqual(interval.start, BeijingTime.date(year: 2026, month: 9, day: 1))
        XCTAssertEqual(interval.end, BeijingTime.date(year: 2026, month: 9, day: 4))
        // 起止颠倒自动对调
        XCTAssertEqual(BalanceTrendMath.customInterval(from: end, to: start, calendar: cal), interval)
        // 单日范围 = 一整天
        let single = BalanceTrendMath.customInterval(from: start, to: start, calendar: cal)
        XCTAssertEqual(single.duration, 24 * 3600)
    }

    func testAxisDatesInRangeAreInteriorDayBoundaries() {
        let base = BeijingTime.date(year: 2026, month: 9, day: 22)
        func interval(days: Int) -> DateInterval {
            DateInterval(start: base, duration: Double(days) * 24 * 3600)
        }
        func dayOffsets(_ days: Int) -> [Int] {
            BalanceTrendMath.axisDates(in: interval(days: days)).map {
                Int($0.timeIntervalSince(base) / (24 * 3600))
            }
        }
        XCTAssertEqual(dayOffsets(7), [2, 4, 6])
        XCTAssertEqual(dayOffsets(30), [8, 16, 24])
        XCTAssertEqual(dayOffsets(90), [23, 46, 69])
        XCTAssertEqual(dayOffsets(2), [1])
        // 刻度落在北京日界
        XCTAssertTrue(BalanceTrendMath.axisDates(in: interval(days: 30)).allSatisfy {
            BeijingTime.format($0, pattern: "HH:mm") == "00:00"
        })
        // 单日范围：6/12/18 点
        let single = BalanceTrendMath.axisDates(in: interval(days: 1))
        XCTAssertEqual(single.map { BeijingTime.format($0, pattern: "HH:mm") }, ["06:00", "12:00", "18:00"])
    }

    func testAxisDatesAreInteriorAndEvenlySpaced() {
        // 刻度必须是内部点（首尾各留一个步长），标签居中后不超出边界
        let first = BeijingTime.date(year: 2026, month: 9, day: 20, hour: 19, minute: 36)
        let last = first.addingTimeInterval(7 * 60)
        let dates = BalanceTrendMath.axisDates(from: first, to: last)
        XCTAssertEqual(dates.count, 3)
        XCTAssertTrue(dates.allSatisfy { $0 > first && $0 < last })
        let stride = dates[1].timeIntervalSince(dates[0])
        XCTAssertEqual(dates[2].timeIntervalSince(dates[1]), stride, accuracy: 0.5)
        XCTAssertEqual(dates[0].timeIntervalSince(first), stride, accuracy: 0.5)
        XCTAssertTrue(BalanceTrendMath.axisDates(from: first, to: first).isEmpty)
    }

    func testYDomainHugsDataInsteadOfZero() {
        // 同值（截图场景 221.39）：上下各垫 1 再留 10% → 不从 0 起
        let flat = BalanceTrendMath.yDomain(for: [221.39, 221.39])
        XCTAssertEqual(flat.lowerBound, 220.19, accuracy: 1e-9)
        XCTAssertEqual(flat.upperBound, 222.59, accuracy: 1e-9)
        // 一般情况：两侧各留跨度的 10%
        let range = BalanceTrendMath.yDomain(for: [80, 100, 90])
        XCTAssertEqual(range.lowerBound, 78, accuracy: 1e-9)
        XCTAssertEqual(range.upperBound, 102, accuracy: 1e-9)
        // 余额接近 0 时下界不为负
        XCTAssertEqual(BalanceTrendMath.yDomain(for: [0.5, 10]).lowerBound, 0)
    }

    func testAxisPatternAdaptsToSpan() {
        XCTAssertEqual(BalanceTrendMath.axisPattern(span: 7 * 60), "HH:mm")
        XCTAssertEqual(BalanceTrendMath.axisPattern(span: 23 * 3600 + 59 * 60), "HH:mm")
        // 单日范围（恰好 24 小时）仍显示时刻
        XCTAssertEqual(BalanceTrendMath.axisPattern(span: 24 * 3600), "HH:mm")
        XCTAssertEqual(BalanceTrendMath.axisPattern(span: 2 * 24 * 3600), "MM-dd")
        XCTAssertEqual(BalanceTrendMath.axisPattern(span: 365 * 24 * 3600), "MM-dd")
    }
}
