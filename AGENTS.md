# AGENTS.md

面向 coding agent 的项目指南。本文件只放**每次都要知道**的内容：全局规则、核心命令、目录结构和分册索引。各区域的约定、被否决的方案、实测坑在 `docs/agents/` 的分册里——**动手前按「分册索引」读对应分册**，它们与本文件同等效力。

## 项目概述

**不高山下（Bugaoshan）** — 四川大学校园助手 iOS App（移植自开源项目「不高山上」）。本仓库是 `/Users/clapecho233/Files/Work/Bugaoshan`（Flutter 版，即原项目「不高山上」，301 个 Dart 文件）的 **iOS 原生重构 + 改进**，Swift + SwiftUI，液态玻璃设计语言。

- Bundle ID：`io.github.ClapEcho233.BugaoshanSwift`（与官方 Flutter 版不互通，无数据迁移）
- 部署目标：iOS 27.0，**仅 iPhone**（2026-11-09 用户决定关闭 iPad：界面没有为 iPad 适配过，iPad 上以兼容模式运行；`TARGETED_DEVICE_FAMILY = 1`）
- 语言约定：**代码标识符英文，注释/文档/提交信息中文**

## 必守规则

在哪个区域都适用；细节与原因见括号里的分册（都在 `docs/agents/`）。

- **构建/测试/运行一律用 xcode MCP 工具（`mcp__xcode` 命名空间），禁止 `xcodebuild` CLI**（本机 xcode-select 指向 CommandLineTools，CLI 跑不起来）。改代码后必须跑受影响模块的测试。（`build.md`）
- **保持零 warning**。主 App 已开严格并发检查（`SWIFT_STRICT_CONCURRENCY = complete`），并发类问题都会报出来，不要靠关掉设置绕过。（`build.md`）
- **UI 约定是用户逐条拍板的，不要推翻**：改任何页面前先读它的分册，里面写明了被否决的方案。
- **不要改变 `AppEnvironment` 的初始化顺序**；三层认证改动要格外谨慎，改后必跑认证测试。（`architecture.md`）
- **学校时间一律按北京时间换算成绝对时刻**（`BeijingTime`）：不用 `Calendar.current`、`TimeZone.current`、不设时区的格式化；「某天属于第几教学周」只有 `ScheduleConfig.teachingWeek` 一个口径。（`architecture.md`）
- **SQLite schema 与 Flutter 版逐字段一致**，小组件直读该库；小组件不共享 App 代码，同一公式改一侧必须同步另一侧。（`architecture.md`、`ui-widgets.md`）
- **日志与错误文案里的 URL 先过 `AuthLogRedactor.redactURL`**。（`architecture.md`）
- **页面一律不直接用 `.refreshable`**；页面模式是 登录门 → loading → 错误重试 → 数据，有缓存时刷新失败保留旧数据。（`ui-patterns.md`）
- **新增界面文案要在字符串目录里补英文**；运行时才拼出来的键标 manual，stale ≠ 没用。（`localization.md`）
- **逆向接口先核对真实响应再改 UI**；字段语义拿不准去查 H5 源码，查不到宁可不展示。（`reverse-apis.md`）
- **模拟器里常驻用户本人的真实登录态与真实守护连接**：验证时不点断开、删除数据、上传凭据等会改服务端或清令牌的操作；创高不提交真实运动、不用真实账号连接守护或登录志愿四川，真实联调要用户当次明确授权。（`build.md`、`server.md`、`ui-campus.md`）
- **选课的任何测试都不碰用户本人的课**（用户 2026-12-16：「要真实测试就随便新选一个课，用那个课做测试，不要用我选的课测试」）：要真实测试，就随便新选一门用户没选过、时间不冲突的课，全程只用这门课测（选、退、换、抢课队列都用它），测完退掉，并核对原有已选课程一门不少；用户已选的课一门都不碰。只读查询（课程列表、已选列表）不在此限；界面验证用模拟数据 `-CourseSelectMock`。（`reverse-apis.md`、`ui-academic.md`）
- **服务端的镜像发布由用户决定**，不要自动发布；用户叫发布镜像时，发完就顺手升级线上服务器，不用再问（2026-12-16 用户要求，步骤见 `server.md`）。（`server.md`）
- 语言约定见上：代码标识符英文，注释/文档/提交信息中文。

## 构建与测试

Xcode 27.2，模拟器测试（首选 iPhone 18 Pro，iOS 27.2）。前提：Xcode 已打开本项目；未打开时先 `xcode_XcodeOpenWorkspace` 打开 `BugaoshanSwift.xcodeproj`。

- 编译：`xcode_BuildProject`（失败时用 `xcode_GetBuildLog` 取日志）
- 单元测试（改代码后必须跑，至少跑受影响模块的测试）：`xcode_RunAllTests`；只跑一个测试类（更快）：`xcode_RunSomeTests`（`xcode_GetTestList` 查全部用例）
- 单文件编译诊断：`xcode_XcodeRefreshCodeIssuesInFile`
- 运行与停止 App：`xcode_RunProject` / `xcode_StopProject`；模拟器交互：`xcode_DeviceInteraction*`
- 服务端（`server/`，独立 Go module）：`cd server && go vet ./... && go test ./...`，与 Xcode 无关；推到 main 且改了 `server/` 时 GitHub Actions 也会跑一遍（`.github/workflows/server-test.yml`）

Targets：`BugaoshanSwift`（主 App）、`CourseWidgetExtension`（WidgetKit 小组件）、`BugaoshanSwiftTests`、`BugaoshanSwiftUITests`。SPM 依赖：SwiftSoup（HTML 解析）、BigInt（SM2 大数运算）、GRDB（SQLite）。

拿准确的 warning 列表、模拟器与预览的实测坑、深链与模拟数据的验证办法、导出 IPA、工程配置要点都在 `docs/agents/build.md`。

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

权威规范是 Flutter 版 `docs/architecture/authentication.md` 的 16 条不变量（single-flight、principal 绑定、登出代次、有限重试等），必须完整保留。冷启动会话恢复、页面登录门（`ScuSessionGate`）、子系统重放、续期失败归类等细节见 `docs/agents/architecture.md`。

### 目录结构

```
BugaoshanSwift/
├── App/                  # 入口、DI 容器、根视图、主题
├── Core/
│   ├── Auth/             # 三层认证（ScuAuth、各子系统、AuthCoordinator）
│   ├── Crypto/           # SM2/SM3（自研移植）、ZhhqCrypto（AES-128-CBC）
│   ├── Networking/       # CookieClient（per-host cookie jar + 手动重定向≤10跳）、HTTPTransport
│   ├── OCR/              # 验证码识别：DdddOcrRecognizer（ddddocr CoreML，优先）+ ScuOcrLite（质心模板，回退）
│   ├── Models/           # Course、AcademicCalendar、ScheduleConfig
│   ├── Storage/          # GRDB DatabaseService（schema 与 Flutter 版一致）、PageSnapshotCache（页面本地快照）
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
CourseWidget/             # WidgetKit 小组件（5 个，见 `docs/agents/ui-widgets.md`）：App Group 直读 SQLite + App 镜像的考表/房间/校历
```

## 测试约定

- 单测在 `BugaoshanSwiftTests/`，网络层测试用 `StubURLProtocol.swift` 打桩，**不发真实请求**
- 单测注入 App 进程运行，但 App 本体认得出自己是测试宿主（`AppRuntime.isHostingUnitTests`）、不走启动序列：跑测试不会用模拟器里的真实登录态联网。UI 测试启动的是独立进程，照常启动
- 测试替身（`StubTransport`、`InMemorySecureStore`、`InMemoryDefaultsStore`）在 `BugaoshanSwiftTests/TestDoubles.swift`，不进 App 本体
- 解析器（Parser、WeekParser、JwxtParser、CalendarLocationMapper）、加密（SM2）、认证状态机都有既有测试基准，修改实现前先读对应测试理解契约
- `docs/notes/data-model-map.md` 第 10 节有测试覆盖清单

## 分册索引

改动下列区域前先读对应分册（路径都在 `docs/agents/` 下）。一次改动跨多个区域就都读。

| 要动的地方 | 先读 |
|---|---|
| 构建与测试的细节、模拟器/预览/深链验证、导出 IPA、工程设置 | `build.md` |
| 认证（`Core/Auth`）、网络层、日志脱敏、时间与教学周、学期边界、数据库 | `architecture.md` |
| 界面文案、错误文案、`Localizable.xcstrings` | `localization.md` |
| 逆向接口的解析与字段语义（综测、二课、教务…）、学习通逆向 | `reverse-apis.md` |
| 导航结构、tab bar、Dock、导航栏按钮与标题菜单、「我的」页与设置、校园磁贴长按、App 图标快捷操作（`MainTabView`、`DockRegistry`、`ProfilePage`、`QuickActions`） | `ui-navigation.md` |
| 任何列表页/表单页/图表/sheet 的通用写法：触感与数字过渡、顶栏、下拉刷新、状态覆盖层、页面本地快照、SwiftUI / iOS 27 的坑 | `ui-patterns.md` |
| 主页（`Features/Home`） | `ui-home.md` |
| 课表与课表配色（`Features/Course`） | `ui-course.md` |
| 学业：成绩、考表、计划完成度、体测（`Features/Academic`） | `ui-academic.md` |
| 校园：校历、教室查询、校园网设备、第二课堂、志愿四川（`Features/Campus` 下对应目录） | `ui-campus.md` |
| 守护设置、通知（Bark）、校园跑（`Features/Profile` 守护相关、`Features/Campus/Chingao`、`Core/Server`） | `ui-guardian.md` |
| 小组件（`CourseWidget/`、`WidgetUpdateService`） | `ui-widgets.md` |
| 服务端（`server/`）、镜像发布与部署、创高协议与排查记录 | `server.md` |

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
- **远程（2026-10-27 用户要求，2026-11-10 改）**：GitHub 用 SSH，自建 Gitea 用 HTTPS（2026-11-10 用户告知 Gitea 的 SSH 有问题、默认走 HTTPS；此前两边都是 SSH）。`origin` 从 GitHub（`git@github.com:ClapEcho233/BugaoshanSwift.git`）拉取，推送同时推到 Gitea `https://git.clpeo.me/ClapEcho233/BugaoshanSwift.git` 与 GitHub（两个 `pushurl`，一条 `git push origin …` 依次推两边，标签同理）。GitHub 用 `~/.ssh/clapecho233_ed25519`（`~/.ssh/config` 已配好）；Gitea 的 HTTPS 凭据存在 macOS 钥匙串（`credential.helper=osxkeychain`），agent 推送时带 `GIT_TERMINAL_PROMPT=0`，凭据失效时直接报错，不会卡在输入提示上。某一边被拒或失败时另一边可能已推上，看清是哪个地址报的错再处理，不要强推。远程配置只在本地 `.git/config`，新克隆要自己配：`git remote set-url --add --push origin` 分别加 clpeo 与 GitHub 两个地址（只加 clpeo 一个会把默认的 GitHub 推送顶掉）。用户先试过从 git.clpeo.me 拉取后又改回：fetch 地址不是 GitHub 时 `gh` 认不出仓库，发版命令都得带 `-R`
- 提交信息用中文；只 `git add` 本次改动的文件，不要 `git add -A`（`build/`、`.pi/`、`.claude/` 已在 `.gitignore` 里，但工作区常有别的 agent 没提交的改动）
- 会有多个 agent 并行开发同一仓库：提交前 `git status` / `git diff --staged` 确认只含自己的改动；推送被拒时 `git pull --rebase` 后再推，不要强推
- 发布版本（1.3 起）：先把 8 处 `MARKETING_VERSION` 改成新版本号、`CURRENT_PROJECT_VERSION` 加 1，提交「发布 X.Y：版本号 X.Y (N)」，打同名轻量标签（不带 v）并推送，再 `gh release create X.Y --title "不高山下 X.Y" --notes-file …`（说明按新功能/改进/修复/升级须知/说明分节）。发布后 `.github/workflows/release-ipa.yml` 自动在 GitHub 的 `xcode-27` 镜像（部署目标 iOS 27 需要 Xcode 27，`macos-26` 镜像只有 Xcode 26）上编不签名的 Release 归档，ad-hoc 签名内嵌 App Group entitlements 后打包 `BugaoshanSwift-X.Y.ipa` 传到该 Release。App 版本号与标签不一致时工作流直接失败：App 内检查更新拿最新 Release 标签比本机版本号，对不上会一直提示有新版。补传/重传：`gh workflow run release-ipa.yml --ref main -f tag=X.Y`。仓库是私有的，macOS 运行器按 10 倍分钟计费

## 维护本文件与分册

多个不同 agent 共用本文件和 `docs/agents/` 分册作为项目知识来源。用户拍板的偏好、实测出的平台坑、接口字段的真实语义等**项目级结论写进对应分册**（没有合适的分册就新建一个，并登记到上面的「分册索引」），不要只存在某个 agent 的私有记忆里；写明原因，附上被否决的方案，避免后来者重走弯路。

本文件只放全局规则、核心命令与索引，**不要把某个页面或某次排查的细节写回这里**：2026-11-10 拆分前它有 7.4 万字符，每个 agent 每次会话都要全量加载。

## 其他

- `scripts/generate_app_icon.swift` — 程序化生成 App 图标与 5 套备用图标（「我的 → App 图标」）：`swift scripts/generate_app_icon.swift`（改图标后需重跑）
- App 图标：原版「不高山上」图标整体倒置 180°（倒山；源图 `scripts/original-app-icon.png`，生成脚本自动取用）
- 检查更新走 GitHub Releases/TestFlight 链接，不做应用内自更新
- 范围外（不做）：桌面平台、Android 专属功能、F-Droid 类打包
- 许可：原项目 AGPL-3.0，本仓库作为衍生作品须以同协议开源
- `scripts/ocr_fp16_weights.py` — 把验证码识别模型的权重压成 FP16 存储（54 MB → 27 MB，计算仍是 FP32）；换模型后重跑，并用 `DdddOcrRecognizerTests` 复测
