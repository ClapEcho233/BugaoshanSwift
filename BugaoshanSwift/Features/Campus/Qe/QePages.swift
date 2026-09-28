import SwiftUI
import PhotosUI
import CoreLocation

// MARK: - 综测主页：五育总览 + 功能入口

struct QePage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var index: QeIndex?
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var api: QeApiService {
        QeApiService(auth: environment.qeAuth)
    }

    var body: some View {
        Group {
            if environment.authBus.scuState != .ready {
                ContentUnavailableView("未登录", systemImage: "person.badge.key")
            } else if let index {
                list(index)
            } else if isLoading {
                ProgressView("正在登录综测…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("综测加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage ?? "请重试")
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("综测")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func list(_ index: QeIndex) -> some View {
        List {
            if !index.stuName.isEmpty {
                Section {
                    Label(index.stuName, systemImage: "person.crop.circle")
                        .font(.headline)
                }
            }
            Section("五育记录") {
                ForEach(fiveEduOrdered(index)) { column in
                    HStack {
                        Text(column.typeName)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("获得 \(column.getScore)")
                            Text("上限 \(column.overNum) · 记录 \(column.jlScore)")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
            Section {
                if index.isReportConfirm == false {
                    NavigationLink {
                        QeReportConfirmPage(api: api, onConfirmed: { Task { await load() } })
                    } label: {
                        HStack {
                            Label("综测报告待确认", systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Text("去确认")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink {
                    QeActivitiesPage(api: api)
                } label: {
                    Label("活动报名", systemImage: "square.grid.2x2")
                }
                NavigationLink {
                    QeSignInListPage(api: api)
                } label: {
                    Label("签到 / 签退", systemImage: "checkmark.circle")
                }
                NavigationLink {
                    QeReportPage(api: api)
                } label: {
                    Label("综合素质评价报告", systemImage: "doc.plaintext")
                }
            }
        }
        .refreshable { await load() }
    }

    /// 服务端五育列顺序兜底按 德→劳 排
    private func fiveEduOrdered(_ index: QeIndex) -> [QeFiveEduColumn] {
        let order = Dictionary(uniqueKeysWithValues: QeFiveEduType.allCases.enumerated().map { ($1.rawValue, $0) })
        return index.fiveEdu.sorted { (order[$0.typeId] ?? 99) < (order[$1.typeId] ?? 99) }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            index = try await api.getIndex()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 活动列表（五育筛选 / 状态 / 搜索 / 分页）

struct QeActivitiesPage: View {
    let api: QeApiService

    @State private var items: [QeActivityItem] = []
    @State private var fiveEdu: QeFiveEduType?
    @State private var status = 1   // 1 进行中 / 2 已结束
    @State private var searchText = ""
    @State private var yearOptions: [QeFilterOption] = []
    @State private var yearTime = ""
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Picker("状态", selection: $status) {
                    Text("进行中").tag(1)
                    Text("已结束").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .onChange(of: status) { _, _ in Task { await reload() } }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(title: "全部", selected: fiveEdu == nil) {
                            fiveEdu = nil; Task { await reload() }
                        }
                        ForEach(QeFiveEduType.allCases) { type in
                            chip(title: type.label, selected: fiveEdu == type) {
                                fiveEdu = type; Task { await reload() }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

                if !yearOptions.isEmpty {
                    Picker("学年", selection: $yearTime) {
                        Text("全部学年").tag("")
                        ForEach(yearOptions) { option in
                            Text(option.text).tag(option.value)
                        }
                    }
                    .onChange(of: yearTime) { _, _ in Task { await reload() } }
                }
            }

            Section {
                if let errorMessage, items.isEmpty {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: errorMessage)
                    } actions: {
                        Button("重试") { Task { await reload() } }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else if items.isEmpty && !isLoading {
                    ContentUnavailableView("暂无活动", systemImage: "calendar.badge.exclamationmark")
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(items) { item in
                        NavigationLink {
                            QeActivityDetailPage(api: api, activityId: item.id)
                        } label: {
                            QeActivityRow(item: item)
                        }
                    }
                    if page < totalPages {
                        HStack {
                            Spacer()
                            if isLoadingMore {
                                ProgressView()
                            } else {
                                Button("加载更多") { Task { await loadMore() } }
                            }
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            } footer: {
                if isLoading && items.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("加载中…")
                    }
                }
            }
        }
        .navigationTitle("活动报名")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索活动名称")
        .onSubmit(of: .search) { Task { await reload() } }
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground),
                    in: .capsule
                )
                .foregroundStyle(selected ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
    }

    private func reload() async {
        page = 1
        isLoading = items.isEmpty
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await api.getActivityPageList(
                status: status,
                typeId: fiveEdu?.rawValue ?? "",
                pageIndex: 1,
                yearTime: yearTime,
                activityName: searchText
            )
            items = result.page.items
            totalPages = max(result.page.totalPages, 1)
            if yearOptions.isEmpty { yearOptions = result.yearTime }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard page < totalPages, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let result = try await api.getActivityPageList(
                status: status,
                typeId: fiveEdu?.rawValue ?? "",
                pageIndex: next,
                yearTime: yearTime,
                activityName: searchText
            )
            page = next
            items += result.page.items
            totalPages = max(result.page.totalPages, 1)
        } catch {
            // 翻页失败静默：保留下拉刷新兜底
        }
    }
}

/// 活动列表行
struct QeActivityRow: View {
    let item: QeActivityItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(item.actionName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                if item.isSignedUp {
                    Text("已报名")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.15), in: .capsule)
                        .foregroundStyle(.green)
                }
            }
            if !item.typeName.isEmpty || !item.actionType.isEmpty {
                Text([item.actionType, item.typeName, item.actionLevel].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !item.actionTime.isEmpty {
                Label(item.actionTime, systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !item.bmTime.isEmpty {
                Label("报名 \(item.bmTime)", systemImage: "pencil.and.listclip")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !item.actionField.isEmpty {
                Label(item.actionField, systemImage: "mappin.and.ellipse")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if item.isQD == "1" {
                    signBadge("需签到", done: item.qdStatus == "1")
                }
                if item.isQT == "1" {
                    signBadge("需签退", done: item.qtStatus == "1")
                }
                if item.isQD != "1" && item.isQT != "1" {
                    Text("无需签到")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func signBadge(_ title: String, done: Bool) -> some View {
        Text(done ? "\(title) ✓" : title)
            .font(.caption2)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(
                (done ? Color.green : Color.orange).opacity(0.14),
                in: .capsule
            )
            .foregroundStyle(done ? .green : .orange)
    }
}

// MARK: - 活动详情 + 报名/取消报名

struct QeActivityDetailPage: View {
    let api: QeApiService
    let activityId: String

    @State private var detail: QeActivityDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var actionResult: String?
    @State private var isSubmitting = false
    @State private var showCancelConfirm = false
    @State private var showRolePicker = false

    var body: some View {
        Group {
            if let detail {
                list(detail)
            } else if isLoading {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage ?? "请重试")
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("活动详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("操作结果", isPresented: .init(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionResult ?? "")
        }
        .confirmationDialog("确定取消报名？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
            Button("取消报名", role: .destructive) {
                Task { await submitCancel() }
            }
        }
        .confirmationDialog("选择参与角色", isPresented: $showRolePicker, titleVisibility: .visible) {
            ForEach(detail?.actionRole ?? []) { role in
                Button(role.text.isEmpty ? role.value : role.text) {
                    Task { await submitApply(userRole: role.value) }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func list(_ detail: QeActivityDetail) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(detail.actionName)
                        .font(.headline)
                    Text(
                        [detail.actionBigType, detail.typeName, detail.actionLevel]
                            .filter { !$0.isEmpty }.joined(separator: " · ")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            Section("时间与名额") {
                row("活动时间", detail.activityTime)
                row("报名时间", detail.bmTime)
                if !detail.limitNum.isEmpty { row("名额", detail.limitNum) }
                if !detail.qdTime.isEmpty { row("签到时间", detail.qdTime) }
                if !detail.qtTime.isEmpty { row("签退时间", detail.qtTime) }
                if !detail.qdTypeName.isEmpty { row("签到方式", detail.qdTypeName) }
                if !detail.qdMemo.isEmpty { row("签到说明", detail.qdMemo) }
            }
            Section("组织信息") {
                if !detail.yearTerm.isEmpty { row("学期", detail.yearTerm) }
                if !detail.publishUnitName.isEmpty { row("发布单位", detail.publishUnitName) }
                if !detail.applyMenName.isEmpty { row("申请人", detail.applyMenName) }
                if !detail.actionField.isEmpty { row("地点", detail.actionField) }
                if !detail.collegeNoLimit.isEmpty { row("面向学院", detail.collegeNoLimit) }
                if !detail.specialtyNameLimit.isEmpty { row("面向专业", detail.specialtyNameLimit) }
            }
            if !detail.actionIntro.isEmpty || !detail.memo.isEmpty {
                Section("活动介绍") {
                    if !detail.actionIntro.isEmpty {
                        Text(detail.actionIntro).font(.subheadline)
                    }
                    if !detail.memo.isEmpty {
                        Text(detail.memo).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button {
                    if detail.isSignedUp {
                        showCancelConfirm = true
                    } else if !detail.actionRole.isEmpty {
                        showRolePicker = true
                    } else {
                        Task { await submitApply(userRole: "") }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting {
                            ProgressView()
                        } else if detail.isSignedUp {
                            Text("取消报名")
                                .font(.headline.weight(.semibold))
                        } else {
                            Text("报名")
                                .font(.headline.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .tint(detail.isSignedUp ? .red : .accentColor)
                .disabled(isSubmitting)
                .listRowBackground(Color.clear)
            }
        }
        .refreshable { await load() }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .font(.subheadline)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
        } label: {
            Text(label).font(.subheadline)
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await api.getActivityDetail(id: activityId)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func submitApply(userRole: String) async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.saveApplyActivity(actionId: id, userRole: userRole)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? "报名成功" : result.errmsg) : result.errmsg
            await load()
        } catch {
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func submitCancel() async {
        guard let id = detail?.id else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.cancelApply(actionId: id)
            actionResult = result.isSuccess ? (result.errmsg.isEmpty ? "已取消报名" : result.errmsg) : result.errmsg
            await load()
        } catch {
            actionResult = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 待签到列表

struct QeSignInListPage: View {
    let api: QeApiService

    @State private var items: [QeSignItem] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                } actions: {
                    Button("重试") { Task { await reload() } }
                        .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else if items.isEmpty && !isLoading {
                ContentUnavailableView("暂无待签到活动", systemImage: "checkmark.seal")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(items) { item in
                    if item.canSign {
                        NavigationLink {
                            QeSignPage(api: api, signId: item.id, qdType: item.qdType)
                        } label: {
                            row(item)
                        }
                    } else {
                        row(item)
                    }
                }
                if page < totalPages {
                    HStack {
                        Spacer()
                        if isLoadingMore {
                            ProgressView()
                        } else {
                            Button("加载更多") { Task { await loadMore() } }
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("签到 / 签退")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isLoading && items.isEmpty {
                ProgressView("加载中…")
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func row(_ item: QeSignItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(item.actionName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(item.statusText)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(
                        (item.canSign ? Color.blue : Color.gray).opacity(0.14),
                        in: .capsule
                    )
                    .foregroundStyle(item.canSign ? .blue : .secondary)
            }
            if !item.actionType.isEmpty {
                Text(item.actionType).font(.caption).foregroundStyle(.secondary)
            }
            if !item.actionTime.isEmpty {
                Label(item.actionTime, systemImage: "clock")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !item.actionField.isEmpty {
                Label(item.actionField, systemImage: "mappin.and.ellipse")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !item.qdTypeName.isEmpty {
                Label(item.qdTypeName, systemImage: "qrcode")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !item.fzr.isEmpty {
                Label("负责人 \(item.fzr)", systemImage: "person")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func reload() async {
        page = 1
        isLoading = items.isEmpty
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await api.getSignInActivityList(pageIndex: 1)
            items = result.items
            totalPages = max(result.totalPages, 1)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard page < totalPages, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let result = try await api.getSignInActivityList(pageIndex: next)
            page = next
            items += result.items
            totalPages = max(result.totalPages, 1)
        } catch {
        }
    }
}

// MARK: - 签到/签退提交页（按 QDType 分形态：验证码/照片/附件/位置/扫码）

struct QeSignPage: View {
    let api: QeApiService
    let signId: String
    let qdType: String

    @State private var info: QeSignInfo?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var resultMessage: String?
    @State private var isLocating = false

    // 输入态
    @State private var captchaText = ""
    @State private var qrContent = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var photoImage: UIImage?
    @State private var isUploading = false
    @State private var showCamera = false
    @State private var showFileImporter = false
    @State private var attachmentName: String?
    @State private var attachmentData: Data?
    @State private var uploadedCount = 0

    private var needsCaptcha: Bool { qdType == "1" }
    private var needsPhoto: Bool { qdType == "3" || qdType == "5" }
    private var needsAttachment: Bool { qdType == "4" }
    private var needsLocation: Bool { qdType == "5" || qdType == "6" || qdType == "8" }
    private var needsScan: Bool { !needsCaptcha && !needsPhoto && !needsAttachment && !needsLocation }

    var body: some View {
        Group {
            if let info {
                form(info)
            } else if isLoading {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage ?? "请重试")
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("签到")
        .navigationBarTitleDisplayMode(.inline)
        .alert("签到结果", isPresented: .init(
            get: { resultMessage != nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: resultMessage ?? "")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    photoImage = image
                    await uploadPhoto(image)
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            QeCameraPicker { image in
                photoImage = image
                Task { await uploadPhoto(image) }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result {
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    attachmentName = url.lastPathComponent
                    attachmentData = data
                    Task { await uploadAttachment(data, name: url.lastPathComponent) }
                }
            }
        }
    }

    private func form(_ info: QeSignInfo) -> some View {
        List {
            Section("活动") {
                LabeledContent("活动", value: info.actionName)
                if !info.qdTime.isEmpty { LabeledContent("签到时间", value: info.qdTime) }
                if !info.qtTime.isEmpty { LabeledContent("签退时间", value: info.qtTime) }
                if !info.qdMemo.isEmpty { LabeledContent("说明", value: info.qdMemo) }
            }

            if needsCaptcha {
                Section("验证码签到") {
                    TextField("输入现场公布的验证码", text: $captchaText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            if needsPhoto {
                Section("拍照签到") {
                    if let photoImage {
                        Image(uiImage: photoImage)
                            .resizable().scaledToFill()
                            .frame(height: 140)
                            .clipShape(.rect(cornerRadius: 10))
                    }
                    HStack {
                        Button {
                            showCamera = true
                        } label: {
                            Label("拍照", systemImage: "camera")
                        }
                        .disabled(isUploading)
                        Spacer()
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        .disabled(isUploading)
                    }
                    if isUploading { ProgressView("上传中…") }
                    if uploadedCount > 0 {
                        Label("已上传 \(uploadedCount) 张", systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
            }
            if needsAttachment {
                Section("附件签到") {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label(attachmentName.map { "已选择：\($0)" } ?? "选择附件", systemImage: "paperclip")
                    }
                    .disabled(isUploading)
                    if isUploading { ProgressView("上传中…") }
                    if uploadedCount > 0 {
                        Label("已上传 \(uploadedCount) 个", systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
            }
            if needsLocation {
                Section("位置签到") {
                    if !info.signPlcae.isEmpty {
                        Label(info.signPlcae, systemImage: "location.fill")
                            .font(.subheadline)
                    }
                    Button {
                        Task { await locate() }
                    } label: {
                        if isLocating {
                            HStack { ProgressView(); Text("定位中…") }
                        } else {
                            Label(!info.signPlcae.isEmpty ? "重新获取位置" : "获取当前位置",
                                  systemImage: "location")
                        }
                    }
                    .disabled(isLocating)
                }
            }
            if needsScan {
                Section {
                    TextField("输入二维码内容", text: $qrContent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("扫码签到")
                } footer: {
                    Text("现场扫码得到的内容可从组织方获取后手动输入。")
                }
            }

            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("提交签到/签退").font(.headline.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .tint(.accentColor)
                .disabled(isSubmitting || !canSubmit)
                .listRowBackground(Color.clear)
            } footer: {
                if !canSubmit, let hint {
                    Text(hint)
                }
            }
        }
    }

    private var canSubmit: Bool {
        if needsCaptcha { return !captchaText.isEmpty }
        if needsPhoto { return uploadedCount > 0 && (!needsLocation || info?.signPlcae.isEmpty == false) }
        if needsAttachment { return uploadedCount > 0 }
        if needsLocation { return info?.signPlcae.isEmpty == false }
        return !qrContent.isEmpty
    }

    private var hint: String? {
        if needsCaptcha { return "请输入验证码" }
        if needsPhoto && uploadedCount == 0 { return "请拍照并上传" }
        if needsLocation && info?.signPlcae.isEmpty != false { return "请获取位置" }
        if needsScan { return "请输入二维码内容" }
        return nil
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            info = try await api.getSignInActivityInfo(id: signId, qdType: qdType)
            uploadedCount = info?.fileList.count ?? 0
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func uploadPhoto(_ image: UIImage) async {
        guard let info, !info.serviceUploadUrl.isEmpty else {
            resultMessage = "上传端点缺失（ServiceUploadUrl）"
            return
        }
        // 与 H5 一致：压到 ~1280px、JPEG 0.5，data URL 提交
        let resized = image.resizedMaxDimension(1280)
        guard let data = resized.jpegData(compressionQuality: 0.5) else { return }
        let dataUrl = "data:image/jpeg;base64,\(data.base64EncodedString())"
        isUploading = true
        defer { isUploading = false }
        do {
            let address = try await api.uploadSignFile(uploadUrl: info.serviceUploadUrl, dataUrl: dataUrl)
            self.info?.appendFile(address: address)
            uploadedCount += 1
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "上传失败"
        }
    }

    private func uploadAttachment(_ data: Data, name: String) async {
        guard let info, !info.serviceUploadUrl.isEmpty else {
            resultMessage = "上传端点缺失（ServiceUploadUrl）"
            return
        }
        let ext = (name as NSString).pathExtension.lowercased()
        let mime = ["jpg": "jpeg", "jpeg": "jpeg", "png": "png", "pdf": "pdf"][ext] ?? "octet-stream"
        let dataUrl = "data:application/\(mime);base64,\(data.base64EncodedString())"
        isUploading = true
        defer { isUploading = false }
        do {
            let address = try await api.uploadSignFile(uploadUrl: info.serviceUploadUrl, dataUrl: dataUrl)
            self.info?.appendFile(address: address)
            uploadedCount += 1
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "上传失败"
        }
    }

    private func locate() async {
        isLocating = true
        defer { isLocating = false }
        do {
            let location = try await QeLocationFetcher.shared.requestOnce()
            guard var info else { return }
            // 服务端反查：坐标 → 规范化签到地址（与 H5 同一链路）
            let fixed = try await api.getActivityLocation(id: info.id, lng: location.coordinate.longitude, lat: location.coordinate.latitude)
            info.setLocation(lat: fixed.lat, lng: fixed.lng, place: fixed.addr)
            self.info = info
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "定位失败"
        }
    }

    private func submit() async {
        guard var info else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        if needsCaptcha { info.qdParam = captchaText }
        if needsScan { info.content = qrContent }
        do {
            let model = try info.serialized()
            let result = try await api.saveStuActivitySign(model: model)
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? "提交成功" : "提交失败") : result.errmsg
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 综测报告（学年列表）

struct QeReportPage: View {
    let api: QeApiService

    @State private var items: [QeReportYearItem] = []
    @State private var yearOptions: [QeFilterOption] = []
    @State private var yearTime = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else if items.isEmpty && !isLoading {
                ContentUnavailableView("暂无综测报告", systemImage: "doc.plaintext")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    if !yearOptions.isEmpty {
                        Picker("学年", selection: $yearTime) {
                            Text("全部学年").tag("")
                            ForEach(yearOptions) { Text($0.text).tag($0.value) }
                        }
                        .onChange(of: yearTime) { _, _ in Task { await load() } }
                    }
                }
                ForEach(items) { item in
                    NavigationLink {
                        QeReportDetailPage(api: api, reportId: item.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.yearTime).font(.subheadline.weight(.semibold))
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                                GridRow {
                                    Text("学业").font(.caption2).foregroundStyle(.secondary)
                                    Text("综合").font(.caption2).foregroundStyle(.secondary)
                                    Text("班级排名").font(.caption2).foregroundStyle(.secondary)
                                    Text("专业排名").font(.caption2).foregroundStyle(.secondary)
                                }
                                GridRow {
                                    Text(item.studyScore).font(.caption.weight(.medium))
                                    Text(item.sumScore).font(.caption.weight(.medium))
                                    Text(item.sumClassRank).font(.caption)
                                    Text(item.sumSpecialtyRank).font(.caption)
                                }
                            }
                            HStack(spacing: 6) {
                                fiveEduBadge("德", item.typeScore1)
                                fiveEduBadge("智", item.typeScore2)
                                fiveEduBadge("体", item.typeScore3)
                                fiveEduBadge("美", item.typeScore4)
                                fiveEduBadge("劳", item.typeScore5)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("综合素质评价报告")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isLoading && items.isEmpty { ProgressView("加载中…") }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func fiveEduBadge(_ label: String, _ score: String) -> some View {
        Text("\(label) \(score.isEmpty ? "-" : score)")
            .font(.caption2)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: .capsule)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await api.getEvaluationReportList(yearTime: yearTime)
            items = result.page.items
            if yearOptions.isEmpty { yearOptions = result.yearTime }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 综测报告确认页

struct QeReportConfirmPage: View {
    let api: QeApiService
    var onConfirmed: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var order: QeReportOrder?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var resultMessage: String?

    var body: some View {
        Group {
            if let order {
                list(order)
            } else if isLoading {
                ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage ?? "请重试")
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("报告确认")
        .navigationBarTitleDisplayMode(.inline)
        .alert("操作结果", isPresented: .init(
            get: { resultMessage != nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: resultMessage ?? "")
        }
        .task { await load() }
    }

    private func list(_ order: QeReportOrder) -> some View {
        List {
            Section("批次") {
                LabeledContent("名称", value: order.orderConfig.orderName)
                LabeledContent("学年", value: order.orderConfig.yearTime)
                LabeledContent("阶段", value: order.orderConfig.judgeJc)
                LabeledContent("状态", value: order.orderConfig.statusName)
                if !order.orderConfig.beTime.isEmpty {
                    LabeledContent("时间", value: order.orderConfig.beTime)
                }
                if !order.orderConfig.tip.isEmpty {
                    Text(order.orderConfig.tip).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("学生信息") {
                LabeledContent("姓名", value: order.studentInfo.name)
                LabeledContent("学号", value: order.studentInfo.studentId)
                LabeledContent("学院", value: order.studentInfo.collegeName)
                LabeledContent("专业", value: order.studentInfo.specialtyName)
                if !order.studentInfo.className.isEmpty {
                    LabeledContent("班级", value: order.studentInfo.className)
                }
            }
            Section("成绩") {
                LabeledContent("综合素质测评成绩", value: order.judgeScore.sumScore)
                LabeledContent("学业成绩", value: order.judgeScore.studyScore)
                LabeledContent("五育素质成绩", value: order.judgeScore.typeScore)
                LabeledContent("班级排名百分位", value: order.judgeScore.sumClassRankBL)
                LabeledContent("专业排名百分位", value: order.judgeScore.sumSpecialtyRankBL)
                if !order.judgeScore.statusName.isEmpty {
                    LabeledContent("状态", value: order.judgeScore.statusName)
                }
            }
            if !order.ksScore.isEmpty {
                Section("课程成绩") {
                    ForEach(Array(order.ksScore.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row["CourseName"] ?? row["TermNoText"] ?? "")
                                .font(.subheadline)
                            HStack {
                                Text(row["TermNoText"] ?? "").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(row["Score"] ?? "").font(.caption.weight(.semibold))
                            }
                        }
                    }
                }
            }
            Section {
                Button {
                    Task { await confirm() }
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting { ProgressView() } else {
                            Text("确认综测报告").font(.headline.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .tint(.accentColor)
                .disabled(isSubmitting)
                .listRowBackground(Color.clear)
            } footer: {
                Text("确认后即视为对本学年综测结果无异议。")
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            order = try await api.getEvaluationReportPage()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func confirm() async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try await api.saveReportConfirm()
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? "已确认" : "确认失败") : result.errmsg
            if result.isSuccess {
                onConfirmed?()
                try? await Task.sleep(for: .seconds(1))
                dismiss()
            }
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 综测报告详情（学业 + 五育页签）

struct QeReportDetailPage: View {
    let api: QeApiService
    let reportId: String

    private struct Tab: Identifiable, Hashable {
        let typeId: String
        let title: String
        var id: String { typeId }
    }

    private static let tabs: [Tab] = [
        Tab(typeId: "2", title: "专业学习"),
        Tab(typeId: QeFiveEduType.deyu.rawValue, title: QeFiveEduType.deyu.label),
        Tab(typeId: QeFiveEduType.zhiyu.rawValue, title: QeFiveEduType.zhiyu.label),
        Tab(typeId: QeFiveEduType.tiyu.rawValue, title: QeFiveEduType.tiyu.label),
        Tab(typeId: QeFiveEduType.meiyu.rawValue, title: QeFiveEduType.meiyu.label),
        Tab(typeId: QeFiveEduType.laoyu.rawValue, title: QeFiveEduType.laoyu.label),
    ]

    @State private var selectedTab: Tab = QeReportDetailPage.tabs[0]
    @State private var details: [String: QeReportDetail] = [:]
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Picker("维度", selection: $selectedTab) {
                    ForEach(Self.tabs) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .onChange(of: selectedTab) { _, _ in Task { await load(selected: selectedTab) } }
            }
            if let detail = details[selectedTab.typeId] {
                Section {
                    LabeledContent("总分", value: detail.allScore.isEmpty ? "-" : detail.allScore)
                    if !detail.className.isEmpty {
                        LabeledContent("班级", value: detail.className)
                    }
                }
                if !detail.actionScores.isEmpty {
                    Section("活动明细") {
                        ForEach(detail.actionScores) { score in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(score.name).font(.subheadline)
                                HStack {
                                    if !score.time.isEmpty {
                                        Text(score.time).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(score.score.isEmpty ? "-" : score.score)
                                        .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                }
                if selectedTab.typeId == "2", !detail.ksScore.isEmpty {
                    Section("课程成绩") {
                        ForEach(Array(detail.ksScore.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row["CourseName"] ?? row["TermNoText"] ?? "")
                                    .font(.subheadline)
                                HStack {
                                    Text(row["TermNoText"] ?? "").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(row["Score"] ?? "").font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                }
                if detail.actionScores.isEmpty && detail.ksScore.isEmpty {
                    ContentUnavailableView("暂无记录", systemImage: "tray")
                        .listRowBackground(Color.clear)
                }
            } else if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("加载中…").foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                } actions: {
                    Button("重试") { Task { await load(selected: selectedTab) } }
                        .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("报告详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load(selected: selectedTab) }
    }

    private func load(selected tab: Tab) async {
        guard details[tab.typeId] == nil else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            details[tab.typeId] = try await api.getEvaluationReport(id: reportId, typeId: tab.typeId)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 定位/相机辅助

/// 一次性定位（CLLocationManager 包装；超时 10s）
@MainActor
final class QeLocationFetcher: NSObject, CLLocationManagerDelegate {

    static let shared = QeLocationFetcher()

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestOnce() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let status = self.manager.authorizationStatus
            switch status {
            case .notDetermined:
                self.manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                continuation.resume(throwing: SCUError.service("定位权限被拒绝，请到系统设置中开启"))
                self.continuation = nil
                return
            default:
                break
            }
            self.manager.requestLocation()
            // 超时兜底
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(throwing: SCUError.service("定位超时，请重试"))
                }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                if self.continuation != nil { self.manager.requestLocation() }
            case .denied, .restricted:
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(throwing: SCUError.service("定位权限被拒绝，请到系统设置中开启"))
                }
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else { return }
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: location)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(throwing: SCUError.service("定位失败: \(error.localizedDescription)"))
            }
        }
    }
}

/// 相机拍照（模拟器无相机时调用方应只展示相册入口）
struct QeCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
        } else {
            picker.sourceType = .photoLibrary
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: QeCameraPicker
        init(_ parent: QeCameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - 图片压缩辅助（对齐 H5 $compress：超过 ~1MB 缩放 + JPEG 0.5）

extension UIImage {
    func resizedMaxDimension(_ maxDimension: CGFloat) -> UIImage {
        let largest = max(size.width, size.height)
        guard largest > maxDimension, largest > 0 else { return self }
        let scaleFactor = maxDimension / largest
        let newSize = CGSize(width: size.width * scaleFactor, height: size.height * scaleFactor)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
