import SwiftUI

// MARK: - 成绩单 tab（credit_list_page.dart）：学时汇总 + 按学年分组 + 多选导出到邮箱

struct CcylCreditListPage: View {
    let api: CcylApiService
    @ObservedObject var store: CcylStore

    var body: some View {
        let summary = CcylCreditSummary(store.credits)
        // 多选不用系统编辑态（List selection + editMode）：行首勾选圈滑入会把行变窄，长标题当场
        // 换行、跳一下；改为行尾「+N」那一栏原地换成勾选圈，行宽不变（录屏逐帧实测）
        List {
            if !store.credits.isEmpty {
                Section {
                    summaryHeader(summary)
                    typeGrid(summary)
                } footer: {
                    if summary.hasUncounted {
                        Text("只统计已发放的学时")
                    }
                }
            }
            ForEach(summary.years) { year in
                Section {
                    ForEach(year.credits) { credit in
                        creditRow(credit)
                    }
                } header: {
                    HStack {
                        yearTitle(year.startYear)
                        Spacer()
                        Text("\(CcylHours.text(year.hours)) 学时")
                    }
                }
            }
            // 选择时给底部操作栏让出滚动余量，最后几行能滚到栏的上方。用占位行而不是
            // contentMargins：滚到底时退出选择，余量一撤内容会瞬间回弹一大截（滚动视图不给
            // inset 变化做动画，录屏实测）；行的增删由列表带动画，偏移跟着平滑回落
            if store.selecting {
                Color.clear
                    .frame(height: 40)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityHidden(true)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: !store.creditsLoaded || (store.creditsLoading && store.credits.isEmpty),
                errorMessage: store.credits.isEmpty ? store.creditsError : nil,
                isEmpty: store.creditsLoaded && store.credits.isEmpty,
                emptyTitle: "还没有学时记录",
                emptyIcon: "doc.text",
                emptyDescription: "参加活动并完成签到签退后，学时发放到这里"
            ) { Task { await store.loadCredits(api) } }
        }
        .listRefreshable { await store.loadCredits(api) }
        // 多选时浮在 tab bar 上方的操作栏：全选 + 导出。用覆盖层而非 safeAreaBar：插入/移除
        // safeAreaBar 会改底部安全区，tab bar 下的滚动边缘模糊在动画结束后才跳到新位置，
        // 整条模糊带一闪、底部几行跟着跳（录屏实测）
        .overlay(alignment: .bottom) {
            ZStack {
                // 不往下滑出：玻璃按钮滑过 tab bar 的玻璃时两层会糊成一团
                if store.selecting {
                    selectionBar
                        .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: store.selecting)
        }
        .task {
            if !store.creditsLoaded { await store.loadCredits(api) }
            await store.loadDictsIfNeeded(api)
        }
        // 导出 sheet 与结果提示挂在 CcylPage（TabView 外），见 CcylPage
    }

    // MARK: 汇总

    private func summaryHeader(_ summary: CcylCreditSummary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("已获学时")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: CcylHours.text(summary.total))
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.tint)
                    Text("学时")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(summary.countedRecords) 条记录")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    /// 能力类型 × 学时：大数字 + caption（同综测五育统计）。字典拉到时列出全部类型，
    /// 没有学时的淡显，一眼看出哪类还空着；拉不到时只列已有的
    private func typeGrid(_ summary: CcylCreditSummary) -> some View {
        let hours = Dictionary(summary.byType.map { ($0.name, $0.hours) }, uniquingKeysWith: +)
        var names = store.scoreTypes.map(\.name)
        names += summary.byType.map(\.name).filter { !names.contains($0) }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(names, id: \.self) { name in
                let value = hours[name] ?? 0
                VStack(spacing: 3) {
                    Text(verbatim: CcylHours.text(value))
                        .font(.title3.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .foregroundStyle(value > 0 ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.tertiary))
                    Text(verbatim: name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 8)
    }

    private func yearTitle(_ startYear: Int?) -> Text {
        guard let startYear else { return Text("其他") }
        return Text("\(String(startYear))–\(String(startYear + 1)) 学年")
    }

    // MARK: 成绩行

    private func creditRow(_ credit: CyclCredit) -> some View {
        let counted = CcylCreditSummary.counts(credit)
        let selected = store.selectedCreditIds.contains(credit.id)
        return HStack(alignment: .center, spacing: 12) {
            CcylCreditRowContent(credit: credit)
            Spacer(minLength: 8)
            // 行尾一栏两种内容叠放、只换透明度：栏宽恒定，切换选择时行内文字不重排
            ZStack(alignment: .trailing) {
                Text(verbatim: "+\(CcylHours.text(credit.classHour))")
                    .font(.headline)
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(counted ? Color.green : Color.secondary)
                    .opacity(store.selecting ? 0 : 1)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(store.selecting ? 1 : 0)
                    .scaleEffect(store.selecting ? 1 : 0.6)
            }
            .frame(minWidth: 32, alignment: .trailing)
            .animation(.snappy, value: store.selecting)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .onTapGesture {
            guard store.selecting else { return }
            if selected {
                store.selectedCreditIds.remove(credit.id)
            } else {
                store.selectedCreditIds.insert(credit.id)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(store.selecting ? (selected ? Text("已选中") : Text("未选中")) : Text("\(CcylHours.text(credit.classHour)) 学时"))
        .accessibilityAddTraits(store.selecting ? (selected ? [.isButton, .isSelected] : .isButton) : [])
    }

    // MARK: 多选导出

    private var selectionBar: some View {
        let allSelected = !store.credits.isEmpty && store.selectedCreditIds.count == store.credits.count
        return HStack(spacing: 12) {
            Button {
                store.selectedCreditIds = allSelected ? [] : Set(store.credits.map(\.id))
            } label: {
                allSelected ? Text("取消全选") : Text("全选")
            }
            .buttonStyle(.glass)
            Button {
                store.showsExportSheet = true
            } label: {
                ZStack {
                    Text("导出 \(store.selectedCreditIds.count) 条到邮箱")
                        .contentTransition(.numericText())
                        .animation(.snappy, value: store.selectedCreditIds.count)
                        .opacity(store.exporting ? 0 : 1)
                    if store.exporting { ProgressView() }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .disabled(store.selectedCreditIds.isEmpty || store.exporting)
            .animation(.snappy, value: store.selectedCreditIds.isEmpty)
        }
        .font(.headline)
        .controlSize(.large)
        .scenePadding(.horizontal)
        .padding(.bottom, 8)
    }

}

/// 导出到邮箱：铺满宽度的 large sheet（半屏浮动 sheet 在 iOS 27.0 出现时会从左往右漂，见 docs/agents/ui-patterns.md），
/// 空间用来列出要发送的内容：数量/学时/能力类型、按能力类型分项、所选记录。邮箱记住上次填的
/// （成绩单 PDF 由第二课堂服务器发送，H5 要求 QQ 邮箱）
struct CcylExportSheet: View {
    /// 所选记录
    let credits: [CyclCredit]
    let onExport: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("ccyl_export_email") private var email = ""
    @FocusState private var emailFocused: Bool

    private var trimmed: String { email.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let summary = CcylCreditSummary(credits)
        let records = credits.sorted {
            (CcylSignDate.parse($0.createTime) ?? .distantPast) > (CcylSignDate.parse($1.createTime) ?? .distantPast)
        }
        NavigationStack {
            Form {
                Section {
                    TextField("QQ 邮箱", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .focused($emailFocused)
                        .onSubmit(submit)
                } header: {
                    Text("接收邮箱")
                } footer: {
                    Text("第二课堂服务器会把下面的记录生成一份 PDF 成绩单，发送到这个邮箱")
                }
                Section {
                    HStack(spacing: 4) {
                        CcylStatCell(title: "记录") {
                            Text(verbatim: "\(credits.count)")
                        }
                        Divider()
                        CcylStatCell(title: "学时") {
                            Text(verbatim: CcylHours.text(summary.total))
                                .foregroundStyle(.tint)
                        }
                        Divider()
                        CcylStatCell(title: "能力类型") {
                            Text(verbatim: "\(summary.byType.count)")
                        }
                    }
                    .padding(.vertical, 6)
                    // 下方分隔线从行首起（默认对齐第一段文字，会从第一个数字中间开始）
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    ForEach(summary.byType) { type in
                        HStack {
                            Text(verbatim: type.name)
                            Spacer()
                            Text("\(CcylHours.text(type.hours)) 学时")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("导出内容")
                } footer: {
                    if summary.hasUncounted {
                        Text("未发放的记录也会导出，但不计入学时")
                    }
                }
                Section {
                    ForEach(records) { credit in
                        HStack(alignment: .center, spacing: 12) {
                            CcylCreditRowContent(credit: credit, showsYear: true)
                            Spacer(minLength: 8)
                            Text(verbatim: "+\(CcylHours.text(credit.classHour))")
                                .font(.headline)
                                .fontDesign(.rounded)
                                .monospacedDigit()
                                .foregroundStyle(CcylCreditSummary.counts(credit) ? Color.green : Color.secondary)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("记录")
                }
            }
            // 键盘挡住下面的概览与记录：一滚动就收起
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("导出到邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导出", action: submit)
                        .disabled(!trimmed.contains("@"))
                }
            }
            // 还没填过邮箱时直接弹出键盘
            .onAppear {
                if trimmed.isEmpty { emailFocused = true }
            }
        }
    }

    private func submit() {
        guard trimmed.contains("@") else { return }
        dismiss()
        onExport(trimmed)
    }
}
