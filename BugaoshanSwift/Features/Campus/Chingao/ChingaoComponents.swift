import MapKit
import SwiftUI

// MARK: - 校园跑共用展示：任务状态、任务行、路线地图、星期选择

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

/// 状态圆标（实心色底 + 白色符号）
struct ChingaoStateIcon: View {
    let state: ChingaoRunState
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            Circle().fill(state.tint.gradient)
            Image(systemName: state.symbol)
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

    /// 无效原因：「数据异常（原因码 24）」/「未达到指定的公里数」
    static func invalidReason(_ record: ChingaoRecord) -> String? {
        guard record.validity == .invalid else { return nil }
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
            ChingaoStateIcon(state: run.state)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(run.state.title)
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

/// 路线 + 场地围栏地图（GCJ-02）。interactive = false 时作表单内静态预览
struct ChingaoRouteMap: View {
    let route: ChingaoRoute?
    let field: ChingaoField?
    var interactive = false

    var body: some View {
        let polygon = field?.boundaryPolygon ?? []
        let path = route?.gcjCoordinates ?? []
        Map(initialPosition: .automatic, interactionModes: interactive ? .all : []) {
            if polygon.count >= 3 {
                MapPolygon(coordinates: polygon)
                    .foregroundStyle(Color.black.opacity(0.06))
                    .stroke(Color.gray, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
            if path.count >= 2 {
                MapPolyline(coordinates: path)
                    .stroke(Self.routeColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            if let start = path.first {
                Annotation("起点", coordinate: start, anchor: .center) {
                    Circle()
                        .fill(Self.routeColor)
                        .stroke(.white, lineWidth: 2)
                        .frame(width: 12, height: 12)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControlVisibility(interactive ? .automatic : .hidden)
    }

    /// 地图内容不继承 App 主题色（Color.accentColor 在 Map 里解析成系统蓝），固定用蓝色，图例同色
    static let routeColor = Color.blue
}

/// 全屏路线地图
struct ChingaoMapPage: View {
    let route: ChingaoRoute
    let field: ChingaoField?

    var body: some View {
        ChingaoRouteMap(route: route, field: field, interactive: true)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(Text(verbatim: route.name))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaBar(edge: .bottom) {
                HStack(spacing: 16) {
                    legend(color: ChingaoRouteMap.routeColor, text: Text(verbatim: ChingaoRouteSummary.text(route)))
                    if let field, field.boundaryPolygon.count >= 3 {
                        legend(color: .gray, text: Text("\(field.name) 围栏"))
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(in: Capsule())
                .padding(.bottom, 8)
            }
    }

    private func legend(color: Color, text: Text) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 14, height: 4)
            text
        }
    }
}

enum ChingaoRouteSummary {
    /// 2.03 公里 · 往返
    static func text(_ route: ChingaoRoute) -> String {
        let km = ChingaoFormat.number(route.lengthMeters / 1000, digits: 2...2)
        let kind = route.isClosed ? String(localized: "闭环") : String(localized: "往返")
        return String(localized: "\(km) 公里 · \(kind)")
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
