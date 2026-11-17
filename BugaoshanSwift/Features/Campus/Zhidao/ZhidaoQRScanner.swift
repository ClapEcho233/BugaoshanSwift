import SwiftUI
import AVFoundation
import CoreImage
import PhotosUI
import Vision
import VisionKit

// MARK: - 知到二维码签到的扫码页
//
// 实时扫码用 VisionKit 的 DataScannerViewController（只认二维码，扫到第一个就停）；也可以从相册选
// 二维码截图（Vision 识别）。只把二维码原文交回签到页，解析与提交在签到页（`ZhidaoClient.resolveQRCode`
// → `submitSignIn(.qrCode)`）。动态码几秒一换，扫到即回调，不在这里等确认

/// 铺满宽度的 large sheet（半屏浮动 sheet 在 iOS 27 会从左往右漂，见 ui-patterns.md）
struct ZhidaoQRScannerSheet: View {
    /// 拿到二维码原文：调用方收起 sheet 并提交
    let onScan: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access: CameraAccess = .checking
    @State private var photoItem: PhotosPickerItem?
    @State private var photoMessage: String?
    @State private var isDecodingPhoto = false
    @State private var delivered = false

    enum CameraAccess {
        case checking
        case ready
        case denied
        /// 设备不支持实时扫码（模拟器、旧机型）
        case unsupported
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("扫描签到二维码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("从相册选择", systemImage: "photo")
                        }
                        .disabled(isDecodingPhoto)
                    }
                }
                .alert(
                    Text("没有识别到二维码"),
                    isPresented: Binding(get: { photoMessage != nil }, set: { if !$0 { photoMessage = nil } })
                ) {
                    Button("好", role: .cancel) {}
                } message: {
                    if let photoMessage { Text(verbatim: photoMessage) }
                }
        }
        .task { access = await Self.cameraAccess() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await decode(item) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch access {
        case .checking:
            ProgressView().stateOverlayBackground()
        case .ready:
            ZhidaoDataScanner { deliver($0) }
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    Text("对准老师投屏上的签到二维码")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 32)
                }
                .overlay { decodingOverlay }
        case .denied:
            ContentUnavailableView {
                Label("没有相机权限", systemImage: "camera")
            } description: {
                Text("在系统设置里允许不高山下使用相机后再扫码，也可以从相册选二维码截图。")
            } actions: {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                debugMockButton
            }
            .stateOverlayBackground()
            .overlay { decodingOverlay }
        case .unsupported:
            ContentUnavailableView {
                Label("无法实时扫码", systemImage: "qrcode.viewfinder")
            } description: {
                Text("这台设备不支持相机实时扫码，可以从相册选二维码截图。")
            } actions: {
                debugMockButton
            }
            .stateOverlayBackground()
            .overlay { decodingOverlay }
        }
    }

    @ViewBuilder
    private var decodingOverlay: some View {
        if isDecodingPhoto {
            ProgressView("正在识别…").stateOverlayBackground()
        }
    }

    /// 调试场景（-ZhidaoMock）下模拟器没有相机：给一个直接交回模拟签到码的入口
    @ViewBuilder
    private var debugMockButton: some View {
        #if DEBUG
        if ZhidaoMock.scenario != nil {
            // 只在 Debug 调试场景出现，不进字符串目录
            Button { deliver(ZhidaoMock.qrContent) } label: { Text(verbatim: "模拟扫码（调试）") }
                .buttonStyle(.bordered)
        }
        #endif
    }

    private func deliver(_ content: String) {
        guard !delivered else { return }
        delivered = true
        onScan(content)
    }

    private func decode(_ item: PhotosPickerItem) async {
        isDecodingPhoto = true
        defer {
            isDecodingPhoto = false
            photoItem = nil
        }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data)?.cgImage else {
            photoMessage = String(localized: "没能读取这张图片")
            return
        }
        if let content = await ZhidaoQRDecoder.decode(image) {
            deliver(content)
        } else {
            photoMessage = String(localized: "这张图片里没有找到二维码，换一张清晰的截图试试")
        }
    }

    private static func cameraAccess() async -> CameraAccess {
        guard DataScannerViewController.isSupported else { return .unsupported }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .ready
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
        default:
            return .denied
        }
    }
}

/// 从图片识别二维码（相册截图）
enum ZhidaoQRDecoder {
    static func decode(_ image: CGImage) async -> String? {
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr]
        // 模拟器上 Vision 建不起条码检测器（operationFailed「Failed to create barcode detector」，2026-11-16 实测），
        // 真机正常；Vision 失败或没识别到时退回 CoreImage 的二维码检测
        let observations = (try? await request.perform(on: image)) ?? []
        if let payload = observations.lazy.compactMap(\.payloadString).first(where: { !$0.isEmpty }) {
            return payload
        }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return detector?.features(in: CIImage(cgImage: image))
            .lazy
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            .first { !$0.isEmpty }
    }
}

/// VisionKit 实时扫码：只认二维码，扫到第一个非空结果就停止并回调
private struct ZhidaoDataScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        // 加进视图层级后才开始扫（make 时还没有窗口，startScanning 会失败）
        guard !scanner.isScanning, !context.coordinator.delivered else { return }
        Task { @MainActor in try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private(set) var delivered = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in addedItems {
                guard case .barcode(let barcode) = item,
                      let payload = barcode.payloadStringValue, !payload.isEmpty else { continue }
                delivered = true
                dataScanner.stopScanning()
                onScan(payload)
                return
            }
        }
    }
}
