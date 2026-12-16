import SwiftUI

/// 编辑表单的入参：目标草稿 + 这门课的全部课序号（从队列打开时为 nil，表单里现查）
struct GrabEditorContext: Identifiable {
    let id = UUID()
    var target: GrabTarget
    var classes: [OfferedClass]?
    /// 新加入队列（「加入队列」）还是编辑已有目标（「保存」+「移出队列」）
    var isNew: Bool
}

/// 抢课目标编辑：想要的课序号（拖动排优先级）→ 可添加的课序号 → 换课（抢到前先退）→ 移出队列。
/// 常驻编辑态，拖动手柄始终可见（同 Dock 设置）
struct GrabTargetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: CourseSelectModel
    @ObservedObject var grab: CourseGrabCenter
    let isNew: Bool

    @State private var target: GrabTarget
    @State private var classes: [OfferedClass]?
    @State private var loadError: String?
    @State private var confirmRemove = false

    init(context: GrabEditorContext, model: CourseSelectModel, grab: CourseGrabCenter) {
        self.model = model
        self.grab = grab
        self.isNew = context.isNew
        _target = State(initialValue: context.target)
        _classes = State(initialValue: context.classes)
    }

    private func offered(_ classId: String) -> OfferedClass? {
        classes?.first { $0.classId == classId }
    }

    /// 可添加的课序号：不含已在列表里的，也不含现在已选的那个班（换班时它是要退掉的）
    private var addable: [OfferedClass] {
        let current = model.selectedClass(of: target.courseId)?.classId
        return (classes ?? []).filter { !target.classIds.contains($0.classId) && $0.classId != current }
    }

    /// 可选的「先退」：已选课程里除了这门课自己想要的班
    private var droppable: [SelectedCourse] {
        (model.selected ?? []).filter { !($0.courseId == target.courseId && target.classIds.contains($0.classId)) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(target.classIds, id: \.self) { classId in
                        HStack(spacing: 12) {
                            Button {
                                withAnimation { target.classIds.removeAll { $0 == classId } }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.white, Color.red)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("移除 \(classId) 班"))
                            classLabel(classId)
                        }
                    }
                    .onMove { from, to in
                        target.classIds.move(fromOffsets: from, toOffset: to)
                    }
                } header: {
                    Text("想要的课序号")
                } footer: {
                    Text("有余量时从上往下取第一个；拖动调整优先级。")
                }

                if classes == nil {
                    Section {
                        if let loadError {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(verbatim: loadError).foregroundStyle(.secondary)
                                Button("重试") { Task { await loadClasses() } }
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在读取课序号…").foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if !addable.isEmpty {
                    Section("其他课序号") {
                        ForEach(addable) { offered in
                            Button {
                                withAnimation { target.classIds.append(offered.classId) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.white, Color.green)
                                    classLabel(offered.classId)
                                }
                            }
                        }
                    }
                }

                Section {
                    Picker("抢到前先退", selection: $target.dropFirst) {
                        Text("不退").tag(ClassRef?.none)
                        ForEach(droppable) { course in
                            Text("\(course.name) \(course.classId) 班").tag(ClassRef?.some(course.ref))
                        }
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("换课")
                } footer: {
                    Text("抢到余量后先退掉这门课再提交；没选上会立刻尝试选回。退课与选回之间名额可能被别人抢走，选回失败时这门课会停下并提醒你。")
                }

                if !isNew {
                    Section {
                        Button("移出队列", role: .destructive) {
                            confirmRemove = true
                        }
                        .confirmationDialog("把「\(target.name)」移出抢课队列？", isPresented: $confirmRemove,
                                            titleVisibility: .visible) {
                            Button("移出队列", role: .destructive) {
                                grab.remove(target.courseId)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(Text(verbatim: target.name))
            .navigationSubtitle(Text(verbatim: target.courseId))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "加入队列" : "保存") {
                        var saved = target
                        // 改了设置的「需处理」目标重新开始抢
                        if case .needsAttention = saved.status { saved.status = .active }
                        grab.upsert(saved)
                        dismiss()
                    }
                    .disabled(target.classIds.isEmpty)
                }
            }
            .task {
                if classes == nil { await loadClasses() }
            }
        }
    }

    private func classLabel(_ classId: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("\(classId) 班")
                    .foregroundStyle(Color.primary)
                // 也用在「其他课序号」的 Button 里：Button 内 .secondary 会染成主题色，显式写颜色
                if let teacher = offered(classId)?.teacher.trimmingCharacters(in: .whitespaces), !teacher.isEmpty {
                    Text(verbatim: teacher)
                        .foregroundStyle(Color.secondary)
                }
            }
            if let offered = offered(classId) {
                Text(verbatim: ([CourseSelectFormat.seats(offered)] + offered.sessions.map(CourseSelectFormat.session))
                    .joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    private func loadClasses() async {
        loadError = nil
        do {
            classes = try await model.search(CourseQuery(keyword: target.courseId)).filter { $0.courseId == target.courseId }
        } catch {
            loadError = error.localizedDescription
        }
    }
}
