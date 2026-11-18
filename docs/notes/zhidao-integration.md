# 知到 App 后端与前端接入

2026-11-16。用户限定本次范围：登录、本人课程查看、签到。后端在 `Core/Integrations/Zhidao/`；同日补上前端 `Features/Campus/Zhidao/`（Dock 项 `zhidao`，页面约定见 `docs/agents/ui-campus.md`「知到」），无远程服务端改动。

## 前端入口

通过 `environment.zhidao`（`ZhidaoClient` actor）调用。不要每个页面新建客户端，不要接入 `ScuSessionGate`。知到账号与四川大学统一认证独立；`AppEnvironment` 中只构造实例，不启动网络请求。

所有网络方法均为 `async throws`，恢复与退出为 `async`：

| 调用 | 返回与用途 |
| --- | --- |
| `restoreSession()` | `ZhidaoSession?`，只读 Keychain，不联网；非 nil 不代表已在线验证有效 |
| `login(ZhidaoLoginInput)` | `ZhidaoSession`；手机号/邮箱 + 密码，验证码可选；成功后保存会话 |
| `logout()` | 本地退出，取消正在进行的登录，不调用官方远程退出/设备解绑 |
| `courses()` | `[ZhidaoCourse]`，当前在学课程的名称、封面、学校、教师、开课/结束时间及各类 ID |
| `studyList()` | `[ZhidaoStudyCourse]`，原生「学习」页的课程（知识图谱课、AI 课；已删除的不返回） |
| `chatGroups()` | `[ZhidaoChatGroup]`，学生所在的课程群聊（群里发起的签到按 groupId 查；已解散的不返回） |
| `groupID(for: course)` | `String`，通过该课程的 `recruitID` 查询学生所在课堂群组 |
| `pendingSignIns(groupID:)` | `[ZhidaoSignIn]`，群组内正在进行的签到 |
| `signInDetail(checkID:)` | `ZhidaoSignIn`，当前用户的状态、时间、范围等；列表可能没有状态，必须读详情 |
| `signInHistory(groupID:)` | `ZhidaoSignInHistory`，只查当前用户的考勤记录 |
| `resolveQRCode(_:)` | `ZhidaoQRSignTicket`，把扫到的二维码原文交服务端解析出 signId + expireTime（只读） |
| `submitSignIn(checkID:evidence:)` | `ZhidaoSignInReceipt`，提交前自动重新获取详情并核对状态/类型 |

调用顺序示意：

```swift
let client = environment.zhidao
let session = await client.restoreSession()
// session == nil 时显示独立账号登录表单。
let courses = try await client.courses()
let groupID = try await client.groupID(for: course)
let signs = try await client.pendingSignIns(groupID: groupID)
let detail = try await client.signInDetail(checkID: sign.id)
// 用户在页面主动操作后，二选一：
let receipt = try await client.submitSignIn(checkID: detail.id, evidence: .gesture(userDrawnPath))
let receipt = try await client.submitSignIn(
    checkID: detail.id,
    evidence: .location(ZhidaoSignLocation(bd09Latitude: measuredLatitude, bd09Longitude: measuredLongitude))
)
```

示例中的 `course`、`sign`、定位与轨迹均来自页面实际选择/输入，不是硬编码示例 ID。各方法会抛错，前端按项目通用页面状态模式处理；本模块没有额外的 UI 状态容器。

## 验证码交接

第一次登录可以不传 `validate`。业务 `rt.status == -4` 时抛 `ZhidaoError.captchaRequired`，后端不会自动重试。前端呈现官方 H5，让用户本人完成交互，再将本次票据原样填入新的 `ZhidaoLoginInput.validate` 并调用 `login`。

- 页面 URL：`ZhidaoAPI.captchaURL`，对应 `https://base2.zhihuishu.com/ableCaptcha/case/ableCaptchaAppv2.html?width=360&enableClose=0&popType=2`。宽度可按展示容器调整，保留 `popType=2`；这是原生遇到 -4 后的 `sliderType=12` 分支。
- 官方页面使用 `WebViewJavascriptBridge.callHandler`。前端在文档开始时提供 `window.iOSInfo` 和相应的 bridge 转接，将 H5 调用转交自己的 `WKScriptMessageHandler`；注册与移除监听器、来源校验、WebView 生命周期由前端实现。
- 成功 handler：`ZhidaoCaptcha.successHandlerName`，值为 `verifySuccess`；data 对象为 `{ "validate": "…" }`。可将 data 序列化成 `Data` 后调用 `ZhidaoCaptcha.validationTicket(from:)` 获取严格校验后的字符串。
- 关闭 handler：`verifyClose`；失败 handler：`verifyFailed`，错误包含 `code/message/counts`。失败或关闭不发登录请求。
- 不要混用 `www.zhihuishu.com/assets/case/ableCaptcha.html`：当前那份页面的回调已变为 `captchaSuccess` + `ticket/randstr`。本次读取官方公开 JS 核实了两者差异；登录使用原生 base2 页面，随机 `randstr` 不是登录票据。
- `enableClose=0` 是官方页面的配置，前端仍应提供关闭 sheet/取消操作的原生入口。不要将票据持久化或写日志。

官方公开来源（2026-11-16 只读下载核对，没有发送账号）：[原生验证码页面](https://base2.zhihuishu.com/ableCaptcha/case/ableCaptchaAppv2.html)、[回调实现](https://base2.zhihuishu.com/ableCaptcha/assets/ableCaptchaAppv2Common.js)。这些是远程资源，后续改变时应重新核对。

## 签到与时间口径

- 支持 `checkType=1` 定位、`checkType=2` 手势、`checkType=3` 二维码（见文末「二维码签到」）。其他类型保留原值供展示，但 `canSubmit=false`，没有猜测其他流程。
- 详情的 `checkStatus`：0 已删除；1 已结束未考勤；2 已签到；3 可以签到。`canSubmit` 还检查类型。提交时会再次获取详情；用户提供的 evidence 与类型不符、已结束或已签到时不发提交 POST。
- 定位值必须是本人现场定位的 **BD-09 经纬度**，字段名为 `bd09Latitude/bd09Longitude`。不能把 CoreLocation 的 WGS-84 直接代入；定位获取、授权及坐标转换由前端的定位服务提供。原生 `WTTLocationSignInVC` 明确设置百度 `coordinateType=0`，[百度官方枚举](https://mapopen-pub-iossdk.bj.bcebos.com/locsdk/docs/v2.0/html/_b_m_k_location_manager_8h_source.html)确认该值为 BMK09LL。后端没有复制教师坐标或用 IP 位置代替现场位置。
- 手势参数只接收用户绘制的轨迹。详情回包中即使有教师 `checkGesture`，解析层也不会把它暴露到模型或用于自动作答。
- 签到的 `currentTime/createTime/checkTime/checkDurationTime` 是毫秒，`endsAt=(createTime+checkDurationTime)/1000`；课程 `startTime/endTime` 是 `yyyy-MM-dd HH:mm:ss`，使用 `BeijingTime` 的时区/日历解析，不依赖设备时区。
- `courseType` 不猜测中文分类；`displayName` 暂为 nil。本次只接原生当前在学课程列表，没有扩展付费内容、章节/视频、学习进度上报、作业、考试、IM、教师功能或自动签到。
- `pendingSignIns` 的列表只保证有 `checkId/checkType`，`status` 可能为 nil；不能因列表里有签到就直接显示提交成功。
- 成功由 `rt.resultStatus` 判断，不能只看 HTTP 200。超时、断网等结果不确定时，先重新读详情确认，不能自动重放提交。

## 会话、存储与错误

- Keychain：`zhidao_session_v1` 保存 `userID/uuid/authorization/grayTag` 等最小会话；`zhidao_device_id_v1` 保存首次生成的 `FDN-大写 UUID`。不复用研究包里的设备 ID，不保存密码或原始登录回包。
- 原生 JWT 从 AES 解密后的 `rt.jinfo.jwt` 读取，以原值放在 `Authorization`，不添加未经验证的 Bearer 前缀。个推 `token`、`authInfo`、`refreshToken` 不是同一个东西。
- 相同输入的并发登录合并，不同输入并发登录报 `.busy`。同一签到不允许并发提交；退出/切换账号的迟到回包不会覆盖新状态。Keychain 写入串行排序，防止退出删除后旧登录又落盘。
- `logout()` 保留设备 ID。退出学校统一认证不退出知到；「清除所有数据」只新增调用知到本地 `logout()`，未改页面布局。
- HTTP 401 清除知到本机会话，抛 `.loginRequired`；403 保留会话并抛 `.http(403)`。未知业务失败用 `.rejected(code:message:)`；不会根据未核实的业务码自动续期或重登。
- 本次未移植 JWT refresh 协议；会话失效后重新走交互登录。前端不得把持久化会话当成无限期有效。
- 网络层独立 ephemeral URLSession、不共享统一认证 cookie、不接受重定向，不自动重试签到。错误文案有英文；服务端消息中的 URL 经 `AuthLogRedactor.redactURL`。

## 协议证据与请求差异

样本：用户提供的 `build/知到8.0.1_逆向分析与登录协议验证_完整成果.zip`，原始程序在 `~/Files/Work/temp/ipa_unpacked/Payload/WisdomTree.app/WisdomTree`。本次定向反汇编输出在忽略入库的 `build/zhidao-integration-research/`，不读取该目录中的账号凭据、不执行原先的一次性登录脚本。

| 原生方法 / VM 地址 | 本次确认 |
| --- | --- |
| `WTLoginTool.loginWithPhone…` `0x1012a9d48`，成功 block `0x1012aa458` | POST byAccountV5；外层 status=200、rt.status=1；-4 要验证码；userId/userUUID/jinfo 位于 rt |
| `WTGatewayManager.addTabImges:uid:` `0x1016bdea8` | jinfo 经 HolidayTool +0x10 解密，读取 jwt/grayTag 等；JWT 原样用于 Authorization |
| `WTStudyManger.getMyCourseDataLoading…` `0x10127c534` | getStudyingCourseListV6；内层 userId/page=1/pageSize=500/isAll=0；外层保留 jsonStr/osVersion/secretStr |
| `WTUrlPath.getGatewayStudentTutorialV2:` `0x100d95fe0`，`baseGatewayToken` `0x100d95d08` | `https://appstudent-api.zhihuishu.com/appstudent/gateway/t/v1/student/tutorialV2/…` |
| `WTLearnMainDataManager.learningCourseRequest…` `0x100883108`，日期处理 `0x1008834c0`/`0x10088364c` | rt 是直接课程数组；起止时间为北京钟面字符串 |
| `WTChurnCourseManger.churnCourseForGroupIdByRecruitId…` `0x100542b9c` | ctapp 域 `commonChat/group/findStudentGroupId`，uuid/recruitId，rt.groupId |
| `WTTChatGroupManager +chatGroupListForUuid:role:complete:` `0x100221d38` | ctapp 域 `commonChat/group/chatGroupList`（`getCourseChatGroupWithAction:`），学生端 role 传 0 → 表单只有 uuid（role=5 才加 `role=1,4`）；看根 status 取 `rt.groups` → `WTTCustomChatGroupModel`（groupId、groupName、groupCreatorName、termName、isClassGroup、isCourseGroup、courseId、recruitId、classId、isDismssed…，YYModel 无自定义映射）|
| `WTTChatIMSignInNetworkAction` `0x101677fd4`、`0x101678680`、`0x101678dcc`、`0x101679130` | 本人历史、提交、详情、待签到列表的字段和 rt.resultStatus 分支 |
| `WTTRCConversationVC.signingBtnPressed:` `0x1004dca34` | signinList 元素是带 checkId/checkType 的对象，不是单个数字 ID |
| `WTTLocationSignInVC` `0x10168a0ec`、`0x10168ba1c` | 定位 type=1、坐标 %f、默认 expireTime=0；状态=3 才能提交；时间戳/时长为毫秒 |
| `WTTGestureSignInVC` `0x1016806ec` | 手势 type=2，参数来自用户绘制；不从教师字段合成 |
| `WTNewAccountViewController` `0x10121c068` 与 `WTWYSliderVerificationView` `0x10077c52c`/`0x10077cca4` | -4 → sliderType=12 → base2/popType=2；verifySuccess.data.validate 交回登录 |

加密均为 AES-128-CBC/PKCS7 + Base64，静态 fallback 配置与成果包一致。登录签名前只放 jsonStr，所以加密原文是 JSON 本身；**课程先放 osVersion 再签名，加密原文是 JSON + `1`，并且保留 jsonStr**。表单必须转义 Base64 的 `+ / =`。登录方法不能直接复用课程的签名规则。

课程只查询原生默认第一页 500 条在学记录；没有臆造其他课程域或分页响应。动态下载的密钥配置可覆盖原 App 的静态 fallback，本模块目前只支持样本内置配置。

## 验证状态

`BugaoshanSwiftTests/ZhidaoTests.swift` 共 20 项离线测试，覆盖 OpenSSL 独立 AES 向量、登录/课程表单及两种签名原文、验证码、请求层拒绝、字段/时间解析、会话持久化与退出代次、并发提交、重复/类型不匹配签到和脱敏。登录成功及课程/签到 fixture 是按本次原生调用链构造的契约样本，不能冒称真实成功抓包；成果包真实登录仅验证到验证码 -4。

2026-11-16 补前端时用 Xcode MCP 构建（App 零 warning）并运行：`ZhidaoTests` 20 项、`ZhidaoDisplayTests` 12 项（BD-09 换算对公开参考值、手势点号与补中间点、状态映射、时间文案）、`ScuAuthTests`、`SubsystemAuthTests`、`DockTests`、`PullToRefreshUsageTests`，共 88 项全部通过；随后全量 489 项也跑过，唯一失败是 `TextFunnelLocalizationTests` 拦下前端两处 `Text(三元/回退中文字面量)`，改成分支写法后复测通过。补二维码签到后新增 `ZhidaoQRCodeTests` 8 项与 `ZhidaoDisplayTests` 里的截图识别 2 项，全量 499 项通过。界面用 `-ZhidaoMock` 本地桩在模拟器上逐页走过（见 ui-campus.md）。**仍未做真实账号端到端联调**：登录成功、课程、签到回包的真实形态都还没抓到，fixture 是按原生读字段的调用链构造的；真实联调要用户本人当次授权。

## 二维码签到（2026-11-16 实现，静态核对）

用户问到扫码签到与签到码签到后要求实现。知到 8.0.1 学生端签到类型只有 1 位置、2 手势、3 二维码（`WTTRCConversationVC.gotoSignVC:` `0x1004dba34` 按 checkType 分发到三个页面），二进制里没有「签到码」。

| 位置（VM 地址） | 内容 |
| --- | --- |
| `WTTRCConversationVC.gotoSignVC:` `0x1004dbf74` | checkType == 3 → `WTQrcodeSignDetailVC`，`signType = "%ld" checkType` |
| `WTQrcodeSignDetailVC.checkPhoto` `0x100feb7b4` | 相机授权后推扫码页 `MyQrViewController`（`fromWhichViewController = "WTQrcodeSignDetailVC"`），设 `qrSignSuccessBlock` |
| `MyQrViewController.scanResult` `0x1008af640` | 扫到的串以 `event-` 开头或含 `zhs.hk` → `WTQrCodeManager polymasAppqrcodeInfo:`（cloudapi.polymas.com，回包只处理 H5 跳转、加课 join_course、加群 join_group_chat，其余提示「暂不支持此功能」，**与签到无关**）；其余 → `getVideoQrCode:` |
| `WTQrCodeManager +getVideoQrCode:…` `0x100ca4af8` | 表单 `{url: 扫到的原串}`，`WTTNetworking postWithUrl:params:…`（与 commonChat 签到接口同一套请求）POST 到 `getScanBookURLWithAction:@"findVideoQrcodeMapDtoByQRCode"` |
| `WTQrCodeManager +getScanBookURLWithAction:` `0x100ca649c`、`WTConfiguration +student2cUrlForApp` `0x10169f478` | `%@/app_2c/scanQRCode/%@`；`WTCHostKey` 未设时主机为 `https://appstudent2c.zhihuishu.com`（表里 1–2 同此，3–4 是测试 IP） |
| `getVideoQrCode` 成功回调 | `isCurrectResponse`（`WTCCategory` `0x10162a9ec`，看根 `status`）→ `rt` → `WTQrCodeScanModel`（YYModel，无自定义映射）；`rt` 为空走失败回调，扫码页提示「二维码已过期」 |
| `WTQrCodeScanModel` / `WTFlipCourseQrSignDtoModel` | `codeType`、`signInfo{signId, expireTime, signType, checkDurationTime}`、根 `currentTime` |
| `MyQrViewController.flipCourseQrSign:` `0x1008b8338` | `codeType == "QR_SIGN"` 时，若从签到页进入，把 `signInfo.signId`、`signInfo.expireTime` 交给 `qrSignSuccessBlock` |
| 块 `0x100feba34` | `signId` 与当前 checkId 不等提示「请从课堂中进入扫对应的课堂二维码」，相等才 `checkSignRequest:` |
| `WTQrcodeSignDetailVC.checkSignRequest:` `0x100febb88` | `userSignInWithUUid:checkId:checkType:longitude:latitude:checkGesture:expireTime:`：checkType = signType（"3"）、经纬度 nil、checkGesture `""`、expireTime = 块参数 |

实现：后端 `ZhidaoClient.resolveQRCode(_:)`（只读；`event-`/`zhs.hk` 不发请求直接 `.qrCodeUnsupported`；`codeType` 不是 QR_SIGN → `.qrCodeUnsupported`；`rt`/`signInfo` 为空 → `.qrCodeExpired`）+ `ZhidaoSignInEvidence.qrCode(ZhidaoQRSignTicket)`（提交前重读详情，类型须为 3、票据 checkID 须等于本签到，否则 `.signInUnavailable` / `.qrCodeMismatch`，不发提交 POST）。expireTime 原样回传，不在本机判过期。前端见 `docs/agents/ui-campus.md`「知到」。

**未验证**：真实回包形态（字段按原生模型属性名构造）、`signId`/`expireTime` 的 JSON 类型（按字符串或数字都能读）。核对脚本（ObjC 方法表解析 + 选择子桩注释的反汇编）当次放在会话临时目录，没入库。

## 真实账号核对：课程在哪（2026-11-16，用户授权只读）

用户登录后首页为空（「我这学期应该有一个大物课程」）。经用户同意，用模拟器里其知到登录态发只读请求（临时 Debug 探针，只记状态、字段名与课程名，用完已删）：

| 接口 | 结果 |
| --- | --- |
| `getStudyingCourseListV6`（isAll 0 / 1） | `status=200`，`rt` 为空——共享课为空 |
| `commonChat/group/chatGroupList` | 1 个群：AI 课「虚拟仿真实验」的班级群（`isClassGroup=1`、`isCourseGroup=1`、`groupState=2`），回包键 courseId、groupCode、groupCreatorId、groupETime、groupId、groupJoinVerification、groupName、groupNum、groupPortraitUri、groupState、isClassGroup、isCourseGroup、muteStatus、role |
| `app_2c/studyv2/queryStudingListV3`（WTLearnMainDataManager +interestCourseListWithPage:pageSize: `0x100884a10`） | **3 门**：大学物理、马原（`type=7`，键 course_path、exam_path、id、img、isShare、isShowSchedule、isStick、isdelete、mapUid、mastery、name、scMapUid、schedule、score_path、type、work_path）；AI 课（键 aiCourse、classId、className、courseId、fileNum、hasStudyCount、id、img、isStick、isdelete、name、teacherImg、teacherName、type） |
| `kg-run-student.zhihuishu.com/student/gateway/common/user/app-course-list-smart`（POST JSON `{uuid}`，`kgCourseRunningMeetCoursesRequest` `0x100882914`） | `code=200`，`data` 为空 |
| `cloudapi.polymas.com/student-app/student/course/queryStudentAgentCourse`（GET） | `data` 为空 |
| `cloudapi.polymas.com/student-app/api/lesson/live/list`（GET，`runningCoursesRequest` `0x100882660`，`data[]` → `WTCourseHavingMeetClassInfoModel{cover, meetCourseId, synClassroom, courseName, teacherName, classIds, courseId, courseCover, path, courseType}`） | 非上课时间，`data` 为空 |

结论：首页加「我的课程」列 `queryStudingListV3`。知识图谱课没有课堂群，上课时的互动与签到在 H5 课堂页（「正在上课」条目的 `path`）；原生 `WTSBaseWkWebViewController setupUserScript`（`0x100ce8a28`）给 H5 注入 baseUuid、baseUserId、baseRealName、basesShoolName、baseSchoolId 等用户信息。要支持这类签到，需在上课时用同样方式核对 `lesson/live/list` 的真实回包与 H5 课堂的签到接口。
