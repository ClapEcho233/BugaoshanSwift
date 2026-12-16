import Charts
import SwiftUI
import WidgetKit

// MARK: - 数据

/// 一类电费的读数：最新采样 + 近 7 天采样（趋势与用量）
struct ElectricityReading: Hashable {
    let kind: ElectricityKind
    let latest: BalanceSample
    /// 近 7 天采样（升序）
    let recent: [BalanceSample]

    /// 余额不足提醒线 10 度（同主页余额卡、电费页数字标红线）
    var isLow: Bool { latest.balance < 10 }

    /// 近 7 天用电量（度）：相邻采样降幅累加，充值区间不计（同 App 端 BalanceTrendMath.consumption）；
    /// 不足 2 条采样为 nil
    var consumption: Double? {
        guard recent.count >= 2 else { return nil }
        return zip(recent, recent.dropFirst()).reduce(0) { $0 + max(0, $1.0.balance - $1.1.balance) }
    }

    /// 折线顶点：压掉余额不变的平台中段（同 App 端 BalanceTrendMath.plotPoints）。
    /// 学校按整度电分批扣费，逐点连线会画成「长平台 + 垂直断崖」
    var plotPoints: [BalanceSample] {
        guard recent.count > 2 else { return recent }
        func same(_ a: BalanceSample, _ b: BalanceSample) -> Bool {
            abs(a.balance - b.balance) < 0.005
        }
        var points = [recent[0]]
        for index in 1..<(recent.count - 1) {
            let sample = recent[index]
            // 平台起点（与前一条不同），或充值前的平台终点（下一条上升）
            if !same(sample, recent[index - 1])
                || (recent[index + 1].balance > sample.balance && !same(sample, recent[index + 1])) {
                points.append(sample)
            }
        }
        points.append(recent[recent.count - 1])
        return points
    }
}

struct ElectricityEntry: TimelineEntry {
    let date: Date
    /// nil = 电费页还没有绑定房间
    let room: WidgetRoom?
    let readings: [ElectricityReading]

    /// 较旧的那条读数时刻（更新提示按它写）
    var oldestUpdate: Date? {
        readings.map(\.latest.date).min()
    }

    static func load(at now: Date) -> ElectricityEntry {
        guard let room = WidgetRoom.load() else {
            return ElectricityEntry(date: now, room: nil, readings: [])
        }
        guard let database = WidgetDatabase.open() else {
            return ElectricityEntry(date: now, room: room, readings: [])
        }
        // 「近 7 天」= 含今天的 7 个北京日（同电费页 BalanceTrendMath.presetInterval，两边用量一致）
        let since = schoolDay(schoolStartOfDay(now), offset: -6)
        let readings = ElectricityKind.allCases.compactMap { kind -> ElectricityReading? in
            guard let latest = database.balanceSamples(roomKey: room.key, type: kind.rawValue, since: nil).first else {
                return nil
            }
            return ElectricityReading(
                kind: kind, latest: latest,
                recent: database.balanceSamples(roomKey: room.key, type: kind.rawValue, since: since)
            )
        }
        return ElectricityEntry(date: now, room: room, readings: readings)
    }

    static func sample(at now: Date) -> ElectricityEntry {
        func series(from start: Double, perHour: Double) -> [BalanceSample] {
            (0...168).map { hour in
                let used = (Double(hour) * perHour).rounded(.down)
                return BalanceSample(date: now.addingTimeInterval(Double(hour - 168) * 3600), balance: start - used * 0.5)
            }
        }
        let lighting = series(from: 41.5, perHour: 0.12)
        let ac = series(from: 18, perHour: 0.06)
        return ElectricityEntry(
            date: now,
            room: WidgetRoom(key: "sample", name: String(localized: "江安 西园 1 舍 101")),
            readings: [
                ElectricityReading(kind: .lighting, latest: lighting.last!, recent: lighting),
                ElectricityReading(kind: .airConditioner, latest: ac.last!, recent: ac),
            ]
        )
    }
}

struct ElectricityProvider: TimelineProvider {
    func placeholder(in context: Context) -> ElectricityEntry {
        .sample(at: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (ElectricityEntry) -> Void) {
        let entry = ElectricityEntry.load(at: Date())
        completion(context.isPreview && entry.readings.isEmpty ? .sample(at: Date()) : entry)
    }

    /// 读数只在 App 查询或同步守护样本时变化（届时 App 会刷新小组件）；
    /// 这里每小时一条只为更新「更新于 N 小时前」
    func getTimeline(in context: Context, completion: @escaping (Timeline<ElectricityEntry>) -> Void) {
        let now = Date()
        let base = ElectricityEntry.load(at: now)
        let entries = (0..<6).map { hour in
            ElectricityEntry(date: now.addingTimeInterval(Double(hour) * 3600), room: base.room, readings: base.readings)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - 视图

private extension ElectricityKind {
    var symbol: String {
        switch self {
            case .lighting: return "bolt.fill"
            case .airConditioner: return "snowflake"
        }
    }

    /// 照明橙、空调蓝（同电费页、主页余额卡）
    var tint: Color {
        switch self {
            case .lighting: return .orange
            case .airConditioner: return .blue
        }
    }

    var title: Text {
        switch self {
            case .lighting: return Text("照明")
            case .airConditioner: return Text("空调")
        }
    }
}

private func amountText(_ value: Double) -> String {
    String(format: "%.2f", value)
}

/// 「3 小时前」：按条目时刻计算（小组件会提前渲染后续条目，不能用当前时间）
private func relativeText(_ date: Date, now: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .named
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: max(now, date))
}

/// 「更新于 3 小时前」
private func updatedText(_ date: Date, now: Date) -> Text {
    if now.timeIntervalSince(date) < 60 {
        return Text("刚刚更新")
    }
    return Text("更新于 \(relativeText(date, now: now))")
}

struct ElectricityWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ElectricityEntry

    var body: some View {
        content
            .widgetChrome(link: link)
    }

    /// 圆形只显示一类余额，点按直接展示该类型；其余尺寸两类并列（中尺寸各列另有 Link），
    /// 打开电费页默认照明。小尺寸与锁屏不支持 Link，只有整体一个跳转
    private var link: URL {
        if family == .accessoryCircular, let kind = entry.readings.first?.kind {
            return WidgetLink.balance(kind)
        }
        return WidgetLink.open("balance_query")
    }

    @ViewBuilder
    private var content: some View {
        switch family {
            case .accessoryRectangular:
                ElectricityRectangularView(entry: entry)
            case .accessoryInline:
                ElectricityInlineView(entry: entry)
            case .accessoryCircular:
                ElectricityCircularView(entry: entry)
            default:
                if entry.room == nil {
                    WidgetEmptyState(symbol: "bolt.slash", title: Text("未绑定房间"), subtitle: Text("在 App 的电费查询中绑定宿舍"))
                } else if entry.readings.isEmpty {
                    WidgetEmptyState(symbol: "bolt", title: Text("暂无电费读数"), subtitle: Text("打开电费查询获取读数"))
                } else if family == .systemSmall {
                    ElectricitySmallView(entry: entry)
                } else {
                    ElectricityMediumView(entry: entry)
                }
        }
    }
}

/// 小尺寸：照明、空调两行（图标圆底 + 名称 + 圆体读数），底部注明读数时间
private struct ElectricitySmallView: View {
    let entry: ElectricityEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetTitleRow(symbol: "bolt.fill", title: Text("电费"), tint: .orange)
            Spacer(minLength: 0)
            ForEach(entry.readings, id: \.self) { reading in
                HStack(spacing: 8) {
                    Image(systemName: reading.kind.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(reading.kind.tint)
                        .frame(width: 26, height: 26)
                        .background(reading.kind.tint.opacity(0.14), in: .circle)
                        .widgetAccentable()
                    VStack(alignment: .leading, spacing: 0) {
                        reading.kind.title
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ElectricityAmount(reading: reading, size: 20)
                    }
                }
            }
            Spacer(minLength: 0)
            if let updated = entry.oldestUpdate {
                updatedText(updated, now: entry.date)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 中尺寸：两列（读数 + 近 7 天趋势线 + 用量），底部房间与读数时间
private struct ElectricityMediumView: View {
    let entry: ElectricityEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(entry.readings.enumerated()), id: \.element) { index, reading in
                    if index > 0 {
                        Divider()
                    }
                    // 点哪一列，电费页就展示哪一类
                    Link(destination: WidgetLink.balance(reading.kind)) {
                        column(reading)
                    }
                }
            }
            HStack(spacing: 6) {
                if let room = entry.room, !room.name.isEmpty {
                    Text(verbatim: room.name)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if let updated = entry.oldestUpdate {
                    updatedText(updated, now: entry.date)
                        .layoutPriority(1)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
    }

    private func column(_ reading: ElectricityReading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: reading.kind.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(reading.kind.tint)
                    .frame(width: 20, height: 20)
                    .background(reading.kind.tint.opacity(0.14), in: .circle)
                    .widgetAccentable()
                reading.kind.title
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if reading.isLow {
                    Group {
                        if reading.latest.balance <= 0 {
                            Text("已用完")
                        } else {
                            Text("余额不足")
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.red.opacity(0.12), in: .capsule)
                }
            }
            .lineLimit(1)
            ElectricityAmount(reading: reading, size: 24)
            ElectricitySparkline(reading: reading)
                .frame(height: 22)
            Group {
                if let used = reading.consumption {
                    Text("近 7 天用 \(amountText(used)) 度")
                } else {
                    Text("近 7 天暂无变化")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 圆体读数 + 度（读数单位是度，不是元）；低于提醒线标红
private struct ElectricityAmount: View {
    let reading: ElectricityReading
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(verbatim: amountText(reading.latest.balance))
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text("度")
                .font(.system(size: size * 0.6, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(reading.isLow ? Color.red : Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

/// 近 7 天余额走势（只画线，纵轴贴合数据）
private struct ElectricitySparkline: View {
    let reading: ElectricityReading

    var body: some View {
        let points = reading.plotPoints
        if points.count >= 2 {
            let values = points.map(\.balance)
            let low = values.min() ?? 0
            let high = values.max() ?? 0
            let padding = max((high - low) * 0.1, 0.5)
            Chart {
                LinePlot(points, x: .value("时间", \.date), y: .value("余额", \.balance))
                    .foregroundStyle(reading.kind.tint)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .chartYScale(domain: (low - padding)...(high + padding))
            .widgetAccentable()
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 1)
                .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - 锁屏

private struct ElectricityRectangularView: View {
    let entry: ElectricityEntry

    var body: some View {
        // 两类余额并排放不下两位小数，各占一行；读数时间放在标题行右侧
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "bolt.fill")
                    .font(.caption2)
                    .widgetAccentable()
                Text("电费")
                    .font(.headline)
                    .widgetAccentable()
                if let updated = entry.oldestUpdate {
                    Spacer(minLength: 2)
                    Text(verbatim: relativeText(updated, now: entry.date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if entry.room == nil {
                Text("未绑定房间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.readings.isEmpty {
                Text("暂无电费读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entry.readings, id: \.self) { reading in
                    HStack {
                        reading.kind.title
                        Spacer(minLength: 4)
                        Text("\(amountText(reading.latest.balance)) 度")
                            .monospacedDigit()
                    }
                    .font(.caption)
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ElectricityInlineView: View {
    let entry: ElectricityEntry

    var body: some View {
        Label {
            if entry.readings.count >= 2 {
                let first = entry.readings[0]
                let second = entry.readings[1]
                Text("\(first.kind.title) \(amountText(first.latest.balance)) 度 · \(second.kind.title) \(amountText(second.latest.balance)) 度")
            } else if let reading = entry.readings.first {
                Text("\(reading.kind.title) \(amountText(reading.latest.balance)) 度")
            } else if entry.room == nil {
                Text("未绑定房间")
            } else {
                Text("暂无电费读数")
            }
        } icon: {
            Image(systemName: "bolt")
        }
    }
}

/// 锁屏圆形：照明余额（没有照明读数时显示空调）
private struct ElectricityCircularView: View {
    let entry: ElectricityEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let reading = entry.readings.first {
                VStack(spacing: -1) {
                    Image(systemName: reading.kind.symbol)
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: compactAmount(reading.latest.balance))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                    reading.kind.title
                        .font(.system(size: 9, weight: .medium))
                }
                .padding(4)
                .widgetAccentable()
            } else {
                Image(systemName: "bolt.slash")
                    .font(.title3.weight(.semibold))
            }
        }
    }

    /// 圆形放不下两位小数：100 以上取整，否则一位小数
    private func compactAmount(_ value: Double) -> String {
        abs(value) >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}

struct ElectricityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.electricity, provider: ElectricityProvider()) { entry in
            ElectricityWidgetView(entry: entry)
        }
        .configurationDisplayName("电费")
        .description("宿舍照明与空调余额，以及近 7 天的用电走势。")
        .supportedFamilies([
            .systemSmall, .systemMedium,
            .accessoryRectangular, .accessoryInline, .accessoryCircular,
        ])
    }
}
