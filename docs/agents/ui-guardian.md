# UI 约定：守护设置、通知与校园跑

`AGENTS.md` 的分册（用户已拍板，不要推翻；被否决的方案都写在条目里）。改 `Features/Profile/` 的守护与通知页、`Features/Campus/Chingao/`、`Core/Server/` 前先读；服务端一侧见 `server.md`。

## 守护设置页（`Features/Profile/GuardianSettingsPage.swift` / `ElectricityGuardianPage.swift`）

- 2026-10-17 用户要求：守护已不止电费一种，配置服务器的入口叫**「守护」**（图标 `shield.lefthalf.filled`），不再叫「电费守护」。入口在「我的」页（2026-11-11 起，行尾写连接状态；原先在 我的 → 设置 里，见 `ui-navigation.md`）。「守护」页只管服务器这一层：未连接 = 介绍（各守护功能行 + 密码加密说明）+ 服务器地址 + 当前统一认证账号（本机保存了同学号密码时免输，否则或保存的密码被拒时显示密码框）+ 底部通栏「连接并验证」，被动断开（旧令牌作废/到期/被吊销）时分区首行橙色提示原因；已连接 = 连接状态卡（已连接/正在连接/无法连接；下方地址、学号各占一行并带小图标——挤在一行时地址被中间截断读不出域名，用户反馈过）→「守护功能」→「通知」（进入通知页，行尾显示 Bark 已配置/未配置/服务器需更新）→「服务器」（已连接设备、断开连接、删除服务器上的全部数据，二次确认）。连接协议与客户端行为（续期、401、退出登录/换学号自动断开）见 `docs/guardian-auth.md`「客户端实现」
- 「守护功能」每项一行：图标块复用 `DockItemIcon`（电费守护借 `balance_query`、校园跑借 `chingao` 的图标与色）+ 名称 + 第二行状态色点与摘要（电费「运行中 · 最近采样 N 分钟前」等，校园跑「定时已开启 · 下次 …」「正在跑步 · 预计 … 提交」「服务器版本过旧，需更新镜像」），点按进入各自页面。摘要口径与功能页头部一致：电费用 `ElectricityGuardHealth`，校园跑用 `ChingaoOverview`（页面里另持一个 `ChingaoModel.live` 只调 `refresh()`，并传给「校园跑设置」页共用，保存后摘要即更新）。守护页的功能行进的是**配置页**（电费守护 `ElectricityGuardianPage`、校园跑设置 `ChingaoGuardianPage`），不是校园页里的使用页（见「校园跑」小节）。`.task` 在每次回到本页时重拉，所以从功能页返回摘要即更新。**新增守护类型**：在 `featuresSection` 加一行、介绍区加一行；它的提醒在服务端 `notify.Category` 加类别、通知页加开关（见下方「通知（Bark）」）
- 通知（Bark）与服务器断开/删除是服务器级的（电费、上课、综测、校园跑的提醒都由同一服务器经同一份 Bark 配置推送），放「守护」页，不放进某个功能页；「电费守护」子页只留概览（健康度 + 最近采样/阈值/周期）→「统一认证」（账号 + 改密码后「更新密码」= 用新密码重新握手，服务器随之吊销其他设备；没有单独的「上传凭据」，密码随连接握手上传）→「房间与提醒」
- `AppEnvironment` 不转发 `guardian` 的 `objectWillChange`：页面经 `environment.guardian` 读状态不会随之刷新（旧电费守护页的 10 秒延迟刷新因此不上屏）。守护相关页面一律用「外层取 environment → 内层 `@ObservedObject var guardian`」的写法（同 `ChingaoPage`）

## 通知（Bark，`Features/Profile/GuardianNotificationsPage.swift`）

- 2026-10-22 用户要求「不要本地通知，全部使用 Bark 通知」，并增加上课前提醒、综测新活动、综测签到签退、校园跑相关提醒。**App 不发本地通知、不注册 APNs**（`UNUserNotificationCenter`、AppDelegate、`/v1/devices/apns` 均已删除），全部提醒由守护服务器经用户自己的 Bark 推送；协议、类别与各提醒的触发规则见 `docs/guardian-notify.md`
- 「守护 → 通知」页：推送方式（Bark 子页，行尾显示服务器域名或「未配置」；未配置时同分区橙色提示；最近一次投递失败红字）→ 电费守护（余额不足 / 守护异常）→ 课程（上课提醒 + 提前时间 Picker + 下一次提醒 + 立即同步课表，页脚写服务器上的节数与上次同步）→ 综测（新活动 / 签到签退 / 自动报名 + 查询间隔 Picker + 上次查询、下次查询、下一签到时段、「待自动报名 N 个」与最早开始报名时刻，查询失败红字）→ 校园跑。开关两行文字（标题 + 触发说明），**即改即存**（整体 PUT，乐观更新，失败回滚并弹「保存失败」；只采用最后一次保存的回包，快速连点不会被先发的请求覆盖）
- Bark 子页：「Device Key」「服务器」两行带标签的输入框（服务器留空 = 官方 api.day.app，缺协议头补 https://）。**粘贴整条推送地址**（一次变化多个字符）时自动拆出服务器与 Key；逐字输入网址时中途就能解析出半截 Key（实测把 Key 截成「Ab」），所以手输的网址在回车/保存时才拆。底部通栏「保存并发送测试通知」：先用草稿发测试通知（Key 无效时服务器报错、不保存），通过后才保存。页脚说明里**不要写示例网址**——Text 的 Markdown 会把它渲染成可点的绿色链接
- 上课提醒的课程由 App 上传（`CourseReminderPlanner` 逐日取 `HomeSchedule.entries`，与主页同一口径），服务器只按绝对时刻推送，不重复实现教学周算法；上传时机与去重（输入指纹，12 小时兜底）见 `docs/guardian-notify.md`
- 开发者页「推送测试」（`GuardianPushTestPage`，用户要求）：逐类或「全部发送」，服务器用正式提醒的同一文案模板生成示例（标题带「【测试】」），类别列表两侧一致（`api.TestKinds` ↔ `NotifyTestKind`，单测核对）。**新增提醒类别时**：服务端加 `notify.Category`、`styles`（分组/级别/跳转）、`Settings.Categories` 字段与 `TestKinds` 示例；App 加 `NotifySettings.Categories` 字段、通知页开关、`NotifyTestKind` 与开发者页一行
- **综测查询间隔与自动报名（2026-11-04 用户要求）**：查询间隔可选 1/2/3/5/10/15/20/30 分钟、1/2 小时（都整除一天），服务器在间隔整点之后 2~3 秒查询（活动多在整点开放报名）；「自动报名」开关打开时先弹确认（从开关弹出，写明会替你报名、开启前已开放的活动不报），关闭不确认。字段 `qe_poll_minutes`/`qe_auto_apply` 在 Swift 里是可选值：旧服务器回包没有这两个键 → 不编码（服务端拒收未知字段）、不显示这两行、页脚保持「每 15 分钟」旧文案。自动报名结果的推送类别 `qe_apply` 没有单独开关，随自动报名开关。规则见 `docs/guardian-notify.md`「综测提醒」
- 验证：Debug 启动参数 `-NotifyMock unset|ready|apply|legacy`（`NotifyMockService`，内存数据、不连守护服务器，推送测试只模拟成功；apply = 每分钟查询 + 已开自动报名，legacy = 旧服务器没有间隔/自动报名字段）；「守护」页本身仍要真实连接才显示通知行。主模拟器未连接守护时（不要为验证去点「连接并验证」，会上传凭据），可临时写 `#Preview` 在闭包里 `UserDefaults.standard.set("apply", forKey: "NotifyMock")` 后构造 `GuardianNotificationsPage`；Form 异步加载，`defaultScrollAnchor(.bottom)`、`.fixedLayout` 加高都看不到下方分区，只能临时把要看的分区挪到最前，验完恢复、删预览文件。主模拟器连的线上服务器是旧镜像时，通知行显示「服务器需更新」、通知页提示更新镜像（App 的通知请求得到 404，无副作用）
- 「选课」开关（2026-12-15）：类别 `course_select`，只在服务器回包带这个键时显示（`Categories.courseSelect` 可选，旧镜像拒收未知字段）。推送测试多一组「选课」（抢到课、抢课需要处理）。选课页本身见 `ui-academic.md`「选课与抢课」

## 校园跑（`Features/Campus/Chingao/`，创高守护前端）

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
- **审核状态（2026-10-22 用户反馈「提交成功」与「审核过」长得一样，只能看审核状态码区分）**：实测保存回包与刚入库时 `isValid=1/checkStatus=0/tip=提交成功，待审核`，审核通过后运动列表变为 `checkStatus=1/tip=有效，纳入考核的跑步次数1次 `（末尾带空格、字段可能是数字）；无效记录为 `isValid=-1/checkStatus=-2`。服务端任务状态仍是 `completed`，App 按 `ChingaoRecord.verdict` 细分：任务行/详情头「待审核」（橙色 clock，同 App Store「等待审核」惯例）/「审核通过」（绿色 checkmark）/「无效」，创高成绩徽标同口径（`.valid` 只用于未收录的审核状态码，这时详情页才显示「审核状态码」行）；上游 tip 在详情「说明」行原样展示。创高成绩列表上游按时间升序，界面改为最新在前（`ChingaoRecord.newestFirst`）。待审核的任务由服务端后台跟进，见 `server.md`「审核跟进」
- 验证：Debug 启动参数 `-ChingaoMock setup|idle|running`（`ChingaoMockService`，内存数据、不连守护服务器、不发任何请求；idle 的跑步任务依次为待审核/无效/审核通过）截图各状态：`xcrun simctl launch booted io.github.ClapEcho233.BugaoshanSwift -ChingaoMock idle` → 校园 → 校园跑（配置页点右上角齿轮；守护页里的校园跑行也用模拟数据，但守护页本身仍要真实连接才显示功能行），验完不带参数重新启动。**界面验证不要用真实账号开始跑步或上传凭据**；真实联调需用户明确授权，既有单次测试授权均已执行完（见 `server.md`）
- `Text(cond ? "甲" : "乙")` 会推断成 `String` 走 verbatim、不本地化（`TextFunnelLocalizationTests` 会拦）：写成 `cond ? Text("甲") : Text("乙")`
