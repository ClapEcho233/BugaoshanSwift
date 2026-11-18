// 生成「不高山下」App 图标：取原版「不高山上」App 图标，整体旋转 180°（倒山，品牌方向）
// - Light/Dark：倒置原图平铺白底（iOS 图标禁 alpha，忠实保留原版观感）
// - Tinted：灰阶版本（系统按亮度着色，Apple 推荐提供灰阶图）
// 图标源文件：scripts/original-app-icon.png（1024×1024，取自 Flutter 版 Runner 资产；
//   缺失时回退到 Flutter 原仓库绝对路径，并建议重新复制一份入库）
// 画布保持满幅方形、无 alpha 通道 —— iOS 系统会自动应用圆角遮罩，预切圆角违反 Apple 规范
// 运行：swift scripts/generate_app_icon.swift
import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import Foundation
import UniformTypeIdentifiers

let S: CGFloat = 1024

func makeContext(_ size: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        // App 图标不允许 alpha 通道
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    return ctx
}

// MARK: - 读取原版图标

let scriptDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let root = scriptDir.deletingLastPathComponent()

let candidates = [
    scriptDir.appendingPathComponent("original-app-icon.png"),
    URL(fileURLWithPath: "/Users/clapecho233/Files/Work/Bugaoshan/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png"),
]
guard let srcURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
    fatalError("找不到原版图标，尝试过: \(candidates.map(\.path))")
}
guard let src = CGImageSourceCreateWithURL(srcURL as CFURL, nil),
      let original = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fatalError("无法读取原版图标: \(srcURL.path)")
}
print("图标源: \(srcURL.path)")

// MARK: - 倒置 + 平铺

/// 整体旋转 180° 并平铺到白底（去除 alpha 通道）。
/// 180° 旋转是精确像素映射，无重采样损失；非 1024 源会按画布等比缩放绘制。
func flippedOnWhite(_ image: CGImage) -> CGImage {
    let ctx = makeContext(Int(S))
    // 白底（原版图标本身为白底，平铺仅为去除 alpha）
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
    // 整体旋转 180°（「不高山下」品牌方向：倒山）
    ctx.saveGState()
    ctx.translateBy(x: S / 2, y: S / 2)
    ctx.rotate(by: .pi)
    ctx.translateBy(x: -S / 2, y: -S / 2)
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: S, height: S))
    ctx.restoreGState()
    return ctx.makeImage()!
}

/// 去饱和为灰阶（供 Tinted 变体，系统按亮度统一着色）。
func desaturate(_ image: CGImage) -> CGImage {
    let ci = CIImage(cgImage: image)
    let gray = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
    guard let out = CIContext().createCGImage(gray, from: ci.extent) else {
        fatalError("灰阶转换失败")
    }
    return out
}

// MARK: - 导出

func savePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("无法创建 \(path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("写入失败 \(path)") }
    print("✓ \(path)")
}

func resize(_ image: CGImage, to px: Int) -> CGImage {
    let ctx = makeContext(px)
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

let appSet = root.appendingPathComponent("BugaoshanSwift/Assets.xcassets/AppIcon.appiconset")
let widgetSet = root.appendingPathComponent("CourseWidget/Assets.xcassets/AppIcon.appiconset")

let light = flippedOnWhite(original)
let dark = light          // 深色模式沿用原版白底画面，忠实还原原版图标
let tinted = desaturate(light)

for set in [appSet, widgetSet] {
    savePNG(light, to: set.appendingPathComponent("AppIcon.png").path)
    savePNG(dark, to: set.appendingPathComponent("AppIconDark.png").path)
    savePNG(tinted, to: set.appendingPathComponent("AppIconTinted.png").path)
}

// widget 图标集含 mac 尺寸，由 1024 光学缩小
let macSizes: [(String, Int)] = [
    ("AppIconMac16.png", 16), ("AppIconMac32.png", 32), ("AppIconMac64.png", 64),
    ("AppIconMac128.png", 128), ("AppIconMac256.png", 256), ("AppIconMac512.png", 512),
    ("AppIconMac1024.png", 1024),
]
for m in macSizes {
    savePNG(resize(light, to: m.1), to: widgetSet.appendingPathComponent(m.0).path)
}

// MARK: - 备用图标（「我的 → App 图标」，2026-11-18）
// 换色版把原图的红色系整体转到目标色相（HSV 色相旋转，明度、饱和度不变，灰与白不受影响）；
// 墨灰版即灰阶图；深色版把白底换成深色、灰黑部分反转明度（否则黑线与深灰三角会融进深色底）。
// 每套备用图标都带浅色/深色/着色三种外观，深色外观沿用浅色画面（同默认图标）。
// 另生成 180px 预览图（AppIconPreview-*.imageset）：App 内拿不到图标资产本身，设置页显示的是这份预览。
// 名称要与 AppIconOption.all（App/Personalization.swift）及构建设置
// ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES 一致

/// 逐像素变换（RGBA8，分量 0...1）
func mapPixels(_ image: CGImage, _ transform: (Double, Double, Double) -> (Double, Double, Double)) -> CGImage {
    let size = Int(S)
    let ctx = makeContext(size)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: S, height: S))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    let bytesPerRow = ctx.bytesPerRow
    for y in 0..<size {
        for x in 0..<size {
            let p = data + y * bytesPerRow + x * 4
            let (r, g, b) = transform(Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255)
            p[0] = UInt8(max(0, min(255, (r * 255).rounded())))
            p[1] = UInt8(max(0, min(255, (g * 255).rounded())))
            p[2] = UInt8(max(0, min(255, (b * 255).rounded())))
        }
    }
    return ctx.makeImage()!
}

func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, v: Double) {
    let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
    var h = 0.0
    if delta > 0 {
        if maxC == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if maxC == g { h = (b - r) / delta + 2 }
        else { h = (r - g) / delta + 4 }
        h *= 60
        if h < 0 { h += 360 }
    }
    return (h, maxC == 0 ? 0 : delta / maxC, maxC)
}

func hsvToRGB(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
    let c = v * s
    let hp = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
    let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
    let (r, g, b): (Double, Double, Double) = switch Int(hp) {
    case 0: (c, x, 0)
    case 1: (x, c, 0)
    case 2: (0, c, x)
    case 3: (0, x, c)
    case 4: (x, 0, c)
    default: (c, 0, x)
    }
    let m = v - c
    return (r + m, g + m, b + m)
}

/// 原图主色（深红）约在色相 358°：整体旋转到目标色相
func hueShifted(_ image: CGImage, toHue target: Double) -> CGImage {
    let delta = target - 358
    return mapPixels(image) { r, g, b in
        let hsv = rgbToHSV(r, g, b)
        guard hsv.s > 0.02 else { return (r, g, b) }
        return hsvToRGB(hsv.h + delta, hsv.s, hsv.v)
    }
}

/// 深色底：中性色（白底、黑线、灰三角）按明度反转到深色底上，彩色部分保持原样，按饱和度在两者间过渡
func darkened(_ image: CGImage) -> CGImage {
    let background = 0.11
    return mapPixels(image) { r, g, b in
        let s = rgbToHSV(r, g, b).s
        func invert(_ c: Double) -> Double { background + (1 - background) * (1 - c) }
        let k = min(1, s * 1.4)
        return (k * r + (1 - k) * invert(r), k * g + (1 - k) * invert(g), k * b + (1 - k) * invert(b))
    }
}

let alternates: [(name: String, image: CGImage)] = [
    ("AppIcon-Blue", hueShifted(light, toHue: 207)),     // 川大蓝 #2196F3
    ("AppIcon-Green", hueShifted(light, toHue: 170)),    // 松绿 #3FA796
    ("AppIcon-Purple", hueShifted(light, toHue: 248)),   // 绛紫 #8B7CF6
    ("AppIcon-Gray", tinted),                            // 墨灰
    ("AppIcon-Dark", darkened(light)),                   // 深色
]

let assets = root.appendingPathComponent("BugaoshanSwift/Assets.xcassets")

func writeJSON(_ json: String, to url: URL) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! json.write(to: url, atomically: true, encoding: .utf8)
}

func appIconContents(_ name: String) -> String {
    """
    {
      "images" : [
        {
          "filename" : "\(name).png",
          "idiom" : "universal",
          "platform" : "ios",
          "size" : "1024x1024"
        },
        {
          "appearances" : [
            {
              "appearance" : "luminosity",
              "value" : "dark"
            }
          ],
          "filename" : "\(name)Dark.png",
          "idiom" : "universal",
          "platform" : "ios",
          "size" : "1024x1024"
        },
        {
          "appearances" : [
            {
              "appearance" : "luminosity",
              "value" : "tinted"
            }
          ],
          "filename" : "\(name)Tinted.png",
          "idiom" : "universal",
          "platform" : "ios",
          "size" : "1024x1024"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
}

func previewContents(_ name: String) -> String {
    """
    {
      "images" : [
        {
          "filename" : "\(name).png",
          "idiom" : "universal"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
}

/// 预览图（默认图标也要一份）
let previews: [(name: String, image: CGImage)] = [("AppIconPreview-Default", light)]
    + alternates.map { ("AppIconPreview-" + $0.name.dropFirst("AppIcon-".count), $0.image) }

for alt in alternates {
    let set = assets.appendingPathComponent("\(alt.name).appiconset")
    writeJSON(appIconContents(alt.name), to: set.appendingPathComponent("Contents.json"))
    savePNG(alt.image, to: set.appendingPathComponent("\(alt.name).png").path)
    savePNG(alt.image, to: set.appendingPathComponent("\(alt.name)Dark.png").path)
    savePNG(desaturate(alt.image), to: set.appendingPathComponent("\(alt.name)Tinted.png").path)
}
for preview in previews {
    let set = assets.appendingPathComponent("\(preview.name).imageset")
    writeJSON(previewContents(preview.name), to: set.appendingPathComponent("Contents.json"))
    savePNG(resize(preview.image, to: 180), to: set.appendingPathComponent("\(preview.name).png").path)
}

print("完成")
