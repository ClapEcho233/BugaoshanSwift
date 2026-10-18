import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 选择单个文件（代替 SwiftUI `.fileImporter`）
//
// 2026-10-18 用户反馈：真机上校园跑导入路线时，文件选择器里 .gpx/.kml 正常高亮、点了却选不中；
// 同一份 `.fileImporter` 代码在 iOS 27.0 模拟器「我的 iPhone」里能选。开发者论坛有同款报告
// （`.fileImporter` 只在真 iPhone 上点文件无反应、选择器不关、回调不触发，换成 UIKit
// UIDocumentPickerViewController 即正常）。这里直接用 UIKit 选择器，并以副本方式（asCopy）
// 取文件：由选择器负责从 iCloud 云盘等来源下载并拷进本 App 的临时目录，不依赖安全作用域访问

extension View {
    /// 弹出系统文件选择器选一个文件。`onPick` 在主线程同步调用，拿到的是选择器拷进临时目录的
    /// 副本，回调返回后即删除，需要的内容要在回调里读完。取消不回调
    func documentPicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        onPick: @escaping (URL) -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            DocumentPicker(contentTypes: contentTypes, isPresented: isPresented, onPick: onPick)
                .ignoresSafeArea()
        }
    }
}

private struct DocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    @Binding var isPresented: Bool
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: DocumentPicker
        init(_ parent: DocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            // 选择器选中后会自行 dismiss 所在的 sheet，SwiftUI 不一定同步绑定，这里显式复位，
            // 否则下次置 true 不会再弹出
            parent.isPresented = false
            guard let url = urls.first else { return }
            parent.onPick(url)
            try? FileManager.default.removeItem(at: url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.isPresented = false
        }
    }
}
