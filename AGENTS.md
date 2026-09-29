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
CourseWidget/             # WidgetKit 小组件：App Group 直读 SQLite，4 尺寸+锁屏
```

### 关键移植约束

- **SQLite schema 与 Flutter 版逐字段一致**（见 `docs/notes/data-model-map.md`）——小组件直读该库，改 schema 必须同步 Widget 与迁移逻辑
- **CookieClient 语义复刻 Dart 版**：内存 per-host cookie jar、手动重定向（≤10 跳）、跨源敏感头剥离；有 `StubURLProtocol` 单测基准
- 网络解析（zhjw 教务 HTML+AJAX JSON 混合）需 fixture 测试；周次/节次解析规则以 `docs/notes/data-model-map.md` 第 3 节为单一事实来源
- 页面模式约定：登录门（未登录占位/自动登录中）→ loading → 错误重试 → 数据；**有缓存时刷新失败保留旧数据**

### 字符串目录（`BugaoshanSwift/Localizable.xcstrings`）

- 源语言 zh-Hans、键为中文原文，另有 en 翻译；编译器（`SWIFT_EMIT_LOC_STRINGS`）只提取「字面量直接处于本地化位置」的键，每个 stale 条目在 Xcode 里算一个 warning
- **stale ≠ 没用**：运行时 `LocalizedStringKey(变量)` / `NSLocalizedString(变量)` 查的键编译器看不到，会被标 stale，删掉则英文界面回退中文。这类键必须标 `"extractionState" : "manual"`（Xcode 不会把 manual 标 stale）。当前动态键来源：`DockRegistry.all` 标签与 `campusSections` 分组名（AppConfig）、星期列头「一…日」（CourseGrid / 校历）、`QeFiveEduType.label` 及其拼接键「X成绩」（QePages 维度分段/报告页）、`serviceAppCatalog` 的 title/desc、主题色 `presets` 名；新增这类数据源时要在目录里手动登记并标 manual
- 其余 stale 条目（源码已不再引用，或只以普通 `String` 赋值、经 `Text(String)` verbatim 展示）直接删除。判定依据用编译器产物而非 grep：DerivedData 里 `BugaoshanSwift.build/Objects-normal/arm64/*.stringsdata` 的 `key` 集合即实际提取集合（**stringsdata 是 JSON，直接解析**，别按二进制描；Intermediates 会残留已删文件/旧版源码的 stringsdata，把真 stale 误判为「仍被引用」——它只能证明「有引用」，判定「不再引用」需再过一道源码 grep/IDE 索引复核）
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
- 综测五育活动数**自算，不用** `GetIndex.FiveEduColumn`（服务端统计与实际签到对不上）：已报名，且需要签到的已签到、需要签退的已签退才计入，实现为 `QeFiveEduTally.byAcademicYear(getAllParticipatedActivities())`；活动列表 status 1=可参与、2=已参与。将来若发现能直接标明「已计入」的字段，改用它并告知用户
- 正则移植坑：HTML 属性值要按引号类型分组匹配——单引号属性（`value='…'`）内可合法含双引号（JSON），`[^'"]*` 会截断，须用 `([^']*)`；zhjw `xkxx` 数组元素是多门课的 map，需遍历全部 key/value
- **已知环境限制（非代码 bug）**：service.scu.edu.cn、dekt.scu.edu.cn 的创宇盾 WAF 按出口 IP 拦截（HTTP 483，与 UA/客户端无关），代理/VPN 下办事大厅、无感认证、第二课堂绑定不可用，校园网/移动数据正常；App 对 483 已给「断代理换网」提示

## UI 约定（用户已拍板，不要推翻）

### 导航与 tab bar

- tab bar 与 tab 根页面同层：push 二级页时新页面连同 tab bar 一起盖过去。结构固定为 `NavigationStack { TabView { … }.toolbar(.hidden, for: .navigationBar) }`（见 `App/MainTabView.swift`），**不要**改成每个 tab 各自一个 NavigationStack（tab bar 会浮在二级页上，用户否决过）
- 因此根页面标题/操作只能放在页面内容里：课表页内顶栏用 `.buttonStyle(.glass)` 圆钮 + Menu 标题菜单；校园/我的用内容内 largeTitle，左缘对齐 16pt
- 已实测排除的方案：每 tab 独立栈 + UIKit `hidesBottomBarWhenPushed`（SwiftUI 在中间插了 TabHostingController，无效）；外层栈里每 tab 再套 NavigationStack（被压平，导航栏不显示）；`.toolbar(.hidden, for: .tabBar)`（胶囊先行退场、转场生硬）
- 二级页内嵌 TabView（如第二课堂）时 `Tab(role: .search)` + `.searchable` 不出搜索框，改用 `.safeAreaBar(edge: .top)` 放页内搜索框

### 原生化 ≠ 全部塞进列表

用户要原生控件、符合 HIG，但信息密度与扫读效率优先。被否决过：成绩统计改成 LabeledContent 逐行、签到/签退拆两行按钮、校历换系统 UICalendarView、同一分区叠两个分段控件。

- 多个并列数字 → Grid/HStack 大数字 + caption 标签（与「我的」页统计行同一视觉语言）
- 成对操作 → 同一行并排按钮；主操作 → 底部 `.safeAreaBar(edge: .bottom)` 通栏玻璃按钮
- 分段控件/筛选条 → 顶部 safeAreaBar，不放 `ToolbarItem(.principal)`；年份/学期切换 → `toolbarTitleMenu`
- 次要维度（如照明/空调）收进分区标题行的 `.pickerStyle(.menu)`；自定义日期范围用系统「开始/结束」两行 DatePicker，不要并排大号日期胶囊
- 趋势折线图纵轴贴合数据（不从 0 起），只留水平网格
- 图表切换时间范围/类型时，坐标域与数据必须同一帧更新：历史一次读全、内存按范围筛选（见 `BalanceQueryPage` / `BalanceTrendMath.records`）。按范围 `onChange` 异步重读库会先按新坐标域画旧数据、回读后再跳一次（电费趋势图曾因此「抽搐」）；空态占位与图表同高、统计行常驻，避免分区高度随范围跳动
- 并排的余额/统计大数字可点击单独刷新（同「我的」页标签行）：`.buttonStyle(.plain)` 让同一行多个按钮各自响应，刷新中数字 `.redacted(.placeholder)`，失败保留旧值并提示

### 列表页骨架（`App/ListPageSupport.swift`）

- **顶部控件栏用 `.pinnedTopBar { … }`**（原生 safeAreaBar，内容滚入呈系统毛玻璃——用户明确要这个效果），**下拉刷新用 `.listRefreshable` 代替 `.refreshable`**。原因：iOS 27 下 List 默认登记为导航栏内容滚动视图，刷新控件由导航栏托管，转圈压在控件上、下拉把控件一起推下、刷新后列表永久上移。被否决的替代：控件放 List 首行（会随下拉被拉下来）、VStack 把控件放列表外（没有毛玻璃）、`ToolbarItem(.subtitle)`（标题被挤小）
- 加载/错误/空态：单一稳定 List + `.overlay { ListStateOverlay(…) }`，不要在 Group 里切换整个视图（会重建导航栏，按钮/分段动画被截断）
- iOS 27 空 List 不画 insetGrouped 灰底：状态覆盖层自带 `.stateOverlayBackground()`，且只能挂在「确实在显示」的分支上——对可空内容整体加 frame/background 会渲染整页底色、盖住列表
- 分段切换两个不同视图时外层用 `ZStack` 而非 `Group`（Group 会把 safeAreaBar 分发到各分支，分段控件随分支重建、动画被截断）；更好的做法是共用一个 Form/List 按 tab 换分区，各 tab 状态由页面持有的 ObservableObject 保存（参考宿舍报修页）

### SwiftUI / iOS 27 实测坑

- List 行内复合布局里不要用 `Label`（放进 HStack 或 LabeledContent 值位会吞标题、行高暴涨、图标被放大成行图标尺寸）：手排 `Image + Text`，参考 `CcylPages.swift` 的 `CcylInfoRow`；小状态点用 `Circle().frame(width: 8, height: 8)`。整行就是一个 Label 时照常用
- `confirmationDialog` 在 iOS 26+ 是从来源视图弹出的气泡：挂在触发它的按钮上，挂页面根部会指向顶部卡片
- 与系统灰底控件（如 compact DatePicker）并排的 `.bordered` 按钮不要 `.tint(.primary)`：tint 会把底色染成 primary 低透明度填充、深一档；要黑字就用 `.foregroundStyle(.primary)`
- `ShapeStyle` 没有 `.accent` 成员，用 `Color.accentColor`；tab bar 收起用 `.tabBarMinimizeBehavior`
- WKWebView 不是 KVC 合规的：绝不能 `setValue(_:forKey:)` 自造属性（通知页曾因此必崩）；`estimatedProgress` 用 `NSKeyValueObservation` 回调直接更新 `@State`

## 权威参考文档

| 文档 | 用途 |
|---|---|
| `docs/refactoring-plan.md` | 重构总方案、模块分层、范围外功能（先读） |
| `docs/notes/data-model-map.md` | 数据层逐字段对照（模型/SQL/解析规则，单一事实来源） |
| `docs/notes/ui-map.md` | UI 结构对照 |
| `docs/notes/auth-api-map.md` | 认证与 API 端点对照 |

涉及数据格式、解析规则、认证流程的改动，**先查上述文档再动手**；文档与 Flutter 版源码冲突时以文档为准。

## Git 工作流

- 单人项目：用户说「提交推送」时直接在 `main` 上提交并 `git push origin main`，**不开分支、不走 PR**
- 提交信息用中文；只 `git add` 本次改动的文件，不要 `git add -A`（`.pi/`、`.claude/` 等本地目录不提交）
- 会有多个 agent 并行开发同一仓库：提交前 `git status` / `git diff --staged` 确认只含自己的改动；推送被拒时 `git pull --rebase` 后再推，不要强推

## 维护本文件

多个不同 agent 共用本文件作为项目知识来源。用户拍板的偏好、实测出的平台坑、接口字段的真实语义等**项目级结论写进本文件对应小节**，不要只存在某个 agent 的私有记忆里；写明原因，附上被否决的方案，避免后来者重走弯路。

## 其他

- `scripts/generate_app_icon.swift` — 程序化生成 App 图标：`swift scripts/generate_app_icon.swift`（改图标后需重跑）
- App 图标：原版「不高山上」图标整体倒置 180°（倒山；源图 `scripts/original-app-icon.png`，生成脚本自动取用）
- 检查更新走 GitHub Releases/TestFlight 链接，不做应用内自更新
- 范围外（不做）：桌面平台、Android 专属功能、F-Droid 类打包
- 许可：原项目 AGPL-3.0，本仓库作为衍生作品须以同协议开源
