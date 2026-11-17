import SwiftUI
import PhotosUI
import CoreLocation

// MARK: - 待签到列表

struct QeSignInListPage: View {
    let api: QeApiService

    @State private var items: [QeSignItem] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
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
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await loadMore() } }
                }
            } footer: {
                if !items.isEmpty {
                    Text("仅在签到/签退时间段内可提交")
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            ListStateOverlay(
                isLoading: !hasLoaded || (isLoading && items.isEmpty),
                errorMessage: items.isEmpty ? errorMessage : nil,
                isEmpty: items.isEmpty,
                emptyTitle: "暂无待签到活动",
                emptyIcon: "checkmark.seal",
                emptyDescription: "已报名且需要签到的活动会出现在这里"
            ) { Task { await reload() } }
        }
        .listRefreshable { await reload() }
        .navigationTitle("签到 / 签退")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !hasLoaded { await reload() }
        }
    }

    private func row(_ item: QeSignItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: item.actionName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
                QeBadge(verbatim: item.statusText, tint: statusTint(item))
            }
            if !item.actionTime.isEmpty {
                QeMetaLine(icon: "clock", text: QeTimeRange.display(item.actionTime))
            }
            if !item.actionField.isEmpty {
                QeMetaLine(icon: "mappin.and.ellipse", text: item.actionField)
            }
            HStack(spacing: 6) {
                if !item.qdTypeName.isEmpty {
                    QeBadge(verbatim: item.qdTypeName, tint: .accentColor)
                }
                if !item.actionType.isEmpty {
                    QeBadge(verbatim: item.actionType, tint: .secondary)
                }
                Spacer(minLength: 0)
                if !item.fzr.isEmpty {
                    Text("负责人 \(item.fzr)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func statusTint(_ item: QeSignItem) -> Color {
        switch item.isSIgn {
        case "1": return .accentColor
        case "2", "3": return .green
        default: return .secondary
        }
    }

    private func reload() async {
        page = 1
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let result = try await api.getSignInActivityList(pageIndex: 1)
            items = result.items
            totalPages = max(result.totalPages, 1)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func loadMore() async {
        guard page < totalPages, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let result = try await api.getSignInActivityList(pageIndex: next)
            page = next
            items += result.items
            totalPages = max(result.totalPages, 1)
        } catch {
            totalPages = page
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
        List {
            if let info {
                form(info)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if info == nil {
                ListStateOverlay(isLoading: isLoading || errorMessage == nil, errorMessage: errorMessage) {
                    Task { await load() }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            if info != nil {
                VStack(spacing: 6) {
                    // 未满足提交条件时在按钮上方提示缺什么
                    if !canSubmit, let hint {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    CcylPrimaryActionButton(isLoading: isSubmitting, isDestructive: false) {
                        Task { await submit() }
                    } label: {
                        Text("提交签到 / 签退")
                    }
                    .disabled(!canSubmit || isUploading)
                }
            }
        }
        .navigationTitle("签到")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if info == nil { await load() }
        }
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
        .documentPicker(isPresented: $showFileImporter, contentTypes: [.data]) { url in
            if let data = try? Data(contentsOf: url) {
                attachmentName = url.lastPathComponent
                attachmentData = data
                Task { await uploadAttachment(data, name: url.lastPathComponent) }
            }
        }
    }

    @ViewBuilder
    private func form(_ info: QeSignInfo) -> some View {
        Section {
            Text(verbatim: info.actionName)
                .font(.headline)
                .padding(.vertical, 2)
            if !info.qdTypeName.isEmpty {
                CcylInfoRow("方式", icon: "checkmark.seal", value: info.qdTypeName)
            }
            if !info.qdTime.isEmpty {
                CcylInfoRow("签到", icon: "arrow.down.circle", value: QeTimeRange.display(info.qdTime))
            }
            if !info.qtTime.isEmpty {
                CcylInfoRow("签退", icon: "arrow.up.circle", value: QeTimeRange.display(info.qtTime))
            }
        } footer: {
            if !info.qdMemo.isEmpty {
                Text(verbatim: info.qdMemo)
            }
        }

        if needsCaptcha {
            Section("验证码") {
                TextField("输入现场公布的验证码", text: $captchaText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.title3.monospaced())
            }
        }
        if needsPhoto {
            Section {
                if let photoImage {
                    Image(uiImage: photoImage)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 180)
                        .frame(maxWidth: .infinity)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            if isUploading {
                                ProgressView()
                                    .padding(8)
                                    .background(.regularMaterial, in: .circle)
                                    .padding(8)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
                // 成对操作并排
                HStack(spacing: 12) {
                    Button {
                        showCamera = true
                    } label: {
                        buttonLabel("拍照", icon: "camera")
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        buttonLabel("相册", icon: "photo.on.rectangle")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isUploading)
            } header: {
                Text("拍照")
            } footer: {
                uploadStatus(unit: "张")
            }
        }
        if needsAttachment {
            Section {
                Button {
                    showFileImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "paperclip")
                            .frame(width: 24)
                        if let attachmentName {
                            Text(verbatim: attachmentName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("选择附件")
                        }
                        Spacer(minLength: 0)
                        if isUploading { ProgressView() }
                    }
                }
                .disabled(isUploading)
            } header: {
                Text("附件")
            } footer: {
                uploadStatus(unit: "个")
            }
        }
        if needsLocation {
            Section {
                if !info.signPlcae.isEmpty {
                    CcylInfoRow("当前位置", icon: "location.fill", value: info.signPlcae)
                }
                Button {
                    Task { await locate() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "location")
                            .frame(width: 24)
                        info.signPlcae.isEmpty ? Text("获取当前位置") : Text("重新定位")
                        Spacer(minLength: 0)
                        if isLocating { ProgressView() }
                    }
                }
                .disabled(isLocating)
            } header: {
                Text("位置")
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
    }

    /// nonisolated：PhotosPicker 的标签闭包没有标 @MainActor，也要能调用
    nonisolated private func buttonLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func uploadStatus(unit: LocalizedStringKey) -> some View {
        if isUploading {
            Text("上传中…")
        } else if uploadedCount > 0 {
            Text("已上传 \(uploadedCount) \(Text(unit))")
                .foregroundStyle(.green)
        }
    }

    private var canSubmit: Bool {
        if needsCaptcha { return !captchaText.isEmpty }
        if needsPhoto { return uploadedCount > 0 && (!needsLocation || info?.signPlcae.isEmpty == false) }
        if needsAttachment { return uploadedCount > 0 }
        if needsLocation { return info?.signPlcae.isEmpty == false }
        return !qrContent.isEmpty
    }

    private var hint: LocalizedStringKey? {
        if needsCaptcha { return "请输入验证码" }
        if needsPhoto && uploadedCount == 0 { return "请拍照并上传" }
        if needsAttachment && uploadedCount == 0 { return "请选择并上传附件" }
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
            resultMessage = String(localized: "上传端点缺失（ServiceUploadUrl）")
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
            resultMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "上传失败")
        }
    }

    private func uploadAttachment(_ data: Data, name: String) async {
        guard let info, !info.serviceUploadUrl.isEmpty else {
            resultMessage = String(localized: "上传端点缺失（ServiceUploadUrl）")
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
            resultMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "上传失败")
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
            resultMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "定位失败")
        }
    }

    private func submit() async {
        guard var info else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        if needsCaptcha { info.qdParam = captchaText }
        if needsScan { info.content = qrContent }
        do {
            let result = try await api.saveStuActivitySign(info: info)
            Haptics.outcome(result.isSuccess)
            resultMessage = result.errmsg.isEmpty ? (result.isSuccess ? String(localized: "提交成功") : String(localized: "提交失败")) : result.errmsg
        } catch {
            Haptics.failure()
            resultMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}

// MARK: - 定位/相机辅助

/// 一次性定位（CLLocationManager 包装；超时 10s，从真正开始定位时算）。综测、知到位置签到共用
@MainActor
final class QeLocationFetcher: NSObject, CLLocationManagerDelegate {

    static let shared = QeLocationFetcher()

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    /// 每次开始定位 +1：上一次请求留下的超时任务不误伤这一次
    private var attempt = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestOnce() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            // 上一次还没结束（理论上调用方已防重入）：先了结它，不留悬空的 continuation
            self.continuation?.resume(throwing: CancellationError())
            self.continuation = continuation
            switch self.manager.authorizationStatus {
            case .notDetermined:
                // 只请求授权，等授权回调再定位：未决定时调 requestLocation 会立刻以 kCLErrorDenied 失败，
                // 用户随后点了允许也晚了（2026-11-16 模拟器实测，首次位置签到必失败）
                self.manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                self.continuation = nil
                continuation.resume(throwing: SCUError.service(String(localized: "定位权限被拒绝，请到系统设置中开启")))
            default:
                self.startLocating()
            }
        }
    }

    private func startLocating() {
        attempt += 1
        let current = attempt
        manager.requestLocation()
        // 超时兜底
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            if self.attempt == current, let cont = self.continuation {
                self.continuation = nil
                cont.resume(throwing: SCUError.service(String(localized: "定位超时，请重试")))
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // 回调线程上先取出状态：CLLocationManager 不是 Sendable，不能带进主线程任务
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                if self.continuation != nil { self.startLocating() }
            case .denied, .restricted:
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(throwing: SCUError.service(String(localized: "定位权限被拒绝，请到系统设置中开启")))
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
        let code = (error as? CLError)?.code
        let description = error.localizedDescription
        Task { @MainActor in
            if let cont = self.continuation {
                self.continuation = nil
                let message = switch code {
                case .denied: String(localized: "定位权限被拒绝，请到系统设置中开启")
                // kCLErrorLocationUnknown：暂时没有定位结果（室内信号差、模拟器未设位置）
                case .locationUnknown: String(localized: "暂时获取不到位置，请稍后重试")
                default: String(localized: "定位失败: \(description)")
                }
                cont.resume(throwing: SCUError.service(message))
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
