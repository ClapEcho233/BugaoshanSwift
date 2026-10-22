import SwiftUI
import WidgetKit

extension Color {
    /// ARGB 整数（课程色、主题色的存储格式，与 App 端一致）
    init(argb value: Int) {
        let argb = UInt32(truncatingIfNeeded: value)
        self.init(
            .sRGB,
            red: Double((argb >> 16) & 0xFF) / 255,
            green: Double((argb >> 8) & 0xFF) / 255,
            blue: Double(argb & 0xFF) / 255,
            opacity: Double((argb >> 24) & 0xFF) / 255
        )
    }
}

enum WidgetTheme {
    /// App 的主题强调色（App 镜像到 App Group；未设置时为系统蓝，同 App 默认）
    static var accent: Color {
        let argb = WidgetShared.defaults?.integer(forKey: WidgetShared.themeColorKey) ?? 0
        guard argb != 0, (UInt32(truncatingIfNeeded: argb) >> 24) != 0 else { return .blue }
        return Color(argb: argb)
    }

    /// 校历事件类型色（同 App 端 AcademicCalendarEvent.tint）
    static func tint(forEventTag tag: String) -> Color {
        switch tag {
            case "holiday": return .red
            case "exam": return .orange
            case "start": return .green
            case "course": return .purple
            default: return .indigo
        }
    }
}

/// 日历样式的日期块：上「10月」下「20」（同主页 HomeDateBadge，尺寸按小组件收紧）
struct WidgetDateBadge: View {
    let date: Date
    let tint: Color
    var size: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: schoolFormat(date, template: "MMM"))
                .font(.system(size: size * 0.27, weight: .bold))
                .foregroundStyle(tint)
                .widgetAccentable()
            Text(verbatim: schoolFormat(date, pattern: "d"))
                .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: size, height: size)
        .background(tint.opacity(0.14), in: .rect(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// 桌面小组件的空态：图标 + 标题 + 说明，居中
struct WidgetEmptyState: View {
    let symbol: String
    let title: Text
    var subtitle: Text?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .widgetAccentable()
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if let subtitle {
                subtitle
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 小组件标题行：图标 + 名称（caption 粗体），右侧可带附注
struct WidgetTitleRow<Trailing: View>: View {
    let symbol: String
    let title: Text
    let tint: Color
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .widgetAccentable()
            title
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            trailing
                .foregroundStyle(.secondary)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }
}

extension WidgetTitleRow where Trailing == EmptyView {
    init(symbol: String, title: Text, tint: Color) {
        self.init(symbol: symbol, title: title, tint: tint) { EmptyView() }
    }
}

enum WidgetText {
    /// 距某天的倒计时：今天 / 明天 / N 天后
    static func countdown(days: Int) -> Text {
        switch days {
            case ...0: return Text("今天")
            case 1: return Text("明天")
            default: return Text("\(days) 天后")
        }
    }

    /// 页眉的学期状态：第 N 周 / 未开学 / 放假中
    static func term(_ status: TermStatus) -> Text {
        switch status {
            case .inTerm(let week, _): return Text("第\(week)周")
            case .beforeTerm: return Text("未开学")
            case .afterTerm: return Text("放假中")
        }
    }

    /// 校历事件的时间说明：进行中（· 还剩 N 天）/ 明天 / N 天后（同主页校历行）
    static func eventTiming(_ event: WidgetCalendarEvent, now: Date) -> Text {
        if event.isActive(on: now) {
            let left = schoolDays(from: now, to: event.lastDay) + 1
            return left > 1 ? Text("进行中 · 还剩 \(left) 天") : Text("进行中")
        }
        return countdown(days: schoolDays(from: now, to: event.start))
    }
}

extension View {
    /// 统一的小组件底与点按跳转
    func widgetChrome(opening dockId: String) -> some View {
        widgetChrome(link: WidgetLink.open(dockId))
    }

    func widgetChrome(link: URL) -> some View {
        self
            // 系统「清透/着色」外观会去掉这层底，改用液态玻璃或系统着色
            .containerBackground(Color(.systemBackground), for: .widget)
            .widgetURL(link)
    }
}
