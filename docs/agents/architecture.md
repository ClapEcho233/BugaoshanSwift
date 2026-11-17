# 认证、时间与数据层约束

`AGENTS.md` 的分册：三层认证（含四处移植缺口与页面登录门）、关键移植约束（CookieClient、日志脱敏、北京时间、教学周与学期边界、SQLite schema）。改 `Core/`、认证流程、时间计算、数据库前必读。

## 三层认证（核心，改动需格外谨慎）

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
  - 验证方法：`xcrun simctl spawn <UDID> defaults write <容器>/Library/Preferences/io.github.ClapEcho233.BugaoshanSwift scu_login_timestamp -int <两小时前>` 把本地 TTL 拨过期（续期成功后会写回当前时刻，无需复原），再 `simctl openurl … bugaoshan://open/qe` 冷启动直达综测，按 0.6 秒截图 + `log stream --level info --predicate 'subsystem == "io.github.ClapEcho233.BugaoshanSwift"'` 看续期路径。综测 token 本身过期的情形（并发恢复）无法在主模拟器上人为制造，靠 `XscQeTests.testConcurrentRecoveriesShareOneSso` 兜住。另：单测宿主是 App 本体，但 2026-11-09 起 App 认得出自己是测试宿主（`AppRuntime.isHostingUnitTests`）、不走启动序列，跑测试不再用模拟器里的真实登录态续期

## 关键移植约束

- **SQLite schema 与 Flutter 版逐字段一致**（见 `docs/notes/data-model-map.md`）——小组件直读该库，改 schema 必须同步 Widget 与迁移逻辑
- **CookieClient 语义复刻 Dart 版**：内存 per-host cookie jar、手动重定向（≤10 跳）、跨源敏感头剥离；有 `StubURLProtocol` 单测基准
- **日志与错误文案里的 URL 一律先过 `AuthLogRedactor.redactURL`**（2026-10-25，排查时发现 SSO 跳转日志带 id_token/access_token JWT——含姓名、手机号、邮箱——以及 CAS ticket、OAuth code，而认证日志可在开发者页导出分享）：只留 scheme://host/path，丢 userinfo 与 `;jsessionid` 矩阵参数，query/fragment 只留参数名、值换成 `***`；只记 host + path 时用 `redactedPath`（`URL.path` 含 `;jsessionid=…`）。与 Go 版 `server/internal/httpclient` 的 `RedactURL` 同一口径、同一组测试向量（`CookieClientTests` ↔ `redact_test.go`），改一侧同步另一侧。`AuthLogRedactor.apply` 的规则只是兜底（已知参数名 ticket/code/state/*token/jsessionid、裸 JWT），不能替代 redactURL
- 网络解析（zhjw 教务 HTML+AJAX JSON 混合）需 fixture 测试；周次/节次解析规则以 `docs/notes/data-model-map.md` 第 3 节为单一事实来源
- 页面模式约定：登录门（未登录占位/自动登录中，见「三层认证」末条的 `ScuSessionGate`）→ loading → 错误重试 → 数据；**有缓存时刷新失败保留旧数据**
- **时间一律按北京时间换算成绝对时刻再比较**（`Core/Utilities/BeijingTime.swift`，固定 UTC+8；用户要求「用 UTC 时间而不是只看时间数字」）：学校的日期串（开学日/校历/考试日 yyyy-MM-dd）、节次表 HH:mm、二课/综测等服务端时间都是北京钟面时间。`ScheduleConfig.parseDate/formatDate`、`Date.dartWeekday/startOfDay/days(since:)`、`currentSection`、`sectionInterval`、`ExamInfo.interval`、`CcylSignDate.parse` 均已按北京日历实现；**不要**用 `Calendar.current`、`TimeZone.current`、不设时区的 `DateFormatter` 或 `Date.formatted()` 处理学校时间（展示用 `BeijingTime.format` / `Date.FormatStyle….beijingTime`）。根视图注入了 `.environment(\.timeZone, BeijingTime.timeZone)`，DatePicker 等系统控件也按北京日历取值；小组件不共享 App 代码，用自己的 `schoolCalendar`。本机模拟器跟随 Mac 时区（UTC-7），时区类 bug 在模拟器上就能复现；单测切 `NSTimeZone.default` 到东西两侧外国时区验证（`BeijingTimeTests`）
- 校历事件 `isActive/isFinished`、学期 `isDateInSemester` 按北京「日」比较（传任意时刻都行）：早先与末日零点比较，末日白天被误判为已结束
- **「某天属于第几教学周」只有一个口径：`ScheduleConfig.teachingWeek(of:semesterStart:)`**（静态版供校历复用；实例版 `teachingWeek(of:)` 不钳制，`getCurrentWeek` = 它钳到 ≥1），是 `dateForCourseDay` 的逆映射——教务把周日挂到下一个周一所在的周。主页、课表页「本周/当前第 N 周/未开学」、网格今天高亮、校历页「当前第 N 周」（`AcademicCalendarSemester.getCurrentWeek(on:)`，1...totalWeeks 外返回 nil）都用它；小组件不共享代码，`computeTeachingWeek` 是同一公式的复制（改一侧必须同步另一侧）。**不要**再用「距开学天数 / 7 + 1」：周一开学的学期（如 2026 秋 08-31）每个周日会少算一周，周日显示的是另一天的课；周日开学的学期两种算法恰好一致，所以老测试没暴露
- 学期边界跟着同一映射走：**末日 = 第 totalWeeks 周的周六**（`ScheduleConfig.semesterEndDate(start:totalWeeks:)` = `dateForCourseDay(totalWeeks, 6)`；`semesterEndDate`、`AcademicCalendarSemester.endDate`、小组件 `computeSemesterEndDate` 同一公式），**学期内 ⟺ 教学周在 1...totalWeeks**（`isDateInSemester` = `getCurrentWeek(on:) != nil`，小组件 `WidgetAcademicCalendar.isBetweenSemesters` 同样按周次判学期内/已结束/未开始）。周日开学时与旧公式「start + 周数×7 − 1」逐日一致；周一开学时末日早一天（2026 秋 = 2027-01-16 周六，与校历考试周结束、01-17 起寒假吻合；旧公式把 01-17 周日算作学期内、按周次却是第 21 周），开学前一天的周日（08-30）属第 1 周、算学期内。主页 `HomeSchedule.status` 直接按 teachingWeek 判断，与这套边界天然一致
- 课表页放假页（末周之后多一页「放假中」）由 `ScheduleConfig.isOnVacation(on:schedules:)` 判定：当前课表教学周 > totalWeeks（晚于末日），且另有课表在末日之后开学、今天早于其中最早一个的**开学日**（按北京日比较）；没有后续课表不显示。与 Flutter `_computeShowVacationPage` 同一规则；小组件不用这条，学期外一律按主页口径显示「放假中/未开学」（见 `ui-widgets.md`）。下学期一端按开学日而非教学周：周一开学时开学前一天的周日仍算放假，与小组件、主页 afterTerm 的开学倒计时（`findNextSemester` 比开学日）一致。放假中冷启动/切表/「回到本周」直接落到放假页（同 Flutter `_indexForToday`），副标题状态「放假中」描述今天、翻回各周照样显示

## 验证码识别（`Core/OCR/`）

知到的滑动验证码不走 OCR；独立账号与官方 H5 票据接入见本文末节及 `docs/notes/zhidao-integration.md`。

- 两个识别器：`DdddOcrRecognizer`（ddddocr 的 CRNN 模型移植到 CoreML，优先）与 `ScuOcrLite`（质心模板 + `model.scuocr`，前者返回 nil 时回退）。`AppEnvironment` 的 `ocr` 闭包按这个顺序调；服务端用 ddddocr sidecar
- 预处理不能用 CoreGraphics 缩放：macOS / iOS 的缩放核不同，模型对插值敏感（已实测），所以是纯浮点的 Lanczos3
- **模型权重以 FP16 存储、加载时还原成 FP32 计算**（2026-11-09，`scripts/ocr_fp16_weights.py`，54 MB → 27 MB；1.2 版 IPA 60 MB 里 54 MB 是这个模型）。做法是把每个大权重常量换成 `constexpr_cast`；在 528 个输入（8 张真实验证码及其平移/缩放/亮度/噪声扰动、纯噪声）上与 FP32 原模型解码结果全部一致，模拟器上 `DdddOcrRecognizerTests` 8/8
  - **被否决**：coremltools 的「FP16 计算精度」转换——同一批输入有 3 个结果不同（卷积按半精度计算，误差逐层累积），而且 LSTM 在这代模型规格（iOS 16 opset）里只支持 FP32，它的 16.8 MB 权重不会被压缩，只能到 35 MB
  - **还没做、要用户决定**：模型里 33.6 MB（FP32）是 8210 类的输出层，验证码只用 36 个字符加 blank。裁成 37 类后模型约 10 MB，但原本因为出现其他字符而返回 nil（回退 ScuOcrLite）的少数情形会变成给出一个猜测
- 换模型后 Xcode 增量构建一般会重新编译模型；验证时确认装进模拟器的 App 里 `DdddOcr.mlmodelc/weights/weight.bin` 是新的（看大小和时间），再信测试结果（看错 DerivedData 目录会以为没生效，见 `build.md`）

## 知到独立账号（`Core/Integrations/Zhidao/`）

- 2026-11-16 用户只要求 App 后端的登录、课程查看、签到。`AppEnvironment.zhidao` 在已有依赖构造之后创建，不挂 `ScuAuth/AuthBus/AuthCoordinator`，不改原认证初始化顺序，不自动启动或预热。DEBUG 下启动参数 `-ZhidaoMock` 时这一行换成接本地桩的客户端（`ZhidaoMock.client()`），其余不变。前端页面见 `docs/agents/ui-campus.md`「知到」，协议边界见 `docs/notes/zhidao-integration.md`。
- Keychain：`zhidao_session_v1` 是最小原生会话，`zhidao_device_id_v1` 是生成一次后保留的 FDN-UUID。不要复用研究包的实际设备 ID，不保存密码；退出学校账号不清知到。「清除所有数据」调用知到本地 logout，保留设备标识，避免频繁换设备。
- `ZhidaoClient` actor 合并相同输入的登录、用代次丢弃退出/换账号后的迟到结果、串行排列 Keychain 写入、禁止同一签到并发提交。签到前重读详情，仅用户主动操作可提交，不自动重放，不拿服务器教师手势或签到中心当作用户输入。
- 暂无自动 JWT refresh：HTTP 401 只清知到会话并要求交互登录；403 不清会话，未知业务码不猜成过期。独立 ephemeral URLSession 不共享统一认证 cookie，不跟随重定向。
