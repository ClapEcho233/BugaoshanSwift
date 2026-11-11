import Foundation

/// 进程运行环境判断
enum AppRuntime {

    /// 当前进程是单元测试的宿主：单测包注入 App 进程运行，App 本体不该再走启动序列
    /// （开数据库、用模拟器里的真实登录态续期、拉用户资料、预热子系统、启动二课自动签到）——
    /// 测试约定是不发真实请求。UI 测试启动的 App 是独立进程，没有这些环境变量，照常启动
    static let isHostingUnitTests: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }()
}
