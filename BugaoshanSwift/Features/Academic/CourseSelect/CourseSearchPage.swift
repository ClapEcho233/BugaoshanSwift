import SwiftUI

/// 搜课：按课程号或课名查（不做无条件查询：全校 9000 多行、8 MB）。结果按课程分区，
/// 每个课序号一行：教师、余量、上课时间地点、选课限制，行尾一个操作——
/// 有余量（或志愿式）「选课」、直选式满员「抢课」、已选同一门课的别的班「换班」、已选「已选」
struct CourseSearchPage: View {
    @ObservedObject var model: CourseSelectModel
    @ObservedObject var grab: CourseGrabCenter

    @State private var query = ""
    @State private var results: [OfferedClass] = []
    @State private var searchedKeyword: String?
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var pendingSelect: OfferedClass?
    @State private var editor: GrabEditorContext?
    @State private var actionResult: CourseSelectModel.ActionResult?
    @FocusState private var searchFocused: Bool

    /// 按课程号分组，保持回包顺序
    private var groups: [(courseId: String, classes: [OfferedClass])] {
        var order: [String] = []
        var map: [String: [OfferedClass]] = [:]
        for offered in results {
            if map[offered.courseId] == nil { order.append(offered.courseId) }
            map[offered.courseId, default: []].append(offered)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        List {
            ForEach(groups, id: \.courseId) { group in
                Section {
                    ForEach(group.classes) { offered in
                        classRow(offered, siblings: group.classes)
                    }
                } header: {
                    Text(verbatim: group.classes.first?.name ?? group.courseId)
                } footer: {
                    if let first = group.classes.first {
                        Text(verbatim: [
                            first.courseId, CourseSelectFormat.credits(first.credits), first.modeName,
                            first.department, first.examType,
                        ].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay { stateOverlay }
        .navigationTitle("搜索课程")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "课程号或课程名")
        .searchFocused($searchFocused)
        .onAppear {
            // 进页就是为了搜：还没搜过时直接弹出键盘
            if searchedKeyword == nil { searchFocused = true }
        }
        .onSubmit(of: .search) {
            Task { await search() }
        }
        .sheet(item: $editor) { context in
            GrabTargetEditor(context: context, model: model, grab: grab)
        }
        .alert(actionResult?.succeeded == true ? "选课成功" : "选课失败", isPresented: .init(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionResult?.message ?? "")
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if isSearching && results.isEmpty {
            ProgressView("正在查询…")
                .stateOverlayBackground()
        } else if let searchError, results.isEmpty {
            ContentUnavailableView {
                Label("查询失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: searchError)
            } actions: {
                Button("重试") { Task { await search() } }
            }
            .stateOverlayBackground()
        } else if let searchedKeyword, results.isEmpty {
            ContentUnavailableView {
                Label("没有找到课程", systemImage: "magnifyingglass")
            } description: {
                Text("没有与「\(searchedKeyword)」匹配的课程。课程号要完整输入，课程名可以只输一部分。")
            }
            .stateOverlayBackground()
        } else if searchedKeyword == nil {
            ContentUnavailableView {
                Label("搜索课程", systemImage: "magnifyingglass")
            } description: {
                Text("输入完整的课程号，或课程名的一部分。选课以课程号为准，同名课程请核对课程号。")
            }
            .stateOverlayBackground()
        }
    }

    private func search() async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        isSearching = true
        searchError = nil
        defer { isSearching = false }
        do {
            results = try await model.search(keyword)
            searchedKeyword = keyword
        } catch {
            results = []
            searchError = error.localizedDescription
        }
    }

    // MARK: - 课序号行

    private func classRow(_ offered: OfferedClass, siblings: [OfferedClass]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(offered.classId) 班")
                    .font(.headline)
                Text(verbatim: offered.teacher.trimmingCharacters(in: .whitespaces))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                action(offered, siblings: siblings)
            }
            Text(verbatim: CourseSelectFormat.seats(offered))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(offered.hasSeat ? Color.green : Color.secondary)
            if offered.sessions.isEmpty {
                Text("不排上课时间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(offered.sessions, id: \.self) { session in
                Text(verbatim: CourseSelectFormat.session(session))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            let restriction = CourseSelectFormat.restriction(offered.restriction)
            if !restriction.isEmpty {
                Text(verbatim: restriction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func action(_ offered: OfferedClass, siblings: [OfferedClass]) -> some View {
        let current = model.selectedClass(of: offered.courseId)
        if current?.classId == offered.classId {
            Text("已选")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.green)
        } else if model.busy.contains(offered.id) {
            ProgressView()
                .controlSize(.small)
        } else if grab.targets.contains(where: { $0.courseId == offered.courseId && $0.classIds.contains(offered.classId) }) {
            Text("在队列中")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if let current {
            // 已选同一门课的别的班：换班 = 抢到这个班前先退掉现在的
            smallButton("换班") {
                editor = GrabEditorContext(
                    target: Self.target(offered, classIds: [offered.classId], dropFirst: current.ref),
                    classes: siblings, isNew: true)
            }
        } else if offered.isDirect && !offered.hasSeat {
            smallButton("抢课") {
                editor = GrabEditorContext(
                    target: existingOrNew(offered), classes: siblings, isNew: !isQueued(offered.courseId))
            }
        } else {
            smallButton(Text(Self.selectAction)) {
                pendingSelect = offered
            }
            .disabled(model.phase?.isOpen == false)
            .confirmationDialog(
                "选「\(offered.name)」\(offered.classId) 班？",
                isPresented: Binding(
                    get: { pendingSelect?.id == offered.id },
                    set: { if !$0 { pendingSelect = nil } }),
                titleVisibility: .visible
            ) {
                Button { select(offered) } label: { Text(Self.selectAction) }
            } message: {
                if offered.isDirect {
                    Text("直选式：有余量即选上。")
                } else {
                    Text("志愿式：预选阶段不限人数，选课结束后统一抽签确定是否选中。")
                }
            }
        }
    }

    /// 「选课」按钮与页面标题「选课」同字、英文不同（Enroll / Course Selection），按钮单独一个键
    private static let selectAction = LocalizedStringResource("course_select.action", defaultValue: "选课")

    private func smallButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        smallButton(Text(title), action: action)
    }

    private func smallButton(_ label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { label }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func select(_ offered: OfferedClass) {
        Task {
            let result = await model.select(offered)
            Haptics.outcome(result.succeeded)
            actionResult = result
        }
    }

    private func isQueued(_ courseId: String) -> Bool {
        grab.targets.contains { $0.courseId == courseId }
    }

    /// 队列里已有这门课就把这个班加到末尾，否则新建
    private func existingOrNew(_ offered: OfferedClass) -> GrabTarget {
        if var existing = grab.targets.first(where: { $0.courseId == offered.courseId }) {
            if !existing.classIds.contains(offered.classId) { existing.classIds.append(offered.classId) }
            existing.status = .active
            return existing
        }
        return Self.target(offered, classIds: [offered.classId], dropFirst: nil)
    }

    private static func target(_ offered: OfferedClass, classIds: [String], dropFirst: ClassRef?) -> GrabTarget {
        GrabTarget(courseId: offered.courseId, term: offered.term, name: offered.name,
                   classIds: classIds, dropFirst: dropFirst)
    }
}
