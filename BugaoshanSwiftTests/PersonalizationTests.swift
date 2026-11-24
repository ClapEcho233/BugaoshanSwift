import Foundation
import SwiftUI
import XCTest
@testable import BugaoshanSwift

/// 个性化设置（2026-11-18）：默认值等于加设置之前的样子、持久化、启动页回落、主页分区归一化
final class PersonalizationTests: XCTestCase {

    private func freshDefaults(_ name: String) -> (UserDefaults, String) {
        let suite = "personalization-\(name)-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    // MARK: - 默认值

    /// 全新安装（什么都没存）时每一项都是原来的行为
    @MainActor
    func testDefaultsMatchPreviousBehavior() {
        let (defaults, suite) = freshDefaults("defaults")
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfig(defaults: defaults)

        XCTAssertEqual(config.appearanceMode, .system)
        XCTAssertEqual(config.appearanceMode.interfaceStyle, .unspecified)
        XCTAssertEqual(config.launchTab, "")
        XCTAssertEqual(config.effectiveLaunchTab, "home", "默认启动停在主页")
        XCTAssertEqual(config.homeSectionOrder, [.exams, .balance, .calendar])
        XCTAssertEqual(config.visibleHomeSections, [.exams, .balance, .calendar])
        XCTAssertTrue(config.hiddenHomeBalanceKinds.isEmpty)
        XCTAssertTrue(config.hiddenCampusIds.isEmpty)
        XCTAssertEqual(config.backgroundImageBlur, 0)
        XCTAssertEqual(config.backgroundImageAlignment, .center)
        XCTAssertEqual(config.backgroundImageAlignment.alignment, .center)
        XCTAssertFalse(config.backgroundImageOnHome)
        XCTAssertEqual(config.courseColorScheme, .standard)
        XCTAssertEqual(config.courseColorScheme.colors, CourseColorPalette.colors)
    }

    @MainActor
    func testSettingsPersistAcrossLaunches() {
        let (defaults, suite) = freshDefaults("persist")
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfig(defaults: defaults)
        config.appearanceMode = .dark
        config.launchTab = "course"
        config.homeSectionOrder = [.calendar, .exams, .balance]
        config.hiddenHomeSections = [.exams]
        config.hiddenHomeBalanceKinds = [.network, .ac]
        config.hiddenCampusIds = ["chingao", "zysc"]
        config.backgroundImageBlur = 8
        config.backgroundImageAlignment = .top
        config.backgroundImageOnHome = true
        config.courseColorScheme = .soft

        let reloaded = AppConfig(defaults: defaults)
        XCTAssertEqual(reloaded.appearanceMode, .dark)
        XCTAssertEqual(reloaded.launchTab, "course")
        XCTAssertEqual(reloaded.homeSectionOrder, [.calendar, .exams, .balance])
        XCTAssertEqual(reloaded.visibleHomeSections, [.calendar, .balance])
        XCTAssertEqual(reloaded.hiddenHomeBalanceKinds, [.network, .ac])
        XCTAssertEqual(reloaded.hiddenCampusIds, ["chingao", "zysc"])
        XCTAssertEqual(reloaded.backgroundImageBlur, 8)
        XCTAssertEqual(reloaded.backgroundImageAlignment, .top)
        XCTAssertTrue(reloaded.backgroundImageOnHome)
        XCTAssertEqual(reloaded.courseColorScheme, .soft)
        // 色板与解析器共用同一个存储键
        XCTAssertEqual(defaults.string(forKey: CourseColorScheme.storageKey), "soft")
    }

    @MainActor
    func testClearAllUserDataRestoresDefaults() {
        let (defaults, suite) = freshDefaults("clear")
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfig(defaults: defaults)
        config.appearanceMode = .light
        config.launchTab = DockRegistry.lastTabPreference
        config.lastRootTab = "campus"
        config.hiddenHomeSections = [.balance]
        config.hiddenCampusIds = ["grades"]
        config.backgroundImageOnHome = true
        config.courseColorScheme = .vivid

        config.clearAllUserData()
        XCTAssertEqual(config.appearanceMode, .system)
        XCTAssertEqual(config.launchTab, "")
        XCTAssertNil(config.lastRootTab)
        XCTAssertEqual(config.visibleHomeSections, HomeSection.allCases)
        XCTAssertTrue(config.hiddenCampusIds.isEmpty)
        XCTAssertFalse(config.backgroundImageOnHome)
        XCTAssertEqual(config.courseColorScheme, .standard)
    }

    /// 课程样式页的「恢复默认」管到这页新加的背景图选项与色板
    @MainActor
    func testResetCourseStyleCoversNewBackgroundOptions() {
        let (defaults, suite) = freshDefaults("reset-style")
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfig(defaults: defaults)
        config.backgroundImageBlur = 12
        config.backgroundImageAlignment = .bottom
        config.backgroundImageOnHome = true
        config.courseColorScheme = .soft
        config.resetCourseStyle()
        XCTAssertEqual(config.backgroundImageBlur, 0)
        XCTAssertEqual(config.backgroundImageAlignment, .center)
        XCTAssertFalse(config.backgroundImageOnHome)
        XCTAssertEqual(config.courseColorScheme, .standard)
    }

    /// 换背景图时路径不变，图层靠计数重读
    @MainActor
    func testReplacingBackgroundWithSamePathBumpsRevision() {
        let (defaults, suite) = freshDefaults("revision")
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfig(defaults: defaults)
        let before = config.backgroundImageRevision
        config.backgroundImagePath = BackgroundImageStore.storedPath
        config.backgroundImagePath = BackgroundImageStore.storedPath
        XCTAssertEqual(config.backgroundImageRevision, before + 2)
    }

    // MARK: - 启动页

    func testLaunchTabDefaultsToInitialTabRule() {
        XCTAssertEqual(DockRegistry.launchTab(in: ["home", "course", "profile"], preference: "", lastTab: nil), "home")
        XCTAssertEqual(DockRegistry.launchTab(in: ["grades", "campus", "course", "profile"], preference: "", lastTab: "course"),
                       "campus", "默认规则不看上次停留")
    }

    func testLaunchTabHonorsChosenRootTab() {
        let ids = ["home", "course", "campus", "profile"]
        XCTAssertEqual(DockRegistry.launchTab(in: ids, preference: "course", lastTab: nil), "course")
        XCTAssertEqual(DockRegistry.launchTab(in: ids, preference: "profile", lastTab: nil), "profile")
    }

    func testLaunchTabFallsBackWhenChoiceUnavailable() {
        // 选的页被移出了 Dock
        XCTAssertEqual(DockRegistry.launchTab(in: ["home", "course", "profile"], preference: "campus", lastTab: nil), "home")
        // 快捷入口不能当启动页
        XCTAssertEqual(DockRegistry.launchTab(in: ["home", "grades", "course", "profile"], preference: "grades", lastTab: nil), "home")
    }

    func testLaunchTabLastVisited() {
        let ids = ["home", "course", "campus", "profile"]
        let last = DockRegistry.lastTabPreference
        XCTAssertEqual(DockRegistry.launchTab(in: ids, preference: last, lastTab: "campus"), "campus")
        // 还没有记录、记录的页已不在 Dock、记录的是快捷入口：回落默认规则
        XCTAssertEqual(DockRegistry.launchTab(in: ids, preference: last, lastTab: nil), "home")
        XCTAssertEqual(DockRegistry.launchTab(in: ["course", "profile"], preference: last, lastTab: "campus"), "course")
        XCTAssertEqual(DockRegistry.launchTab(in: ids, preference: last, lastTab: "grades"), "home")
    }

    // MARK: - 主页分区

    func testHomeSectionOrderSanitized() {
        XCTAssertEqual(HomeSection.sanitizedOrder([]), [.exams, .balance, .calendar])
        XCTAssertEqual(HomeSection.sanitizedOrder(["calendar", "bogus", "calendar", "exams"]), [.calendar, .exams, .balance])
        XCTAssertEqual(HomeSection.sanitizedOrder(["balance", "calendar", "exams"]), [.balance, .calendar, .exams])
    }

    @MainActor
    func testStoredHomeOrderIsSanitizedOnLoad() {
        let (defaults, suite) = freshDefaults("home-order")
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["calendar", "weather"], forKey: "home_section_order")
        defaults.set(["exams", "weather"], forKey: "home_hidden_sections")
        let config = AppConfig(defaults: defaults)
        XCTAssertEqual(config.homeSectionOrder, [.calendar, .exams, .balance])
        XCTAssertEqual(config.visibleHomeSections, [.calendar, .balance])
    }

    // MARK: - App 图标

    func testAppIconOptions() {
        let names = AppIconOption.all.map(\.iconName)
        XCTAssertNil(AppIconOption.all[0].iconName, "第一项是默认图标")
        XCTAssertEqual(Set(AppIconOption.all.map(\.id)).count, AppIconOption.all.count)
        // 与构建设置 ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES 一致：都登记进了 Info.plist
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]
        XCTAssertEqual(Set(alternates.keys), Set(names.compactMap { $0 }))
        for option in AppIconOption.all {
            XCTAssertNotNil(UIImage(named: option.previewAsset), "缺预览图 \(option.previewAsset)")
        }
        XCTAssertEqual(AppIconOption.option(named: "AppIcon-Dark").iconName, "AppIcon-Dark")
        XCTAssertNil(AppIconOption.option(named: "AppIcon-Unknown").iconName)
    }
}
