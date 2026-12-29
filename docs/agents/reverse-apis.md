# 逆向接口与业务口径

`AGENTS.md` 的分册：逆向接口的核对方法、综测/二课等字段的真实语义、已知环境限制，以及学习通逆向的结论。改解析、接口字段展示前先读。

## 逆向接口与业务口径

- **先核对真实响应再改 UI**：逆向接口的测试 fixture 常是按猜测字段写的，测试全绿不代表解析对。用户说「UI 有问题」时，空白/错值往往是解析错（综测曾出现：报告列表 `PageData` 实为数组、成绩在 `ZKScore` 不在 `Score`、`IsReportConfirm` 语义猜反、`*RankBL` 恒为 5）。做法：模拟器已登录态临时 `print` 响应体（去掉大数组）核对字段 → 把真实形态补进 fixture → 再改 UI → 删掉调试 print
- **逆向报告里不写第三方 SDK 的 key / secret**（2026-12-20：本仓库公开，GitGuardian 报 `docs/notes/chingao-ios-reverse/04-resources.md` 泄露微信 AppSecret，那张表是创高 IPA 里各品牌 config plist 的原值）：微信/QQ AppSecret、高德/百度地图、JPush、友盟、Bugly、融云等本项目不接的 SDK 凭据一律写「（已脱敏）」，要原值回 IPA 里查；微信/QQ 的 AppID 写在 URL scheme 里本来公开，可以留。**协议签名常量不在此列**：创高 `app_key`/`loginSecret`/`mainSecret` 服务端 `server/internal/chingao/sign.go` 要用，学习通固定 token 也是协议的一部分，照常记。脱敏只改当前版本，Git 历史里仍有原值（这些值本来就在公开发行的 App 包里，没有为此改写历史）
- 字段语义拿不准时去 H5 前端源码查判定逻辑：移动 UA 可直接下载 JS（如 `xsc.scu.edu.cn/QEPhone/Phone/static/js/`，manifest 里有 chunk 表），grep 端点名即可；查不到宁可不展示
- H5 里 `this.$qs.stringify({model: obj})` 是 qs 方括号嵌套表单（`model[Id]=…&model[FileList][0][Address]=…`），**不是** JSON 字符串：照抄成 `model=<JSON>` 服务端绑定不到字段（综测签到曾因此对所有签到方式都报「没有活动信息」）。移植这类提交用 `QsFormEncoding`（复刻 qs 默认选项，单测期望值已用真实 qs 6.x 核对）；同理，H5 axios 发 FormData 时会删掉手设的 Content-Type，实际是 multipart
- 综测五育活动数**自算，不用** `GetIndex.FiveEduColumn`（服务端统计与实际签到对不上）：已报名，且需要签到的已签到、需要签退的已签退才计入，实现为 `QeFiveEduTally.byAcademicYear(getAllParticipatedActivities())`；活动列表 status 1=可参与、2=已参与。将来若发现能直接标明「已计入」的字段，改用它并告知用户
- 二课（dekt.scu.edu.cn/ccyl-api）字段实测（2026-10-22，H5 前端 `ccylmp/static/js/pages-main-activity-*.js` 对照）：活动系列（list-activity-library）星级/级别叫 `star`/`level`，具体活动（list-mine、get-detail、系列下的 activities）叫 `activityStar`/`activityLevel`，星级代码 `A0N` = N 星（H5 取 `star.substr(2)`），级别 A1 院级/A2 校级/A3 省级/A4 国家级/A5 市级；活动 `status` A03 报名中、A04 进行中（组织方点了开始）、A05 已结束，`statusName` 为中文，组织方常不点开始/结束，所以除 A05 外按报名/活动时段判断（`CcylPhase`）。系列的 `doing` 是「有未结束的活动」，H5 文案 进行中 / 已预约 / 可预约——旧版把 `doing=false` 译成「已结束」是错的。字典（SCORE_TYPE 能力类型、ACTIVITY_LEVEL）项是 `{name, value}`，`code` 恒为 null。list-mine/list-credit/list-ordered 不给总数、各页 10 条且顺序无规律，要逐页拉全（`CcylPaging.fetchAll`）；成绩单 `activityId` 与 list-mine 同一 ID 空间，`creditStatus` C0 = 发放
- 正则移植坑：HTML 属性值要按引号类型分组匹配——单引号属性（`value='…'`）内可合法含双引号（JSON），`[^'"]*` 会截断，须用 `([^']*)`；zhjw `xkxx` 数组元素是多门课的 map，需遍历全部 key/value
- **已知环境限制（非代码 bug）**：service.scu.edu.cn、dekt.scu.edu.cn 的创宇盾 WAF 按出口 IP 拦截（HTTP 483，与 UA/客户端无关），代理/VPN 下办事大厅、无感认证、第二课堂绑定不可用，校园网/移动数据正常；App 对 483 已给「断代理换网」提示
- **电费 `queryRoomInfo` 的 `balance` 单位是度，不是元**（2026-12-10 用户指出）：`price` 是单价（元/度）。所以余额卡、采样记录、趋势图、主页余额卡、电费小组件、守护阈值和 Bark 低额提醒都标「度」；电费页「期间用量」直接取降幅（度），「期间电费」= 降幅 × 单价。旧版把读数当元显示，用量再除以单价，两项都错。服务端 API / 数据库字段名 `threshold_yuan` 为兼容保留，实际存的是度

## 学习通（超星）逆向（2026-10-27，完整静态，未实现功能）

- 样本：用户提供的砸壳版 `build/学习通.ipa`（com.ssreader.ChaoXingStudy 7.0.1，cryptid=0，12180 类）。**综合报告 `docs/notes/xxt-ios-reverse.md` + 八份子报告 `docs/notes/xxt-ios-reverse/`（01 端点、02 安全 SDK、03 登录、04 课程视频、05 社区基线、06 作业考试签到、07 H5 桥、08 网络栈）**，全程未向 chaoxing 发请求。工作区 `/tmp/xxt/`（IDA 库+全部伪代码导出），重机即失；打包件 `build/xxt-ios-reverse-artifacts-2026-10-27.tar.gz`（16MB，不含可再生的 .i64：主库分析 15 分钟，`idat -A -B` 重建）
- 核心结论：登录 `/v11/loginregister`（`logininfo`=AES-128-ECB(JSON，key `z4ok6lu^oWp4_AES`）+`entype=i`）两步握手（第二步 POST RSA 设备指纹换 `.chaoxing.com` cookie）；视频进度 enc=MD5 八段方括号（盐 `d_yHJ!$pdA~5`）、reportUrl 由章节 H5 经 jsBridge("video") 下发；签到 iOS 原生是第四代 `/usersign/addsign`（无盐短横线 enc）；全部密钥/盐见综合报告 §2 总表。**集成定位**：独立账号体系（不挂 ScuAuth），首发只读（课程任务点+作业截止+守护提醒），视频进度上报与考试域暂不做（H5 任务点接口未抓包+风控敏感）——集成动手前先读综合报告 §4
- 实测坑：本机 IDA 9.1 headless 的 `-S"script.py args"` 参数**不进 `idc.argv`**（静默 AttributeError），脚本传参用环境变量；ObjC 相对方法列表 otool -oV 不解析 selref，方法名要靠 IDA；学习通 strings 偏移→vmaddr 换算 = `0x100000000 + 文件偏移`（__TEXT fileoff=0）

## 知到（已删除）

- 2026-11-23 用户要求删除知到模块。2026-11-16 做的知到 8.0.1 协议核对（登录签名、易盾验证码桥、三处课程列表、位置/手势/二维码签到）随代码一起删了，要重新接入时从 git 历史找回：`git show b7265f2:docs/notes/zhidao-integration.md`，代码在 `395f7ec`–`b7265f2`（`Core/Integrations/Zhidao/`、`Features/Campus/Zhidao/`）

## 教务选课（zhjw `student/courseSelect/*`，2026-12-15 实测）

- **时间窗**：本学期预选 12-15 至 12-17（抽签，不限人数），正选 12-29 至 12-31（先到先得）；每天北京时间 9:30–22:00 开放，窗外选课首页、退课页都只有提示框「对不起，当前为非选课阶段！」（`CourseSelectPhase.closed` 取原文）。`freeCourse/courseList` 窗外照常可查。**选课首页能否认出当前是预选还是正选：未核对**（App 的选课 / 抢课模式由用户手动切，见 `ui-academic.md`）。预选期间（12-16 实测）课程列表里大多是志愿式（`xkmsdm=02`，余量可为负，如 -29），也有直选式（`01`）
- **教务 23:00–次日 6:00 只对校园网开放**（时段出自原 Flutter 版 `campusNetworkErrorType`；2026-12-29 00:53 实测：守护服务器与 25 个校外节点连 `zhjw:80` 全部超时，IPv6 同样不通，校园网内正常；同一时刻校外连 `id`、`jwc` 都正常）。选课 9:30–22:00 不在这段时间里。**夜里校外连不上不等于接口坏了**，先看时间再排查
- **WebVPN 走不通，不要再试**（2026-12-29 用户提出「加上 webvpn 连接」，实测后用户确认「webvpn 里没有教务」）：`webvpn.scu.edu.cn` 可以用统一认证 CAS 登录（`auth/start` → 真实 `id.scu.edu.cn` 的 `plugin_cas_apereo` 取 ticket → `auth/finish`，cookie `webvpn-token`），站点映射为 `https://<协议>-<主机，点换成横线>-<端口>.webvpn.scu.edu.cn`；但站点列表（`/api/access/nav/site-list`）里没有教务，登录后访问教务的映射域名仍是 403「当前网站无法访问，可能是网站尚未启用」，列表里有的智慧学工同样方式是 200
- **2026-12-29 正选前复核**（起因：听说教务接口有变动；只读，窗外）：SSO、课程列表与已选列表的字段、上课时间、验证码图、院系与类别选项、自由选课页的提交表单（`dealType`、`kcIds`、`kcms`、`fajhh`、`sj`）都与 12-16 一致，没有发现变动。页面表单另有隐藏字段 `fj=0`，当时我们不带（12-16、12-29 9:30 不带也提交成功；12-29 11 点起补上，和网页一致）；查询带空的 `fj` 与 `fj=0` 结果一样。开放时段内的提交、结果轮询、退课没有复核。**用 OPTIONS 判断接口还在不在没有意义**：不存在的路径也回 200
- 端点：`courseSelect/index`（开放时页面有 `tokenValue`，一次一取）、`quitCourse/index`（退课页，同样取 token）、`freeCourse/courseList`（POST，查询条件见下条，回包 `rwRxkZlList` 是 JSON 字符串、同一课堂按上课时段拆成多行，按课程号+课序号合并；`xkxx` 是已选课程，`programPlanNumber` 是培养方案号）、`selectCourse/getYzmPic`（验证码图，ddddocr 识别，4 位字母数字）、`selectCourse/checkInputCodeAndSubmit`（提交：`dealType=5`、`fajhh`、`fj=0`、`kcIds=课程号_课序号_学期号`、`kcms=课名_课序号` 逐个 UTF-16 码元十进制加逗号、`inputCode`、`tokenValue` 等）、`selectResult/query`（`kcNum`、`redisKey` 轮询结果）、`delCourse/deleteOne`（退课：`fajhh`、`kch`、`kxh`、`tokenValue`）
- 验证码图 fixture `BugaoshanSwiftTests/Fixtures/course_select_captcha.jpg` 是真实样本（单测 `testRecognizesRealCourseSelectCaptcha`）；课程列表 fixture 已脱敏
- **服务端 OCR 与 App 不是同一个模型**：sidecar 的 `DdddOcr()` 默认加载 `common_old`，App 用的是 `common`（即 `beta=True`）。2026-12-29 用 60 张真实选课验证码逐张核对：旧模型约 56 张对（93%）、约 0.05 秒一张，新模型约 57 张对（95%）、约 0.15 秒一张，差别不值得换；fixture 那张 `an83` 旧模型恰好认成 `am83`，不要据此以为服务端识别坏了。认错时 `Selector` 每次提交最多换 3 张
- **开放窗口内实测（2026-12-16 13:22，用户授权，只用两门没选过的课，测完退掉，原有已选课程核对一门不少）**：
  - 提交回包 `{"result":"ok","redisKey":"<学号>:<毫秒>","token":"…"}`：受理后进入排队，`token` 是下一次可用的 tokenValue（本实现不用，每次提交前照旧取选课首页）。**redisKey 含学号，写日志、fixture 前要替换**
  - 结果回包 `{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}`：`result` 是数组、首项空串，每项「课程号_课序号:说明」（冒号后有无空格都见过），解析时去掉前缀；第一次轮询就 `isFinish=true`。前端按说明里有没有「选课成功」判断成败
  - 被拒的真实原文：「对不起，您不满足课程学生院系的要求！」（限别的学院的课）。提交照样返回 ok，拒绝只出现在结果里：处理完、说明不是「选课成功」、已选列表里也没有时按原话分类（`SelectResultStatus.rejection` / Go `ResultStatus.Rejection`），这条归为不再重试（`不满足`）；说成功但已选列表里还没有时记「未确认」，下一轮先查已选
  - 退课回包是纯文本「删除课程成功！」（content-type `application/text`，不是 JSON）
  - `kcNum` = 本次提交的课程门数：等待页 `selectCourses/waitingfor` 的 JS 是 `"kcNum="+ $("#xkresult tr").length`，每门课一行。本实现每次提交一门、传 1 是对的；参考脚本传课序号，只是 01 班时碰巧对
  - 志愿式课程预选阶段选上后在已选列表里的状态是 `008 拟选`
  - 实测用的临时探针已删除；没测到的：时间冲突、学分上限、余量不足的原文（`classify` 仍按常见措辞，未知一律下一轮再试）
- **正选首日开抢实测（2026-12-29 9:30，守护服务器真实抢课）**：
  - 9:30:02 选课首页已开放，9:30:04 提交受理。提交、验证码、已选列表的字段与预选时一致，正选选上后状态是「选中」
  - **开放那一刻排队很久**：第一次提交后每秒查一次结果、连续 10 次都没处理完，到 9:31:11 才看到已在已选课程里（预选时第一次轮询就有结果）。排队期间那门课的余量照样显示 1，再提交会得到「该课堂已提交，正在处理中，请勿重复提交！」（提交照样受理、出现在结果里）。原来的 `classify` 按「重复」把它当成明确拒绝，停掉了已经在排队的课；现在「处理中」「重复提交」归为下一轮再试（顺带加了「选满」「名额」，免得「已选满」撞上「已选」），服务端与 App 一起改
  - **当天 10:00 起教务反复断线**（10:00、10:26、10:34、10:36、10:38…，校园网里同样连上就被断开，每次几十秒到两三分钟）。前兆是排队越来越久、旧会话的选课首页一直回 **HTTP 500**（课程列表接口照常，重新登录就好）。500 页里没有 `tokenValue`，`ParsePhase` 原来把它当成「当前不在选课时间」，有余量也只每 15 秒看一次；现在页面 5xx 先换会话重试，还不行就按出错退避
  - 排队中的结果回包只有 `{"isFinish":false,"schoolId":"100006"}`，看不出排到第几。同一课堂提交后约 5 分钟内占着位，再提交回「该课堂已提交，正在处理中，请勿重复提交！」；占位到期、处理完或教务断线后又能提交
  - **提交严格排队处理，当天上午积压最长超过一小时**：10:18 的提交 11:18 才处理，11:18:29 的等了 36 分钟（11:54:41 回「你选择的课程没有课余量！」），11:55 起恢复到约 20 秒。积压时看着有余量没有用：法医世界 03 班从 10:31 起一直显示余 1–3，我们 10:31 就提交了，名额 11:42–11:43 被排在前面的人拿完，我们的 11:44:09 才轮到。**断线没有弄丢排队中的提交**（10:18–10:42 之间的几条最后都处理了），只是旧的 `redisKey` 一直不出结果。排除过的原因：两条线路（负载均衡 cookie `XUANKE_LB` 不同的几个节点）、补 `fj=0`、受理后照网页打开等待页 `selectCourses/waitingfor`（里面的 `redisKey` 与提交回包一致），都没有影响
  - 应对（`xkguard/round.go`）：记住没出结果的提交，满 1 分钟（`PendingWait`）或断线恢复后再交；一次提交满 1 分钟没有结果就算积压（`backlog`），10 分钟内余量 0 的课也先排队、每门每 5 分钟一次，轮到时有人退课就能补上；除换课外提交后不原地等结果，下一轮接着查，免得错过别的课
  - **退课空出的名额每分钟统一放出一次**：670 个课堂连看 5 分半，余量变多只发生在整分后这一下（12:31:02.4、12:32:01.4、12:33:02.3、12:34:05.0；下午教务不忙时整分后半秒内就放出，17:18:00），其余时间只减不增。12:08、12:09、12:30 各放出过一个名额，按 1 秒间隔看到就交（看到到受理 0.4 秒）也都回「没有课余量」。所以整分前 0.3 秒起的 8 秒里并行、密集地查，并在整分前 6 秒内先取好 token、认好验证码，看到余量直接提交（`round.go` 的 `PollDelay`、`prefetch`、`prepare`）。改完后抢到两门（12:58:03 弦歌不辍 01、17:39:00 法医世界 03），也有几次仍晚一步。没采用：每分钟不看余量盲交（能赶在余量显示之前，但每门每天会留下几百条失败记录）
  - **查提交到底被拒了没有**：`courseSelect/courseSelectFailed/index`（选课失败信息）列出每次失败的课与原因，`courseSelect/courseSelectResult/index` 是选课结果，都是 GET、只读，带每次提交的处理时刻与来源 IP（页面含姓名学号，不要存进仓库）。失败信息里没有当天的记录 = 提交还没被处理，不是被拒
  - **验证码框是教务临时开关的**：10:55 的选课首页没有 `#yzm_area`，11 点后出现了，同时提交开始偶尔回「校验失败！」（没有 `redisKey`，换一张再交就受理），按验证码错误处理、当场换图重试。没开验证码框时多带 `inputCode` 也照常受理
  - **没处理的隐患**：换课时新班排队超过 10 秒会记「未确认」并把旧班选回来，之后新班可能又处理成功，两个班撞在一起。当天的队列没有换课，没有验证
  - `bkskyl`（余量）是实时的：开放后每 8 秒看一次 716 个课堂，几十个在变；公共卫生选上后立刻从 1 变 0。正选里这几门课都是直选式（`xkmsdm=01`），余 0 就是满员，只能等人退课
- **课程列表的查询条件**（2026-12-16 只读实测，表单字段照自由选课页的 `guolv()`）：`kkxsh` 开课院系代码、`kch` 课程号、`kcm` 课名（包含匹配）、`skjs` 上课教师（包含匹配，实测「王」1302 行全含「王」）、`kclbdm` 课程类别代码、`kclbdm2`（课程属性：通识核心课、美育课程…，12-16 这个账号的页面上没有这个下拉框，12-29 有了，标题「课程类别2」；App 不用）、`xq` 星期 + `jc` 节次。**星期与节次要一起给**：只给 `xq=3`、`jc=0` 照样回全校 9372 行；`xq=3&jc=6` 是「周三第 6 节有课」（结果里有周三 5–6 节的课，不是「从第 6 节开始」）。条件可以组合（`kkxsh=105&xq=2&jc=3` → 56 个课堂，全在周二 3–4 节）。一个条件都不给是全校约 8 MB，App 不发；单个院系约 0.3–1 MB。院系、类别的下拉选项在 `freeCourse/index?fajhh=<培养方案号>&fj=0`（选课首页「自由选课」页签的地址）里的 `<select name="kkxsh">`、`<select name="kclbdm">`；**不带方案号（`fajhh=`）时这页没有查询表单**。实测 82 个院系（含 `502L` 这类带字母的代码）、14 个类别
- **上课时间与周次**（App 拿来算时间冲突，Go 端解析不取这些字段）：课程列表每行 `skxq` 星期、`skjc` 起始节、`cxjc` 持续节数、`skzc` 周次位串（24 位 0/1，第 1 位 = 第 1 周，如 `001010101000000000000000` = 3–9 周单周）、`zcsm` 周次说明。已选列表 `yxkclist` 每门课的 `timeAndPlaceList` 是数组，每项 `classDay`、`classSessions`（起始节）、`continuingSession`（节数）、`classWeek`（同样的位串）、`weekDescription`、`campusName`、`teachingBuildingName`、`classroomName`；一门课上课时间重复的项要去重。`kslxmc` 是考试类型（考试 / 考查，可能为空），`xkmsdm` 是选课方式（01 直选、02 志愿）
- **实测纪律（必守，见 AGENTS.md）**：任何测试都不碰用户本人的课（用户 2026-12-15「不要拿我现在选的课测试，你随便新选一些课做测试」，12-16 再次强调「要真实测试就随便新选一个课，用那个课做测试，不要用我选的课测试」）：要真实测试就随便新选一门用户没选过、时间不冲突的课，全程只用这门课测（选、退、换、抢课队列都用它），测完退掉并核对原有已选课程一门不少；用户已选的课一门都不碰。只读查询（课程列表、已选列表）不在此限
- 「请勿频繁刷新」是限流（`SCUError.rateLimited` / Go `zhjw.ErrRateLimited`），按退避处理，不当成登录失效
