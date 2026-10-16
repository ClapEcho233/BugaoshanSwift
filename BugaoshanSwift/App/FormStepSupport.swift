import SwiftUI

// 守护类设置页（电费守护、校园跑）共用的表单小组件：步骤状态徽标、行内提示、带转圈的按钮文字

/// 步骤完成状态（分区标题右侧）
struct StepBadge {
    let text: LocalizedStringKey
    let symbol: String
    let tint: Color

    static func done(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "checkmark.circle.fill", tint: .green)
    }

    static func todo(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "exclamationmark.circle.fill", tint: .orange)
    }

    static func off(_ text: LocalizedStringKey) -> StepBadge {
        StepBadge(text: text, symbol: "minus.circle.fill", tint: .secondary)
    }
}

struct StepHeader: View {
    let title: LocalizedStringKey
    let badge: StepBadge?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let badge {
                HStack(spacing: 4) {
                    Image(systemName: badge.symbol)
                    Text(badge.text)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(badge.tint)
                .textCase(nil)
            }
        }
    }
}

/// 行内提示：图标 + 说明文字（手排 Image + Text，List 行内不用 Label）
struct NoticeRow<Content: View>: View {
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            content
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

/// 按钮文字 + 进行中转圈（表单行内按钮：转圈靠右；紧凑按钮：转圈替换文字）
struct ProgressButtonLabel: View {
    let title: LocalizedStringKey
    let isLoading: Bool
    var trailing = true

    var body: some View {
        if trailing {
            HStack {
                Text(title)
                Spacer()
                if isLoading {
                    ProgressView()
                }
            }
        } else {
            ZStack {
                Text(title)
                    .opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
    }
}
