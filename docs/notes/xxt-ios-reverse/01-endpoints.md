# 学习通 iOS 7.0.1 — 端点与类群全景（纯静态分析报告）

> 样本：`/tmp/xxt/Payload/ChaoXingStudy.app/ChaoXingStudy`（com.ssreader.ChaoXingStudy，7.0.1 (build 见 Info.plist)，arm64，fat 分析基线 0x100000000）。
> 材料：`xxt-strings.txt`（strings -a -t x，35.2 万行）、`objc-dump.txt`（otool -oV，2450 万行）、`class-names.txt`、bundle 内 plist 配置。
> **纪律**：全程只读，未向任何 chaoxing/超星/第三方服务器发送请求，未执行二进制。
> 偏移规则：文中偏移一律为 **strings 的十六进制文件偏移**；vmaddr = `0x100000000 + 偏移`（如 3e9ad3b → 0x103e9ad3b）。类名后不带 imp（方法名是 selref、静态字符串无法内联对应到类，见 §7）。

---

## 1. 总览

- **类规模**：`__objc_classlist` 记录 12178 条（即任务所说的 12180 类），去重后 **6508 个唯一类名**（少量静态库重复链接，如 UICKeyChainStore 出现 8 次）；`__objc_catlist` 另有约 2700 个 category。总量级为创高（CGTY，1785 类）的 3.6 倍，是一个"全家桶"型 App。
- **内部工程名**：调试路径泄露 `/Users/yunxiaoyu/Desktop/WorkstageLocal/chaoxingstudyapp/MobileLibrarySail/functionComponets/OAComponent/ClockInComponent/ClockInAPI/ClockInApi.m`（3e38c57）——工程内部名 **chaoxingstudyapp / MobileLibrarySail**（"移动图书馆"血统），按 functionComponets 组件化拆分（OAComponent/ClockInComponent…）。
- **双品牌域名体系**：`*.chaoxing.com` 与 `*.xuexitong.com` 成对出现同一子域（mooc1/passport2/notice/photo/…），由配置切换；另有一批 `*.newvar.com`（passport2/agent，超星旧域名"新维"）。
- **域名解析机制（关键）**：绝大多数业务端点在二进制里只存 **path**（如 `/ananas/job?...`、`/job/submitstudy?...`），host 来自 `CXNoteDomainConfig.plist` 的 **域名键→域名** 字典（如 `mooc1ApiDomainHttps → https://mooc1.xuexitong.com`，§5），运行时拼接；另有一批形如 `%@/mooc-ans/exam/phone/task-list?...`、`%@/api/work/library?...` 的**域名注入模板**（3ec6425、3e33f08）直接印证了这一机制。因此 strings 里带 host 的 URL（1097 条唯一）只是"硬编码直接访问"的子集，**path-only 端点才是主体**，两者要合并看。
- **鉴权/签名**：passport cookie 会话（passport2 域写 cookie）+ 业务参数 `enc`/`stuenc`（DES）。证据链：`CXDESEncrypt` 类（3b34bca）、`DESDecrypt:WithKey:`（3b4c211）、`DecryptUseDesWithEncStr:withKey:`（3b4c46e）、`makeEncCodeWithTimeString:`（3d0e6b3）、`addEncParams:forUrl:`（3c62b4f）、`httpEncPostUrl:formValue:postValue:isWuHan:complete:`（3ce9545，"isWuHan"——武汉大学定制分支）；疑似 DES key 字符串 `d_yHJ!$pdA~5`（3e998c9，紧邻视频进度查询模板，§2.5）；加密前拼接格式 `[%@][%@][%@][%@][%ld][%@][%d][%@]`（3e998a7）。另一族 `cxsignStringWithParams:securityString:`（3c9dcd8）/`cxsignWithGetFormInfo:postFormInfo:`（3c9dd16）用于 H5 表单签名。
- **传输栈**：自研 `CXHttpRequest`/`CXAsyncRequest` + AFNetworking 风格 `GET:parameters:progress:success:failure:`（3b4ddf0）/`POST:parameters:constructingBodyWithBlock:...`（3b51de7）；WebView（WKWebView + JS 桥，CXJSBridge.bundle）承载大量业务页（作业、考试、活动、泛雅）。
- **统计出的子域数**：`*.chaoxing.com` + `*.xuexitong.com` 唯一子域 **93 个**；另有 5read.com（移动图书馆）、superlib.com（名师讲坛）、rhky.com（人大复印库专题）、cldisk.com（超星云盘 CDN）、zhizhen.com（智阅）、sslibrary.com、libsp.net、16q.cn（短链）、newvar.com。

---

## 2. 端点总表（按业务域分组）

格式：`端点 | 用途 | 偏移`；参数模板以字符串原文为准（`%@` 为格式串占位）。带 host 的是硬编码 URL；path-only 的其 host 见 §5 域名键。

### 2.1 passport 登录/注册（passport2.chaoxing.com / passport2-api.chaoxing.com）

| 端点 | 用途 | 偏移 |
|---|---|---|
| passport2-api `/v6/login` | 主登录接口（v6） | 3ebff95 |
| passport2-api `/v5/login?status=bind&retainStatus=1` | 三方登录后绑定已有账号 | 3e54b74 |
| passport2-api `/v5/login?status=openid4&type=2` | 微信/QQ openid 登录 | 3e54b32 |
| passport2-api `/v11/loginregister` | 登录注册合一页 | 3ebfe0d |
| passport2-api `/v11/register` | 注册 | 3e8b5d3 |
| passport2-api `/v11/importcourse`（`?trust=true`） | 注册时导入课程 | 3e5d1a3 / 3e5d1d7 |
| passport2 `/v11/importcourse` | 同上（passport2 域） | 3e5d173 |
| passport2 `/v11/xxtDoAction?type=1` | 登录后引导动作 | 3e7933c |
| passport2-api `/api/cookie`、`/api/cookies` | 写跨域 cookie（免登跳转） | 3e9822e / 3ee920a |
| passport2 `/api/otherdomaincookie?domain=...newvar.com&backurl=...` | 跨域（newvar）cookie | 3e97df0 |
| passport2-api `/api/switchlogin` | 切换账号 | 3e35d90 |
| passport2-api `/api/getuserfids`、`/api/getunitname`、`/api/getUserFaceid`、`/api/changefaceid` | 学校(fid)/单位/人脸 id | 3e59e9d / 3e59e6a / 3e9bc38 / 3e9bc6d |
| passport2-api `/api/verifybindstatus`、`/api/xxtchangephone`、`/api/sendcaptcha`、`/api/renew-pwd`、`/pwd/getpwdforapp?t=1(&v=9)` | 绑定校验/换手机/验证码/找回密码 | 3e5cfa8 / 3e88242 / 3e88139 / 3e6ed0a / 3e6ee2a / 3ebff4f |
| passport2-api `/oauth2/qq/openid`、`/oauth2/weixin/user_info` | 三方 OAuth | 3e97e91 / 3e97ed9 |
| passport2 `/api/extenduserinfo`、`/api/getRecoverLoginInfo`、`/api/recoverLoginInfo`、`/api/removeLoginInfo`、`/api/setmainfid`、`/api/isAbandonedUid` | 登录信息恢复/主校设置/弃用账号检测 | 3e38626 / 3e38721 / 3e386ed / 3e386b0 / 3e38658 / 3e2db93 |
| passport2 `/secVerifyLogin/getSecVerifyConfig`、`/secVerifyLogin/login`、`/secVerifyLogin/register` | 安全校验（滑块/二次校验） | 3ec9b3c / 3ec9bbd / 3ec9b86 |
| passport2 `/logoutAccount/applyLogout` | 注销账号申请 | 3e83280 |
| passport2 `/api/getRecoverLoginInfo` 一族配套 `cxstudy://cxstudy/login` 深链 | — | 3e54dd4 |

配套：`sso.chaoxing.com/apis/login/userLogin.do`（3e35dc3）与 `userLogin4Uname.do`（3e97db9）——用户中心 SSO 登录；`fysso.chaoxing.com/sso/xstsso`（3e54dec）——泛雅 CAS 式跨域 ST 换取；`reg.chaoxing.com/reg/RegisterNew.dll?UserName=%@&UserPwd=%@&Hddinfo=%@&Proc=3&SSVer=%@`（3ec7e48）——老式 .dll 注册接口；`authen.chaoxing.com/authsign/show?certifyType=1|4`（3e811cf / 3e794b8）实名认证；`uc1-ans.chaoxing.com/apis/user/getpersonbyuserid?userid=%@`（3e387b6）、`/apis/phone/user/getperson`（3ec3773）、`/apis/getRoleByTwoUid`（3ec8105）用户中心资料；一键登录走 `wap.cmpassport.com`（中国移动，3fbf85d 合约页）；短信 `sms.chaoxing.com`（plist 键）+ 验证码图 `www.xinyunfuwu.com/vImage.jsp?border=no&mobile=3g`（3e5b0bf）；`OneKeyApi` 类承载一键登录。

### 2.2 mooc1-api / mooc1 / mooc2-ans — 学习业务核心（课程、章节、作业、考试、AI 批改）

`mooc1ApiDomainHttps`（plist）指向 `https://mooc1.xuexitong.com`；CourseConfig.plist 里 `MoocDomain=CourseDomain=https://mooc1-api.chaoxing.com`。mooc1-api.chaoxing.com 硬编码条目：

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/mycourse/getmycourselistwithai` | 我的课程列表（带 AI 课） | 3e59ed0 |
| `/mycourse/leftSlip`、`/mycourse/reLeftSlip?type=%ld&courseId=%@&...` | 课程列表左滑归档/撤销 | 3e9830f / 3e9ad80 |
| `/mycourse/moveTop`、`/mycourse/batchReOrder`、`/mycourse/batchMove`、`/mycourse/batchDelete`、`/mycourse/cataLogReName`、`/mycourse/createCataLog` | 课程排序/整理/目录管理 | 3ea782a / 3ea7cb40 / 3ea785a / 3ea788c / 3e6a71d / 3e6a753 |
| `/phone/nodedetailcontroller/visitnodedetail?courseId=%@&knowledgeId=%@` | 章节节点详情 | 3e33fb9 |
| `/phone/data?courseId=%@&classId=%@&ut=s`、`/phone/data?courseId=%@&ut=t` | 课程数据（学生/教师视图） | 3e87065 / 3ea7233 |
| `/phone/data/course resource/datalist`（`/phone/data/courseresource/datalist?courseId=%@&rootId=%@&require=%@&pageNum=%ld&pageSize=%ld`） | 课程资料列表 | 3e990c5 |
| `/phone/coursecontroller/factors?type=zt`（`&appCourseId=%@`） | 课程专题/导出 | 3ec9ae1 / 3e44296 |
| `/phone/categoryHead?fid=` | 分类头 | 3e5d13c |
| `/phone/api/haveElectiveCourse?view=json` | 是否有选课 | 3e9a723 |
| `/phone/moocanalysis/selfscoredetail?courseId=%@&classId=%@&cpi=%@` | 自评分详情（mooc1 path-only） | 3e87185 |
| `/phone/mirror_course_statistic?courseId=%@&classId=%@` | 镜像课程统计 | 3e2eccf |
| `/phone/data/api/certificate-download?courseId=%@&clazzId=%@&cpi=%@` | 结业证书下载 | 3e870ce |
| `/work/task-list?courseId=%@&classId=%@&cpi=%@`（`&only=1` 变体） | 作业列表（H5） | 3e45e39 / 3e331a2 |
| `/work/stu-work?userId=%@&enc=%@` | 学生作业作答页（enc 签名 H5） | 3e33164 |
| `/work/phone/workLib-list?courseId=%@&classId=%@&openMode=1`（另一模板 `%@/work/phone/workLib-list?...&teachPlan=1` 域名注入）、`/work/phone/publish-list?courseId=%@#INNER`、`%@/api/work/library?courseId=%@`、`/work/task/library?courseId=%@&classId=%@` | 作业库（教师） | 3e5b75d / 3e56324 / 3e2eca4 / 3e33f08 / 3e3320e |
| `/exam/phone/selftest-list?courseId=%@&classId=%@&cpi=%@`（`%@/exam/phone/selftest-list?isMicroCourse=true`） | 自测/考试列表（H5） | 3e8712f / 3e5f3a0 |
| `%@/mooc-ans/exam/phone/task-list?courseId=%@&classId=%@&cpi=%@`、`/exam/phone/exam-tch?courseId=%@` | 考试任务/教师考试页（域名注入模板） | 3ec6425 / 3e2ede7 |
| `/api/workexam/redpoint` | 作业考试红点 | 3e990ae |
| `/visit/doarchive/student`、`/visit/phone/isOpenFace`、`/visit/course/startface?courseId=%@&clazzId=%@&cpi=%@&state=%ld`、`/visit/recoveryDropClazzRecord` | 归档/人脸校验开关/退课恢复 | 3ec3a5e / 3e385d5 / 3e55b6b / 3e9ad1c |
| `/course-ans/courseportal/cxstudy/protal?courseId=%@&clazzId=%@` | 课程门户 | 3e5d0cc |
| `/course/phone/micro-course-node-info`、`/course/phone/square-course-info`、`/course/phone/start-again` | 微课节点/广场课/重开课 | 3e9c4bd / 3e983ba / 3e9b833 |
| `/courseapi/helloinfo`、`/courseapi/createGroup`、`/course/coursecopysingle?...&copyType=copyData` | 课程信息/建群/单课复制 | 3ec3820 / 3e6d12b / 3e99123 |
| `/clazzapi/chatgetallstudata`、`/clazzapi/chatgetstudata` | 班级学生数据 | 3e8ab71 / 3e8abd6 |
| `/teachingClassPhoneManage/phone/*`（courseManage、check-clazz-chat、deleteAssistantOrTeacher(2)、getteacherpower、jumpexpandread、stu-setting-tch、courseManage-permissionSettings） | 教师端班级管理（40 条 path-only 家族，偏移 3e98450–3e9aeec 段） | 3e2ec5a 等 |
| `/teachingClassManage/updateClassFiled` | 班级归档 | 3ec3a95 |
| `/videodanmaku/release`、`/videodanmaku/timerange-danmakulist` | 视频弹幕发布/拉取 | 3e58aad / 3e58ae1 |
| `/mooc-ans/richvideo/allsubtitle`、`/mooc-ans/course/phone/ai-video-summary`、`/mooc-ans/hello.html` | 全部字幕/AI 视频总结 | 3e99aaa / 3e97ced / 3e8fee7 |
| `/ai-ans/chat/send-chat-msg`、`/ai-ans/chat/quit-chat-mode`、`/ai-ans/chat/get-help-document-json` | 章节内 AI 问答 | 3ed3410 / 3ed349d / 3ed3449 |
| mooc2-ans `/ai-ans/ai-evaluate/v2/evaluate/stream`、`/v2/scene`、`/v2/scene-chat`、`/oral/generate-word-evaluation`、`/oral/tips-prompt-stream` | AI 作业批改（SSE 流式）/口语评测 | 3edd5fc / 3edd56e / 3edcd7d / 3edd84c / 3edd802 |
| mooc2-ans `/ai-evaluate/v2/answer/init|submit|check-file-status|update-file|add-messages|add-oral-content|load-data` | AI 批改答题流 | 3edd348 / 3edd440 / 3edd4c3 / 3edd3bb / 3edd641 / 3edd6f2 / 3edd2cc |
| mooc2-ans `/courseunit/units`、`/new-unit`、`/rename-units`、`/coursedata/update/update-read-count` | 课程单元管理 | 3e9b799 / 3e9b7c9 / 3e9b7fc / 3e991c2 |
| `mooc1.chaoxing.com/mooc-ans/mycourse/save-chat-record` | 保存 AI 对话记录 | 3edcd23 |
| `mooc1.chaoxing.com/course/%@.html` | 课程分享页 | 3ea708f |
| `/mooc1-api.chaoxing.com/mooc_3e25960a79dbc.txt` | 埋点/探活 txt | 3e8fe36 |

### 2.3 gas 数据查询 API（General Application Service，课程/班级/章节树结构化查询）

host 由域名键拼（mooc1 系），path 完整保留（fields= 是查询 DSL，价值高）：

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/gas/clazz` | 班级对象查询（7 种 fields 变体：章节树+attachment(video)、教师因子、成员分页 person.fields(userId,username,avatarurl).offset(%@).limit(%@) 等） | 3e6839f / 3e9abff / 3e9be7b / 3e9b4e3 / 3e9b5e5 / 3e9a0bb / 3e994ec / 3e99278 |
| `/gas/course?id=%@&userid=%@...` | 课程对象查询（role/章节/bulletformat/收费 charge/invitecode 等 fields；`isteachcourse=true`、`judgeTecherIsHidden(1)`、`.ut(t)`、`.rankid(1|2)`、`.display(1)` 修饰符） | 3e9a28d / 3e98704 / 3e996ba / 3e9b6e1 / 3e9bcfb / 3e98498 / 3e98520 / 3ed3560 / 3ed34d7 |
| `/gas/knowledge`（`?fields=name,id,optype,card.fields(id,title,cardorder,description)&view=json`） | 章节知识点查询（card=答题卡） | 3e43f96 / 3e9a5e8 |
| `/gas/clazzperson?courseid=%@&clazzid=%@&userid=%@&personid=%@&fields=clazzid,...,popupagreement&view=json` | 课程-人关系（弹协议标记） | 3e99b53 |
| `/gas/card?id=%@&courseid=%@&fields=id,title,description,usetp&view=json` | 答题卡对象 | 3e997cd |

### 2.4 ananas / cldisk — 视频与文件 CDN + 学习任务（核心反作弊面）

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/ananas/job?jobid=%@&knowledgeid=%@&courseid=%@&clazzid=%@&jtoken=%@` | **视频学习任务查询**（jtoken 由服务端下发） | 3e9ad3b |
| `?clazzId=%@&playingTime=%@&duration=%@&clipTime=%@&objectId=%@&otherInfo=%@&jobid=%@&userid=%@&isdrag=%d&enc=%@&dtype=%@&rt=%@&view=json` | **视频/音频进度上报查询串**（path 由 job 数据下发，二进制只存 query 模板；enc=DES，key 候选 `d_yHJ!$pdA~5`） | 3e998d6 |
| `/job/submitstudy?node=%@&userid=%@&clazzid=%@&courseid=%@&personid=%@&view=json` | 章节 node 完成上报（submitstudy） | 3e99857 |
| `/job/myjobsnodesmap` | 任务-章节映射 | 3e9981b |
| `/knowledge/getknowledgecurvideo?courseid=%@&clazzid=%@&knowledgeid=%@&cpi=%@&mid=%@` | 当前知识点视频 | 3e9a6b5 |
| `/knowledge/getnextknowledgevideo?courseId=%@&clazzId=%@&knowledgeId=%@&cardId=%@&attachmentId=%@&cpi=%@&isPhone=1` | 下一节视频（连播） | 3e9a643 |
| `/knowledge/marg?clazzid=%@&courseid=%@&knowledgeid=%@&cardid=%@&userid=%@&control=%@&view=json` | 知识点边看边答（marg=margin 控制） | 3e99a4b |
| `/log/setlog?uid=%@&courseId=%@&classId=%@&chapterId=%@&encode=%@&personid=%@` | 阅读类（图文/书）进度日志 | 3e99972 |
| `s1.ananas.chaoxing.com`、`s2.ananas.chaoxing.com` | 视频 CDN 分片域 | 3e47cce / 3e47ce5 |
| `p.ananas.chaoxing.com/star3/%s_%sf/%s.jpg` | 视频截图 | 3faddfe |
| `mooc1-api.chaoxing.com/ananas/audiostatus/` | 音频状态 | 3e924ca |
| `p.cldisk.com/star3/origin/…`（36 条静态资源 hash）、`p.cldisk.com/star4/%@/origin.jpg`（`?_fileSize=%@`、`?rw=%.0f&rh=%.0f`） | 云盘对象存储（图片缩放参数） | 3ec5d64–3ee59c5 / 3e2ddf8 / 3ec6f70 / 3e2dda9 |
| plist 键：`csDomain`=cs.ananas.chaoxing.com、`d0Domain`=d0.ananas.chaoxing.com、`d0NewDomain`=d0.cldisk.com、`appsDomainHttps`=apps.ananas.chaoxing.com | CDN/下载域 | CXNoteDomainConfig |
| `s99.ananas.chaoxing.com/ananas/editor-inner.html?conf=%@&params=%@&t=%.0f` | 富媒体编辑器 H5 | 3e79604 |
| `convertservice.chaoxing.com/srt/querySrtResult` | 字幕转换结果（VideoSrtApi） | 3e61187 |

进度上报的通知名族（反作弊语义）：`VideoProgressSubmitFailed`（3ec721d）、`VideoProgressSubmitNeedVerify`（3ec7237，需人脸/验证）、`VideoProgressSubmitAgainResult`（3ec7255）、`VideoProgressSubmitTerminationNotification`（3ec7274）、`VideoProgressSubmitIllegalOperateNotification`（3ec729f，判定非法操作）。

### 2.5 mobilelearn — 课堂活动 H5（签到/选人/评分/抢答/白板/词云/教案）

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/newsign/preSign?isTeacherViewOpen=1&activePrimaryId=%@&courseId=%@&classId=%@` | 签到发起页 | 3ed3afb |
| `/newsign/studentSign?rcode=%@&uid=%@` | 学生签到（rcode） | 3e6f04c |
| `/newsign/gotasksign?circleId=%@&uid=%@&tid=%@&appType=17` | 圈子签到 | 3e628d4 |
| `/pptSign/gotasksign?courseId=%@&classId=%@&puid=%@&source=%@`（`appType=15`、教学日历变体 `source=1&showSaveBtn=0&hideBeginButton=1&isTeachingCalendar=1`） | PPT 签到活动 | 3e33785 / 3e34062 |
| `/sign/produceSignView?uid=%@&tid=%@&appType=1|2|5`、`?uid=%@&tid=%@&bbisd=%@&groupId=%@&appType=6` | 签到视图（不同 appType：课程/小组/直播/群） | 3e337fc / 3e6986e / 3ea6509 / 3e80704 |
| `/selection/preAddSelect?uid=%@&tid=%@&appType=1`、`/noticeselection/produceview?uid=%@&tid=%@&appType=2`、`/answer/productAnswerView?uid=%@&tid=%@&appType=1|2` | 选人/投票/答题活动（appType 区分场景） | 3e338e4 / 3e698ce / 3e3382a / 3e6989c |
| `/pptAnswer/createTaskAnswer?courseId=%@&classId=%@&puid=%@&source=%@`（教学日历/教师视图变体） | 抢答创建 | 3e5b985 / 3ed3bfd / 3e34183 |
| `/pptPingFen/createTaskGrade?...` | 评分活动 | 3e5bac0 / 3e33e14 |
| `/pptTestPaper/preAddQuestion2quiz?courseId=%@&classId=%@&uid=%@&appType=15&source=1&showSaveBtn=0`、`/testPaper/preAddQuestion?uid=%@&tid=%@&appType=1|2|5|6`、`/pptTestPaper/preAddQuestion`（3 变体） | 测验/问卷题目录入 | 3e339cb / 3e33753 / 3e6983c / 3ea64d7 / 3e806d2 / 3e33a61 / 3e3b3ca |
| `/v2/apis/sign/saveOrBegin?now=1&timeLong=1800000&from=voice&courseId=%@&classId=%@` | 语音签到开始（30 分钟） | 3ed39d6 |
| `/v2/apis/active/activePanel`、`activePanelForClassSpace?...&DB_STRATEGY=RANDOM&mappingCourse=%td` | 活动面板 | 3e9b35a / 3e9b396 |
| `/v2/apis/active/createTeachPlanActive`、`getPPTActiveInfo`、`reNameById` | 活动创建/详情/改名 | 3e99d09 / 3e589c0 / 3e9a053 |
| `/v2/apis/answer/beginAnswer?courseId=%@&classId=%@`、`/selectperson/beginSelectPerson` | 抢答/选人开始 | 3ed3aa8 / 3ed3a49 |
| `/v2/apis/activePlan/*`（createCourseware、createTeachingPlanFolder、getCourseWareList、getTeachingPlanFolderList、getTeachingPlanList；`DB_STRATEGY=COURSEID&STRATEGY_PARA=courseId`） | 教案/课件管理 | 3e99f2b / 3e9bf74 / 3e98b43 / 3e98c67 / 3e98a8e |
| `/widget/teachingPlan/*`（createPPT、createChapterPPT、updatePPT、cloneTeachPlan、cloudPptBeginClass、getClassroonPlans、getPPTFileList、movePPTFiles、fileSetTop、teachPlan_App?...&pageType=1、teachingPlanListView、checkPPTInfo、getPPTSameNameCount 等 20 条） | 云教案/PPT 全家桶 | 3e99f9c–3e9bfed |
| `/widget/active/stuActiveView`、`teaActiveView`、`restartActive?activePrimaryId=%@&timeLong=%@` | 活动 学生/教师 视图、重新发起 | 3e332b8 / 3e33238 / 3e988e1 |
| `/widget/apis/renwu/*`（getRenWuTitleAndContent、setRenWuTitleAndContent、groupAnswer、studentSaveRenwu） | 任务(renwu)活动 | 3e9b41b / 3e9b466 / 3e67f17 / 3ea91c7 |
| `/widget/apis/discuss/getDiscussStatus?classId=%@&activeId=%@`、`/widget/discuss/wordCloud(Page)?topicId=%@` | 讨论/词云 | 3e9a416 / 3e86892 / 3e86849 |
| `/widget/quickvote/goQVote?courseId=%@&classId=%@&puid=%@`（教学日历变体） | 快速投票 | 3e33972 / 3e340f3 |
| `/widget/whiteboard/addwb?courseId=%@&classId=%@` | 白板 | 3e5b7b6 |
| `/widget/CWareDataController/*`（createStuFeedback、overFeedback、sortCPlans、deleteCPlansById） | 课件反馈 | 3e3429a / 3e99d9d / 3e9903b / 3e98f65 |
| `/widget/userStudyInfo/studyInfo?courseId=%@&classId=%@&uid=%@&cpi=%@&ut=%@` | 学习信息 | 3e6a06e |
| `/widget/courseClassConfig/*`（getClassConfig、getCourseManageStatus、setCourseManageStatus、setPushToWeixin） | 班级课程配置 | 3e9b86b–3e9bb5b |
| `/widget/score/api/changeAllScore`、`/v2/apis/integral/getIntegral` | 改分/积分 | 3e9b0f3 / 3e9afe3 |
| `/ppt/taskAPI/*`（taskList、getActiveDataV2、getActiveLibraryCount、asyncActiveLibdata、batchsetdel、setdel、moveActive、savetp、updatetp、addIosUnint、addIosUnintForStu 等 15 条） | 活动库任务管理 | 3e9a1af–3e9a79c |
| `/ppt/renwuAPI/getActive`、`/getAttend`、`/ppt/taskAPI/getTeacherActiveListV2`、`/ppt/activeAPI/delActiveOneOrMoreFromLib`、`personalActiveLibraryV2`、`/ppt/activeAPI/taskactivelist` | 活动/考勤数据 | 3e67f6e / 3e67edf / 3e987f0 / 3e98ec3 / 3e98e7c / 3e99090 |
| `/mobilelearn.chaoxing.com/task/getStuWorkAndExamSkipUrl`、`getTeaWorkAndExamSkipUrl`、`/task/stuSubmit`、`/taskthesis/teacher/start` | 作业考试跳转/论文 | 3e45de3 / 3e5b4c8 / 3ea918b / 3e5bbdb |
| `/selectperson/getuser`、`goselectperson`、`/notice/sendNotice`、`updateNotice`、`/page/ppt/mobile/*`、`page/active/mobile/mobileActiveRecycleBin` | 选人/通知/课件列表 | 3ed3b6a / 3e3387f / 3e6e9e2 / 3ec4555 / 3e9097d / 3e61387 |
| `/phoneactivehistory/phonetimelist?chatId=%@&from=%@` | 活动历史 | 3e32fd4 |

`mooc1-api.chaoxing.com/gas/knowledge` 与 mobilelearn `widget/*` 是活动数据面，`mobilelearn` 域名同时是 `TeacherCourseDomain`（CourseConfig.plist）。

### 2.6 study-api — 学习活动服务端 API（原生调用）

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/apis/active/common/saveActiveByBatch` | 批量发起活动 | 3e99d59 |
| `/apis/active/common/endActive?courseId=%@&classId=%@&activeId=%@` | 结束活动 | 3e98882 |
| `/apis/active/chapter/newChapterActive` | 章节活动 | 3e5bc91 |
| `/apis/active/resource/newResourceActive` | 资源活动 | 3e99cb5 |
| `/apis/active/courseOffered/getCourseOffered`、`updateCourseOffered` | 开课信息 | 3e9b251 / 3e9b29b |
| `/apis/active/courseintegral/changeScore` | 课程积分改分 | 3e9b0a1 |
| `/apis/config/courseClass/getSynActiveToOtherClassEnable`、`setSynActiveToOtherClassEnable` | 班级活动同步开关 | 3e9b982 / 3e9ba09 |

### 2.7 learn.chaoxing.com — 用户关系/群组/订阅（80 条）

| 家族 | 代表端点（偏移） | 用途 |
|---|---|---|
| `/apis/user/*` | updateUser（3e384d2）、uploadhead（3e79417）、getUserRights/updateUserRights（3e3849f/3e388c3）、getUserValidateMsgs、updateValidateMsgStatus、sendRandomPwd4Update、setUserRecommendConfig、getUser4CByEmailOrPhone、searchUserByPhoenOrIncode（拼写错误照抄）、searchUserWithCnt、delUserValidateMsgV2、getSuperFlowerConfigs | 用户资料/权限/验证消息 |
| `/apis/friend/*` | addUserFollow/addUserFollowEachOther/delUserFollowV2、updateUserFollowAlias、asks/answer/cancelAsk、sendValidate2C | 好友关注/提问 |
| `v2apis/friend/*` | getFollowers、getFollowStatus、isFollower | 关注关系 |
| `/apis/im/*` | addUsers2Chatgroup(4C/V2)、delUsersToGroupBatch(For104)、creatChatGroups、createChatGroupIncode、dissolveChatGroup、muteChatGroup、syncChatGroupAdmin、updatetChatGroupName/Desc/Info、sendMsgForClent、sendMsgImage、getImUserinfo、updatetUserImPass | 群聊管理（原生 IM 管理面） |
| `/apis/persongroup/*` | addPersonGroup、addUser2PersonGroupV2、deletePersonGroup 等 10 条 | 个人分组 |
| `/apis/dept/*` | creatUnitDeptChatGroups、creatCustomDeptChatGroups、creatDeptCircle、createDeptIncode/closeDeptIncode | 部门群/圈 |
| `/apis/contact/*`、`/apis/market/getInviteUser`、`/apis/service/*`（appConfig、config、loginConfig、sendInviteMsg） | 通讯录/邀请/服务配置 | 3ec3f72–3ec00a1 |
| `/apis/scribe/*` | getScribeCatas、getScribeAudioItems、getScribeNpSearch、getScribeVideoItems、getScribeRssRecomm 等 9 条；`/webapp/scribe/detail?skey=%@&id=%@&stype=np|rss` | 订阅（报纸/期刊/RSS，移动图书馆血统） |
| `/apis/praise/*`、`/apis/stat/getUserStatistic` | 点赞/统计 | 3e8eff6 族 / 3e9ef48 |
| `/im/addcg?cgid=%@&cgname=%@&logo=%@`、`/html/info/load.html`、`/friend/readrank/rankList`、`/html/printAll.html`、`/html/activityGraph/count.html?puid=%@&tid=%@`、`/jsp/dom.jsp` | 群跳转/阅读排行 | 3e6c7f3 / 3e553fe / 3e5edce / 3e47d3f / 3e8da56 / 3e2fe83 |

### 2.8 wap.imapi.chaoxing.com — IM 长连接服务 REST 面（环信 + 自研 usergroup）

`/api/token/client/%s`（3faf4fe）、`/api/sensitive/list|version`（敏感词）、`/api/device/apn/%s|nonotice/%s`、`/api/related/groupid/getcxgroupid|gethxgroupid|save/%s/%s`（超星群↔环信群映射）、`/api/usergroup/groups/*`（create、del、members、mute、batchjoin、manage/batchdel、updategroupname、detail…）、`/api/usergroup/rooms/*`（create/join/quit/info/update）、`/api/usergroup/msg/*`（room、room/last、offline、delroommsg）、`/api/usergroup/uploadfile/img|voice`（3faf834/3faf86f）。（全部 29 条，偏移 3faf370–3fafb16。）

### 2.9 zhibo / live — 直播

| 端点 | 用途 | 偏移 |
|---|---|---|
| zhibo `/apis/live/createLive` | 创建直播 | 3ea24d4 |
| zhibo `/apis/live/put/watchMoment?`、`/live/xxt/watch/update?`、`/apis/live/watch/end?` | **观看时长上报/结束**（直播进度） | 3ea2736 / 3ea263e / 3ea2706 |
| zhibo `/apis/live/watching/counts?`、`/live/watch/counts?` | 在线人数 | 3ea26d0 / 3ea2670 |
| zhibo `/apis/live/saveOrUpdateKnowledgeLiveJobStudent?` | 章节直播学习任务记录 | 3ea276c |
| zhibo `/apis/live/whetherExistNoClassRoomLiving`、`/apis/live/addEvaluation?` | 无课直播检测/评价 | 3ea2504 / 3ea25fb |
| zhibo `/live/checkPwd`、`/live/getCourseware`、`/live/mobileSharePageLive?streamName=%@&vdoid=%@`、`/live/yunshi/get`、`/zhibo.chaoxing.com/%@` | 密码/课件/分享页/云识 | 3ea27f3 / 3ec96cf / 3e9238b / 3ea269e / 3e6c7b6 |
| live `/liveAPI/*`（allLivingByChatId、checkNewLivePwd、getlivestatus、getNewLiveStatusList、getOnlineCount、updateOnlineCount、newLiveDetail、selectLiveReplayTime、sendMessageM、getLivePariseCount、setLivePariseCount、updateLiveStatus） | 直播状态/消息/点赞 | 3ec3889–3ea259b |
| live `/taskpagelive/gonewlive?courseId=%@&classId=%@&puid=%@&source=%@`、`/zhibo/noteLive?userId=%@&type=%d`、`/zhibo/liveReview?streamName=%@`、`liveTelecast` | 直播页/回放 | 3e5b92b / 3e3b427 / 3e6c88c / 3e894cc |
| `tvu.chaoxing.com/api/score/server/common/pushScore` | 直播积分推送 | 3e80f05 |
| `meeting.chaoxing.com`（rkDomain 键） | 会议 | plist |

### 2.10 x.chaoxing.com — 同步课堂 / 投屏（CXKetang）

| 端点 | 用途 | 偏移 |
|---|---|---|
| `/apis/synclassroom/getUserUnfinishedClassroomLive` | 未完成同步课堂 | 3eab6ec（另有 selector `checkForUnfinishedClassroomLiveWithComplete:` 3c832de 佐证） |
| `/apis/toScreen/*`（topicToScreen 3e83138、resourceToScreen 3e83029、noticeToScreen 3e831c6、noteToScreen 3e8316b、imMessageToScreen 3e831fa、courseChapterToScreen 3e83094、courseCatalogToScreen 3e830cf、sendCmdToClient 3e8305f、toScreenSwitchStatus 3e99c28、getNewConnectCode 3e9fcfb、isCodeValid 3e9fd3e） | 投屏控制（11 条） | 见列 |
| `/endpointWS/websocket?channel=%@&user=resourcePageXXT_%@` | WebSocket（资源页） | 3e5eb7f |
| `/apis/connectInviteCode/get|setInviteCodeStatus`（3e9b8fe/3e9b940）、`/apis/choiceClass/choice?courseId=%@&classId=%@`（3e99c6f）、`/course/getClassInvitecode?classId=%@&fid=%@`（3e2ea24） | 邀请码 | 见列 |
| `/apis/resControl/*`（scroll 3e8310a、imageZoom 3e585c4、imageRotate 3e58591、imageMove 3e585fe、imageControlByGes 3e58645） | 教师对屏控制手势 | 见列 |
| `/x.chaoxing.com/screenApp`（3e2e80a）、`/scannerPage`（3e2f09e）、`/teachPlanToScreen`（3e8319d）、`/mediaPreview/toVideoControlPage`（3e45d86） | 投屏 H5 页 | 见列 |
| Agora 日志路径 `/CXKetang/agoraRTC.log`、`/CXKetang/agoraRTM.log` | 声网 RTC/RTM（同步课堂音视频） | 3e596b2 / 3e5969b |

### 2.11 kb — 课程表（Curriculum* 20 类 + kb.chaoxing.com）

`/apis/curriculum/getLesson`（3e9f4a7）、`getSchedulePlugin`（3e9f3fc）、`getZhiboktStatus`（3e9f4d9）、`updateAction`（3e8e4a0）、`updateLessonConfig`（3e9f46c）、`createCXMeet`（3eab06e）；H5：`/res/app/curriculum/schedule.html?role=1`（3e2e91c）、`locationHistory.html`（3e790ff）、`classSpaceList.html?from=client`（3e7f09b）、`cxcourse.html?uuid=%@&qrcode=%@`（3eab0a3）。

### 2.12 seat-yd — 图书馆座位预约（OrderSeatApi）

`/apis/library/getCampusLibraryInfo`（3e6b195）、`getLibraryRoomSeatInfo`（3e6b28e）、`selectSeat`（3e6b2cf）、`quickSelectSeat`（3e6b1d4）、`getLibraryAppointmentInfo`（3e6b20e）、`myAppointmentList`（3e6b252）、`cancelAppointment`（3e6b304）、`earlyLeave`（3e6b36f）、`sign`（3e6b340，到馆签到）、`myLearningInfo`（3e6b15c）。

### 2.13 money — 钱包/红包/支付（AlipaySDK）

`/apis/money/getWalletBalance`（3e38758）、`/apis/pay/getPurse`、`/apis/pay/signature`（3ec3e82/3ec3cac，支付签名）、`/apis/pay/alipayNotify_client`（3ec3e4a）、`/apis/pay/getRewardUserList`（3e8f0a4）、`/purse/api/ds/selectMoney`、`/purse/myPurse`（3e6c760/3e6be13）、`/apis/packet/*`（packetSend、packetPayStatus、packetStatus、getRedPacketBless、getVipRedPacketCfg、updateAttachs）、`/redpacket/split`、`/redpacket/feedback/index?id=%@`（3ec3cda–3ec3eaf）。

### 2.14 阅读域 — 移动图书馆血统（mc.m.5read.com / superlib / sslibrary / xueya / zhizhen）

`mc.m.5read.com/apis/…`（epubBookDetail.jspx?dxid=%@、getNpDetailList、rssCataList/rssChannelItemList、searchVideos/videoCatas/videoRecoms/videos/videoVo、fanzhou/recommend.jspx?type=1|2；子域 book/eng/jour/newspaper/qw.m.5read.com，3ec19c5–3ec8293）；`m.5read.com/apis/ird/reco.jspx`；`m.superlib.com/api/group/hotinfo/hotInfo.jspx?schoolid=%@&hot=jour|np`；`pro.superlib.com/wx/lecture/*`（list、search、info/list、video/list——名师讲坛）；`log.sslibrary.com/servlet/AddReadRecords?deptid=%@&username=%@&ssnumber=%@&fenlei=%@&btype=%i`（3e54479，阅读记录上报）；`path.sslibrary.com/cat/cat2xml.dll?kid=%@&a=%@`；`xueya.chaoxing.com/micro-library/#/common/library/?recom=0&fidEnc=...`（3e812a1）；`ss.zhizhen.com`、`auth.zhizhen.com`（智阅）；`ketang-zhizhen.chaoxing.com/education/student/mobileStuActiveList`（3e811cf）；`mguide.chaoxing.com/views/guide/zhizhen/mobiletransferpage.jsp`（3ebde74）；`openapi.libsp.net/api/openAccess/model/*`（3edcf96–3edd07a）。

### 2.15 首页/推荐/应用中心

home-yd：`/apis/banner/getConfigInfoForXsqy`（3e6a30c）、`/apis/data/getAdsRecommend`（3ea9443）、`/getIdxSourceVoByPoolId`（3e58506）、`/home/getcxHomePage?incode=cx&v=1`（3e59d9d）、`/proxy/gopage`（3ee7e1a）。rec2：`/api/v1/recommend/home|related|disinterest|resource/history|timestamp|getvoiceurl`、`/api/v1/channel/getResources`（3ebe092–3ec5619）。apps.chaoxing.com：`/apis/right/getHomeConfigByUid.jspx`（主页配置核心，3e62f2f/3e62f7d）、`/apis/app/*`（appInfos、boundApps、recommendApp、getUserBooks、recordUserBooks）、`/apis/subscribe/*`（14 条订阅）、`/apis/recent/*`（常用记录 8 条）、`/apis/mright/createRandomIncode`、`/apis/apk/apkInfos(4show).jspx`、`/apis/home/getHpXsqy.jspx`、`/apis/facade/subsStuCourseBatch.jspx|deleteResources.jspx`、`/elog/v1/app/problemLog/uploadLog`（3ea0f96）、`/apis/log/getUserOperLogs.jspx`。v1.chaoxing.com：`/mobile/userRoleApp?fid=%@&roleid=%ld`、`/mobile/appMarket`、`/appInter/getFidApps`、`/teaching/getCourseStatus`、`/teaching/courseEdit`（3e7f050 段）。

### 2.16 AI 家族（学习通 7.x 的主推方向，XueBan 245 类）

| 域 | 端点 | 用途 | 偏移 |
|---|---|---|---|
| agent.chaoxing.com | `/ali-text-search/all-model/v2/sse/model/`、`/sse/summary`、`/deepseek-bot/sse/`、`/sse/vl/`（视觉）、`/debate/stream`、`/ppt/create|structure|status|download|cover`、`/aipptcn/api/…`（chat/network、chat/v2/task、design/v2/save、download/export/file、template_component/suit/search） | **统一 LLM 网关**（SSE 流式、多模型、DeepSeek、AIPPT） | 3edc7a8–3ed85b6 |
| literaturesearch.mh.chaoxing.com | `/agent-search/work-flow-search`、`/agent/wfw/app-list`、`/sse/events`、`/status-wrapper/query`、`/prompt/data|type|yhc/channel`、`/yhc/agents`、`/share-talk/add|table/export-excel`、`/welcome-recommend/recommend`、`/literature/res/api/rerank`、`/fire-fly/faq?appId=%@`、`/fire-fly/skill-guide?appId=%@`、`/proxy/centerspage/openApi/getAllAbilityCenter` | AI 检索/智能体（yhc=智慧树? 智阅系） | 3ebc961–3edd8ed |
| path-only `/firefly/v1/*` | `chat/completions`、`chat/stop`、`session/create`、`model/list`、`skill/list|bind|unbind`、`file/upload`（FireflyApi 类承载） | AI 会话 OpenAI 风格 API | 3ed70c2–3ed7307 |
| path-only `/find/*` `/aigc/*` `/cloud/*` | `multi_search`、`multi_search_new`、`knowledge`、`work_flow_search`、`aigc/real_time_search`、`aigc/knowledge_search`、`aigc/getLocation`、`cloud/open_cloud_folder`、`cloud/find_file` | AI 搜索/AIGC | 3ee556b–3ee5713 |
| stat2-ans | `/study-ai/api/*`（talk、info、new-conversation、update-record、last-record、chat-cancel、feedback、datasource、upload-file）、`/stat2/study-ai/api/*`（welcome/data、special-data/list、talk、datasource）、`/bot/*`（talk、index、upload-img、upload-file-v2、api/bot-info 等） | 学习 AI 助手（学伴语料/对话） | 3ed76a6–3ee515a |
| robot.chaoxing.com | `/chat?unitId=…&robotId=…&courseid=%@&referUrl=…`、`/coze?unitId=%@&robotId=%@`（**扣子 Coze**，XBCozeApi 类）、`/v1/api-agent/getRobotInfoByRobotId`、`robotList/batch`、`/v1/api/robotQA/robotList` | 课程机器人/Coze 接入 | 3e55cf3 / 3ea6f3a / 3e8af0c / 3ed6ec5 |
| robot-lc.chaoxing.com | `/v1/front/mobileLearnComp`、`/mirrorCourse`、`/timeTip`、`/v1/api/doorChat/learnComp/check`、`mirrorCourse/check` | AI 学习组件（learnComp） | 3e55dde–3e9c47f |
| ai.chaoxing.com | `/api/v1/ocr/common/sync` | 通用 OCR | 3ed25c0 |
| cv-p.chaoxing.com | `/classSpace/*`（addChat、addSpaceUser、addSyncClass、chatTransfer、delSpaceUser、delSyncCourse、disableClassSpace、exitClassSpace、getExitSwitch、getSyncClass、updChatName、updExitSwitch）、`/teaching/mobileIndex?fid=1385`、`/teaching/importCoursePage`、`/toAuthorize` | 同步课堂空间/教师端 | 3e9c038–3ea71f8 |
| stat2-ans（旧学习统计） | `/mobile/study?courseid=%@&clazzid=%@&uid=%@&cpi=%@`、`/mobile/index?courseid=%@&clazzid=%@&cpi=%@&ut=t#` | 学习进度 H5 | 3e87014 / 3e2ed05 |

### 2.17 消息/通知/待办

message.chaoxing.com：`/apis/cuser/getUserRemind|updateUserRemind`、`/apis/msg/messageDetail`、`/apis/pmsg/getUserSwitch|setUserSwitch|registerUmeng|logoffUmeng`（3e87541–3e9d667，友盟推送注册联动）。notice 域（notice.chaoxing.com/notice.xuexitong.com）仅在 plist 配置，无硬编码 path（运行时拼接，path 待 IDA 追）。`todo.chaoxing.com/`（3e7a5b6）、`task.chaoxing.com/front/output/index.html#/teacherTask`（3e2ee84，教师任务 H5）。specie.chaoxing.com `/apis/message/myPraiseListWithPoff`（3e580dc）。

### 2.18 风控/埋点/设备

| 端点 | 用途 | 偏移 |
|---|---|---|
| detect.chaoxing.com `/api/mobile-version?uid=%@&view=json`、`/api/monitor-version?uid=%@&version=%@&view=json`、`/api/detect/device_list`、`/api/detect/devices` | 风控版本/设备检测 | 3e999bf / 3e999ff / 3ebe68b / 3ebe60c |
| data-xxt.aichaoxing.com `/analysis/ac_event`、`ac_mark`、`course/tab`、`datalog`、`recommend(s)`、`tab` | 行为埋点/推荐实验 | 3ebcc2b–3ebcc5d |
| rizhi.chaoxing.com（plist 键） | 日志上报域 | CXDomainConfig |
| umeng：`ulogs.umeng.com`、`ulogs.umengcloud.com`、`errnewlog(os).umeng.com`、`ucc.umeng.com`、`dsp.ads.umeng.com`、`aspect-upush.umeng.com/occa/v1/event/report`、`developer.umeng.com`、`cnlogs.umeng.com` | 友盟 U-App/U-Push/U-APM | 3f8667c 等 |
| 听云：scheme `tingyun.35018`；NBSOOM 源码路径 `/Users/blue/Documents/blueFinder/SDK/NBSOOM/...` | NBS APM | Info.plist / 3f76a75 |

### 2.19 行政办公考勤（supportoffice + /api/apps/punch + daily/monthly）

行政打卡（企业微信式考勤，ClockIn* 33 类 + Attend* 25 类）：
- `supportoffice.chaoxing.com/api/apps/punch/user/attend?deptId=%ld&uid=%ld&datetime=%@&sign=officeApp&enc=%@`（手动，3e47bdd 邻近见 3e8947c 段）、`auto/user/attend`（自动打卡）、`user/list`、`user/day/statistics/list`、`user/month/list`、`user/month/statistics/list`、`user/add`、`user/edit`、`user/validate?deptId=%ld&wifiMac=%@&latLng=%@&datetime=%@&sign=%@&enc=%@&bluetoothMacList=%@&uid=%@`（**WiFi/蓝牙/定位三因子验证**）、`auto/user/validate`、`user/face/match`、`user/face/verify`、`user/face/verify/match`（人脸打卡）、`notice/config/find|save`、`auto/user/add`（偏移 3e38fb4–3e39691，全部带 `sign=officeApp&enc=%@`）。
- `/api/figure/attend/bluetooth/list|add|delete?deptId=%@&uid=%@...`（蓝牙考勤设备管理，3e3975c–3e3984d）。
- `/daily/*`（count、punch/list、unpunch/list+count、early/list、late/list、leave/list+type、goout/list、noAttend/list、overtime/list、workinghours）与 `/monthly/*`（total/count、user/attend/days+list、user/early、user/late、leave/type /count、leave/user、goout/user、overtime/user）——统计报表，全部 `sign=officeApp&enc=%@`（3e88496–3e891ec）。
- `supportoffice.chaoxing.com/front/page/index?fid=%@&uid=%@&fName=%@`（H5 首页）、`/api/plat/*`（course/push、device/bind/check、gede/shelf、magazine/push）。
- `/group/list/bymanager`、`/api/v1/channel/getChannelSort` 等段（3e8940d、3e7bd07）。

### 2.20 云盘（upload/v2 + sharepan + resource）

path-only：`/upload/v2/uploadfile`、`/upload/v2/saveUrlResource`、`/upload/v2/share`、`/upload/v2/sarepan`（原文如此，疑 sharepan 拼写 bug）、`/api/v2/sharepan/*`（14 条：dirlist、list、move、rename、newfld、newfle、save、save2user、search、sortedfiles、delete、getUserAuth、addFolderAuthMembers、getFolderAuthMembers、saveFolderMemberAuth、deleteFolderAuthMembers、downloadAudit、getAuditRecord）、`/api/v2/share/*`（30 条：create、save、save2share、saveShare2Share、copyUserRes2Share、JoinShareFolder、setJoinUsersRole、updateincode、delusers、userslist、downloadUrl、getDirs、newExtinfoFile、checkAndCreateShare 等）、`/api/v2/*`（getMyDirAndFiles、getDownloadUrl、objectid2DownloadUrl、getMediaInfo、crcStorageStatus、crc2fle、unZipAndRar、convert/getMediaDuration、recyclebin/*、favorite/*、createChatRoom、resourceBarrage、resourceDetailUrl、extfileInfo）（偏移 3ee8703–3ee9ac2 整段）。resource.chaoxing.com `/apis/cloud/*.jspx`（getRecs、getRecsV2、insertRecs、moveRecs、searchRecs、hasRecs、createFolder、editFolder、deleteRecs、getFolderHierarchy、updateNorder、updateTopsign——云书房，3e57156–3ea6348）。`pan-yz.chaoxing.com`（panDomain 键）、`ypdownload.chaoxing.com`（ypDomainHttps）、`sharewh(2).xuexitong.com/xuexi365.com`（wh=微信 H5 版）。

### 2.21 其他业务面（简表）

- **lcyd.chaoxing.com**（学习空间作品/评论/点赞）：`/apis/comment/*`（addComment、getCommentList、commentSetTop…）、`/apis/data/*`（addData、getDataList、getMyPlayHistoryList…）、`/apis/praise/*`、`/apis/label/*`、`/apis/file/getFileStatus`、`/res/know/app/video/*`（3e57900–3e7c47a）。
- **bookyd.chaoxing.com**：`/apis/notebook/getBookNoteBook`（3ec6d42，图书笔记）。
- **wordyd/wps.chaoxing.com**（plist 键）：文档预览；`appcd.chaoxing.com/pdf-convert/api/%@`、`/pdf-convert/history?appId=app_scan|app_sjcc`（扫描/试卷成分，3e70aa6–3e80d51）、`/punch-class/index?classId=%@&classChatId=%@`、`/punch/add`、`/writing/writingTask/newTask`（作文，3e33921）、`/job/v2`。
- **special.chaoxing.com / specialpack / special.rhky.com**：专题（`/apis/special/getHisSpecialList`、`getSpecialChapterFavList`、`/mobile/secial_mobile_list`（原文拼写）、`special.rhky.com/mobile/mooc/tocourse/%@`、`toinfo/%@`）；**yz4.chaoxing.com**：自建资源库（`/selfBuiltProject/*` 12 条：buildSelfSubject 3e7f28c、addOrUpdateFolder 3e5f29d、batchMove 3ea799e、batchDelete 3ea79d2、topsign 3ea7934、cancleTopsign 3ea7966、shareFolder 3e6a1c3、indexList 3ea78c0、deleteFolderOrSubject 3ea78f4、backSort 3e8dc7c）、`/circlemarket/index?channelId=1000000616&name=云舟专题`（URL 编码，3ec7322）、`/service/subjectInterface/getSubjectByPuid`（3e9ff70）；**yz6.chaoxing.com/group/addUI**（3e5bb25）。
- **watermarkyd.chaoxing.com**：`/apis/watermark/addAppMark`、`getFontList`（3ef694a）。
- **xingyun.chaoxing.com/**（3ee5f9c）、**gdhydx.jxjy.chaoxing.com**、**cjkt.jxjy.chaoxing.com**（继教）、**jwdatatb(.fy).chaoxing.com**（教务对接）、**hust.fanya.chaoxing.com**、**paycenter.fanya.chaoxing.com**、**fanyalubodata.fanya.chaoxing.com**（fyLbDomain 键）、**fanya.zyk2.chaoxing.com/mobile/prep/searchMoocName**（3 变体）、**fanyappfy.chaoxing.com**（FanyaAppDomain）、**jcztapi.chaoxing.com/pub/fanya/checkMoocId**（3e9c5b0）、**mooc1-1.fy.chaoxing.com / astats.fy.chaoxing.com**（plist 键）。
- **fystat-ans.chaoxing.com**：`/scoreApi/addScore`、`/scoreApi/findScoreList`、`/teachClass/addClsMultiMember`（3e6d484–3e583dd，泛雅成绩）。
- **fe.chaoxing.com**（前端静态页）：`/front/erasure/index.html`（涂鸦）、`/front/groupchain/pages/app.html#/index?type=0|1`（群接龙）、`/front/ktmeet/pages/aiminutes.html?meet_uuid=%@`（会议 AI 纪要）、`/front/scanning/index.html`、`/front/privacyInfo/infoList.html`（3e33627–3ebb7e5）。
- **vspace.chaoxing.com**：`/mobile/classspace/myclassess`、`/api/class/c/setting/permission/su`；**jcuc.chaoxing.com** `/inter/classSpace/getSycnClass`；**jcxygl.chaoxing.com**（AlmightyPrintHttps，万能打印 `/lab_m/#/redirect`）。
- **短链/分享**：`16q.cn`（shortUrlDomain，`https://16q.cn/Yt9sdb`）、`img1.16q.cn`。
- **misc**：`yumao.puata.info/cc_info`（3f86772，鱼猫？用途待查）、`xx.mh.chaoxing.com/3rd-html/xiaoxing/introduce-yhc.html`（3ed959a，小星 AI 引导）、`sx.chaoxing.com/training/page/(teacher|stu)/app`（3e2eef8/3e55af0，培训）、`supportoffice` 见 §2.19、`www.xinyunfuwu.com/(book|mag)submit.do`（荐购）、`mobilewx.chaoxing.com/widget/weixin/formatWeixinQrcode`（3e6f11d）。

### 2.22 第三方 SDK 域（非超星）

百度地图（api.map.baidu.com、newclient/client/cnloc/sv/newvector/v.map.baidu.com、sofire.baidu.com 安全校验、aispace.baidu.com）、支付宝（mobilegw.alipay.com、mcgw.alipay.com、render.alipay.com，AliSec* 9 类安全 SDK）、微信（open.weixin.qq.com、weixin.qq.com，appid wx8b5220847f7bb64f）、QQ 互联（openmobile.qq.com、ti.qq.com、qzs.qq.com，appid 1105393464，`/workspace/src/QQApi/*` 与 `/workspace/src/TencentOpenApi_IOS/*` 全套源码路径泄露）、微博（wb762431003）、友盟（见 §2.18）、听云 NBS、环信 Easemob（EM* 类，imDomain=im.chaoxing.com+api.im.chaoxing.com/api1）、声网 Agora（AgoraRtc/Rtm 委托 202 处字符串）、中国移动 cmpassport、短信 wosms.cn（msv6.wosms.cn）。

---

## 3. 类群 → 功能映射表

统计基线：class-names 去重 6508 类。前缀匹配（`^前缀[A-Z_]`）。"对应端点组"引用 §2 编号。

| 前缀/类群 | 数量 | 代表类 | 推断功能 | 端点组 |
|---|---|---|---|---|
| **CX*** | 450 | CXAVPlayerManager、CXWebSocketPlayerManager、CXMoviePlayerViewController、CXCoursePlayerViewController、CXAudioNewPlayerManager、CXMediaAPI、CXMediaService、CXAIService、CXHttpRequest、CXAsyncRequest、CXKetangBaseManager_Agora、CXLiveApi、CXKetangApi | 新一代统一前缀（播放器/媒体/网络/同步课堂/直播/AI） | §2.4/2.9/2.10/2.16 |
| **XueBan***（学伴） | 245 | XueBanApi、XueBanNetTaskManager、XueBanServiceConfig、XueBanAgentViewController、XueBanAiChat*、XueBanCoze*（13）、XueBanLearn*（10）、XueBanQuestion*、XueBanWrite*、XueBanAnalyse*、XueBanSkill* | **AI 学习助手**（对话/出题/写作/技能，接 Coze 与 stat2-ans study-ai） | §2.16 |
| **XB***（XueBan 子模块） | XBPractice*(24)、XBCozeApi、XBEduClawApi、XBLearnApi、XBPptApi | XBPracticeEvaluateResult、XBPracticeAnswerRecord | AI 练习/评测、Coze、PPT | §2.16 |
| **BMK*** | 573 | BMKGeoCodeSearch、BMKLocationManager、BMKSyncTileLayer | 百度地图 SDK（静态库，非业务） | — |
| **Course*** | 80 | CourseApi、CourseChapterCell、CourseActionRecords、CourseAuthority、CoursePlayerViewController | 课程/章节/权限 | §2.2 |
| **Note*** | 83 | NoteApi、NoteAttachmentCell、NoteAttachUploadView、CommonNoteApi、NoteReplyApi | 笔记（附件/回复/上传） | noteyd 域 |
| **My*** | 81 | MyClassChapterStudyViewController、MyCloudStorageListVC、MyCloudRouter、MyToDo*（19，含 MyToDoApi） | 我的/云盘/待办 | §2.20 |
| **Group*** | 77 | GroupAdminAuthSetModel、GroupChatDetailViewController、GroupChatFileApi、GroupAnnouncementInfo、GroupC*(26) | 小组/群聊/群文件 | §2.7/2.8 |
| **Cloud*** | 68 | CloudDocumentViewController、CloudSetAuth、CloudShareFolderViewController、CloudS*(20) | 云盘（文档/权限/共享文件夹） | §2.20 |
| **Topic*** | 60 | TopicCacheSqlite、TopicCheckDetailViewController、TopicCreateLabelViewController、TopicAILabelView | 话题/讨论（本地 SQLite 缓存） | lcyd、widget/discuss |
| **Home*** | 58 | HomePageApi、HomeAppCenterViewController、HomeAppMarketViewController、HomeBannerCell | 首页/应用市场 | §2.15 |
| **Chat*** | 58 | ChatAttachmentViewController、ChatCalendarCell、ChatAppPushTipView | 聊天会话 UI（环信内核） | §2.7/2.8 |
| **Notice*** | 54 | NoticeAddFileCell、NoticeDetailTableViewCellNew、NoticeDatePickerView | 通知（发通知/提醒） | §2.17 |
| **Online*** | 50 | OnlineCountDownView、OnlineGroupSortView、OnlineLessionDetailMemberCell、OnlineHelpMessageView | 在线课堂（互动/成员/倒计时） | §2.9/2.10 |
| **User*** | 47 | UserApi、UserBookShelfViewController、UserCertificateInfo、UserCompanyInfoCell | 用户资料/书架/证书 | §2.1/2.7 |
| **Rec*** | 44 | RecChannelModel、RecColumnBookView、RecCategoryViewController | 资讯/书籍推荐（移动图书馆血统） | rec2、mc.m.5read |
| **Class*** | 34 | ClassManagerAddScore、ClassManagerClassSetViewController、ClassGroupSelectSearchViewController | 班级管理（教师） | §2.2 |
| **Clock**（ClockIn*） | 33 | ClockInApi、WebClockInApi、AutoClockApi、ClockInRemindApi、ClockInBlueToothManageModel | 行政打卡（蓝牙/WiFi/定位/人脸） | §2.19 |
| **Select*** | 32 | SelectClazzViewController、SelectCourseChapterViewController、SelectGroupChatViewController | 各类选择器/选班 | — |
| **Create*** | 30 | CreateCourseDataClazzCell、CreateCourseUnitViewController、CreateCloudFolderViewController | 创建（课程资料/单元/云目录） | §2.2 |
| **Dynamic*** | 29 | DynamicEditorViewController、DynamicGroupsContentView | 动态（班级圈） | — |
| **Video*** | 27 | VideoDanmakuApi、VideoDownloadController、VideoSrtApi、VideoExpressionHelper | 视频下载/弹幕/字幕 | §2.2/2.4 |
| **Transmit*** | 25 | TransmitAPI、TransmitCenterViewController | 转发中心 | — |
| **Photo*** | 25 | PhotoAlbumModel、PhotoAssetManager | 相册选择 | — |
| **Image*** | 22 | — | 图片处理 | — |
| **Reply*** | 21 | — | 评论回复 | lcyd |
| **Live*** | 20 | LiveActivityManager、LiveChatRoomModel、CCLiveApi、TPLiveApi、CXLiveChatRoomApi | 直播（含美颜 LiveBeautifulFaceView） | §2.9 |
| **Curriculum*** | 20 | CurriculumApi、CurriculumDetailClassRoomLiveModel | 课程表 | §2.11 |
| **Student*** | 19 | StudentChapterViewController、StudentClazzProgressView | 学生端章节/进度 | §2.2 |
| **Attend**+**Attendance** | 19+6 | AttendScheduleModel、AttendFlexiblePuchModel、AttendanceStatisticsViewController | 行政考勤统计（与 ClockIn 分工：Attend=统计，ClockIn=打卡动作） | §2.19 |
| **MyToDo*** | 19 | MyToDoApi、MyToDoMainListViewController | 待办 | todo.chaoxing.com |
| **Barrage*** | 19 | BarrageRenderer、BarrageSprite、BarrageViewPool、BarrageClock | 自研弹幕引擎（canvas/sprite） | videodanmaku |
| **Upload*** | 17 | UploadHelper、UploadHistoryCell、UploadLogProgressView | 上传（含日志上传） | §2.20 |
| **Epub*** | 17 | EpubBookmarkManager、EpubSyncApi、EpubFontConfigController | EPUB 阅读器 | mc.m.5read |
| **Campus*** | 17 | CampusSupplyHomeVC、CampusSupplyMyAppVC | 校园服务（应用集市） | §2.15 |
| **EM*** | 17 | EMChatTextBubbleView、EMChatRobotBubbleView、EMAudioPlayerUtil | 环信 IM SDK | §2.8 |
| **Tencent*** | 16 | — | QQ 互联 SDK | — |
| **Knowledge*** | 6 | KnowledgePntDtlVC、KnowledgeProgressView | 知识点详情/进度 | §2.4 |
| Api 后缀类（跨前缀） | ~64 | LoginApi、BookApi、BookBaseApi、BoutiqueCourseApi、OrderSeatApi、OneKeyApi、IMApi、InviteCodeApi、SubscribeApi、SSReaderApi、SessionApi、OpenApi、DynamicApi、EpubSyncApi、HomePageApi、NewPetalApi、WatermarkApi、VRInfoApi、FireflyApi、CXActionApi、CXPersonExtraApi、NoteService | **原生 API 层全景**（每个业务域一个 Api 类） | 各组 |
| 播放器（跨前缀） | — | ZFPlayer*(8，第三方播放器壳)、KSYLiveProtocolView（金山云直播）、ConcisionPlayerViewController、AudioPlayerViewController、PlayRecordsTool（PlayRecords.sql）、AttachVideoProgressView、GroupVideoProgressView、VideoProgressView、VideoProgressService | **视频播放与进度上报栈**：AVPlayer（CXAVPlayerManager）+ ZFPlayer UI + KSY 直播 + 自研进度服务 | §2.4 |
| FlyUA*/FlyVerifyC* | ~104 | FlyUANetworking、FlyVerifyCApiService | 数美/自研"Fly"验证与 UA 采集 SDK（待 IDA 确认厂商） | — |
| SSMP* | 31 | SSMPBDaURecordSessiono（名字尾缀错位是混淆产物） | 听云 NBS APM | — |
| SDWebImage/MJRefresh/SVProgressHUD/Reachability/SQLCipher/FMDB/AFNetworking/AlipaySDK/AliSec* | 19/18/1/1/0(仅库)/0(仅库)/0(仅库)/1/9 | — | 常规开源/商用库 | — |

---

## 4. 关键 selector 清单（__objc_methname，偏移为文件偏移）

### 4.1 视频进度（学习通核心反作弊面）
| selector | 偏移 |
|---|---|
| `commitVideoProgressWithClazzID:andPlayingTime:andDuration:andOriginalDuration:andClipTime:andObjectID:andOtherInfo:andJobID:andUserID:andIsDrag:andType:andRt:andBaseUrl:complete:` | 3c8cb35 |
| `calculateVideoProgressWithTimer:` | 3c7a466 |
| `submitFinalVideoProgressWithInfo:` | 3dcd877 |
| `toSubmitVideoProgress:` | 3dd8103 |
| `submitFanyaVideoProgress` | 3ea6b2f |
| `saveAudioPlayProgress:progress:` | 3bc226c |
| `multimediaContainPoint:` | 3d1591a |
| `getMovieknowledgeInfo:complete:` | 3b6ec53 |
| `playVideoByURL:` | 3b799f8 |
| `downloadVideo:progressDelegate:` | 3b6b8ba |
| `lockedVideoPlayer:lockedScreen:` | 3b7753e |
| `enableVideoMonitorWithUserInfo:` | 3bb243d |
| 通知：`VideoProgressSubmitFailed/NeedVerify/AgainResult/Termination/IllegalOperate` | 3ec721d–3ec729f |

### 4.2 章节/知识点
| selector | 偏移 |
|---|---|
| `chapterStatus:courseID:userID:personId:chapters:success:error:` | 3c8197d |
| `chapterStatusProfileWithClazzID:personId:complete:` | 3c819bc |
| `chapterProfileWithID:course:complete:` | 3c81911 |
| `chapterSortWithParams:succeed:failure:` | 3c81948 |
| `ChapterForwardProcess:` | 3bb7c5e |
| `bookMarkByChapterId:` | 3c76e48 |
| `indexOfChapter:` / `notesOfChapter:` | 3bb7b5 / 3bbd541 |
| `chapterLocked:` / `chapterDataType` / `chapterDisplayMode` | 3c818bd / 3c817ec / 3c81810 |

### 4.3 签到/打卡
| selector | 偏移 |
|---|---|
| `clockInWithNewRecord:fid:ShangBanFlag:autInterface:bluetoothName:bluetoothMac:punchValidType:Success:` | 3c887be |
| `clockInWithNewRecord:fid:ShangBanFlag:isAutoDaka:autInterface:bluetoothName:bluetoothMac:punchValidType:Success:` | 3c88824 |
| `getStudentSignData:signTime:complete:` | 3cdb759 |
| `getFastPunchStatus:result:` | 3cce7c5 |
| `goFastPunchSet:parentCtl:` | 3ce0858 |
| `getPreAuthSign:clientCode:timeStamp:encryptedStr:params:formatType:defaultVer:md5:` | 3cd71e4 |
| `getAttendGroupsWithUserId:deptid:Finish:` / `getAttendWorkingHoursWithUserId:deptid:groupId:date:cpage:pagesize:Finish:` | 3cc8029 / 3cc8052 |
| `fiterDataWithArray:schedumle:punchNameList:` | 3cc1a9b |

### 4.4 作业/考试
| selector | 偏移 |
|---|---|
| `studentCourseGetUnFinsihWorkCountWithCourseID:ClassId:complete:` | 3b8ba6c |
| `addWorkAnswerWithDatas:` | 3c67731 |
| `checkExamNoticesWithTimeStamp:afterSecond:` | 3c8301a |
| `sendHWAndExamNotices:timeStamp:afterSecond:` | 3d5aedf |
| `postExamImageToCXCloud:completeHandle:`（`uploadConfig:uploadParams:` 变体） | 3d2cac4 / 3d2caeb |
| `setExamEnc:` / `setExamine:` | 3d7ae3f / 3d7ae4b |
| `setPhoneExam:` | 3d9a881 |

### 4.5 IM/群聊
| selector | 偏移 |
|---|---|
| `imSendMessage:` | 3cea265 |
| `prepareSendMessage:` | 3d2e4ec |
| `didSendText:` / `didSendText:withExt:` | 3caea6b / 3caea78 |
| `directSendImage:` | 3cb1f06 |
| `SendMessage:` / `SendMessage:Error:` / `SendMessage:ComBlock:`（环信侧） | 3b992b4 / 3b992d1 / 3b53105 |
| `refreshResendMessage:completion:` | 3d38bc2 |
| `getChatFrequencySendTimestamp`（发言频率限制） | 3cc9da1 |
| `checkTaskAfterSendText:uuid:` | 3c843c1 |
| `DidChangeGroup:forOperate:forUsers:forAdminUid:` | 3b4c590 |
| `onekeyGroupThreadWithPuidArray:` | 3b77898 |
| `rtmKit:media:uploadingProgress:`（Agora RTM 文件） | 3b7bdfa |

### 4.6 直播
| selector | 偏移 |
|---|---|
| `checkPasswd:liveId:succeed:fail:` | 3c83d24 |
| `createLiveIncodeWithParamDic:succeed:fail:` / `createLiveIncodeWithUsedID:succeed:fail:` | 3c96d3d / 3c96d68 |
| `checkForUnfinishedClassroomLiveWithComplete:` | 3c832de |
| `requestUnfinshLiveSucceed:fail:` | 3bc144f |
| `closeLiveWithLiveId:completion:` | 3b673b2 |
| `openCourseLiveDownLoadWithInfo:` | 3b7798e |
| `reloadLiveInfo:` / `liveStatusName:` | 3b7a4f5 / 3b74a6c |
| `examLiveControlWithInfo:` / `parseCmdExamLiveStreamer:` / `parseCmdExamScreenCapture:` | 3cbc0f1 / 3d2502b / 3d25045 |

### 4.7 上传/下载/云盘
| selector | 偏移 |
|---|---|
| `syncUploadWithURLString:timeoutInterval:parameters:uploadParam:` | 3b8bf75 |
| `uploadTaskWithRequest:fromData:` | 3b8e716 |
| `addDownloadPPTTask:statusBlock:` | 3ba998b |
| `addUploadTasks:` / `doDownloadWith:` | 3b63ae2 / 3b6b55f |
| `uploadAudioInteractively:successBlock:failureBlock:cancelBlock:` | 3b8e5dd |
| `uploadNoteWithParam:completion:` | 3b8e6d3 |
| `saveDownloadTask:cloudDiskType:` | 3b7c0d0 |
| `PostSoocDataFile:fileName:progress:complete:` | 3b986de |
| `DownloadMessageAttachment:MessageBody:state:error:` / `DownloadFullImgForMessage:` | 3b93383 / 3b4c744 |

### 4.8 加密/签名（enc/cxsign 体系）
| selector | 偏移 |
|---|---|
| `makeEncCode` / `makeEncCodeWithTimeString:` | 3d0e6a7 / 3d0e6b3 |
| `addEncParams:forUrl:` / `addEncWithParams:` | 3c62b4f / 3c62b64 |
| `httpEncPostUrl:formValue:postValue:complete:`（isWuHan 变体） | 3ce9518 / 3ce9545 |
| `DESDecrypt:WithKey:` / `DecryptUseDesWithEncStr:withKey:` | 3b4c211 / 3b4c46e |
| `cxsignStringWithParams:securityString:` / `cxsignWithGetFormInfo:postFormInfo:` | 3c9dcd8 / 3c9dd16 |
| `cloudFormSignStringWithParams:config:` / `addCloudSignForPostParams:formParams:config:` | 3c895b2 / 3c62219 |
| `authorizeSignForDomin:scheme:withInfo:complete:` | 3c7221d |
| 字符串证据：key 候选 `d_yHJ!$pdA~5`（3e998c9）、拼接格式 `[%@][%@][%@][%@][%ld][%@][%d][%@]`（3e998a7）、类 `CXDESEncrypt`（3b34bca） | |

### 4.9 投屏/同步课堂/课堂工具
| selector | 偏移 |
|---|---|
| `createScreencastTaskWithCourseID:clazzID:extraParamInfo:dataJsonInfo:pFolderId:complete:`（3 变体） | 3c98574–3c9865c |
| `rtcEngine:didAudioRouteChanged:`（Agora） | 3bc2026 |
| `onCaptureVideoFrame:sourceType:` | 3b779ee |
| `checkCanBeginAttendance` 族见 mobilelearn | — |

---

## 5. 配置摘要（bundle 内 plist）

### 5.1 CustomizedConfig.plist（App 级定制）
| 键 | 值 | 含义 |
|---|---|---|
| ApiVersion | 342 | 客户端 API 版本号（随发布递增，请求公共参数） |
| appVersionTag | 1000 | 版本标签 |
| appIsDistributionVersion | true | 发行版（App Store） |
| orderFacilityInfo | facilityID=0、productID=3（"客户端"）、shareID=1 | 设施/产品标识（超星体系内产品线：27=泛雅课程、3=客户端） |
| payMoneyOption | myMoneyWallet=true、redPacket=true、specialTopics=false | 钱包/红包/专题开关（对应 money 域） |
| thirdPartyApiKey | baiduMapApiKey=g9SbbVFWC7NzLBiIXGzzGR1h2O7NWn8o（另有 Develope/Inhouse 两套）、weixinApiKey=wxe97c1b3121865251 | 第三方 key（百度地图正式/开发/内部三环境；此微信 key 与 Info.plist 的 wx8b5220847f7bb64f 不同——一个是分享 SDK、一个是支付/开放平台） |
| vcLoginPlaceholder | "请用图书馆借阅证帐号密码登录" | 图书馆账号登录占位（移动图书馆血统） |
| scanViewOption / commonOption / userCenterSettingOption | 各 UI 开关 | 扫码 ISBN、主页按钮、设置页显隐 |

### 5.2 CourseConfig.plist（泛雅课程模块）
| 键 | 值 | 含义 |
|---|---|---|
| DefaultSchoolInfo.SchoolID | 145（超星慕课） | 默认学校（未选校时的 fid） |
| ProductInfo | ProductID=27、ProductClientType=iphone、ProductVersion=2.4.1 | 泛雅模块产品标识（内嵌版本独立于 App 7.0.1） |
| DomainInfo.DomainSystemA | CourseDomain=MoocDomain=mooc1-api.chaoxing.com；Mooc2Domain=mooc2-ans.chaoxing.com；Passport2Domain=passport2-api.chaoxing.com；Stat2Domain=stat2-ans.chaoxing.com；TeacherCourseDomain=mobilelearn.chaoxing.com；FanyaAppDomain=fanyappfy.chaoxing.com；StatisticalWebDomain=mooc1-api.chaoxing.com；StudyStatisticalDomain=fystat-ans.chaoxing.com | **课程模块域名字典**（老体系，与 CXNoteDomainConfig 并存） |
| CustomTypes | CommonType=true | 通用版（Area/SchoolCustomization 关） |
| WeiXinInfo | wxd664ee420eb5ca6c（超星泛雅微信） | 泛雅微信开放平台 |

### 5.3 CXDomainConfig.plist（CX 前缀新体系域名，17 键）
appswh/commendyd/contactsyd/cooperateyd/groupyd(2)/im/k/noteyd/notice/rizhi/sharewh/specie/statisticyd/structureyd/useryd .chaoxing.com；`CXDomainMirror=false`（不启用镜像切换）。

### 5.4 CXNoteDomainConfig.plist（**主域名字典，path-only 端点的 host 来源**，130+ 键）
要点（键 → 域名）：
- 学习：mooc1ApiDomain(Https)=mooc1.xuexitong.com、mooc2AnsDomain=mooc2-ans.xuexitong.com、learnDomain=learn.chaoxing.com、mobilelearnDomain=mobilelearn.chaoxing.com、mobileLearnFyDomain=mobilelearn.fy.chaoxing.com、manageLearnDomain=manage.learn.chaoxing.com
- 媒体：csDomain=cs.ananas.chaoxing.com、d0Domain=d0.ananas.chaoxing.com、d0NewDomain=d0.cldisk.com、appsDomainHttps=apps.ananas.chaoxing.com、convertHttps=convertservice.chaoxing.com、imageproxyDomainHttps
- 登录：passport2ApiDomainHttps、passport2Domain(Https)=passport2.xuexitong.com、sso、reg
- IM：imDomain=im.chaoxing.com、apiImDomain=api.im.chaoxing.com、imApi1Domain=api1.im.chaoxing.com（wap.imapi 硬编码）
- AI：aiDomainHttps=ai.chaoxing.com、aireadHttps、aivideoHttps、RobotHttps=robot.chaoxing.com、RobotLcHttps、cvDomain=cv-p.chaoxing.com、csAPIDomain、bigdataDomain、intellectualDomain、mbtiDomain、jcucDomain、ktDomain=k.xuexitong.com（课堂）、ktLogDomain、liveDomainHttps、rkDomain=meeting.chaoxing.com
- 课表：kbDomainHttps=kb.xuexitong.com；云盘：panDomain(Https)=pan-yz.chaoxing.com、ypDomainHttps=ypdownload.chaoxing.com；资源：resourceDomain、structureDomain、transyd、exportDomain、previewDomain
- 通知/消息：NoticeDomain=notice.xuexitong.com、messageDomain(Https)、todo/taskHttps、smsDomain=sms.chaoxing.com、shortUrlDomain=16q.cn
- 阅读域：photoDomain=photo.xuexitong.com、avatarDomain、guanliDomain=v1.chaoxing.com、edasDomain、homeDomain=home.yd.chaoxing.com、homeWhDomainHttps、iMoocDomain、mDomain、pcDomain、astatsFyDomain、fyStatDomainHttps、fyLbDomainHttps、fystat1_1FyDomain、jwDomain/jwFyDomain（教务）、mobileFyDomain、mobileWxDomain、moaDomain
- 第三方：authZhizhenDomain、ssZhizhenDomain、liveSuperlibDomainHttps=live.superlib.com、sharewh2.xuexi365.com（学习强国系域 xuexi365.com）
- 同键常含 Http/Https 双版本（http 域仍大量存在，ATS 全放行见下）

### 5.5 Info.plist 要点
- ATS：`NSAllowsArbitraryLoads=true`（+ qq.com/umsns.com/whalecloud.com 例外）——大量 http 域可用。
- URL schemes：`cxStudy`、`cxauthz`（授权）、`chaoxingshare(back)`、`cxfileshare`、`cxappStorealipay`、`widgetLiveActivityAppStore`、`GoetheBook`（歌德电子书借阅，图书馆系）、`QQ/tencent1105393464`、`wb762431003`、`wx8b5220847f7bb64f`、`tingyun.35018`、`shareUrlAppStore`；深链样例 `cxstudy://cxstudy/login`（3e54dd4）。
- Document Types 接收 doc/ppt/pdf/xls/txt（文件打开进云盘/笔记）。

---

## 6. 优先反编译目标清单（给主库 IDA agent，按价值排序）

先查 `CXDESEncrypt`（3b34bca 类名）、`makeEncCodeWithTimeString:`（3d0e6b3）、`d_yHJ!$pdA~5`（vmaddr 0x103e998c9）三个交叉点即可还原 enc 算法。

| # | 目标 | 理由 |
|---|---|---|
| 1 | `VideoProgressService`（类名 3b35fda）+ sel `commitVideoProgressWithClazzID:…`（3c8cb35） | 视频进度上报全参数构造、enc 计算位置、BaseUrl 来源（job 响应） |
| 2 | `CXDESEncrypt` / `DESDecrypt:WithKey:`（3b4c211）/ key 串 0x103e998c9 | enc/DES 算法（全业务通用） |
| 3 | `makeEncCodeWithTimeString:` 所在类（selref 0x103d0e6b3 反查） | officeApp 打卡 enc（sign=officeApp 体系） |
| 4 | `CXAVPlayerManager` / `CXWebSocketPlayerManager` / `CXAudioNewPlayerManager` | 播放内核（AVPlayer 封装、WebSocket 流播放） |
| 5 | `/ananas/job` 引用点（cfstr 0x103e9ad3b xref） | jtoken 获取链、job 结构 |
| 6 | `CXMoviePlayerViewController` / `CXCoursePlayerViewController` / `ConcisionPlayerViewController` | 播放页交互（倍速、拖拽 isdrag 上报） |
| 7 | `AttachVideoProgressView`（3b2969c）/ `GroupVideoProgressView`（3b32286） | 挂件进度 UI 与上报触发时机 |
| 8 | `CXMediaAPI` / `CXMediaService` / `VideoDanmakuApi` / `VideoSrtApi` | 媒体接口层（弹幕/字幕） |
| 9 | `CourseApi` + `chapterStatusProfileWithClazzID:personId:complete:`（3c819bc） | 章节状态/完成度 |
| 10 | `/job/submitstudy` 引用点（0x103e99857 xref） | node 完成上报 |
| 11 | `/log/setlog` 引用点（0x103e99972 xref） | 阅读类 encode 参数算法 |
| 12 | `LoginApi` + `https://passport2-api.chaoxing.com/v6/login` 引用（0x103ebff95 xref） | 登录流（密码加密/验证码/cookie） |
| 13 | `cxsignStringWithParams:securityString:`（3c9dcd8）所在类 | H5 表单签名 |
| 14 | `ClockInApi` / `WebClockInApi` / `AutoClockApi` + `clockInWithNewRecord:…`（3c887be） | 打卡三因子验证与 enc |
| 15 | `getStudentSignData:signTime:complete:`（3cdb759）所在类 + `/usersign/addsign`（0x103e99b05） | 课堂签到（stusign ctype） |
| 16 | `studentCourseGetUnFinsihWorkCountWithCourseID:ClassId:complete:`（3b8ba6c）所在类 | 作业列表原生接口 |
| 17 | `addWorkAnswerWithDatas:`（3c67731）所在类 | 作业作答提交 |
| 18 | `setExamEnc:`（3d7ae3f）所在类 + `/work/stu-work?userId=%@&enc=%@`（0x103e33164） | 考试 enc 与 H5 免登 |
| 19 | `CurriculumApi` | 课表接口 |
| 20 | `OrderSeatApi` | 座位预约 |
| 21 | `IMApi` + wap.imapi `/api/token/client/%s`（0x103faf4fe） | IM token 与群消息 |
| 22 | `CXLiveApi` / `CXLiveChatRoomApi` / `CCLiveApi` + zhibo `put/watchMoment`（0x103ea2736） | 直播观看时长上报 |
| 23 | `CXKetangBaseManager_Agora`（3b27632）+ `/CXKetang/agoraRTC.log` 引用 | 同步课堂声网集成 |
| 24 | `createScreencastTaskWithCourseID:…`（3c98574）所在类 | 投屏任务 |
| 25 | `XueBanApi` / `XueBanNetTaskManager` / `XueBanServiceConfig` | AI 学伴网络层（SSE 处理） |
| 26 | `XBCozeApi` + `robot.chaoxing.com/coze`（0x103e8af0c） | Coze 机器人接入 |
| 27 | `FireflyApi` + `/firefly/v1/chat/completions`（0x103ed70c2） | AI 网关（OpenAI 兼容面） |
| 28 | `OneKeyApi` | 一键登录（cmpassport） |
| 29 | `UploadHelper` + `/upload/v2/uploadfile`（0x103ee8b15） | 云盘上传（分片/秒传） |
| 30 | `PlayRecordsTool` + `PlayRecords.sql`（bundle 内建库） | 本地播放记录 schema |
| 31 | `HomePageApi` + `getHomeConfigByUid.jspx` 引用（0x103e62f2f） | 首页配置解析 |
| 32 | `TopicCacheSqlite` | 讨论本地缓存 |
| 33 | `EpubSyncApi` / `EpubBookmarkSyncManager` | 阅读进度云同步 |
| 34 | `SSReaderApi`（超星阅读器内核接口） | 图书阅读 |
| 35 | `WatermarkApi` | 水印 |
| 36 | `cxsignWithGetFormInfo:postFormInfo:`（3c9dd16）所在类（疑 JS 桥） | WebView 表单签名桥 |
| 37 | `httpEncPostUrl:formValue:postValue:isWuHan:complete:`（3ce9545） | 武大等定制分支 |
| 38 | `CXHttpRequest` / `CXAsyncRequest` | 公共请求层（UA/公共参数/重试） |
| 39 | `getChatFrequencySendTimestamp`（3cc9da1）所在类 | 发言频控 |
| 40 | `TSCENTERDeviceDataReportRequest` | 设备数据上报（风控前置） |

---

## 7. 未完成 / 待验证清单

1. **视频进度上报的完整 URL**：二进制只存 query 模板（3e998d6），path+host 由 `/ananas/job` 响应的 job 数据在运行时下发（`commitVideoProgress…andBaseUrl:` 入参佐证）；开源资料常见 `/multimedia/log` 路径**未在本二进制出现**，需 IDA 追 `commitVideoProgressWithClazzID:` 实现确认拼接。
2. **enc 的确切算法与 key 归属**：`d_yHJ!$pdA~5`（3e998c9）与格式串 `[%@][%@][%@][%@][%ld][%@][%d][%@]`（3e998a7）紧邻视频进度模板，是 DES key 的最强候选，但未反汇编证实；`makeEncCode*`（officeApp 族）与之是否同 key 未知。
3. §2.5 选人/投票/答题三条的准确原文为 `/selection/preAddSelect`、`/noticeselection/produceview`、`/answer/productAnswerView`（初次提取时 shell 引号事故导致 's' 吞字，已按 paths.txt 重抽修正）；`/noticeselection/` 是否应为两词拼接（notice selection）需 IDA/直接读 cfstr 复核。
4. 方法名→类归属：本报告 selector 均来自 `__objc_methname`，静态 strings 无法内联对应实现类；§6 已给 selref vmaddr 供 IDA 反查。
5. `notice.chaoxing.com` 的具体 path 未在 strings 出现（仅 plist 域名键），通知模块可能全走 message 域或运行时下发；待 IDA。
6. `FlyUA/FlyVerifyC*`（104 类）SDK 厂商未定（数美/顶象/自研均有可能）；`SSMP*` 31 类按 NBSOOM 路径+tingyun scheme 判定为听云。
7. `yumao.puata.info/cc_info`（3f86772）用途不明。
8. mooc1 域 plist 值为 mooc1.xuexitong.com 而硬编码为 mooc1-api.chaoxing.com：两域是否同后端（学习通品牌域切换）待抓包验证（**本任务未发请求**）。
9. 统计口径：urls-full.txt 1097 条唯一 URL 中 43 条 `http://%@`、11 条 `/%@` 为模板；path-only 端点 1029 条（paths.txt），其中 /Users、/Volumes、/dev 等构建路径 150+ 条已人工剔除，未逐一标注。
