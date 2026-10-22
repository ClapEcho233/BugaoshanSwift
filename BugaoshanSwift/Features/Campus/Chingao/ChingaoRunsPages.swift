import SwiftUI

// MARK: - 跑步任务列表

/// 服务器上的执行记录（最新在前）
struct ChingaoRunsPage: View {
    @ObservedObject var model: ChingaoModel

    @State private var runs: [ChingaoRun] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            ForEach(runs) { run in
                NavigationLink {
                    ChingaoRunDetailPage(model: model, run: run)
                } label: {
                    ChingaoRunRow(run: run)
                }
            }
        }
        .overlay {
            ListStateOverlay(
                isLoading: loading && runs.isEmpty,
                errorMessage: runs.isEmpty ? error : nil,
                isEmpty: runs.isEmpty,
                emptyTitle: "还没有跑步任务",
                emptyIcon: "figure.run",
                emptyDescription: "手动开始或定时触发的跑步都会记录在这里。"
            ) {
                Task { await load() }
            }
        }
        .navigationTitle("跑步任务")
        .navigationBarTitleDisplayMode(.inline)
        .listRefreshable {
            await load()
        }
        .task {
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            runs = try await model.runs()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 任务详情

struct ChingaoRunDetailPage: View {
    @ObservedObject var model: ChingaoModel
    @State var run: ChingaoRun

    @State private var pending: Pending?
    @State private var actionError: String?
    @State private var notice: String?
    @State private var confirmCancel = false

    private enum Pending { case cancel, reconcile }

    var body: some View {
        Form {
            headerSection
            timeSection
            if let record = run.result {
                recordSection(record)
            }
            submitSection
            actionSection
        }
        .navigationTitle("跑步详情")
        .navigationBarTitleDisplayMode(.inline)
        .pageRefreshable {
            await reload()
        }
        // 进行中的任务跟随服务端状态刷新
        .task(id: run.state) {
            guard run.state.isActive else { return }
            while !Task.isCancelled && run.state.isActive {
                try? await Task.sleep(for: .seconds(run.state == .running ? 15 : 3))
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionError ?? "")
        }
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                ChingaoStateIcon(run: run, size: 50)
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.title)
                        .font(.headline)
                    (run.isScheduled ? Text("定时触发") : Text("手动开始"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            // 有创高记录时原因在「创高记录」分区里，不重复
            if !run.error.isEmpty, run.result == nil {
                NoticeRow(systemImage: "info.circle", tint: run.tint) {
                    Text(verbatim: run.error)
                }
            }
        }
    }

    private var timeSection: some View {
        Section("时间") {
            timeRow("创建时间", run.createdDate)
            if let begin = run.beginDate {
                timeRow("开始时间", begin)
            }
            if let end = run.endDate {
                timeRow("结束时间", end)
            }
            if let observed = run.diagnostics?.reviewObservedAt, observed > 0 {
                // 服务器跟进（或手动查询）首次查到审核结果的时刻，按跟进间隔会略晚于创高实际审核
                timeRow("审核时间", Date(milliseconds: observed))
            }
        }
    }

    private func timeRow(_ title: LocalizedStringKey, _ date: Date) -> some View {
        LabeledContent(title) {
            Text(date, format: .dateTime.year().month().day().hour().minute().second().beijingTime)
        }
    }

    private func recordSection(_ record: ChingaoRecord) -> some View {
        Section {
            LabeledContent("结果") {
                Text(record.verdict.title)
                    .foregroundStyle(record.verdict.tint)
            }
            if let reason = ChingaoFormat.invalidReason(record) {
                LabeledContent("原因") {
                    Text(verbatim: reason)
                }
            } else if let tip = ChingaoFormat.tip(record) {
                // 上游摘要（「提交成功，待审核」「有效，纳入考核的跑步次数1次」），原样展示
                LabeledContent("说明") {
                    Text(verbatim: tip)
                }
            }
            ChingaoRecordStats(record: record)
            if !record.routeName.isEmpty {
                LabeledContent("场地") {
                    Text(verbatim: record.routeName)
                }
            }
            // 已收录的审核状态已体现在「结果」里，只有未收录的代码才原样展示
            if !record.isCheckStatusKnown {
                LabeledContent("审核状态码") {
                    Text(verbatim: record.checkStatus)
                }
            }
        } header: {
            Text("创高记录")
        } footer: {
            if run.isFollowingReview {
                Text("取自创高运动列表。审核结果出来前，服务器会定时查询并自动更新这里，不会重新提交成绩。")
            } else {
                Text("取自创高运动列表，审核结果以创高为准。")
            }
        }
    }

    private var submitSection: some View {
        Section("提交过程") {
            if !run.sportID.isEmpty {
                LabeledContent("运动 ID") {
                    Text(verbatim: run.sportID)
                        .font(.footnote.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            LabeledContent("传感器数据") {
                Text(sensorText)
            }
            if let diagnostics = run.diagnostics {
                diagnosticRow("预判", at: diagnostics.prejudgeFinishedAt, error: diagnostics.prejudgeError)
                diagnosticRow("保存", at: diagnostics.saveFinishedAt, error: diagnostics.saveError)
                diagnosticRow("传感器上传", at: diagnostics.sensorFinishedAt, error: diagnostics.sensorError)
            }
        }
    }

    @ViewBuilder
    private func diagnosticRow(_ title: LocalizedStringKey, at timestamp: Int64?, error: String?) -> some View {
        if let timestamp, timestamp > 0 {
            LabeledContent(title) {
                Text(Date(milliseconds: timestamp), format: .dateTime.hour().minute().second().beijingTime)
            }
            if let error, !error.isEmpty {
                NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                    Text(verbatim: error)
                }
            }
        }
    }

    private var sensorText: LocalizedStringKey {
        switch run.sensorState {
        case "pending": "待上传"
        case "zip": "已上传（文件）"
        case "form": "已上传（表单）"
        case "failed": "上传失败"
        default: "未到上传阶段"
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        if run.state == .running {
            Section {
                Button(role: .destructive) {
                    confirmCancel = true
                } label: {
                    ProgressButtonLabel(title: "取消本次运动", isLoading: pending == .cancel)
                }
                .disabled(pending != nil)
                .confirmationDialog("取消本次运动？", isPresented: $confirmCancel, titleVisibility: .visible) {
                    Button("取消运动", role: .destructive) {
                        act(.cancel) { try await model.cancel(run) }
                    }
                    Button("继续跑步", role: .cancel) {}
                } message: {
                    Text("取消后不会提交这次成绩。")
                }
            }
        } else if run.state.canReconcile, !run.sportID.isEmpty {
            Section {
                Button {
                    act(.reconcile) { try await model.reconcile(run) }
                } label: {
                    ProgressButtonLabel(title: reconcileTitle, isLoading: pending == .reconcile)
                }
                .disabled(pending != nil)
                if let notice {
                    NoticeRow(systemImage: "info.circle", tint: .secondary) {
                        Text(verbatim: notice)
                    }
                }
            } footer: {
                Text(reconcileFooter)
            }
        }
    }

    private var reconcileTitle: LocalizedStringKey {
        run.state == .completed ? "刷新审核结果" : "查询入库结果"
    }

    private var reconcileFooter: LocalizedStringKey {
        if run.sensorState == "failed" {
            return "只查询创高运动列表并补传失败的传感器数据，不会重新提交成绩。"
        }
        if run.state == .completed || run.state == .invalid {
            return "只查询创高运动列表，不会重新提交成绩。"
        }
        return "只查询创高运动列表，不会重新提交成绩。结果未知时请先核对，再决定是否重新开始。"
    }

    private func act(_ action: Pending, _ work: @escaping () async throws -> ChingaoRun) {
        pending = action
        notice = nil
        Task {
            defer { pending = nil }
            do {
                run = try await work()
            } catch GuardianClient.GuardianError.server(let message) where action == .reconcile {
                // 409：运动列表里暂未找到，服务端不会重发——以提示而非错误弹窗告知
                notice = message
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func reload() async {
        do {
            run = try await model.run(id: run.id)
        } catch {
            actionError = error.localizedDescription
        }
    }
}

// MARK: - 创高成绩

/// 创高运动列表与学期统计（服务器代为登录创高查询，只读）
struct ChingaoRecordsPage: View {
    @ObservedObject var model: ChingaoModel

    @State private var records: [ChingaoRecord] = []
    @State private var stats: [ChingaoTermStat] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if !stats.isEmpty {
                Section("本学期") {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(stats) { stat in
                            VStack(spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text(verbatim: stat.value)
                                        .font(.title2.bold())
                                        .foregroundStyle(Color.accentColor)
                                    Text(verbatim: stat.unit)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .monospacedDigit()
                                Text(verbatim: stat.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            if !records.isEmpty {
                Section("运动记录") {
                    ForEach(records) { record in
                        ChingaoRecordRow(record: record)
                    }
                }
            }
        }
        .overlay {
            ListStateOverlay(
                isLoading: loading && records.isEmpty && stats.isEmpty,
                errorMessage: records.isEmpty && stats.isEmpty ? error : nil,
                isEmpty: records.isEmpty && stats.isEmpty,
                emptyTitle: "暂无运动记录",
                emptyIcon: "medal"
            ) {
                Task { await load() }
            }
        }
        .navigationTitle("创高成绩")
        .navigationBarTitleDisplayMode(.inline)
        .listRefreshable {
            await load()
        }
        .task {
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            (records, stats) = try await model.records()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ChingaoRecordRow: View {
    let record: ChingaoRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let date = record.beginDate {
                    Text(verbatim: ChingaoFormat.dateTime(date))
                        .font(.body.weight(.medium))
                } else {
                    Text(verbatim: record.beginTime)
                        .font(.body.weight(.medium))
                }
                Spacer()
                verdictBadge
            }
            ChingaoRecordStats(record: record)
            if let reason = ChingaoFormat.invalidReason(record) {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if !record.routeName.isEmpty {
                Text(verbatim: record.routeName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var verdictBadge: some View {
        let tint = record.verdict.tint
        return Text(record.verdict.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// 里程 / 时长 / 均速 / 步数（并列数字 + caption）
private struct ChingaoRecordStats: View {
    let record: ChingaoRecord

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            cell(record.odometer, unit: "公里")
            cell(record.activeTime, unit: "时长")
            cell(record.avgSpeed, unit: "km/h")
            cell(record.stepCount, unit: "步")
        }
        .padding(.vertical, 2)
    }

    private func cell(_ value: String, unit: LocalizedStringKey) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: value.isEmpty ? "—" : value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(unit)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
