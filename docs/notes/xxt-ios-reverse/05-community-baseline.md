# 05 · 学习通社区/Android/H5 逆向基线 — iOS 7.0.1 必查对照清单

> 用途：本项目正在对学习通 iOS 7.0.1（`com.ssreader.ChaoXingStudy`）做完整逆向。本文 A 部分汇总开源社区已有成果（Python 客户端、Android APK 反编译、H5/Web 页面协议、博客逆向文章）整理出的学习通 API 全景，作为 iOS 二进制分析的**对照基线**；B 部分是 iOS 7.0.1 逆向时要逐项核对的差异清单。
>
> 证据边界：A 部分全部来自公开仓库源码/文档（每条附出处 URL 与文件路径），其中仅 `DanMo661/xuexitong-cli` 声明 2026-09～2026-10 真实账号实测；`qintaiyang/PassChaoxing` 的 API 文档由反编译源码生成但配套客户端源码未提交（仅 `.pyc`），逐条可用性**未经独立验证**；其余为各时期社区实现，接口可能随服务端演进失效。社区说法互相矛盾处已注明分歧；拿不准的标「待验证」。
>
> 与创高（chingao）逆向的不同点：学习通社区资料**远比创高丰富**（Android 全量反编译 + 多语言客户端 + 十年积累），本基线以「多源交叉验证」为主，单一来源的断言一律降级为待验证。

---

## A. 社区/Android/H5 基线总表

### A.0 证据来源

| 来源 | 状态 | 说明 |
|---|---|---|
| [github.com/DanMo661/xuexitong-cli](https://github.com/DanMo661/xuexitong-cli)（曾用名 `Xuexitong-mcp`→`chaoxing-mcp`，GitHub 旧地址自动重定向） | 活跃（2026-10-27 仍有 push），**全部接口真实账号实测（2026-09～2026-10）** | 只读 Web/H5 协议客户端（Python）：登录/课表/作业/考试/章节/通知/资料/云盘。`xuexitong_mcp/client.py` 是目前最新、可信度最高的端点+参数来源；README「技术原理（逆向备忘）」小节有完整协议笔记 |
| [github.com/qintaiyang/PassChaoxing](https://github.com/qintaiyang/PassChaoxing)（2026-04） | 自称「超星学习通手机端完整逆向，570+ API 与 20+ 加密算法」 | 仓库含**完整 jadx 反编译源码**（`chaoxing_src/sources/` 300+ 包，1 万+ Java 文件）+ 可读化关键文件（`chaoxing_src/readable/`：域名常量、加密类、API 路由）+ 生成的 `chaoxing_api/API_DOCUMENTATION.md`（570+ 端点目录）与 `chaoxing_api/ENCRYPTION.md`（算法+密钥）。反编译源码可信度高；API 文档条目未逐一验证 |
| [github.com/MetaQiu/xxtSignApi](https://github.com/MetaQiu/xxtSignApi)（2023-04，52 star） | 单 README，无源码 | 签到接口梳理（fanyalogin、activelist、preSign、stuSignajax 全家、二维码/手势/位置/拍照各参数），**含一条 iOS 原生 UA 实样**。无代码佐证，端点与多源吻合的可信 |
| [github.com/chettoy/FxxkStar](https://github.com/chettoy/FxxkStar)（2022-11，66 star，Python） | 停更 | 走网页端（mooc1/mooc2-ans SSR 页面）+ 安卓 SDK 协议的完整客户端：登录、课程/章节/卡片（mArg JSON）、视频/文档/直播任务点、进度上报、签到、课后题。`fxxkstar.py`（3280 行）是章节卡片→attachment→job 全链路的最好参考；含字体反爬解密（cxsecret 字体） |
| [github.com/Samueli924/chaoxing](https://github.com/Samueli924/chaoxing) | 活跃 | 刷课自动化套件（登录/章节/任务点/视频进度/作业答题/验证码 ddddocr 自动过）。`api/base.py` 给出 2025 年仍工作的 multimedia/log 上报与验证码自动处理 |
| [github.com/19819068211/xxtkitty](https://github.com/19819068211/xxtkitty) | 较新 | **App 原生 UA 客户端**（Dalvik UA + mooc1-api 端点）：课程/章节（gas/clazz、myjobsnodesmap）/视频/作业/考试（含考试提交反作弊签名 pos/rd/value/_edt 逆向）、人脸识别 |
| [github.com/CofbroTeam/Doraemon](https://github.com/CofbroTeam/Doraemon) | 较新（Android App 项目） | App 原生签到客户端（Kotlin），`data/URL.kt` 集中列端点；`utils/NetworkUtils.kt` 有 iOS UA 实样 |
| [github.com/liuyunfz/chaoxing_tool](https://github.com/liuyunfz/chaoxing_tool) | 旧（2021 前后） | 视频/音频直链下载（ananas status → httphd/http 直链） |
| [github.com/clansty/superstar-checkin](https://github.com/clansty/superstar-checkin)、[yuban10703/autopass-chaoxing-video](https://github.com/yuban10703/autopass-chaoxing-video)、[ZeroHzzzz/chaoxing-sign](https://github.com/ZeroHzzzz/chaoxing-sign) 等 | 各期 | Android UA 实样、`/v11/loginregister` 明文登录、最小 cookie 集（`_uid; _d; vc3`）等散点证据 |
| PastKing 博客《逆向「学习通」提取 OCR 服务》 | 2024-05 | **CX-Signature 请求头完整逆向**（ai.chaoxing.com OCR），smali→算法→Python 复刻：https://github.com/PastKing/myBlog/blob/master/source/pastking/303.md |
| [github.com/K4F7/chaoxing-mcp](https://github.com/K4F7/chaoxing-mcp) | 较新 | TS 实现的 cookie 身份集合与可信域名清单（`packages/chaoxing-domain/src/cookie.ts`） |

### A.1 登录

#### A.1.1 Web/H5 登录：`passport2.chaoxing.com/fanyalogin`（POST，表单）

2026-09 实测（xuexitong-cli `client.py:470-495`）：

| 参数 | 值 |
|---|---|
| `fid` | `-1` |
| `uname` | **AES 加密后的账号**（见下） |
| `password` | **AES 加密后的密码** |
| `refer` | `https%3A%2F%2Fi.chaoxing.com`（URL 编码；xxtSignApi 与 FxxkStar 用过其他 refer，均有效） |
| `t` | `true` |
| `forbidotherlogin` | `0` |
| `validate` | 空（验证码触发后为验证码值，见 A.8） |
| `doubleFactorLogin` | `0` |
| `independentId` | `0` |

- **加密（2026-09 实测口径）**：`AES-128-CBC`、PKCS7 填充、Base64 输出，**key = IV = `u2oh6Vu^HWe4_AES`**（16 字节），**uname 与 password 都要加密**。三源一致：xuexitong-cli（`client.py:35-37` `AES_KEY = AES_IV = b"u2oh6Vu^HWe4_AES"`）、Samueli924（`api/config.py:4` + `api/cipher.py` key=iv 同串）、xxtkitty（`cxapi/api.py:69-80`）
- **历史分歧**：FxxkStar（2022-11，`fxxkstar.py:302-318`）只加密 password，用 **DES-ECB、8 字节 key `u2oh6Vu^`、PKCS7(64bit)、hex 输出**，当时可用；xxtSignApi README 写「DES ECB Pkcs7 iv:u2oh6Vu^HWe40fj」（算法名/IV 表述混乱，且 DES 不存在 16 字节 IV——该 IV 串实为 AES 变体家族的同前缀串）。**判定**：服务器历史上接受过 DES 变体，现行为 AES-128-CBC（key=iv 同串）；fanyalogin 加密方案可能多轨并存，iOS 侧以二进制实现为准
- 回包 JSON：`{"status": true/false, "msg2": "…"}`；`msg2` 为 `"密码错误"`/`"用户名或密码错误"` 等明文错误文案（FxxkStar `fxxkstar.py:335-340` 按此判断）。登录成功后 UID 从响应 cookie `_uid` 读（FxxkStar）
- 登录态探测：`GET https://i.chaoxing.com/base`，若最终 URL 或正文含 `passport2.chaoxing.com/login` / `用户登录` 即失效（xuexitong-cli `client.py:522-524`）；`/base` 页 JS 变量含 `uid`、`fid`、姓名（`aria-label="账号：X"`）、学校（`#siteName` title）
- 手机端域名 `passport2-app.chaoxing.com` 已 NXDOMAIN（xuexitong-cli README 实测注记）

#### A.1.2 App 原生登录：`passport2-api.chaoxing.com/v11/loginregister`

GET/POST 均见（Doraemon `URL.kt:4-5`、clansty `requests/login.ts:18-23`）：

```
https://passport2-api.chaoxing.com/v11/loginregister?code=<明文密码>&cx_xxt_passport=json&uname=<账号>&loginType=1&roleSelect=true
```

- **密码以明文放在 `code` 参数**（HTTPS 传输，不加密）；`cx_xxt_passport=json` 指定 JSON 回包
- 短信登录：`passport2-api.chaoxing.com/v11/loginregister?cx_xxt_passport=json`（Doraemon）+ 验证码 `passport2-api.chaoxing.com/api/sendcaptcha`
- **待验证**：App 原生登录是否还有 v11 之外的版本/参数（PassChaoxing API 文档另列 `passport2.chaoxing.com/xxt/loginregisternew`，配套实现未开源）
- `/v5/login` **不是登录 API 而是 WebView 登录页 URL**：`passport2-api.chaoxing.com/v5/login?status=bind&retainStatus=1`（账号绑定）与 `?status=openid4&type=2`（第三方 openid 绑定），来自反编译源码 `chaoxing_src/sources/com/chaoxing/study/account/C24072i.java`（PassChaoxing 仓库）

#### A.1.3 二维码扫码登录（xxtSignApi README + xxtkitty `api.py:100-145` 双源吻合）

1. `GET passport2.chaoxing.com/login`（页面，须用 **Web UA**——xxtkitty 注记：用移动端 UA 会鉴权失败）→ 隐藏域 `uuid`、`enc`
2. `GET passport2.chaoxing.com/createqr?uuid=<uuid>&fid=-1` → 二维码图片
3. 二维码内容 = `passport2.chaoxing.com/toauthlogin?uuid=&enc=&xxtrefer=&clientid=&mobiletip=`（手机 App 扫码打开）
4. 轮询 `POST passport2.chaoxing.com/getauthstatus`，表单 `enc=<enc>&uuid=<uuid>` → 扫码状态；成功后协议头返回 cookie + uid

#### A.1.4 成功后的 cookie 集

| Cookie | 语义 |
|---|---|
| `UID` | 用户 puid（大写形态，mooc 域使用；clansty 从 `UID` 取 uid，Samueli `get_uid` 同） |
| `_uid` | 同一用户 id（passport 域下发形态；FxxkStar 登录回包读 `_uid`；两者数值相同） |
| `fid` | 学校 id（`i.chaoxing.com/base` 页亦以 JS 变量出现；Samueli 默认回退 1024） |
| `_d` | 会话凭证之一（与 `_uid`、`vc3` 构成访问 mooc 课程列表的最小集——ZeroHzzzz/chaoxing-sign `internal/chaoxing/user.go:138` 实证 `_uid; _d; vc3` 三件即可过 courselist 鉴权）。具体生成/语义（疑为设备/登录指纹）**待验证** |
| `vc3` | 主会话票据（Doraemon 注释示例里 `vc`/`vc2`/`vc3` 链式出现，vc3 为长效形态；URL 编码的加密串） |
| `lv`、`uf` | 登录态辅助 cookie（`uf` 出现在 K4F7 身份 cookie 集中；`lv` 疑为「记住我」长效标记）**待验证** |
| `p_auth_token`、`cx_p_token`、`xxtenc` | 较新的鉴权 token 集（K4F7 `chaoxing-domain/src/cookie.ts:8-16` 把 `_uid/UID/vc3/uf/p_auth_token/cx_p_token/xxtenc` 列为「身份 cookie」，换会话必须整体带走） |

- 账号结构化信息：`GET https://sso.chaoxing.com/apis/login/userLogin4Uname.do` → `{result, msg:{puid, name, sex, phone, schoolname, uname(学号)}}`（xxtkitty `api.py:146-170`，同时用于判断会话有效）
- 学号接口 `contactsyd.chaoxing.com/pc/user/getUserInfo` 已停用（xuexitong-cli 实测注记）

### A.2 会话与域名

#### A.2.1 域名总表（反编译 `chaoxing_src/readable/base/BaseUrlConstants.java` + xuexitong-cli 实测）

| 域名 | 用途（多源交叉） |
|---|---|
| `passport2.chaoxing.com` | Web 登录（fanyalogin/二维码）、账号管理 `mooc/accountManage` |
| `passport2-api.chaoxing.com` | App 原生登录 v11、sendcaptcha、人脸 `api/getUserFaceid`、v5 WebView 绑定页 |
| `i.chaoxing.com` | 个人门户 `/base`（登录探测、姓名/学校/uid/fid） |
| `mooc1.chaoxing.com` | 老课程域（mooc-ans 路径）：knowledge/cards、multimedia/log、ananas、mycourse/studentstudy、work |
| `mooc1-api.chaoxing.com` | App 课程域：backclazzdata、gas/clazz、gas/knowledge、job/myjobsnodesmap、exam-ans 考试、knowledge/cards、multimedia/log、ananas/status、验证码（processVerifyPng.ac） |
| `mooc2-ans.chaoxing.com` | 新课程域（SSR 页面）：visit/courselistdata、mycourse/studentcourse、coursedata/stu-datalist |
| `mobilelearn.chaoxing.com` | 活动/签到域（v2/apis、pptSign、newsign、widget） |
| `ananas.chaoxing.com` / `s1.ananas.chaoxing.com` | 媒体对象服务（status/直链）；`s99.ananas.chaoxing.com` 亦在反编译常量表 |
| `kb.chaoxing.com` | 课表 `pc/curriculum/getMyLessons` |
| `notice.chaoxing.com` | 通知中心 `pc/notice/getNoticeList` |
| `pan-yz.chaoxing.com` / `pan-yz.cldisk.com` | 网盘（token/uservalid、upload、opt/listres；cldisk 为云盘 CDN 域，`d0.cldisk.com` 为下载直链域） |
| `exam-ans`（mooc1-api 下） | 考试 `exam/test/examcode/examlist` |
| 其他反编译常量 | `mooc.chaoxing.com`(老 mooc)、`study-api`、`robot.chaoxing.com`(AI 助手/CozeAuth)、`detect.chaoxing.com`、`fystat-ans`、`stat2-ans`(成绩统计)、`uc.chaoxing.com`、`x.chaoxing.com`、`v0/v1.chaoxing.com`、`im.chaoxing.com`(WebSocket IM)、`mooc-import-export-ans`、`noteyd/groupyd/statisticyd/useryd/structureyd`（*-yd 系列） |

- 学校镜像域：FxxkStar 配置并列出 `mooc1.mooc.whu.edu.cn`、`i.mooc.mooc.whu.edu.cn` 等（校内镜像可整组替换，`.chaoxing.com` → `.mooc.<校名>.edu.cn` 形态）
- **cookie 跨域共享**：以上 `.chaoxing.com` 各子域共用同一套域级 cookie（`_uid/_d/vc3` 等在 mooc1/mooc1-api/mobilelearn/learn 间天然有效，无需逐域重登）；`*.cldisk.com` 云盘域需单独 token（`pan-yz.chaoxing.com` 下发）
- **mooc1 vs mooc1-api vs mooc2-ans 的关系**（社区共识）：mooc1/mooc2-ans 为 SSR 页面域（HTML 渲染），mooc1-api 为 JSON API 域（App 与 H5 XHR 共用）；同一功能常两域各有路径（如 knowledge/cards 两域都有，参数一致）；`mooc-ans`、`mooc2` 是 mooc1 域下的路径前缀（`/mooc-ans/knowledge/cards`、`/mooc2/work/list`）。xuexitong-cli 实测：课程列表 dataurl 里不带 `exam-ans` 的旧考试路径会 302 到新路径

#### A.2.2 关键参数语义

| 参数 | 语义 |
|---|---|
| `courseId` | 课程 id（课程本体） |
| `clazzId`/`classId` | 班级（教学班）id——选课关系挂在班级上，**几乎所有学习接口都要 courseId+clazzId 成对** |
| `knowledgeId`/`chapterId` | 章节（知识节点）id；knowledgeId 是正式名，studentstudy 页面参数叫 chapterId |
| `cpi` | **course person id**：该用户在该班的选课身份 id。反编译源码明确 `map.put("cpi", personId)` 直接传、不加密（PassChaoxing `ENCRYPTION.md` §7 引 `C11582i0.java`）。课程列表/课表接口返回，进度上报 URL 里也带 |
| `uid`/`puid`/`userid` | 用户 id（= cookie `UID`/`_uid`） |
| `fid` | 学校 id |
| `ut` | 用户类型：`s`=学生、`t`=教师（章节/作业页参数） |
| `enc` | **签名参数，随场景多套并存**（见 A.4/A.6）：页面级 enc（studentstudy/作业列表）、视频上报 enc（MD5 公式）、课程认证 enc（`2024!@#$qwePOi~`）、二维码签到 enc（二维码内容）、office 打卡 enc（`P$M$rjqrtBq&#bM!`）——**不是一个东西** |
| `openc`/`oldenc`/`workEnc`/`examEnc` | 课程中间页（stucoursemiddle）下发的分场景签名，见 A.6 |
| `dtoken` | 媒体上报令牌（ananas/status 返回，进度上报 URL 路径段） |
| `jobid` | 任务点 id（卡片 attachment 的 jobid；有 jobid 的资源才算任务点） |
| `objectId`/`objectid` | 媒体对象 id（ananas 资源、拍照签到图片等） |
| `otherInfo` | 任务点归属串（卡片 attachment 下发，如含 `…courseId=…&midt=…` 与 `-rt_d/-rt_1` 后缀），进度上报原样回传 |

### A.3 课程链路

#### A.3.1 课程列表（三种，均社区多源）

| 形态 | 端点 | 返回 | 出处 |
|---|---|---|---|
| App JSON | `GET mooc1-api.chaoxing.com/mycourse/backclazzdata?view=json&rss=1` | courseId/classId(班级)/cpi | xxtSignApi README、Doraemon `URL.kt:8`、xxtkitty `api.py:29` |
| Web JSON | `GET mooc2-ans.chaoxing.com/mooc2-ans/visit/courselistdata?courseType=1&courseFid=<fid>&courseTeacherid=0&courseOrderBy=0` | SSR HTML（课名在链接后 `course-name` span title；链接 query 含 courseid/clazzid/cpi） | xuexitong-cli `client.py:543-558`（2026-09 实测）、Samueli |
| （课程列表来源页） | `GET mooc1.chaoxing.com/visit/stucoursemiddle?courseid&clazzid&cpi&ismooc2=1&v=2`（App 版走 `mooc1-2.chaoxing.com/mooc-ans/visit/stucoursemiddle?…&vc=1`，Doraemon） | SSR HTML，含下述隐藏域 | xuexitong-cli、Doraemon |

- **stucoursemiddle 隐藏域**（作业/考试/章节的签名来源，xuexitong-cli README 实测）：`enc`（页面通用）、`openc`、`oldenc`、`workEnc`（作业专用）、`examEnc`（课程考试专用）

#### A.3.2 章节目录（knowledge map）

| 形态 | 端点 | 说明 |
|---|---|---|
| App 知识树 | `GET mooc1-api.chaoxing.com/gas/clazz?id=<班级key>&personid=<cpi>&fields=id,bbsid,…,course.fields(…,knowledge.fields(id,name,indexOrder,parentnodeid,status,layer,label,jobcount,…))&view=json` | 返回 `data[0].course.data[0].knowledge.data` 完整章节树（layer/label/jobcount）。出处：xxtkitty `classes.py:78-95` |
| App 任务点状态 | `POST mooc1-api.chaoxing.com/job/myjobsnodesmap`，表单 `view=json&nodes=<逗号拼接的章节id>&clazzid&time=<ms>&userid&cpi&courseid` | 按章节返回 `{unfinishcount, finishcount, totalcount}`。出处：xxtkitty `chapters.py:138-160`；反编译 CourseEncAuth `m44521m` 同参构造（nodes 拼接一致） |
| App 章节卡片 | `GET mooc1-api.chaoxing.com/gas/knowledge?id=<章节id>&courseid&fields=…&view=json&token=4faa8662c59590c6f43ae9fe5b002b42&_time=<ms>` + **inf_enc 签名**（见 A.8.2） | 返回卡片内容。出处：xxtkitty `chapters.py:169-195` |
| Web 章节树 | `GET mooc2-ans.chaoxing.com/mooc2-ans/mycourse/studentcourse?courseid&clazzid&cpi&enc=<页面enc>&openc&fromMiddle=1&ut=s&t=<ms>` | SSR HTML：总进度「已完成任务点 N/M」、一级章（catalog_num/catalog_name）、小节（chapter_item + catalog_sbar，icon_yiwanc=已完成）。enc 必须用 stucoursemiddle 的页面 enc，错配报「没有此页面访问权限」。出处：xuexitong-cli `client.py:963-1012`（2026-09 实测） |
| Web/App 卡片 | `GET mooc1.chaoxing.com/mooc-ans/knowledge/cards?clazzid&courseid&knowledgeid&num=<卡片序号0..N>&ut=s&cpi&v=<版本串>&mooc2=1`（mooc1-api 域同路径） | 返回页面内嵌 `mArg = {json}`：`attachments[]`（type/objectid/jobid/isPassed/otherInfo/property）、`defaults`（reportUrl、fid、ktoken、cpi…）。卡片数可从 `mycourse/studentstudyAjax`（POST courseId/clazzid/chapterId/cpi/verificationcode/mooc2=1，返回 input#cardcount）或逐 num 试探。出处：FxxkStar `fxxkstar.py:834-935`、Samueli `base.py:612-650`、xxtkitty `base.py:15` |

#### A.3.3 章节学习入口 URL 格式（Web）

- 入口：`mooc1.chaoxing.com/mycourse/studentstudy?chapterId=<knowledgeId>&courseId=<courseid>&clazzid=<clazzid>&enc=<enc>&mooc2=1`
- 中转（从课程页目录点击）：`mooc1.chaoxing.com/mycourse/transfer?moocId=<courseid>&clazzid=<clazzid>&ut=s&refer=<上述入口URL编码>` → 302 → 实际学习页（query 带 cpi）。enc 来自课程页目录 `toOld('courseid','knowledgeid','clazzid')` 所在节点上下文。出处：FxxkStar `fxxkstar.py:735-800`
- 学习页 head 脚本含 `var utEnc = '…'`（作业/直播卡片要回传 `utenc`）

#### A.3.4 课表（2026-09 实测，xuexitong-cli README「课表」节）

- `POST https://kb.chaoxing.com/pc/curriculum/getMyLessons`，form `{"week": N}`（不带参数**只返回当前周**，每条 `weeks` 字段是当前周数而非全学期！）；`currentWeek`/`queryWeek`/`weekNum` 均无效
- 返回 `data.curriculum`（`firstWeekDate` 第 1 周周一 00:00 北京时间毫秒、`maxWeek`、`lessonTimeConfigArray` 学校真实节次表 `"8:00-8:50"` 形式、schoolYear/semester）+ `data.lessonArray`（name/location/teacherName/beginNumber+length/dayOfWeek；**dayOfWeek 1 基，1=周一…7=周日**；北京时区，无时区字段）
- 真实日期 = firstWeekDate + (week-1)*7 + (dayOfWeek-1) 天

### A.4 视频/音频/文档：播放与进度上报

#### A.4.1 播放地址获取（ananas 域）

- `GET {mooc1|mooc1-api}.chaoxing.com/ananas/status/<objectId>?k=<fid>&flag=normal&_dc=<ms>`（Web 端 FxxkStar 用 `k=1606`；xxtkitty App 端用 `k=<fid>`）
- 回包 JSON：`status: success|waiting|failed`、`duration`、`dtoken`、`filename`、`httphd`（高清直链）、`http`（标清直链）、`pdf`（文档直链，document 型）
- 直链域 `s1.ananas.chaoxing.com`（下载需带 ananas 模块页 Referer，部分实现另加 Host 头）。出处：FxxkStar `fxxkstar.py:1495-1510`、xxtkitty `video.py:66-86`、liuyunfz `deal_media.py:71-79`
- 模块页（进度上报必带的 Referer）：视频 `…/ananas/modules/video/index.html?v=2025-0725-1842`（Samueli 2025 版本串）、音频 `…/ananas/modules/audio/index_new.html?v=2025-0725-1842`、PDF `…/ananas/modules/pdf/index.html`、直播 `…/ananas/modules/live/index.html`、作业 `…/ananas/modules/work/index.html`

#### A.4.2 进度上报：`multimedia/log/a/{cpi}/{dtoken}`（视频与音频同端点，dtype 区分）

三源一致（Samueli `base.py:661-760` 2025、xxtkitty `video.py:89-140` App UA、FxxkStar `fxxkstar.py:1535-1553`）：

```
GET https://{mooc1.chaoxing.com/mooc-ans | mooc1-api.chaoxing.com}/multimedia/log/a/<cpi>/<dtoken>
    ?clazzId=&playingTime=<秒>&duration=<秒>&clipTime=0_<duration>&objectId=<objectid>
    &otherInfo=<卡片下发原样>&courseId=&jobid=&userid=<uid>&isdrag=<0|3|4>
    &view=pc&enc=<MD5>&rt=<0.9|1>&dtype=Video|Audio&_t=<ms>
```

- **enc 公式**：`MD5("[clazzId][userid][jobid][objectId][playingTime*1000][d_yHJ!$pdA~5][duration*1000][0_duration]")`——盐 `d_yHJ!$pdA~5`，三源逐字一致
- `isdrag`：3=开播、0=播放中/拖动后常规上报、4=播完（FxxkStar `video_report_action`：开播 isdrag=3 → 每 60s isdrag=0 → 结束 isdrag=4）
- `rt`：来自卡片 attachment property `rt`（默认 0.9）；缺失时从 otherInfo 的 `-rt_1`/`-rt_d` 后缀推导（1 / 0.9）（Samueli）
- **otherInfo 编码坑**：query 里 `&`/`=` 不能被再次百分号编码，否则 403（xxtkitty `video.py:113-117` 注记 `safe="&="`）
- 可选人脸字段：`videoFaceCaptureEnc`、`attDuration`、`attDurationEnc`（卡片下发则带上，Samueli `base.py:700-706`）
- **完成判定**：上报回包 JSON `isPassed: true` 即任务点完成；卡片 attachment 的 `isPassed` 字段是已有完成态（xxtkitty 以 `isPassed in (False, None)` 判需要完成）
- 回包 `error` 字段非空即上报失败；403/正文含「验证码」= 触发反爬（见 A.8.1）
- **Web 端上报基地址来自卡片**：`mArg.defaults.reportUrl`（FxxkStar 直接拼接 `/{dtoken}?…`），社区硬编码值即上面的 multimedia/log/a 形态——iOS 侧应核对 App 是否也读 reportUrl 还是固定拼

#### A.4.3 文档/直播任务点

- 文档完成：`GET mooc1.chaoxing.com/ananas/job/document?jobid=&knowledgeid=&courseid=&clazzid=&jtoken=<卡片下发>`（无 enc；FxxkStar `fxxkstar.py:1470-1477`）
- 直播：`/ananas/live/relation?courseid&knowledgeid&ut=s&jobid&aid`（关联）→ `/ananas/live/liveinfo?liveid&userid&clazzid&knowledgeid&courseid&jobid`（状态；liveStatus 0 未播/1 直播中/4 结束 + ifReview 回放）→ 回放完成 `zhibo.chaoxing.com/live/saveCourseJob?courseId&knowledgeId&classId&userId&jobId&token`（token 从 `live.chaoxing.com/courseLive/newpclive?streamName&vdoid&jobid&userId&knowledgeid&ut&clazzid&courseid` 页 iframe 链接取）。出处：FxxkStar `LiveModule`
- 任务中提到的「multimedia/aoloading」在全部社区代码中**未检索到该路径**（GitHub code search 无结果）——疑为口误/旧接口，现行音频进度同走 `/multimedia/log/a/…&dtype=Audio`。**待 iOS 抓包验证**

### A.5 签到

#### A.5.1 活动发现

- `GET mobilelearn.chaoxing.com/v2/apis/active/student/activelist?fid=&courseId=&classId=&showNotStartedActive=0&_=<ms>`（JSON，Web/H5 通用；`result=1` 才有效，`data.activeList[]` 含 id/activeType/status(1 进行中,2 已结束)/content）。出处：FxxkStar、Samueli、xxtSignApi
- `GET mobilelearn.chaoxing.com/ppt/activeAPI/taskactivelist?courseId=&classId=&uid=&cpi=`——**必须带原生 App UA**（xxtSignApi 明确注记；Doraemon/xxtkitty 同端点）
- 活动类型 `activeType`：2=签到（FxxkStar：`active_type == 2 # check in`）、64=腾讯会议等
- 签到类型在 activeInfo 的 `otherId`：2=二维码、3=手势、4=位置、5=签到码（FxxkStar `print_active_info`）；`ifphoto`=是否拍照

#### A.5.2 预签到与信息查询

- **预签到（所有签到提交前必须一次）**：`GET mobilelearn.chaoxing.com/newsign/preSign?courseId=&classId=&activePrimaryId=<activeId>&general=1&sys=1&ls=1&appType=15&tid=&uid=&ut=s`。出处：xxtSignApi、Samueli `pre_sign`（参数一致）
- 活动详情：`GET mobilelearn.chaoxing.com/v2/apis/active/getPPTActiveInfo?activeId=` → `signcode`（手势/签到码的码）、`otherId`、`ifphoto`、位置签到的 `locationText/latitude/longitude`（教师指定位置）、`nowTime/endTime`
- 签到状态：`GET mobilelearn.chaoxing.com/v2/apis/sign/getAttendInfo?activeId=` → `status`：0 未签、1 成功、2 教师代签、4 请假、5 缺勤、9 迟到、10 早退、11 已过期（FxxkStar `deal_sign_status`）
- 签到类型页：`GET mobilelearn.chaoxing.com/newsign/signDetail?activePrimaryId=<activeId>&type=1`（Doraemon）
- 已读回执：`GET mobilelearn.chaoxing.com/ppt/taskAPI/updateIsLook?activeId=&uid=`（FxxkStar）

#### A.5.3 提交签到（pptSign/stuSignajax 家族 + 新接口并存）

| 类型 | 端点与参数 | 出处 |
|---|---|---|
| 通用（普通/手势/签到码/无图拍照/无提交位置） | `GET mobilelearn.chaoxing.com/pptSign/stuSignajax?activeId=` | xxtSignApi |
| 带参形态（Samueli 版，多字段照发） | `pptSign/stuSignajax?activeId&uid&fid&courseId&classId&clientip=&objectId=aaa&name=&useragent=&latitude=-1&longitude=-1&appType=15`（普通签到也全带上） | Samueli `sign_in_normal` |
| 拍照签到（提交图片） | `pptSign/stuSignajax?activeId=&objectId=<图片objectId>`；图片先传网盘：`GET pan-yz.chaoxing.com/api/token/uservalid`（token）→ `POST pan-yz.chaoxing.com/upload`（puid、_token、文件）→ objectId；预览 `p.ananas.chaoxing.com/star3/270_160c/<objectId>.png`。Doraemon 形态 `?activeId&uid&appType=15&fid=0&objectId` | xxtSignApi、Doraemon |
| 位置签到 | `pptSign/stuSignajax?address=<文本>&activeId=&uid=&clientip=0.0.0.0&latitude=&longitude=&fid=&appType=15&ifTiJiao=1`（教师指定位置的 locationText/lat/lng 从 getPPTActiveInfo 取）；回包文案含「距离签到位置 N 米」 | xxtSignApi、Doraemon、Samueli |
| 二维码签到 | `pptSign/stuSignajax?activeId=&enc=<二维码解码所得>&fid=0`——**enc 十秒一变**（xxtSignApi 原话「二维码enc不再是固定值了，十秒一变的码大家就各显神通吧」），App 扫码/轮询刷新二维码获取 | xxtSignApi |
| Web 新接口（普通） | `GET mobilelearn.chaoxing.com/v2/apis/sign/signIn?activeId=`（Referer 为 `page/sign/signIn?courseId&classId&activeId&fid`） | FxxkStar `_sign_in`（2022 可用） |
| PC 控制器形态 | `GET mobilelearn.chaoxing.com/widget/sign/pcStuSignController/signIn?courseId&classId&activeId&signCode=&validate=`；配套 `checkSignCode?activeId&signCode=` | Doraemon |
| 任务签到（老师布置的任务点型） | `pptSign/gotasksign?courseId&classId&puid&source&showSaveBtn=<0/1>`；`newsign/gotasksign?circleId&uid&tid&appType`（圈子任务） | 反编译 ApiUrlRouter.java:1090/504（PassChaoxing） |
| Widget API 族（PassChaoxing 文档） | `mobilelearn/widget/apis/sign/submitSign?active_id&course_id&class_id&sign_type=0`、`submitLocationSign?active_id&address&lng&lat`、`submitQRCodeSign?active_id&sign_code`、`getQRCodeSign/getLocationSign?active_id` | PassChaoxing `API_DOCUMENTATION.md` §签到考勤——**配套实现未开源，待验证**；其 ENCRYPTION.md 称这族接口的 enc 用 `P$M$rjqrtBq&#bM!` MD5（见 A.8.3，该密钥在反编译源码里实际属于 office 打卡模块，映射关系存疑） |
| 辅助：签到码分析 | `pptSign/analysis?DB_STRATEGY=RANDOM&aid=<activeId>&vs=1`、`pptSign/analysis2?DB_STRATEGY=RANDOM&code=<analysis码>` | Doraemon `URL.kt`（用于爆破签到码场景） |

- 分歧注记：社区现存**三代提交路径**（`v2/apis/sign/signIn` H5 新版 / `pptSign/stuSignajax` 原生 / `widget/sign/pcStuSignController` PC 版），参数集不一但均长期可用；App 内部用哪代、UA 是否必需，iOS 侧以抓包/反编译为准

### A.6 作业/考试

#### A.6.1 作业（Web，2026-09 实测：xuexitong-cli README「作业」节）

- 列表：`GET mooc1.chaoxing.com/mooc2/work/list?courseId&classId&cpi&ut=s&openc=<openc>&enc=<workEnc>&t=<ms>&stuenc=<页面enc>&isdisplaytable=2`——**enc 必须用 workEnc（页面通用 enc 不通用）**，且需 `t`+`stuenc` 伴随，否则「无权限」；条目在 `<li onclick="goTask(this);" data="<详情URL>">`，data 即详情直链（带独立 enc）
- 详情：`GET <data 直链>`（`mooc1.chaoxing.com/mooc-ans/mooc2/work/task?courseId&classId&cpi&workId&answerId&enc=…`）——题量/满分/作答起止时间（后者即截止）/得分
- 作业作答页（章节内嵌作业卡片）：`mooc1.chaoxing.com/api/work?api=1&workId=<schoolid-workid>&jobid&needRedirect=true&knowledgeid&ktoken&cpi&ut&clazzId&type&enc=<卡片enc>&utenc=<学习页utEnc>&mooc2=1&courseid`（FxxkStar `WorkModule`；302 两跳到真实作答页）
- PassChaoxing 文档另列 App 形态作业端点（`get_task_list`→`ppt/activeAPI/taskactivelist`、`get_homework_list`、`submit_homework` 等），配套实现未开源，**待验证**

#### A.6.2 考试

- 全校考试表（Web，2026-09 实测）：`GET mooc1-api.chaoxing.com/exam-ans/exam/test/examcode/examlist` → SSR `<tr class="dataTr">`（编号/名称/时间/时长/状态/分数）；xuexitong-cli `client.py:952-962`
- 课程考试（App SSR）：`GET mooc1-api.chaoxing.com/exam/phone/task-list?courseId&classId&cpi` → `<ul class="nav">` 内 li 的 `data` 属性含 `taskrefId`/`enc_task`，文本为状态/时间；xxtkitty `classes.py:121-163`
- 考试**提交反作弊签名**（xxtkitty `utils.py:get_exam_signature`，已逆向成 Python）：提交时随答案附 `pos`（点击坐标加密串：`(x|y)` 逐字符与 LCG 派生 key 异或 hex，LCG 参数 c/d/e 由 uid+qid+salt 的 ord 串推导）、`rd`（random）、`value`（原始 `(x|y)`）、`_edt`（`<ms><salt>`；salt=r1r2+hash%10）。这是答题行为埋点，iOS 侧应有对应原生实现
- PassChaoxing 文档另列 `get_exam_paper`/`submit_exam_answer`（`mobilelearn` 域），**待验证**

### A.7 User-Agent

#### Android App 原生 UA（三源实样，格式一致）

```
Dalvik/2.1.0 (Linux; U; Android 13.0.1; MI 13 Build/Xiaomi)
  com.chaoxing.mobile/ChaoXingStudy_3_4.8_android_phone_598_56 (@Kalimdor)_fba947fbf9be488ab207b87e3780fc5d
```

- 结构：`Dalvik/2.1.0 (Linux; U; Android <版本>; <机型> Build/<id>)` + 空格 + `com.chaoxing.mobile/ChaoXingStudy_3_<语义化版本>_android_phone_<build序号>_<versionCode?>` + ` (@Kalimdor)_<32位hex>`
- `(@Kalimdor)_<hex>` 是**设备标识段**：社区实现里用随机 IMEI/设备指纹填充（yuban10703 随机 32hex、xxtkitty `secrets.token_hex(16)`、clansty 固定值）——与 `imchaoping` 老协议里「@Kalimdor_时间戳」的旧形态有别
- 出处：yuban10703/autopass-chaoxing-video `models/APIs.py:18`（4.8/598_56）、clansty/superstar-checkin `constants.ts:4`（4.7.4/593_53）、xxtkitty `utils.py:11-13`（5.1.4/614_74）、SSmJaE/XueXiTongSign_Electron
- xxtkitty 完整拼装（App 风格）：`Dalvik/2.1.0 (Linux; U; Android 12; MI11 Build/SKQ1.210216.001) (device:MI11) Language/zh_CN com.chaoxing.mobile/ChaoXingStudy_3_5.1.4_android_phone_614_74 (@Kalimdor)_<imei>`

#### iOS App 原生 UA（两源实样）

```
Mozilla/5.0 (iPhone; CPU iPhone OS 16_0_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)
  Mobile/15E148 (schild:eaf4fb193ec970c0a9775e2a27b0232b) (device:iPhone11,2) Language/zh-Hans
  com.ssreader.ChaoXingStudy/ChaoXingStudy_3_6.0.2_ios_phone_202209281930_99 (@Kalimdor)_1665876591620212942
```

- 出处：xxtSignApi README（**6.0.2，2022-09-28 构建，taskactivelist 实测要求原生 UA 的那条就是它**）；
- 简化变体（Doraemon `NetworkUtils.kt:32`，4.8，无 schild/device/Language 段）：`Mozilla/5.0 (iPhone; CPU iPhone OS 14_2_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 com.ssreader.ChaoXingStudy/ChaoXingStudy_3_4.8_ios_phone_202012052220_56 (@Kalimdor)_12787186548451577248`
- 结构：WebKit 基底 + `com.ssreader.ChaoXingStudy/ChaoXingStudy_3_<版本>_ios_phone_<构建日期时间YYYYMMDDhhmm>_<versionCode?>` + ` (@Kalimdor)_<纯数字长串>`（iOS 侧尾串为数字、非 Android 的 32hex；两位样本长度不一，疑含时间戳）。`schild` 段为校验串、`device` 为机型——**iOS 7.0.1 实际格式以二进制/抓包为准（B.1）**
- Web/H5 端 UA：普通桌面 Chrome UA 即可（xuexitong-cli/Samueli 全程用 Chrome UA）；手机 H5 页面兼容 iPhone Safari UA

### A.8 风控与签名

#### A.8.1 反爬 9010 验证码（mooc1 域，Web/接口共用）

- 触发：高频请求（xuexitong-cli 注记「账号有 9010 反爬风控」；下载接口被 302 到 antispider 页；Samueli 在视频上报 403/正文含「验证码」时触发）
- 拦截页：`mooc1.chaoxing.com/antispiderShowVerify.ac`（mooc1-api 域同路径）
- 解除三步（xxtSignApi 无、xuexitong-cli `client.py:719-747` 与 Samueli `captcha.py` 一致）：`GET mooc1{,-api}.chaoxing.com/processVerifyPng.ac?t=<0..2^31随机>`（PNG）→ 人工/ddddocr 识 4 位码 → `GET|POST mooc1.chaoxing.com/html/processVerify.ac`（`ucode=<码>&app=0`）→ 302 即解除；**验证码与取图会话绑定**（跨进程提交失效）
- 登录验证码：fanyalogin 的 `validate` 参数（触发后填入）；短信登录 sendcaptcha
- **风控特征（社区经验，非官方口径）**：高频轮询/批量下载触发 9010；播放中上报也会 403 弹码；「多设备/异地」触发账号级风控的说法在社区 README 反复出现（xuexitong-cli「请不要用它做批量爬取…账号是自己的，封了别哭」）但**无端到端证据，待验证**

#### A.8.2 `inf_enc` 表单签名（App 端点）

- 适用 `mooc1-api.chaoxing.com/gas/knowledge` 等 App JSON 接口：`inf_enc = MD5(urlencode(全部参数) + "&DESKey=Z(AfY@XS")`，盐 `Z(AfY@XS`。出处：xxtkitty `utils.py:17-25`
- 关联固定 token：gas/knowledge 的 `token=4faa8662c59590c6f43ae9fe5b002b42`（xxtkitty）

#### A.8.3 各场景 MD5 签名密钥汇总（均来自反编译/多源代码，互不通用）

| 场景 | 公式 | 密钥/盐 | 出处与验证状态 |
|---|---|---|---|
| 视频进度上报 enc | `MD5("[clazzId][userid][jobid][objectId][playingTime*1000][盐][duration*1000][0_duration]")` | `d_yHJ!$pdA~5` | FxxkStar/Samueli/xxtkitty 三源一致，长期可用 |
| 课程认证 enc（CozeAuth/AiDoor） | `MD5(courseId + "&" + isStudent + "&" + <ms> + 盐)`；参数集 `ut/clazzId/courseId/isStudent/timestamp/needCheckPhoneSwitch/enc` | `2024!@#$qwePOi~` | 反编译 `CourseEncAuth.java`（`m44514e`，源码级）+ PassChaoxing ENCRYPTION.md §2 |
| office 打卡（考勤）签名 | `MD5("[数据][盐][yyyyMMddHHmmss]")`，服务端校验且 **时间差>1 小时报「enc已过期」**；打卡记录串格式 `[address=…][automatic=…]…[wifiName=…][Ou3xsbXu8_yir2ekEP]` | `P$M$rjqrtBq&#bM!`；另有 `md5key=Ou3xsbXu8_yir2ekEP`、`sign=officeApp` | 反编译 `EncSignGenerator.java`（源码级 `m79234g/m79235h/m79247t`）。**注意**：PassChaoxing ENCRYPTION.md 把它同时标注为 `submit_sign`（课堂签到）的密钥——课堂签到是否同用此盐**待验证** |
| OCR CX-Signature | `MD5(请求体JSON + 盐)` | `43e7a66431b14c8f856a8e889070c19b` | PastKing 博客逆向（smali 级），见 A.8.4 |
| inf_enc（gas 接口） | `MD5(urlencode(params) + "&DESKey=" + 盐)` | `Z(AfY@XS` | xxtkitty |

#### A.8.4 CX-Signature 头（ai.chaoxing.com OCR 服务）

目前社区已知**唯一**出现处（完整逆向：PastKing 博客，2024-05）：

- 端点：`POST http://ai.chaoxing.com/api/v1/ocr/common/sync`（App 内 OCR 能力：题目/文档识别）
- 请求体：`{"images":[{"data":<图片base64>,"dataId":"1","type":1|2}],"nonce":<0..100000随机>,"secretId":"Inner_40731a6efece4c2e992c0d670222e6da","timestamp":<ms>}`（**JSON 键序即序列化序，签名对字节敏感**）
- 头：`CX-Signature: MD5(<请求体JSON原文> + "43e7a66431b14c8f856a8e889070c19b")`，`Content-Type: application/json; charset=utf-8`
- 回包：`{"code":200,"data":[[{polygon,text}…]]}`
- secretId 固定 `Inner_40731a6efece4c2e992c0d670222e6da`（写死在 `com.chaoxing.ocr.core`）
- **待验证**：iOS 7.0.1 是否还有其他使用 CX-Signature 的接口（社区仅此一例）

#### A.8.5 Native 层（Android APK，PassChaoxing ENCRYPTION.md §8）

- `libsecuritylib.so`（249KB）：JNI 方法 `CxDevice_getDeviceInfo`/`decryptDeviceInfo`（设备指纹）、`SecurityLib_cryptUserAgent`（**UA 加密**）、`SecurityLib_verifyJsSign`（JS 签名校验）、`SecurityLib_webRequestSign`（WebView 请求签名）——App 部分请求的 UA/签名在此生成，**算法未完整逆向**（待验证）
- `libRiskStub.so`（300KB，梆梆系）：`hook_checker_get_proc_maps`/`get_got_by_name`/`get_addr_by_elf`/`acceleration_check`——Frida/Xposed/IDA/GDB/模拟器/GOT 篡改检测；另有 `libDexHelper.so`（梆梆加固核心）、`libxhook.so`（PLT hook）
- `libencrypt.so`（644KB）：DES JNI 回调密钥（聊天解密备选）；Java 层 `Encrypt.desDecrypt(key, data)` DES-ECB（密钥动态来自服务器，聊天消息）
- 其他算法（ENCRYPTION.md 源码级）：AES/ECB/PKCS5（WebView 通信、SharedPreferences，密钥动态）、RSA/ECB/PKCS1 2048（日志上传，服务器公钥）；`mt.a`（ObfuscatedConsts）内置两组 16 字节 AES-ECB key（字节数组混淆形态，用途未标）
- **iOS 侧对应物未知**——iOS 7.0.1 是否有等价 native 模块（设备指纹/UA 加密/反调试）是逆向重点（B.6）

#### A.8.6 人脸识别（考试/课程 facecheck）

- `GET passport2-api.chaoxing.com/api/getUserFaceid`（用户已录人脸）+ change/changefaceid、recoverLoginInfo 等端点（Doraemon/xxtkitty `face_detection.py`、PassChaoxing API 文档）
- gas/clazz 的 fields 里 `coursesetting.fields(id,courseid,hiddencoursecover,coursefacecheck)`——**课程级人脸开关**（xxtkitty `classes.py:83`）
- Doraemon 仓库即以「过人脸抓拍」闻名（进入课程时人脸抓拍的上传/识别链路在其源码内）

---

## B. iOS 7.0.1 逆向必查差异清单（逐项「社区=已知，iOS 待证」）

> 使用方式与创高 B 部分相同：iOS 二进制/抓包发现逐项对照 A 表，不一致处单独记录，不要用 Android/H5 基线「脑补」iOS 值。学习通 iOS（`com.ssreader.ChaoXingStudy`）与 Android 版本号历史上不同步（iOS 6.0.2 ≈ Android 4.x 时代），端点/参数代差可能比创高更大。

| # | 社区=已知 | iOS 7.0.1 待证 |
|---|---|---|
| 1 | UA 格式串（A.7）：WebKit 基底 + `com.ssreader.ChaoXingStudy/ChaoXingStudy_3_<v>_ios_phone_<build>_<n> (@Kalimdor)_<数字串>`，可带 `(schild:…)(device:…)Language/zh-Hans` 段 | 7.0.1 的确切 UA 拼装函数（格式串、schild 校验算法、尾串数字构成——样本像时间戳+随机，长度不一） |
| 2 | 登录双轨：fanyalogin（AES-CBC key=iv=`u2oh6Vu^HWe4_AES`，uname+password 均加密）与 v11/loginregister（明文 `code`） | iOS 用哪条轨；若 fanyalogin，AES key/IV 是否同串（Android WebView/H5 同款？）；`u2oh6Vu^` 家族字符串是否在二进制出现 |
| 3 | cookie 集 `UID/_uid/_d/vc3/lv/uf/p_auth_token/cx_p_token/xxtenc`（A.1.4） | iOS 持久化哪些、`_d` 的生成算法（疑设备/登录指纹）、token 刷新链路 |
| 4 | 视频进度 `/multimedia/log/a/{cpi}/{dtoken}` + enc 盐 `d_yHJ!$pdA~5` + isdrag 3/0/4 + isPassed（A.4.2） | iOS 上报路径/参数集/enc 公式是否一致；`view=app`？`rt` 取值；上报节奏（60s?）；**「aoloading」疑云接口是否存在于 iOS** |
| 5 | ananas/status 取 dtoken/duration/httphd（A.4.1） | iOS 是否走同端点、k 参数取值（fid?）、播放器直链策略（DRM?） |
| 6 | 签到三代路径并存（A.5.3） | iOS 用哪代；二维码 enc 的十秒轮询端点；拍照上传走 pan-yz 还是自有通道 |
| 7 | 课程/章节：backclazzdata/gas/clazz/myjobsnodesmap（App）vs courselistdata/studentcourse（Web）（A.3） | iOS 端点选择与参数（fields 串是否同款超长形态）；inf_enc 签名（`Z(AfY@XS`）在 iOS 的对应实现 |
| 8 | 密钥组（A.8.3）：`d_yHJ!$pdA~5`、`2024!@#$qwePOi~`、`P$M$rjqrtBq&#bM!`、`43e7a66431b14c8f856a8e889070c19b`、`Ou3xsbXu8_yir2ekEP`、`4faa8662c59590c6f43ae9fe5b002b42` | 逐一在 iOS 二进制字符串表检索：出现→核对用途；缺失→找运行时构造（iOS 版本号代差大，密钥可能已轮换） |
| 9 | CX-Signature（OCR 专用，A.8.4） | iOS 是否复用；是否有其他 CX-* 签名头（`SecurityLib_webRequestSign` 的 iOS 对应） |
| 10 | Android native 风控 libsecuritylib/libRiskStub（A.8.5） | iOS 等价物：设备指纹（CxDevice_getDeviceInfo 对应）、UA 加密（cryptUserAgent 对应）、反调试/越狱检测；6.x→7.0 期间 Android 侧已见 `SecurityLib_*`，iOS 大概率同期引入 |
| 11 | 考试提交反作弊 pos/rd/value/_edt（A.6.2） | iOS 的点击坐标加密 LCG 参数是否同款 |
| 12 | 课表 kb.chaoxing.com getMyLessons（week 参数、firstWeekDate/lessonTimeConfigArray、dayOfWeek 1 基、北京时区）（A.3.4） | iOS 课表接口是否同端点（App 可能有手机版路径）；节次表字段 |
| 13 | 反爬 9010（A.8.1） | iOS 的验证码触发/解除是否同三步；App UA 是否降低触发率 |
| 14 | 作业 work/list+workEnc/stuenc 链、work/task 详情（A.6.1） | iOS 是否走 App 形态（mooc1-api）作业端点；PassChaoxing 文档里的 App 作业族（get_task_list 等）正是「待验证」清单——iOS 逆向可直接补上这块 |
| 15 | 域名常量表（A.2.1，22+ 域） | iOS 7.0.1 的域名表快照（对照 BaseUrlConstants 找新增/废弃域，如 robot-lc/jcztapi/task.chaoxing.com 等 AI 系域） |

### 建议核对优先级

- **P0（链路可用性）**：#2 登录轨、#1 UA、#3 cookie/_d、#7 课程链路端点
- **P1（功能集成）**：#4/#5 视频进度与媒体、#6 签到、#12 课表、#14 作业
- **P2（风控/一致性）**：#8 密钥组、#9/#10 签名头与 native 风控、#11 考试埋点、#13 反爬

---

## 附：来源文件索引（本次调研实际读取的文件）

| 来源 | 文件 | 内容 |
|---|---|---|
| xuexitong-cli | `xuexitong_mcp/client.py`（1086 行）、`README.md`（技术原理节） | 登录/课表/作业/考试/章节/通知/云盘全端点与参数（2026-09 实测） |
| PassChaoxing | `chaoxing_api/API_DOCUMENTATION.md`（570+ 端点目录）、`chaoxing_api/ENCRYPTION.md`、`chaoxing_src/readable/base/BaseUrlConstants.java`、`DomainConstants.java`、`course/CourseEncAuth.java`、`crypto/{EncSignGenerator,AESDESCrypto,ObfuscatedConsts}.java`、`routing/ApiUrlRouter.java`、`sources/com/chaoxing/study/account/C24072i.java`、`chaoxing_src/{README,MAPPING}.md` | 域名常量、课程认证 enc、office 打卡签名、v5/login 页面 URL、pptSign/gotasksign |
| xxtSignApi | `README.md` | 签到全家端点/参数、iOS UA 实样、DES 登录旧说法（分歧点） |
| FxxkStar | `fxxkstar.py`（3280 行） | fanyalogin DES 旧形态、章节卡片 mArg 链路、视频/文档/直播进度上报与 enc、SignInModule、DES key `u2oh6Vu^` |
| Samueli924/chaoxing | `api/base.py`、`api/cipher.py`、`api/config.py`、`api/captcha.py` | AES key=iv、2025 版 multimedia/log 上报、验证码自动过 |
| xxtkitty | `cxapi/{api,base,chapters,classes,session,utils}.py`、`task_point/video.py` | App 原生 UA、v2 登录+QR、gas/clazz 知识树、myjobsnodesmap、inf_enc、考试反作弊签名、App 版视频上报 |
| Doraemon | `app/src/main/java/com/cofbro/qian/data/URL.kt`、`utils/NetworkUtils.kt` | v11/loginregister 明文、签到端点族、iOS UA 简化变体、cookie 注释样例 |
| liuyunfz/chaoxing_tool | `functions/media_download/deal_media.py` | ananas status → httphd/http 直链 |
| clansty/superstar-checkin | `requests/login.ts`、`constants.ts` | v11 登录（TS）、UID cookie 读取、Android UA |
| yuban10703/autopass-chaoxing-video | `models/APIs.py` | Android UA 完整实样 |
| ZeroHzzzz/chaoxing-sign | `internal/chaoxing/user.go` | 最小 cookie 集 `_uid;_d;vc3` 实证 |
| K4F7/chaoxing-mcp | `packages/chaoxing-domain/src/cookie.ts` | 身份 cookie 集合定义 |
| PastKing/myBlog | `source/pastking/303.md` | CX-Signature/OCR 完整逆向（smali→算法→复刻） |
