# AGENTS.md

面向 coding agent 的项目指南。生成基于对仓库的实际考察（提交历史、工程配置、docs/）。

## 项目概述

**不高山下（Bugaoshan）** — 四川大学校园助手 iOS App（移植自开源项目「不高山上」）。本仓库是 `/Users/clapecho233/Files/Work/Bugaoshan`（Flutter 版，即原项目「不高山上」，301 个 Dart 文件）的 **iOS 原生重构 + 改进**，Swift + SwiftUI，液态玻璃设计语言。

- Bundle ID：`io.github.ClapEcho233.BugaoshanSwift`（与官方 Flutter 版不互通，无数据迁移）
- 部署目标：iOS 27.0
- 语言约定：**代码标识符英文，注释/文档/提交信息中文**

## 构建与测试

Xcode 27.0，模拟器测试（首选 iPhone 18 Pro）。**构建/测试/运行一律使用 xcode MCP 工具（`mcp__xcode` 命名空间），禁止使用 `xcodebuild` CLI**（本机 xcode-select 指向 CommandLineTools，CLI 跑不起来）：

- 编译：`xcode_BuildProject`（失败时用 `xcode_GetBuildLog` 取日志）
- 单元测试（改代码后必须跑，至少跑受影响模块的测试）：`xcode_RunAllTests`
- 仅跑单个测试类（更快）：`xcode_RunSomeTests`（如 `BugaoshanSwiftTests/ParserTests`；可用 `xcode_GetTestList` 查全部用例）
- 查单文件编译诊断：`xcode_XcodeRefreshCodeIssuesInFile`
- 清 warning 时要拿全量准确列表：`xcode_GetBuildLog` 会回放旧编译缓存的诊断（行号可能对不上当前代码），先 `touch` 全部 `.swift` 再 `xcode_BuildProject(buildForTesting: true)`，读其 `fullLogPath` 里的 `.swift:行:warning:`（该日志行号 0 起算，实际 +1）。Xcode 报的 warning 数还包含字符串目录的 stale 条目（见下方「字符串目录」）
- 运行目标管理：`xcode_XcodeListRunDestinations` / `xcode_XcodeSwitchRunDestination`；运行与停止 App：`xcode_RunProject` / `xcode_StopProject`
- 模拟器 UI 交互（tap/swipe/输入）：`xcode_DeviceInteraction*` 系列
- **按压延迟 / 转场卡顿在模拟器上的实测基准**（2026-10-23，排查用户反馈「按住列表行愣 1 秒才有阴影、跳转闪烁」）：DEBUG 临时探针（窗口上挂不拦截的手势识别器，按下时在顶层窗口画红点并记 `UITouch.timestamp`）+ `simctl io recordVideo` 逐帧比对，List 行 / 校园页磁贴 / 主页 NavigationLink 从红点出现到高亮都是约 150ms，即 UIScrollView `delaysContentTouches` 的系统延迟（与系统设置 App 一致；用户随后确认实际也是 150ms 左右，「1 秒」是估计偏差，不是 bug，不要为此关掉 `delaysContentTouches`）；松手到推入首帧约 260–360ms。**模拟器上的掉帧不能直接归因 App**：CADisplayLink 帧间隔 150–400ms 的同时，`sample <pid> 3 1`（能看到等待态，Time Profiler 默认只采运行态）显示主线程绝大多数时间在 `mach_msg` 空闲，推入时真正的主线程工作约 100–150ms、全在 SwiftUI/UIKit 内部（新页面 hosting 布局、List 单元格测量、转场启动），其余是模拟器在 Mac GPU 上合成液态玻璃的耗时。真机问题要在真机上测
- **Run 起来的模拟器是 CoreSimulator 会话设备**（因下文「Run 时不拉起 Device Hub」那条设置）：`simctl terminate` 掉 App 后设备会随之关机，接着 `simctl launch booted …`（如 `scripts/home_screenshots.sh`、带启动参数的模拟场景）报「No devices are booted」（2026-10-28 实测）。要用 simctl 反复重启 App 时先 `xcrun simctl boot <UDID>` 让设备独立常驻，新编译的 App 用 `simctl install <UDID> <DerivedData>/Build/Products/Debug-iphonesimulator/BugaoshanSwift.app` 装上
- `xcode_RenderPreview` 与 `RunProject` 启动的 App 共用同一模拟器时会报 AppLaunchTimeoutError（15 秒内起不来），先 `xcode_StopProject` 再渲染。预览进程有独立 Keychain，`AppEnvironment()` 注入即得「未登录/未配对」初始态，适合看引导页；临时加的 `#Preview` 用完删掉（工程内不保留预览）
- **RenderPreview 会另起一台 Previews 专用模拟器**（`xcrun simctl --set previews list`），与主模拟器、构建同时跑会把用户电脑 CPU 打满（2026-10-14 用户叫停过）：预览报 AppLaunchTimeout 时不要反复重试，验完用 `xcrun simctl --set previews shutdown <UDID>` 关掉。`RunProject` 超时后 App 可能停在等待调试器（`ps` 状态 `Ts`），用 `xcrun simctl terminate booted io.github.ClapEcho233.BugaoshanSwift` 结束，不要连着重跑
- **本机 Xcode 已设为 Run 时不拉起 Device Hub**（2026-10-22 用户要求：每次 Run 都把 Device Hub 切到前台、打断手头的事）：`defaults write com.apple.dt.Xcode DVTiPhoneSimulatorAlwaysLaunchInCoreSimulatorSession -bool YES`。Xcode 27 的 `bootSyncForLaunchSession` 在非测试 Run 时以「激活」方式打开 Device Hub，没有「只打开不激活」的选项；该键让 Run 改走无界面的 CoreSimulator 会话，App 照常装进模拟器运行，`simctl`/`DeviceInteraction*` 截图与交互不受影响。Device Hub 不会再自动出现，要看画面手动打开（开着时 Run 也不会再把它切到前台）。**不要删掉这个键**；测试 Run 原本就不拉起 Device Hub（`IDELaunchSimulatorApplicationForTestSessions` 默认关）
- 要看依赖服务端数据才出现的界面（如主页考试卡片），可临时改模拟器里 App 的本地缓存再启动：`xcrun simctl spawn booted defaults write <App 数据容器>/Library/Preferences/io.github.ClapEcho233.BugaoshanSwift <key> -data <hex>`——domain 必须写容器 plist 的路径（容器用 `xcrun simctl get_app_container booted <bundle id> data` 取），只写 bundle id 会落到模拟器共享域、App 读不到；验完写回原值
- 模拟器里常驻用户本人的真实登录态与真实守护服务器配对：验证时不要点断开/删除数据/上传凭据等会改服务端或清令牌的操作；要测其他状态换一台干净模拟器（需用户授权访问）或用 `#Preview`。守护改为设备密钥协商后（2026-10-17），新版 App 首次启动会删除 Keychain 里作废的旧 `guardian_token` 并显示「原配对令牌已失效」——主模拟器装新版前先征得用户同意（服务器未升级时装上即断开旧连接）

- 导出 IPA 给用户自签（2026-10-18 实测）：`BuildProject` 用 scheme Run 动作的配置（默认 Debug），要 Release 就临时把 `xcshareddata/xcschemes/BugaoshanSwift.xcscheme` 里 `LaunchAction` 的 `buildConfiguration` 改成 `Release`（先备份）。Xcode 重载 scheme 时会把运行目标重置回模拟器，所以改完再 `XcodeSwitchRunDestination("Any iOS Device (arm64)")`、再编译。冷编 Release 时依赖包做全模块优化，会撞上 MCP 请求超时、构建被取消，但已编好的部分有缓存，重试一两次就能编完。产物在 DerivedData `Build/Products/Release-iphoneos/BugaoshanSwift.app`，复制到 `Payload/` 后 `zip -qry X.ipa Payload`，放在 `build/`（未入库）。完成后恢复 scheme 文件与 iPhone 18 Pro 运行目标。签名是免费团队的开发证书（含 `get-task-allow`），用户会自己重签。重签工具若改 App Group，主 App 会退回到 Application Support 存库（`DatabaseService.databaseURL`），不会崩，但小组件读不到数据

前提：Xcode 需已打开本项目；未打开时先 `xcode_XcodeOpenWorkspace` 打开 `BugaoshanSwift.xcodeproj`。

Targets：`BugaoshanSwift`（主 App）、`CourseWidgetExtension`（WidgetKit 小组件）、`BugaoshanSwiftTests`、`BugaoshanSwiftUITests`。

SPM 依赖：SwiftSoup（HTML 解析）、BigInt（SM2 大数运算）、GRDB（SQLite）。

### 工程配置要点

- 同步文件夹（File System Synchronized Group）：在目录里新建文件即自动进 target，不用改 pbxproj
- `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`（模板默认 MainActor 会把数据层绑死在主线程），UI 类型需要时自行标 `@MainActor`
- 开了 `MEMBER_IMPORT_VISIBILITY`：用到 Combine 等模块的文件必须显式 `import`，不能靠别的文件间接带入
- 保持零 warning（Swift 6 模式下多数会变错误）：async 上下文里的 NSLock 用 `lock.withLock { }`，不要 `lock()/unlock()`；持有 JSONSerialization 原始 `[String: Any]` 的值类型用 `@unchecked Sendable` 并注释理由；`onChange` 用零参或 `{ old, new in }` 两参闭包
- App Group：`group.io.github.ClapEcho233.BugaoshanSwift`（主 App 与小组件共享 SQLite）
- zhjw 教务是 HTTP-only 站点，`Info.plist` 已配 ATS 例外域名，新增 HTTP 站点需同样登记

## 架构

### 依赖注入与启动

- `App/` — `BugaoshanSwiftApp`（入口 + 启动错误降级页）、`AppEnvironment`（**手动 DI 容器**，无第三方注入库）、`AppConfig`、`RootView`、`MainTabView`
- 构造顺序固定：SharedPreferences → ScuAuth → 子系统认证 → AuthCoordinator → API 服务 → Provider（对应 Dart 版 injector.dart 的依赖图，**不要改变初始化顺序**）
- 状态管理：原生 `ObservableObject` / `@StateObject` / `@EnvironmentObject`，不用第三方状态库

### 三层认证（核心，改动需格外谨慎）

```
L3  ScuAuth（id.scu.edu.cn 统一身份认证，SM2 加密 + 验证码 OCR）
L2  子系统认证：SsoRelayAuth(zhjw/payapp/fitness/service/newservice)、WfwAuth、CcylAuth、ZhhqAuth
L1  各 API 服务（ZhjwApiService、WfwApiService 等）
```

- 权威规范：Flutter 版 `docs/architecture/authentication.md` 的 16 条不变量（single-flight、principal 绑定、登出代次、有限重试等）必须完整保留
- `Core/Auth/AuthCoordinator.swift` 是协调中枢；`AuthLogger` 记录认证事件
- 测试基准：`SubsystemAuthTests`、`ScuAuthTests`、`CookieClientTests` 等，改动认证代码后必跑
- **登录与自动登录的四处移植缺口（2026-11-06 修，用户反馈「开 App 进综测显示未登录，去『我的』页看是已登录，回来又好了」）**：
  - **冷启动会话恢复**：token 过了本地 1 小时 TTL 时，`AppEnvironment.resumeScuSession()`（single-flight）先用留存 token 重新 session/save（开了自动登录走 `scuAuth.refresh()`，没开走 `revalidateStoredToken()`，都不要密码、不走验证码，模拟器实测 110ms），不行再凭据 + OCR 自动登录。期间 `AuthBus.isRestoringSession` 为 true（初值 true，启动序列跑完才清），页面显示「正在登录…」。Flutter 版有 `isAutoLoggingIn`，移植时丢了，页面当场判「未登录」
  - **页面登录门**（`App/ScuSessionGate.swift`）：加载前 `guard await environment.scuSessionReady()`（等会话恢复落地；上次续期因网络失败时按需再试，15 秒冷却），认证类错误用 `environment.isSignedOut(after:)` 决定写「未登录」还是显示可重试的错误（子系统 SSO 被拒时统一认证仍可用），`.onScuSignIn { … }` 在登录态变为可用时重新加载，「未登录」占位统一用 `ScuLoginRequiredView`（带「登录」按钮）。**页面里经 `environment.authBus.scuState` 读登录态不会随之刷新**（AppEnvironment 不转发 AuthBus 的变化）：要么 `@EnvironmentObject authBus`，要么走上面这套。新页面照此接，不要再写 `scuState == .ready` 判断
  - **子系统重放前要作废缓存**：`withAuthRetry(self.auth) { … }`（`CookieClientAuth` 重载）对应 Dart `retryOnUnauthenticated(…, invalidate: _auth.invalidate)`；移植时 28 个调用点全漏了 invalidate，子站会话在 TTL 内被服务端回收后重放拿到的还是同一个过期 cookie，页面一直报未登录。不要再用只传 getClient 闭包的旧形式
  - **综测 / 第二课堂 token 过期恢复是 single-flight**（`recoverExpiredSession(failedToken:)`，对应 Dart `_reLoginFuture`）：综测首页三个接口并行，存着的 token 过期时同时 401，原先每次恢复都把代次 +1、后来的作废先来的，首页报「综测登录已过期，重新登录失败」（模拟器实测复现）。`failedToken` 与当前 token 不同时说明别的请求已恢复，直接重放
  - 续期失败归类 `ScuAuth.lastRenewalFailure`：rest_token 有 2xx/4xx 应答 = `.rejected`（密码错误、token 被拒），验证码连续识别失败 = `.captcha`，其余（取验证码/公钥失败、传输错误、网关 5xx）= `.network`。**只有 `.network` 会在页面需要登录、App 回到前台时自动再试**；密码被拒不再试（错误密码反复尝试可能触发风控），主动登出清空、不会被重试登录回来
  - 验证方法：`xcrun simctl spawn <UDID> defaults write <容器>/Library/Preferences/io.github.ClapEcho233.BugaoshanSwift scu_login_timestamp -int <两小时前>` 把本地 TTL 拨过期（续期成功后会写回当前时刻，无需复原），再 `simctl openurl … bugaoshan://open/qe` 冷启动直达综测，按 0.6 秒截图 + `log stream --level info --predicate 'subsystem == "io.github.ClapEcho233.BugaoshanSwift"'` 看续期路径。综测 token 本身过期的情形（并发恢复）无法在主模拟器上人为制造，靠 `XscQeTests.testConcurrentRecoveriesShareOneSso` 兜住。另：单测宿主就是 App 本体，跑测试时会用模拟器里的真实登录态续期一次

### 目录结构

```
BugaoshanSwift/
├── App/                  # 入口、DI 容器、根视图、主题
├── Core/
│   ├── Auth/             # 三层认证（ScuAuth、各子系统、AuthCoordinator）
│   ├── Crypto/           # SM2/SM3（自研移植）、ZhhqCrypto（AES-128-CBC）
│   ├── Networking/       # CookieClient（per-host cookie jar + 手动重定向≤10跳）、HTTPTransport
│   ├── OCR/              # ScuOcrLite（验证码识别，质心模板，复用 model.scuocr）
│   ├── Models/           # Course、AcademicCalendar、ScheduleConfig
│   ├── Storage/          # GRDB DatabaseService（schema 与 Flutter 版一致）
│   └── Utilities/        # JwxtParser、WeekParser、IcsBuilder、CalendarLocationMapper 等
├── Features/             # 按功能组织页面
│   ├── Course/           # 课表（核心功能：多课表、导入、编辑、ICS 导出）
│   ├── Campus/           # 校园生活（余额、报修、Passpoint、办事大厅、二课、校历、下载）
│   ├── Academic/         # 学业（成绩、培养方案、考表、体测）
│   ├── AuthUI/           # 登录/重置密码页
│   ├── Profile/          # 我的、设置
│   └── WebViewKit/       # 通知 WebView 壳（beautify JS 资产直接复用）
├── Resources/            # academic_calendar.json、model.scuocr、JS/、eula.md
└── Assets.xcassets
CourseWidget/             # WidgetKit 小组件（5 个，见 UI 约定「小组件」）：App Group 直读 SQLite + App 镜像的考表/房间/校历
```

### 关键移植约束

- **SQLite schema 与 Flutter 版逐字段一致**（见 `docs/notes/data-model-map.md`）——小组件直读该库，改 schema 必须同步 Widget 与迁移逻辑
- **CookieClient 语义复刻 Dart 版**：内存 per-host cookie jar、手动重定向（≤10 跳）、跨源敏感头剥离；有 `StubURLProtocol` 单测基准
- **日志与错误文案里的 URL 一律先过 `AuthLogRedactor.redactURL`**（2026-10-25，排查时发现 SSO 跳转日志带 id_token/access_token JWT——含姓名、手机号、邮箱——以及 CAS ticket、OAuth code，而认证日志可在开发者页导出分享）：只留 scheme://host/path，丢 userinfo 与 `;jsessionid` 矩阵参数，query/fragment 只留参数名、值换成 `***`；只记 host + path 时用 `redactedPath`（`URL.path` 含 `;jsessionid=…`）。与 Go 版 `server/internal/httpclient` 的 `RedactURL` 同一口径、同一组测试向量（`CookieClientTests` ↔ `redact_test.go`），改一侧同步另一侧。`AuthLogRedactor.apply` 的规则只是兜底（已知参数名 ticket/code/state/*token/jsessionid、裸 JWT），不能替代 redactURL
- 网络解析（zhjw 教务 HTML+AJAX JSON 混合）需 fixture 测试；周次/节次解析规则以 `docs/notes/data-model-map.md` 第 3 节为单一事实来源
- 页面模式约定：登录门（未登录占位/自动登录中，见「三层认证」末条的 `ScuSessionGate`）→ loading → 错误重试 → 数据；**有缓存时刷新失败保留旧数据**
- **时间一律按北京时间换算成绝对时刻再比较**（`Core/Utilities/BeijingTime.swift`，固定 UTC+8；用户要求「用 UTC 时间而不是只看时间数字」）：学校的日期串（开学日/校历/考试日 yyyy-MM-dd）、节次表 HH:mm、二课/综测等服务端时间都是北京钟面时间。`ScheduleConfig.parseDate/formatDate`、`Date.dartWeekday/startOfDay/days(since:)`、`currentSection`、`sectionInterval`、`ExamInfo.interval`、`CcylSignDate.parse` 均已按北京日历实现；**不要**用 `Calendar.current`、`TimeZone.current`、不设时区的 `DateFormatter` 或 `Date.formatted()` 处理学校时间（展示用 `BeijingTime.format` / `Date.FormatStyle….beijingTime`）。根视图注入了 `.environment(\.timeZone, BeijingTime.timeZone)`，DatePicker 等系统控件也按北京日历取值；小组件不共享 App 代码，用自己的 `schoolCalendar`。本机模拟器跟随 Mac 时区（UTC-7），时区类 bug 在模拟器上就能复现；单测切 `NSTimeZone.default` 到东西两侧外国时区验证（`BeijingTimeTests`）
- 校历事件 `isActive/isFinished`、学期 `isDateInSemester` 按北京「日」比较（传任意时刻都行）：早先与末日零点比较，末日白天被误判为已结束
- **「某天属于第几教学周」只有一个口径：`ScheduleConfig.teachingWeek(of:semesterStart:)`**（静态版供校历复用；实例版 `teachingWeek(of:)` 不钳制，`getCurrentWeek` = 它钳到 ≥1），是 `dateForCourseDay` 的逆映射——教务把周日挂到下一个周一所在的周。主页、课表页「本周/当前第 N 周/未开学」、网格今天高亮、校历页「当前第 N 周」（`AcademicCalendarSemester.getCurrentWeek(on:)`，1...totalWeeks 外返回 nil）都用它；小组件不共享代码，`computeTeachingWeek` 是同一公式的复制（改一侧必须同步另一侧）。**不要**再用「距开学天数 / 7 + 1」：周一开学的学期（如 2026 秋 08-31）每个周日会少算一周，周日显示的是另一天的课；周日开学的学期两种算法恰好一致，所以老测试没暴露
- 学期边界跟着同一映射走：**末日 = 第 totalWeeks 周的周六**（`ScheduleConfig.semesterEndDate(start:totalWeeks:)` = `dateForCourseDay(totalWeeks, 6)`；`semesterEndDate`、`AcademicCalendarSemester.endDate`、小组件 `computeSemesterEndDate` 同一公式），**学期内 ⟺ 教学周在 1...totalWeeks**（`isDateInSemester` = `getCurrentWeek(on:) != nil`，小组件 `WidgetAcademicCalendar.isBetweenSemesters` 同样按周次判学期内/已结束/未开始）。周日开学时与旧公式「start + 周数×7 − 1」逐日一致；周一开学时末日早一天（2026 秋 = 2027-01-16 周六，与校历考试周结束、01-17 起寒假吻合；旧公式把 01-17 周日算作学期内、按周次却是第 21 周），开学前一天的周日（08-30）属第 1 周、算学期内。主页 `HomeSchedule.status` 直接按 teachingWeek 判断，与这套边界天然一致
- 课表页放假页（末周之后多一页「放假中」）由 `ScheduleConfig.isOnVacation(on:schedules:)` 判定：当前课表教学周 > totalWeeks（晚于末日），且另有课表在末日之后开学、今天早于其中最早一个的**开学日**（按北京日比较）；没有后续课表不显示。与 Flutter `_computeShowVacationPage` 同一规则；小组件不用这条，学期外一律按主页口径显示「放假中/未开学」（见 UI 约定「小组件」）。下学期一端按开学日而非教学周：周一开学时开学前一天的周日仍算放假，与小组件、主页 afterTerm 的开学倒计时（`findNextSemester` 比开学日）一致。放假中冷启动/切表/「回到本周」直接落到放假页（同 Flutter `_indexForToday`），副标题状态「放假中」描述今天、翻回各周照样显示

### 字符串目录（`BugaoshanSwift/Localizable.xcstrings`）

- 源语言 zh-Hans、键为中文原文，另有 en 翻译；编译器（`SWIFT_EMIT_LOC_STRINGS`）只提取「字面量直接处于本地化位置」的键，每个 stale 条目在 Xcode 里算一个 warning
- **stale ≠ 没用**：运行时 `LocalizedStringKey(变量)` / `NSLocalizedString(变量)` 查的键编译器看不到，会被标 stale，删掉则英文界面回退中文。这类键必须标 `"extractionState" : "manual"`（Xcode 不会把 manual 标 stale）。当前动态键来源：`DockRegistry.all` 标签、tab bar 短名 `shortLabel`（完成度/教室/校园网/无感/电费/报修/志愿）与 `campusSections` 分组名（AppConfig）、Dock 设置页「页面」分组名、星期列头「一…日」（CourseGrid / 校历）、`QeFiveEduType.label` 及其拼接键「X成绩」（QePages 维度分段/报告页）、`serviceAppCatalog` 的 title/desc、主题色 `presets` 名；新增这类数据源时要在目录里手动登记并标 manual
- 其余 stale 条目（源码已不再引用，或只以普通 `String` 赋值、经 `Text(String)` verbatim 展示）直接删除。判定依据用编译器产物而非 grep：DerivedData 里 `BugaoshanSwift.build/Objects-normal/arm64/*.stringsdata` 的 `key` 集合即实际提取集合（**stringsdata 是 JSON，直接解析**，别按二进制描；Intermediates 会残留已删文件/旧版源码的 stringsdata，把真 stale 误判为「仍被引用」——它只能证明「有引用」，判定「不再引用」需再过一道源码 grep/IDE 索引复核）
- **查漏翻按「每一处字面量」查，不按键查**：目录里有某个键，只说明某处在本地化位置用了它，同一句文案在别处赋给 `String` 变量（toast、`errorMessage`、`?? "兜底"`、`statusText` 等）照样 verbatim（2026-10-20 查出 60 多处，如综测「报名成功」）。stringsdata 每条记录带 `location.startingLine/startingColumn`（列号 1 起算、按 **UTF-8 字节**计，同行前面有中文时与字符列不同），拿源码里每个中文字面量的（行, 字节列）去比，对不上的就是没被提取的。剩下的逐条甄别：与服务端值比较/当请求参数、解析用的分隔符、服务端表单 schema、日历/ICS 导出内容、日志保持原样；`TextFunnelLocalizationTests` 只管 `Text(…)` 形态，拦不住这类 String 赋值漏斗。另外，动态值拼进 String 再 verbatim 显示（如 `parts.append(type.label)`）字面量审计也查不到，要用 `String(localized: String.LocalizationValue(x))`
- **错误文案在抛出处本地化**：`SCUError`/`CcylError`/`GuardianError` 等错误的消息、`errorDescription`、服务层 `fallback:` 兜底一律写 `String(localized:)`（2026-10-20 已覆盖 Core/ 与各 `*ApiService`，UI 直接展示 `localizedDescription`）；zhhq、session/save、xkxx 等协议标识原样留在键里、译文照抄。服务端返回的 msg 不翻译。解析占位值（考表的「未知」「无」等）会进考表缓存、镜像给小组件，还被拿来比较（`IcsBuilder` 的 `tip != "无"`），不能在解析层本地化，要做只能在展示层映射。`GuardianTests`（`transportHint`）与 `CookieClientTests`（重定向上限）断言的是这些文案的中文子串，测试要在 zh-Hans 模拟器上跑
- **`String(localized:)` 不得嵌套在字符串插值里**（如 `Text(verbatim: "\(…String(localized: "到期时间")…)")`）：编译器提取正常（stringsdata 有记录、构建不报 stale），但 Xcode 目录的实时引用索引解析不到，会误报 “References to this key could not be found”。要先提成局部变量/计算属性再拼接
- 目录编辑器还有一类校验 warning **不进构建日志**，只在打开 xcstrings / Issue Navigator 里显形：某语言值被自动规范化为位置说明符（`%1$@ · %2$lld`）后，同键其他语言也必须用位置说明符，否则报 “Missing position specifier”。零 warning 交付前建议在 Xcode 里打开一次目录目视确认
- 手改 xcstrings 要保持 Xcode 格式（2 空格缩进、`" : "` 分隔、空对象写成 `{` 空行 `}`、文件末尾无换行），否则 Xcode 下次保存会整文件重排

## 测试约定

- 单测在 `BugaoshanSwiftTests/`，网络层测试用 `StubURLProtocol.swift` 打桩，**不发真实请求**
- 解析器（Parser、WeekParser、JwxtParser、CalendarLocationMapper）、加密（SM2）、认证状态机都有既有测试基准，修改实现前先读对应测试理解契约
- `docs/notes/data-model-map.md` 第 10 节有测试覆盖清单

## 逆向接口与业务口径

- **先核对真实响应再改 UI**：逆向接口的测试 fixture 常是按猜测字段写的，测试全绿不代表解析对。用户说「UI 有问题」时，空白/错值往往是解析错（综测曾出现：报告列表 `PageData` 实为数组、成绩在 `ZKScore` 不在 `Score`、`IsReportConfirm` 语义猜反、`*RankBL` 恒为 5）。做法：模拟器已登录态临时 `print` 响应体（去掉大数组）核对字段 → 把真实形态补进 fixture → 再改 UI → 删掉调试 print
- 字段语义拿不准时去 H5 前端源码查判定逻辑：移动 UA 可直接下载 JS（如 `xsc.scu.edu.cn/QEPhone/Phone/static/js/`，manifest 里有 chunk 表），grep 端点名即可；查不到宁可不展示
- H5 里 `this.$qs.stringify({model: obj})` 是 qs 方括号嵌套表单（`model[Id]=…&model[FileList][0][Address]=…`），**不是** JSON 字符串：照抄成 `model=<JSON>` 服务端绑定不到字段（综测签到曾因此对所有签到方式都报「没有活动信息」）。移植这类提交用 `QsFormEncoding`（复刻 qs 默认选项，单测期望值已用真实 qs 6.x 核对）；同理，H5 axios 发 FormData 时会删掉手设的 Content-Type，实际是 multipart
- 综测五育活动数**自算，不用** `GetIndex.FiveEduColumn`（服务端统计与实际签到对不上）：已报名，且需要签到的已签到、需要签退的已签退才计入，实现为 `QeFiveEduTally.byAcademicYear(getAllParticipatedActivities())`；活动列表 status 1=可参与、2=已参与。将来若发现能直接标明「已计入」的字段，改用它并告知用户
- 二课（dekt.scu.edu.cn/ccyl-api）字段实测（2026-10-22，H5 前端 `ccylmp/static/js/pages-main-activity-*.js` 对照）：活动系列（list-activity-library）星级/级别叫 `star`/`level`，具体活动（list-mine、get-detail、系列下的 activities）叫 `activityStar`/`activityLevel`，星级代码 `A0N` = N 星（H5 取 `star.substr(2)`），级别 A1 院级/A2 校级/A3 省级/A4 国家级/A5 市级；活动 `status` A03 报名中、A04 进行中（组织方点了开始）、A05 已结束，`statusName` 为中文，组织方常不点开始/结束，所以除 A05 外按报名/活动时段判断（`CcylPhase`）。系列的 `doing` 是「有未结束的活动」，H5 文案 进行中 / 已预约 / 可预约——旧版把 `doing=false` 译成「已结束」是错的。字典（SCORE_TYPE 能力类型、ACTIVITY_LEVEL）项是 `{name, value}`，`code` 恒为 null。list-mine/list-credit/list-ordered 不给总数、各页 10 条且顺序无规律，要逐页拉全（`CcylPaging.fetchAll`）；成绩单 `activityId` 与 list-mine 同一 ID 空间，`creditStatus` C0 = 发放
- 正则移植坑：HTML 属性值要按引号类型分组匹配——单引号属性（`value='…'`）内可合法含双引号（JSON），`[^'"]*` 会截断，须用 `([^']*)`；zhjw `xkxx` 数组元素是多门课的 map，需遍历全部 key/value
- **已知环境限制（非代码 bug）**：service.scu.edu.cn、dekt.scu.edu.cn 的创宇盾 WAF 按出口 IP 拦截（HTTP 483，与 UA/客户端无关），代理/VPN 下办事大厅、无感认证、第二课堂绑定不可用，校园网/移动数据正常；App 对 483 已给「断代理换网」提示

## UI 约定（用户已拍板，不要推翻）

### 导航与 tab bar

- tab bar 与 tab 根页面同层：push 二级页时新页面连同 tab bar 一起盖过去。结构固定为 `NavigationStack { TabView { … }.toolbar(.visible, for: .navigationBar).rootNavigationBarTakesNoSpace() }`（见 `App/MainTabView.swift`），**不要**改成每个 tab 各自一个 NavigationStack（tab bar 会浮在二级页上，用户否决过）
- 因此根页面标题/操作只能放在页面内容里：课表页内顶栏用 `.buttonStyle(.glass)` 圆钮 + Menu 标题菜单；校园/我的用内容内 largeTitle，左缘对齐 16pt
- 已实测排除的方案：每 tab 独立栈 + UIKit `hidesBottomBarWhenPushed`（SwiftUI 在中间插了 TabHostingController，无效）；外层栈里每 tab 再套 NavigationStack（被压平，导航栏不显示）；`.toolbar(.hidden, for: .tabBar)`（胶囊先行退场、转场生硬）
- **根页面保留一条透明、空的导航栏，转场同「设置」App**（2026-10-24 用户拍板，参照设置 App）：推入/返回两侧都有导航栏，导航栏本身不动，返回键固定在左上角原地凝结出现/消散，标题与页面内容随页面移动（交互式右滑同样）。原先根页面 `.toolbar(.hidden, for: .navigationBar)`，推入时系统把整条栏「从隐藏滑入」、返回时「滑出到隐藏」，走导航栏自己的动画节奏：27.1 真机上返回键起步时比页面超前 11–27pt（成绩 27pt、第二课堂 17pt），右滑返回时返回键/标题跳到别处（曾用 `InteractivePopBarAnchor` 把导航栏截图贴到退出页上规避，已删除），用户随后在模拟器上也看到明显脱钩。实现要点：① 必须显式 `.toolbar(.visible, for: .navigationBar)`——没有标题和按钮时 SwiftUI 会自动隐藏导航栏（只加 `.navigationBarTitleDisplayMode(.inline)` 时视图层级里根页面根本没有 NavigationBar）；② `App/RootNavigationBar.swift` 给导航栈根控制器设 `additionalSafeAreaInsets.top = -导航栏高度`，根页面安全区仍到状态栏下缘，四个根页面与隐藏导航栏时逐像素一致；③ 这条空导航栏不拦截点按（课表页内顶栏的翻周、标题菜单、「…」都在它的 y 62–116 范围内，实测照常可点），根页面下拉刷新转圈出现在大标题上方、松手后内容回原位。代价：返回键凝结/消散的约 0.1 秒会叠在根页面大标题（「校园」等，位于导航栏高度内）上，设置 App 的大标题在导航栏下方所以没有。根页面标题仍由内容承担：TabView 子视图的导航偏好传不到外层导航栏，导航栏大标题在单栈下也有 tab 间滚动跟踪不重绑的问题
- **导航栏按钮在推入/返回转场中保持稳定**（2026-10-24 用户真机录屏反馈「标题和按钮有时脱钩，不随页面一起位移」「进校园跑恰好加载完成时闪屏」，逐帧量返回键与页面内容的相对位置）：
  - 二级页的标题、副标题、标题菜单、工具栏按钮要在**推入时就确定**，不要等异步加载完成再增删：数据恰在转场中途到达时导航栏中途重排，返回键先落后页面约 23pt、下一帧又超前 7pt（校园跑首次进入，齿轮按钮在加载完成后才插入）；模拟器上页面停稳后插入按钮，返回键也会自己挪约 5pt。做法：按钮常驻、没数据时 `.disabled`（校园跑齿轮、计划完成度「全部展开」）；本地数据在 `init` 里同步读好（校历页 `AcademicCalendarService.localCalendar()`，原先在 task 里异步读，副标题、学期菜单、「今天」「导出」与星期表头都在推入后才出现）
  - 页面内容同理，推入后才异步读的本地数据会在转场中途才冒出来（2026-10-26 电费页实测）：`await` actor 读库本身 2–3ms，但回到主线程要等转场的布局做完，转场期间每次 `await` 约 0.25 秒，连读两次趋势图区空 0.4 秒。首帧就要显示的少量本地数据在 `onAppear` 里同步读（文档保证 onAppear 在首帧渲染前执行完）；数据库用 `DatabaseService` 的 nonisolated 同步读（`balanceRecordsNow`，与 actor 共用同一个 DatabaseQueue，按需照此加）。**不要放进 `init`**：`NavigationLink(destination:)` 每次父页面重绘都会构造目标页（电费页 init 在主页上被调用十余次）
  - 标题菜单修饰符**不要**写成 `if 条件 { content.toolbarTitleMenu {…} } else { content }`：切分支时整页视图被销毁重建（滚动位置、子视图状态全丢）。空的 `toolbarTitleMenu {}` 照样显示箭头（实测单方案也出现箭头），所以写成 `content.toolbar { if 条件 { ToolbarTitleMenu {…} } }`，条件只作用在工具栏内容上（学期 / 培养方案 / 综测学年菜单）
  - 根页面隐藏导航栏造成的系统性超前（返回键起步时比页面超前 11–27pt）已由上条「根页面保留透明空导航栏」解决
  - 单帧闪屏：转场开始前提交了一帧终态（推入时新页面直接铺满全屏、无导航栏；返回时根页面铺满），下一帧才从起点开始动画。用户录屏 14 次转场出现 2 次（首次进校园跑、从第二课堂返回），当时根页面还隐藏导航栏；27.0 模拟器上深链 14 次 + 真实点击 16 次均未复现，根因未定。根页面改为保留导航栏后待真机复查
  - 量法：录屏按帧取导航栏条带里返回键（最左的深色像素簇）与页面内一个参照物（粉色按钮 / 白色分段控件 / 卡片左缘）的 x 坐标，二者之差应恒定，变化即脱钩；单帧闪屏用「与前后帧差异都大、前后帧彼此相近」检出。用户把录屏放在 `~/Downloads` 时 Bash 读不到（系统隐私权限），用终端面板 `cp` 到临时目录再分析
- 二级页内嵌 TabView（如第二课堂）时 `Tab(role: .search)` + `.searchable` 不出搜索框，改用 `.safeAreaBar(edge: .top)` 放页内搜索框

### Dock 自定义（`DockRegistry` / `SetDockPage` / `MainTabView`）

- **只有主页/课表/校园/我的是 tab 根页面**（`DockRegistry.rootTabIds`）。成绩、电费等功能页依赖导航栏（标题/工具栏/搜索），而 tab 子页面的导航偏好传不到外层导航栏（见上），不能当 tab 根页面；它们在 dock 里是**快捷入口**（用户拍板）：`MainTabView` 的 selection Binding 拦下选中，改为 `navigationDestination(item:)` 推入 `CampusPage.destination(for:)`，与从校园页点进去完全一致（盖住 tab bar、返回回到原 tab）。快捷入口的 tab 内容是 `Color.clear`，录屏逐帧确认推入时原 tab 内容不闪空；唯一的痕迹是液态玻璃选中胶囊作为按压反馈滑到该项、返回后已回到原 tab。被否决的方案：功能页在 tab 内自带一套导航（二级页会被 tab bar 浮在上面）、只允许四个根页面
- 规则：课表、我的固定（`fixedIds`；课表是主页「去导入」的跳转目标，我的承载设置入口）；上限 5 项（iPhone tab bar 超过 5 项会被系统收进「更多」）；新加项插在末尾的「我的」之前；启动停在主页，主页被移出时落到第一个根页面（`initialTab(in:)`）。持久化的 dock 在 `AppConfig` 加载时经 `DockRegistry.sanitized` 归一化（丢已下线 id 与重复项、补回固定项、超限从末尾删非固定项），单测见 `DockTests`
- tab bar 用短名 `dockLabel`（`shortLabel ?? label`，对应 Flutter dockLabel），设置页列表用全名
- 功能图标（`DockItem.icon`，校园页磁贴、tab bar、Dock 设置共用）**轮廓必须互相可辨**（2026-10-17 用户反馈「太相似难以区分」）：旧版校园网设备/无感认证是 `wifi.router` 与其 `.fill`（还同色）、体测/校园跑都是跑步小人、综测/计划完成度都是带勾徽章、第二课堂/校历都是日历，另有四五个 `*.circle` 圆框图标轮廓一样。现在每项一个独立形状（课桌、路线、清单、电脑+手机、Wi-Fi、闪电、柱廊等），不用 `.circle` 包框，不拿同一符号的 outline/fill 区分两项；相邻磁贴不同色。新加项先对照现有 19 个图标挑形状，并看 tab bar 里自动变成 fill 后的样子。第二课堂是用户从候选里选定的 `studentdesk`（字面「课堂」）；被否决：`ticket`（tab bar 里像胶片）、`theatermasks`（「太不契合」）
- 设置页：顶部仿液态玻璃 tab bar 的实时预览（启动 tab 呈选中态）→「已添加 n/5」常驻编辑态（系统拖动手柄）+ 自绘行首移除钮（固定项同列置灰，各分区行首对齐；系统 `onDelete` 的删除控件会让固定行不缩进、列不齐）→ 按校园页分组列出可添加项（行首绿色加号，满 5 项置灰）→「恢复默认」二次确认

### 主页（`Features/Home/`）

- 主页是默认首个 tab（用户拍板）。2026-10-15 参照用户设计稿重做，**主页不走原生 List，用自绘卡片做仪表盘式布局**（用户拍板：「主页可以不局限于完全的原生 iOS UI，不然怎么做都很丑」——insetGrouped 列表版本迭代了四轮都被评为丑：64pt 大字时刻、悬空主视觉、四行余额、两列/一行数字网格、首行堆叠 + 时间列混排都试过）。其他页面仍按下方「原生化」约定。结构（`HomePage.swift` 页面壳 + `HomeCards.swift` 组件）：
  - `ScrollView` + `VStack`，页面底 `systemGroupedBackground`、卡片 `secondarySystemGroupedBackground` 圆角 24（continuous），水平 16pt；大标题是**日期**（「10月15日 周四」，`.padding(.top, 10)` 与「校园」「我的」页标题同高），副标题「第 N 周 / 未开学 / 放假中」；分区标题 title3 粗体，右侧可带「全部 >」。卡内可点行用 `HomeRowButtonStyle`（按下浅灰底）；ScrollView 里直接 NavigationLink，不再需要 List 那套 `navigationDestination` 绕法
  - **课程卡片**（一张白卡，用户明确要求「正在上课」与「之后」不能拆成两块）：**不铺大色块、不用浓渐变**（主题色渐变色块版被评为「太丑、太 AI」），主题色只做小面积强调。上半是此刻那件事：主题色浅底状态标签「正在上课 / 下一节」+ 右侧灰色倒计时 → **课程自身颜色的竖条** + 课名 title2 粗体（下一节多一行起止时刻）+ 地点 · 教师 → 上课中为主题色细进度条（两端标起止时刻）。下半「之后」**有课时恒常显示**：日历式时间轴（左列起止时刻、课程色竖条、课名 + 地点，两节之间 ≥30 分钟的空档写在后一节上方），没有了也保留并写「今天之后没有课了」（用户要求占位）。**已下课的课不展示；「之后」只有今天的课**（用户否决过末行「明天 13:50 起 · 共 N 节」预告）。最后一节课后：上半「今天的课已上完」（主题色浅底圆形图标），明天有课时下半单独标「明天第一节」一行（不叫「之后」），明天也没课则上半注明「明天也没有课」、无下半；学期外上半为开学倒计时；没有课表时是导入引导。编排逻辑在 `HomeAgenda`（focus + later + tomorrowFirst，有单测）。设备不在东八区时卡片下方提示「时间均为北京时间」
  - 课名/教师展示去噪：`Course.homeDisplayName` 去掉 JwxtParser 拼的「 (01)」课序号（只认空格 + 两位以上数字，手动录入的「大学英语(2)」保留）；`homeDisplayTeacher` 去掉教务标主讲教师的「*」，多位教师（通识课常见五六位）只显示第一位加「等」。只在主页展示层处理，存储不变
  - 近期考试（**有则显示**，最多 3 场，多了标题右侧「全部 N 场」）与校历两条最近事件同一行样式：日历式日期块（上月份、下日期，`HomeDateBadge`；考试三天内橙色、否则主题色，校历按事件类型色同校历页）+ 名称 + 详情 + 尾部倒计时
  - 余额是 **2×2 小卡片**（图标圆底 + ¥ 金额圆体粗体 + 名称；校园卡靛蓝、网费绿、照明橙、空调蓝，后两者与电费页一致）。**点卡片只刷新这一项**（用户要求「点哪个数字刷新哪个」，「我的」页标签行同理）：刷新中金额显示占位条（`.refreshPlaceholder`；下拉刷新时不占位，见「列表页骨架」），校园卡/网费走 `AppEnvironment.refreshProfileLabel`（接口一次返回全部标签，`ProfileLabelsStore.focusedNames` 只让被点项显示占位、其余静默更新），电费按类型 `refreshingElectricity`；**电费卡只有右上角箭头进电费页**（用户否决整卡跳转），箭头是叠在刷新按钮上的独立 NavigationLink，余额告警时角标与箭头并排；空调卡的箭头打开时电费页直接展示空调（`BalanceQueryPage(initialType:)`）。校园卡/网费取「我的」页标签（`ProfileLabelsStore`，仅内存，登录后拉取），照明/空调取本地最新电费采样（`getLatestBalanceRecord`）；校园卡/电费 <10 元、网费为 0 金额标红并挂「余额不足 / 已用完」红角标；电费读数超 3 小时在网格下方注明「电费读数更新于 N 小时前」。电费最新读数超 1 小时且已登录时自动实时查询（下拉强制），采样落库走与电费页共用的 `ElectricitySampler`（守护云端新鲜时不落库，所以主页内存读数与库里取较新的）；房间绑定用 `RoomBinding.stored()` 读电费页同键 UserDefaults
  - **每次改主页后必须截五个时段给用户看**（用户要求）：第一节课前 / 某节课上 / 下课时 / 最后一节课上 / 最后一节课后。Debug 构建内置模拟场景 `HomeMockScenario`（`#if DEBUG`，启动参数 `-HomeMockScenario before|during|break|last|after`，固定课表 + 固定时刻 2026-10-15，只在内存替换课表、不写数据库；电费读数新旧仍按真实时间判断）：先 `xcode_RunProject` 装好当前代码，再跑 `scripts/home_screenshots.sh <输出目录>` 自动截 `home-<场景>.png`（结束时恢复正常启动），自查后用 SendUserFile 发给用户。深色模式用 `xcrun simctl ui booted appearance dark/light`
- 老用户的 dock 已持久化：`AppConfig.migratedDockIds` 借 `dock_home_migrated` 标记一次性把 `home` 插到最前，之后用户在 Dock 设置里移除主页不会被加回（随后统一过 `DockRegistry.sanitized`，见「Dock 自定义」）
- 考表缓存 `ExamScheduleStore`（`AppEnvironment.examSchedule`，UserDefaults `home_exam_cache_v1`）：冷启动即显示，已登录且距上次拉取超 30 分钟才后台刷新（下拉强制）；按账号隔离、登出清空、失败保留旧数据；考表页加载成功也写入它
- 教学周归属用 `ScheduleConfig.teachingWeek(of:)`（见「关键移植约束」），保证主页「今天的课」与课表网格、日历导出、小组件同一天

### 校历页（`Features/Campus/AcademicCalendar/`）

- 2026-10-16 重做（用户反馈「交互太差」：旧版月历只能点小箭头逐月翻、日期点不了、圆点颜色要拉到页底列表去对照、事件列表与日历不联动）。现为**整学期一屏连续滚动**：一行 = 一个教学周，**周日为首列**（教务周以周日为首日，`teachingWeek` 把周日挂到下一个周一；周一起的网格做不到「一行一周」），行首「月份 | 周次」两列（月份只标首行和含 1 日的行），星期表头 `safeAreaBar` 钉顶；事件日铺事件色浅条，同一事件相邻日连成一段，跨行的区间在行边平切表示延续；事件说明（色点 + 名称 + 倒计时 + 日期/天数）直接列在它开始那周的下方，不再有页底图例。同一天多个事件时着色优先级 假期 > 考试 > 开学 > 实践周 > 其它（`colorPriority`）
- 网格行范围：最早事件（报到/补缓考）所在周 → 「学期末日」与「最晚事件开始日」中较晚者所在周；学期外的行无周次、日期淡显；寒暑假只占开始那一行（延续到网格外的部分不着色，说明里写全区间）。排版逻辑在 `AcademicCalendarLayout`，单测 `AcademicCalendarLayoutTests`
- 默认学期：今天所在学期（教学周内优先，其次网格含今天）→ 下一个开学的 → 最后一个；含今天时定位到本周（本周行靠上，露出一点上一周）。导航栏「今天」随时回到本周（在别的学期时先切回来），寒暑假中段（不在任何网格里）不显示；学期仍经 `toolbarTitleMenu` 切换
- 切学期时滚动视图整体 `.id(学期名)` 重建：只换内容会留着旧滚动偏移，且新内容 onAppear 时尚未布局、`scrollTo` 不生效

### 考表页（`Features/Academic/ExamPlanPage.swift`）

- 2026-10-28 拿到真实考表后重做（此前考表一直为空，旧版按 Flutter 字段直接罗列）。真实页面（zhjw `student/examinationManagement/examPlan/index`）每场一个 widget-box：标题「（201018030-41）概率统计（理工）」带**课程号-课序号前缀**；正文「考试名称: 期中考试」「考试时间: 10周 2026-11-07 星期六 16:30-18:00」「地点: 江安&nbsp;综合楼C座&nbsp;C206」「座位号」「准考证号」（没有时 `&nbsp;` 后是一段换行缩进，旧版原样存成非空串，界面显示空的「准考证」）「考试提示信息：无」；块里还有一堆学号水印 div，页末有「未安排具体考试时间的课程，详见备注」小节（目前为空，格式未知、未解析）。脱敏 fixture `BugaoshanSwiftTests/Fixtures/exam_plan.html`（水印换成占位数字），单测 `ExamPlanTests`
- 解析层保持原文（`courseName` 进考表缓存、ICS UID 也用它），新增可选 `examName`（旧缓存照常解码），准考证号去空白。展示口径在 `ExamPlanLogic.swift`：`displayName` 去掉前缀（考表页、主页近期考试、小组件镜像都用它），`seat/ticket/notice` 把「未知」「无」/空归为 nil，`ExamPlace` 把地点拆成教室号 +「校区 · 楼」
- 布局：「待考 · N」（含进行中）每场一张卡：日期块（三天内橙色，同主页）+ 课名 +「期中考试 · 周六 · 第 10 周」+ 右侧倒计时（进行中 / N 分钟后 / 今天 / 明天 / N 天后）；下面「开考时刻 | 教室号 | 座位号」三栏大字（同二课详情「学时 | 星级 | 名额」），小字依次为「至 18:00 · 90 分钟」（进行中换成「还剩 N 分钟」）、「江安 · 综合楼C座」、「座位号」；有准考证号、提示才多出对应行。「时间待定」「已结束」（最近的在前、灰色日期块）是紧凑行分区。时间栏大字只放开考时刻：放「16:30–18:00」会撑满一栏、被缩小、贴着分隔线；三栏顶端对齐，考场说明折两行时大字仍在同一行
- ICS：标题「去前缀课名 + 考试名称」；UID 在有考试名称时追加 `|考试名称`（原来只按课名，同一门课的期中、期末会合成一个日历事件），没有考试名称时与旧版一致
- 主页近期考试行：「时间 · 座位号」一行、地点一行（拼成一段时会在「综合楼C / 座」中间折行）
- 验证：Debug 启动参数 `-ExamPlanMock 1`（`ExamPlanMock`：固定 2026-11-07 17:00 + 五场考试，覆盖进行中 / 明天 / 准考证号与提示 / 时间待定 / 已结束；不发请求、不写缓存），深链 `bugaoshan://open/exam_plan` 直达

### 课表页（`Features/Course/`）

- 2026-10-23 用户要求「沿用当前课表的 UI 设计，优化各种 UI 交互」：视觉不变（页内玻璃圆钮顶栏 + 横向翻周网格 + 课程卡），改的是交互。排课计算在 `CourseScheduleLogic.swift`（时段、开学日平移、`attendance` 上课进度、`sharesSlot`、`weekDescription`/`slotDescription`），单测 `CourseScheduleLogicTests`
- **课表以看为主**（2026-10-23 用户拍板：课程几乎都来自教务在线导入，很少手动增删改）：网格只有「点课程卡看详情」一种交互，编辑/删除/创建副本都放在详情 sheet 里。**被否决**：点空白格选中出「＋」、再点一次在该格新建课程（同 Flutter 版，用户嫌「这么便携的加课方式容易误触」），以及长按课程卡弹出编辑/创建副本/删除菜单——不要再加回这类网格上的快捷增删改。某周没有课时网格中央写「第 N 周没有课」，课表里一门课都没有时写「课表里还没有课程」（不拦截翻页手势）。课程卡课名/教师同主页去噪（`homeDisplayName`/`homeDisplayTeacher`），课序号只在详情里单列
- 顶栏：标题菜单 = 回到本周（已在本周时置灰）/ 选择周次（Picker 子菜单，本周标「· 本周」，假期多一项放假中）/ 切换课表 / 管理课表；「…」= 导入、导出、添加课程 | 随机配色、课程样式（sheet 直达，原先只能去我的 → 设置）| 课表设置、管理课表。**顶栏没有「＋」按钮**（用户要求挪进「…」，理由同上：一点就加课太便捷）；右侧只剩「…」，垫了一个等大的隐形按钮与左侧两个翻周钮对称，标题才居中。副标题看别的周时日期不带星期（「10月23日 · 当前第 8 周」），原来被两侧按钮挤成省略号
- 课程详情 sheet（medium/large）：页眉课程色竖条 + 课名 + 课序号 → 周次（共 N 次 · 还剩 M 次）→ 星期 · 节次 + 起止时刻 → 下次上课（今天/明天/日期 + 节次表 24 小时制时刻，「第 N 周 · 几天后」；正在上 →「还剩 N 分钟下课」）→ 全部教师（去「*」）→ 地点 →「同一时间的其他课程」（同一天节次重叠的课：不同周段、非本周半透明卡叠在一处时下面那张点不到），点按就地切换。工具栏「…」= 创建副本 / 删除（同名课程还有别的时段时说明只删这一条），「编辑」。时刻不用 `Date.FormatStyle` 的 hour/minute：设备是 12 小时制时会显示「下午1:50」，与网格节次列的「13:50」不一致
- 课程编辑：草稿式取消/保存（`DraftEditorChrome`，与校园跑编辑表单共用，`App/DraftEditorChrome.swift`）。结束周/结束节只列合法范围——改开始周把结束周推到不早于它，改开始节整段平移并钳在时段末，同一次赋值，菜单 Picker 不会出现非法选中值（旧版开始周调到结束周之后，结束周选择器变空）。跨时段、时间冲突（「与「X」时间冲突」，本地按 `Course.conflicts` 判、排除自身）、所选周次里没有单/双周都在页脚实时提示并禁用保存，不再是点保存后才在页底报错。新建时名称与已有课程相同 → 用它的颜色（同名同色，手动选过色后不再自动换）；副本名称不加「（副本）」（副本就是同一门课的另一个时段，同名才同色）。新建时只动了周次/时间、没填任何文字不算修改，取消不确认
- 修掉的 bug：旧版跨时段校验要求下午课从第 5 节、晚上课从第 10 节开始，8-9 节这类课新建/编辑保存都报「不能跨时段」（Flutter 原逻辑是时段内任意起止，现为 `ScheduleConfig.fitsInOnePeriod`）；`DatabaseService.hasConflict` 把 excludeId 与传入课程的 id 比较，编辑模式恰好相等，永远判不出冲突
- 显示周末：添加/编辑/导入出现周六日的课而没开「显示周末」时自动打开（`AppConfig.revealWeekend`），否则刚添加的课在网格里「消失」；只在这些动作时触发，用户之后手动关掉不会被再打开
- 课表设置 `ScheduleSettingsPage`（「…」→ 课表设置；管理页每行 ⓘ；新建课表后自动打开）：名称、开学日期、当前周（按整周平移开学日期，开学日的星期不变，`semesterStart(placing:inWeek:)`）、总周数（下限 = 已有课程排到的最后一周）、各节上下课时间（4-5-3 课表可选江安 / 望江、华西预设；改上课时间下课随之平移）。草稿式保存。**不提供改上午/下午/晚上的节数**：课程按绝对节号存储，改节数会让已有课程整体错位。Swift 版此前没有这个页面，新建课表的开学日期只能是创建当天
- 管理页：左滑删除要确认（按钮不用 destructive 角色：带这个角色时系统在确认前就把行划走），行尾 ⓘ 打开该课表的设置
- **横向翻周不用 `TabView(.page)`**（2026-10-23 用户反馈「滑起来卡卡的」）：Time Profiler 实测它在某页滑入视野时才给那一页排版，一页二三十张课程卡的中文断行（CoreText + ICU 分词）十几到几十毫秒，全落在滑动途中；页码一变还会把已建的几页整体重算。现为 `CourseWeekPager`（分页 ScrollView + 非惰性 HStack）：只建当前页 ±2 页，其余为同尺寸空白占位；**滑动途中不改任何视图状态**（可见页记在引用类型 `ScrollTracker` 里），停稳（`onScrollPhaseChange` 为 idle）后才提交页码——顶栏标题/日期因此在页面停稳时才更新——并逐帧补建一页；首次出现只建当前页。连续快速翻页一直没停下时才在越过一半时补建前方那一页。按钮翻相邻页带动画，跨多页跳转（选择周次/回到本周/切换课表）直接定位。周页 `CourseWeekPage`/`CourseGridDayColumns` 是 Equatable（略过点按闭包）并 `.equatable()`，否则闭包每次都是新的、页码一变已建页全部重算；只有停着的那一页 `allowsHitTesting`（按下时 SwiftUI 为所有可点视图更新响应链，五页一百多个按钮每次按下多十几毫秒）。课程卡文字不要再套「色条 + VStack」的 HStack 或每行 `frame(maxWidth: .infinity)`：布局时每行文字会按宽 0 / 无限宽各量一遍；色条画在背景里。网格线用三个 Shape 画（`CourseGridLines`），不要回到每格一个 Rectangle + overlay。今天所在周才挂 `TimelineView(.everyMinute)`。复测方法：DEBUG 里临时加 CADisplayLink 帧间隔探针（> 1.5 帧打印）+ 启动参数驱动的程序化翻页，`simctl launch --console-pty` 读输出；`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun xctrace record --template 'Time Profiler' --device <UDID> --attach <pid>` 后 `xctrace export` 按主线程忙碌段归因。`DeviceInteraction*` 注入触摸本身会在按下时制造 35–50ms 卡顿（在「我的」页同样出现），别把它算到课表头上

### 课表配色（`Core/Models/CourseColorPalette.swift`）

- 2026-10-16 用户要求「增加课表课程的随机颜色种类，做到不重复」：旧版按 Material 16 色顺序轮转，17 门课就从头撞色（实测两门课同为红色），红/深橙、蓝/浅蓝、橙/琥珀这类邻色在 0.28 透明度的浅色卡底上也几乎分不出。现色板 30 色 = OKLCH 三圈明度（0.77 / 0.66 / 0.55）× 每圈 10 个色相，色相按 OKLab 弧长等分（等角度会在色域窄的青色区挤在一起），任意两色 OKLab 距离 ≥ 0.071；改色板必须跑 `CourseColorPaletteTests`（两两距离下限）
- 教务导入、新建课程、课表页「… → 随机配色」统一走 `CourseColorAssigner`：同名课程（同一门课的多个时段）同色，不同课程不重复；在「离已用颜色最远」的候选（≥ 最远者 80%）里随机取，所以课少时色相拉得开（8 门课最近两色距离中位数 0.136，纯随机 0.084）；色板用完后在色板外随机生成补足，仍不重复。「随机配色」整表重配、会覆盖手动选色，有二次确认
- 编辑页色块按色相排列；原课程颜色不在色板里（旧配色、分享导入）时额外放在最前以显示选中。新建课程的默认色在 `CourseEditPage.init` 里用 `State(initialValue:)` 定下：实测新建模式在 onAppear 里赋值时色板不显示选中圈（编辑模式在 onAppear 里赋值却正常，原因未明）

### 教室查询（`Features/Campus/Classroom/`）

- 2026-10-23 用户反馈「点好多下才能到想查的教室，返回要返回好多层」后重做导航。旧版照搬 Flutter 三级下钻：校区 → 教学楼 → 教室列表 → 详情，四层 push。现在是**选楼页 `ClassroomPage` → push 教室列表页 `ClassroomRoomsPage` → 教室详情全高 sheet**：选楼页顶部校区分段 + 该校区的楼列表（望江一个校区就约 50 栋楼，几个校区铺在一个列表里要滚很久）；详情 sheet 直接全高弹出（用户要求，节次状态排在属性前面）。进来点一次楼就看到教室，返回两次离开——用户认可「两次点击和返回」。日期、排序、空闲时段的状态放在选楼页（Binding 传给教室列表页），返回换一栋楼时保持不变。**被否决**：单页就地把楼列表换成教室列表 + 导航标题菜单（`toolbarTitleMenu`）换楼——用户要求删掉标题菜单、从教室列表返回到选楼页；详情 medium/large 半高弹出
- 用户从改进方案里只选了「压平层级」与「排序/筛选」，**没选**「记住上次的楼 / 按课表推断所在楼」，不要自行加回。校区分段**江安排第一、默认江安**（用户要求），其余按教务索引顺序（`orderedCampuses`）
- 看教室时**列表上方没有任何控件栏**：日期、排序、空闲时段全在导航栏右上角的「筛选」图标菜单里（同综测页：有改动——非今天、非默认排序或有筛选——时图标变实心，菜单末尾「恢复默认」）。日期分区：今天 / 明天（副标题带日期）/ 其他日期…（medium sheet 里的 graphical DatePicker，点一天即生效收起，范围过去 7 天 ~ 未来 30 天）；排序收成子菜单（行上显示当前排序）。当前状态写在列表分区标题里（「10月28日 周三 · 第 9 教学周 · 现在空闲 · 按能空多久 · 30 间教室」，今天不写日期）。**被否决**（2026-10-23 用户逐步否掉）：① 日期 + 「↑↓ 教室号」文字胶囊排序按钮一行、下面一排节次胶囊——「太拥挤」，且那个文字胶囊（`.bordered` 的 Menu）在菜单展开/收起的玻璃变形里会先缩小、偏到一边再弹回（「左右错位」，录屏逐帧确认；导航栏图标圆钮没有这个问题）；② 顶栏只剩左边一个日期、右边空着——「好蠢」
- 列表**默认按教室号从小到大、不分组**（用户拍板，否决了按「现在空闲 / 现在占用」默认分两组）。排序：教室号 / 能空多久 / 空闲最多 / 座位最多，逻辑在 `ClassroomListLogic`（单测 `ClassroomListLogicTests`）。「能空多久」从参考节次（今天上课时段内取当前节次，课间取下一节，第一节前按第 1 节）起算连续空闲多久，现在被占用的按多久后空出排在后面；别的日期、今天课后退回教室号（菜单里置灰）。今天的行尾提示「空到 HH:mm（下一次占用的上课时刻）/ 之后都空闲 / HH:mm 后空闲 / 今天不再空闲」
- 空闲时段：不限 / 现在 / 自定义…（滚轮 sheet），只列所选节次全部空闲的教室。上午/下午/晚上三档被用户删掉，不要加回。去掉了 Flutter 的「空闲筛选仅对当天生效」：实测 jasInfo 按 searchDate 返回那一天的占用（同一栋楼周五、周一下午的空闲教室数不同），只有「现在」限今天
- 换楼/换日期且未命中缓存时，`ClassroomStore` 清掉上一个查询的结果、显示加载（`resultKey`），否则新楼名下会先显示上一栋楼的教室；同一查询的刷新失败仍保留旧数据

### 计划完成度（`Features/Academic/PlanCompletionPage.swift`）

- 2026-10-17 用户反馈「要点好多下才能看到一些情况，交互太烦」后重做。**被否决**：逐级 push（根模块 → 「必修」组 → 课程，看完一个模块要连退两层）。现为一页看全：总进度（计入学分 / 各模块最低学分合计 + 还差 / 完成模块 / 通过课程）→「未完成 · N」「已完成 · N」两个分区 → 模块行直接给学分进度、「还差 X 学分 · 已过 N 门」（一门没过时写「共 N 门」，有挂科红字「未及格 N 门」）→ 点整行就地展开课程；导航栏「全部展开/收起」一次看全部课程；`.searchable` 按课名/课程号跨模块搜课，结果行前置所属模块
- 真实树形态（2026-10 网安方案实测）：根级混着课程组 002（通用英语、美育等，直接挂课程或无课程）与大类 001；大类下通常只有一个与父级数字完全相同的「必修」/「选修」组再挂课程，另有「选修(最低修读学分:0)」这种无子节点的空组。`PlanOutline` 展开时跳过唯一的中间层、丢掉 0 学分空组，确有多个子组才出小标题（单测 `PlanCompletionTests` 覆盖）。课程节点 `sfwc` 恒为否、`yxxf/zsxf` 为空，通过与否只能看 rawName 图标（`fa-smile-o green` 通过 / `fa-meh-o light-grey` 未修）；课程名后的学期是培养方案的**计划学期**，不是实际修读学期（已过课程的成绩日期可早于它），不要据此推断「在修」
- 摘要「计入学分」= 各根模块 min(已获, 最低) 之和：某模块超出的学分不抵别的模块缺口，所以「还差」= 各模块缺口之和，与「合计 − 计入」一致
- 展开不用系统 `DisclosureGroup`：它只给可展开行加箭头，可展开与不可展开（美育等）行的学分、进度条右端对不齐。现为 Button 行 + 自绘箭头列（不可展开行隐藏占位），Button 内文字显式 `Color.primary/secondary`；课程行按模块图标列宽缩进，课程号放不下就省掉（`ViewThatFits`），不截断学期

### 第二课堂（`Features/Campus/Ccyl/`）

- 2026-10-22 用户要求「优化二课页的所有 UI」后重做（`CcylPages` 外壳与列表 tab、`CcylDetailPages` 两个详情、`CcylCreditPage` 成绩单、`CcylComponents` 共用组件；展示口径在 `CcylModels` 末尾，单测 `CcylDisplayTests`）。旧版问题：系列状态把「可预约」误标「已结束」、系列下未开始的活动也标「已结束」，成绩单学时统计只算第一页 10 条，已报名列表无序、每行都挂「已结束」，「已预约」为空时整页白底无提示，长描述把系列下的活动挤到页底
- 外壳：未绑定时页内一步「绑定第二课堂」（授权码由统一认证登录态后台换取，原先多一个 sheet 和「打开统一认证授权页」按钮，实际不打开网页）。tab 为 活动 / 已报名 / 已预约 / 成绩单（原「活动搜索 / 我参与的活动 / 预约的活动」过长）。已报名与成绩单交叉引用，数据放页面级 `CcylStore`；成绩单的「选择」挂在页面 toolbar（tab 内容的导航偏好传不到外层导航栏）
- 活动 tab：顶栏 = 搜索框 + 玻璃圆形筛选菜单（五育 / 能力类型 / 级别 / 排序，取值同 H5 活动库）+ 状态分段（全部 / 报名中 / 进行中，服务端筛选）。系列行 = 五育图标块（德旗、智灯泡、体跑步、美调色板、劳锤子，各一色）+ 名称 + 主办方·级别 + 五育·「★ N」·学时；只标「进行中/已预约」，不标默认态。列表星级用紧凑「★ N」，五颗星只在详情页。滚到底自动翻页
- 已报名 tab：自动签到开关（两行文字，页脚写明只在 App 打开时运行）→ 进行中 / 即将开始 / 已结束三组（`CcylSessionOrder`：未结束按开始正序，已结束倒序）。活动行 = 主页同款日期块（按阶段着色，已结束灰）+ 名称 + 星期与时段 + 去掉「四川省成都市XX区」的地点 + 签到要求/本机签到结果 +「学时已发放」（成绩单里有这场活动的 C0 记录）。已结束分区内不再逐行标「已结束」；不推断「漏签」（可能在官方小程序签过）
- 活动详情：海报（H5 同款头图；比例不一，完整显示 + 同图模糊铺底，点开看原图，加载失败整块隐去）→ 标题 + 阶段/已报名/级别/五育徽标 → 学时 | 星级 | 名额 三栏 →「时间地点」（「10月25日 周日 18:30–23:00」，地点点按用苹果地图打开，坐标是 gcj02、国内苹果地图同坐标系）→ 签到区 →「活动信息」（电话可拨）→ 可展开的活动介绍。底栏按 H5 规则（未报名且 A03，或 A04 且在报名期内）：可报名「报名」，报名期外为不可点的「X 开始报名 / 报名已截止」，已报名或已结束不占底栏；取消报名仍在列表末尾 + 二次确认（同前）。**未报名时不显示两列签到区**（服务端必拒），改为「时间地点」里一行「签到要求」；已报名或本机签过才显示两列签到区（布局同前）
- 系列详情：头部（五育图标 + 名称 + 主办方·级别）+ 学时 | 星级 | 活动场数 →「活动安排」排在介绍之前 → 介绍 → 系列信息（负责人、指导老师电话可拨）。「预约」= 本系列发布新活动时通知（H5 只在系列还没有活动时显示「我要预约」）：没有活动时是底部通栏主操作；已有活动时退到末尾一行「预约本系列」；已预约为末尾红字「取消预约」+ 二次确认（撤销型操作不占底栏）
- 成绩单：「已获学时」大数字 + 记录数 → 能力类型 4 列网格（字典拉到时列全部 11 类，没学时的淡显，同综测五育统计）→ 按学年分组（9 月起算，分区标题带该学年学时）→ 行尾绿色「+N」。只统计 C0（发放）。多选：导航栏「选择」→ 每行尾的「+N」原地换成勾选圈（不用系统编辑态，见「SwiftUI / iOS 27 实测坑」），tab bar 上方浮出「全选 / 导出 N 条到邮箱」。导出是**铺满宽度的 large sheet**（2026-10-23 用户拍板，半屏浮动 sheet 会从左往右漂，见「SwiftUI / iOS 27 实测坑」）：接收邮箱（记住上次输入，没填过时自动弹键盘，一滚动就收起）→「导出内容」记录数 | 学时 | 能力类型三栏 + 按能力类型分项 →「记录」列出所选记录（带年份的日期、行尾「+N」）；用户要求大弹窗里加上要发送内容的概览，免得显得空。sheet 与结果提示挂在 `CcylPage`，状态在 `CcylStore`。2026-10-23 用户反馈连点「选择」时下方「各种闪烁和跳跃」，录屏逐帧查出四处并已修（录法：`simctl io recordVideo` + ffmpeg 按 30fps 拆帧拼图、相邻帧灰度差找突变帧）

### 原生化 ≠ 全部塞进列表

用户要原生控件、符合 HIG，但信息密度与扫读效率优先。被否决过：成绩统计改成 LabeledContent 逐行、签到/签退拆两行按钮、校历换系统 UICalendarView、同一分区叠两个分段控件。

- 多个并列数字 → Grid/HStack 大数字 + caption 标签（与「我的」页统计行同一视觉语言）
- 成对操作 → 同一行并排按钮；主操作 → 底部 `.safeAreaBar(edge: .bottom)` 通栏玻璃按钮
- 撤销型操作（如取消报名）不占底部通栏：2026-10-17 用户反馈二课活动详情的红色「取消报名」通栏紧贴签到/签退按钮、容易误触。现为已报名时底栏不显示、标题旁「已报名」徽标，列表末尾单独分区一行红字「取消报名」+ 从该行弹出的二次确认；活动已结束（按 endTime）不再提供取消（同综测活动详情）。签到/签退区为两列：状态（图标圆底 + 「已签到 HH:mm / 未签到」）在上、浅色 `.bordered` 胶囊按钮在下，不再用实心绿/橙按钮 + 单独「状态」行
- 分段控件/筛选条 → 顶部 safeAreaBar，不放 `ToolbarItem(.principal)`；年份/学期切换 → `toolbarTitleMenu`
- 次要维度收进分区标题行的 `.pickerStyle(.menu)`；自定义日期范围用系统「开始/结束」两行 DatePicker，不要并排大号日期胶囊
- **电费页照明/空调不用菜单切换**（2026-10-22 用户反馈标题行菜单「展开选择有点繁琐」，且从主页空调卡等入口进来默认总是照明）：顶部两张余额卡兼作类型切换——白卡直接放在页面底上（同主页余额卡：图标圆底 + 类型名、¥ 圆体大数字、单价，`listRowBackground(.clear)`），选中只做小面积强调：图标圆底实心白字、类型名着色，未选中为浅色圆底、灰字（**被否决**：分区白底里再套两张卡、选中卡铺类型色浅底 + 描边——「这个大框太丑了」）；点未选中的只切换（没有读数时顺带重试），点已选中的重新查询；下方分区标题随之为「照明余额趋势 / 空调余额趋势」，趋势线用类型色（照明橙、空调蓝）。入口带类型：主页空调卡箭头、深链 `?type=2`（中尺寸电费小组件的空调列、锁屏圆形显示空调时）直接展示空调，不带类型的入口（校园页、dock、守护页）默认照明。不要再在趋势分区里加类型分段控件（与时间范围叠成两个分段控件，被否决过）
- **电费页进页不切整页加载态**（2026-10-26 用户反馈进页先出「模板页」、再白底「查询中…」、再完整界面，加载快时闪两下）：旧版余额卡先显示「—」（在等守护同步，查询还没开始），查询一开始整页换成白底 `ProgressView`，读数回来再换回列表。现在页面结构从推入起固定：趋势图与采样记录首帧即有本地历史（同步读，见「导航栏按钮在推入/返回转场中保持稳定」），余额卡没有读数时显示与读数同形的占位条（数字 + 单价行，`.redacted`），读数回来淡入、卡片不变高，失败才换「查询失败」。不要加回整页加载态
- 趋势折线图纵轴贴合数据（不从 0 起），只留水平网格
- 图表切换时间范围/类型时，坐标域与数据必须同一帧更新：历史一次读全、内存按范围筛选（见 `BalanceQueryPage` / `BalanceTrendMath.records`）。按范围 `onChange` 异步重读库会先按新坐标域画旧数据、回读后再跳一次（电费趋势图曾因此「抽搐」）；空态占位与图表同高、统计行常驻，避免分区高度随范围跳动
- 电费趋势图画所选范围内**全部采样**，不做日聚合（用户拍板；Flutter 版「每日取最后一条」已废弃——接入守护后每小时一条采样，日聚合会丢掉日内用电与充值时刻）。但折线顶点要先过 `BalanceTrendMath.plotPoints` 压掉余额未变的平台中段：学校按整度电分批扣费，用电少时几天才扣一次，逐点连线会画成「长平台 + 一小时内垂直断崖」（用户反馈过）；压缩后下跌从平台起点斜连到扣费点，充值保留平台终点、跳变仍在真实时刻，每次采样都有变化时原样保留。拖动读数也吸附这些顶点（选中圆点落在线上），采样记录列表与期间用量仍用全量采样。量级数千点，必须用矢量化 `LinePlot`/`AreaPlot`，不要回退成 `ForEach` 逐点 Mark（拖动读数会卡）；`AreaPlot` 只有 keyPath 投影、没法传常量下界，所以面积从 0 起、靠 `chartPlotStyle { $0.clipped() }` 裁掉纵轴下界以下部分，渐变用 `.alignsMarkStylesWithPlotArea()` 对齐绘图区；拖动读数用 `BalanceTrendMath.nearest` 二分查找。「期间用量/电费」= 相邻采样降幅累加（`BalanceTrendMath.consumption`，充值区间不计），不用首尾差值——后者遇到期间充值只能显示「—」；余额不变时显示 0，不足 2 条采样才显示「—」
- 并排的余额/统计大数字可点击单独刷新（同「我的」页标签行；电费页两张余额卡兼作类型切换，点已选中的才刷新，见上条）：`.buttonStyle(.plain)` 让同一行多个按钮各自响应，刷新中数字 `.refreshPlaceholder(…)` 占位（下拉刷新时不占位），失败保留旧值并提示

### 列表页骨架（`App/ListPageSupport.swift`）

- **顶部控件栏用 `.pinnedTopBar { … }`**（原生 safeAreaBar，内容滚入呈系统毛玻璃——用户明确要这个效果），**下拉刷新用 `.listRefreshable` 代替 `.refreshable`**。原因：iOS 27 下 List 默认登记为导航栏内容滚动视图，刷新控件由导航栏托管，转圈压在控件上、下拉把控件一起推下、刷新后列表永久上移。被否决的替代：控件放 List 首行（会随下拉被拉下来）、VStack 把控件放列表外（没有毛玻璃）、`ToolbarItem(.subtitle)`（标题被挤小）
- **页面一律不直接用 `.refreshable`**：列表页 `.listRefreshable`，其余（主页 ScrollView、tab 根页面、Form 页）`.pageRefreshable`（单测 `PullToRefreshUsageTests` R1 拦截）。2026-10-22 用户反馈「长时间加载时内容下拉后已弹回、转圈还没消失、和内容重叠」+ 背景闪烁：实测系统 refreshable 的任务会被页面重绘**取消**（刷新一开始改 isLoading、读库回写、占位条……主页下拉 60ms 即被取消），网络请求随之以「已取消」失败、刷新控件提前收起，内容弹回时转圈还在淡出；数据其实没刷新（「我的」页常驻「刷新失败，展示的是缓存数据」即由此而来），占位条/错误态一闪而过。两个修饰符把动作放进非结构化 Task 并 await 其 value（取消不传给非结构化 Task），刷新控件转到数据真正回来。复现方法：临时在 `CookieClient.send` / `URLSessionTransport.request` 开头加 `Task.sleep` 模拟慢网，`simctl io recordVideo` 录屏逐帧看；只在刷新闭包开头 sleep 复现不出来（取消发生在动作改状态之后）
- **下拉刷新期间不出现第二个转圈、不把内容换掉**：刷新修饰符注入 `isPullRefreshing`，`ListStateOverlay` 据此隐去加载态（覆盖层须挂在刷新修饰符**之前**/内侧，否则读不到，R2 拦截），自绘覆盖层用 `PullRefreshReader { pulling in … }` 包一层，数字占位用 `.refreshPlaceholder(_:)` 代替 `.redacted`（点数字单独刷新、首次加载照常占位）。刷新不先清空旧数据（体测曾先清空成绩，整页闪成「查询中…」叠在刷新控件下），刷新失败也保留旧数据（成绩页曾整页换成错误页）；不要把 List 放在 `Group` 分支里随加载态整体替换（校园网设备页曾切到白底加载页，刷新控件随之消失）；工具栏按钮的转圈只表示提交，不复用加载态（报修页「提交」曾在下拉刷新时也变成转圈）
- 加载/错误/空态：单一稳定 List + `.overlay { ListStateOverlay(…) }`，不要在 Group 里切换整个视图（会重建导航栏，按钮/分段动画被截断）
- iOS 27 空 List 不画 insetGrouped 灰底：状态覆盖层自带 `.stateOverlayBackground()`，且只能挂在「确实在显示」的分支上——对可空内容整体加 frame/background 会渲染整页底色、盖住列表
- **所有非列表状态（加载/失败/空态/未登录）都要铺分组底色**（2026-10-26 用户反馈体测等页「刚开始加载时纯白然后加载实际页面，加载快时不适的闪烁」）：空 List 画的是**白底**而不是透明——在 List 背后垫 `.background(systemGroupedBackground)` 透不出来（实测），所以底色只能放在覆盖层/分支视图上。漏铺时推入转场整页白、数据回来才变灰，加载越快越像闪屏。2026-10-26 修过：体测、考表（自绘覆盖层漏了底色）、第二课堂（绑定检查 `ccylBound == nil` 的白底转圈，转场中 await 约 0.25 秒；现为与活动 tab 同样的灰底「加载中…」）、报修工单详情 / 办事大厅表单 / 我的申请（Group 切换的白底加载页）。担心带底色的覆盖层挡住下拉不必：空 List 本来就拉不动（透明覆盖层下实测同样无反应）
- **首帧就是加载态**：`isLoading` 初值为 false、`.task` 里才置 true 的页面，推入的头几帧会先显示空态/失败态（`.task` 先 await 登录态或别的请求时更长），再跳成加载中。初值写 true，或按「尚未加载完且没出错」判加载中（体测 `isScoreLoading`、校园网设备、报修工单详情、我的申请）。办事大厅表单页曾把「没在加载且没有表单」当失败：`.task` 先 await 地区列表才开始加载表单，推入后先闪「表单加载失败」，现在只在 `loadSchema` 确实失败后显示
- 排查方法：深链 `bugaoshan://open/<Dock id>` 推入（先 `open/campus` 收起）+ `simctl io recordVideo`，ffmpeg 按 `-fps_mode passthrough` 拆帧（录屏是变帧率，只在画面变化时出帧），逐帧取右缘竖条均色分类白 (≥250) / 分组灰 (≈239,239,243)；推入中右缘是新页面中段，有行时会扫到白色卡片，所以只看持续的白底段。志愿四川是网页加载，白底属正常；校历本身就是白底设计
- 分段切换两个不同视图时外层用 `ZStack` 而非 `Group`（Group 会把 safeAreaBar 分发到各分支，分段控件随分支重建、动画被截断）；更好的做法是共用一个 Form/List 按 tab 换分区，各 tab 状态由页面持有的 ObservableObject 保存（参考宿舍报修页）

### 守护设置页（`Features/Profile/GuardianSettingsPage.swift` / `ElectricityGuardianPage.swift`）

- 2026-10-17 用户要求：守护已不止电费一种，设置里配置服务器的入口叫**「守护」**（图标 `shield.lefthalf.filled`），不再叫「电费守护」。「守护」页只管服务器这一层：未连接 = 介绍（各守护功能行 + 密码加密说明）+ 服务器地址 + 当前统一认证账号（本机保存了同学号密码时免输，否则或保存的密码被拒时显示密码框）+ 底部通栏「连接并验证」，被动断开（旧令牌作废/到期/被吊销）时分区首行橙色提示原因；已连接 = 连接状态卡（已连接/正在连接/无法连接；下方地址、学号各占一行并带小图标——挤在一行时地址被中间截断读不出域名，用户反馈过）→「守护功能」→「通知」（进入通知页，行尾显示 Bark 已配置/未配置/服务器需更新）→「服务器」（已连接设备、断开连接、删除服务器上的全部数据，二次确认）。连接协议与客户端行为（续期、401、退出登录/换学号自动断开）见 `docs/guardian-auth.md`「客户端实现」
- 「守护功能」每项一行：图标块复用 `DockItemIcon`（电费守护借 `balance_query`、校园跑借 `chingao` 的图标与色）+ 名称 + 第二行状态色点与摘要（电费「运行中 · 最近采样 N 分钟前」等，校园跑「定时已开启 · 下次 …」「正在跑步 · 预计 … 提交」「服务器版本过旧，需更新镜像」），点按进入各自页面。摘要口径与功能页头部一致：电费用 `ElectricityGuardHealth`，校园跑用 `ChingaoOverview`（页面里另持一个 `ChingaoModel.live` 只调 `refresh()`，并传给「校园跑设置」页共用，保存后摘要即更新）。守护页的功能行进的是**配置页**（电费守护 `ElectricityGuardianPage`、校园跑设置 `ChingaoGuardianPage`），不是校园页里的使用页（见「校园跑」小节）。`.task` 在每次回到本页时重拉，所以从功能页返回摘要即更新。**新增守护类型**：在 `featuresSection` 加一行、介绍区加一行；它的提醒在服务端 `notify.Category` 加类别、通知页加开关（见下方「通知（Bark）」）
- 通知（Bark）与服务器断开/删除是服务器级的（电费、上课、综测、校园跑的提醒都由同一服务器经同一份 Bark 配置推送），放「守护」页，不放进某个功能页；「电费守护」子页只留概览（健康度 + 最近采样/阈值/周期）→「统一认证」（账号 + 改密码后「更新密码」= 用新密码重新握手，服务器随之吊销其他设备；没有单独的「上传凭据」，密码随连接握手上传）→「房间与提醒」
- `AppEnvironment` 不转发 `guardian` 的 `objectWillChange`：页面经 `environment.guardian` 读状态不会随之刷新（旧电费守护页的 10 秒延迟刷新因此不上屏）。守护相关页面一律用「外层取 environment → 内层 `@ObservedObject var guardian`」的写法（同 `ChingaoPage`）

### 通知（Bark，`Features/Profile/GuardianNotificationsPage.swift`）

- 2026-10-22 用户要求「不要本地通知，全部使用 Bark 通知」，并增加上课前提醒、综测新活动、综测签到签退、校园跑相关提醒。**App 不发本地通知、不注册 APNs**（`UNUserNotificationCenter`、AppDelegate、`/v1/devices/apns` 均已删除），全部提醒由守护服务器经用户自己的 Bark 推送；协议、类别与各提醒的触发规则见 `docs/guardian-notify.md`
- 「守护 → 通知」页：推送方式（Bark 子页，行尾显示服务器域名或「未配置」；未配置时同分区橙色提示；最近一次投递失败红字）→ 电费守护（余额不足 / 守护异常）→ 课程（上课提醒 + 提前时间 Picker + 下一次提醒 + 立即同步课表，页脚写服务器上的节数与上次同步）→ 综测（新活动 / 签到签退 / 自动报名 + 查询间隔 Picker + 上次查询、下次查询、下一签到时段、「待自动报名 N 个」与最早开始报名时刻，查询失败红字）→ 校园跑。开关两行文字（标题 + 触发说明），**即改即存**（整体 PUT，乐观更新，失败回滚并弹「保存失败」；只采用最后一次保存的回包，快速连点不会被先发的请求覆盖）
- Bark 子页：「Device Key」「服务器」两行带标签的输入框（服务器留空 = 官方 api.day.app，缺协议头补 https://）。**粘贴整条推送地址**（一次变化多个字符）时自动拆出服务器与 Key；逐字输入网址时中途就能解析出半截 Key（实测把 Key 截成「Ab」），所以手输的网址在回车/保存时才拆。底部通栏「保存并发送测试通知」：先用草稿发测试通知（Key 无效时服务器报错、不保存），通过后才保存。页脚说明里**不要写示例网址**——Text 的 Markdown 会把它渲染成可点的绿色链接
- 上课提醒的课程由 App 上传（`CourseReminderPlanner` 逐日取 `HomeSchedule.entries`，与主页同一口径），服务器只按绝对时刻推送，不重复实现教学周算法；上传时机与去重（输入指纹，12 小时兜底）见 `docs/guardian-notify.md`
- 开发者页「推送测试」（`GuardianPushTestPage`，用户要求）：逐类或「全部发送」，服务器用正式提醒的同一文案模板生成示例（标题带「【测试】」），类别列表两侧一致（`api.TestKinds` ↔ `NotifyTestKind`，单测核对）。**新增提醒类别时**：服务端加 `notify.Category`、`styles`（分组/级别/跳转）、`Settings.Categories` 字段与 `TestKinds` 示例；App 加 `NotifySettings.Categories` 字段、通知页开关、`NotifyTestKind` 与开发者页一行
- **综测查询间隔与自动报名（2026-11-04 用户要求）**：查询间隔可选 1/2/3/5/10/15/20/30 分钟、1/2 小时（都整除一天），服务器在间隔整点之后 2~3 秒查询（活动多在整点开放报名）；「自动报名」开关打开时先弹确认（从开关弹出，写明会替你报名、开启前已开放的活动不报），关闭不确认。字段 `qe_poll_minutes`/`qe_auto_apply` 在 Swift 里是可选值：旧服务器回包没有这两个键 → 不编码（服务端拒收未知字段）、不显示这两行、页脚保持「每 15 分钟」旧文案。自动报名结果的推送类别 `qe_apply` 没有单独开关，随自动报名开关。规则见 `docs/guardian-notify.md`「综测提醒」
- 验证：Debug 启动参数 `-NotifyMock unset|ready|apply|legacy`（`NotifyMockService`，内存数据、不连守护服务器，推送测试只模拟成功；apply = 每分钟查询 + 已开自动报名，legacy = 旧服务器没有间隔/自动报名字段）；「守护」页本身仍要真实连接才显示通知行。主模拟器未连接守护时（不要为验证去点「连接并验证」，会上传凭据），可临时写 `#Preview` 在闭包里 `UserDefaults.standard.set("apply", forKey: "NotifyMock")` 后构造 `GuardianNotificationsPage`；Form 异步加载，`defaultScrollAnchor(.bottom)`、`.fixedLayout` 加高都看不到下方分区，只能临时把要看的分区挪到最前，验完恢复、删预览文件。主模拟器连的线上服务器是旧镜像时，通知行显示「服务器需更新」、通知页提示更新镜像（App 的通知请求得到 404，无副作用）

### 校园跑（`Features/Campus/Chingao/`，创高守护前端）

- 入口：校园页「学业」分区的「校园跑」（DockItem `chingao`）。与电费守护共用守护服务器与设备连接凭证（`GuardianManager.chingaoClient`，超时 60 秒——上传账号、开始跑步、核对入库都要服务端同步走完创高上游请求）；未连接时页面引导到「守护」页连接（`GuardianSettingsPage(returnsAfterConnecting: true)`，连接成功自动返回校园跑），不另做连接表单。旧镜像没有 `/v1/chingao/*`（Go ServeMux 纯文本 404）映射为 `GuardianError.unsupported`，页面提示更新服务器镜像
- **两个入口两套界面**（2026-10-17 用户要求：「一个是前面的使用，一个是后面的服务器和基本信息配置」；此前校园页磁贴与守护页功能行都推同一个 `ChingaoPage`）：
  - 使用页 `ChingaoPage`（校园页磁贴 / dock 快捷入口）只放状态与操作，一屏放下：状态卡（进行中任务的进度/取消；就绪且无进行中任务时**卡内**「开始跑步」胶囊按钮 + 从按钮弹出的二次确认，写明场地/路线/时长；未完成设置时同位置「前往设置」；就绪态副标题是配置摘要「约 3.04 公里 · 场地」）→「记录」（最近一次、跑步任务、创高成绩）。右上角齿轮「校园跑设置」进配置页
  - 配置页 `ChingaoGuardianPage`「校园跑设置」（守护页「守护功能」→ 校园跑，或使用页齿轮）：「创高账号」（就地验证保存/更新密码，分区标题带完成徽标，同电费守护页的步骤写法）→「跑步」（「跑步配置」「定时」各开一个 sheet）→「清空创高数据」。不放状态卡和开始按钮，免得两页又长得一样。模型由调用方传入共用（守护页的摘要模型 / 使用页的页面模型），保存后上级页面立即回显
  - **用户否决过**：「开始跑步」放底部 safeAreaBar 通栏（「容易误触」）；场地/路线/参数/定时全部平铺在主页长表单 + 底部通栏在「保存配置/开始跑步」之间切换；两个入口共用同一个页面
- 编辑表单（`ChingaoEditors.swift`）：服务端 `PUT /config` 是整体替换，每个 sheet 从已保存配置复制草稿、只改自己负责的部分，工具栏「取消/保存」（无改动或 `blockingProblem` 非空时保存置灰）；有未保存修改时 `interactiveDismissDisabled`，「取消」先确认放弃。sheet 行在 Form 里是 Button，要手补 chevron；Button 里 `.primary/.secondary` 会解析成主题色，行内文字用 `Color.primary/secondary` 并自己处理禁用变灰（`ChingaoSettingRow`）。定时摘要「19:30 · 周一、周三和周五」时间在前，星期名要给 `BeijingTime.calendar` 补 locale（它没设 locale，`shortWeekdaySymbols` 会是英文）
- **定时随机波动（2026-10-22 用户要求「避免每天准确定点跑步不像人类」）**：`schedule.jitter_minutes`（0...60）让每天的开始时刻在设定时间前后各 N 分钟内均匀随机、精确到秒。服务端偏移 = HMAC(KEK 派生种子, 北京日期)，不持久化也能重启不变、`next_run_at` 提前给出准确时刻（已跑过的日子跳过）；只在计划时刻起一分钟内触发；`time ± N` 跨午夜被拒（App `blockingProblem` 同口径）。**兼容**：服务端回包里该键零值也不省略，App 解码为 `Int?`，nil = 旧服务端（DisallowUnknownFields 会拒收）→ 不编码、不显示「随机波动」行并提示更新镜像。编辑页「开始时间」下一行 Picker（不波动/±5…±60），首次开启定时默认 ±10；设置页摘要写成窗口「19:20–19:40 · 周一、周三和周五」（「19:30 ±10 分钟」太长，星期被挤成省略号）。`-ChingaoMock idle` 自带 ±10
- 配置编码只能含服务端已知字段（DisallowUnknownFields）：`options.coordinate_system` 由路线决定、填了会被拒，Swift 模型不编码它；关闭定时且没选星期时整体清空成零值（服务端对「部分填写」的定时报错），关闭但时间/星期齐全则保留以便下次打开
- **启动幂等键**：`POST /runs` 的 `Idempotency-Key` 只在「没拿到响应」（传输层错误）时保留并在重试时沿用（服务端同键返回原任务、不会再申请运动 ID）；拿到任何明确响应（含 202 的 failed 任务、409）即清除。202 也要看 `state`：准备阶段失败同样返回任务，弹「未能开始跑步」
- 本地提示与服务端同口径：`ChingaoEstimate` 移植自 `server/internal/chingao/track.go` 的 `targetSpeed` 与 `validate` 最不利里程估算（起步速度 ×(1−0.12·p^1.2)，夹在场地时速内各留 0.2），`ChingaoGeo.wgs84ToGCJ02` 与服务端逐式一致——**改服务端轨迹/坐标算法时同步这两处**；围栏外关键点只做提示，最终以服务端逐段校验为准
- **不画地图**（用户拍板：「没有地图 SDK 就不要凭空画个地图」，MapKit 路线/围栏预览与全屏地图已删除）。路线只用文字呈现：「2.03 公里 · 往返 · WGS-84 · 41 个点」+ 围栏检查结果行（关键点都在围栏内 / N 个点在围栏外）；路线按上传坐标系转 GCJ-02 后与 GCJ-02 围栏比较
- 无效原因：实测字段是 `isValidReason`（兼容 `inValidReason`），代码含义取 cg-api 附录 1–17；未收录的代码（如实测的 24）显示上游 `tip` + 「原因码 N」，不猜含义。`checkStatus` 见下条
- **审核状态（2026-10-22 用户反馈「提交成功」与「审核过」长得一样，只能看审核状态码区分）**：实测保存回包与刚入库时 `isValid=1/checkStatus=0/tip=提交成功，待审核`，审核通过后运动列表变为 `checkStatus=1/tip=有效，纳入考核的跑步次数1次 `（末尾带空格、字段可能是数字）；无效记录为 `isValid=-1/checkStatus=-2`。服务端任务状态仍是 `completed`，App 按 `ChingaoRecord.verdict` 细分：任务行/详情头「待审核」（橙色 clock，同 App Store「等待审核」惯例）/「审核通过」（绿色 checkmark）/「无效」，创高成绩徽标同口径（`.valid` 只用于未收录的审核状态码，这时详情页才显示「审核状态码」行）；上游 tip 在详情「说明」行原样展示。创高成绩列表上游按时间升序，界面改为最新在前（`ChingaoRecord.newestFirst`）。待审核的任务由服务端后台跟进，见服务端小节「审核跟进」
- 验证：Debug 启动参数 `-ChingaoMock setup|idle|running`（`ChingaoMockService`，内存数据、不连守护服务器、不发任何请求；idle 的跑步任务依次为待审核/无效/审核通过）截图各状态：`xcrun simctl launch booted io.github.ClapEcho233.BugaoshanSwift -ChingaoMock idle` → 校园 → 校园跑（配置页点右上角齿轮；守护页里的校园跑行也用模拟数据，但守护页本身仍要真实连接才显示功能行），验完不带参数重新启动。**界面验证不要用真实账号开始跑步或上传凭据**；真实联调需用户明确授权，既有单次测试授权均已执行完（见服务端小节）
- `Text(cond ? "甲" : "乙")` 会推断成 `String` 走 verbatim、不本地化（`TextFunnelLocalizationTests` 会拦）：写成 `cond ? Text("甲") : Text("乙")`

### 小组件（`CourseWidget/`）

- 2026-10-18 用户要求「完善，增加更多小组件」。原先只有移植自 Flutter 的单个课表组件（单文件约 1200 行、满屏调试 print），现拆成多文件、5 个组件（`WidgetBundle.swift`）：**今日课程**（kind 沿用 `CourseWidget`，已添加的不丢；小/中/大 + 锁屏矩形/单行/圆形）、**本周课表**（大/超大，周网格）、**考试倒计时**（小/中/大 + 锁屏三种）、**教学周**（小/中 + 锁屏三种，学期进度 + 最近校历事件）、**电费**（小/中 + 锁屏三种，中尺寸带近 7 天走势线与用量）。视觉沿用主页卡片语言（日期块、课程色竖条、照明橙/空调蓝、考试三天内橙色），强调色跟 App 主题色
- **数据只来自 App 写进 App Group 的本地数据，小组件不发网络请求**：课表与电费采样直读共享 SQLite（`WidgetDatabase` 只读）；考表、电费房间、校历（展开格式 JSON 文件）、主题色由 App 端 `WidgetUpdateService` 镜像，键名/文件名两侧各一份（小组件 `WidgetShared`，改一侧同步另一侧）。镜像时机：考表 `ExamScheduleStore` 的 `onChange`（AppEnvironment 注入；**测试构造不传**，否则单测会把假考表写进模拟器的共享容器）、房间 `RoomBinding.publishToWidgets`（电费页绑定/解绑）、校历与存量数据在 `bootstrap` 的 `publishWidgetData`、主题色在 RootView `WidgetBridge`。内容不变不重写（JSON `sortedKeys`），变了才 `reloadTimelines(ofKind:)`；电费落库（`ElectricitySampler`、守护 `syncSamples` 有新行）后刷新电费组件
- **校园卡/网费余额刻意不镜像**：`ProfileLabelsStore` 约定余额只驻内存、不落盘，所以电费组件只有照明/空调
- 学期外按**主页口径**（`HomeSchedule.status`/`entries`）：只在教学周 1...totalWeeks 内排课，学期前「未开学 · N 天开学」、学期后「放假中」；旧组件把周次钳到 [1, totalWeeks]，假期里会按第 1 周/末周显示不存在的课，已废弃。旧的「只有内置校历判断放假」从未生效过（`academic_calendar.json` 不在扩展 bundle 里），现改读 App 镜像的校历
- 时间线预排条目，不依赖系统刷新预算：今日课程/本周课表在今天每节课的上课、下课时刻各一条 + 零点（`.atEnd` 后重排）；考试为未来 7 个零点 + 开考/结束时刻；教学周为未来 3 个零点；电费每小时一条只为更新「更新于 N 小时前」（`RelativeDateTimeFormatter` 以**条目时刻**为基准算，WidgetKit 会提前渲染后续条目，不能用当前时间）。「近 7 天用电」与电费页同一窗口（含今天的 7 个北京日 + 相邻降幅累加 + 平台段压缩），实测两边同为 ¥24.45；滚动 168 小时会对不上
- 今日课程小/中尺寸是主页课程卡的「此刻 + 之后」（2026-10-18 用户反馈小尺寸「太拥挤，字都快到边框外面去了」）：病根是**溢出**——页眉 + 两张三行卡片 + 「还有 N 节课」约需 150pt，小尺寸边距内只有约 126pt（中尺寸约 123pt），超出后整体居中、文字被挤出边距。现为：页眉（小尺寸只写「周一 · 第8周 / 明天 · 第8周」）→ 接下来那节课（课名最多两行 + 时间 + 地点，上课中时间用课程色、下方 `ProgressView(timerInterval:)` 细进度条）→「之后」：小尺寸只写下一节一行，中尺寸右栏每节一行、最多 3 行 + 「还有 N 节课」。被否决：小尺寸列两张卡片。大尺寸仍是全天列表。明天模式只在页眉用橙色「明天」，课名不再整体染橙。**改小组件排版先按行高估算高度预算**，最坏情况（两行课名 + 上课中 + 多节课）用临时 `#Preview(as: .systemSmall) { … } timeline: { … }` 渲染核对（`RenderPreview` 前先 `StopProject`，验完删预览文件、`simctl --set previews shutdown`）
- 今日课程的三项偏好（课上完后显示明天，默认开 / 配色 / 排版）改为 `AppIntentConfiguration`，长按「编辑小组件」逐个配置。旧 App Group 键 `widget_show_tomorrow/color_style/density` 来自 Flutter，Swift 版 App 从未提供设置入口（`updatePreferences` 无调用方），已删除
- 点按跳转：`widgetURL(bugaoshan://open/<Dock id>)`（课表→`course`、考试→`exam_plan`、电费→`balance_query`、教学周→`academic_calendar`），Info.plist 登记了 `bugaoshan` scheme，RootView `onOpenURL` 经 `WidgetUpdateService.route(fromDeepLink:)` 写 `environment.pendingRoute`（`AppRoute` = Dock id + 页面参数），`MainTabView.open` 对根页面切 tab 并收起快捷入口页、对功能页推入（与 dock 快捷入口同一路径，`CampusPage.destination(for: AppRoute)`）。电费页深链可带 `?type=1|2`（BalanceType）：中尺寸电费小组件每列包一个 `Link` 打开对应类型，锁屏圆形按所显示的类型；小尺寸与锁屏矩形/单行不支持 Link，打开默认照明。Bark 通知（服务端 `notify.styles`）目前仍是不带类型的固定深链
- 小组件字符串目录（`CourseWidget/Localizable.xcstrings`）源语言已改为 zh-Hans、键为中文（同 App 目录）。**源语言也必须显式写 zh-Hans 值**（多参数键用位置说明符）：扩展的 `CFBundleDevelopmentRegion` 由生成的 Info.plist 按工程 `developmentRegion = en` 写死（在 `CourseWidget/Info.plist` 里改无效），只有 en 表时中文设备会被解析成英文；显式 zh-Hans 值才会生成 `zh-Hans.lproj`
- 模拟器验证：桌面长按空白进编辑态后，左上角按钮要带 ~0.2s 按压时长的 tap 才弹出「添加小组件」菜单（零时长 tap 没反应）；添加面板里的预览走 `getSnapshot`，已有真实数据时显示真实数据，适合逐个截图。锁屏组件在锁屏「自定义 → 添加小组件」里看，看完点「取消」不保存，不要改动用户模拟器的锁屏/墙纸

### 志愿四川（`Features/Campus/Zysc/`）

- 2026-11-04 用户要求「App 保存志愿四川登录信息（证件号 + 密码），打开时没登录或登录已过期就自动重新登录」。页面仍是 H5（`zysc.scyol.com/fzysc`，uni-app）+ `volunteer_sichuan.js` 美化，但不再走通用 `WebViewNoticePage`：`ZyscPage` 的模型自己持有 WKWebView，前面加一道原生登录门。协议对照 H5 前端源码（`static/js/index.*`、`pages-regist-regist.*`），写在 `ZyscAccount.swift` 文件头：接口根 `apiv2/zysc/`，请求头 `token` + `edition: dep_code:001`，HTTP 恒 200、业务码在 `code`；证件登录 `POST auth/login` JSON `{openid:"", cardNum, getPwd}`（明文、无验证码）；失效是 `401`（实测空/无效 token 调 `user/userMessage`）或 `434`（「本账号已在其它终端登录」——**单端登录**，任何一端登录都会挤掉别处）。**没有用真实账号抓过登录回包**，`data` 字段按 H5 `loginSuccess` 推断
- 打开流程：有保存的凭据时先 `loadHTMLString` 一个与站点同源的空白页（baseURL `https://zysc.scyol.com/__bugaoshan_preflight__`，不发请求；localStorage 按源隔离，这样不加载 H5 就能读写它的登录态）→ 读 `localStorage.token` → 原生调 `user/userMessage` 校验（最多等 6 秒）→ 没有 token 或 401/434 才原生登录，按 uni.setStorageSync 编码（字符串原样，其余 `JSON.stringify({type, data})`）写回 token/userid/entryMobile/mobile/schoolStatus/skillStatus/lastLoginInfo，再加载首页。校验超时、网络错误、其它业务码一律按「不确定」直接加载、**不重登**（重登会挤掉用户在微信小程序等处的登录）。空白页会留在前进后退列表里，返回键按 `backItem` 是否为预检页判断（KVO 监听 url/canGoBack，H5 页内跳转不触发 didFinish）。没保存凭据时与原来一样直接加载首页
- 浏览中：`zysc_bridge.js`（document-start 注入，只在主框架、只在本站）挂 XHR 原型——带 token 的接口回 401/434 时通知 App 重登一次（每文档只报一次，App 侧 60 秒冷却，防止循环），重登后原页重载（停在登录页时回首页）；网页里「证件登录」成功时把证件号和密码交给 App，询问保存/更新；登录页默认停在 App 里用不了的「微信登录」（点了只提示「请在微信客户端内打开链接」），脚本自动切到「证件登录」（每个登录页只切一次）。`window.open` 的链接在当前页打开
- 自动登录被服务端拒绝（`code≠200`，如密码改过）就**暂停自动登录**（`pausedReason` 存在凭据里），弹「自动登录失败」，免得每次打开都拿错误密码试、触发风控；重新保存或在网页里用同一组信息登录成功后解除。`isWeakPassword=1` / `forcePasswordChange=1` 不写登录态，提示先在网页里改密码并打开登录页
- 右上角「登录信息」sheet（`DraftEditorChrome`）：保存前先原生登录一次，成功才存 Keychain（`zysc_credentials_v1`）并把登录态写进网页；另有「用已保存的信息重新登录」「删除登录信息」。志愿四川是独立账号（证件号一般是身份证号）：**退出统一认证不清**，「清除所有数据」时删凭据并清 WebView 里 scyol.com 的网站数据
- 有意没做：登录后 H5 会按 `skillStatus=1` / `isInsertSchool=1` 跳「填写技能」「完善学校信息」页、并调 `cloudPlatformToDock/loginAfterQueryCloudPlatformInfo` 存 `tempCloudParams`——自动登录一律回首页，不复刻这两步（每次过期重登都被拦去填资料太烦；`tempCloudParams` 在已下载的 chunk 里没找到读取方）
- 验证：Debug 启动参数 `-ZyscMock expired|rejected|weak|valid`（`ZyscMock`：登录与校验接口换内存桩、预置假证件号只在内存，不读写钥匙串），网页仍是真实站点；`expired` 写进网页的是假 token，H5 自己的接口随后报 401、触发一次浏览中重登，属预期。**不要拿真实或编造的证件号去打真实登录接口**（单端登录会挤掉用户别处的登录；编造的号可能是别人的）。网页登录捕获的提示、真实账号下的整条链路尚未实测，要用户本人用真实账号确认

### SwiftUI / iOS 27 实测坑

- List 行内复合布局里不要用 `Label`（放进 HStack 或 LabeledContent 值位会吞标题、行高暴涨、图标被放大成行图标尺寸）：手排 `Image + Text`，参考 `CcylPages.swift` 的 `CcylInfoRow`；小状态点用 `Circle().frame(width: 8, height: 8)`。整行就是一个 Label 时照常用
- `confirmationDialog` 在 iOS 26+ 是从来源视图弹出的气泡：挂在触发它的按钮上，挂页面根部会指向顶部卡片，或从页底弹出、压住 tab bar（「我的」页退出登录踩过，2026-10-23 连同设置页清除数据、报修撤回、校园网设备下线、无感认证取消一并改到按钮上）。列表里每行一个按钮时，对话框挂在该行按钮上，`isPresented` 用 `Binding(get: { pending?.id == item.id }, set: …)`，或把确认状态下放到行视图里
- List 增删行后，变动处与上一行之间可能漏出一条 1px 页面底色（看着像残留的通栏分隔线，滚动也不消失；重新进页面就没了）：是亚像素取整问题，那一格比应有位置少了一个像素。与动画、编辑态、ForEach 身份、分区 `.id` 都无关（逐一实测排除过）。Dock 设置页让预览、分区页眉与行内容的高度向上取整到整点后消失（`.integralHeight()`，定义在 `App/ListPageSupport.swift`）；分区起点此后仍是 280.667pt，所以起作用的多半是行内容取整。不增删行也会出现：二课详情页「报名时间」的值折成两行后，下一行上方常驻一条通栏线（2026-10-22），`CcylInfoRow` 自带 `.integralHeight()` 后消失。验证方法：`xcrun simctl io booted screenshot` 后逐像素扫分区内是否有整行底色（是 `(242,242,247)` 页面底色就是这个问题，分隔线色是 `(232,232,232)` 且内缩）
- `List(selection:)` 绑 `ObservableObject` 属性的投影（`$store.selectedIds`）时，勾选只改列表自己的显示、不回写 store（二课成绩单底栏计数一直是 0）：改用显式 `Binding(get:set:)`
- 切换选择模式的动画坑（二课成绩单 2026-10-23 逐帧实测）：① 系统编辑态（`editMode` + `List(selection:)`）让行首勾选圈滑入、行变窄，多行标题当场重新折行、跳一下——要稳就别改行宽，在行尾固定宽度的一栏里叠放两种内容只换透明度；② 选择时插入/移除 `safeAreaBar` 会改底部安全区，tab bar 下的滚动边缘模糊在动画结束后才跳到新位置，整条模糊带一闪、底部几行跟着跳，临时操作栏改用 `.overlay(alignment: .bottom)`（不要 `.move(edge: .bottom)` 转场：玻璃按钮滑过 tab bar 的玻璃会糊成一团，用缩放 + 淡入）；③ 给操作栏让滚动余量不能用 `contentMargins`/inset：滚动视图不给 inset 变化做动画，滚到底时退出选择内容会瞬间回弹，改为列表末尾一个只在选择时存在的透明占位行（行的增删列表会带动画）；④ 导航栏按钮标签是纯 `Text` 时换字（选择/完成）走 UIKit 的标题替换，胶囊里的字整个淡出再淡入，改为两段 Text 叠放只换透明度。点按时字变淡几帧是系统玻璃按钮的按下高亮，不是 bug
- **iOS 27.0 模拟器上所有「两侧留边的浮动 sheet」出现时会从左往右漂**（2026-10-23 用户反馈二课「导出到邮箱」弹窗「从偏左一点的地方开始往上的时候向右到达居中位置」，录屏 60fps 逐帧量 sheet 左右边缘）：起始帧宽度已是最终宽度、x≈1pt（应为 8pt 左右的两侧留边），约 0.2 秒内随上升滑回居中。App 里所有 medium/height 检测点的 sheet 都这样（课程详情、校历导出等），**纯 UIKit**（`UIViewController` + `sheetPresentationController.detents = [.medium()]`，不经 SwiftUI）也一样，所以是系统转场，不是页面代码。实测无效：sheet 挂到 TabView 外层、`.presentationPlacement(.center)`（iOS 27 新 API）、`.height()` 检测点、`.formSheet`、`prefersPageSizing = false`、`widthFollowsPreferredContentSizeWhenEdgeAttached`；`preferredTransition = .zoom` 会无视检测点变成全高 sheet。铺满宽度的 large sheet 是笔直上升的、不漂。真机 27.1 上是否同样未验证。用户在意这段漂移的地方改用 large sheet 并补足内容（二课导出到邮箱），当时另一个方案是带输入框的 alert（居中弹出、不漂），用户选了全宽弹窗
- 与系统灰底控件（如 compact DatePicker）并排的 `.bordered` 按钮不要 `.tint(.primary)`：tint 会把底色染成 primary 低透明度填充、深一档；要黑字就用 `.foregroundStyle(.primary)`
- `ShapeStyle` 没有 `.accent` 成员，用 `Color.accentColor`；tab bar 收起用 `.tabBarMinimizeBehavior`
- 修饰符挂在空视图上不占位：`if let x { Text(x) }` 再 `.frame(width: 34)`，x 为 nil 时整列消失，网格里那一行整体左移。定宽列先垫 `Color.clear.frame(width: w, height: 0)` 再叠内容（校历 `GridColumns.column`）
- `safeAreaBar` 这类按内容定高的顶栏里不要放裸 `Color.clear` 占位：它纵向可伸展，会把顶栏撑满整屏、内容全被压到屏幕底（校历星期表头踩过）
- 判断 App 是否钉选语言要读 App 偏好域（`persistentDomain(forName: bundleId)?["AppleLanguages"]`，见 `AppLanguageOverride`）：`UserDefaults.standard.stringArray(forKey: "AppleLanguages")` 是合并查找，未覆盖时会落到全局域的系统语言列表（如 `zh-Hans-US`），把「跟随系统」误判成钉选；系统每-App 语言设置写的是带地区标识，回显前要归一到 Picker tag。语言页曾因此 + onChange 把 onAppear 的初始化赋值当成用户选择，一进页面就写覆盖并弹「需要重启」——会写存储的 Picker 用自定义 Binding 在 set 里处理，不用 onChange
- WKWebView 不是 KVC 合规的：绝不能 `setValue(_:forKey:)` 自造属性（通知页曾因此必崩）；`estimatedProgress` 用 `NSKeyValueObservation` 回调直接更新 `@State`
- **选文件不用 SwiftUI `.fileImporter`，用 `.documentPicker(isPresented:contentTypes:onPick:)`**（`App/DocumentPicker.swift`，UIKit `UIDocumentPickerViewController` + `asCopy: true`，回调拿到临时副本、返回后即删）。2026-10-18 用户反馈真机上校园跑导入路线时 .gpx/.kml 高亮却点不中；同一 `.fileImporter` 在 27.0 模拟器「我的 iPhone」里能选，未能本机复现，开发者论坛有同款「只有真 iPhone 点了无反应、回调不触发，换 UIKit 选择器即好」的报告，所以综测附件也一并换掉。另外 iOS 没有系统声明的 GPX/KML 类型，`UTType(filenameExtension:)` 得到的是 `dyn.…` 动态类型（选择器里显示「?」图标），iCloud 云盘等来源对动态类型不可靠：`Info.plist` 以 `UTImportedTypeDeclarations` 补了 `com.topografix.gpx` / `com.google.earth.kml`（其他 GPX 类 App 通用的标识），代码再并上扩展名实际解析到的类型（别的 App 以其他标识抢先声明扩展名时文件按它的类型标记）。新增需要的文件类型照此登记；改动这条链路要真机验证

## 权威参考文档

| 文档 | 用途 |
|---|---|
| `docs/refactoring-plan.md` | 重构总方案、模块分层、范围外功能（先读） |
| `docs/notes/data-model-map.md` | 数据层逐字段对照（模型/SQL/解析规则，单一事实来源） |
| `docs/notes/ui-map.md` | UI 结构对照 |
| `docs/notes/auth-api-map.md` | 认证与 API 端点对照 |
| `docs/server-design.md` | 服务端（Guardian）设计方案：电费守护、认证链 Go 移植、客户端同步策略 |
| `docs/guardian-user-guide.md` | 面向使用者的守护接入指南（可直接发给用户） |
| `docs/guardian-notify.md` | 守护通知（Bark）：提醒类别、上课/综测提醒规则、接口、推送测试 |

涉及数据格式、解析规则、认证流程的改动，**先查上述文档再动手**；文档与 Flutter 版源码冲突时以文档为准。

## Git 工作流

- 单人项目：用户说「提交推送」时直接在 `main` 上提交并 `git push origin main`，**不开分支、不走 PR**
- **远程（2026-10-27 用户要求）**：一律用 SSH，不用 HTTPS。`origin` 从 GitHub（`git@github.com:ClapEcho233/BugaoshanSwift.git`）拉取，推送同时推到自建 Gitea `git@git.clpeo.me:ClapEcho233/BugaoshanSwift.git` 与 GitHub（两个 `pushurl`，一条 `git push origin …` 依次推两边，标签同理）。两边都用 `~/.ssh/clapecho233_ed25519`（`~/.ssh/config` 已为两个 host 配好）。某一边被拒或失败时另一边可能已推上，看清是哪个地址报的错再处理，不要强推。远程配置只在本地 `.git/config`，新克隆要自己配：`git remote set-url --add --push origin` 分别加 clpeo 与 GitHub 两个地址（只加 clpeo 一个会把默认的 GitHub 推送顶掉）。用户先试过从 git.clpeo.me 拉取后又改回：fetch 地址不是 GitHub 时 `gh` 认不出仓库，发版命令都得带 `-R`
- 提交信息用中文；只 `git add` 本次改动的文件，不要 `git add -A`（`.pi/`、`.claude/` 等本地目录不提交）
- 会有多个 agent 并行开发同一仓库：提交前 `git status` / `git diff --staged` 确认只含自己的改动；推送被拒时 `git pull --rebase` 后再推，不要强推
- 发布版本（1.3 起）：先把 8 处 `MARKETING_VERSION` 改成新版本号、`CURRENT_PROJECT_VERSION` 加 1，提交「发布 X.Y：版本号 X.Y (N)」，打同名轻量标签（不带 v）并推送，再 `gh release create X.Y --title "不高山下 X.Y" --notes-file …`（说明按新功能/改进/修复/升级须知/说明分节）。发布后 `.github/workflows/release-ipa.yml` 自动在 GitHub 的 `xcode-27` 镜像（部署目标 iOS 27 需要 Xcode 27，`macos-26` 镜像只有 Xcode 26）上编不签名的 Release 归档，ad-hoc 签名内嵌 App Group entitlements 后打包 `BugaoshanSwift-X.Y.ipa` 传到该 Release。App 版本号与标签不一致时工作流直接失败：App 内检查更新拿最新 Release 标签比本机版本号，对不上会一直提示有新版。补传/重传：`gh workflow run release-ipa.yml --ref main -f tag=X.Y`。仓库是私有的，macOS 运行器按 10 倍分钟计费

## 服务端（server/，Go）

- **认证更新（2026-10-17，用户要求）**：废弃静态 `GUARDIAN_TOKEN`，必填 `GUARDIAN_STUDENT_ID`。先检查学号，再验证统一认证密码并通过 P-256 ECDH + HKDF-SHA256 协商每设备独立凭证；业务接口全部鉴权。一个学号支持多设备，并发接入复用已验证密码；稳定 `device_id` 重连只轮换本设备凭证，90 天有效，摘要持久化，支持单设备吊销。密码更新或全账户删除会吊销全部旧会话。旧 KEK 保留。Swift 客户端同日适配（`GuardianManager` 握手/续期/断开，「守护」页连接表单与「已连接设备」页，Go 生成的 ECDH/HKDF 固定向量单测）；新旧客户端与服务端互不兼容，**升级线上实例由用户决定、与客户端发布同步，不要自动发布**。协议、迁移与客户端行为见 `docs/guardian-auth.md`；下文旧令牌/配对说明描述旧版本，以本条为准。

- **创高只采用 Android 协议（2026-10-17 用户拍板）**：用户明确资料的抓包来自 iOS、完整逆向 API 来自 Android；不再将 iOS 抓包结果补进 Android 请求。先前“身份字段一致”不能证明载荷未混用。现按公开 Android `UploadJsonSports`（youngestdriver/fuckcg，8a5a8dc）改为 33 字段：`needPassPointCount:"0"`、`randomPointStr:"[]"`、`sportImages:""`，保留 `indoor:0/routePolylineBh`，移除 `currentDate/virtualGps`。`android.go` 固定 Android 3.0.1 身份及强类型载荷，Java 字段契约 fixture 核对预判/保存实际密文解密结果；公开参考自身 UA/版本与学校参数不照搬。传感器保留 Android 逆向说明/ZIP 的 10Hz 合模值、gzip→表单降级及已有合成步态，不使用 Python 的 iOS 抓包统计模型；缺少原版 Android 上传样本，不能声称完整原生链路验证。imei 重建变化的影响仍未知。新载荷生效，历史持久化载荷/样本不改写，原因码 24 仍未证明修复，本轮无真实提交。详见 `docs/notes/chingao-anomaly-audit.md` 的 Android 修正章节。
- **创高守护**：用户要求实现校园跑模拟后端，已集成到同一 Guardian（`internal/chingao` 上游客户端、轨迹/传感器；`internal/chingaoguard` 任务与调度；`/v1/chingao/*` API），详见 `docs/chingao-guardian.md`。用户拍板：**手动与定时都支持，默认关闭定时**；调度按北京时间，独立创高凭据用信封加密，不能混用体测 SSO。跑步等到轨迹实际结束时刻（任务 `end_at`）才提交；保存超时/中断标记 unknown，只查询入库，不自动重发。参考来自用户提供的 cg-api 资料包；`isRandomWayPoint` 仅 2 开启随机打卡（暂不支持），`isUseSensor` 是计步补距开关，不决定传感器上传。iOS 端已接入（校园 → 学业 →「校园跑」，见下方 UI 约定「校园跑」）；测试用离线桩，不提交真实运动。
- **创高登录态（2026-10-19）**：用户反馈新登录一段时间后成绩/场地返回 2001。旧实现只识别 401/403，2001 不会触发重登，且未保存 Cookie。现将业务码 2001（数字/字符串）纳入认证失效，每次登录绑定独立内存 CookieJar、接收轮换，token 到期前 30 秒按需重登；查询、时段检查、预判最多恢复一次，并发复用且校验 uid/学号，二次拒绝也清缓存。申请 ID/保存不重发，明确认证拒绝记 failed，超时未知仍只查入库；传感器认证失败不做表单降级。协议及离线测试见 `docs/chingao-guardian.md`、`internal/chingaoguard/session_test.go`；未以真实上游验证 Cookie 是否为此次失效原因。
- **通知改为 Bark（2026-10-22，用户要求）**：`internal/notify`（设置、Bark 投递、异步 Hub）统一出口，电费 `guardian`、校园跑 `chingaoguard` 改为按类别提交消息；新增 `courseguard`（上课提醒，App 上传课程）、`qe` + `qeguard`（综测客户端与监控：新活动、签到/签退时段；2026-11-04 起可自动报名，见下条）。各模块的提醒文案抽成导出函数，开发者页推送测试（`POST /v1/notify/test` 带 `kind`）复用同一模板。综测走服务器出口访问 xsc.scu.edu.cn，**尚未在线上服务器验证是否被创宇盾 483 拦截**；升级线上镜像由用户决定。细节见 `docs/guardian-notify.md`
- **综测查询网格与自动报名（2026-11-04，用户要求）**：`qeguard` 不再固定 15 分钟、也不再 20 秒轮询判断到点：查询间隔取 `notify.Settings.QEPollMinutes`（1...1440，默认 15），按**北京零点起的网格**（`slotAfter`，不用 Unix 纪元：90 分钟这类间隔按纪元对不齐北京零点）对齐，再晚随机 2~3 秒；协程睡到下一次查询 / 排队活动的报名开始时刻（最长 20 秒）。App 触发、截止前补查、报名开始时的额外查询不改动网格；失败退避也落在网格上；「暂时无法获取」改为至少 4 次且持续 1 小时以上才推送。自动报名 `QEAutoApply`（默认关，不依赖 Bark）：之后出现的新活动立即报（先读详情取默认参与角色 `ActionRoleIndex`）；报名未开始的活动（含开启前已出现的）入内存队列，到「报名开始 + 2~3 秒」先报名再拉列表；开启前已开放、用户没报的不报；没报上每轮重试一次、共 3 次；超时等结果未知时以下一轮列表的 `SignStatus` 为准。`qe` 包因此不再是只读（`Apply` = `SaveApplyActivity`，与 Swift `saveApplyActivity` 同一表单）。**只在离线桩上测过**：真实 `SaveApplyActivity` 的拒绝文案、`ActionRoleIndex` 是否索引含空占位的原始数组、「可参与」列表是否包含报名尚未开始的活动都未实测；升级线上镜像由用户决定。细节见 `docs/guardian-notify.md`
- **定时波动（2026-10-22）**：`chingaoguard/config.go` 的 `Schedule.at` 按北京日期算当天计划时刻（`jitterSeed(kek)` + HMAC-SHA256，均匀 ±N 分钟按秒），`slot`/`next` 都经它，`Status` 的 `next_run_at` 跳过已有 `schedule/日期` 任务的日子。KEK 轮换只会让之后的偏移换一组，无副作用。离线测试见 `config_test.go`（窗口边界、365 天分布、计划秒触发、改晚时刻不重跑）
- **审核跟进（2026-10-22）**：旧实现确认入库后 `result` 就定格在首次看到的 `checkStatus=0`，审核结果只有手动「查询入库结果」才更新。现 `chingaoguard/review.go`：入库时仍待审核的 `completed` 任务记 `next_review_at`（10 分钟起逐次翻倍、封顶 2 小时，运动结束后最多跟进 7 天），无活动任务时由 tick 一次 `Records` 只读查询覆盖全部到期任务（内存 `reviewScanAt` 避免每秒扫库）；审核通过更新 `result`、`diagnostics.review_observed_at` 并推送，审核后无效转 `invalid`；查询失败/暂未列出也按退避，不会每秒重试；升级前入库仍待审核的任务首轮扫描即补查一次。**只查询，不重新提交**。`diagnostics.save_result` 保留原始「待审核」回包。实测 2026-10-18/19/21 三次（场地 24、约 3.04 km / 16.5 分钟）均已审核通过。离线测试 `review_test.go`
- **创高线上回归排查（2026-10-26，只读 SSH）**：服务器实际留存 10-18/19/21/22/23 共 5 次 `checkStatus=1`，10-24 定时与 10-26 手动两次在**保存回包即原因码 24**，早于本次传感器上传；三项预判、zip 上传均成功。7 次路线/场地/账号及 33 字段 Android 结构一致，GPS 时间/段距/分段耗时未发现失败特有错误。异常开始于 10-24 01:44 部署重启后；`chingao.NewClientWithHTTP` 每次启动随机生成 `imei`、不持久化，用户确认 23—24 日在原手机登录过官方 App，设备/会话规则是待核对线索，**没有证据认定多设备限制或封号**。旧 imei/请求头未留存、上游没有细分说明，不能把重启/定时波动直接当根因；26 日手动也失败，不能宣称关闭波动即修复。线上当前定时已关闭，本轮未改配置、未重启/部署、未登录或提交上游。详见 `docs/notes/chingao-anomaly-audit.md` 文末；早期 41 点开放 GPX 与当前 73 点路线不同，不沿用“180° 折返”的旧假设。
- **官方 APK 完整逆向与载荷对齐（2026-10-26，修复最近连续不过）**：用户取得官方 `创高体育_3.0.1_APKPure.apk`（`net.crigh.cgsport`，`com.security.shell.V5App` 壳 + DVMP/libstub000.so）。本机 Android 模拟器（cmdline-tools+arm64 镜像，`brew install --cask android-commandlinetools`，JAVA_HOME 用 openjdk@21 跑 jadx）断网启动后从 `code_cache/dsn0` 拉回解密产物脱壳成功（产物 `/tmp/chingao-unpacked/`）。逆向确认旧载荷有系统性偏差并已全部对齐官方（细节与证据表见 `docs/notes/chingao-anomaly-audit.md` 文末）：`coordinate.s` 官方是 **km/h**（旧发 m/s，3.6 倍偏差）；`st/sta` 是分段/累计步数（旧恒 0，与 stepCount 矛盾）；首点官方 **t=0/s=0/ac=0** 占位；点间时间戳毫秒抖动（SDK 重锚定的均值回归模型，累计漂移亚秒级）+0.6% 回调丢失，**endTime 晚于末点** 0.5~2.4s；`d/da` 原始 double 累计带浮点噪声；`maxSpeedPerHour` 官方是 **÷5 窗口缺陷语义**（≈瞬时/5≈2.x，旧发真实最大值）、`minSpeedPerHour` 兜底 "0.10" 从不为 "0.00"；`minuteSpeed` 只记整分钟瞬时值无末段；`calorie`=Σround(体重×Δkm×1.036)（默认 55kg）；数值字符串 Java Double.toString 最短表示（`"3.05"`/整数带 `.0`，`coordinate` 有自定义 MarshalJSON）；自由跑载荷**省略** `sportImages/randomPointStr/routePolylineBh` 三键（Gson 省略 null）；`phoneVersion` 无 "Xiaomi " 前缀。协议侧：client 头 `{"heap":"0","root":"0","t":"…"}` 全字符串恒 heap="0"；**v1 头保存序列=MD5(里程)** 其余=MD5(毫秒)；传感器 zip 上传 Android 形态（query 参数+octet-stream 单文件部件，旧的 multipart 文本字段+image/txt 是 iOS 抓包形态）；结束序列先 `POST api/l/v6/issue`；imei=UUID(androidId.hashCode(),hash<<32) 形态**持久化**（`chingao_device` 表，清数据不删；与被否决的「写死常量」不同）；SCU 学校参数缓存。协议向量已按新语义重生成。仍不能断言哪一项是原因码 24 的根因，上线与真实复测由用户决定。
- **iOS 官方客户端完整逆向（2026-10-27，用户提供的砸壳 dump）**：`build/com.chinahzchingo.huake_5.2.7_und3fined.ipa`（创高体育 iOS 5.2.7，CGTY.app，cryptid=0）。5 个并行 subagent + IDA Pro 9.1 headless（892 函数反编译）完成全量逆向；**综合报告 `docs/notes/chingao-ios-reverse.md`、子报告 `docs/notes/chingao-ios-reverse/`**。对排查与守护的关键结论：① `coordinate.s` iOS 官方也是 **km/h**（2 秒位移×1.8 换算，`judgeTool getSpeed 0x100037170`），旧资料「iOS m/s」作废（dump 里的 m/s 是守护旧载荷回显）；② `/api/l/v6/issue` 是 **token 刷新端点**（iOS TokenUtils 过期时 POST，回包更新三元组），守护现有 issue 行为相容；③ iOS 真机手动跑也判 24 → 账号级假设增强；④ 协议两端同族：登录/密码 AES key/token 5 段/匿名 sign(legacy MD5 同 key)/载荷 AES-128-ECB(secret[:16]) 均同，sign 插入字符位置同为 12/28/36/38/58；差异：iOS `client` 头是 AES 加密的 5 字段环境检测（多 `s`=__RESTRICT、`b`=重打包白名单）、登录态 sign 走 C++ 混淆签名器 `sub_100BB7B4C`（自定义摘要，**未逐位复刻**——发 iOS 形态的最大缺口）、coordinate 全字符串化、无 `indoor`、多 `currentDate`/`virtualGps`、`phoneVersion`="机型,iOS版,imei|App版"、`maxSpeedPerHour` 为真实最大值语义（非 Android ÷5）、传感器 multipart `image/txt` 形态、imei=IDFV UUID 存 Keychain（`UER_UUID`）、UA=`CGTY/5.2.7(Linux;iPhone …)`、凭据明文存 `Documents/AuthModel.arc`、无 SSL pinning。服务端已验证接受 Android 形态，无需切换。重产物（IDA 库/反编译导出）在 `/tmp/chingao-ios/`，打包件 `build/chingao-ios-reverse-artifacts-2026-10-27.tar.gz`
- **跑前重新登录创高（2026-10-26 用户拍板）**：同日第二轮复查排除了 10-24 部署（只改定时波动）、载荷分布、上课时段，三次重启换 imei 后首跑均通过；剩下的是账号/设备层面变化（用户手机登录官方 App）。用户选择**不固定 imei**，改为每次跑步开始时 `Engine.relogin(ctx, "run_start")` 丢弃缓存会话重新登录，整次任务沿用该会话；每次登录记审计 `chingao_login`（`reason=run_start/session`），补上「服务器不记录创高登录时刻」的取证缺口。**imei 格式**：官方 Android 客户端的 `imei` 请求头不是硬件 IMEI（Android 10+ 应用读不到），公开逆向 `youngestdriver/fuckcg`（8a5a8dc）写死的是 UUID 形态 `ffffffff-cce7-2bea-cce7-2bea00000000`，cg-api `API.md` 记为 MD5(android_id) 或 UUID，都含字母；当前 32 位小写十六进制对应 MD5 形态。用户说自己手机上的值没有字母，来源未核实，改格式前先确认那个值是不是官方 App 实际发出的请求头。
- **走线漂移 + 真实复测通过保存门（2026-10-26）**：闭环路线增加横向慢漂移（OU，σ≈0.85m、相关时间≈一圈），用户 KML（江安 405m 操场环）实测逐圈走线差 ~2m/最大 3.4m、固定种子可复现（`TestClosedRouteLapsTakeDistinctLines`）；相邻点偏移变化限 max(0.3m, 段距×45%)（顺带修了低速时段距搜索不可解的既有边界，`nextPosition` 容差 0.22m）。用户授权测试账号 2023151470011 + cg.kml 真实提交：**保存回包 `isValid=1 待审核`——10-24 起连续四次保存即拒 24 后首次重新通过**；该账号为首次提交，主账号是否解除仍待验证；审核结果未等到复查（用户叫停）。临时程序用后即删、凭据经环境变量传入未落盘。
- 创高真实联调（2026-10-16，用户明确授权）：20 分钟 / 3.60 公里完整链路可提交、传感器 zip 上传成功并入库，但列表和详情均为 `isValid=-1/checkStatus=-2/isValidReason=24/tip=数据异常`，**尚未实现有效跑步**，不能把接口成功等同于有效成绩。原因字段实际为 `isValidReason`（兼容旧资料 `inValidReason`），24 的细分规则未定位；已补脱敏回归 fixture。后续真实提交仍需用户明确授权，不在单测中发真实运动。
- 创高离线排查基准：用户已确认 ZIP Go 参考有效，且成功案例也等待完整时长后提交；末段耗时修正前核心 `client/sign/track/sensor` 逐 token 一致（`track` 现已修正下述继承错误），不要再将“Go 模型与 Python 不同”或“等待时长”直接归因为 24。开放 GPX 的高速折返是可复现输入风险，尚未证明是根因。任务 `diagnostics` 已独立留存输入快照、阶段时间、预判/保存回包与摘要，传感器补传复用持久化样本；普通 API 隐藏完整载荷。首次历史原始保存回包与完整样本未留存，无法精确重放。详见 `docs/notes/chingao-anomaly-audit.md`；后续真实提交必须有新的明确授权，离线排查不发真实运动。
- 创高复测（2026-10-17，用户“再试一次”单次授权）：原 GPX / 场地 24 / 20 分钟 / 3.64 km，预判三项通过，**保存回包已 `isValid=-1/inValidReason=24/checkStatus=-2`，早于本次传感器上传**；列表改用 `isValidReason=24`，结论相同。传感器 `code=200/data="-1"/message=OK` 是 cg-api §6.4 记载的正常成功形态，不要误判负数或改失败降级。已留存完整本地证据、补脱敏 `invalid-save.json` fixture，临时凭据/程序已清理，定时关闭；本次加速度波形上传后才首次导致无效的解释已排除，24 的具体规则仍未知。单次授权已执行完，后续真实提交仍需明确授权，不自动重试。
- **末段耗时已确认修正（2026-10-17）**：用户实际平台展示证明 `lastOdometerTime` 是最后不足一公里的耗时，参考 Go/Python 的 `duration-2` 同样错误，不得以“参考有效/代码一致”为由恢复它。`track.go` 现从累计里程插值整公里时刻，统一舍入边界后计算各公里及末段，合计必须等于总时长；此次 3641.85m/1200s 的末段是 00:03:45，而非 00:19:58。真实累计里程脱敏 fixture 与边界回归已补。该汇总修正不涉及 Swift 距离估算/坐标转换；下述距离模式真实测试已使用修正，末段正确但仍为原因码 24，不能认定已解决异常。
- **连续噪声（2026-10-17，按用户模拟环境要求）**：速度使用有界相关随机状态叠加疲劳，步频/定位精度连续变化且步数不再因整周期积分固定；传感器的分钟均速插值和步间漂移保持连续。实际载荷固定后，幂等/重启/补传不得重新生成。此前额外增加时长的方案已被下面的距离停止规则替代；下述距离模式真实测试已使用连续随机模型，仍未通过上游判定。
- **按距离停止（2026-10-17，用户拍板「3 公里再超一点，没必要跑满 20 分钟」）**：任务目标=场地最低里程+随机20...50m，无要求时以3km为基准，余量限制在保守可达能力内；在达到目标且满足场地最短时间的首个2秒采样点结束。`duration_seconds` 是安全上限，EndAt与GPS/步数/传感器/配速均取实际时长，不再抽取额外时间或补跑。`GenerateTrackToDistance` 为距离模式，原GenerateTrack保留固定时长契约；诊断存 max_duration_seconds/target_distance_meters/实际options，恢复不重选。Swift预计里程/配置页「最长时长」/启动确认/本地化与单测已同步，该距离模式初版 Xcode 构建零 warning、`ChingaoTests` 全绿，当时 Swift 保守估算与 Go `ConservativeDistanceMeters` 逐值一致（扩大噪声前建议参数为 3489.526 m，预计结束 3035 m；当前估算与验证状态见下述噪声扩大记录）。注意疲劳衰减的 progress 仍按「最长时长」计算（服务端与 Swift 估算同口径），调大上限会让实际那段跑得更匀速——用户已拍板保持按最长时长计算，不改成按实际结束时刻。新模式已按下述单次授权真实测试，仍为原因码 24。
- **距离模式单次真实测试（2026-10-17，用户指定另一账号）**：原 GPX/场地24，目标3044m，实际3047.54m/994s（16:34）/2784步/498 GPS点/9940传感器样本；整公里5:15+5:25+5:38、末段16s，合计正确。北京时间16:09:37–16:26:11完整等待，预判通过，保存回包16:26:12.264已 `isValid=-1/inValidReason=24/checkStatus=-2`，早于16:26:12.267开始的传感器上传；首次列表及约30s只读复查均为24。只申请一次ID、保存一次、传感器上传一次；定时关闭，未改现有守护配置。完整受限本地证据已保留，临时凭据/数据库/辅助程序清理，单次授权已用尽。末段/噪声/距离停止修正均未使此组合有效，仍不能认定根因；实际轨迹约648s存在未减速的180°折返，风险仍待验证。详见异常审计文档，后续不得自动再跑。
- **瞬时速度噪声扩大与协议复核（2026-10-17）**：用户要求加大瞬时速度起伏，现长期相关状态±0.35、短期±0.65 km/h直接相加（总上限`speedNoiseLimitKMH=1.0`，不含坐标量化误差），短期retention=0.55/diffusion=0.18，保留按最长时长疲劳及场地限速。Go/Swift保守估算同步−1.0，建议参数最低可达3239.526m、正常目标仍3035m；64组原GPX同种子对照，两秒速度差RMS平均0.063→0.216km/h。独立Python参考/PyCryptodome生成13个合成请求向量，`protocol_test.go`逐项核对实际请求的签名/seg1/v1/client、AES、URL/表单编码、gzip multipart及降级，不用Go被测签名函数自证；全部通过，client/sign与ZIP仅注释不同，未发现协议缺陷。历史业务24与文档签名错误−100/−201/−300/−302须区分；历史请求头未留存，无法复算当次真实签名，Client重建更换imei的策略影响未知，不能声称根因已排除。Go全量/race通过；Swift常量和期望值已同步，噪声扩大后已用 Xcode 重新构建（零 warning）并跑 `ChingaoTests` 全绿。本轮纯离线，未真实提交。
- 电费守护全栈已完成（M0–M3）：定时查询（**按间隔网格对齐**：默认 1h=整点 XX:00，自定义 `GUARDIAN_POLL_INTERVAL` 同套规则如 10m=每小时 6 等分点；曾出过「整点对齐架空自定义间隔」的回归，测试已覆盖）+ 低额提醒（经 Bark 推送）。**定位：非官方服务，用户自建**（App 不预置任何服务器地址）；**单学号、多设备模式**：`GUARDIAN_STUDENT_ID` 指定唯一学号，设备通过密钥协商接入，无注册/邀请/多用户；新用户部署入口是 `server/setup.sh <学号>`（KEK 零配置自举，见 config.BootstrapState；默认独立提供 HTTP 服务，见下方部署约定）。选课功能范围外。设计见 `docs/server-design.md`，部署手册见 `server/README.md`，使用指南见 `docs/guardian-user-guide.md`
- `server/` 是独立 Go module，与本仓库 AGPL 同协议；构建/测试用本机 `go`（`cd server && go test ./...`），与 Xcode 无关
- **服务端发布与部署（2026-10-17 用户要求）**：先 `cd server && go test ./...`，后通过 `docker buildx build --platform linux/amd64 ... --push` 发布至 `clapecho233/bugaoshanswift`；**镜像走 Docker Hub，服务器拉取，不传本机镜像归档**。标签打 `latest` + App 版本号（如 `1.6`）+ `sha-<最后一个改动 server/ 的提交短哈希>`，推送后用 Docker Hub 标签接口核对三个标签同一 digest、架构 amd64。**推送后删除本地构建产物**（2026-10-26 用户要求）：`docker rmi` 掉本地这几个标签，再按条目清本项目的 BuildKit 缓存（`docker buildx du --verbose` 列出，挑描述属于 `server/Dockerfile`、`server/nginx/Dockerfile` 各步骤及其 golang/alpine/nginx/lego 基础镜像的条目，逐个 `docker buildx prune -f --filter id=<ID>`）；**不要整体 `docker buildx prune` / `docker system prune`**，本机还有 devcontainer、web-demo 等其他项目的缓存与镜像。2026-10-26 首次清理时历次构建累积了 3.6 GB 缓存，清后剩其他项目的 50 MB；基础镜像引用的 0B 记录删不掉，不占空间。通用部署在 `~/docker/guardian`，默认 Compose 直接发布 HTTP `:1896`，仅包含守护与 OCR，不依赖外部网络；README 只说明普通 HTTP 部署，不写反代与国内服务器特例（用户最新要求）。当前线上另用独立 `~/docker/nginx` Compose，通过 `guardian_proxy` 反代 `http://guardian:1896`；不用 Caddy、不合并 Compose。模板见 `server/nginx/`；代理模式需在守护 `.env` 设置 `COMPOSE_FILE=docker-compose.yml:../nginx/guardian.override.yml`，该覆盖配置移除 HTTP 宿主机映射并接入外部网络（先创建 `guardian_proxy`）。不要把新的默认 HTTP Compose 直接应用到当前线上代理部署。NGINX ECH 需要 OpenSSL 4，官方 1.31.7 Alpine 镜像实际仍用 3.5；自建镜像 `nginx-ech-1.31.7-openssl4.0.3` 发布到同一 Docker Hub 仓库。HTTPS 1896 保留兼容，用户允许实际 ECH 及客户端验证成功后切 80/443；不能仅凭本机健康检查认定公网可用。独立续签容器用 lego + Cloudflare DNS-01，每 12 小时检查、到期前 30 天续签、失败每小时重试；令牌只挂该容器，NGINX 只读证书与 ECH 密钥、不挂 Docker socket。`acme/`、`certs/`、`ech/`、`secrets/` 不入库。迁移代理先离线导入原证书和 ACME 账户、备用端口验证后再接管；Guardian 调度器无需重启。ECH 外层名需独立证书及 HTTPS DNS 配置，密钥先加载后发布。服务数据迁移保留 `data/` 与 `.env` 原 KEK，先停旧调度器、核对历史样本及会话，再启新实例，成功后清理旧服务。
- 认证链（SM2/SM3/CookieClient/scu/wfw/payapp）是 Swift 版 `Core/` 的逐行移植：改动任一侧时同步另一侧，测试向量保持一致（`gmsm` 测试自 `SM2Tests.swift` 移植，含真实服务端公钥烟测）；国密不引第三方库（密文格式必须与 App 字节级一致：`04‖C1‖C2‖C3` base64）
- OCR 走 sidecar（`server/ocr-sidecar`，Python ddddocr，py3.10–3.12）：只在重登要验证码时触发；本机开发 `uv venv --python 3.12`（onnxruntime 无 3.14 轮子）
- 验证码/登录探测用 `go run ./cmd/probe`（凭据走环境变量）；新部署机必须先用 probe 验证出口 IP 不被创宇盾 483
- 凭据安全：服务端存 SCU 密码用信封加密（独立 DEK，KEK 环境变量注入不落盘，`guardian kek` 生成）；设备连接凭证（连同服务器地址、学号、设备标识、到期时间）App 端存 Keychain，统一认证密码只在握手时上传；服务器地址用户自填（缺协议头自动补 https://，换地址即清状态，无任何默认地址）
- App 端相关：`Core/Server/`（GuardianClient/GuardianManager/GuardianNotify）、`Features/Profile/GuardianSettingsPage`（设置 →「守护」，见 UI 约定「守护设置页」）与 `ElectricityGuardianPage`、`record()` 云端优先策略（云端样本新鲜≤1h 时不写本地历史）
- **提醒一律走 Bark，不用 APNs、不发本地通知**（2026-10-22 用户要求，见 `docs/guardian-notify.md`）：开发者账号是免费个人团队（DR3D7VMQ32），不支持 Push Notifications capability——带 `aps-environment` 时自动签名生成不了描述文件，真机装不上（模拟器编译不受影响），服务端 APNs p8 密钥同样要付费会员。APNs 推送链路（`apns2` 依赖、`GUARDIAN_APNS_*`、`/v1/devices/apns`、`devices` 表、App 的 AppDelegate 与通知权限申请）已全部删除。**不要再往 `BugaoshanSwift.entitlements` 加 `aps-environment`**，也不要加回本地通知
- 已实测坑：`@UIApplicationDelegateAdaptor` 在 iOS 27 SDK 下必须用 `.self` 构造语法（`@UIApplicationDelegateAdaptor(X.self) var y`），wrappedValue 赋值形式报 extraneous label；`Date.FormatStyle(dateFormat:)` 不存在，自定义格式用 DateFormatter
- 已实测坑（部署）：①旧腾讯服务器曾在 80/443 返回 DNSPod 拦截页，8443 当时可通；不能推断非标准端口或 ECH 总能避开限制。迁至阿里云后，NGINX 在公网 1896 使用 Go 默认 ClientHello 实际协商 ECH 成功，证书验证及健康接口通过；强制仅 X25519 的小 ClientHello 在公网 EOF，隔离环境成功。同配置临时开放 443 时两种 ClientHello 均 EOF，容器内 HTTPS 正常，已撤销临时 443 映射、保留 1896。iOS URLSession 尚未验证 ECH，不能依据服务端自测切换客户端入口；②sslip.io 曾被 DNSPod 拦（同款 webblock）不可用；③≤1GB VPS 编译 Go 会 OOM 卡死，必须预编译镜像；④国内网络曾出现 Docker Hub/Go proxy/pip 无法直连，已配镜像加速 + goproxy.cn + 清华源；⑤整点轮询依赖 NTP 时钟同步——VPS 装机默认无 NTP（chrony 已补装），时钟漂移会让整点采样与真实时间错位

## 维护本文件

多个不同 agent 共用本文件作为项目知识来源。用户拍板的偏好、实测出的平台坑、接口字段的真实语义等**项目级结论写进本文件对应小节**，不要只存在某个 agent 的私有记忆里；写明原因，附上被否决的方案，避免后来者重走弯路。

## 其他

- `scripts/generate_app_icon.swift` — 程序化生成 App 图标：`swift scripts/generate_app_icon.swift`（改图标后需重跑）
- App 图标：原版「不高山上」图标整体倒置 180°（倒山；源图 `scripts/original-app-icon.png`，生成脚本自动取用）
- 检查更新走 GitHub Releases/TestFlight 链接，不做应用内自更新
- 范围外（不做）：桌面平台、Android 专属功能、F-Droid 类打包
- 许可：原项目 AGPL-3.0，本仓库作为衍生作品须以同协议开源
