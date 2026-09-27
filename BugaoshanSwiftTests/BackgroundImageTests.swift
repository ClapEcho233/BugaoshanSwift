import Testing
import XCTest
import UIKit
@testable import BugaoshanSwift

/// 背景图主色提取 + 存储测试（移植 set_theme_color_provider.dart 契约）
final class BackgroundImageTests: XCTestCase {

    // MARK: - 主色提取

    /// 纯色图 → 提取色应落在该色的量化桶（0xF8 掩码）内
    func testDominantColorOfSolidImage() {
        let color = UIColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        let image = solidImage(color: color, size: CGSize(width: 120, height: 90))
        let argb = BackgroundColorExtractor.dominantColorARGB(in: image.cgImage!)
        XCTAssertNotNil(argb)
        // 量化：各通道 & 0xF8
        let expected = 0xFF000000
            | (Int(0.2 * 255) & 0xF8) << 16
            | (Int(0.6 * 255) & 0xF8) << 8
            | (Int(0.9 * 255) & 0xF8)
        XCTAssertEqual(argb, expected)
    }

    /// 主色占比过半时应取主色而非次要色
    func testDominantColorPicksMajorityBucket() {
        let major = UIColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
        let minor = UIColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)
        // 3/4 红 + 1/4 蓝
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100))
        let image = renderer.image { ctx in
            minor.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            major.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 75))
        }
        let argb = BackgroundColorExtractor.dominantColorARGB(in: image.cgImage!)!
        let r = (argb >> 16) & 0xFF
        XCTAssertGreaterThan(r, 0xB0, "应提取占多数的红色系桶")
    }

    /// 全透明图 → 无有效样本，返回 nil
    func testFullyTransparentImageReturnsNil() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50))
        let image = renderer.image { ctx in
            UIColor.clear.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }
        // PNG 保留 alpha；cgImage 提取后 a ≤ 128 全部跳过
        guard let data = image.pngData(), let decoded = UIImage(data: data) else {
            return XCTFail("PNG 编解码失败")
        }
        let argb = BackgroundColorExtractor.dominantColorARGB(in: decoded.cgImage!)
        XCTAssertNil(argb)
    }

    /// 大图采样：6000+ 像素也应在步长抽样下正确提取（不越界、结果稳定）
    func testLargeImageSampling() {
        let color = UIColor(red: 0.3, green: 0.7, blue: 0.4, alpha: 1)
        let image = solidImage(color: color, size: CGSize(width: 200, height: 200))
        let first = BackgroundColorExtractor.dominantColorARGB(in: image.cgImage!)
        let second = BackgroundColorExtractor.dominantColorARGB(in: image.cgImage!)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second, "同图两次提取应幂等")
    }

    // MARK: - 存储

    /// 保存 → 读取 → 删除往返；固定文件名覆盖写入，旧文件在同路径复用
    func testSaveLoadDeleteRoundtrip() throws {
        let image = solidImage(color: .systemBlue, size: CGSize(width: 80, height: 80))
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))

        let stored1 = BackgroundImageStore.saveImage(data, replacing: nil)
        XCTAssertEqual(stored1, "backgrounds/schedule_bg.jpg", "应存储相对 Documents 的路径")
        let absolute1 = BackgroundImageStore.resolvePath(stored1!)
        XCTAssertTrue(FileManager.default.fileExists(atPath: absolute1))
        XCTAssertNotNil(BackgroundImageStore.loadUIImage(atPath: stored1))

        // 第二次保存（带旧路径）：固定文件名覆盖写入，存储路径不变、文件仍可读
        let stored2 = BackgroundImageStore.saveImage(data, replacing: stored1)
        XCTAssertEqual(stored2, stored1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: BackgroundImageStore.resolvePath(stored2!)))
        XCTAssertNotNil(BackgroundImageStore.loadUIImage(atPath: stored2))

        BackgroundImageStore.deleteImage(atPath: stored2!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: BackgroundImageStore.resolvePath(stored2!)))
        // 删除不存在的路径应静默
        BackgroundImageStore.deleteImage(atPath: stored2!)
    }

    /// 非图片数据 → 保存失败返回 nil
    func testSaveGarbageDataFails() {
        let path = BackgroundImageStore.saveImage(Data([0x00, 0x01, 0x02]), replacing: nil)
        XCTAssertNil(path)
    }

    // MARK: - 工具

    private func solidImage(color: UIColor, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
}

/// AppConfig 新增课表样式/动画/背景图字段的持久化 roundtrip
final class AppConfigPersonalizationTests: XCTestCase {

    private func freshDefaults() throws -> UserDefaults {
        let suite = "appconfig-personalization-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @MainActor
    func testCourseStyleFieldsRoundtrip() throws {
        let defaults = try freshDefaults()

        let config = AppConfig(defaults: defaults)
        XCTAssertEqual(config.courseColorOpacity, 0.85)
        XCTAssertEqual(config.courseCardFontSize, 12)
        XCTAssertEqual(config.courseRowHeight, 0, "默认自动（一屏适应）")
        XCTAssertTrue(config.showCourseGrid)
        XCTAssertTrue(config.showTeacherName)
        XCTAssertTrue(config.showLocation)
        XCTAssertTrue(config.showCourseWeeks)
        XCTAssertFalse(config.showNonCurrentWeekCourses, "默认不显示非本周课程")
        XCTAssertNil(config.backgroundImagePath)
        XCTAssertEqual(config.backgroundImageOpacity, 0.3)
        XCTAssertFalse(config.themeColorFromBackground)
        XCTAssertEqual(config.backgroundDominantColorARGB, 0)
        XCTAssertEqual(config.pageTransitionDurationMs, 250)

        // 写入变更
        config.courseColorOpacity = 0.42
        config.courseCardFontSize = 17
        config.courseRowHeight = 100
        config.showCourseGrid = false
        config.showTeacherName = false
        config.showLocation = false
        config.showCourseWeeks = false
        config.showNonCurrentWeekCourses = true
        config.backgroundImagePath = "/tmp/bg.jpg"
        config.backgroundImageOpacity = 0.66
        config.themeColorFromBackground = true
        config.backgroundDominantColorARGB = 0xFF123456
        config.pageTransitionDurationMs = 500

        // 重建 → 应全部恢复（含行高迁移语义：显式值原样保留）
        let reloaded = AppConfig(defaults: defaults)
        XCTAssertEqual(reloaded.courseColorOpacity, 0.42)
        XCTAssertEqual(reloaded.courseCardFontSize, 17)
        XCTAssertEqual(reloaded.courseRowHeight, 100)
        XCTAssertFalse(reloaded.showCourseGrid)
        XCTAssertFalse(reloaded.showTeacherName)
        XCTAssertFalse(reloaded.showLocation)
        XCTAssertFalse(reloaded.showCourseWeeks)
        XCTAssertTrue(reloaded.showNonCurrentWeekCourses, "写入 true 应持久化")
        XCTAssertEqual(reloaded.backgroundImagePath, "/tmp/bg.jpg")
        XCTAssertEqual(reloaded.backgroundImageOpacity, 0.66)
        XCTAssertTrue(reloaded.themeColorFromBackground)
        XCTAssertEqual(reloaded.backgroundDominantColorARGB, 0xFF123456)
        XCTAssertEqual(reloaded.pageTransitionDurationMs, 500)

        // themeColor 优先级：背景图模式 > 显式主题色
        config.themeColorARGB = 0xFF2196F3
        XCTAssertEqual(config.themeColor.map(\.argbValue), 0xFF123456)
        config.themeColorFromBackground = false
        XCTAssertEqual(config.themeColor.map(\.argbValue), 0xFF2196F3)
    }

    /// 行高迁移：旧版默认 72 视为未设置 → 自动（0）；非 72 显式值保留
    @MainActor
    func testCourseRowHeightMigration() throws {
        let defaults = try freshDefaults()

        // 旧默认 72 → 迁移为自动 0
        defaults.set(72.0, forKey: "course_row_height")
        XCTAssertEqual(AppConfig(defaults: defaults).courseRowHeight, 0)

        // 显式 96 → 保留
        defaults.set(96.0, forKey: "course_row_height")
        XCTAssertEqual(AppConfig(defaults: defaults).courseRowHeight, 96)

        // 无存值 → 默认自动 0
        defaults.removeObject(forKey: "course_row_height")
        XCTAssertEqual(AppConfig(defaults: defaults).courseRowHeight, 0)
    }

    @MainActor
    func testResetCourseStyleAndClearAll() throws {
        let defaults = try freshDefaults()
        let config = AppConfig(defaults: defaults)

        config.courseColorOpacity = 1.0
        config.courseCardFontSize = 20
        config.courseRowHeight = 100
        config.showWeekend = true
        config.showNonCurrentWeekCourses = true
        config.backgroundImageOpacity = 0.8

        config.resetCourseStyle()
        XCTAssertEqual(config.courseColorOpacity, 0.85)
        XCTAssertEqual(config.courseCardFontSize, 12)
        XCTAssertEqual(config.courseRowHeight, 0, "重置后回到自动（一屏适应）")
        XCTAssertFalse(config.showWeekend)
        XCTAssertFalse(config.showNonCurrentWeekCourses, "重置后回落默认（不显示）")
        XCTAssertEqual(config.backgroundImageOpacity, 0.3)

        // 清除所有数据：全部回落默认（EULA 除外）
        config.firstLaunchWizardCompleted = true
        config.themeColorFromBackground = true
        config.developerModeEnabled = true
        config.clearAllUserData()
        XCTAssertFalse(config.firstLaunchWizardCompleted)
        XCTAssertFalse(config.themeColorFromBackground)
        XCTAssertFalse(config.developerModeEnabled)
        XCTAssertNil(config.backgroundImagePath)
        XCTAssertEqual(config.backgroundDominantColorARGB, 0)
        XCTAssertEqual(config.pageTransitionDurationMs, 250)
    }
}
