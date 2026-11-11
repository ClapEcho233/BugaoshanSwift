import SwiftUI

// MARK: - 共用组件

/// 课程成绩行：课程名 + 类型/学分/绩点，右侧成绩（不及格标红）
struct QeCourseScoreRow: View {
    let course: QeCourseScore

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.courseName)
                    .font(.subheadline.weight(.medium))
                Text(verbatim: meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(verbatim: course.score.isEmpty ? "-" : course.score)
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(isFailing ? Color.red : Color.primary)
        }
        .padding(.vertical, 1)
    }

    private var meta: String {
        var parts: [String] = []
        if !course.courseTypeName.isEmpty { parts.append(course.courseTypeName) }
        if !course.credit.isEmpty { parts.append(String(localized: "\(course.credit) 学分")) }
        if !course.gradePoint.isEmpty { parts.append(String(localized: "绩点 \(course.gradePoint)")) }
        if !course.makeupScore.isEmpty { parts.append(String(localized: "补考 \(course.makeupScore)")) }
        return parts.joined(separator: " · ")
    }

    private var isFailing: Bool {
        guard let value = Double(course.score) else { return false }
        return value < 60
    }
}

/// 大数字统计格（与成绩页统计同一视觉语言）
struct QeStatCell: View {
    let title: LocalizedStringKey
    let value: String
    var highlight: Color? = nil
    var font: Font = .title3.bold()

    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: display)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(highlight ?? Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var display: String {
        let trimmed = QeScoreText.trimmed(value)
        return trimmed.isEmpty ? "-" : trimmed
    }
}

/// 列表卡片元信息行：固定宽度小图标 + 单行文字
/// （不用 Label：List 行内复合布局里 Label 图标会被放大、错位）
struct QeMetaLine: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .frame(width: 14)
            Text(verbatim: text)
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// 小胶囊徽标
struct QeBadge: View {
    private let text: Text
    let tint: Color

    init(text: LocalizedStringKey, tint: Color) {
        self.text = Text(text)
        self.tint = tint
    }

    init(verbatim: String, tint: Color) {
        self.text = Text(verbatim: verbatim)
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
