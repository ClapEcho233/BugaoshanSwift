import Foundation
import XCTest
@testable import BugaoshanSwift

/// Dock 自定义：持久化归一化、启动 tab、插入位置、注册表约束
final class DockTests: XCTestCase {

    func testSanitizedDropsUnknownAndDuplicateIds() {
        // train_program 等是已删除功能的旧 id
        XCTAssertEqual(
            DockRegistry.sanitized(["home", "train_program", "course", "home", "grades", "profile"]),
            ["home", "course", "grades", "profile"]
        )
    }

    func testSanitizedRestoresFixedItems() {
        XCTAssertEqual(DockRegistry.sanitized(["home", "grades"]), ["course", "home", "grades", "profile"])
        XCTAssertEqual(DockRegistry.sanitized([]), ["course", "profile"])
    }

    func testSanitizedCapsCountKeepingFixedItems() {
        let ids = ["home", "course", "campus", "grades", "ccyl", "qe", "profile"]
        let result = DockRegistry.sanitized(ids)
        XCTAssertEqual(result, ["home", "course", "campus", "grades", "profile"])
        XCTAssertEqual(result.count, DockRegistry.maxCount)
    }

    @MainActor
    func testSanitizedKeepsValidConfigurationUnchanged() {
        let ids = ["course", "balance_query", "home", "profile", "campus"]
        XCTAssertEqual(DockRegistry.sanitized(ids), ids)
        XCTAssertEqual(DockRegistry.sanitized(AppConfig.defaultVisibleDockIds), AppConfig.defaultVisibleDockIds)
    }

    func testInitialTabPrefersHomeThenFirstRootTab() {
        XCTAssertEqual(DockRegistry.initialTab(in: ["course", "home", "profile"]), "home")
        // 快捷入口不能作为启动 tab
        XCTAssertEqual(DockRegistry.initialTab(in: ["grades", "campus", "course", "profile"]), "campus")
        XCTAssertEqual(DockRegistry.initialTab(in: []), "course")
    }

    func testInsertionIndexKeepsProfileLast() {
        XCTAssertEqual(DockRegistry.insertionIndex(in: ["home", "course", "profile"]), 2)
        XCTAssertEqual(DockRegistry.insertionIndex(in: ["profile", "course"]), 2)
    }

    @MainActor
    func testRegistryConstraints() {
        let ids = DockRegistry.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "dock id 不能重复")
        for id in DockRegistry.rootTabIds.union(DockRegistry.fixedIds) {
            XCTAssertNotNil(DockRegistry.item(id: id), id)
        }
        XCTAssertTrue(DockRegistry.fixedIds.isSubset(of: DockRegistry.rootTabIds))
        XCTAssertLessThanOrEqual(AppConfig.defaultVisibleDockIds.count, DockRegistry.maxCount)
        // 校园页分组里的每一项都能加进 dock
        for id in DockRegistry.campusSections.flatMap(\.ids) {
            XCTAssertNotNil(DockRegistry.item(id: id), id)
        }
    }

    @MainActor
    func testLoadingSanitizesAndPersistsStoredDock() {
        let suite = "dock-sanitize-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "dock_home_migrated")
        defaults.set(["course", "train_program", "grades"], forKey: "visible_dock_ids")
        XCTAssertEqual(AppConfig(defaults: defaults).visibleDockIds, ["course", "grades", "profile"])
        XCTAssertEqual(defaults.stringArray(forKey: "visible_dock_ids"), ["course", "grades", "profile"])
    }

    // MARK: - 长按 App 图标的快捷操作

    func testQuickActionsPointAtExistingDockItems() {
        XCTAssertFalse(QuickActions.dockIds.isEmpty)
        XCTAssertLessThanOrEqual(QuickActions.dockIds.count, 4, "系统最多显示 4 个快捷操作")
        for id in QuickActions.dockIds {
            XCTAssertNotNil(DockRegistry.item(id: id), "\(id) 不在 Dock 注册表里")
        }
    }

    func testQuickActionTypeRoundTrip() {
        let prefix = (Bundle.main.bundleIdentifier ?? "bugaoshan") + ".open."
        XCTAssertEqual(QuickActions.dockId(forType: prefix + "grades"), "grades")
        // 没登记的页面、别的 App 的类型都不认
        XCTAssertNil(QuickActions.dockId(forType: prefix + "zysc"))
        XCTAssertNil(QuickActions.dockId(forType: "com.example.open.grades"))
    }
}
