import UIKit
import CoreGraphics

/// 课表背景图存储（对应 Flutter 版 documents/backgrounds/schedule_bg）：
/// 统一转写为 JPEG 并限制最大边长，控制磁盘占用。
/// 持久化的是相对 Documents 的路径（沙盒绝对路径随 App 更新变化，不可存）。
enum BackgroundImageStore {

    /// 存储路径（相对 Documents）
    static let storedPath = "backgrounds/schedule_bg.jpg"

    /// 存储路径 → 沙盒绝对路径（兼容旧版存的绝对路径）
    static func resolvePath(_ stored: String) -> String {
        if stored.hasPrefix("/") { return stored }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(stored).path
    }

    /// 背景图目录（Documents/backgrounds）
    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("backgrounds", isDirectory: true)
    }

    /// 保存背景图：解码原图 → 等比缩放（最大边 2400）→ JPEG 重编码落盘。
    /// 返回相对 Documents 的存储路径；自动删除旧背景文件。失败返回 nil。
    @discardableResult
    static func saveImage(_ data: Data, replacing oldPath: String?) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        let resized = resizeIfNeeded(image, maxDimension: 2400)
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("schedule_bg.jpg")
            try jpeg.write(to: url, options: .atomic)
            if let oldPath, resolvePath(oldPath) != url.path {
                deleteImage(atPath: oldPath)
            }
            return storedPath
        } catch {
            return nil
        }
    }

    /// 删除背景图文件（不存在时静默）
    static func deleteImage(atPath path: String) {
        guard !path.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: resolvePath(path))
    }

    /// 读取背景图（路径无效/文件缺失返回 nil）
    static func loadUIImage(atPath path: String?) -> UIImage? {
        guard let path, !path.isEmpty else { return nil }
        guard let image = UIImage(contentsOfFile: resolvePath(path)) else { return nil }
        return image
    }

    /// 等比缩放到最大边长（不超过则原样返回）
    private static func resizeIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        let newSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1   // 以像素为准，避免双倍采样
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

/// 背景图主色提取（移植 set_theme_color_provider.dart 的 _computeDominantColor）：
/// 0xF8F8F8 量化 RGB 直方图，取计数最高的桶；透明像素（a ≤ 128）跳过；
/// 采样步长保证总样本 ≤ 5000。
enum BackgroundColorExtractor {

    /// 从 CGImage 提取主色（ARGB，恒定不透明 alpha；无有效像素返回 nil）
    static func dominantColorARGB(in image: CGImage) -> Int? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let context else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 与 Dart 版一致：总像素 > 5000 时按步长抽样
        let sampleStep = max(1, Int((Double(width * height) / 5000).rounded(.up)))

        var counts: [Int: Int] = [:]
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let offset = (y * width + x) * 4
                let a = pixels[offset + 3]
                if a > 128 {
                    let r = pixels[offset]
                    let g = pixels[offset + 1]
                    let b = pixels[offset + 2]
                    let quantized = (Int(r) & 0xF8) << 16 | (Int(g) & 0xF8) << 8 | (Int(b) & 0xF8)
                    counts[quantized, default: 0] += 1
                }
                x += sampleStep
            }
            y += sampleStep
        }
        guard let dominant = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return 0xFF000000 | dominant
    }

    /// 从文件提取主色（加载失败返回 nil）
    static func dominantColorARGB(atPath path: String) -> Int? {
        guard let image = BackgroundImageStore.loadUIImage(atPath: path),
              let cgImage = image.cgImage else { return nil }
        return dominantColorARGB(in: cgImage)
    }
}
