# 构建、测试与模拟器

`AGENTS.md` 的分册：构建/测试命令的细节、模拟器与预览的实测坑、导出 IPA、工程配置。改工程设置、排查构建或要在模拟器上验证前先读。

## 构建与测试

Xcode 27.2，模拟器测试（首选 iPhone 18 Pro，iOS 27.2）。**构建/测试/运行一律使用 xcode MCP 工具（`mcp__xcode` 命名空间），禁止使用 `xcodebuild` CLI**（本机 xcode-select 指向 CommandLineTools，CLI 跑不起来）：

- 编译：`xcode_BuildProject`（失败时用 `xcode_GetBuildLog` 取日志）
- 单元测试（改代码后必须跑，至少跑受影响模块的测试）：`xcode_RunAllTests`
- 仅跑单个测试类（更快）：`xcode_RunSomeTests`（如 `BugaoshanSwiftTests/ParserTests`；可用 `xcode_GetTestList` 查全部用例）
- 查单文件编译诊断：`xcode_XcodeRefreshCodeIssuesInFile`
- 清 warning 时要拿全量准确列表：`xcode_GetBuildLog` 会回放旧编译缓存的诊断（行号可能对不上当前代码），先 `touch` 全部 `.swift` 再 `xcode_BuildProject(buildForTesting: true)`，读其 `fullLogPath` 里的 `.swift:行:warning:`（该日志行号 0 起算，实际 +1）。Xcode 报的 warning 数还包含字符串目录的 stale 条目（见 `localization.md`）
- 运行目标管理：`xcode_XcodeListRunDestinations` / `xcode_XcodeSwitchRunDestination`；运行与停止 App：`xcode_RunProject` / `xcode_StopProject`
- 模拟器 UI 交互（tap/swipe/输入）：`xcode_DeviceInteraction*` 系列
- **按压延迟 / 转场卡顿在模拟器上的实测基准**（2026-10-23，排查用户反馈「按住列表行愣 1 秒才有阴影、跳转闪烁」）：DEBUG 临时探针（窗口上挂不拦截的手势识别器，按下时在顶层窗口画红点并记 `UITouch.timestamp`）+ `simctl io recordVideo` 逐帧比对，List 行 / 校园页磁贴 / 主页 NavigationLink 从红点出现到高亮都是约 150ms，即 UIScrollView `delaysContentTouches` 的系统延迟（与系统设置 App 一致；用户随后确认实际也是 150ms 左右，「1 秒」是估计偏差，不是 bug，不要为此关掉 `delaysContentTouches`）；松手到推入首帧约 260–360ms。**模拟器上的掉帧不能直接归因 App**：CADisplayLink 帧间隔 150–400ms 的同时，`sample <pid> 3 1`（能看到等待态，Time Profiler 默认只采运行态）显示主线程绝大多数时间在 `mach_msg` 空闲，推入时真正的主线程工作约 100–150ms、全在 SwiftUI/UIKit 内部（新页面 hosting 布局、List 单元格测量、转场启动），其余是模拟器在 Mac GPU 上合成液态玻璃的耗时。真机问题要在真机上测
- **Run 起来的模拟器是 CoreSimulator 会话设备**（因下文「Run 时不拉起 Device Hub」那条设置）：`simctl terminate` 掉 App 后设备会随之关机，接着 `simctl launch booted …`（如 `scripts/home_screenshots.sh`、带启动参数的模拟场景）报「No devices are booted」（2026-10-28 实测）。要用 simctl 反复重启 App 时先 `xcrun simctl boot <UDID>` 让设备独立常驻，新编译的 App 用 `simctl install <UDID> <DerivedData>/Build/Products/Debug-iphonesimulator/BugaoshanSwift.app` 装上
- `xcode_RenderPreview` 与 `RunProject` 启动的 App 共用同一模拟器时会报 AppLaunchTimeoutError（15 秒内起不来），先 `xcode_StopProject` 再渲染。预览进程有独立 Keychain，`AppEnvironment()` 注入即得「未登录/未配对」初始态，适合看引导页；临时加的 `#Preview` 用完删掉（工程内不保留预览）
- **RenderPreview 会另起一台 Previews 专用模拟器**（`xcrun simctl --set previews list`），与主模拟器、构建同时跑会把用户电脑 CPU 打满（2026-10-14 用户叫停过）：预览报 AppLaunchTimeout 时不要反复重试，验完用 `xcrun simctl --set previews shutdown <UDID>` 关掉。`RunProject` 超时后 App 可能停在等待调试器（`ps` 状态 `Ts`），用 `xcrun simctl terminate booted io.github.ClapEcho233.BugaoshanSwift` 结束，不要连着重跑
- **本机 Xcode 已设为 Run 时不拉起 Device Hub**（2026-10-22 用户要求：每次 Run 都把 Device Hub 切到前台、打断手头的事）：`defaults write com.apple.dt.Xcode DVTiPhoneSimulatorAlwaysLaunchInCoreSimulatorSession -bool YES`。Xcode 27 的 `bootSyncForLaunchSession` 在非测试 Run 时以「激活」方式打开 Device Hub，没有「只打开不激活」的选项；该键让 Run 改走无界面的 CoreSimulator 会话，App 照常装进模拟器运行，`simctl`/`DeviceInteraction*` 截图与交互不受影响。Device Hub 不会再自动出现，要看画面手动打开（开着时 Run 也不会再把它切到前台）。**不要删掉这个键**；测试 Run 原本就不拉起 Device Hub（`IDELaunchSimulatorApplicationForTestSessions` 默认关）
- 要看依赖服务端数据才出现的界面（如主页考试卡片），可临时改模拟器里 App 的本地缓存再启动：`xcrun simctl spawn booted defaults write <App 数据容器>/Library/Preferences/io.github.ClapEcho233.BugaoshanSwift <key> -data <hex>`——domain 必须写容器 plist 的路径（容器用 `xcrun simctl get_app_container booted <bundle id> data` 取），只写 bundle id 会落到模拟器共享域、App 读不到；验完写回原值
- 模拟器里常驻用户本人的真实登录态与真实守护服务器配对：验证时不要点断开/删除数据/上传凭据等会改服务端或清令牌的操作；要测其他状态换一台干净模拟器（需用户授权访问）或用 `#Preview`。守护改为设备密钥协商后（2026-10-17），新版 App 首次启动会删除 Keychain 里作废的旧 `guardian_token` 并显示「原配对令牌已失效」——主模拟器装新版前先征得用户同意（服务器未升级时装上即断开旧连接）
- **`xcode_RunAllTests` / `RunSomeTests` 的 MCP 请求约 60 秒超时，超时即取消本次测试**（2026-11-23 实测：结果包 0 项、会话日志 `Testing was canceled`，调试器里 App 显示 stopped）。新建或刚升级的模拟器第一次跑要先装 App（约 20 秒）再启动，撑不到测试开始；先 `xcrun simctl bootstatus <UDID> -b` 等设备启动完，超时一次后直接重跑（App 已装好，第二次 471 项在超时内跑完）
- **模拟器运行时**（2026-11-23）：Xcode 升到 27.2 后本机 iOS 27.0 运行时没了（设备全显示 `runtime profile not found`，运行目标里没有模拟器）。用户授权后用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadPlatform iOS` **只下载运行时**（不是拿 CLI 构建），再 `simctl upgrade <UDID> com.apple.CoreSimulator.SimRuntime.iOS-27-2` 把原 iPhone 18 Pro 升到 27.2，App 数据与登录态保留（首次启动数据迁移约 90 秒）。坑：装运行时会自动建一整套默认设备，其中同名的 iPhone 18 Pro 会被 Xcode 按名字选中；该命令下完一个运行时还会接着下第二个构建号，用不上可以取消。按用户要求本机只留这一台 iPhone 18 Pro（`299F2297…`），别的模拟器都删了

- 导出 IPA 给用户自签（2026-10-18 实测）：`BuildProject` 用 scheme Run 动作的配置（默认 Debug），要 Release 就临时把 `xcshareddata/xcschemes/BugaoshanSwift.xcscheme` 里 `LaunchAction` 的 `buildConfiguration` 改成 `Release`（先备份）。Xcode 重载 scheme 时会把运行目标重置回模拟器，所以改完再 `XcodeSwitchRunDestination("Any iOS Device (arm64)")`、再编译。冷编 Release 时依赖包做全模块优化，会撞上 MCP 请求超时、构建被取消，但已编好的部分有缓存，重试一两次就能编完。产物在 DerivedData `Build/Products/Release-iphoneos/BugaoshanSwift.app`，复制到 `Payload/` 后 `zip -qry X.ipa Payload`，放在 `build/`（未入库）。完成后恢复 scheme 文件与 iPhone 18 Pro 运行目标。签名是免费团队的开发证书（含 `get-task-allow`），用户会自己重签。重签工具若改 App Group，主 App 会退回到 Application Support 存库（`DatabaseService.databaseURL`），不会崩，但小组件读不到数据

前提：Xcode 需已打开本项目；未打开时先 `xcode_XcodeOpenWorkspace` 打开 `BugaoshanSwift.xcodeproj`。

Targets：`BugaoshanSwift`（主 App）、`CourseWidgetExtension`（WidgetKit 小组件）、`BugaoshanSwiftTests`、`BugaoshanSwiftUITests`。

SPM 依赖：SwiftSoup（HTML 解析）、BigInt（SM2 大数运算）、GRDB（SQLite）。

## 工程配置要点

- 同步文件夹（File System Synchronized Group）：在目录里新建文件即自动进 target，不用改 pbxproj
- `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`（模板默认 MainActor 会把数据层绑死在主线程），UI 类型需要时自行标 `@MainActor`
- 开了 `MEMBER_IMPORT_VISIBILITY`：用到 Combine 等模块的文件必须显式 `import`，不能靠别的文件间接带入
- 保持零 warning（Swift 6 模式下多数会变错误）：async 上下文里的 NSLock 用 `lock.withLock { }`，不要 `lock()/unlock()`；持有 JSONSerialization 原始 `[String: Any]` 的值类型用 `@unchecked Sendable` 并注释理由；`onChange` 用零参或 `{ old, new in }` 两参闭包
- **主 App 开了严格并发检查**（`SWIFT_STRICT_CONCURRENCY = complete`，2026-11-10；语言模式仍是 Swift 5，所以报的是 warning 不是 error）。开启时冒出 18 条，修掉的典型情形：
  - 全局/静态常量的类型不是 Sendable（`serviceAppCatalog`、`DownloadManager.shared`）→ 让类型本身 Sendable（结构体里的闭包标 `@Sendable`），或把驱动界面的类标 `@MainActor`
  - 带锁的静态可变计数器（`Course.generateId`）→ `OSAllocatedUnfairLock(initialState:)`
  - 非主线程隔离的闭包里调主线程方法：`NotificationCenter` 的 `queue: .main` 回调里用 `MainActor.assumeIsolated { … }`；PhotosPicker 的标签闭包没有标 `@MainActor`，供它调用的视图辅助函数标 `nonisolated`
  - 把非 Sendable 的对象带进 `Task { @MainActor in … }`（`CLLocationManager`）→ 先在回调线程取出要用的值（如 `authorizationStatus`）
  - SDK 类型没标 Sendable（`MLModel`）→ `@preconcurrency import CoreML`
  - **委托方法的签名要与协议逐字一致**：`WKNavigationDelegate` 的 `decisionHandler` 是 `@escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void`。少了这两个标注，严格检查下编译器只报一条「nearly matches optional requirement」，方法不再算协议方法的实现——WKWebView 不会调用它（通知网页的附件拦截会静默失效）。这类 warning 不能当成噪音
- **备用 App 图标**：主 App 两个配置里的 `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = "AppIcon-Blue AppIcon-Green AppIcon-Purple AppIcon-Gray AppIcon-Dark"`（与 `AppIconOption.all`、`scripts/generate_app_icon.swift` 一致，加图标三处一起改）。`xcode_UpdateTargetBuildSetting` 不认识这个键，是直接改的 `project.pbxproj`。生效后构建产物 Info.plist 的 `CFBundleIcons.CFBundleAlternateIcons` 里有这 5 项，`PersonalizationTests.testAppIconOptions` 会核对
- 主 App 关了 CoreML 模型类的自动生成（`COREML_CODEGEN_LANGUAGE = None`）：工程直接用 `MLModel(contentsOf:)` 加载 `DdddOcr.mlmodelc`，不用生成的 `DdddOcr` 类，而生成代码在严格并发下有 4 条 warning。模型照常编译进 App。`xcode_UpdateTargetBuildSetting` 不认识这个键，是直接改的 `project.pbxproj`
- 设备族只有 iPhone（`TARGETED_DEVICE_FAMILY = 1`，App 与小组件；`Info.plist` 里 iPad 的方向声明已删）。iPhone 只支持竖屏：`GENERATE_INFOPLIST_FILE = NO`，生效的是 `Info.plist` 里的 `UISupportedInterfaceOrientations`，构建设置里的 `INFOPLIST_KEY_UISupportedInterfaceOrientations_*` 不起作用
- App Group：`group.io.github.ClapEcho233.BugaoshanSwift`（主 App 与小组件共享 SQLite）
- zhjw 教务是 HTTP-only 站点，`Info.plist` 已配 ATS 例外域名，新增 HTTP 站点需同样登记

## 构建产物与工程文件的坑（2026-11-10 实测）

- **本机有多个 DerivedData 目录**（`~/Library/Developer/Xcode/DerivedData/BugaoshanSwift-*`，历次打开工程留下的，共 5 GB 多）：要看产物（`.app`、`*.stringsdata`、编译后的模型）时以构建日志 `fullLogPath` 里出现的那个目录为准，`ls … | head -1` 会拿到几周前的旧产物
- **调试产物里的 `DdddOcr.mlmodelc` 可能残留旧格式文件**：coremlc 不清理输出目录，换过模型格式后旧的 `model.espresso.*`（54 MB）还留在里面，本机 Debug 包因此虚大。量 App / 模型体积以 CI 的干净构建为准，或先删掉产物里的 `DdddOcr.mlmodelc` 再编
- **在 Xcode 之外改 `project.pbxproj` 后，Xcode 会重新载入工程并取消正在进行的构建**，`xcode_BuildProject` 报「The build was cancelled by a user interaction in Xcode」。紧跟在改工程文件之后出现时重试一次即可；不是这种情形才是用户真的点了停止
- Xcode 重启或重开工程后 `workspaceIdentifier` 会变，旧的报 Unknown workspace identifier：`xcode_XcodeListWorkspaces` 重新取；一个窗口都没有时 `xcode_XcodeOpenWorkspace` 重新打开
- 用 iOS Simulator 工具（`mcp__Claude_Code_iOS_Simulator__control`）点 List 里的行或按钮时，零时长 tap 常常不响应，带 `duration` 0.3 秒左右才稳（UIScrollView 的触摸延迟）；长按用 1 秒。改设置做验证时可以直接写 App 容器里的偏好 plist（`xcrun simctl spawn booted defaults write <容器>/Library/Preferences/<bundle id> key value`，先 terminate App），验完先备份过的 plist 逐项比对恢复
- 用 `simctl` 做冷启动验证：`xcrun simctl boot <UDID>` → `simctl install` 构建产物 → `simctl openurl <UDID> bugaoshan://open/<Dock id>`（App 没在运行时会冷启动并直达该页）。配合 `simctl io <UDID> recordVideo` + ffmpeg 拆帧，能看页面出现的第一帧有没有内容（成绩 / 计划完成度 / 体测的本地快照就是这样验的）
