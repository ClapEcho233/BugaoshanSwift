# 逆向接口与业务口径

`AGENTS.md` 的分册：逆向接口的核对方法、综测/二课等字段的真实语义、已知环境限制，以及学习通逆向的结论。改解析、接口字段展示前先读。

## 逆向接口与业务口径

- **先核对真实响应再改 UI**：逆向接口的测试 fixture 常是按猜测字段写的，测试全绿不代表解析对。用户说「UI 有问题」时，空白/错值往往是解析错（综测曾出现：报告列表 `PageData` 实为数组、成绩在 `ZKScore` 不在 `Score`、`IsReportConfirm` 语义猜反、`*RankBL` 恒为 5）。做法：模拟器已登录态临时 `print` 响应体（去掉大数组）核对字段 → 把真实形态补进 fixture → 再改 UI → 删掉调试 print
- 字段语义拿不准时去 H5 前端源码查判定逻辑：移动 UA 可直接下载 JS（如 `xsc.scu.edu.cn/QEPhone/Phone/static/js/`，manifest 里有 chunk 表），grep 端点名即可；查不到宁可不展示
- H5 里 `this.$qs.stringify({model: obj})` 是 qs 方括号嵌套表单（`model[Id]=…&model[FileList][0][Address]=…`），**不是** JSON 字符串：照抄成 `model=<JSON>` 服务端绑定不到字段（综测签到曾因此对所有签到方式都报「没有活动信息」）。移植这类提交用 `QsFormEncoding`（复刻 qs 默认选项，单测期望值已用真实 qs 6.x 核对）；同理，H5 axios 发 FormData 时会删掉手设的 Content-Type，实际是 multipart
- 综测五育活动数**自算，不用** `GetIndex.FiveEduColumn`（服务端统计与实际签到对不上）：已报名，且需要签到的已签到、需要签退的已签退才计入，实现为 `QeFiveEduTally.byAcademicYear(getAllParticipatedActivities())`；活动列表 status 1=可参与、2=已参与。将来若发现能直接标明「已计入」的字段，改用它并告知用户
- 二课（dekt.scu.edu.cn/ccyl-api）字段实测（2026-10-22，H5 前端 `ccylmp/static/js/pages-main-activity-*.js` 对照）：活动系列（list-activity-library）星级/级别叫 `star`/`level`，具体活动（list-mine、get-detail、系列下的 activities）叫 `activityStar`/`activityLevel`，星级代码 `A0N` = N 星（H5 取 `star.substr(2)`），级别 A1 院级/A2 校级/A3 省级/A4 国家级/A5 市级；活动 `status` A03 报名中、A04 进行中（组织方点了开始）、A05 已结束，`statusName` 为中文，组织方常不点开始/结束，所以除 A05 外按报名/活动时段判断（`CcylPhase`）。系列的 `doing` 是「有未结束的活动」，H5 文案 进行中 / 已预约 / 可预约——旧版把 `doing=false` 译成「已结束」是错的。字典（SCORE_TYPE 能力类型、ACTIVITY_LEVEL）项是 `{name, value}`，`code` 恒为 null。list-mine/list-credit/list-ordered 不给总数、各页 10 条且顺序无规律，要逐页拉全（`CcylPaging.fetchAll`）；成绩单 `activityId` 与 list-mine 同一 ID 空间，`creditStatus` C0 = 发放
- 正则移植坑：HTML 属性值要按引号类型分组匹配——单引号属性（`value='…'`）内可合法含双引号（JSON），`[^'"]*` 会截断，须用 `([^']*)`；zhjw `xkxx` 数组元素是多门课的 map，需遍历全部 key/value
- **已知环境限制（非代码 bug）**：service.scu.edu.cn、dekt.scu.edu.cn 的创宇盾 WAF 按出口 IP 拦截（HTTP 483，与 UA/客户端无关），代理/VPN 下办事大厅、无感认证、第二课堂绑定不可用，校园网/移动数据正常；App 对 483 已给「断代理换网」提示

## 学习通（超星）逆向（2026-10-27，完整静态，未实现功能）

- 样本：用户提供的砸壳版 `build/学习通.ipa`（com.ssreader.ChaoXingStudy 7.0.1，cryptid=0，12180 类）。**综合报告 `docs/notes/xxt-ios-reverse.md` + 八份子报告 `docs/notes/xxt-ios-reverse/`（01 端点、02 安全 SDK、03 登录、04 课程视频、05 社区基线、06 作业考试签到、07 H5 桥、08 网络栈）**，全程未向 chaoxing 发请求。工作区 `/tmp/xxt/`（IDA 库+全部伪代码导出），重机即失；打包件 `build/xxt-ios-reverse-artifacts-2026-10-27.tar.gz`（16MB，不含可再生的 .i64：主库分析 15 分钟，`idat -A -B` 重建）
- 核心结论：登录 `/v11/loginregister`（`logininfo`=AES-128-ECB(JSON，key `z4ok6lu^oWp4_AES`）+`entype=i`）两步握手（第二步 POST RSA 设备指纹换 `.chaoxing.com` cookie）；视频进度 enc=MD5 八段方括号（盐 `d_yHJ!$pdA~5`）、reportUrl 由章节 H5 经 jsBridge("video") 下发；签到 iOS 原生是第四代 `/usersign/addsign`（无盐短横线 enc）；全部密钥/盐见综合报告 §2 总表。**集成定位**：独立账号体系（不挂 ScuAuth），首发只读（课程任务点+作业截止+守护提醒），视频进度上报与考试域暂不做（H5 任务点接口未抓包+风控敏感）——集成动手前先读综合报告 §4
- 实测坑：本机 IDA 9.1 headless 的 `-S"script.py args"` 参数**不进 `idc.argv`**（静默 AttributeError），脚本传参用环境变量；ObjC 相对方法列表 otool -oV 不解析 selref，方法名要靠 IDA；学习通 strings 偏移→vmaddr 换算 = `0x100000000 + 文件偏移`（__TEXT fileoff=0）

## 知到（已删除）

- 2026-11-23 用户要求删除知到模块。2026-11-16 做的知到 8.0.1 协议核对（登录签名、易盾验证码桥、三处课程列表、位置/手势/二维码签到）随代码一起删了，要重新接入时从 git 历史找回：`git show b7265f2:docs/notes/zhidao-integration.md`，代码在 `395f7ec`–`b7265f2`（`Core/Integrations/Zhidao/`、`Features/Campus/Zhidao/`）

## 教务选课（zhjw `student/courseSelect/*`，2026-12-15 实测）

- **时间窗**：本学期预选 12-15 至 12-17（抽签，不限人数），正选 12-29 至 12-31（先到先得）；每天北京时间 9:30–22:00 开放，窗外选课首页、退课页都只有提示框「对不起，当前为非选课阶段！」（`CourseSelectPhase.closed` 取原文）。`freeCourse/courseList` 窗外照常可查
- 端点：`courseSelect/index`（开放时页面有 `tokenValue`，一次一取）、`quitCourse/index`（退课页，同样取 token）、`freeCourse/courseList`（POST，`searchtj` 课程号或课名，回包 `rwRxkZlList` 是 JSON 字符串、同一课堂按上课时段拆成多行，按课程号+课序号合并；`xkxx` 是已选课程，`programPlanNumber` 是培养方案号）、`selectCourse/getYzmPic`（验证码图，ddddocr 识别，4 位字母数字）、`selectCourse/checkInputCodeAndSubmit`（提交：`dealType=5`、`fajhh`、`kcIds=课程号_课序号_学期号`、`kcms=课名_课序号` 逐个 UTF-16 码元十进制加逗号、`inputCode`、`tokenValue` 等）、`selectResult/query`（`kcNum`、`redisKey` 轮询结果）、`delCourse/deleteOne`（退课：`fajhh`、`kch`、`kxh`、`tokenValue`）
- 验证码图 fixture `BugaoshanSwiftTests/Fixtures/course_select_captcha.jpg` 是真实样本（单测 `testRecognizesRealCourseSelectCaptcha`）；课程列表 fixture 已脱敏
- **开放窗口内实测（2026-12-16 13:22，用户授权，只用两门没选过的课，测完退掉，原有已选课程核对一门不少）**：
  - 提交回包 `{"result":"ok","redisKey":"<学号>:<毫秒>","token":"…"}`：受理后进入排队，`token` 是下一次可用的 tokenValue（本实现不用，每次提交前照旧取选课首页）。**redisKey 含学号，写日志、fixture 前要替换**
  - 结果回包 `{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}`：`result` 是数组、首项空串，每项「课程号_课序号:说明」（冒号后有无空格都见过），解析时去掉前缀；第一次轮询就 `isFinish=true`。前端按说明里有没有「选课成功」判断成败
  - 被拒的真实原文：「对不起，您不满足课程学生院系的要求！」（限别的学院的课）。提交照样返回 ok，拒绝只出现在结果里：处理完、说明不是「选课成功」、已选列表里也没有时按原话分类（`SelectResultStatus.rejection` / Go `ResultStatus.Rejection`），这条归为不再重试（`不满足`）；说成功但已选列表里还没有时记「未确认」，下一轮先查已选
  - 退课回包是纯文本「删除课程成功！」（content-type `application/text`，不是 JSON）
  - `kcNum` = 本次提交的课程门数：等待页 `selectCourses/waitingfor` 的 JS 是 `"kcNum="+ $("#xkresult tr").length`，每门课一行。本实现每次提交一门、传 1 是对的；参考脚本传课序号，只是 01 班时碰巧对
  - 志愿式课程预选阶段选上后在已选列表里的状态是 `008 拟选`
  - 实测用的临时探针已删除；没测到的：时间冲突、学分上限、余量不足的原文（`classify` 仍按常见措辞，未知一律下一轮再试）
- **实测纪律**：选课期间不拿用户已选的课测试（用户 2026-12-15 明确：「不要拿我现在选的课测试，你随便新选一些课做测试」），只选用户没选过、时间不冲突的课，测完退掉并核对原有已选课程一门不少
- 「请勿频繁刷新」是限流（`SCUError.rateLimited` / Go `zhjw.ErrRateLimited`），按退避处理，不当成登录失效
