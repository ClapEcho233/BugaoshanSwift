import SwiftUI

// MARK: - 共享组件（周网格 = 表头 + 节次列 + 天列）

/// 课表展示样式（从 AppConfig 组装，供网格各组件消费；
/// 对应 set_course_style_page.dart 的全部展示开关）
struct CourseGridStyle: Equatable {
    /// 课程卡字号（名称行；详情行 = 字号 - 1.5）
    var cardFontSize: Double = 12
    /// 颜色浓度 0.3–1.0 → 卡片背景 alpha 系数
    var colorOpacity: Double = 0.85
    /// 显示节次网格线
    var showGridLines: Bool = true
    var showTeacherName: Bool = true
    var showLocation: Bool = true
    var showWeeks: Bool = true
    /// 显示非本周课程（半透明）
    var showNonCurrentWeekCourses: Bool = true

    /// 卡片背景 alpha：浓度滑块线性映射，默认 0.85 → 0.238
    ///（接近旧版固定 0.16，略加浓；0.3 → 0.084，1.0 → 0.28）
    var cardBackgroundAlpha: Double { colorOpacity * 0.28 }
}

/// 网格共用尺寸
enum CourseGridMetrics {
    /// 节次列宽
    static let gutterWidth: Double = 35
}

/// 表头（一行：星期 + 日；今天的日是主题色实心圆白字，同 Apple 日历）。
/// 月份写在左上角（节次列上方），各列只写「日」；一周跨月时，新月份的 1 日写成「12/1」
struct CourseGridHeader: View {
    let config: ScheduleConfig
    let week: Int
    let showWeekend: Bool
    let todayWeek: Int
    var showDates: Bool = true

    var body: some View {
        let dates = (0..<dayCount).map { config.dateForCourseDay(week: week, dayOfWeek: dayOfWeek(for: $0)) }
        HStack(spacing: 0) {
            // 节次列上方：这一周（第一列）的月份。定宽 + 高度随文字，不用纵向可伸展的占位
            Text(verbatim: showDates ? monthText(dates[0]) : "")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: CourseGridMetrics.gutterWidth)
            ForEach(0..<dayCount, id: \.self) { index in
                let date = dates[index]
                let isToday = showDates && week == todayWeek && BeijingTime.isSameDay(date, Date())
                HStack(spacing: 3) {
                    Text(weekdayName(dayOfWeek(for: index)))
                        .font(.caption.weight(isToday ? .semibold : .regular))
                        .foregroundStyle(isToday ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    if showDates {
                        let dayText = dayText(date, isFirstColumn: index == 0)
                        Text(verbatim: dayText)
                            .font(.subheadline.weight(isToday ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            // 一两位数是正圆；「12/1」才撑成胶囊
                            .padding(.horizontal, dayText.count > 2 ? 5 : 0)
                            .frame(minWidth: 24, minHeight: 24)
                            .background {
                                if isToday {
                                    Capsule().fill(Color.accentColor)
                                }
                            }
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isToday ? .isSelected : [])
            }
        }
        .padding(.vertical, 5)
    }

    private var dayCount: Int { showWeekend ? 7 : 5 }

    /// dayIndex → dayOfWeek：周末开启时 0=周日，否则 0=周一
    func dayOfWeek(for index: Int) -> Int {
        showWeekend ? (index == 0 ? 7 : index) : index + 1
    }

    /// 「11月」/「Nov」（北京时间）
    private func monthText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle.dateTime.month(.abbreviated).beijingTime)
    }

    /// 只写「日」；月份在左上角。一周中途换月时，那个 1 日带上月份
    private func dayText(_ date: Date, isFirstColumn: Bool) -> String {
        let comps = BeijingTime.calendar.dateComponents([.month, .day], from: date)
        if comps.day == 1, !isFirstColumn {
            return "\(comps.month!)/1"
        }
        return "\(comps.day!)"
    }

    /// 列头文字经 xcstrings 本地化（键为中文单字，en 表提供 Mon–Sun）
    private func weekdayName(_ day: Int) -> String {
        let keys = ["一", "二", "三", "四", "五", "六", "日"]
        return NSLocalizedString(keys[day - 1], comment: "课表列头星期")
    }
}

/// 节次列（定宽）：节号 + 开始/结束时间，每分钟刷新，
/// 浏览本周时高亮当前时刻所在的节次。不画网格线：横线从天列起画（同 Apple 日历的时间列）
struct CourseGridGutter: View {
    let config: ScheduleConfig
    let week: Int
    let todayWeek: Int
    let rowHeight: Double

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            // 仅当正在浏览本周（今天所在教学周）时，当前节才有高亮意义
            let currentSection = week == todayWeek ? config.currentSection(at: now) : nil
            VStack(spacing: 0) {
                ForEach(1...config.sectionsPerDay, id: \.self) { section in
                    gutterCell(section, isCurrent: section == currentSection)
                }
            }
        }
    }

    private func gutterCell(_ section: Int, isCurrent: Bool) -> some View {
        VStack(spacing: 1) {
            Text(verbatim: "\(section)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.secondary))
            if section <= config.timeSlots.count {
                let slot = config.timeSlots[section - 1]
                Group {
                    Text(slot.format(true))
                    Text(slot.format(false))
                }
                .font(.system(size: 8.5))
                .monospacedDigit()
                .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            }
        }
        .frame(width: CourseGridMetrics.gutterWidth, height: rowHeight)
    }
}

/// 网格线：只有每节底边的细横线（一个物理像素），上午、下午结束处略深一档；
/// 不画列间竖线、不用主题色粗线（2026-11-10 用户要求课表页简洁：原先每格一段短横线 + 竖线 + 主题色
/// 粗线，线比课程卡还抢眼）。最后一节底边不画。
/// 课程卡盖住的地方不画：卡底是半透明的，线会透上来，正好压在卡里某行字下面像一道下划线。
/// 整组只用两个 Shape 画：每格一个 Rectangle + overlay 的话一页上百个视图，
/// 翻页时新的一页在滑动途中构建，拖慢滑动
struct CourseGridLines: View {
    let config: ScheduleConfig
    let rowHeight: Double
    /// 各列被课程卡跨过的节次底边（第 n 节底边被跨过 = 有课从 ≤n 节上到 >n 节）
    let covered: [Set<Int>]

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let boundaries = [config.morningSections, config.morningSections + config.afternoonSections]
        let sections = Array(1..<max(config.sectionsPerDay, 1))
        ZStack {
            SectionLinesShape(rowHeight: rowHeight, sections: sections.filter { !boundaries.contains($0) },
                              covered: covered, scale: displayScale)
                .fill(Color(.separator).opacity(0.55))
            SectionLinesShape(rowHeight: rowHeight, sections: sections.filter { boundaries.contains($0) },
                              covered: covered, scale: displayScale)
                .fill(Color(.opaqueSeparator))
        }
        .frame(height: Double(config.sectionsPerDay) * rowHeight)
    }
}

/// 第 n 节的底边线：一个物理像素高，纵坐标对齐到像素（行高常是小数，不对齐会糊成两行半透明）；
/// 相邻的空列连成一段，被课程卡跨过的列留空
private struct SectionLinesShape: Shape {
    let rowHeight: Double
    let sections: [Int]
    let covered: [Set<Int>]
    let scale: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !covered.isEmpty else { return path }
        let pixel = 1 / max(scale, 1)
        let width = rect.width / Double(covered.count)
        for section in sections {
            let y = ((rect.minY + Double(section) * rowHeight) * scale).rounded() / scale
            var runStart: Int?
            for column in 0...covered.count {
                let open = column < covered.count && !covered[column].contains(section)
                if open {
                    runStart = runStart ?? column
                } else if let first = runStart {
                    path.addRect(CGRect(x: rect.minX + Double(first) * width, y: y - pixel,
                                        width: Double(column - first) * width, height: pixel))
                    runStart = nil
                }
            }
        }
        return path
    }
}

/// 天列组（仅天列，不带节次列）：供整页使用，也可被按周分页复用。
/// 今天所在的周每分钟刷新（今天正在上的课程高亮），其他周不挂计时器。
/// Equatable 时略过点按回调：课表页翻页改页码会整体重算，已建好的几页靠 `.equatable()` 跳过重排
/// 空白格不可点、课程卡没有长按菜单：课表主要用来看，课程几乎都来自教务导入，
/// 一点就进新建/编辑容易误触（用户否决过点空白格加课、长按编辑/删除）
struct CourseGridDayColumns: View, Equatable {
    let courses: [Course]
    let config: ScheduleConfig
    let week: Int
    let showWeekend: Bool
    let todayWeek: Int
    let rowHeight: Double
    var style: CourseGridStyle = CourseGridStyle()

    var onTapCourse: ((Course) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.week == rhs.week && lhs.showWeekend == rhs.showWeekend && lhs.todayWeek == rhs.todayWeek
            && lhs.rowHeight == rhs.rowHeight && lhs.style == rhs.style
            && lhs.config == rhs.config && lhs.courses == rhs.courses
    }

    var body: some View {
        let columns = (0..<dayCount).map { visibleCourses(dayOfWeek: dayOfWeek(for: $0)) }
        if week == todayWeek {
            TimelineView(.everyMinute) { timeline in
                grid(columns, now: timeline.date)
            }
        } else {
            grid(columns, now: nil)
        }
    }

    private var dayCount: Int { showWeekend ? 7 : 5 }

    /// 该天可见课程：本周激活课程（同槽合并 + 按节次排序）在前；
    /// 开启「显示非本周课程」时，当天不激活本周的课程半透明叠放在后
    private func visibleCourses(dayOfWeek: Int) -> [Course] {
        let ofDay = courses.filter { $0.dayOfWeek == dayOfWeek }
        let active = ofDay.filter { $0.isActive(inWeek: week) }
        let merged = Self.mergeSameSlotCourses(active.sorted {
            if $0.startSection != $1.startSection { return $0.startSection < $1.startSection }
            if $0.endSection != $1.endSection { return $0.endSection > $1.endSection }
            return $0.startWeek < $1.startWeek
        })
        guard style.showNonCurrentWeekCourses else { return merged }
        let inactive = ofDay.filter { !$0.isActive(inWeek: week) }
            .sorted { $0.startSection < $1.startSection }
        // 非本周卡先渲染（底层），本周卡后渲染（上层）：同槽叠放时本周课优先可见
        return inactive + merged
    }

    static func mergeSameSlotCourses(_ sorted: [Course]) -> [Course] {
        struct Key: Hashable {
            let name: String
            let day: Int
            let start: Int
            let end: Int
            let location: String
        }
        var order: [Key] = []
        var groups: [Key: [Course]] = [:]
        for course in sorted {
            let key = Key(name: course.name, day: course.dayOfWeek,
                          start: course.startSection, end: course.endSection,
                          location: course.location)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(course)
        }
        return order.map { key in
            let group = groups[key]!
            if group.count == 1 { return group[0] }
            var merged = group[0]
            let teachers = group.map(\.teacher).filter { !$0.isEmpty }
            merged.teacher = Array(Set(teachers)).sorted().joined(separator: "、")
            merged.startWeek = group.map(\.startWeek).min() ?? 1
            merged.endWeek = group.map(\.endWeek).max() ?? 20
            return merged
        }
    }

    private func dayOfWeek(for index: Int) -> Int {
        showWeekend ? (index == 0 ? 7 : index) : index + 1
    }

    /// now 只在浏览今天所在的周时给出（其他周没有「正在上」的课）
    private func grid(_ columns: [[Course]], now: Date?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(columns.indices, id: \.self) { index in
                dayColumn(columns[index], dayOfWeek: dayOfWeek(for: index), now: now)
            }
        }
        .frame(height: Double(config.sectionsPerDay) * rowHeight, alignment: .top)
        .background(alignment: .top) {
            if style.showGridLines {
                CourseGridLines(config: config, rowHeight: rowHeight, covered: columns.map(Self.coveredLines))
            }
        }
        .clipped()
    }

    /// 这一列里被课程卡跨过的节次底边（含半透明的非本周课程卡），网格线在这些位置留空
    private static func coveredLines(_ dayCourses: [Course]) -> Set<Int> {
        dayCourses.reduce(into: Set<Int>()) { covered, course in
            guard course.endSection > course.startSection else { return }
            covered.formUnion(course.startSection..<course.endSection)
        }
    }

    private func dayColumn(_ dayCourses: [Course], dayOfWeek day: Int, now: Date?) -> some View {
        // 只有今天且正在浏览本周时才高亮「正在上」的课程
        let isToday = now.map {
            BeijingTime.isSameDay(config.dateForCourseDay(week: week, dayOfWeek: day), $0)
        } ?? false
        // 课程卡（topLeading 对齐 + offset 定位，不使用液态玻璃，
        // 否则相邻卡片会被 GlassEffectContainer 合并/变形导致偏移和吞卡）
        return ZStack(alignment: .topLeading) {
            ForEach(dayCourses) { course in
                let active = course.isActive(inWeek: week)
                CourseCardView(
                    course: course,
                    config: config,
                    rowHeight: rowHeight,
                    style: style,
                    active: active,
                    // 非本周课程不参与「正在上」高亮
                    currentProgress: isToday && active
                        ? now.flatMap {
                            config.courseProgress(
                                startSection: course.startSection, endSection: course.endSection, at: $0)
                        }
                        : nil,
                    onTap: { onTapCourse?(course) }
                )
                .padding(.horizontal, 1)
                .offset(y: Double(course.startSection - 1) * rowHeight + 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 课程卡（Apple 日历日程卡风格：浅色底 + 左色条）

/// 卡片美术是用户定的，不要改（2026-11-10 试过去掉色条、文字改成课程色的同色系深浅，
/// 被否决：「不要纯色块的，我喜欢原来那个」）
struct CourseCardView: View {
    let course: Course
    let config: ScheduleConfig
    let rowHeight: Double
    var style: CourseGridStyle = CourseGridStyle()
    /// 该课程本周是否激活（非本周课程半透明展示）
    var active: Bool = true
    /// 当前时刻正上这节课的课程时间进度（0…1，仅今天 + 本周视图生效）；
    /// nil = 非当前。高亮样式：轻微加深底色 + 课程色柔阴影 + 底部进度条
    var currentProgress: Double?
    let onTap: () -> Void

    private var isCurrent: Bool { currentProgress != nil }

    private var cardHeight: Double {
        Double(course.endSection - course.startSection + 1) * rowHeight - 2
    }

    private var courseColor: Color { course.colorValue.argbColor }

    /// 文字颜色：高亮卡白字（Apple 日历「进行中」事件风格），普通卡黑字
    private var textColor: Color { isCurrent ? .white : .primary }

    /// 课程色过亮（相对亮度 > 0.72，如浅黄/浅粉）时压暗填充背景，保证白字可读
    private var needsDarkening: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(courseColor).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.72
    }

    /// 卡高决定详情行预算：<56 → 0 行（只占一节的矮卡，见 compactContent）；<100 → 3 行；否则 5 行
    private var detailLineBudget: Int {
        if cardHeight < 56 { return 0 }
        if cardHeight < 100 { return 3 }
        return 5
    }

    var body: some View {
        Button(action: onTap) {
            // 文字只按卡片内宽排版一次：不用「色条 + VStack」的 HStack、也不给每行文字套 maxWidth 框，
            // 否则布局时每行文字还要按宽 0 / 无限宽各量一遍（中文断行昂贵，翻页建新页时最耗时的就是这里）
            VStack(alignment: .leading, spacing: 2) {
                if detailLineBudget > 0 {
                    nameText
                    // 地点去掉重复的座号（「一教A座A411」→「一教A411」），多数能一行写下
                    if !course.location.isEmpty, detailLineBudget >= 1, style.showLocation {
                        detailText(course.gridDisplayLocation, lines: 4)
                    }
                    if !course.teacher.isEmpty, detailLineBudget >= 2, style.showTeacherName {
                        detailText(course.homeDisplayTeacher, lines: 2)
                    }
                    if detailLineBudget >= 3, style.showWeeks {
                        detailText(weekRangeText, lines: 4)
                    }
                } else {
                    compactContent
                }
                Spacer(minLength: 0)
                if let progress = currentProgress {
                    // 课程时间进度条：直观表达「正在上」，替代硬描边
                    progressTrack(progress)
                }
            }
            // 左边距含 3pt 色条；高亮卡背景已是课程色实底，不画色条。
            // 左右各比旧版少 1pt：402pt 宽的屏上五天课表的文字区正好够 5 个汉字（12pt 字号 60pt），
            // 「大数据分析/及隐私保护」两行写完；少这 2pt 就成每行 4 字、多折一行
            .padding(.leading, isCurrent ? 4 : 7)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                if isCurrent {
                    // Apple 日历「进行中」高亮：课程色实底 + 白字
                    ZStack {
                        courseColor
                        if needsDarkening {
                            Color.black.opacity(0.15)
                        }
                    }
                } else {
                    ZStack(alignment: .leading) {
                        courseColor.opacity(style.cardBackgroundAlpha)
                        courseColor.frame(width: 3)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .frame(height: cardHeight)
        .contentShape(.rect(cornerRadius: 6))
        .opacity(active ? 1 : 0.5)
    }

    /// 课名、教师同主页去噪：去掉教务课序号「 (01)」与主讲标记「*」，多位教师只显示第一位加「等」
    private var nameText: some View {
        Text(course.homeDisplayName)
            .font(.system(size: style.cardFontSize, weight: isCurrent ? .bold : .semibold))
            .foregroundStyle(textColor)
            .lineLimit(6)
            .minimumScaleFactor(0.6)
    }

    /// 只占一节的矮卡：地点是关键信息，放得下就带上，放不下只留课名（旧版矮卡一律只有课名）。
    /// 矮卡很少，只有它们用 ViewThatFits 多量一遍
    @ViewBuilder
    private var compactContent: some View {
        if !course.location.isEmpty, style.showLocation {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    nameText
                    detailText(course.gridDisplayLocation, lines: 1)
                }
                nameText
            }
        } else {
            nameText
        }
    }

    private func detailText(_ text: String, lines: Int) -> some View {
        Text(text)
            .font(.system(size: max(8, style.cardFontSize - 1.5)))
            .lineLimit(lines)
            .foregroundStyle(textColor.opacity(0.85))
    }

    /// 课程时间进度条（仅高亮卡白底白字语境）：轨道白色淡铺，填充宽 = 已过时间比例
    private func progressTrack(_ progress: Double) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.25))
            GeometryReader { geo in
                Capsule().fill(Color.white)
                    .frame(width: max(4, geo.size.width * progress))
            }
        }
        .frame(height: 3)
    }

    private var weekRangeText: String {
        let base = course.startWeek == course.endWeek
            ? String(localized: "第\(course.startWeek)周")
            : String(localized: "\(course.startWeek)-\(course.endWeek) 周")
        switch course.weekType {
        case .every: return base
        case .odd: return base + String(localized: "（单）")
        case .even: return base + String(localized: "（双）")
        }
    }
}

// MARK: - 课表背景图层（set_course_style_page.dart 背景图）

/// 铺满父容器的背景图（aspectFill + 不透明度 + 可选模糊，按设置对齐裁切），路径为空时透明；
/// 供课表整页、主页（「主页也显示背景图」）与课程样式设置预览共用
struct ScheduleBackgroundLayer: View {
    @EnvironmentObject private var config: AppConfig
    @State private var image: UIImage?

    var body: some View {
        // GeometryReader 常驻（图还没读出来时是空的）：外层若是「没图就什么都没有」，
        // 放进 ZStack（主页背景）时空视图不会 onAppear，图永远读不出来
        GeometryReader { geo in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height,
                           alignment: config.backgroundImageAlignment.alignment)
                    .modifier(BackgroundBlur(radius: config.backgroundImageBlur))
                    .clipped()
            }
        }
        .opacity(config.backgroundImageOpacity)
        .onAppear { reload() }
        // 换图时路径不变，看计数（见 AppConfig.backgroundImageRevision）
        .onChange(of: config.backgroundImageRevision) { _, _ in reload() }
    }

    private func reload() {
        image = BackgroundImageStore.loadUIImage(atPath: config.backgroundImagePath)
    }
}

/// 背景图模糊：半径为 0（默认）时不加 blur，渲染与没有这项设置时完全一样
private struct BackgroundBlur: ViewModifier {
    let radius: Double

    func body(content: Content) -> some View {
        if radius > 0 {
            // opaque：边缘不向透明晕开（否则模糊后四周一圈发白）
            content.blur(radius: radius, opaque: true)
        } else {
            content
        }
    }
}
