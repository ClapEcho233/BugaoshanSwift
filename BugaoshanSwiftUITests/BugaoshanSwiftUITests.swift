import XCTest

/// 界面冒烟测试：App 能启动并显示出主界面或首启向导。
/// UI 测试启动的是独立的 App 进程（会照常走启动序列），所以只保留一次启动；
/// 模板自带的启动性能测试会连续启动 App 多次、每次都带着模拟器里的真实登录态联网，已删除
final class BugaoshanSwiftUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLaunches() throws {
        let app = XCUIApplication()
        // 固定课表与时刻的主页模拟场景（只在内存替换课表，见 HomeMockScenario）
        app.launchArguments += ["-HomeMockScenario", "during"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }
}
