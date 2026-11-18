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

## 知到 8.0.1 集成（2026-11-16，登录、课程、三种签到）

- 用户限定范围：**登录、本人课程查看、签到；前端由 Claude 实现**。入口 `AppEnvironment.zhidao` → `Core/Integrations/Zhidao/ZhidaoClient`；协议证据、前端调用表、验证码桥、验证状态见 **`docs/notes/zhidao-integration.md`**。原始程序位于用户指定的 `~/Files/Work/temp/ipa_unpacked/Payload/WisdomTree.app/WisdomTree`，定向反汇编留在 `build/zhidao-integration-research/`。
- **登录与课程不能共用签名原文**：登录 byAccountV5 的 AES 原文是 pretty JSON；课程原生实际走 `getStudyingCourseListV6`（不是报告里候选的 queryStudingListV3），AES 原文是 JSON + `1`，表单保留 jsonStr/osVersion/secretStr。JWT 从解密的 `rt.jinfo.jwt` 读取，不混用推送 token、authInfo 或 refreshToken。
- **验证码要用原生 base2 页面**：`https://base2.zhihuishu.com/ableCaptcha/case/ableCaptchaAppv2.html`，登录 -4 对应 popType=2；官方 JS 的回调 `verifySuccess` 返回 `{validate}`。旧 www/assets/case/ableCaptcha.html 当前已变成另一套 captchaSuccess/ticket/randstr 回调，不能混接；只读下载核对了两份官方 JS，没有提交账号请求。
- 签到走 ctapp 的 commonChat/sign：checkSigninList/chatCheckInfo/chatStudentCheck/chatCheckStudentHistory，课程群组由 commonChat/group/findStudentGroupId 查（uuid/recruitId）。type=1 为 BD-09 定位、type=2 为用户绘制手势；createTime/checkTime/checkDurationTime/currentTime 为毫秒，课程 startTime/endTime 为北京 `yyyy-MM-dd HH:mm:ss` 字符串。**不要**取教师坐标/手势自动填答案，不推断其他签到类型；提交失败不自动重放。
- 登录成功及课程/签到回包目前按原生调用链构造 fixture，未做真实账号端到端联调。2026-11-16 补前端时 `ZhidaoTests` 20 项与认证回归已在 Xcode MCP 下跑通（单测通过 ≠ 解析对，真实回包到手后先核对字段）。真实签到或账号联调仍需用户当次明确授权。
- **课程分三处，别只看「在学课程」**（2026-11-16 用户授权、用其真实登录态只读核对）：`getStudyingCourseListV6` 只有共享课；课程群聊 `commonChat/group/chatGroupList`（表单只要 uuid，回包 `rt.groups`，`rt` 里另有 resultStatus/resultMessage）；知识图谱课（如大学物理，`type=7`）与 AI 课在原生「学习」页的 `app_2c/studyv2/queryStudingListV3`（表单同在学课程的签名方式，jsonStr 为 `{uuid,page,pageSize}`，`rt` 直接是数组）。知识图谱列表 `kg-run-student…/app-course-list-smart`、智能体课程 `queryStudentAgentCourse` 对该账号都是空的。知识图谱课的课堂签到在 H5 课堂页里（「正在上课」`cloudapi.polymas.com/student-app/api/lesson/live/list`），未接
- 签到类型只有位置(1)、手势(2)、二维码(3)三种，**没有签到码**。二维码签到：扫到的原串作表单 `url` POST 到 `appstudent2c.zhihuishu.com/app_2c/scanQRCode/findVideoQrcodeMapDtoByQRCode`（与 commonChat 同一套请求），`rt.codeType == "QR_SIGN"` 时取 `rt.signInfo.signId/expireTime`，核对 signId 后以 checkType=3 + expireTime 调 `chatStudentCheck`。**别被 `cloudapi.polymas.com` 的 qrcode/info 带偏**：那是 `event-`/`zhs.hk` 码的入口，只管 H5 跳转、加课、加群（2026-11-16 第一轮静态核对曾误判成签到入口，第二轮逐个看回调才更正）。链路地址见 `docs/notes/zhidao-integration.md`「二维码签到」。手势签到原生是画完先在本地比对详情里的老师手势、对了才提交（错 N 次锁几分钟），我们不暴露老师手势，直接提交用户画的轨迹，由服务端判
