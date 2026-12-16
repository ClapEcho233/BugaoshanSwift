# 守护通知（Bark）

> 2026-10-22 用户要求：「不要本地通知，全部使用 Bark 通知」。守护服务器经用户自己的 [Bark](https://bark.day.app) 推送全部提醒；
> App 不发本地通知、不注册 APNs（免费个人团队本来也没有推送能力，见 `docs/agents/server.md`）。

## 总览

```
App「守护 → 通知」──PUT /v1/notify/settings──▶ notify.Hub（设置存 SQLite notify_settings）
                  ──PUT /v1/notify/courses ──▶ courseguard（上课提醒，15 秒检查一次）
                                               qeguard（综测，按设置的间隔对齐整点后 2~3 秒查询；可自动报名）
电费 guardian / 校园跑 chingaoguard / 上课 / 综测 ──Notify(类别, 标题, 正文)──▶ Hub
Hub：类别开关过滤 → 未配置 Bark 只记日志 → 异步队列 → POST {server}/push（bark-server V2 JSON）
```

- 设置保存在服务器（换设备一致，「删除服务器上的全部数据」一并清空）。未保存过时 Bark 未配置、各类提醒默认开启
- Bark 字段：`device_key`、`title`、`body`、`group`（通知中心分组）、`level`（上课/综测签到为 `timeSensitive`，其余 `active`）、
  `url`（点按跳转 `bugaoshan://open/<Dock id>`，与小组件深链同一入口）、`isArchive=1`
- 投递失败（网络、5xx、429）重试两次（5 秒、30 秒）；4xx（Key 无效等）不重试。最近一次投递结果在通知页显示
- 官方服务器 `https://api.day.app` 会看到推送内容；介意的用户可填自建 bark-server 地址。推送加密（Bark ciphertext）暂未实现

## 提醒类别

| 类别（`notify.Category`） | 触发 | 实现 |
|---|---|---|
| `electricity_low` 余额不足 | 照明/空调低于阈值（滞回，充回阈值 +5 元后重新武装） | `guardian/engine.go` `LowBalanceMessage` |
| `electricity_guard` 守护异常 | 连续 3 次查询失败、登录链降级、恢复 | `guardian/engine.go` |
| `course` 上课提醒 | 上课前 N 分钟（默认 15，1...120） | `courseguard` |
| `qe_activity` 综测新活动 | 「可参与」列表出现没见过、报名未截止的活动；多个合并为一条 | `qeguard` |
| `qe_sign` 综测签到签退 | 签到/签退时段开始时；时段 ≥20 分钟且截止前 10 分钟仍未签再提醒一次 | `qeguard` |
| `qe_apply` 综测自动报名 | 自动报名报上了（一轮多个合并）；重试 3 次仍没报上、或报名截止/活动下架前没报上。**没有单独开关**，随「自动报名」开启（`Settings.Enabled` 读 `qe_auto_apply`） | `qeguard` `appliedMessage`/`applyFailedMessage` |
| `chingao` 校园跑 | 定时跑步开始/未能开始/跳过；提交失败、结果未知、未确认入库、中断；入库结果；审核结果 | `chingaoguard/worker.go` `announce`、`review.go` |
| `course_select` 选课 | 守护服务器抢到课（含换课成功）；需要处理（被教务拒绝、换课回滚失败）；连续登录失效停止抢课。只在 App 选课页运行位置为守护服务器时才有；`timeSensitive`，点按打开选课页 | `xkguard/engine.go` `SuccessMessage`/`AttentionMessage`/`StoppedMessage` |

手动开始跑步的成败在 App 里直接显示，不推送；之后的提交结果照常推送。

## 上课提醒

- **教学周、节次时间以 App 为准**：App 用 `CourseReminderPlanner` 逐个北京日取 `HomeSchedule.entries`（与主页「今天的课」同一口径），
  把**当前课表**未下课的每节课换算成绝对时刻（UTC 毫秒）整体上传，服务器不重复实现教学周算法。课名/教师去噪同主页（`homeDisplayName/Teacher`）
- 上传时机：App 回到前台、课表或课程变动（`CourseProvider.reload` 发 `.courseScheduleChanged`）、通知页打开或打开「上课提醒」开关、手动「立即同步课表」。
  去重看**输入**指纹（服务器 + 学号 + 课表配置 + 课程的 SHA-256），不看「此刻之后」的结果，时间推移不触发上传；输入不变时 12 小时内不重复上传
- 服务器只在 (现在, 现在 + 提前量] 内、尚未提醒过的课推送；去重键（上课时刻 + 课名地点摘要）持久化，重启或重新上传都不会重复提醒；课已开始不补发
- 一学期上限 3000 节、展开 160 天；已结束的课不保存，每小时清理

## 综测提醒

- 服务器用握手时保存的统一认证密码登录（必要时 OCR），`scu.BindSession` 后走 `scdxplugin_jwt67` SSO 换综测 PhoneAPI token（`internal/qe`，
  移植自 `XscQeAuth`/`QeApiService`，端点与字段以 `docs/notes/qe-api-map.md` 为准）。token 过期先用缓存的统一认证会话重换，再不行才完整登录
- 接口：`GetActivityPageList`（status 1 可参与 / 2 已参与，最多 3 / 5 页）、`GetActivityDetail`（签到/签退时段 `QDTime/QTTime`，6 小时内不重复拉取；
  参与角色 `ActionRole`/`ActionRoleIndex`）、`SaveApplyActivity`（仅自动报名，POST 表单 `ActionId` + 可选 `UserRole`，`errcode` 0 为成功）。不签到、不取消报名
- **查询时刻（2026-11-04 用户要求）**：间隔 `qe_poll_minutes` 可设 1...1440 分钟（默认 15；App 提供 1/2/3/5/10/15/20/30 分钟与 1/2 小时），
  按**北京时间零点起的网格**对齐（1 分钟 = 每分钟整，5 分钟 = XX:00/05/10…，1 小时 = 整点；不整除一天的间隔跨零点重新对齐，`slotAfter`），
  每次在网格点之后**随机 2~3 秒**查询：活动多在整点开放报名，整点当秒去查常常还查不到。App 触发（`/qe/refresh`、保存设置）、截止前补查、
  排队活动报名开始时的额外查询不改动网格；改间隔后立即按新网格重排。协程睡到下一次查询或报名开始时刻（最长 20 秒，签到提醒照常检查），不靠 20 秒轮询
- 新活动：首次开启（或关闭后重新开启、Bark 未配置且未开自动报名期间）只静默记录现有活动，之后出现的才提醒；见过的活动 90 天未再出现才清理。
  列表逐页处理：新活动在第一页时不必等后面几页就报名
- **自动报名（`qe_auto_apply`，默认关；2026-11-04 用户要求「防止我抢的太慢，不需要的我会慢慢取消」）**：
  - 之后出现的新活动、报名已开始 → 立即报名（报上了只推「已自动报名」，不再另推新活动）
  - 报名尚未开始的活动（**含开启前就已出现的**）排队，入队时预读详情取参与角色；到报名开始后 2~3 秒专门查一次，**先报名、再拉列表**。
    开启前就已开放报名、用户没报的活动不自动报（视为用户的选择）
  - 参与角色取详情的默认项（`ActionRoleIndex`，越界或空占位时取第一个有效角色，如「队员」），推送里写明报名身份；活动没有角色时不带 `UserRole`
  - 没报上（`errcode≠0`、请求失败）在之后的查询里重试，每轮至多一次、共 3 次，放弃时推送失败原因；请求超时等结果未知时，下一轮列表显示已报名即按成功推送。
    详情显示已报名（App 里自己报的）就不再报
  - 队列只在内存（上限 50）：重启后下一轮列表会把报名尚未开始的活动重新排队；关闭自动报名即清空。每轮最多报 10 个。每次报上记审计 `qe_auto_applied`
  - 自动报名不依赖 Bark（未配置 Bark 也照常报名，只是收不到结果推送）
- 签到/签退：已报名且 `IsQD/IsQT=1`、对应 `QDStatus/QTStatus≠1` 的活动按详情时段提醒；截止提醒前先补查一次列表，已签就不打扰，补查失败照常提醒。
  详情没有给时段的活动不提醒
- 失败按间隔起翻倍退避至 2 小时（不短于间隔），重试仍落在网格上；统一认证密码被拒时 6 小时后再试（避免反复用错误密码登录）。
  连续失败至少 4 次且持续 1 小时以上推送一次「暂时无法获取数据」（15 分钟间隔约 2 小时；1 分钟间隔不因几分钟的抖动推送）
- **出口 IP 限制**：xsc.scu.edu.cn 若对服务器出口返回 483（创宇盾），综测提醒不可用，状态里显示错误。尚未用真实服务器验证

## 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/v1/notify/settings` | `{settings, delivery, course, qe}`：设置、最近投递结果、服务器上的课程摘要、综测监控状态（`qe.next_poll_at` 下次定时查询、`pending_applies`/`next_apply_at` 待自动报名） |
| PUT | `/v1/notify/settings` | 整体保存（只接受已知字段，缺的字段取默认值），返回同上。`qe_poll_minutes`/`qe_auto_apply` 是 2026-11-04 新增字段：App 只在服务器回包带这两个键时才编码（旧镜像会拒收未知字段）；旧版 App 保存时不带它们，会回到默认（15 分钟、不自动报名） |
| POST | `/v1/notify/test` | `{bark?, kind?}`：`bark` 为待保存的配置（App 保存前先验证 Key）；`kind` 为开发者页推送测试的类别 |
| PUT | `/v1/notify/courses` | `{schedule_name, entries:[{start_at,end_at,name,location,teacher}]}` 整体替换 |
| POST | `/v1/notify/qe/refresh` | 尽快查询一次综测（App 报名或取消报名成功后调用） |
| GET / PUT | `/v1/xk` | 选课抢课队列与状态（不属于通知接口，见 `server-design.md` §5）。`categories.course_select` 是 2026-12-15 新增字段：App 的 `Categories.courseSelect` 是可选值，旧服务器回包没有它时不编码、通知页不显示「选课」开关 |

旧镜像没有这些路由（纯文本 404），App 映射为 `GuardianError.unsupported`：「守护」页通知行显示「服务器需更新」，通知页提示更新镜像。
APNs 端点 `POST /v1/devices/apns` 与 `GUARDIAN_APNS_*` 配置已删除，`devices` 表在迁移时 DROP。

## 推送测试（开发者页）

关于页版本号连点 5 次开启开发者模式 →「开发者选项」→「推送测试」：逐类（或「全部发送」）发送示例。示例由服务器用**正式提醒的同一文案模板**生成
（`api.sampleMessage` 调各模块导出的 `LowBalanceMessage`/`SampleMessage`…），标题前加「【测试】」，分组、打断级别与点按跳转同正式提醒，
经已保存的 Bark 配置发送、不受类别开关影响。类别列表 `api.TestKinds` 与 App `NotifyTestKind` 一致（单测互相核对）。

## 验证

- 服务端：`cd server && go test ./...`（`notify`、`courseguard`、`qe`、`qeguard`、`api/notify_test.go`、`chingaoguard/notify_test.go`），全部离线桩，不发真实请求
- App：`GuardianNotifyTests`（课程展开与主页一致、Bark 地址解析、编解码、上传去重）
- 界面：Debug 启动参数 `-NotifyMock unset|ready`（`NotifyMockService`，内存数据，不连守护服务器；推送测试只模拟成功）：
  `xcrun simctl launch booted io.github.ClapEcho233.BugaoshanSwift -NotifyMock ready` → 我的 → 守护 → 通知。验完不带参数重新启动
