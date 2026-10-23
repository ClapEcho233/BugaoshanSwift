import SwiftUI

// MARK: - 校园跑设置的编辑表单：跑步配置 / 定时（sheet，取消/保存；创高账号在设置页内就地编辑）
//
// 配置在服务端是整体替换（PUT /config）。每个编辑表单从已保存的配置复制一份草稿，只改自己负责的
// 部分，点「保存」才写回；有未保存修改时下滑关闭被拦下，「取消」先确认放弃

// MARK: - 编辑表单外壳

/// 取消/保存工具栏 + 未保存修改拦截（两个编辑表单共用）
private struct ChingaoEditorChrome: ViewModifier {
    let title: LocalizedStringKey
    let isDirty: Bool
    let canSave: Bool
    let saving: Bool
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(saving)
                    .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("放弃修改", role: .destructive) { dismiss() }
                        Button("继续编辑", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("保存", role: .confirm, action: save)
                            .disabled(!isDirty || !canSave)
                    }
                }
            }
            .interactiveDismissDisabled(isDirty || saving)
    }
}

// MARK: - 跑步配置（场地、路线、参数）

struct ChingaoConfigEditor: View {
    @ObservedObject var model: ChingaoModel
    @Environment(\.dismiss) private var dismiss

    private let original: ChingaoConfig
    @State private var draft: ChingaoConfig
    @State private var saving = false
    @State private var error: String?

    init(model: ChingaoModel) {
        self.model = model
        let base = ChingaoModel.draft(from: model.status?.config ?? ChingaoModel.emptyDraft)
        original = base
        _draft = State(initialValue: base)
    }

    private var credentialsSet: Bool { model.status?.credentialsSet ?? false }
    private var field: ChingaoField? { model.field(id: draft.fieldID) }
    private var route: ChingaoRoute? { model.route(id: draft.routeID) }

    var body: some View {
        NavigationStack {
            Form {
                fieldSection
                routeSection
                optionsSection
                if let error {
                    Section {
                        NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                            Text(verbatim: error)
                        }
                    }
                }
            }
            .modifier(ChingaoEditorChrome(
                title: "跑步配置", isDirty: draft.differs(from: original),
                canSave: draft.blockingProblem == nil, saving: saving, save: save))
            .task {
                if !model.routesLoaded { await model.loadRoutes() }
                if credentialsSet && model.fields.isEmpty { await model.loadFields() }
            }
        }
    }

    // MARK: 场地

    private var fieldSection: some View {
        Section {
            if !credentialsSet {
                LabeledContent("运动场地") {
                    Text("上传账号后可选")
                }
                .foregroundStyle(.secondary)
            } else if model.fields.isEmpty {
                LabeledContent("运动场地") {
                    if model.fieldsLoading {
                        ProgressView()
                    } else {
                        Button("重新加载") { Task { await model.loadFields() } }
                    }
                }
                if let fieldsError = model.fieldsError {
                    NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                        Text(verbatim: fieldsError)
                    }
                }
            } else {
                Picker("运动场地", selection: $draft.fieldID) {
                    if field == nil {
                        Text("未选择").tag(draft.fieldID)
                    }
                    ForEach(model.fields) { field in
                        Text(verbatim: field.name).tag(field.id)
                    }
                }
                .pickerStyle(.navigationLink)
            }
        } footer: {
            if let field {
                Text(verbatim: Self.limits(field))
            } else if !credentialsSet {
                Text("场地列表要由服务器登录创高后获取，请先上传创高账号。")
            }
        }
    }

    /// 江安校区：至少 3 公里、20 分钟，时速 1–17 km/h（场地没有时长要求时省略分钟）
    static func limits(_ field: ChingaoField) -> String {
        let km = ChingaoFormat.number(field.minDistanceKm, digits: 0...2)
        let low = ChingaoFormat.number(field.speedRange.lowerBound)
        let high = ChingaoFormat.number(field.speedRange.upperBound)
        if field.minMinutes > 0 {
            let minutes = ChingaoFormat.number(field.minMinutes)
            return String(localized: "\(field.name)：至少 \(km) 公里、\(minutes) 分钟，时速 \(low)–\(high) km/h。")
        }
        return String(localized: "\(field.name)：至少 \(km) 公里，时速 \(low)–\(high) km/h。")
    }

    // MARK: 路线

    private var routeSection: some View {
        Section {
            NavigationLink {
                ChingaoRoutesPage(model: model, selection: $draft.routeID)
            } label: {
                LabeledContent("路线") {
                    if let route {
                        Text(verbatim: route.name)
                    } else if !draft.routeID.isEmpty && !model.routesLoaded {
                        ProgressView()
                    } else {
                        Text("未选择")
                    }
                }
            }
            if let route {
                Text(verbatim: ChingaoRouteSummary.detail(route))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let field, field.boundaryPolygon.count >= 3 {
                    let outside = ChingaoGeo.pointsOutside(route: route, field: field)
                    if outside == 0 {
                        NoticeRow(systemImage: "checkmark.circle.fill", tint: .green) {
                            Text("路线关键点都在场地围栏内")
                        }
                    } else {
                        NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                            Text("路线有 \(outside) 个关键点在场地围栏外，开始时会被服务器拒绝。请检查场地与路线坐标系。")
                        }
                    }
                }
            }
        } footer: {
            Text("路线需位于场地围栏内：闭环路线循环绕圈，开放路线往返。")
        }
    }

    // MARK: 参数

    private var optionsSection: some View {
        Section {
            Stepper(value: $draft.options.speedKmh, in: 4...20, step: 0.5) {
                LabeledContent("起步速度") {
                    Text("\(ChingaoFormat.number(draft.options.speedKmh)) km/h")
                }
            }
            Stepper(value: $draft.options.cadence, in: 120...220, step: 5) {
                LabeledContent("起步步频") {
                    Text("\(Int(draft.options.cadence)) 步/分")
                }
            }
            Stepper(value: durationMinutes, in: 1...120) {
                LabeledContent("最长时长") {
                    Text("\(durationMinutes.wrappedValue) 分钟")
                }
            }
            if let field {
                let estimate = ChingaoEstimate.distanceMeters(options: draft.options, field: field, conservative: false)
                LabeledContent("预计里程") {
                    Text("约 \(ChingaoFormat.number(estimate / 1000, digits: 2...2)) 公里")
                }
                if let problem = ChingaoEstimate.problem(options: draft.options, field: field) {
                    NoticeRow(systemImage: "exclamationmark.triangle.fill", tint: .orange) {
                        Text(verbatim: problem)
                    }
                }
            }
        } header: {
            Text("跑步参数")
        } footer: {
            Text("略超场地最低里程并满足最短时长后结束，时长仅作为上限。速度与步频会随疲劳变化。")
        }
    }

    /// 安全时限按分钟编辑；实际结束时刻由服务器的距离停止条件决定
    private var durationMinutes: Binding<Int> {
        Binding {
            max(1, draft.options.durationSeconds / 60)
        } set: {
            draft.options.durationSeconds = $0 * 60
        }
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.save(draft)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - 定时

struct ChingaoScheduleEditor: View {
    @ObservedObject var model: ChingaoModel
    @Environment(\.dismiss) private var dismiss

    /// 已保存的完整配置：只替换其中的定时部分
    private let base: ChingaoConfig
    @State private var schedule: ChingaoConfig.Schedule
    @State private var saving = false
    @State private var error: String?

    init(model: ChingaoModel) {
        self.model = model
        let config = model.status?.config ?? ChingaoModel.emptyDraft
        base = config
        _schedule = State(initialValue: config.schedule)
    }

    private var draft: ChingaoConfig {
        var config = base
        config.schedule = schedule
        return config
    }

    private var isDirty: Bool { draft.differs(from: base) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("定时自动跑步", isOn: enabled)
                    if schedule.enabled {
                        DatePicker("开始时间", selection: time, displayedComponents: .hourAndMinute)
                        if schedule.supportsJitter {
                            Picker("随机波动", selection: jitter) {
                                ForEach(jitterChoices, id: \.self) { minutes in
                                    (minutes == 0 ? Text("不波动") : Text("±\(minutes) 分钟")).tag(minutes)
                                }
                            }
                        }
                        ChingaoWeekdayPicker(selection: $schedule.weekdays)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if schedule.enabled, schedule.jitterCrossesMidnight {
                            Text("开始时间加减波动后不能跨过午夜")
                                .foregroundStyle(.red)
                        } else if !isDirty, schedule.enabled, let next = model.status?.nextRunDate {
                            Text("下次自动开始：\(ChingaoFormat.dateTime(next))")
                        }
                        if schedule.enabled, let minutes = schedule.jitterMinutes, minutes > 0 {
                            Text("按北京时间在所选日子开始，具体时刻每天在开始时间前后 \(minutes) 分钟内随机选定（精确到秒），不会天天准点；每天最多一次，错过不补；修改配置不影响正在进行的跑步。")
                        } else {
                            Text("按北京时间在所选日子的该时刻开始，每天最多一次，错过不补；修改配置不影响正在进行的跑步。")
                        }
                        if schedule.enabled, !schedule.supportsJitter {
                            Text("服务器版本过旧，更新镜像后可设置随机波动。")
                        }
                    }
                }
                if schedule.enabled {
                    Section {
                        Toggle("限定日期范围", isOn: dateRangeEnabled)
                        if dateRangeEnabled.wrappedValue {
                            DatePicker("开始", selection: date(\.startDate), displayedComponents: .date)
                            DatePicker("结束", selection: date(\.endDate), displayedComponents: .date)
                        }
                    } footer: {
                        Text("例如只在本学期内自动跑步；起止日当天都包含在内。")
                    }
                }
                if let error {
                    Section {
                        NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                            Text(verbatim: error)
                        }
                    }
                }
            }
            .modifier(ChingaoEditorChrome(
                title: "定时", isDirty: isDirty,
                canSave: draft.blockingProblem == nil, saving: saving, save: save))
            .animation(.default, value: schedule.enabled)
        }
    }

    private var enabled: Binding<Bool> {
        Binding {
            schedule.enabled
        } set: { on in
            schedule.enabled = on
            // 首次打开给出可直接保存的默认值（默认带 ±10 分钟波动，免得天天准点开始）
            if on && schedule.time.isEmpty {
                schedule.time = "19:00"
                if schedule.supportsJitter { schedule.jitterMinutes = Self.defaultJitterMinutes }
            }
            if on && schedule.weekdays.isEmpty { schedule.weekdays = [1, 3, 5] }
        }
    }

    private static let defaultJitterMinutes = 10

    /// 波动档位；经接口设成别的值时也列出来以显示选中
    private var jitterChoices: [Int] {
        let presets = [0, 5, 10, 15, 20, 30, 45, ChingaoConfig.Schedule.maxJitterMinutes]
        let current = schedule.jitterMinutes ?? 0
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    private var jitter: Binding<Int> {
        Binding {
            schedule.jitterMinutes ?? 0
        } set: {
            schedule.jitterMinutes = $0
        }
    }

    /// HH:mm（北京时间）↔ DatePicker：根视图已注入北京时区，取固定日期上的时分
    private var time: Binding<Date> {
        Binding {
            let parts = schedule.time.split(separator: ":").compactMap { Int($0) }
            let hour = parts.count == 2 ? parts[0] : 19
            let minute = parts.count == 2 ? parts[1] : 0
            return BeijingTime.date(year: 2026, month: 1, day: 1, hour: hour, minute: minute)
        } set: { date in
            let comps = BeijingTime.calendar.dateComponents([.hour, .minute], from: date)
            schedule.time = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
        }
    }

    private var dateRangeEnabled: Binding<Bool> {
        Binding {
            schedule.startDate != nil || schedule.endDate != nil
        } set: { on in
            if on {
                let today = Date()
                schedule.startDate = ScheduleConfig.formatDate(today)
                schedule.endDate = ScheduleConfig.formatDate(
                    BeijingTime.calendar.date(byAdding: .day, value: 90, to: today) ?? today)
            } else {
                schedule.startDate = nil
                schedule.endDate = nil
            }
        }
    }

    private func date(_ keyPath: WritableKeyPath<ChingaoConfig.Schedule, String?>) -> Binding<Date> {
        Binding {
            schedule[keyPath: keyPath].flatMap(ScheduleConfig.parseDate) ?? Date()
        } set: {
            schedule[keyPath: keyPath] = ScheduleConfig.formatDate($0)
        }
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.save(draft)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension ChingaoConfig.Schedule {
    /// 19:30 · 周一、周三和周五 / 19:30 · 每天 / 19:20–19:40 · 工作日（北京时间；有波动时写开始时刻所在的窗口；
    /// 时间在前，行宽不够时截掉星期尾部。「19:30 ±10 分钟」太长，常把星期挤成省略号）
    var summary: String {
        let days = weekdays.sorted()
        let dayText: String
        if days == Array(1...7) {
            dayText = String(localized: "每天")
        } else if days == Array(1...5) {
            dayText = String(localized: "工作日")
        } else {
            // weekdaySymbols 下标 0 = 周日；周一=1…周日=7 取模即对齐。
            // BeijingTime.calendar 没设 locale，星期名会是英文，这里换成当前语言
            var calendar = BeijingTime.calendar
            calendar.locale = .autoupdatingCurrent
            let symbols = calendar.shortWeekdaySymbols
            dayText = days.map { symbols[$0 % 7] }.formatted(.list(type: .and, width: .narrow))
        }
        var clock = time
        let parts = time.split(separator: ":").compactMap { Int($0) }
        if let minutes = jitterMinutes, minutes > 0, parts.count == 2 {
            let center = parts[0] * 60 + parts[1]
            let format = { (minute: Int) in String(format: "%02d:%02d", minute / 60, minute % 60) }
            clock = "\(format(max(0, center - minutes)))–\(format(min(23 * 60 + 59, center + minutes)))"
        }
        return "\(clock) · \(dayText)"
    }
}
