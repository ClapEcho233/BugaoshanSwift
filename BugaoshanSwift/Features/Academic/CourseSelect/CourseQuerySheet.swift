import SwiftUI

/// 高级搜索（搜课页搜索框旁的按钮打开）：条件在表单里一次设好，点「搜索」只查一次。
/// 上半「教务查询」交给教务（课程、教师、开课院系、课程类别、星期 + 节次），下半「在结果中筛选」只在查到的课堂里筛。
/// 院系 82 个，进二级页带搜索框挑；类别同一个二级页
struct CourseQuerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: CourseSelectModel
    /// 查到的课堂：学分的选项从这里取
    let results: [OfferedClass]
    let onApply: (CourseQuery) -> Void

    @State private var draft: CourseQuery

    init(model: CourseSelectModel, initial: CourseQuery, results: [OfferedClass],
         onApply: @escaping (CourseQuery) -> Void) {
        self.model = model
        self.results = results
        self.onApply = onApply
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                serverSection
                resultSection
                Section {
                    Button("重置条件") {
                        withAnimation { draft = CourseQuery() }
                    }
                    .disabled(draft == CourseQuery())
                }
            }
            .navigationTitle("高级搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // 只有结果内筛选时查不了，按钮写「完成」：条件先存着，输了关键字再查
                    Button(draft.hasServerCondition ? "搜索" : "完成") {
                        var applied = draft
                        if applied.weekday == 0 { applied.section = 0 }
                        onApply(applied)
                        dismiss()
                    }
                }
            }
        }
    }

    // MARK: - 教务查询

    private var serverSection: some View {
        Section {
            LabeledContent {
                TextField("课程号或课程名", text: $draft.keyword)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
            } label: {
                Text(Self.courseLabel)
            }
            LabeledContent("上课教师") {
                TextField("可只输一部分", text: $draft.teacher)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
            if let options = model.queryOptions {
                optionLink("开课院系", all: "全部院系", options: options.departments, selection: $draft.department)
                optionLink("课程类别", all: "全部类别", options: options.categories, selection: $draft.category)
            } else if let error = model.queryOptionsError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: error)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("重新读取院系与类别") {
                        Task { await model.loadQueryOptions() }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取院系与类别…")
                        .foregroundStyle(.secondary)
                }
            }
            Picker("星期", selection: $draft.weekday) {
                Text("不限").tag(0)
                ForEach(1...7, id: \.self) { day in
                    Text(verbatim: CourseSelectFormat.weekday(day)).tag(day)
                }
            }
            Picker("节次", selection: $draft.section) {
                Text("不限").tag(0)
                ForEach(CourseQuery.sections, id: \.self) { section in
                    Text("第 \(section) 节").tag(section)
                }
            }
            .disabled(draft.weekday == 0)
        } header: {
            Text("教务查询")
        } footer: {
            Text("至少填一项才能查。星期和节次都选了才交给教务，查的是那一节有课的课堂；只选星期时在查到的结果里筛。")
        }
    }

    private func optionLink(
        _ title: LocalizedStringKey, all: LocalizedStringKey, options: [CourseQueryOptions.Option],
        selection: Binding<String>
    ) -> some View {
        NavigationLink {
            CourseOptionPicker(title: title, allTitle: all, options: options, selection: selection)
        } label: {
            LabeledContent(title) {
                if let name = options.first(where: { $0.code == selection.wrappedValue })?.name {
                    Text(verbatim: name)
                } else {
                    Text(all)
                }
            }
        }
    }

    // MARK: - 结果内筛选

    private var resultSection: some View {
        Section {
            Picker(selection: $draft.campus) {
                Text("不限").tag("")
                ForEach(CourseQuery.campuses, id: \.self) { campus in
                    Text(verbatim: campus).tag(campus)
                }
            } label: {
                Text(Self.campusLabel)
            }
            Picker("选课方式", selection: $draft.mode) {
                Text("不限").tag("")
                ForEach(CourseQuery.modes, id: \.0) { mode in
                    Text(verbatim: mode.1).tag(mode.0)
                }
            }
            Picker("考试类型", selection: $draft.examType) {
                Text("不限").tag("")
                ForEach(CourseQuery.examTypes, id: \.self) { type in
                    Text(verbatim: type).tag(type)
                }
            }
            Picker("学分", selection: $draft.credits) {
                Text("不限").tag(Double?.none)
                ForEach(creditOptions, id: \.self) { value in
                    Text(verbatim: CourseSelectFormat.credits(value)).tag(Double?.some(value))
                }
            }
            Toggle("只看有余量", isOn: $draft.onlyWithSeats)
            Toggle("不与已选课程冲突", isOn: $draft.noConflict)
        } header: {
            Text("在结果中筛选")
        } footer: {
            Text("这些条件不交给教务，只在查到的课堂里筛。冲突按已选课程的星期、节次和周次比对；同一门课的其他班不算冲突（换班会先退掉原来的）。")
        }
    }

    /// 「课程」「校区」在别处已有英文（课表的 Classes、窄列的 Cmp），这里单独一个键
    private static let courseLabel = LocalizedStringResource("course_query.course", defaultValue: "课程")
    private static let campusLabel = LocalizedStringResource("course_query.campus", defaultValue: "校区")

    /// 查到过课堂就用其中出现过的学分，否则给常见的几档
    private var creditOptions: [Double] {
        results.isEmpty
            ? Array(Set([1, 2, 3, 4] + [draft.credits].compactMap { $0 })).sorted()
            : CourseQuery.creditOptions(in: results, keeping: draft.credits)
    }
}

/// 开课院系 / 课程类别的二级选择页：选项多（院系 82 个）时带搜索框，点一项就返回
struct CourseOptionPicker: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let allTitle: LocalizedStringKey
    let options: [CourseQueryOptions.Option]
    @Binding var selection: String

    @State private var filter = ""

    private var trimmedFilter: String { filter.trimmingCharacters(in: .whitespaces) }

    private var visible: [CourseQueryOptions.Option] {
        guard !trimmedFilter.isEmpty else { return options }
        return options.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedFilter) || $0.code.localizedCaseInsensitiveContains(trimmedFilter)
        }
    }

    var body: some View {
        if options.count > 15 {
            list.searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always))
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if trimmedFilter.isEmpty {
                row(Text(allTitle), code: "")
            }
            ForEach(visible) { option in
                row(Text(verbatim: option.name), code: option.code)
            }
        }
        .overlay {
            if visible.isEmpty {
                ContentUnavailableView.search(text: trimmedFilter)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ label: Text, code: String) -> some View {
        Button {
            selection = code
            dismiss()
        } label: {
            HStack {
                label
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                if selection == code {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
    }
}
