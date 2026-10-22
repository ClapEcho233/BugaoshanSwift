import SwiftUI

// MARK: - 校园跑共用展示：任务状态、任务行、路线摘要、星期选择

extension ChingaoRunState {
    var title: LocalizedStringKey {
        switch self {
        case .preparing: "准备中"
        case .running: "跑步中"
        case .submitting: "提交中"
        case .verifying: "确认入库中"
        case .completed: "已入库"
        case .invalid: "无效"
        case .unconfirmed: "未确认入库"
        case .unknown: "结果未知"
        case .failed: "失败"
        case .cancelled: "已取消"
        case .interrupted: "已中断"
        case .skipped: "已跳过"
        case .unrecognized: "未知状态"
        }
    }

    var symbol: String {
        switch self {
        case .preparing: "hourglass"
        case .running: "figure.run"
        case .submitting: "arrow.up"
        case .verifying: "magnifyingglass"
        case .completed: "checkmark"
        case .invalid: "xmark"
        case .unconfirmed, .unknown, .unrecognized: "questionmark"
        case .failed: "exclamationmark"
        case .cancelled: "minus"
        case .interrupted: "pause.fill"
        case .skipped: "forward.fill"
        }
    }

    var tint: Color {
        switch self {
        case .preparing, .submitting, .verifying: .blue
        case .running, .completed: .green
        case .invalid, .failed: .red
        case .unconfirmed, .unknown, .interrupted: .orange
        case .cancelled, .skipped, .unrecognized: .gray
        }
    }

    /// 可手动「查询入库结果」的状态（同服务端 Reconcile 的放行条件，另需已有运动 ID）
    var canReconcile: Bool {
        switch self {
        case .unknown, .unconfirmed, .completed, .invalid, .verifying: true
        default: false
        }
    }
}

/// 创高判定的标签与颜色（创高成绩徽标、任务详情「结果」行；待审核用橙色，同 App Store 审核「等待审核」的惯例）
extension ChingaoRecord.Verdict {
    var title: LocalizedStringKey {
        switch self {
        case .pendingReview: "待审核"
        case .approved: "审核通过"
        case .valid: "有效"
        case .invalid: "无效"
        case .undetermined: "待定"
        }
    }

    var tint: Color {
        switch self {
        case .pendingReview: .orange
        case .approved, .valid: .green
        case .invalid: .red
        case .undetermined: .gray
        }
    }
}

/// 任务的呈现：已入库（completed）再按创高审核结果细分为「待审核 / 审核通过」——
/// 用户反馈过两者只能靠详情里的审核状态码区分；其余状态同 ChingaoRunState
extension ChingaoRun {
    private var reviewVerdict: ChingaoRecord.Verdict? {
        state == .completed ? result?.verdict : nil
    }

    var title: LocalizedStringKey {
        switch reviewVerdict {
        case .pendingReview: "待审核"
        case .approved: "审核通过"
        default: state.title
        }
    }

    var symbol: String {
        reviewVerdict == .pendingReview ? "clock" : state.symbol
    }

    var tint: Color {
        reviewVerdict == .pendingReview ? .orange : state.tint
    }
}

/// 已连接守护服务器后的加载门：加载中 / 服务器旧镜像没有校园跑 / 加载失败（校园跑页与校园跑设置页共用）
struct ChingaoAvailabilityOverlay: View {
    @ObservedObject var model: ChingaoModel

    var body: some View {
        switch model.availability {
        case .loading:
            ProgressView()
                .stateOverlayBackground()
        case .unsupported:
            ContentUnavailableView {
                Label("服务器未提供校园跑", systemImage: "arrow.up.circle")
            } description: {
                Text("请把守护服务器更新到最新镜像后重试。")
            } actions: {
                Button("重试") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
            }
            .stateOverlayBackground()
        case .failed(let message):
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("重试") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
            }
            .stateOverlayBackground()
        case .ready:
            EmptyView()
        }
    }
}

/// 任务状态圆标（实心色底 + 白色符号）
struct ChingaoStateIcon: View {
    let run: ChingaoRun
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            Circle().fill(run.tint.gradient)
            Image(systemName: run.symbol)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum ChingaoFormat {
    /// 10月17日 周六 19:30（北京时间）
    static func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated).hour().minute().beijingTime)
    }

    /// 20:59（北京时间）
    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().beijingTime)
    }

    /// 秒 → 12:03 / 1:02:03
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return Duration.seconds(total).formatted(.time(pattern: total >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func number(_ value: Double, digits: ClosedRange<Int> = 0...1) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    /// 上游字符串数值（"3.60"）原样保留小数位，非数值返回 nil
    static func upstreamNumber(_ text: String) -> String? {
        Double(text) == nil ? nil : text
    }

    /// 上游摘要文案，去掉首尾空白（实测「有效，纳入考核的跑步次数1次」末尾带空格）；空串返回 nil
    static func tip(_ record: ChingaoRecord) -> String? {
        let tip = record.tip.trimmingCharacters(in: .whitespacesAndNewlines)
        return tip.isEmpty ? nil : tip
    }

    /// 无效原因：「数据异常（原因码 24）」/「未达到指定的公里数」
    static func invalidReason(_ record: ChingaoRecord) -> String? {
        guard record.verdict == .invalid else { return nil }
        let code = record.invalidReason
        if let text = ChingaoRecord.reasonText(code: code) { return text }
        let tip = record.tip.isEmpty ? String(localized: "无效") : record.tip
        return code.isEmpty ? tip : String(localized: "\(tip)（原因码 \(code)）")
    }
}

/// 任务行：状态圆标 + 状态/来源 + 时间与摘要（任务列表、主页「最近一次」共用）
struct ChingaoRunRow: View {
    let run: ChingaoRun

    var body: some View {
        HStack(spacing: 12) {
            ChingaoStateIcon(run: run)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(run.title)
                        .font(.body.weight(.medium))
                    sourceLabel
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var sourceLabel: Text {
        run.isScheduled ? Text("定时") : Text("手动")
    }

    private var subtitle: String {
        var parts = [ChingaoFormat.dateTime(run.beginDate ?? run.createdDate)]
        if let record = run.result {
            if let km = ChingaoFormat.upstreamNumber(record.odometer) {
                parts.append(String(localized: "\(km) 公里"))
            }
            if let reason = ChingaoFormat.invalidReason(record) {
                parts.append(reason)
            }
        } else if !run.error.isEmpty, run.state != .running {
            parts.append(run.error)
        }
        return parts.joined(separator: " · ")
    }
}

enum ChingaoRouteSummary {
    /// 2.03 公里 · 往返
    static func text(_ route: ChingaoRoute) -> String {
        let km = ChingaoFormat.number(route.lengthMeters / 1000, digits: 2...2)
        let kind = route.isClosed ? String(localized: "闭环") : String(localized: "往返")
        return String(localized: "\(km) 公里 · \(kind)")
    }

    /// 2.03 公里 · 往返 · WGS-84 · 41 个点
    static func detail(_ route: ChingaoRoute) -> String {
        let system = route.coordinateSystem == "gcj02" ? "GCJ-02" : "WGS-84"
        let points = String(localized: "\(route.points.count) 个点")
        return [text(route), system, points].joined(separator: " · ")
    }
}

/// 星期多选（一…日 圆钮，周一=1…周日=7）
struct ChingaoWeekdayPicker: View {
    @Binding var selection: [Int]

    /// 动态键：与课表/校历列头共用目录里的「一…日」
    private static let labels = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...7, id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    if isOn {
                        selection.removeAll { $0 == day }
                    } else {
                        selection = (selection + [day]).sorted()
                    }
                } label: {
                    Text(LocalizedStringKey(Self.labels[day - 1]))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(width: 36, height: 36)
                        .background(isOn ? Color.accentColor : Color(.tertiarySystemFill), in: Circle())
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}
