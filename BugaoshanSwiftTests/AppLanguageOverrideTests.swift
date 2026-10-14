import Foundation
import XCTest
@testable import BugaoshanSwift

/// 语言覆盖读写：「跟随系统」只看 App 偏好域、带地区标识归一到 Picker tag、旧键一次性迁移。
///
/// 回归背景：旧实现用 `stringArray(forKey: "AppleLanguages")` 判断覆盖，未覆盖时读到全局域的
/// 系统语言（如 zh-Hans-US），进入语言页即被当成用户选择写回 App 域并弹「需要重启」。
final class AppLanguageOverrideTests: XCTestCase {

    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "language-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testFollowSystemIgnoresGlobalDomain() {
        // 全局域（模拟器系统语言列表）不算 App 覆盖
        XCTAssertNil(AppLanguageOverride.stored(in: defaults, domain: suite))
        XCTAssertEqual(AppLanguageOverride.current(in: defaults, domain: suite), "")
    }

    func testPickerTagNormalizesRegionalIdentifiers() {
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "zh-Hans-US"), "zh-Hans")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "zh-Hans-CN"), "zh-Hans")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "zh-Hans"), "zh-Hans")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "zh"), "zh-Hans")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "en-US"), "en")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "en-GB"), "en")
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "en"), "en")
        // 不支持的语言不得被硬凑成某个 tag
        XCTAssertEqual(AppLanguageOverride.pickerTag(for: "ja-JP"), "ja-JP")
    }

    func testSystemPerAppSettingEchoesNormalizedTag() {
        // 系统「设置 → App → 语言」写入的是带地区的标识
        defaults.set(["en-US"], forKey: "AppleLanguages")
        XCTAssertEqual(AppLanguageOverride.current(in: defaults, domain: suite), "en")
    }

    func testSetAndClearOverride() {
        AppLanguageOverride.set("en", in: defaults)
        XCTAssertEqual(AppLanguageOverride.stored(in: defaults, domain: suite), "en")
        XCTAssertEqual(AppLanguageOverride.current(in: defaults, domain: suite), "en")

        AppLanguageOverride.set("", in: defaults)
        XCTAssertNil(AppLanguageOverride.stored(in: defaults, domain: suite))
        XCTAssertEqual(AppLanguageOverride.current(in: defaults, domain: suite), "")
    }

    func testLegacyKeyMigratesOnceWhenNoOverride() {
        defaults.set("zh", forKey: "app_language")
        AppLanguageOverride.migrateLegacyIfNeeded(in: defaults, domain: suite)
        XCTAssertEqual(AppLanguageOverride.stored(in: defaults, domain: suite), "zh-Hans")
        XCTAssertNil(defaults.object(forKey: "app_language"))

        // 迁移后改回跟随系统，旧键不得再次钉选
        AppLanguageOverride.set("", in: defaults)
        AppLanguageOverride.migrateLegacyIfNeeded(in: defaults, domain: suite)
        XCTAssertEqual(AppLanguageOverride.current(in: defaults, domain: suite), "")
    }

    func testLegacyKeyDoesNotOverrideExistingSetting() {
        defaults.set(["en-US"], forKey: "AppleLanguages")
        defaults.set("zh", forKey: "app_language")
        AppLanguageOverride.migrateLegacyIfNeeded(in: defaults, domain: suite)
        XCTAssertEqual(AppLanguageOverride.stored(in: defaults, domain: suite), "en-US")
        XCTAssertNil(defaults.object(forKey: "app_language"))
    }

    func testEmptyLegacyKeyIsDroppedWithoutWriting() {
        defaults.set("", forKey: "app_language")
        AppLanguageOverride.migrateLegacyIfNeeded(in: defaults, domain: suite)
        XCTAssertNil(AppLanguageOverride.stored(in: defaults, domain: suite))
        XCTAssertNil(defaults.object(forKey: "app_language"))
    }
}
