import Testing
@testable import BugaoshanSwift

struct BugaoshanSwiftTests {

    /// 单测注入 App 进程运行：App 本体要认得出自己是测试宿主，才会跳过启动序列
    /// （开数据库、用真实登录态续期、拉资料、启动二课自动签到），见 AppRuntime。
    /// 这条失败说明 XCTest 换了环境变量，测试又会带着真实登录态联网
    @Test func appRecognizesItIsHostingUnitTests() {
        #expect(AppRuntime.isHostingUnitTests)
    }
}
