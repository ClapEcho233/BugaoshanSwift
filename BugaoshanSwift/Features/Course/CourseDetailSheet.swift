import SwiftUI

/// 课程详情弹层（对应 course_detail_sheet.dart）：原生导航栏（关闭/编辑/删除）+ 信息列表。
/// 课程名常很长，不放导航栏（会被截断），作为列表页眉完整换行显示
struct CourseDetailSheet: View {
    let course: Course
    let config: ScheduleConfig
    let onClose: () -> Void
    let onEdit: (Course) -> Void
    let onDelete: (String) -> Void

    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    infoRow(icon: "calendar", tint: .teal, text: weekText)
                    infoRow(icon: "clock", tint: .orange, text: sectionTimeText)
                    if !course.teacher.isEmpty {
                        infoRow(icon: "person", tint: .blue, text: course.teacher)
                    }
                    if !course.location.isEmpty {
                        infoRow(icon: "mappin.and.ellipse", tint: .red, text: course.location)
                    }
                } header: {
                    Text(verbatim: course.name)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                        .listRowInsets(.horizontal, 0)
                }
                .headerProminence(.increased)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close, action: onClose)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    Button {
                        onEdit(course)
                    } label: {
                        Label("编辑", systemImage: "square.and.pencil")
                    }
                }
            }
            .confirmationDialog("删除这门课？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    onDelete(course.id)
                }
            }
        }
    }

    /// 组合文案逐段用 String(localized:) 取本地化值，避免拼接中文硬编码进 Text(String)
    private var weekText: String {
        let base = course.startWeek == course.endWeek
            ? String(localized: "第 \(course.startWeek) 周")
            : String(localized: "\(course.startWeek)-\(course.endWeek) 周")
        switch course.weekType {
        case .every: return base
        case .odd: return base + String(localized: " · 单周")
        case .even: return base + String(localized: " · 双周")
        }
    }

    private var sectionTimeText: String {
        var text = String(localized: "第 \(course.startSection)-\(course.endSection) 节")
        if course.startSection <= config.timeSlots.count,
           course.endSection <= config.timeSlots.count {
            let start = config.timeSlots[course.startSection - 1]
            let end = config.timeSlots[course.endSection - 1]
            text += "   \(start.format(true)) - \(end.format(false))"
        }
        return text
    }

    private func infoRow(icon: String, tint: Color, text: String) -> some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(tint)
        }
    }
}
