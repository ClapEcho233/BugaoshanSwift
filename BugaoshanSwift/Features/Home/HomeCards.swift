import SwiftUI

// 主页自绘卡片组件（布局与配色说明见 HomePage 顶部注释与 docs/agents/ui-home.md）

// MARK: - 通用

/// 白底圆角卡片（深色模式自动换成次级分组底色）
struct HomeCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24, style: .continuous))
    }
}

/// 分区标题：title3 粗体，可带右侧「全部 >」入口
struct HomeSectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 4)
    }
}

extension HomeSectionHeader where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) {
        self.init(title: title) { EmptyView() }
    }
}

/// 「全部 >」文字链接的外观
struct HomeSeeAllLabel: View {
    let text: Text

    var body: some View {
        HStack(spacing: 2) {
            text
            Image(systemName: "chevron.right")
                .imageScale(.small)
        }
        .foregroundStyle(Color.accentColor)
    }
}

/// 卡片内整行可点：按下时整行铺一层浅灰（同列表行高亮手感）
struct HomeRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(.systemFill) : .clear)
    }
}

/// 日历样式的日期块：上「10月」下「20」，按事件类型着色
struct HomeDateBadge: View {
    let date: Date
    let tint: Color

    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 48

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: date.formatted(Date.FormatStyle.dateTime.month(.abbreviated).beijingTime))
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
            Text(verbatim: BeijingTime.format(date, pattern: "d"))
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .frame(width: size, height: size)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 12, style: .continuous))
    }
}

/// 时长文案：连堂课剩余、空档常超过一小时，按「时 分」显示比「126 分钟」好读
enum HomeDuration {
    static func remaining(_ total: Int) -> Text {
        if total < 60 { return Text("还剩 \(total) 分钟") }
        if total % 60 == 0 { return Text("还剩 \(total / 60) 小时") }
        return Text("还剩 \(total / 60) 小时 \(total % 60) 分")
    }

    static func until(_ total: Int) -> Text {
        if total < 60 { return Text("\(total) 分钟后") }
        if total % 60 == 0 { return Text("\(total / 60) 小时后") }
        return Text("\(total / 60) 小时 \(total % 60) 分后")
    }

    static func gap(_ total: Int) -> Text {
        if total < 60 { return Text("空档 \(total) 分钟") }
        if total % 60 == 0 { return Text("空档 \(total / 60) 小时") }
        return Text("空档 \(total / 60) 小时 \(total % 60) 分")
    }
}

// MARK: - 大标题

/// 日期（大标题）+ 教学周
struct HomeHeader: View {
    let now: Date
    /// nil = 既没有课表也没有校历
    let status: HomeTermStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: now.formatted(
                Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime))
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            subtitle
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        switch status {
        case .inTerm(let week, _):
            Text("第 \(week) 周")
        case .beforeTerm:
            Text("未开学")
        case .afterTerm:
            Text("放假中")
        case nil:
            EmptyView()
        }
    }
}

// MARK: - 课程卡片

/// 课程卡片（一张白卡）：上半是此刻那件事——一节课（状态标签 + 倒计时、课程色竖条 + 课名 + 地点、
/// 上课中的进度条），或今天已无课的状态；下半「之后」列今天其余的课，没有了也保留并写明。
/// 今天已上完而明天有课时，下半改为单独标注的「明天第一节」（不进「之后」）。
/// 主题色只做小面积强调（状态标签、进度条、图标），不铺大色块
struct HomeScheduleCard: View {
    /// nil = 还没有课表
    let agenda: HomeAgenda?
    let status: HomeTermStatus?
    let now: Date
    let onImport: () -> Void

    var body: some View {
        if let agenda {
            HomeCard(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    top(agenda)
                        .padding(18)
                    // 有课时下半恒为「之后」；今天无课时只有明天有课才给「明天第一节」
                    if agenda.focus.entry != nil || agenda.tomorrowFirst != nil {
                        Divider()
                            .padding(.horizontal, 18)
                        bottom(agenda)
                            .padding(.horizontal, 18)
                            .padding(.top, 14)
                            .padding(.bottom, 18)
                    }
                }
            }
        } else {
            HomeImportCard(onImport: onImport)
        }
    }

    @ViewBuilder
    private func top(_ agenda: HomeAgenda) -> some View {
        switch agenda.focus {
        case .ongoing(let entry):
            HomeFocusCourse(entry: entry, isOngoing: true, now: now)
        case .next(let entry):
            HomeFocusCourse(entry: entry, isOngoing: false, now: now)
        case .free(let todayHadClasses):
            HomeFreeStatus(
                todayHadClasses: todayHadClasses,
                hasTomorrow: agenda.tomorrowFirst != nil,
                status: status,
                now: now
            )
        }
    }

    @ViewBuilder
    private func bottom(_ agenda: HomeAgenda) -> some View {
        if agenda.focus.entry != nil {
            HomeTimelineSection(title: Text("之后"), entries: agenda.later) {
                Text("今天之后没有课了")
            }
        } else if let first = agenda.tomorrowFirst {
            HomeTimelineSection(title: Text("明天第一节"), entries: [first]) {
                EmptyView()
            }
        }
    }
}

/// 上半的一节课：状态标签 + 倒计时 → 课程色竖条 + 课名 + （下一节的起止时刻）+ 地点 · 教师
/// → 上课中的进度条（两端标起止时刻）
private struct HomeFocusCourse: View {
    let entry: HomeCourseEntry
    let isOngoing: Bool
    let now: Date

    private var course: Course { entry.course }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    if isOngoing {
                        Circle()
                            .frame(width: 6, height: 6)
                    }
                    isOngoing ? Text("正在上课") : Text("下一节")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12), in: .capsule)
                Spacer(minLength: 8)
                countdown
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(alignment: .top, spacing: 12) {
                Capsule()
                    .fill(course.colorValue.argbColor)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: course.homeDisplayName)
                        .font(.title2.bold())
                        .lineLimit(2)
                    if !isOngoing {
                        Text(verbatim: "\(BeijingTime.format(entry.interval.start, pattern: "HH:mm")) – \(BeijingTime.format(entry.interval.end, pattern: "HH:mm"))")
                            .font(.headline)
                            .monospacedDigit()
                    }
                    if !place.isEmpty {
                        Text(verbatim: place)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            // 色条撑满右侧文字的高度
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)

            if isOngoing {
                VStack(spacing: 6) {
                    HomeProgressBar(value: entry.progress(at: now))
                    HStack {
                        Text(verbatim: BeijingTime.format(entry.interval.start, pattern: "HH:mm"))
                        Spacer()
                        Text(verbatim: BeijingTime.format(entry.interval.end, pattern: "HH:mm"))
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                .padding(.top, 16)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// 倒计时每分钟变一次，数字滚动过渡
    private var countdown: some View {
        let left = minutes(until: isOngoing ? entry.interval.end : entry.interval.start)
        return (isOngoing ? HomeDuration.remaining(left) : HomeDuration.until(left))
            .numericChange(left, countsDown: true)
    }

    /// 「一教B座B505 · 贺帅佳」
    private var place: String {
        [course.location.trimmingCharacters(in: .whitespaces), course.homeDisplayTeacher]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// 距 date 的分钟数（向上取整，至少 1）
    private func minutes(until date: Date) -> Int {
        max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
    }
}

/// 上课进度条：主题色填充，系统浅灰底轨
private struct HomeProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.systemFill))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(6, proxy.size.width * value))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// 上半没有要上的课：学期中「今天的课已上完 / 今天没有课」，学期外开学倒计时；
/// 左侧主题色浅底圆形图标
private struct HomeFreeStatus: View {
    let todayHadClasses: Bool
    /// 明天有课时下半会给出明天第一节，这里不再写「明天也没有课」
    let hasTomorrow: Bool
    let status: HomeTermStatus?
    let now: Date

    var body: some View {
        switch status {
        case .beforeTerm(let days), .afterTerm(let days?):
            row(
                symbol: "graduationcap.fill",
                title: Text("距离开学还有 \(days) 天"),
                detail: Text("\(startText(days: days)) 开学")
            )
        case .afterTerm(nil):
            row(symbol: "sun.max.fill", title: Text("放假中"), detail: nil)
        case .inTerm, nil:
            row(
                symbol: todayHadClasses ? "checkmark" : "cup.and.saucer.fill",
                title: todayHadClasses ? Text("今天的课已上完") : Text("今天没有课"),
                detail: hasTomorrow ? nil : Text("明天也没有课")
            )
        }
    }

    private func row(symbol: String, title: Text, detail: Text?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.12), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.headline)
                if let detail {
                    detail
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// 「8月31日 周一」
    private func startText(days: Int) -> String {
        let start = BeijingTime.calendar.date(byAdding: .day, value: days, to: now) ?? now
        return start.formatted(Date.FormatStyle.dateTime.month().day().weekday(.abbreviated).beijingTime)
    }
}

/// 卡片下半：小标题 + 日历式时间轴（左列起止时刻、课程色竖条、课名 + 地点），
/// 两节之间的大段空档写在后一节上方；没有课时显示占位文字
private struct HomeTimelineSection<Placeholder: View>: View {
    let title: Text
    let entries: [HomeCourseEntry]
    @ViewBuilder var placeholder: Placeholder

    @ScaledMetric(relativeTo: .subheadline) private var timeColumn: CGFloat = 44

    var body: some View {
        let gaps = HomeAgenda.gaps(in: entries, after: nil)
        VStack(alignment: .leading, spacing: 14) {
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if entries.isEmpty {
                placeholder
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(zip(entries, gaps)), id: \.0.id) { entry, gap in
                if let gap {
                    HomeDuration.gap(gap)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        // 对齐课名列：时间列 + 间距 + 色条 + 间距
                        .padding(.leading, timeColumn + 12 + 4 + 12)
                }
                HomeTimelineRow(entry: entry, timeColumn: timeColumn)
            }
        }
    }
}

private struct HomeTimelineRow: View {
    let entry: HomeCourseEntry
    let timeColumn: CGFloat

    var body: some View {
        let course = entry.course
        let location = course.location.trimmingCharacters(in: .whitespaces)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: BeijingTime.format(entry.interval.start, pattern: "HH:mm"))
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: BeijingTime.format(entry.interval.end, pattern: "HH:mm"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .frame(width: timeColumn, alignment: .leading)
            Capsule()
                .fill(course.colorValue.argbColor)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: course.homeDisplayName)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if !location.isEmpty {
                    Text(verbatim: location)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        // 色条撑满两行文字的高度
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// 还没有课表：导入引导
private struct HomeImportCard: View {
    let onImport: () -> Void

    var body: some View {
        HomeCard {
            HStack(spacing: 14) {
                Image(systemName: "calendar.badge.plus")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 48, height: 48)
                    .background(Color.accentColor.opacity(0.12), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text("还没有课表")
                        .font(.headline)
                    Text("导入后这里会显示每天的课程")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("去导入", action: onImport)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

// MARK: - 近期考试

/// 未结束的考试（最多 3 场，更多时标题右侧给「全部」）；没有则整节不显示
struct HomeExamSection: View {
    @ObservedObject var store: ExamScheduleStore
    let now: Date

    var body: some View {
        let upcoming = HomeExams.upcoming(store.exams, now: now)
        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HomeSectionHeader(title: "近期考试") {
                    if upcoming.count > 3 {
                        NavigationLink {
                            ExamPlanPage()
                        } label: {
                            HomeSeeAllLabel(text: Text("全部 \(upcoming.count) 场"))
                        }
                    }
                }
                HomeCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(upcoming.prefix(3).enumerated()), id: \.element.id) { index, entry in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 76)
                            }
                            NavigationLink {
                                ExamPlanPage()
                            } label: {
                                HomeExamRow(entry: entry, now: now)
                            }
                            .buttonStyle(HomeRowButtonStyle())
                        }
                    }
                }
            }
        }
    }
}

private struct HomeExamRow: View {
    let entry: HomeExamEntry
    let now: Date

    private var exam: ExamInfo { entry.exam }
    private var days: Int { entry.interval.start.days(since: now) }
    /// 三天内（含进行中）橙色提醒
    private var isSoon: Bool { days <= 3 }

    var body: some View {
        HStack(spacing: 12) {
            HomeDateBadge(date: entry.interval.start, tint: isSoon ? .orange : Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: exam.displayName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                // 时间座位一行、地点一行：拼成一段时会在「综合楼C / 座」这种词中间折行
                Group {
                    Text(verbatim: timeAndSeat)
                    if let place = exam.place {
                        Text(verbatim: [place.area, place.room].compactMap { $0 }.joined(separator: " · "))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            countdown
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// 「08:30–10:30 · 座位号 23」
    private var timeAndSeat: String {
        let start = BeijingTime.format(entry.interval.start, pattern: "HH:mm")
        let end = BeijingTime.format(entry.interval.end, pattern: "HH:mm")
        var parts = ["\(start)–\(end)"]
        if let seat = exam.seat {
            parts.append(String(localized: "座位号 \(seat)"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var countdown: some View {
        if entry.interval.start <= now {
            Text("进行中")
                .foregroundStyle(Color.accentColor)
        } else if days == 0 {
            Text("今天")
                .foregroundStyle(.orange)
        } else if days == 1 {
            Text("明天")
                .foregroundStyle(.orange)
        } else {
            Text("\(days) 天后")
                .foregroundStyle(isSoon ? Color.orange : Color.secondary)
        }
    }
}

// MARK: - 余额

/// 校园卡/网费（「我的」页标签，登录后拉取）+ 照明/空调电费（本地最新采样）排成 2×2 小卡片：
/// 图标 + 金额 + 名称，低于提醒线金额标红并挂「余额不足/已用完」角标。点卡片只刷新这一项
/// （刷新中金额显示占位条，同「我的」页标签行）；电费卡只有右上角箭头进电费页。
/// 电费读数较旧时在下方注明更新时间。都没有数据时整节不显示
struct HomeBalanceSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    @ObservedObject var labels: ProfileLabelsStore
    @ObservedObject var model: HomeModel
    let now: Date
    /// 「我的 → 主页卡片」里关掉的项目（默认全部显示）
    var hiddenKinds: Set<HomeBalanceItem.Kind> = []

    /// 电费读数超过此时长注明更新时间（自动刷新间隔 1 小时，再留余量）
    private static let staleAfter: TimeInterval = 3 * 60 * 60

    var body: some View {
        let items = HomeBalanceItem.items(labels: labels.labels, electricity: model.electricity)
            .filter { !hiddenKinds.contains($0.kind) }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HomeSectionHeader("余额")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(items) { item in
                        tile(item)
                    }
                }
                staleNote(items)
            }
        }
    }

    @ViewBuilder
    private func tile(_ item: HomeBalanceItem) -> some View {
        switch item.kind {
        case .campusCard, .network:
            let name = item.kind == .campusCard ? "校园卡余额" : "网费余额"
            HomeBalanceTile(item: item, isRefreshing: labels.isRefreshing(name), isLink: false) {
                Task {
                    await environment.refreshProfileLabel(name)
                    // 并入了在途的请求时还没有结果，不给反馈
                    guard !labels.isLoading else { return }
                    Haptics.outcome(!labels.hasError)
                }
            }
        case .electric, .ac:
            let type = item.kind == .electric ? BalanceType.electric : BalanceType.ac
            HomeBalanceTile(item: item, isRefreshing: model.refreshingElectricity.contains(type), isLink: true) {
                Task {
                    let refreshed = await model.refreshElectricity(environment: environment, force: true, types: [type])
                    if let refreshed { Haptics.outcome(refreshed) }
                }
            }
        }
    }

    /// 电费读数（取较旧的一条）超时才注明
    @ViewBuilder
    private func staleNote(_ items: [HomeBalanceItem]) -> some View {
        if let oldest = items.compactMap(\.updatedAt).min(), now.timeIntervalSince(oldest) > Self.staleAfter {
            let hours = Int(now.timeIntervalSince(oldest) / 3600)
            Group {
                if hours < 24 {
                    Text("电费读数更新于 \(hours) 小时前")
                } else {
                    Text("电费读数更新于 \(hours / 24) 天前")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
    }
}

/// 整张卡是刷新按钮；电费卡右上角箭头是单独的跳转（叠在按钮之上，点箭头不触发刷新）
private struct HomeBalanceTile: View {
    let item: HomeBalanceItem
    let isRefreshing: Bool
    let isLink: Bool
    let onRefresh: () -> Void

    private static let padding: CGFloat = 14
    /// 首行高度（图标圆底），箭头与之垂直居中
    private static let iconSize: CGFloat = 30

    var body: some View {
        Button {
            if !isRefreshing { onRefresh() }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .background(tint.opacity(0.14), in: .circle)
                    Spacer(minLength: 4)
                    badge
                    // 给叠在上面的箭头留位
                    if isLink { chevron.hidden() }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        // 校园卡、网费是元（¥ 在前），电费读数是度（单位在后）
                        if !item.isElectricity {
                            Text(verbatim: "¥")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(verbatim: String(format: "%.2f", item.amount))
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .numericChange(item.amount)
                        if item.isElectricity {
                            Text("度")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .foregroundStyle(item.level == .normal ? Color.primary : Color.red)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .refreshPlaceholder(isRefreshing)
                    title
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect(cornerRadius: 20, style: .continuous))
            .animation(.default, value: isRefreshing)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if isLink {
                NavigationLink {
                    // 从空调卡进入时电费页直接展示空调
                    BalanceQueryPage(initialType: item.kind == .ac ? BalanceType.ac : BalanceType.electric)
                } label: {
                    // 热区延伸到卡片右上角的内边距，并向左多留一些，便于点中
                    chevron
                        .frame(height: Self.iconSize)
                        .padding(Self.padding)
                        .padding(.leading, 6)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("电费查询"))
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    @ViewBuilder
    private var badge: some View {
        switch item.level {
        case .low:
            warning(Text("余额不足"))
        case .depleted:
            warning(Text("已用完"))
        case .normal:
            EmptyView()
        }
    }

    private func warning(_ text: Text) -> some View {
        text
            .font(.caption.weight(.semibold))
            .foregroundStyle(.red)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.red.opacity(0.12), in: .capsule)
    }

    @ViewBuilder
    private var title: some View {
        switch item.kind {
        case .campusCard: Text("校园卡")
        case .network: Text("网费")
        case .electric: Text("照明电费")
        case .ac: Text("空调电费")
        }
    }

    private var symbol: String {
        switch item.kind {
        case .campusCard: "creditcard.fill"
        case .network: "wifi"
        case .electric: "bolt.fill"
        case .ac: "snowflake"
        }
    }

    /// 照明橙、空调蓝与电费页一致
    private var tint: Color {
        switch item.kind {
        case .campusCard: .indigo
        case .network: .green
        case .electric: .orange
        case .ac: .blue
        }
    }
}

// MARK: - 校历

extension HomeCalendarHighlight: Identifiable {
    var id: String { "\(event.label)-\(event.date.timeIntervalSince1970)" }
}

/// 最近两条校历事件：日期块按事件类型着色（同校历页），右侧倒计时；点进校历页
struct HomeCalendarSection: View {
    let highlights: [HomeCalendarHighlight]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionHeader(title: "校历") {
                NavigationLink {
                    AcademicCalendarPage()
                } label: {
                    HomeSeeAllLabel(text: Text("全部"))
                }
            }
            HomeCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(highlights.enumerated()), id: \.element.id) { index, highlight in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 76)
                        }
                        NavigationLink {
                            AcademicCalendarPage()
                        } label: {
                            HomeCalendarRow(highlight: highlight)
                        }
                        .buttonStyle(HomeRowButtonStyle())
                    }
                }
            }
        }
    }
}

private struct HomeCalendarRow: View {
    let highlight: HomeCalendarHighlight

    private var event: AcademicCalendarEvent { highlight.event }

    var body: some View {
        HStack(spacing: 12) {
            HomeDateBadge(date: event.date, tint: event.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: event.label)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(verbatim: dateText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            timing
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(highlight.daysLeft != nil ? Color.accentColor : Color.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var timing: some View {
        if let left = highlight.daysLeft {
            Text("进行中 · 还剩 \(left) 天")
        } else if highlight.daysUntil == 1 {
            Text("明天")
        } else {
            Text("\(highlight.daysUntil) 天后")
        }
    }

    /// 单日「1月1日」，区间「1月3日 – 1月16日」（按北京日历）
    private var dateText: String {
        let style = Date.FormatStyle.dateTime.month().day().beijingTime
        let start = event.date.formatted(style)
        guard let end = event.endDate, end != event.date else { return start }
        return "\(start) – \(end.formatted(style))"
    }
}
