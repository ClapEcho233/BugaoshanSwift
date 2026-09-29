import Foundation

/// 趋势时间范围（对应 Flutter BalanceTrendTimeRange），由用户选择，
/// 图表横轴固定为所选范围，不随数据自动缩放。
enum BalanceTrendRange: Hashable, CaseIterable {
    case days7, days30, days90, custom
}

/// 电费余额趋势纯函数工具。
/// 对应 Flutter 版 BalanceTrendCalculator 的绘图规则：
/// 按北京日历日（UTC+8）聚合，每日取最后一条采样作为日代表点绘图，
/// 长期使用时图表最多 365 点（DB 保留一年），保证可读性。
enum BalanceTrendMath {

    /// 按北京日历日聚合：同一日取最后一条作为日代表点（按时间升序返回）。
    /// 未排序输入亦正确（以时间戳比较，不依赖输入顺序）。
    static func dailyPoints(from records: [BalanceRecord]) -> [BalanceRecord] {
        var byDay: [Date: BalanceRecord] = [:]
        for record in records {
            let day = BeijingTime.dayBucket(of: record.date)
            if let existing = byDay[day], existing.timestamp >= record.timestamp {
                continue
            }
            byDay[day] = record
        }
        return byDay.values.sorted { $0.timestamp < $1.timestamp }
    }

    /// 筛出时间范围内的采样，区间右开 [start, end)（与原按范围读库的 since/until−1ms 口径一致）。
    /// 输入为升序全量历史，输出保持原顺序。
    static func records(_ records: [BalanceRecord], in interval: DateInterval) -> [BalanceRecord] {
        let start = Int64(interval.start.timeIntervalSince1970 * 1000)
        let end = Int64(interval.end.timeIntervalSince1970 * 1000)
        return records.filter { $0.timestamp >= start && $0.timestamp < end }
    }

    private static let day: TimeInterval = 24 * 3600

    /// 预设范围「近 N 天」：含今天在内的 N 个北京日历日，
    /// 即 [北京今日 00:00 − (N−1) 天, 北京明日 00:00)。
    /// 以日界对齐，同一天内多次求值结果一致（UTC+8 无夏令时，可按秒数平移）。
    static func presetInterval(days: Int, now: Date = Date()) -> DateInterval {
        let tomorrow = BeijingTime.startOfDayUtc(of: now).addingTimeInterval(day)
        return DateInterval(start: tomorrow.addingTimeInterval(-Double(days) * day), end: tomorrow)
    }

    /// 自定义范围：取两个日期选择器（设备日历）的年月日，按北京日历日解释，
    /// 覆盖首日 00:00 至末日 24:00；起止颠倒时自动对调（对应 Flutter localDatesToUtc）。
    static func customInterval(
        from start: Date, to end: Date, calendar: Calendar = .current
    ) -> DateInterval {
        func beijingDay(_ date: Date) -> Date {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return BeijingTime.date(year: c.year!, month: c.month!, day: c.day!)
        }
        let a = beijingDay(start), b = beijingDay(end)
        return DateInterval(start: min(a, b), end: max(a, b).addingTimeInterval(day))
    }

    /// 范围内横轴刻度：单日范围取 6/12/18 点；多日范围取日界，
    /// 约分 4 段、只取内部点（首尾不放标签，居中后不会超出图表边界）。
    static func axisDates(in interval: DateInterval) -> [Date] {
        let days = Int((interval.duration / day).rounded())
        guard days > 1 else { return axisDates(from: interval.start, to: interval.end) }
        let step = Int((Double(days) / 4).rounded(.up))
        return stride(from: step, to: days, by: step).map {
            interval.start.addingTimeInterval(Double($0) * day)
        }
    }

    /// 横轴刻度：坐标域内均匀分布的内部时间点，
    /// 首尾各留一个步长的边距，标签居中后不会超出图表边界。
    static func axisDates(from first: Date, to last: Date, count: Int = 3) -> [Date] {
        guard last > first, count > 0 else { return [] }
        let stride = last.timeIntervalSince(first) / Double(count + 1)
        return (1...count).map { first.addingTimeInterval(Double($0) * stride) }
    }

    /// 纵轴范围：贴合数据最小/最大值，上下各留 10% 边距（对应 Flutter 版 minY/maxY 处理）；
    /// 数据全同值时上下各垫 1，避免压成一条贴边直线；余额不为负，下界不低于 0。
    static func yDomain(for balances: [Double]) -> ClosedRange<Double> {
        guard var lo = balances.min(), var hi = balances.max() else { return 0...1 }
        if lo == hi {
            lo -= 1
            hi += 1
        }
        let pad = (hi - lo) * 0.1
        return max(0, lo - pad)...(hi + pad)
    }

    /// 横轴标签格式：跨度不超过一天显示 HH:mm（24 小时制），否则 MM-dd。
    static func axisPattern(span: TimeInterval) -> String {
        span > day ? "MM-dd" : "HH:mm"
    }
}
