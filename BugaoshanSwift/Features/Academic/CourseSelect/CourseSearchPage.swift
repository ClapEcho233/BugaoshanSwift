import SwiftUI

/// 搜课：顶栏 = 搜索框 + 玻璃圆形「高级搜索」按钮，下面一排条件标签（点一下去掉该条件）与排序菜单。
/// 不用系统 searchable：搜索框聚焦时导航栏让位，放在导航栏的按钮跟着不见，进页自动聚焦就一直看不到。
/// 高级搜索是一张表单 sheet（`CourseQuerySheet`）：教务端条件（课程、教师、开课院系、课程类别、星期 + 节次）
/// 与结果内筛选（校区、选课方式、考试类型、学分、余量、不与已选课程冲突）一次设好，点「搜索」只查一次。
/// 至少要有一个教务端条件才查（无条件查询是全校 9000 多行、8 MB）。结果按课程分区，每个课序号一行：
/// 教师、余量、上课时间地点、与已选课程撞时间、选课限制，行尾一个操作，按选课页的模式分：
/// - 选课模式：有余量（或志愿式）「选课」、直选式满员「已满」、已选同一门课的别的班「换班」（当场退旧选新，
///   没选上自动选回）、已选「已选」；不碰抢课队列
/// - 抢课模式：直选式满员「抢课」、「换班」进队列（抢到前先退）、已在队列里「在队列中」，其余同上
struct CourseSearchPage: View {
    @ObservedObject var model: CourseSelectModel
    @ObservedObject var grab: CourseGrabCenter
    let mode: CourseSelectMode

    @State private var text = ""
    @State private var results: [OfferedClass] = []
    /// 最近一次查询用的条件；nil = 还没查过
    @State private var searchedQuery: CourseQuery?
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var pendingSelect: OfferedClass?
    @State private var pendingSwap: OfferedClass?
    @State private var editor: GrabEditorContext?
    @State private var actionResult: CourseSelectModel.ActionResult?
    /// 结果弹窗是换班的（标题说「换班」而不是「选课」）
    @State private var resultIsSwap = false
    @State private var showingAdvanced = false
    @FocusState private var searchFocused: Bool

    private var query: CourseQuery { model.query }

    /// 每个课堂撞上的已选课程（键 = 课程号_课序号，只放有冲突的）
    private var conflictMap: [String: [SelectedCourse]] {
        guard let selected = model.selected, !selected.isEmpty else { return [:] }
        var map: [String: [SelectedCourse]] = [:]
        for offered in results {
            let clash = CourseConflict.conflicts(offered, with: selected)
            if !clash.isEmpty { map[offered.id] = clash }
        }
        return map
    }

    /// 结果里再按校区、选课方式、余量、冲突等筛
    private func filtered(_ conflicts: [String: [SelectedCourse]]) -> [OfferedClass] {
        results.filter { query.matches($0, conflicting: conflicts[$0.id] != nil) }
    }

    var body: some View {
        let conflicts = conflictMap
        let visible = filtered(conflicts)
        let groups = CourseResultGroup.make(visible, sort: model.sort)
        List {
            if searchedQuery != nil && !visible.isEmpty {
                Section {
                } header: {
                    Text("\(groups.count) 门课程 · \(visible.count) 个课堂")
                }
            }
            ForEach(groups, id: \.courseId) { group in
                Section {
                    ForEach(group.classes) { offered in
                        classRow(offered, siblings: group.classes, conflicts: conflicts[offered.id] ?? [])
                    }
                } header: {
                    Text(verbatim: group.classes.first?.name ?? group.courseId)
                } footer: {
                    if let first = group.classes.first {
                        Text(verbatim: [
                            first.courseId, CourseSelectFormat.credits(first.credits), first.modeName,
                            first.department, first.category, first.examType,
                        ].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .overlay { stateOverlay(visibleCount: visible.count) }
        .pinnedTopBar {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    searchField
                    advancedButton
                }
                chipRow
            }
        }
        .navigationTitle("搜索课程")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            text = model.query.keyword
            // 进页就是为了搜：还没搜过、也没设筛选时直接弹出键盘
            if searchedQuery == nil && query.filterCount == 0 { searchFocused = true }
        }
        .task {
            await model.loadQueryOptions()
        }
        .onChange(of: text) { _, newValue in
            // 点搜索框的清除：按剩下的条件重查，没有能查的条件就回到初始提示
            guard newValue.isEmpty, !model.query.keyword.isEmpty else { return }
            var next = model.query
            next.keyword = ""
            apply(next)
        }
        .sheet(isPresented: $showingAdvanced) {
            CourseQuerySheet(model: model, initial: draftQuery, results: results) { next in
                apply(next)
            }
        }
        .sheet(item: $editor) { context in
            GrabTargetEditor(context: context, model: model, grab: grab)
        }
        .alert(resultTitle, isPresented: .init(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionResult?.message ?? "")
        }
    }

    // MARK: - 顶栏

    /// 液态玻璃胶囊搜索框（样式对齐系统搜索栏，同二课活动库）
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("课程号或课程名", text: $text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    var next = model.query
                    next.keyword = text
                    apply(next, forceSearch: true)
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("清除"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }

    /// 打开高级搜索；有关键字以外的条件时图标变实心。
    /// 先收键盘、下一轮再弹 sheet：同一轮里既收焦点又弹 sheet，键盘弹着时 sheet 不出来（实测点了没反应）；
    /// 不收焦点直接弹，关掉 sheet 后系统把焦点还给搜索框，键盘又弹起来盖住结果
    private var advancedButton: some View {
        Button {
            searchFocused = false
            Task { @MainActor in showingAdvanced = true }
        } label: {
            Image(systemName: query.filterCount > 0
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("高级搜索"))
    }

    /// 高级搜索打开时的草稿：当前条件 + 搜索框里还没提交的字
    private var draftQuery: CourseQuery {
        var draft = model.query
        draft.keyword = text
        return draft
    }

    // MARK: - 条件标签与排序

    private struct Chip: Identifiable {
        var id: String
        var title: String
        var remove: (inout CourseQuery) -> Void
    }

    /// 关键字以外的每个条件一个标签
    private var activeChips: [Chip] {
        var chips: [Chip] = []
        if let name = model.queryOptions?.departments.first(where: { $0.code == query.department })?.name
            ?? (query.department.isEmpty ? nil : query.department) {
            chips.append(Chip(id: "department", title: name) { $0.department = "" })
        }
        if let name = model.queryOptions?.categories.first(where: { $0.code == query.category })?.name
            ?? (query.category.isEmpty ? nil : query.category) {
            chips.append(Chip(id: "category", title: name) { $0.category = "" })
        }
        if !query.trimmedTeacher.isEmpty {
            chips.append(Chip(id: "teacher", title: String(localized: "教师「\(query.trimmedTeacher)」")) { $0.teacher = "" })
        }
        if query.weekday > 0 {
            let day = CourseSelectFormat.weekday(query.weekday)
            let title = query.section > 0 ? String(localized: "\(day) 第 \(query.section) 节") : day
            chips.append(Chip(id: "time", title: title) { $0.weekday = 0; $0.section = 0 })
        }
        if !query.campus.isEmpty {
            chips.append(Chip(id: "campus", title: query.campus) { $0.campus = "" })
        }
        if let mode = CourseQuery.modes.first(where: { $0.0 == query.mode }) {
            chips.append(Chip(id: "mode", title: mode.1) { $0.mode = "" })
        }
        if !query.examType.isEmpty {
            chips.append(Chip(id: "exam", title: query.examType) { $0.examType = "" })
        }
        if let credits = query.credits {
            chips.append(Chip(id: "credits", title: CourseSelectFormat.credits(credits)) { $0.credits = nil })
        }
        if query.onlyWithSeats {
            chips.append(Chip(id: "seats", title: String(localized: "有余量")) { $0.onlyWithSeats = false })
        }
        if query.noConflict {
            chips.append(Chip(id: "conflict", title: String(localized: "不与已选冲突")) { $0.noConflict = false })
        }
        return chips
    }

    /// 排序菜单（有结果时）+ 条件标签；都没有时整排不出现
    @ViewBuilder
    private var chipRow: some View {
        let chips = activeChips
        let showsSort = searchedQuery != nil && !results.isEmpty
        if showsSort || !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if showsSort { sortMenu }
                    ForEach(chips) { chip in
                        Button {
                            var next = model.query
                            next.keyword = text
                            chip.remove(&next)
                            apply(next)
                        } label: {
                            HStack(spacing: 5) {
                                Text(verbatim: chip.title)
                                    .foregroundStyle(Color.accentColor)
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .chipStyle()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("去掉条件：\(chip.title)"))
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $model.sort) {
                ForEach(CourseResultSort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                Text(model.sort.title)
            }
            .foregroundStyle(Color.primary)
            .chipStyle()
        }
        .accessibilityLabel(Text("排序：\(Text(model.sort.title))"))
    }

    /// 应用新条件：教务端条件变了就重查；只动结果内筛选不发请求；没有能交给教务的条件时清空结果
    private func apply(_ next: CourseQuery, forceSearch: Bool = false) {
        var next = next
        if next.weekday == 0 { next.section = 0 }
        model.query = next
        if text != next.keyword { text = next.keyword }
        searchFocused = false
        guard next.hasServerCondition else {
            results = []
            searchedQuery = nil
            searchError = nil
            return
        }
        if !forceSearch, let searchedQuery, next.sameServerQuery(as: searchedQuery) { return }
        Task { await search() }
    }

    // MARK: - 状态

    @ViewBuilder
    private func stateOverlay(visibleCount: Int) -> some View {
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
        } else if let searchedQuery, visibleCount == 0 {
            ContentUnavailableView {
                Label("没有找到课程", systemImage: "magnifyingglass")
            } description: {
                if !results.isEmpty {
                    Text("查到 \(results.count) 个课堂，都被「在结果中筛选」的条件排除了。")
                } else if !searchedQuery.trimmedKeyword.isEmpty && searchedQuery.filterCount == 0 {
                    Text("没有与「\(searchedQuery.trimmedKeyword)」匹配的课程。课程号要完整输入，课程名可以只输一部分。")
                } else {
                    Text("没有符合条件的课程，换个条件试试。")
                }
            }
            .stateOverlayBackground()
        } else if searchedQuery == nil {
            ContentUnavailableView {
                Label("搜索课程", systemImage: "magnifyingglass")
            } description: {
                if query.filterCount > 0 && !query.hasServerCondition {
                    Text("已设的条件只在查到的结果里筛。还要输入课程号或课程名，或在高级搜索里选开课院系、课程类别、上课教师、星期和节次。")
                } else {
                    Text("输入完整的课程号，或课程名的一部分；点搜索框旁的按钮可以按开课院系、课程类别、上课教师、上课时间等条件查。选课以课程号为准，同名课程请核对课程号。")
                }
            }
            .stateOverlayBackground()
        }
    }

    private func search() async {
        let current = model.query
        guard current.hasServerCondition else { return }
        isSearching = true
        searchError = nil
        defer { isSearching = false }
        do {
            let found = try await model.search(current)
            // 查询期间又改了条件：以后发的那次为准
            guard current.sameServerQuery(as: model.query) else { return }
            results = found
            searchedQuery = current
        } catch {
            guard current.sameServerQuery(as: model.query) else { return }
            results = []
            searchedQuery = nil
            searchError = error.localizedDescription
        }
    }

    // MARK: - 课序号行

    private func classRow(_ offered: OfferedClass, siblings: [OfferedClass], conflicts: [SelectedCourse]) -> some View {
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
            if !conflicts.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(verbatim: Self.conflictText(conflicts))
                }
                .font(.caption)
                .foregroundStyle(.orange)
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
        } else if mode == .select {
            selectModeAction(offered, current: current)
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
            selectButton(offered)
        }
    }

    /// 选课模式：不进队列。直选式满员不给操作（选也选不上、换班也换不过去，余量一行已写「已满」；
    /// 要抢就切到抢课模式），换班当场做
    @ViewBuilder
    private func selectModeAction(_ offered: OfferedClass, current: SelectedCourse?) -> some View {
        if let current, model.busy.contains(current.id) {
            ProgressView()
                .controlSize(.small)
        } else if offered.isDirect && !offered.hasSeat {
            EmptyView()
        } else if let current {
            swapButton(offered, current: current)
        } else {
            selectButton(offered)
        }
    }

    private func swapButton(_ offered: OfferedClass, current: SelectedCourse) -> some View {
        smallButton("换班") {
            pendingSwap = offered
        }
        .disabled(model.phase?.isOpen == false)
        .confirmationDialog(
            "从 \(current.classId) 班换到 \(offered.classId) 班？",
            isPresented: Binding(
                get: { pendingSwap?.id == offered.id },
                set: { if !$0 { pendingSwap = nil } }),
            titleVisibility: .visible
        ) {
            Button("换班") { swap(current, to: offered) }
        } message: {
            Text(verbatim: Self.swapNotice(current: current, offered: offered, clash: model.conflicts(of: offered)))
        }
    }

    /// 换班确认框说明：先退后选、没选上自动选回；置入课会失去抽签优先级；直选式退掉后名额可能被抢走；撞时间
    private static func swapNotice(current: SelectedCourse, offered: OfferedClass, clash: [SelectedCourse]) -> String {
        var lines = [String(localized: "先退掉现在的 \(current.classId) 班，再选 \(offered.classId) 班；没选上会自动选回原来的班。")]
        if current.statusCode == "016" {
            lines.append(String(localized: "这是培养方案预置的课程，退掉后再选入会失去抽签优先级。"))
        }
        if offered.isDirect {
            lines.append(String(localized: "直选式课程退掉后名额可能马上被别人选走，选回不一定成功。"))
        }
        if !clash.isEmpty {
            lines.append("\(conflictText(clash))，\(String(localized: "教务多半不让选。"))")
        }
        return lines.joined(separator: "\n")
    }

    private func selectButton(_ offered: OfferedClass) -> some View {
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
            let note = offered.isDirect
                ? String(localized: "直选式：有余量即选上。")
                : String(localized: "志愿式：预选阶段不限人数，选课结束后统一抽签确定是否选中。")
            let clash = model.conflicts(of: offered)
            if clash.isEmpty {
                Text(verbatim: note)
            } else {
                Text(verbatim: "\(Self.conflictText(clash))，\(String(localized: "教务多半不让选。"))\n\(note)")
            }
        }
    }

    /// 「与「操作系统」「体育」时间冲突」
    private static func conflictText(_ courses: [SelectedCourse]) -> String {
        let names = courses.map { "「\($0.name)」" }.joined()
        return String(localized: "与\(names)时间冲突")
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
            resultIsSwap = false
            actionResult = result
        }
    }

    private func swap(_ current: SelectedCourse, to offered: OfferedClass) {
        Task {
            let result = await model.swap(current, to: offered)
            Haptics.outcome(result.succeeded)
            resultIsSwap = true
            actionResult = result
        }
    }

    private var resultTitle: LocalizedStringKey {
        switch (resultIsSwap, actionResult?.succeeded == true) {
        case (true, true): "换班成功"
        case (true, false): "换班失败"
        case (false, true): "选课成功"
        case (false, false): "选课失败"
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

private extension View {
    /// 条件标签 / 排序菜单的玻璃胶囊
    func chipStyle() -> some View {
        font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}
