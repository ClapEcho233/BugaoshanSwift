import SwiftUI

// MARK: - 第二课堂共用组件：列表行、徽标、时间文案、详情页信息行与主按钮

/// 活动系列的素质类型（quality，H5 筛选里的「德智体美劳」）。文案复用综测五育的键
/// （德育/智育…，目录里已手动登记并有英文翻译），图标/颜色每项一个独立形状
enum CcylQuality: String, CaseIterable, Identifiable, Sendable {
    case virtue = "VIRTUE"
    case clever = "CLEVER"
    case sports = "SPORTS"
    case pretty = "PRETTY"
    case labour = "LABOUR"

    var id: String { rawValue }

    var label: String {
        let fiveEdu: QeFiveEduType = switch self {
        case .virtue: .deyu
        case .clever: .zhiyu
        case .sports: .tiyu
        case .pretty: .meiyu
        case .labour: .laoyu
        }
        return String(localized: String.LocalizationValue(fiveEdu.label))
    }

    var icon: String {
        switch self {
        case .virtue: "flag.fill"
        case .clever: "lightbulb.fill"
        case .sports: "figure.run"
        case .pretty: "paintpalette.fill"
        case .labour: "hammer.fill"
        }
    }

    var tint: Color {
        switch self {
        case .virtue: .red
        case .clever: .blue
        case .sports: .green
        case .pretty: .pink
        case .labour: .orange
        }
    }

    static func first(of codes: [String]) -> CcylQuality? {
        codes.lazy.compactMap(CcylQuality.init(rawValue:)).first
    }
}

/// 活动级别：代码取自 ACTIVITY_LEVEL 字典（实测 A1 院级、A2 校级、A3 省级、A4 国家级、A5 市级）。
/// 已报名列表只给代码不给名称，所以统一按代码本地化，未收录的代码才用服务端名称
enum CcylLevel {
    static func name(code: String, fallback: String?) -> String? {
        switch code {
        case "A1": String(localized: "院级")
        case "A2": String(localized: "校级")
        case "A3": String(localized: "省级")
        case "A4": String(localized: "国家级")
        case "A5": String(localized: "市级")
        default: fallback.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

extension CcylPhase {
    var label: Text {
        switch self {
        case .notOpen: Text("报名未开始")
        case .enrolling: Text("报名中")
        case .closed: Text("即将开始")
        case .ongoing: Text("进行中")
        case .ended: Text("已结束")
        case .other(let name): Text(verbatim: name)
        }
    }

    var tint: Color {
        switch self {
        case .notOpen: .orange
        case .enrolling: .accentColor
        case .closed: .blue
        case .ongoing: .green
        case .ended, .other: .secondary
        }
    }
}

extension CyclActivity {
    /// 系列下的活动、已报名列表叫 activityName，活动系列叫 name
    var displayName: String {
        activityName.isEmpty ? name : activityName
    }

    var starCount: Int? {
        CcylStarRating.parse(starName: starName, raw: star)
    }

    var levelLabel: String? {
        CcylLevel.name(code: level, fallback: levelName)
    }

    /// 组织方建活动时选的地点坐标（gcj02）；未设置为 nil
    var coordinate: (lon: Double, lat: Double)? {
        guard let lon = Double(activityLon ?? ""), let lat = Double(activityLat ?? ""),
              !(lon == 0 && lat == 0) else { return nil }
        return (lon, lat)
    }
}

// MARK: - 小部件

/// 小胶囊徽标（文案由调用方给 Text，界面文案与服务端值都能用）
struct CcylBadge: View {
    let text: Text
    let tint: Color

    init(_ text: Text, tint: Color) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        text
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: .capsule)
            .foregroundStyle(tint)
    }
}

/// 五育图标块（活动系列行、系列详情页头）：与校园页磁贴同一视觉语言
struct CcylQualityIcon: View {
    let quality: CcylQuality?
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 40

    private var tint: Color { quality?.tint ?? .accentColor }

    var body: some View {
        Image(systemName: quality?.icon ?? "sparkles")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: .rect(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 列表里的紧凑星级「★ 4」：五颗星在列表里太抢眼，详情页才用 `CcylStarRating`
struct CcylStarCount: View {
    let count: Int

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "star.fill")
                .imageScale(.small)
            Text(verbatim: "\(count)")
                .monospacedDigit()
        }
        .foregroundStyle(.orange)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(count) 星级"))
    }
}

// MARK: - 列表行

/// 活动系列行（活动 / 已预约 tab）：五育图标块 + 名称 + 主办方·级别 + 五育·星级·学时。
/// 右上角状态同 H5 活动库：进行中 / 已预约；「可预约」是默认态，不再逐行标注
struct CcylSeriesRow: View {
    let series: CyclActivity

    private var quality: CcylQuality? { CcylQuality.first(of: series.quality) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CcylQualityIcon(quality: quality)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: series.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if series.subscribed {
                        CcylBadge(Text("已预约"), tint: .accentColor)
                    } else if series.doing {
                        CcylBadge(Text("进行中"), tint: .green)
                    }
                }
                if !organizerLine.isEmpty {
                    Text(verbatim: organizerLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    if let quality {
                        Text(verbatim: quality.label)
                            .foregroundStyle(quality.tint)
                    }
                    if let stars = series.starCount {
                        CcylStarCount(count: stars)
                    }
                    Text("\(CcylHours.text(series.classHour)) 学时")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }

    /// 「校团委 · 校级」
    private var organizerLine: String {
        [series.orgName, series.levelLabel ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// 具体活动行（已报名 tab、系列详情里的活动列表）：日期块 + 名称/阶段 + 时段 + 地点 +
/// 签到要求与学时。日期块按阶段着色，已结束的淡显
struct CcylSessionRow: View {
    let activity: CyclActivity
    var now = Date()
    /// 本机签到/签退记录（已报名 tab 传入）
    var signRecord: CcylSignRecord? = nil
    /// 成绩单里已有这场活动的已发放学时
    var credited = false
    /// 已报名列表按阶段分组，「已结束」分区里不再逐行标已结束
    var hidesEndedBadge = false
    /// 标「已报名」（系列详情的活动行；已报名 tab 里全是已报名，不传）
    var signedUp = false

    var body: some View {
        let phase = CcylPhase.of(activity, now: now)
        HStack(alignment: .top, spacing: 12) {
            if let start = CcylSignDate.parse(activity.startTime) {
                HomeDateBadge(date: start, tint: phase?.tint ?? .accentColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: activity.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if let phase, !(hidesEndedBadge && phase == .ended) {
                        CcylBadge(phase.label, tint: phase.tint)
                    }
                }
                let time = CcylTimeDisplay.rowLine(activity.startTime, activity.endTime, now: now)
                if !time.isEmpty {
                    QeMetaLine(icon: "clock", text: time)
                }
                if let address = activity.activityAddress, !address.isEmpty {
                    QeMetaLine(icon: "mappin.and.ellipse", text: CcylAddress.short(address))
                }
                HStack(spacing: 6) {
                    statusBadges(ended: phase == .ended)
                    Spacer(minLength: 0)
                    Text("\(CcylHours.text(activity.classHour)) 学时")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// 已报名（与活动详情标题下同色）排最前。没结束：签到/签退要求（本机已完成的标绿）；
    /// 已结束：只标确定的结果（本机签过、学时已发放），不猜「漏签」——用户可能在官方小程序里签过
    @ViewBuilder
    private func statusBadges(ended: Bool) -> some View {
        let signedIn = signRecord?.signInDone == true
        let signedOut = signRecord?.signOutDone == true
        if signedUp {
            CcylBadge(Text("已报名"), tint: .green)
        }
        if credited {
            CcylBadge(Text("学时已发放"), tint: .green)
        } else {
            if signedIn {
                CcylBadge(Text("已签到"), tint: .green)
            } else if !ended && activity.isSignIn == "1" {
                CcylBadge(Text("需签到"), tint: .secondary)
            }
            if signedOut {
                CcylBadge(Text("已签退"), tint: .green)
            } else if !ended && activity.isSignOut == "1" {
                CcylBadge(Text("需签退"), tint: .secondary)
            }
        }
    }
}

/// 成绩单记录的文字部分：活动名 + 能力类型/未发放状态徽标 + 发放日期。成绩单列表与导出 sheet 共用，
/// 行尾的学时/勾选由调用方放
struct CcylCreditRowContent: View {
    let credit: CyclCredit
    /// 导出 sheet 不按学年分组，日期带上年份
    var showsYear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: credit.activityName.trimmingCharacters(in: .whitespaces))
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 6) {
                if !credit.scoreTypeName.isEmpty {
                    CcylBadge(Text(verbatim: credit.scoreTypeName), tint: .accentColor)
                }
                if !CcylCreditSummary.counts(credit) {
                    CcylBadge(Text(verbatim: credit.creditStatusName.isEmpty ? credit.creditStatus : credit.creditStatusName), tint: .orange)
                }
                if let date = CcylSignDate.parse(credit.createTime) {
                    Text(verbatim: date.formatted(showsYear
                        ? Date.FormatStyle.dateTime.year().month().day().beijingTime
                        : Date.FormatStyle.dateTime.month().day().beijingTime))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 时间文案

/// 活动时间短格式：同日 "MM-dd HH:mm~HH:mm"；跨日 "MM-dd HH:mm ~ MM-dd HH:mm"；
/// 解析失败或单侧缺失回退原文拼接（fallback 用于详情页空值显示"—"）。综测页也用它
enum CcylTimeDisplay {

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.timeZone = BeijingTime.timeZone
        return f
    }()

    static func range(_ start: String?, _ end: String?, fallback: String = "") -> String {
        let s = start ?? ""
        let e = end ?? ""
        guard !s.isEmpty || !e.isEmpty else { return fallback }
        guard let sd = CcylSignDate.parse(s), let ed = CcylSignDate.parse(e) else {
            return s.isEmpty ? e : (e.isEmpty ? s : "\(s) ~ \(e)")
        }
        if BeijingTime.isSameDay(sd, ed) {
            return "\(dayFormatter.string(from: sd))~\(timeFormatter.string(from: ed))"
        }
        return "\(dayFormatter.string(from: sd)) ~ \(dayFormatter.string(from: ed))"
    }

    /// 详情页：「10月25日 周日 18:30–23:00」；跨日「10月17日 08:00 – 10月18日 23:50」；
    /// 不在今年时带年份。解析失败回退 `range`
    static func friendly(
        _ start: String?, _ end: String?,
        now: Date = Date(), locale: Locale = .autoupdatingCurrent, fallback: String = "—"
    ) -> String {
        guard let s = CcylSignDate.parse(start) else { return range(start, end, fallback: fallback) }
        return friendly(start: s, end: CcylSignDate.parse(end), now: now, locale: locale)
    }

    static func friendly(
        start s: Date, end e: Date?,
        now: Date = Date(), locale: Locale = .autoupdatingCurrent
    ) -> String {
        let showsYear = !sameYear(s, now)
        let startTime = BeijingTime.format(s, pattern: "HH:mm")
        guard let e else {
            return "\(day(s, year: showsYear, weekday: true, locale: locale)) \(startTime)"
        }
        let endTime = BeijingTime.format(e, pattern: "HH:mm")
        if BeijingTime.isSameDay(s, e) {
            return "\(day(s, year: showsYear, weekday: true, locale: locale)) \(startTime)–\(endTime)"
        }
        let endYear = showsYear || !sameYear(e, now)
        return "\(day(s, year: showsYear, weekday: false, locale: locale)) \(startTime) – "
            + "\(day(e, year: endYear, weekday: false, locale: locale)) \(endTime)"
    }

    /// 列表行（日期已在日期块里）：「周日 18:30–23:00」；跨日「周六 08:00 – 10月18日 23:50」；
    /// 不在今年时前置年份
    static func rowLine(
        _ start: String?, _ end: String?,
        now: Date = Date(), locale: Locale = .autoupdatingCurrent
    ) -> String {
        guard let s = CcylSignDate.parse(start) else { return range(start, end) }
        var parts: [String] = []
        if !sameYear(s, now) {
            parts.append(s.formatted(Date.FormatStyle.dateTime.year().locale(locale).beijingTime))
        }
        parts.append(s.formatted(Date.FormatStyle.dateTime.weekday(.abbreviated).locale(locale).beijingTime))
        let startTime = BeijingTime.format(s, pattern: "HH:mm")
        if let e = CcylSignDate.parse(end) {
            let endTime = BeijingTime.format(e, pattern: "HH:mm")
            if BeijingTime.isSameDay(s, e) {
                parts.append("\(startTime)–\(endTime)")
            } else {
                parts.append("\(startTime) – \(day(e, year: !sameYear(e, s), weekday: false, locale: locale)) \(endTime)")
            }
        } else {
            parts.append(startTime)
        }
        return parts.joined(separator: " ")
    }

    private static func sameYear(_ a: Date, _ b: Date) -> Bool {
        BeijingTime.calendar.component(.year, from: a) == BeijingTime.calendar.component(.year, from: b)
    }

    private static func day(_ date: Date, year: Bool, weekday: Bool, locale: Locale) -> String {
        var style = Date.FormatStyle.dateTime.month().day()
        if year { style = style.year() }
        if weekday { style = style.weekday(.abbreviated) }
        return date.formatted(style.locale(locale).beijingTime)
    }
}

/// 五颗星按填充数显示（三星 → ★★★☆☆）；解析失败回退原文字
struct CcylStarRating: View {
    var starName: String?
    var rawStar: String? = nil
    /// 与所在行的文字字号匹配
    var font: Font = .caption2

    var body: some View {
        if let filled = Self.parse(starName: starName, raw: rawStar) {
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: i <= filled ? "star.fill" : "star")
                        .font(font)
                        .foregroundStyle(.orange)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(filled) 星级"))
        } else if let name = starName, !name.isEmpty {
            Text(verbatim: name)
                .font(font)
                .foregroundStyle(.orange)
        }
    }

    /// 解析填充数：原始字段（"3"，或活动星级代码 "A03"——H5 取 star.substr(2)），
    /// 其次名称里的中文/阿拉伯数字（"三星级"/"3星级"）
    nonisolated static func parse(starName: String?, raw: String?) -> Int? {
        if let r = raw?.trimmingCharacters(in: .whitespaces) {
            if let n = Int(r), (1...5).contains(n) { return n }
            if r.count == 3, r.hasPrefix("A0"), let n = Int(r.suffix(1)), (1...5).contains(n) { return n }
        }
        let name = starName ?? ""
        let cn: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5]
        for (k, v) in cn where name.contains(k) { return v }
        if let d = name.first(where: { $0.isNumber }), let n = d.wholeNumberValue, (1...5).contains(n) {
            return n
        }
        return nil
    }
}

// MARK: - 详情页共用组件

/// 详情页头部的并列数字：大数字 + caption 标签（同「我的」页统计行）
struct CcylStatCell<Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let value: Value

    var body: some View {
        VStack(spacing: 4) {
            value
                .font(.title3.weight(.bold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minHeight: 26)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 信息行：图标 + 标签固定在左，值占据剩余宽度右对齐；值过长时在右侧列内
/// 换行（不整体折到标签下方）。综测页也用它
struct CcylInfoRow<Value: View>: View {
    let title: LocalizedStringKey
    let icon: String
    @ViewBuilder let value: Value

    init(_ title: LocalizedStringKey, icon: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.icon = icon
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            // 不用 Label：List 行内的 Label 样式在 HStack 中会吞掉标题文字
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                Text(title)
                    .foregroundStyle(Color.primary)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
            .fixedSize()
            value
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // 值折成多行时行高带小数，上一行下会漏出一条通栏的 1px 页面底色
        .integralHeight()
    }
}

extension CcylInfoRow where Value == Text {
    /// 文本值为服务端数据（verbatim），空值显示「—」
    init(_ title: LocalizedStringKey, icon: String, value: String) {
        self.init(title, icon: icon) {
            Text(verbatim: value.isEmpty ? "—" : value)
        }
    }
}

/// 可点的信息行（地点打开地图、电话拨号）：同 `CcylInfoRow` 排版，值后带外跳箭头
struct CcylLinkInfoRow: View {
    let title: LocalizedStringKey
    let icon: String
    let value: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            CcylInfoRow(title, icon: icon) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: value)
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    /// 苹果地图在中国大陆用 gcj02，活动坐标正是 gcj02，直接用
    static func mapURL(lon: Double, lat: Double, name: String) -> URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "ll", value: "\(lat),\(lon)"),
            URLQueryItem(name: "q", value: name),
        ]
        return components?.url
    }

    static func phoneURL(_ phone: String) -> URL? {
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        guard digits.count >= 5 else { return nil }
        return URL(string: "tel:\(digits)")
    }
}

/// 活动介绍：服务端文本常带首尾引号与成串空行；过长时先显示几行，「展开」看全文
struct CcylExpandableText: View {
    let text: String
    var collapsedLines = 6

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    var body: some View {
        let cleaned = Self.clean(text)
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: cleaned)
                .lineLimit(expanded ? nil : collapsedLines)
                .textSelection(.enabled)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                // 同宽下全文的高度：比显示高度高就说明被截断了
                .background(alignment: .topLeading) {
                    Text(verbatim: cleaned)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if !expanded && fullHeight > shownHeight + 1 {
                Button("展开全文") {
                    withAnimation { expanded = true }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
            }
        }
        .font(.subheadline)
    }

    static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while s.contains("\n\n\n") {
            s = s.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return s
    }
}

/// 活动海报（H5 详情页头图同款）：点开看原图；加载失败时由调用方隐去整块
struct CcylPoster: View {
    let url: URL
    let onFailure: () -> Void

    @State private var showsFull = false

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                Button {
                    showsFull = true
                } label: {
                    // 海报比例不一（横幅、方形院徽、竖版都有）：完整显示，空出的两侧用同图模糊铺底
                    Color.clear
                        .frame(height: 180)
                        .background {
                            image.resizable().scaledToFill()
                                .blur(radius: 30)
                                .opacity(0.7)
                        }
                        .overlay { image.resizable().scaledToFit() }
                        .clipShape(.rect(cornerRadius: 22, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("活动海报"))
                .fullScreenCover(isPresented: $showsFull) {
                    CcylPosterViewer(image: image)
                }
            } else if phase.error != nil {
                Color.clear
                    .frame(height: 0)
                    .onAppear(perform: onFailure)
            } else {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .frame(height: 180)
            }
        }
    }
}

private struct CcylPosterViewer: View {
    let image: Image
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                    }
                }
                .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }
}

/// 手动签到/签退全流程追踪行（详情页展示；均为动态串，Text(verbatim:) 渲染）
struct CcylSignTraceLine: Identifiable {
    enum Style {
        case step, success, warning, error

        var icon: String {
            switch self {
            case .step: return "circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .step: return .secondary
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }
    }

    let id = UUID()
    let style: Style
    let title: String
    var detail: String?
}

/// 详情页底部主操作按钮：通栏、系统液态玻璃强调样式；进行中显示转圈。综测、守护页也用它
struct CcylPrimaryActionButton<Label: View>: View {
    let isLoading: Bool
    let isDestructive: Bool
    var isDisabled = false
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            ZStack {
                label.opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView()
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .tint(isDestructive ? .red : Color.accentColor)
        .disabled(isLoading || isDisabled)
        .scenePadding(.horizontal)
        .padding(.bottom, 8)
    }
}
