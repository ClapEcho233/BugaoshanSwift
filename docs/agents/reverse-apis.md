# 逆向接口与业务口径

`AGENTS.md` 的分册：逆向接口的核对方法、综测/二课等字段的真实语义、已知环境限制。改解析、接口字段展示前先读。

## 逆向接口与业务口径

- **先核对真实响应再改 UI**：逆向接口的测试 fixture 常是按猜测字段写的，测试全绿不代表解析对。用户说「UI 有问题」时，空白/错值往往是解析错（综测曾出现：报告列表 `PageData` 实为数组、成绩在 `ZKScore` 不在 `Score`、`IsReportConfirm` 语义猜反、`*RankBL` 恒为 5）。做法：模拟器已登录态临时 `print` 响应体（去掉大数组）核对字段 → 把真实形态补进 fixture → 再改 UI → 删掉调试 print
- 字段语义拿不准时去 H5 前端源码查判定逻辑：移动 UA 可直接下载 JS（如 `xsc.scu.edu.cn/QEPhone/Phone/static/js/`，manifest 里有 chunk 表），grep 端点名即可；查不到宁可不展示
- H5 里 `this.$qs.stringify({model: obj})` 是 qs 方括号嵌套表单（`model[Id]=…&model[FileList][0][Address]=…`），**不是** JSON 字符串：照抄成 `model=<JSON>` 服务端绑定不到字段（综测签到曾因此对所有签到方式都报「没有活动信息」）。移植这类提交用 `QsFormEncoding`（复刻 qs 默认选项，单测期望值已用真实 qs 6.x 核对）；同理，H5 axios 发 FormData 时会删掉手设的 Content-Type，实际是 multipart
- 综测五育活动数**自算，不用** `GetIndex.FiveEduColumn`（服务端统计与实际签到对不上）：已报名，且需要签到的已签到、需要签退的已签退才计入，实现为 `QeFiveEduTally.byAcademicYear(getAllParticipatedActivities())`；活动列表 status 1=可参与、2=已参与。将来若发现能直接标明「已计入」的字段，改用它并告知用户
- 二课（dekt.scu.edu.cn/ccyl-api）字段实测（2026-10-22，H5 前端 `ccylmp/static/js/pages-main-activity-*.js` 对照）：活动系列（list-activity-library）星级/级别叫 `star`/`level`，具体活动（list-mine、get-detail、系列下的 activities）叫 `activityStar`/`activityLevel`，星级代码 `A0N` = N 星（H5 取 `star.substr(2)`），级别 A1 院级/A2 校级/A3 省级/A4 国家级/A5 市级；活动 `status` A03 报名中、A04 进行中（组织方点了开始）、A05 已结束，`statusName` 为中文，组织方常不点开始/结束，所以除 A05 外按报名/活动时段判断（`CcylPhase`）。系列的 `doing` 是「有未结束的活动」，H5 文案 进行中 / 已预约 / 可预约——旧版把 `doing=false` 译成「已结束」是错的。字典（SCORE_TYPE 能力类型、ACTIVITY_LEVEL）项是 `{name, value}`，`code` 恒为 null。list-mine/list-credit/list-ordered 不给总数、各页 10 条且顺序无规律，要逐页拉全（`CcylPaging.fetchAll`）；成绩单 `activityId` 与 list-mine 同一 ID 空间，`creditStatus` C0 = 发放
- 正则移植坑：HTML 属性值要按引号类型分组匹配——单引号属性（`value='…'`）内可合法含双引号（JSON），`[^'"]*` 会截断，须用 `([^']*)`；zhjw `xkxx` 数组元素是多门课的 map，需遍历全部 key/value
- **已知环境限制（非代码 bug）**：service.scu.edu.cn、dekt.scu.edu.cn 的创宇盾 WAF 按出口 IP 拦截（HTTP 483，与 UA/客户端无关），代理/VPN 下办事大厅、无感认证、第二课堂绑定不可用，校园网/移动数据正常；App 对 483 已给「断代理换网」提示
