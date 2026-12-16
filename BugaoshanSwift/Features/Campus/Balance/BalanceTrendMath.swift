import Foundation

/// 趋势时间范围（对应 Flutter BalanceTrendTimeRange），由用户选择，
/// 图表横轴固定为所选范围，不随数据自动缩放。
enum BalanceTrendRange: Hashable, CaseIterable {
    case days7, days30, days90, custom
}

/// 电费余额趋势纯函数工具。
/// 图表画所选范围内的采样（不再按日聚合取最后一条）：接入电费守护后
/// 云端按轮询周期（默认 1 小时）定时采样，日内用电变化与充值时刻都能在曲线上体现；
/// 余额未变的重复采样由 plotPoints 压掉，避免分批扣费画成断崖。
/// 采样量级：每小时一条时 90 天约 2k 点、一年约 9k 点，由矢量化 LinePlot/AreaPlot 承载。
enum BalanceTrendMath {

    /// 筛出时间范围内的采样，区间右开 [start, end)（与原按范围读库的 since/until−1ms 口径一致）。
    /// 输入为升序全量历史，输出保持原顺序。
    static func records(_ records: [BalanceRecord], in interval: DateInterval) -> [BalanceRecord] {
        let start = Int64(interval.start.timeIntervalSince1970 * 1000)
        let end = Int64(interval.end.timeIntervalSince1970 * 1000)
        return records.filter { $0.timestamp >= start && $0.timestamp < end }
    }

    /// 折线顶点：只保留余额发生变化的采样，去掉平台中段的重复值。
    /// 学校按整度电分批扣费（用电少时几天才扣一次），每小时采样直接连线会画成
    /// 「长平台 + 一小时内垂直下跌」的断崖；实际用电是平台期间陆续发生的，
    /// 所以下跌从平台起点斜连到扣费后的值，斜率即平台期间的平均用电速度。
    /// 充值是瞬时发生的，保留充值前的平台终点，跳变仍落在真实时刻。
    /// 首尾采样始终保留（末段平台画成水平线延伸到最新采样）；
    /// 每次采样都有变化时原样返回，日内用电细节不丢。
    /// 两次采样的余额差不足 0.01 度视为未变（读数精确到两位小数，容忍浮点误差）。
    static func plotPoints(_ records: [BalanceRecord]) -> [BalanceRecord] {
        guard records.count > 2 else { return records }
        func same(_ a: BalanceRecord, _ b: BalanceRecord) -> Bool {
            abs(a.balance - b.balance) < 0.005
        }
        var points = [records[0]]
        for i in 1..<(records.count - 1) {
            let record = records[i]
            // 平台起点（与前一条不同），或充值前的平台终点（下一条上升）
            if !same(record, records[i - 1])
                || (records[i + 1].balance > record.balance && !same(record, records[i + 1])) {
                points.append(record)
            }
        }
        points.append(records[records.count - 1])
        return points
    }

    /// 期间用电量（度）：相邻采样的余额降幅累加，余额上升（充值）的区间不计。
    /// 相比首尾差值，期间充值也能算出实际用电；代价是两次采样之间既充值又用电时
    /// 只看得到净增、这段用电漏计（每小时采样下影响很小）。
    /// 输入为升序采样；少于 2 条无从比较，返回 nil（界面显示「—」）
    static func consumption(of records: [BalanceRecord]) -> Double? {
        guard records.count >= 2 else { return nil }
        return zip(records, records.dropFirst()).reduce(0) { sum, pair in
            sum + max(0, pair.0.balance - pair.1.balance)
        }
    }

    /// 升序采样中离给定时刻最近的一条（等距取较早者）。拖动读数每帧调用，
    /// 全量采样可达上万条，二分查找避免逐帧线性扫描。
    static func nearest(in records: [BalanceRecord], to date: Date) -> BalanceRecord? {
        guard !records.isEmpty else { return nil }
        let target = Int64(date.timeIntervalSince1970 * 1000)
        // 首个 timestamp >= target 的下标
        var lo = 0, hi = records.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if records[mid].timestamp < target { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return records[0] }
        if lo == records.count { return records[lo - 1] }
        let before = records[lo - 1], after = records[lo]
        return target - before.timestamp <= after.timestamp - target ? before : after
    }

    private static let day: TimeInterval = 24 * 3600

    /// 预设范围「近 N 天」：含今天在内的 N 个北京日历日，
    /// 即 [北京今日 00:00 − (N−1) 天, 北京明日 00:00)。
    /// 以日界对齐，同一天内多次求值结果一致（UTC+8 无夏令时，可按秒数平移）。
    static func presetInterval(days: Int, now: Date = Date()) -> DateInterval {
        let tomorrow = BeijingTime.startOfDayUtc(of: now).addingTimeInterval(day)
        return DateInterval(start: tomorrow.addingTimeInterval(-Double(days) * day), end: tomorrow)
    }

    /// 自定义范围：取两个日期选择器的年月日，按北京日历日解释，
    /// 覆盖首日 00:00 至末日 24:00；起止颠倒时自动对调（对应 Flutter localDatesToUtc）。
    /// 选择器按环境时区显示日期，根视图已把环境时区设为北京时间，故默认用北京日历取年月日
    static func customInterval(
        from start: Date, to end: Date, calendar: Calendar = BeijingTime.calendar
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
