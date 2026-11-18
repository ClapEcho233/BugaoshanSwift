# 学习通（超星）iOS 7.0.1 完整逆向报告

> 2026-10-27。样本：`build/学习通.ipa`（用户提供的 decrypt.day 砸壳版）。
> 方法：纯静态——`otool -oV` ObjC 元数据（12180 类）、`strings -a -t x`、IDA Pro 9.1 headless（主库自动分析 + Hex-Rays 批量导出 3000 函数 + 各域 agent 专属库副本定向导出；CXSecuritySDK 全量 4362 函数）。全程未向 chaoxing 服务器发送任何请求。
> 本文是八份专项报告的综合（子报告在本目录 `xxt-ios-reverse/`）；关键结论由父会话独立复核（视频 enc、cxsign、UA 公式、CoursePlayerViewController 均亲自读伪代码验证）。

## 0. 样本与产物索引

| 项 | 值 |
|---|---|
| Bundle | `com.ssreader.ChaoXingStudy`（学习通），版本 7.0.1 (202609161500)，min iOS 15.6 |
| 二进制 | `Payload/ChaoXingStudy.app/ChaoXingStudy`，arm64 单架构 76MB，**cryptid=0（已解密）**，ObjC classlist 12180 条（去重 6508 类名） |
| 体量 | Frameworks 211MB（Agora/环信/百度 OCR/听云等三方 + 自研 CXSecuritySDK/chaoxingKBLib/keyboardLib）；H5 承载大量业务页 |
| 架构血统 | 移动图书馆（ssreader/5read）演化而来，内部工程名 `MobileLibrarySail`；播放栈 = 自研 CXAVPlayerManager + ZFPlayer UI + KSY 直播 + 自研弹幕引擎 |
| URL scheme | `cxStudy://`、`cxauthz://`、`chaoxingshare://` 等 14 个；ATS `NSAllowsArbitraryLoads` |

工作区产物（重机重启会丢，已打包 `build/xxt-ios-reverse-artifacts-2026-10-27.tar.gz`）：

| 路径 | 内容 |
|---|---|
| `/tmp/xxt/objc-dump.txt` | otool -oV 全量 ObjC 元数据（2.45M 行；vmaddr=0x100000000+文件偏移） |
| `/tmp/xxt/xxt-strings.txt` | strings -a -t x（35 万行） |
| `/tmp/xxt/ida/ChaoXingStudy.i64` / `.asm` | 主库 IDA 数据库（1.46GB）/ 全量反汇编（1.18GB） |
| `/tmp/xxt/report/ida-export/` | 主库关键词批量伪代码 3000 个 .c + index.md |
| `/tmp/xxt/report/cxsec-export/` | CXSecuritySDK 全量伪代码 4362 个 .c + index.md |
| `/tmp/xxt/ida-w3|w4|w6|w8/` | 各域 agent 专属库副本与其定向导出（/tmp/xxt/report/w*-*/） |

| 子报告 | 内容 |
|---|---|
| `xxt-ios-reverse/01-endpoints.md` | 端点全景（域名注入机制 CXNoteDomainConfig、19 个业务域分组、~2000 条 URL/path）+ 类群→功能映射 + 优先反编译目标 |
| `xxt-ios-reverse/02-security-cxsec.md` | CXSecuritySDK：UA 公式、OpenUDID 设备 ID、RSA 指纹、签名验签链、常量表 |
| `xxt-ios-reverse/03-login-auth.md` | 登录全链：两步握手、logininfo AES、验证码、凭据/cookie 存储、多账号 |
| `xxt-ios-reverse/04-course-video.md` | 课程/章节/视频：backclazzdata→gas→H5→原生播放器、进度上报协议全解 |
| `xxt-ios-reverse/05-community-baseline.md` | 社区/Android/H5 基线（10+ 开源项目交叉验证，含可信度分层） |
| `xxt-ios-reverse/06-homework-exam-signin.md` | 作业/考试/签到：第四代原生签到、行政打卡三因子、考试反作弊盐 |
| `xxt-ios-reverse/07-webview-bridge.md` | 六套 JS 桥、jsbridge:// 协议、明文常量表、cookie 四通道同步 |
| `xxt-ios-reverse/08-network-stack.md` | 网络栈：请求管线、headers/参数、CXNetSecManager 动态 pinning、风控面 |

## 1. 核心结论速览（iOS 7.0.1 与社区/Android 基线对照）

| 项 | 社区/Android/H5 基线 | iOS 7.0.1（本次逆向） |
|---|---|---|
| 登录 | Android：`/v11/loginregister` 明文 `code` 参数；H5：`fanyalogin`，uname/password 各自 AES-CBC（key=IV=`u2oh6Vu^HWe4_AES`） | **同端点不同方案**：`GET /v11/loginregister`，`logininfo=Base64(AES-128-ECB-PKCS7('{"uname":U,"code":P}', key=`z4ok6lu^oWp4_AES`))` + `entype=i`（03 §2）；`/v5/login` 仅是 WebView 绑定页 URL |
| 登录步数 | 一步 | **两步**：① loginregister 只验凭据回 `{status,type,url}`；② 对 url 加 `len` 后 POST `data=RSA-1024(设备指纹JSON)` 换会话 cookie |
| 会话 | cookie（UID/_uid/fid/_d/vc3） | 同为 `.chaoxing.com` 域 cookie，判据 `sso.chaoxing.com` 的 `KI4SO_SERVER_EC` 且长度<201；**静默续登录不带密码**（`userLogin.do` 只 POST RSA 设备指纹） |
| 课程列表 | — | `GET {mooc}/mycourse/backclazzdata?view=json&rss=1`（courseId/clazzId/cpi 全出自此） |
| 章节树 | — | `GET {mooc}/gas/clazz?...knowledge.fields(...attachment.fields...)` + `/gas/card`（章节卡片 H5） |
| 视频 | `/multimedia/log/a/{cpi}/{dtoken}`，enc=MD5 八段 | **路径字符串不在二进制**：reportUrl 全路径由章节 H5 经 jsBridge("video") 整包下发（cdn 线路/jobid/dtoken/rt/otherInfo/reportTimeInterval）；上报模板/enc 与社区逐字一致 |
| enc（进度） | 盐 `d_yHJ!$pdA~5` | **同盐同公式**（父会话读 0x10104ef88 逐字确认）；`isdrag==1` 时 playingTime 为 "A-B"（拖动起止秒），enc 取 B 段×1000——iOS 特有；播完连发 isdrag=2、4 两条；**前向拖动越过 havePlayTime 本地直接丢弃报文** |
| 进度回包 | isPassed | result==1 成功 / 0 重试≤3 / **2=非法操作且 rollbackStatus==1 时客户端 seek 回 rollbackPoint**（服务端反作弊回滚）/ infoModel=验证码挑战 |
| 安全通道 | — | `asyncSecurityGet`：query 补 `cxcid`/`cxtime`，**header `cxsign`=MD5(参数键字典序 k+v 拼接 + secStr)**；CXNetSecManager 另有动态 SSL pinning（`/examApi/domainConfig` 下发 pin 公钥，盐 `q@Mx1mUm3P#p9u(*&^`） |
| 签到 | 三代路径（v2 H5 / pptSign 族 / PC） | **第四代原生**：`/usersign/addsign`，enc=MD5(signId-uid-time-phoneId) **无盐短横线**；stuSignajax 四变体在 iOS 全是 H5 URL |
| 行政打卡 | 盐 `P$M$rjqrtBq&#bM!`（PassChaoxing 归给打卡） | **勘误：该盐属考试反作弊簇**；打卡盐实为 `Ou3xsbXu8_yir2ekEP`，enc=MD5(字母序方括号键值串+盐)，三因子 WiFi/蓝牙/定位 validate |
| UA | Android `com.chaoxing.mobile/ChaoXingStudy_..._android_phone_...` | `Mozilla/5.0 (iPhone; CPU iPhone OS X_Y …) … Mobile/15E148 (schild:<md5>) (device:机型) Language/zh_Hans com.ssreader.ChaoXingStudy/ChaoXingStudy_3_7.0.1_ios_phone_202609161500_342 (@Kalimdor)_<uuidHash>`；md5=MD5(`"(schild:ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu) "+body`)；uuidHash=OpenUDID 串的 NSString hash（%lu） |
| 设备指纹 | — | 12 字段 JSON（device_id/cdid/platform/app_ver/cdtype/os_ver/cpu_ar/resolution/time_stamp…）→ RSA-1024 PKCS1v1.5 117B 分块加密；cdid=Keychain CXUDIDService/CXUDIDAccount2（IDFV 固化） |
| H5 桥 | — | `jsbridge://` iframe 伪 scheme（TGJSBridge 血统）+ `nativeapi://`（Mooc 桥）+ `CLIENT_*` 通知名约 340 个；**CLIENT_OPEN_URL loadType=3 可原生带 cookie 代发任意 HTTP** |
| 反调试/越狱检测 | Android libRiskStub/libsecuritylib | **iOS 侧未见**：CXSecuritySDK 全量 4362 函数无任何环境检测；主程序亦无 antispider/9010 字符串（滑块走 passport2 `/secVerifyLogin/*`） |
| SSL pinning | — | 无静态 pinning；CXNetSecManager 是**动态** per-domain pinning（仅安全域，见 08 §4） |

## 2. 密钥与盐总表（跨报告汇总，全部二进制明文/伪代码证据）

| 常量 | 用途 | 出处 |
|---|---|---|
| `z4ok6lu^oWp4_AES` | 登录 logininfo AES-128-ECB key（16B） | 03 §2（0x1016c9764/0x1020574e8） |
| `u2oh6Vu^HWe4_AES` | H5 fanyalogin AES-CBC key=IV（对照用） | 05 基线 |
| `this is Secret`[:8] | 密码本地存储 DES-ECB key | 03 §4 |
| `jsDyctOCnay7uotq` | SMS 验证码 enc=MD5(phone+盐+timestamp) | 03 §3 |
| `d_yHJ!$pdA~5` | 视频/音频进度 enc 八段拼接盐 | 04 §4（0x10104ef88，父会话复核） |
| `~!wk@*em~` | 作业 H5 `work/stu-work?userId&enc=MD5(uid+盐)` | 07 §4.1 |
| `Ou3xsbXu8_yir2ekEP` | 行政打卡 enc=MD5(字母序[方括号串]+盐) | 06 §2 / 07 §4.1 |
| `P$M$rjqrtBq&#bM!` | **考试反作弊**签名盐（12 位时间戳 yyyyMMddHHmmSS） | 06 §5（纠 PassChaoxing 之误） |
| `q@Mx1mUm3P#p9u(*&^` | `/examApi/domainConfig` enc（动态 pinning 配置） | 08 §4 |
| `D1hU4w9OZ9` | getFidApps enc=UPPER(MD5(日期+uid+?+盐)) | 07 §4.1 |
| `F0hZ~/@-4]Pv` | 教师培训页 enc | 07 §4.1 |
| `%Biuhi*ttg%$` | IM token 盐 | 07 §4.1 |
| `ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu` | UA schild 校验段盐 | 02 §2 |
| K1 RSA-1024 公钥 | clientInfo 设备指纹加密 | 02 §6（登录二步 POST 用） |
| K2 RSA-1024 公钥 | JS 桥授权数据加解密 | 02 §6 |
| K3 公钥 + **内嵌混淆私钥** | jsSign 签名（首 5 字符 `MIICe`/尾 5 `7VBIi` 还原） | 02 §5-6 |
| clientid `1000500` | cxstudy:// 一键登录 | 07 §4.2 |
| cxsign secStr/cxcid | 安全通道签名密钥/通道 id（`BaseUserConfigInfo`，登录/配置下发） | 08 §2 / 父会话复核 0x101042a8c |
| OAuth 候选 `1BLkMeSWddddtr1hKBW` / `OPLkMssW15ohKBW` | QQ/微信 openid 接口邻近（未深挖） | 07 §4.1 |

## 3. 矛盾裁决与勘误（父会话复核）

1. **enc=MD5 而非 DES**：01 报告曾据字符串相邻性推测「enc 疑似 DES（CXDESEncrypt 类）」；父会话直接读 `+[CourseApi commitVideoProgress…]` 伪代码确认为 `-[NSString md5String]` 作用于八段方括号拼接。CXDESEncrypt 服务于其他链路（如本地密码存储 DES）。
2. **`P$M$rjqrtBq&#bM!` 归属**：社区归给 office 打卡；iOS 二进制中它紧邻 `cheatOpen/faceMatchType/Exam Arrangement` 字符串簇——是考试签名盐。打卡真盐 `Ou3xsbXu8_yir2ekEP`（06 报告，实测公式形态亦不同）。
3. **`/ananas/job` 是死代码**：构造它的 `getReaderTaskInfo` 全二进制 selref 无调用者；与现行进度上报无调用关系。jobid/dtoken/reportUrl 均由章节 H5 的 jsBridge("video") userInfo 整包带出。
4. **`/multimedia/log` 字符串不在二进制**：社区路径正确（reportUrl 即此形态），但 iOS 是「H5 下发全路径」模式——复刻时需自行完成 H5 侧任务点接口调用或拦截 bridge（04 §7 步骤 4 是集成的主要缺口）。
5. **`/v5/login` 不是原生 API**：仅 WebView 绑定页 URL（03 与 05 交叉一致）。
6. **`stuSignajax` 四变体 iOS 全为 H5**；iOS 原生签到另有第四代 `/usersign/addsign`（无盐短横线 enc）。

## 4. 集成方案（映射到 BugaoshanSwift）

### 4.1 定位与边界

- 学习通是**账号直登体系**（手机号/学号+密码），与 SCU 统一认证（SM2/CAS）无关，不能挂进 L3 ScuAuth；按本项目分层应作为**独立的一等账号体系**（类比但平行于 guardian），凭据存 Keychain（复用 `CXKeychainManager` 模式），cookie 生命周期挂 `CookieClient` per-host jar。
- 复刻客户端是**自用互操作**（个人账号、只读为主）；刷课/自动签到类主动行为有风控与账号风险（进度上报有 rollback/验证码挑战、`locked_ip` 登录锁），集成时默认只做**只读查询 + 提醒**，主动操作必须用户显式触发。

### 4.2 最小可行功能集（建议首发）

1. **登录**（03 §11）：`/v11/loginregister`（logininfo AES-ECB）→ type==1 → POST url+len, data=RSA(clientInfo) → 收 `.chaoxing.com` cookie；UA 按 02 §2 公式复刻（`(@Kalimdor)` 分发版）。失效判据 `KI4SO_SERVER_EC` 缺失；静默续登 `userLogin.do`（免密）。
2. **课程与任务点**（04 §1-3）：backclazzdata → gas/clazz（章节树+任务点数）——足够做「章节进度/任务点完成度」展示。
3. **作业截止/考试日程**（06 §3+05 基线）：xuexitong-cli 2026-09 实测的 H5 只读端点（作业列表/考试列表）比原生红点接口信息量大，直接以 App UA+cookie 走 H5 API。
4. **守护联动**：作业/考试截止、签到窗口可挂守护服务器通知（Bark），与既有 courseguard/qeguard 同模式（服务端新增 Category，见 AGENTS.md「通知」节流程）。

### 4.3 明确暂不做

- 视频进度自动上报（缺口：H5 侧任务点接口未抓包；且属主动刷课行为，风控敏感）——先做「观看入口跳转」（WebView 载章节页带登录态，cookie 四通道同步见 07 §3）。
- 考试作答/人脸/防作弊域（`P$M$` 簇仅记录未复刻）。
- IM/直播/移动图书馆域。

### 4.4 工程注意

- UA 里的 uuidHash 依赖 OpenUDID（剪贴板多数票）；自建客户端可固定一个随机 40 位 hex 的 NSString hash 值（NSString hash 为 CFString 内建哈希，跨平台需移植或用 02 §3 的向量对拍）。
- `Accept-Language: <lang>-CN;q=1`；安全端点（考试域）才需要 cxsign/cxcid/cxtime；普通业务端点逐端点显式拼 uid/fid/puid/vc3。
- 域名改写：用户设置 `*.xuexitong.com` 镜像时整体替换 host（08 §1）；集成可忽略。
- IDA 复用注意：本机 IDA 9.1 headless 的 `-S` 脚本参数不进 `idc.argv`（静默 AttributeError），传参要用环境变量方案（08 报告工程注记）。

## 5. 未完成 / 待验证（按价值排序）

1. **章节 H5 内部任务点接口**（04 §8）：video userInfo 的服务端来源（mooc1-ans 域 knowledge/card 系）未抓包/未反推——做视频功能前的必答题。
2. 三方登录回调闭环、`api/switchlogin` info 回放（03 §12）。
3. 考试签名宿主函数与轮询类定位（06 §5，字符串 xref callers=0 因 cfstr 间接引用）。
4. `1BLkMeSW…`/`OPLkMssW…` OAuth 密钥用途、三条长混淆盐的消费方（07 §4.1）。
5. 真机验证：v11 iOS 方案与 Android 明文方案服务端兼容性、clientInfo 最小字段集（需用户授权联调，参照 chingao 流程）。
