import SwiftUI

/// 考表页：未开始的考试一场一张卡片（日期块 + 课名 + 倒计时，下面「时间 | 考场 | 座位号」三栏大字），
/// 时间待定、已结束的收成紧凑行；右上角导出 ICS
struct ExamPlanPage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var exams: [ExamInfo] = []
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var needsLogin = false
    @State private var errorMessage: String?
    @State private var showExportSheet = false

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    var body: some View {
        // 单一稳定列表 + 状态覆盖层：加载前后不替换视图，导航栏按钮不被重建
        examList
            .overlay {
                // 下拉刷新时空态保持不变，不再叠一个「加载中…」（刷新控件已在转）。
                // 此时列表无行、画的是白底，各分支自带分组底色（否则加载中白底、考试回来变灰底）
                PullRefreshReader { pulling in
                    if needsLogin {
                        ScuLoginRequiredView()
                    } else if let errorMessage, exams.isEmpty {
                        ContentUnavailableView {
                            Label("加载失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("重试") {
                                Task { await load() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .stateOverlayBackground()
                    } else if exams.isEmpty && (!hasLoaded || (isLoading && !pulling)) {
                        ProgressView("加载中…")
                            .stateOverlayBackground()
                    } else if exams.isEmpty {
                        ContentUnavailableView(
                            "暂无考试安排",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("考试周临近时会在这里显示"))
                            .stateOverlayBackground()
                    }
                }
            }
            .navigationTitle("考表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showExportSheet = true
                    } label: {
                        Label("导出到日历", systemImage: "calendar.badge.plus")
                    }
                    .disabled(exams.isEmpty)
                }
            }
            .onAppear {
                // 缓存（主页后台拉过的考表）在首帧前同步摆出，再刷新；失败时保留缓存
                if exams.isEmpty {
                    exams = initialExams
                }
            }
            .task {
                if !hasLoaded {
                    await load()
                }
            }
            .onScuSignIn {
                if needsLogin { await load() }
            }
            .pageRefreshable {
                await load()
            }
            .sheet(isPresented: $showExportSheet) {
                IcsPreviewSheet(
                    title: String(localized: "考表日历"),
                    fileName: "SCU_Exams.ics",
                    content: IcsBuilder.examIcs(exams: exams)
                )
            }
    }

    private var examList: some View {
        // 倒计时、进行中、已结束随时间推移，每分钟重算分组
        TimelineView(.everyMinute) { context in
            let now = currentNow(context.date)
            let sections = ExamPlanSections.make(exams, now: now)
            List {
                ForEach(Array(sections.upcoming.enumerated()), id: \.element.id) { index, entry in
                    Section {
                        ExamUpcomingCard(entry: entry, now: now)
                    } header: {
                        if index == 0 {
                            Text("待考 · \(sections.upcoming.count)")
                        }
                    } footer: {
                        if index == sections.upcoming.count - 1, BeijingTime.deviceDiffers(at: now) {
                            Text("时间均为北京时间")
                        }
                    }
                }
                if !sections.undated.isEmpty {
                    Section {
                        ForEach(sections.undated) { exam in
                            ExamUndatedRow(exam: exam)
                        }
                    } header: {
                        Text("时间待定 · \(sections.undated.count)")
                    }
                }
                if !sections.past.isEmpty {
                    Section {
                        ForEach(sections.past) { entry in
                            ExamPastRow(entry: entry)
                        }
                    } header: {
                        Text("已结束 · \(sections.past.count)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
        }
    }

    private var initialExams: [ExamInfo] {
        #if DEBUG
        if ExamPlanMock.isActive { return ExamPlanMock.exams }
        #endif
        return environment.examSchedule.exams
    }

    private func currentNow(_ date: Date) -> Date {
        #if DEBUG
        if ExamPlanMock.isActive { return ExamPlanMock.now }
        #endif
        return date
    }

    private func load() async {
        #if DEBUG
        if ExamPlanMock.isActive {
            exams = ExamPlanMock.exams
            hasLoaded = true
            return
        }
        #endif
        guard await environment.scuSessionReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            exams = try await api.fetchExamPlan()
            errorMessage = nil
            // 同步主页「近期考试」缓存
            environment.examSchedule.update(exams, owner: await environment.scuAuth.principal)
        } catch let error as SCUError where error.isUnauthenticated {
            // 统一认证仍可用（子系统 SSO 被拒等）时显示错误、可重试，不写「未登录」
            if await environment.isSignedOut(after: error) {
                needsLogin = true
            } else {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 未开始

/// 一场未开始（或进行中）的考试
private struct ExamUpcomingCard: View {
    let entry: HomeExamEntry
    let now: Date

    private var exam: ExamInfo { entry.exam }
    private var interval: DateInterval { entry.interval }
    private var isOngoing: Bool { interval.start <= now }
    /// 距开考的北京日天数（今天 0）
    private var days: Int { interval.start.days(since: now) }
    /// 三天内橙色提醒（同主页「近期考试」）
    private var tint: Color { !isOngoing && days <= 3 ? .orange : Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                HomeDateBadge(date: interval.start, tint: tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: exam.displayName)
                        .font(.headline)
                        .lineLimit(2)
                    Text(verbatim: subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                countdown
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }

            // 顶端对齐：考场说明折成两行时三个大字仍在同一行
            HStack(alignment: .top, spacing: 4) {
                // 大字只写开考时刻，三栏宽度相近；结束时刻与时长写在下面
                ExamStatCell(caption: durationCaption) {
                    Text(verbatim: BeijingTime.format(interval.start, pattern: "HH:mm"))
                }
                Divider()
                if let place = exam.place {
                    ExamStatCell(caption: place.area.map { Text(verbatim: $0) } ?? Text("考场")) {
                        Text(verbatim: place.room)
                    }
                } else {
                    ExamStatCell(caption: Text("考场")) {
                        Text("待定")
                    }
                }
                if let seat = exam.seat {
                    Divider()
                    ExamStatCell(caption: Text("座位号")) {
                        Text(verbatim: seat)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if let ticket = exam.ticket {
                HStack(spacing: 8) {
                    Text("准考证号")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(verbatim: ticket)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                .font(.subheadline)
            }
            if let notice = exam.notice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(verbatim: notice)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline)
                .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
        .integralHeight()
        .accessibilityElement(children: .combine)
    }

    /// 「期中考试 · 周六 · 第 10 周」
    private var subtitle: String {
        var parts: [String] = []
        if let kind = exam.kindLabel { parts.append(kind) }
        parts.append(interval.start.formatted(Date.FormatStyle().weekday(.abbreviated).beijingTime))
        if let week = Int(exam.week) {
            let weekText = String(localized: "第 \(week) 周")
            parts.append(weekText)
        }
        return parts.joined(separator: " · ")
    }

    /// 「至 18:00 · 90 分钟」；进行中写还剩多久
    private var durationCaption: Text {
        if isOngoing {
            return HomeDuration.remaining(max(1, Int(ceil(interval.end.timeIntervalSince(now) / 60))))
        }
        let end = BeijingTime.format(interval.end, pattern: "HH:mm")
        // 考试时长习惯按分钟说（「120 分钟」）
        return Text("至 \(end) · \(Int(interval.duration / 60)) 分钟")
    }

    @ViewBuilder
    private var countdown: some View {
        if isOngoing {
            Text("进行中")
                .foregroundStyle(Color.accentColor)
        } else if days == 0 {
            let minutes = Int(ceil(interval.start.timeIntervalSince(now) / 60))
            Group {
                if minutes < 60 {
                    HomeDuration.until(max(1, minutes))
                } else {
                    Text("今天")
                }
            }
            .foregroundStyle(.orange)
        } else if days == 1 {
            Text("明天")
                .foregroundStyle(.orange)
        } else {
            Text("\(days) 天后")
                .foregroundStyle(days <= 3 ? Color.orange : Color.secondary)
        }
    }
}

/// 三栏数字（同二课详情的「学时 | 星级 | 名额」），说明文字可以是数据（考场所在校区与楼）
private struct ExamStatCell<Value: View>: View {
    let caption: Text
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
            caption
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 时间待定 / 已结束

/// 时间未定（教务写「未知」）的考试：考试名称、地点、座位号有就写
private struct ExamUndatedRow: View {
    let exam: ExamInfo

    @ScaledMetric(relativeTo: .title3) private var badgeSize: CGFloat = 48

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: badgeSize, height: badgeSize)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: exam.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .integralHeight()
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if let kind = exam.kindLabel { parts.append(kind) }
        if let place = exam.place {
            parts.append([place.area, place.room].compactMap { $0 }.joined(separator: " · "))
        }
        if let seat = exam.seat {
            let seatText = String(localized: "座位号 \(seat)")
            parts.append(seatText)
        }
        return parts.joined(separator: " · ")
    }
}

/// 已结束的考试：灰色日期块 + 课名 + 考试名称 · 时间 · 教室
private struct ExamPastRow: View {
    let entry: HomeExamEntry

    var body: some View {
        HStack(spacing: 12) {
            HomeDateBadge(date: entry.interval.start, tint: .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.exam.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(verbatim: detail)
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if let kind = entry.exam.kindLabel { parts.append(kind) }
        let start = BeijingTime.format(entry.interval.start, pattern: "HH:mm")
        let end = BeijingTime.format(entry.interval.end, pattern: "HH:mm")
        parts.append("\(start)–\(end)")
        if let room = entry.exam.place?.room { parts.append(room) }
        return parts.joined(separator: " · ")
    }
}

#if DEBUG
/// 考表页截图用模拟数据（启动参数 `-ExamPlanMock 1`）：固定考表 + 固定时刻 2026-11-07 17:00
/// （概率统计进行中、明天大学物理、一场已结束、一场带准考证号与提示、一场时间待定），
/// 不发请求、不写考表缓存
enum ExamPlanMock {
    static var isActive: Bool { UserDefaults.standard.bool(forKey: "ExamPlanMock") }

    static let now = BeijingTime.date(year: 2026, month: 11, day: 7, hour: 17)

    static let exams: [ExamInfo] = [
        ExamInfo(courseName: "（201018020-03）线性代数", week: "9", date: "2026-10-31", weekday: "星期六",
                 timeRange: "14:00-16:00", location: "江安 第一教学楼B座 B204", seatNumber: "32",
                 ticketNumber: "", tip: "无", examName: "期中考试"),
        ExamInfo(courseName: "（201018030-41）概率统计（理工）", week: "10", date: "2026-11-07", weekday: "星期六",
                 timeRange: "16:30-18:00", location: "江安 综合楼C座 C206", seatNumber: "18",
                 ticketNumber: "", tip: "无", examName: "期中考试"),
        ExamInfo(courseName: "（202028020-08）大学物理（理工）Ⅲ-2", week: "11", date: "2026-11-08", weekday: "星期日",
                 timeRange: "16:30-18:00", location: "江安 综合楼C座 C303", seatNumber: "55",
                 ticketNumber: "", tip: "无", examName: "期中考试"),
        ExamInfo(courseName: "（311066030-01）马克思主义基本原理", week: "19", date: "2027-01-05", weekday: "星期二",
                 timeRange: "08:30-10:30", location: "望江 基础教学楼A座 A305", seatNumber: "7",
                 ticketNumber: "202601050123", tip: "请携带学生证与身份证，开考 15 分钟后不得入场", examName: "期末考试"),
        ExamInfo(courseName: "（202135030-02）程序设计基础", week: "", date: "未知", weekday: "未知",
                 timeRange: "未知", location: "未知", seatNumber: "未知",
                 ticketNumber: "", tip: "无", examName: "期末考试"),
    ]
}
#endif
