import SwiftUI

/// 课程编辑页（对应 course_edit_page.dart）：添加 / 编辑 / 副本三模式，草稿式取消/保存（`DraftEditorChrome`）。
/// 30 色课程色板（新建时随机取一个课表里没用过的颜色，名称与已有课程相同时改用它的颜色）、
/// 周次/单双周/星期/节次选择。结束周、结束节只列合法范围（不早于开始，节次不跨时段），
/// 冲突与跨时段问题在「时间」分区页脚实时提示并禁用保存
struct CourseEditPage: View {
    @EnvironmentObject private var appConfig: AppConfig
    @Environment(\.dismiss) private var dismiss

    let provider: CourseProvider
    /// 编辑/副本模式传入原课程；添加为 nil
    let original: Course?
    let isCopy: Bool

    enum Mode {
        case create
        case edit
        case copy
    }

    private var mode: Mode {
        if original == nil { return .create }
        return isCopy ? .copy : .edit
    }

    /// 表单可编辑的字段
    private struct Draft: Equatable {
        var name = ""
        var teacher = ""
        var location = ""
        var colorValue = 0
        var startWeek = 1
        var endWeek = 16
        var weekType: WeekType = .every
        var dayOfWeek = 1
        var startSection = 1
        var endSection = 2
    }

    /// 打开时的内容：与之比较判断有无未保存修改
    private let initialDraft: Draft
    @State private var draft: Draft
    /// 用户亲手选过颜色：之后不再随同名课程自动换色
    @State private var colorTouched = false
    @State private var saving = false
    @State private var showDeleteConfirm = false
    @State private var saveError: String?

    /// isCopy：以 original 为模板新建（名称不变，按新增落库）
    init(provider: CourseProvider, original: Course?, isCopy: Bool = false) {
        self.provider = provider
        self.original = original
        self.isCopy = isCopy
        let config = provider.config ?? ScheduleConfig()
        var draft = Draft()
        if let original {
            draft = Draft(
                name: original.name, teacher: original.teacher, location: original.location,
                colorValue: original.colorValue,
                startWeek: original.startWeek, endWeek: original.endWeek, weekType: original.weekType,
                dayOfWeek: original.dayOfWeek,
                startSection: original.startSection, endSection: original.endSection
            )
        } else {
            // 颜色在构造时就定下，新建时随机取一个课表里其他课程都没用的颜色
            // （实测新建模式在 onAppear 里再赋值，色板不显示选中圈）
            draft.colorValue = CourseColorPalette.pick(avoiding: provider.courses.map(\.colorValue), scheme: .current)
            draft.endWeek = min(draft.endWeek, max(config.totalWeeks, 1))
        }
        initialDraft = draft
        _draft = State(initialValue: draft)
    }

    var body: some View {
        Form {
            Section("课程信息") {
                TextField("课程名称（必填）", text: $draft.name)
                TextField("教师", text: $draft.teacher)
                TextField("上课地点", text: $draft.location)
            }

            Section("课程颜色") {
                colorPicker
            }

            Section {
                HStack {
                    Picker("开始", selection: startWeekBinding) {
                        ForEach(1...max(totalWeeks, draft.startWeek, 1), id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text("至").foregroundStyle(.secondary)
                    Picker("结束", selection: $draft.endWeek) {
                        ForEach(draft.startWeek...max(totalWeeks, draft.endWeek, draft.startWeek), id: \.self) {
                            Text("\($0)").tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                    Text("周").foregroundStyle(.secondary)
                }
                Picker("周类型", selection: $draft.weekType) {
                    Text("每周").tag(WeekType.every)
                    Text("单周").tag(WeekType.odd)
                    Text("双周").tag(WeekType.even)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("上课周次")
            } footer: {
                if activeWeekCount == 0 {
                    (draft.weekType == .odd ? Text("所选周次里没有单周") : Text("所选周次里没有双周"))
                        .foregroundStyle(.red)
                } else {
                    Text("共 \(activeWeekCount) 周有课")
                }
            }

            Section {
                Picker("星期", selection: $draft.dayOfWeek) {
                    ForEach([7, 1, 2, 3, 4, 5, 6], id: \.self) { day in
                        Text(LocalizedStringKey(weekdayName(day))).tag(day)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Picker("开始节次", selection: startSectionBinding) {
                        ForEach(1...max(sectionsPerDay, draft.startSection, 1), id: \.self) { Text("第\($0)节").tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text("至").foregroundStyle(.secondary)
                    Picker("结束节次", selection: $draft.endSection) {
                        ForEach(endSectionRange, id: \.self) { Text("第\($0)节").tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            } header: {
                Text("时间")
            } footer: {
                timeFooter
            }

            if let saveError {
                Section {
                    Label(saveError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            if mode == .edit {
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除课程", systemImage: "trash")
                    }
                    .confirmationDialog("删除这门课？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                        Button("删除", role: .destructive) {
                            Task {
                                await provider.deleteCourse(id: original!.id)
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
        .modifier(DraftEditorChrome(
            title: navigationTitle,
            isDirty: isDirty,
            canSave: problem == nil && !trimmedName.isEmpty,
            saving: saving,
            save: { Task { await save() } }
        ))
        .onChange(of: draft.name) { _, name in
            adoptSameNameColor(name)
        }
    }

    private var navigationTitle: LocalizedStringKey {
        switch mode {
        case .create: return "添加课程"
        case .edit: return "编辑课程"
        case .copy: return "创建课程副本"
        }
    }

    /// 新建时只动了周次/时间而没填任何文字，算没有修改：取消不必确认（反正没有名称也存不了）
    private var isDirty: Bool {
        guard mode == .create else { return draft != initialDraft }
        return !trimmedName.isEmpty || !draft.teacher.isEmpty || !draft.location.isEmpty
    }

    private var scheduleConfig: ScheduleConfig { provider.config ?? ScheduleConfig() }
    private var totalWeeks: Int { scheduleConfig.totalWeeks }
    private var sectionsPerDay: Int { scheduleConfig.sectionsPerDay }
    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func weekdayName(_ day: Int) -> String {
        ["一", "二", "三", "四", "五", "六", "日"][day - 1]
    }

    // MARK: - 周次与节次

    /// 改开始周时把结束周一并推到不早于它（同一次赋值，结束周选择器不会出现非法选中值）
    private var startWeekBinding: Binding<Int> {
        Binding(
            get: { draft.startWeek },
            set: { start in
                draft.startWeek = start
                draft.endWeek = max(draft.endWeek, start)
            }
        )
    }

    /// 改开始节时整段平移、保持节数，落到时段末为止
    private var startSectionBinding: Binding<Int> {
        Binding(
            get: { draft.startSection },
            set: { start in
                let length = max(draft.endSection - draft.startSection, 0)
                draft.startSection = start
                let periodEnd = scheduleConfig.period(containing: start)?.upperBound ?? start
                draft.endSection = min(start + length, max(periodEnd, start))
            }
        )
    }

    /// 结束节可选范围：开始节所在时段内（原课程已跨时段时保留它的结束节，以免选中值丢失）
    private var endSectionRange: ClosedRange<Int> {
        let periodEnd = scheduleConfig.period(containing: draft.startSection)?.upperBound ?? draft.startSection
        return draft.startSection...max(periodEnd, draft.endSection, draft.startSection)
    }

    private var activeWeekCount: Int {
        guard draft.startWeek <= draft.endWeek else { return 0 }
        let probe = Course(startWeek: draft.startWeek, endWeek: draft.endWeek, weekType: draft.weekType)
        return (draft.startWeek...draft.endWeek).filter(probe.isActive(inWeek:)).count
    }

    /// 草稿对应的课程（编辑保留原 id 与校区；新建/副本 id 留空，保存时生成）
    private var draftCourse: Course {
        Course(
            id: mode == .edit ? original!.id : "",
            name: trimmedName,
            teacher: draft.teacher.trimmingCharacters(in: .whitespacesAndNewlines),
            location: draft.location.trimmingCharacters(in: .whitespacesAndNewlines),
            campus: original?.campus ?? "",
            startWeek: draft.startWeek,
            endWeek: draft.endWeek,
            dayOfWeek: draft.dayOfWeek,
            startSection: draft.startSection,
            endSection: draft.endSection,
            colorValue: draft.colorValue,
            weekType: draft.weekType
        )
    }

    /// 与之冲突的已有课程（同一天节次相交且有共同上课周；编辑时排除自身）
    private var conflictingCourse: Course? {
        let candidate = draftCourse
        return provider.courses.first { $0.id != candidate.id && $0.conflicts(with: candidate) }
    }

    /// 阻止保存的问题（实时显示在「时间」页脚）
    private var problem: String? {
        if activeWeekCount == 0 {
            return String(localized: "所选周次没有课")
        }
        if !scheduleConfig.fitsInOnePeriod(startSection: draft.startSection, endSection: draft.endSection) {
            return String(localized: "课程不能跨时段（上午 / 下午 / 晚上）")
        }
        if let conflict = conflictingCourse {
            let name = conflict.homeDisplayName
            return String(localized: "与「\(name)」时间冲突")
        }
        return nil
    }

    @ViewBuilder
    private var timeFooter: some View {
        if let problem, activeWeekCount > 0 {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else if let range = sectionTimeRange {
            Text(verbatim: range)
        }
    }

    /// 所选节次的上下课时间「13:50 – 16:25」
    private var sectionTimeRange: String? {
        let slots = scheduleConfig.timeSlots
        guard draft.startSection >= 1, draft.endSection <= slots.count, draft.startSection <= draft.endSection
        else { return nil }
        return "\(slots[draft.startSection - 1].format(true)) – \(slots[draft.endSection - 1].format(false))"
    }

    // MARK: - 颜色

    /// 课程色板；当前/原来的颜色不在色板里（旧版配色、分享导入、同名课程的颜色）时放在最前，保持选中可见
    private var swatches: [Int] {
        var extras: [Int] = []
        // 列的是当前选中的色板（「课程样式 → 配色色板」）
        let palette = CourseColorScheme.current.colors
        for color in [initialDraft.colorValue, draft.colorValue]
        where !palette.contains(color) && !extras.contains(color) {
            extras.append(color)
        }
        return extras + palette
    }

    private var colorPicker: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
            ForEach(swatches, id: \.self) { argb in
                Button {
                    colorTouched = true
                    draft.colorValue = argb
                } label: {
                    Circle()
                        .fill(argb.argbColor)
                        .frame(width: 36, height: 36)
                        .overlay(
                            Circle().strokeBorder(
                                draft.colorValue == argb ? Color.primary : Color.clear,
                                lineWidth: 3
                            )
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    /// 新建时名称与已有课程相同 → 用它的颜色（同一门课同色，同 CourseColorAssigner 规则）；
    /// 名称再改成别的就退回打开时的随机色。用户手动选过颜色后不再自动换
    private func adoptSameNameColor(_ name: String) {
        guard mode == .create, !colorTouched else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sibling = provider.courses.first { $0.name == trimmed }
        draft.colorValue = sibling?.colorValue ?? initialDraft.colorValue
    }

    // MARK: - 保存

    private func save() async {
        guard problem == nil, !trimmedName.isEmpty else { return }
        saving = true
        defer { saving = false }
        var course = draftCourse
        if course.id.isEmpty {
            course.id = Course.generateId()
        }
        let ok: Bool
        switch mode {
        case .edit:
            ok = await provider.updateCourse(course)
        default:
            ok = await provider.addCourse(course)
        }
        if ok {
            Haptics.success()
            appConfig.revealWeekend(for: [course])
            dismiss()
        } else {
            Haptics.failure()
            saveError = provider.loadError ?? String(localized: "保存失败")
        }
    }
}

// MARK: - 导入弹层（分享 JSON 粘贴 / 教务 JSON 粘贴 / 在线拉取）

struct ImportScheduleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appConfig: AppConfig

    let provider: CourseProvider

    @State private var showPaste = false
    @State private var pastedJson = ""
    @State private var importError: String?
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    showPaste = true
                } label: {
                    Label("从分享文件导入（粘贴 JSON）", systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    showPaste = true  // jwxt JSON 粘贴与分享共用粘贴入口，解析时自动判别
                } label: {
                    Label("从教务 JSON 导入", systemImage: "doc.text")
                }
                NavigationLink {
                    OnlineImportPage(provider: provider)
                } label: {
                    Label("从教务系统在线导入", systemImage: "cloud")
                }
            }
            .navigationTitle("导入课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showPaste) {
                pasteSheet
            }
        }
    }

    private var pasteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴分享文件或教务导出的 JSON", text: $pastedJson, axis: .vertical)
                        .font(.body.monospaced())
                        .lineLimit(8...24)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    if let importError {
                        Label(importError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    } else {
                        Text("自动识别分享文件与教务原始 JSON")
                    }
                }
            }
            .navigationTitle("粘贴 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Button("导入") {
                            Task { await importPasted() }
                        }
                        .disabled(pastedJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func importPasted() async {
        isImporting = true
        defer { isImporting = false }
        let trimmed = pastedJson.trimmingCharacters(in: .whitespacesAndNewlines)

        // 自动判别：教务原始 JSON（含 xkxx）vs 分享文件 JSON（含 config/courses）
        if trimmed.contains("xkxx") {
            do {
                let parsed = try JwxtParser.parse(jsonString: trimmed, colorScheme: .current)
                var config = parsed.suggestedConfig
                config.id = String(Int(Date().timeIntervalSince1970 * 1000))
                let now = BeijingTime.calendar.dateComponents([.month, .day], from: Date())
                config.semesterName = String(localized: "导入的课表 \(now.month!)月\(now.day!)日")
                try JwxtParser.validate(config: config, courses: parsed.courses)
                await provider.importSchedule(config: &config, courses: parsed.courses) { _ in
                    .addWithSuffix
                }
                if provider.loadError == nil {
                    appConfig.revealWeekend(for: parsed.courses)
                    showPaste = false
                    dismiss()
                } else {
                    importError = provider.loadError
                }
            } catch {
                importError = error.localizedDescription
            }
            return
        }

        guard let (config, courses) = CourseProvider.parseShareImport(trimmed) else {
            importError = String(localized: "JSON 解析失败：请确认粘贴完整的分享文件或教务导出内容")
            return
        }
        var mutableConfig = config
        await provider.importSchedule(
            config: &mutableConfig,
            courses: courses
        ) { _ in
            .addWithSuffix
        }
        if provider.loadError == nil {
            appConfig.revealWeekend(for: courses)
            showPaste = false
            dismiss()
        } else {
            importError = provider.loadError
        }
    }
}

/// 在线导入（教务拉取）：登录检查 → 学期选择 → 逐学期拉取解析导入 → 按校历修正日期
struct OnlineImportPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appConfig: AppConfig
    @Environment(\.dismiss) private var dismiss

    let provider: CourseProvider

    @State private var phase: Phase = .idle
    @State private var semesters: [(value: String, label: String)] = []
    @State private var errorMessage: String?

    enum Phase: Equatable {
        case idle
        case loadingSemesters
        case picking
        case importing(current: Int, total: Int)
        case done
    }

    private var api: ZhjwApiService {
        ZhjwApiService(auth: environment.zhjwAuth)
    }

    var body: some View {
        Group {
            switch phase {
            case .idle:
                ContentUnavailableView {
                    Label("从教务系统导入课表", systemImage: "cloud")
                } description: {
                    Text("需要先完成统一身份认证登录")
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(.red)
                    }
                } actions: {
                    Button("开始导入") {
                        Task { await loadSemesters() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .loadingSemesters:
                ProgressView("正在获取学期列表…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .picking:
                List {
                    Section {
                        ForEach(semesters, id: \.value) { semester in
                            Button {
                                Task { await importSemesters([semester]) }
                            } label: {
                                Text(JwxtParser.cleanSemesterLabel(semester.label))
                                    .foregroundStyle(.primary)
                            }
                        }
                    } footer: {
                        Text("点击要导入的学期")
                    }
                }
                .listStyle(.insetGrouped)
            case .importing(let current, let total):
                ProgressView(value: Double(current), total: Double(total)) {
                    Text("正在导入 \(current)/\(total)…")
                }
                .scenePadding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                ContentUnavailableView {
                    Label("导入完成", systemImage: "checkmark.circle.fill")
                } description: {
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("在线导入")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func loadSemesters() async {
        guard await environment.scuSessionReady() else {
            errorMessage = String(localized: "请先登录统一身份认证")
            return
        }
        phase = .loadingSemesters
        do {
            semesters = try await api.fetchSemesters()
            phase = .picking
        } catch {
            phase = .idle
            errorMessage = error.localizedDescription
        }
    }

    private func importSemesters(_ selected: [(value: String, label: String)]) async {
        phase = .importing(current: 0, total: selected.count)
        let calendarService = AcademicCalendarService()
        var importedCurrent = false

        for (index, semester) in selected.enumerated() {
            phase = .importing(current: index + 1, total: selected.count)
            do {
                let json = try await api.fetchJwxtSchedule(planCode: semester.value)
                let parsed = try JwxtParser.parse(jsonString: json, colorScheme: .current)
                var config = parsed.suggestedConfig
                config.id = String(Int(Date().timeIntervalSince1970 * 1000))
                let cleanLabel = JwxtParser.cleanSemesterLabel(semester.label)
                config.semesterName = cleanLabel
                try JwxtParser.validate(config: config, courses: parsed.courses)

                // 按校历静默修正学期起点与周数
                if let calendarSemester = await calendarService.findSemester(named: cleanLabel) {
                    config.semesterStartDate = calendarSemester.startDate
                    config.totalWeeks = calendarSemester.totalWeeks
                }
                // 再校验（校历周数可能更小）
                if (try? JwxtParser.validate(config: config, courses: parsed.courses)) == nil {
                    // 校历修正后超界 → 回退建议配置
                    config = parsed.suggestedConfig
                    config.id = String(Int(Date().timeIntervalSince1970 * 1000))
                    config.semesterName = cleanLabel
                }

                await provider.importSchedule(config: &config, courses: parsed.courses) { _ in
                    .addWithSuffix
                }
                if provider.loadError == nil {
                    appConfig.revealWeekend(for: parsed.courses)
                }
                if semester.label.contains("当前") && !importedCurrent {
                    importedCurrent = true
                    // importSchedule 已切到新导入的课表
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        phase = .done
    }
}

// MARK: - 课表管理页

/// 课表列表：点行切换并关闭；行尾 ⓘ 打开该课表的设置（名称、开学日期、周数、节次时间）；
/// 左滑删除需二次确认（连同其中的课程一起删）。新建后直接打开设置填开学日期
struct ScheduleManagementPage: View {
    @Environment(\.dismiss) private var dismiss

    let provider: CourseProvider
    @State private var newScheduleName = ""
    @State private var showCreateDialog = false
    /// 正在编辑设置的课表
    @State private var editingSchedule: ScheduleConfig?
    /// 等待确认删除的课表
    @State private var pendingDelete: ScheduleConfig?

    var body: some View {
        List {
            ForEach(provider.schedules, id: \.id) { schedule in
                let isCurrent = schedule.id == provider.currentScheduleId
                HStack(spacing: 12) {
                    // 两个按钮都用非默认样式，List 才不会把整行当成一个按钮
                    Button {
                        Task {
                            await provider.switchSchedule(id: schedule.id)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isCurrent ? Color.accentColor : Color(.systemGray3))
                            VStack(alignment: .leading, spacing: 2) {
                                (schedule.semesterName.isEmpty ? Text("默认课表") : Text(verbatim: schedule.semesterName))
                                    .foregroundStyle(Color.primary)
                                Text("共 \(schedule.totalWeeks) 周 · \(ScheduleConfig.formatDate(schedule.semesterStartDate)) 开学")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Button {
                        editingSchedule = schedule
                    } label: {
                        Label("课表设置", systemImage: "info.circle")
                            .labelStyle(.iconOnly)
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                }
                .swipeActions {
                    // 不用 destructive 角色：要先确认，系统会在确认前就把行划走
                    Button {
                        pendingDelete = schedule
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .tint(.red)
                }
            }
        }
        .overlay {
            if provider.schedules.isEmpty {
                ContentUnavailableView("暂无课表", systemImage: "calendar")
            }
        }
        .navigationTitle("课表管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreateDialog = true
                } label: {
                    Label("新建课表", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
        .alert("新建课表", isPresented: $showCreateDialog) {
            TextField("课表名称（如 2026-2027学年秋季学期）", text: $newScheduleName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = newScheduleName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task {
                    await provider.createSchedule(name: name)
                    newScheduleName = ""
                    // 新课表的开学日期是今天，接着打开设置让用户改成真实的
                    editingSchedule = provider.config
                }
            }
        }
        .alert(
            "删除课表？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { schedule in
            Button("删除", role: .destructive) {
                Task { await provider.deleteSchedule(id: schedule.id) }
            }
            Button("取消", role: .cancel) {}
        } message: { schedule in
            let name = schedule.semesterName.isEmpty ? String(localized: "默认课表") : schedule.semesterName
            Text("「\(name)」及其中的全部课程都会被删除，且无法恢复。")
        }
        .sheet(item: $editingSchedule) { schedule in
            NavigationStack {
                ScheduleSettingsPage(provider: provider, schedule: schedule)
            }
        }
    }
}
