# 学习通 iOS 7.0.1 — 网络栈静态分析（CXHttpRequest / 公共参数 / Cookie / CXNetSecManager / 风控面）

> 样本：`/tmp/xxt/Payload/ChaoXingStudy.app/ChaoXingStudy`（arm64，vmaddr 基址 0x100000000）。
> 材料：共享 IDA 全量导出 `/tmp/xxt/report/ida-export/`（3000 函数）+ 本人定向导出 `/tmp/xxt/report/w8-reqblocks|w8-netsec-blocks|w8-net2|w8-net3/`（专属库 `/tmp/xxt/ida-w8/`）、`xxt-strings.txt`（偏移为文件偏移，vmaddr=0x100000000+偏移）、`objc-dump.txt`。
> 关联报告：域名注入机制见 `01-endpoints.md` §1/§5；UA/设备指纹/jsSign（CXSecuritySDK）见 `02-security-cxsec.md`，本文不重复。
> **静态纪律**：全程只读，未向任何 chaoxing/超星服务器发送请求，未执行二进制。
> 工程注记：本机 IDA 9.1 的 `-S` 参数不进 `idc.argv`（脚本会 AttributeError 静默退出），定向导出须用环境变量传参的副本脚本（`/tmp/xxt/ida-w8/xt.py`，仿 w3 的 `xt.py`）。

---

## 0. 结论速览

| 项 | 结论 |
|---|---|
| 中央客户端 | `CXHttpRequest` 单例只挂网络可达性监测；**每个请求 new 一个 `AFHTTPSessionManager`、用完 `invalidateSessionCancelingTasks:` 销毁**（无连接复用） |
| 序列化 | 每请求显式指定 request/response serializer；默认 GET/POST = HTTP query 序列化 + JSON 反序列化，超时默认 20s、cachePolicy=ReloadIgnoringLocalCacheData |
| 公共 headers | 仅 `User-Agent`（NSUserDefaults `DefaultNetAgent` 兜底注入）+ `Accept-Language`（App 内语言覆盖）；**没有全局 puid/uid/fid/vc3 header**，身份参数全部在 URL/表单里逐端点拼接 |
| 安全变体 | `CourseApi asyncSecurityGetWithAPIStr:`：附加 `cxcid`/`cxtime` 参数 + **`cxsign` 请求头**（字典序 key+value 连接 + 用户密钥 `sc` → MD5），超时 10s |
| Cookie | **直接用 `NSHTTPCookieStorage`**（AFN 默认行为），无自管 jar；跨域靠服务端端点 `/api/otherdomaincookie` 主动下发；WKWebView 用 `WKHTTPCookieStore` + JS 注入双通道同步 |
| 域名策略 | `URLDomainPolicyCheck:`：用户切换域时把 `*.chaoxing.com` host 原地改写为 `*.xuexitong.com` |
| CXNetSecManager | 域名可达性探测（`/mooc-ans/hello.html`）+ 服务器下发公钥的 **SSL pinning**（`/examApi/domainConfig`）+ JS 桥授权握手（`authorizeSignForDomin:`）+ 20–30s 随机复查 |
| 风控 | `detect.chaoxing.com` 4 个端点（版本门禁/设备清单）；**二进制内无 antispider、无 9010 字符串**——原生侧没有 H5 那套 antispiderShowVerify 流程；无自动重试，失败走全局 `ReportErrorBlock` 上报 |
| 节流 | `CXAsyncRequestThrottle`：按 `(requestId, requestMethod)` 合并**同请求的并发回调**（single-flight），不是限速器 |

---

## 1. 请求构造管线图（文字版）

以核心方法 `-[CXHttpRequest asyncGetWithURLString:headerParameters:requestSerializerType:responseSerializerType:timeoutInterval:parameters:success:failure:]`（0x1019da1a0）为准，POST/上传共用同一条前置管线：

```
业务层（如 CourseApi asyncGetWithAPIStr:…, 0x101041970）
  │  ① URL 字符串清洗："(null)"→""（stringByReplacingOccurrencesOfString）
  │  ② NSURL URLWithString 失败 → [str UTF8Encode] 再试
  ▼
-[CXHttpRequest URLDomainPolicyCheck:]（+方法, 0x1019dd238）
  │  ③ 域名切换策略：NSUserDefaults "kCX_APP_CurDomain_Key"（长度>5 即用户设过）
  │     且 host == chaoxing.com / *.chaoxing.com
  │       → 把 host 段原地替换为 *.xuexitong.com
  │  ④ 无论改写与否，post 通知 kCX_URLDomainCheck_Notifi（userInfo={URLString:…}）
  ▼
+[AFHTTPSessionManager manager]（每请求一个新实例）
  │  ⑤ requestSerializer：type 0=AFHTTPRequestSerializer（query 编码）
  │                        type 1=AFJSONRequestSerializer
  │                        type 2=AFPropertyListRequestSerializer
  │  ⑥ responseSerializer：type 0=AFHTTPResponseSerializer
  │                        type 1=AFJSONResponseSerializer
  │                        type 2=AFXMLParserResponseSerializer
  │  ⑦ responseSerializer.acceptableContentTypes =
  │       {application/json, text/javascript, text/json, text/plain, text/html, audio/x-wav}
  │  ⑧ timeout ≤0 → 20s，写 requestSerializer.timeoutInterval
  │  ⑨ requestSerializer.cachePolicy = 1（ReloadIgnoringLocalCacheData）
  ▼
-[CXHttpRequest setSessionManagerLanguage:]（0x1019da054）
  │  ⑩ NSUserDefaults "appLanguage" 非空 且 ≠ AppleLanguages[0] 前缀
  │       → header Accept-Language: "<appLanguage>-CN;q=1"
  ▼
headers 注入
  │  ⑪ 遍历 headerParameters（仅非空 NSString 值）→ setValue:forHTTPHeaderField:
  │  ⑫ 若其中没有 User-Agent → NSUserDefaults "DefaultNetAgent" 作为 UA
  │      （DefaultNetAgent 由启动时 CXSecurityUtils getGlobalUserAgent 生成，见 02 报告 §1）
  ▼
AFN GET:parameters:progress:success:failure:
  │  ⑬ Cookie：AFN 默认走 NSHTTPCookieStorage（无自定义 cookie 处理，见 §3）
  ▼
回调（block sub_1019DA678 / sub_1019DA6AC）
  ⑭ success：业务回调 + invalidateSessionCancelingTasks:NO
  ⑮ failure：业务回调 + 全局 ReportErrorBlock(method, URL, UA, error) 上报
             + invalidateSessionCancelingTasks:YES（连未完成任务一起取消销毁）
```

要点补充：

- **单例本身不持有会话**：`-[CXHttpRequest init]` 的 once 块（sub_1019D9A80，0x1019d9a80）只做 `+[AFNetworkReachabilityManager sharedManager]` 的 `startMonitoring` + 状态回调（`isReachable/currentNetStatus/netStatus` 一组查询方法因此可用）；所有业务请求的 session 都是请求内局部对象、用完即焚。**连接不复用是这版客户端的工程事实**（对复刻者意味着：性能可接受，代价是每次 TLS 握手）。
- 简便方法只是预设参数：`asyncGetWithURLString:parameters:success:failure:`（0x1019da01c）= type(0,1)+20s；`asyncPostWithURLString:parameters:success:failure:`（0x1019da7b0）转到带 `constructingBodyWithBlock` 的完整版（0x1019da824，multipart 能力）。
- 上传 `asyncUploadWithURLString:…uploadParam:…`（0x1019db160/0x1019db198）与下载 `asyncDownLoadWithURLString:…`（0x1019db6cc）走同一套 serializer/UA 管线；`syncGet/syncPost/syncUpload`（0x1019dba10/0x1019dc11c/0x1019dce50）是同步版。
- **没有任何自动重试**：全类无 retry 逻辑；唯一"重试"语义在 CXNetSecManager 的复查定时器（§4）。

### CXAsyncRequest / Store / Throttle（0x10050fd24–0x100510f00）

`CXAsyncRequestThrottle`（单例 `sharedThrottle`，0x100510528）不是限速器，而是 **single-flight 合并器**：

- `_getRequestWithId:requestMethod:requestCompletion:`（0x1005108ec）：按 `requestMethod` 找 `CXAsyncRequestStore`（懒创建，存进 `stores` 数组），再按 `requestId` 找 `CXAsyncRequest`；**已存在（在飞）→ 只把新 completion block 追加进它的 `requestCompletionArray`**；不存在 → 新建 `CXAsyncRequest initWithRequestId:mode:` 入店。
- 业务侧在请求完成时用 `requestCompletionArrayWithRequestId:requestMethod:`（0x100510658）取出全部回调挨个执行，再 `clearRequestWithId:requestMethod:`（0x1005106e8）出店——同 id 的 N 个并发调用只发 1 次网络请求。
- `mode` 参数仅一个特例值：`CXAsyncRequestMethodChatGroupLast`（字符串常量，0x1005108ec 处与 method 比对）——群聊"取最后一条"请求的合并语义。

---

## 2. 公共 headers / 参数表

### 2.1 Headers（CXHttpRequest 层统一注入）

| Header | 值 | 注入点 | 证据 |
|---|---|---|---|
| User-Agent | 调用方 headerParameters 可覆盖；否则 NSUserDefaults `DefaultNetAgent`（CXSecurityUtils 生成，格式见 02 报告 §1） | asyncGet/Post 管线 ⑫ | 0x1019da1a0：`objectForKey:@"DefaultNetAgent"` → `setValue:forHTTPHeaderField:@"User-Agent"` |
| Accept-Language | `<appLanguage>-CN;q=1`（仅 App 内语言与系统语言不一致时） | setSessionManagerLanguage: 0x1019da054 | 同左 |
| cxsign | MD5 签名（仅安全 GET 变体） | CourseApi asyncSecurityGetWithAPIStr: 0x101042d70：`{cxsign: <sign>}` 作为 headerParameters 传入 | 同左 |
| Content-Type/Accept | 由 AFN serializer 决定（默认 form-urlencoded / §1⑦ 白名单） | AFN 内部 | §1⑤⑥⑦ |
| Cookie | NSHTTPCookieStorage 自动（§3） | AFN 默认 | §3 |

**没有**全局 `puid/uid/fid/vc3` header——这三个身份参数在二进制里全部以 URL 模板出现（见 2.2），且 `CXHttpRequest` 也不改写 parameters。

### 2.2 参数注入（结论：**无中央注入器，逐端点拼接 + 两个模块级签名器**）

- 普通 `CourseApi asyncGetWithAPIStr:parameters:complete:`（0x101041970）只做 §1①② 两步清洗后直传 CXHttpRequest——**uid/fid/vc3/puid/_from 等全部在调用点的格式串里**，如：
  - `%@?fid=%@&uid=%@&enc=%@&dwcode=%@`（strings 3e31e8f）
  - `…/pptSign/gotasksign?appType=15&courseId=%@&classId=%@&puid=%@&source=%@`（3e33785）
  - `/api/apps/punch/notice/config/find?fid=%@&uid=%@&datetime=%@&sign=%@&enc=%@`（3e47bdd）
  - 三方 SDK 回调模板 `os_ver=%@&sdk_ver=%@&boundid=%@&app_ver=%@&packagename=%@`（3f787fd，QQ 互联等）
- GET 编码：AFHTTPRequestSerializer 标准 percent-encoding（AFN 内置）；POST 默认同为 form-urlencoded，multipart 由 `constructingBodyWithBlock` 显式启用。
- **安全 GET 变体**（`CourseApi asyncSecurityGetWithAPIStr:parameters:complete:`，0x101042d70）多做的事：
  1. `getUrlParameters` 把 URL 上已有 query 拆回字典；
  2. 并入 `cxcid = [BaseUserConfigInfo getSecurityCidStr]`（用户登录信息 `cxsecInfo` 字典的 `cid` 键，0x1002ee1fc/0x1002ee11c）与 `cxtime = [NSDate timeStampString]`；
  3. 再并入调用方 parameters；
  4. `cxsign = [CXNetSecManager cxsignWithGetFormInfo:postFormInfo:]`（0x100f5c330）：**全部参数按 key 字典序升序，逐项拼接 `key+value`（value 为空串只拼 key），末尾接用户密钥 `sc`（`cxsecInfo.sc`，0x1002ee248），整体 MD5**；
  5. URL 去掉 `?` 后的原始 query，cxsign 放**请求头**（`{cxsign:…}` 作 headerParameters），参数字典走 GET query；超时 10s、响应 JSON。
- **学伴（XueBan）模块签名器**：`-[NSString getParamStringWithParams:token:tokenKey:]`（0x102061cf0）——params + `token` + `_time`（时间戳）+ `_c_0_`（每次新 UUID）拼 query，末尾 `inf_enc = MD5(query串 + "&DESKey=" + tokenKey)`；配套 `-[NSString addParams:token:tokenKey:]`（0x102061b60）与 XueBanApi/XueBanUtils 的 `getParamStringWithParams:`（0x101c0df5c/0x101d70db8）。
- XueBan 的 BaseApi 层另有 `getApiUrl:params:useToken:`（0x10004d938）封装 token 附加（w3 导出）。

---

## 3. Cookie 管理

### 3.1 存储：NSHTTPCookieStorage 直用

`CXHttpRequest` 未设置任何 `HTTPCookieStorage` 自定义、AFN 默认取 `[NSHTTPCookieStorage sharedHTTPCookieStorage]`——**单一系统 jar，无自管 per-host jar**。验证登录态的实现也直接读它：

- `-[UserLoginManager checkNSHTTPLoginCookiesComplete:]`（0x10013b188）：`[NSHTTPCookieStorage sharedHTTPCookieStorage] cookiesForURL: https://sso.chaoxing.com`，逐 cookie 检查名称（含 **`KI4SO_SERVER_EC`**，SSO 会话 cookie），并把 cookie 组装成 `name=value; domain=%@; path=%@; expires=%@; secure=true` 形态（domain 取 `.chaoxing.com`）用于后续写往别处。

### 3.2 跨域同步：服务端下发，客户端只发请求

- `+[UserAuthorityActions passportCookieWriteToOtherDomainWithComplete:]`（0x101039238）：GET
  `https://passport2.chaoxing.com/api/otherdomaincookie?domain=https://passport2.newvar.com&backurl=https://agent.newvar.com`
  （header=0、reqType=0、respType=2、超时 10s）——让 passport 服务端对 **newvar.com（超星旧域"新维"）** Set-Cookie；完成回调里继续后续动作（block sub_101039344/sub_1010393E0）。
- 同族端点（见 01 报告 §2.1）：`passport2-api /api/cookie`、`/api/cookies`（免登跳转时写目标域 cookie）。
- 登录时 `+[CourseApi writeNomalLoginCookieComplete:]` / `writeMirrorLoginCookieComplete:]`（0x1010428b4/0x1010426c4）：正常域 + 镜像域（xuexitong）双写登录 cookie。

### 3.3 WKWebView 注入

- `-[UserLoginManager checkWKWebLogInCookiesInCookieStore:Complete:]`（0x10013b5ec）：对传入的 `WKHTTPCookieStore` `getAllCookies:`（block sub_10013B670），同样按 `.chaoxing.com` + `KI4SO_SERVER_EC` 判登录态——即 **WKWebView 有独立 cookie store，需要显式核对**。
- `CXBrowserHostCookie`（0x1017d6e10–0x1017d73xx）：`cookieJavaScriptArray`（0x1017d6fdc）把 NSHTTPCookieStorage 的 cookie 转成 `document.cookie` 可用的 JS 数组（Set-Cookie 文本：`%@=%@; domain=%@; path=%@; expires=%@; secure=true`），`clearAllWkBrowserCookies`（0x1017d6e80）清 WK 侧，`loginCookieHasBeenSynced` 标志（0x1017d732c/0x1017d7338）避免重复同步，`sharedPoolManager`（0x1017d6e10）持有 WKWebsiteDataStore 池。

### 3.4 必管 cookie 域清单（证据汇总）

| 域 | cookie | 证据 |
|---|---|---|
| `.chaoxing.com`（含 sso./passport2./mooc1-api. 等子域，SSO 会话核心） | `KI4SO_SERVER_EC` + 其余 sso cookie | 0x10013b188 / sub_10013B670（CFSTR(".chaoxing.com")、CFSTR("KI4SO_SERVER_EC")） |
| `.xuexitong.com` 镜像域 | 同登录 cookie（writeMirrorLoginCookie + 域名改写机制，01 报告 §1） | 0x1010426c4；URLDomainPolicyCheck 0x1019dd238 |
| `passport2.newvar.com` / `agent.newvar.com` | 跨域下发 | 0x101039238 硬编码 URL |
| WKWebView 进程 | NSHTTPCookieStorage → WKHTTPCookieStore + JS 注入双通道 | §3.3 |

---

## 4. CXNetSecManager 深挖（0x100f5a0a4–0x100f5c764，单例）

### 4.1 状态与字段

`secStatus`（核心状态）、`netErrorCode`、`secDomain`、`secPublicKey`、`isRunning`、`isRandomChecking`、`updateConfigDone`、`checkCount`（getter/setter 0x100f5c6e4–0x100f5c75c）。状态值已证实的：**1=授权通过**（sub_100F5A89C 判 `a2==1` 才给 signToken）、**4=配置拉取失败**（sub_100F5B074 失败分支 setSecStatus:4）、**6=公钥缺失/解析失败**（checkForCustomValidation LABEL_36）、**7=探测请求网络错误**（sub_100F5B4D4）。

### 4.2 授权/检查流程（完整链）

```
authorizeSignForDomin:scheme:withInfo:complete:（0x100f5a508，JS 桥/H5 发起）
  ├─ 顺手 GET https://mooc1-api.chaoxing.com/mooc_3e25960a79dbc.txt（探针/保活，结果不等待）
  ├─ scheme != https → 立即 complete(0, {typeFlag, signToken:"", checkCount, result})
  └─ scheme == https 且 withInfo 非空 dict
       └─ checkStatusForDomin:complete:（0x100f5a28c）
            ├─ setIsRunning:YES；randomCheckEventWithDomain:（见下）
            ├─ secStatus 已有值 → 直接 complete(secStatus)
            └─ 未有值：readLocalSecConfigWithDomain:".chaoxing.com"（0x100f5c160，读 NSUserDefaults
            │   CX_SEC_INFO_<domain> 恢复上次配置）
            └─ checkSecPolicyForDomain:complete:（0x100f5b37c）
                 ├─ 裸 NSURLSession（delegate=self）GET https://<domain>/mooc-ans/hello.html
                 ├─ URLSession:task:didReceiveChallenge:（0x100f5bb0c）：
                 │    serverTrust → checkForCustomValidation:（0x100f5bc40）：
                 │      把 secPublicKey 的 PEM（"-----BEGIN RSA PUBLIC KEY-----" /
                 │      "-----BEGIN PUBLIC KEY-----"）base64 解出 → SecKeyCreateWithData(RSA,2048)
                 │      → 用该公钥做信任链自定义校验（服务器下发的动态 pinning）；
                 │      无公钥/解析失败 → 6。结果写 secStatus。
                 │    disposition：serverTrust→2(默认处理) / 其他→1 —— 探测请求本身不被 pin 阻断
                 └─ 完成块 sub_100F5B4D4：error.code != -999（取消）→ secStatus=7、netErrorCode=code
                     否则 netErrorCode=0；再 dispatch 主线程 sub_100F5B644 续走
       （回包后 sub_100F5A89C）：secStatus==1 → complete(1, {typeFlag, cxcid, cxtime,
            paramToken(=withInfo+cxcid+cxtime), signToken, extraInfo, checkCount, result})
            否则 complete(secStatus, {…, signToken:""})
```

配置下发（pin 公钥从哪来）：

- `secConfigFromServerDomain:complete:`（0x100f5aec0）：GET `https://<domain>/examApi/domainConfig?domain=<domain>&t=<时间戳>&enc=<…>`，其中 enc 的构造混入盐串 **`q@Mx1mUm3P#p9u(*&^`**（CFSTR 内嵌）。
- 回包块 sub_100F5B074：`status==1` 且 `data[0]` 含 `secDomain`+`secPublicKey` → 写 `setSecDomain:/setSecPublicKey:` 并持久化 NSUserDefaults **`CX_SEC_INFO_<secDomain>`**；任何失败 → `secStatus=4`。
- `updateSecConfigForDomain:`/`updateSecRetryEventConfigForDomain:`（0x100f5ac48/0x100f5ad84）为周期刷新入口。
- `randomCheckEventWithDomain:`（0x100f5b690）：首次调用后 `arc4random_uniform(10)+20` 秒（20–30s）在主队列触发一次复查（sub_100F5B764），`isRandomChecking` 防重入——**随机延迟复查是其风控节奏的一部分**。
- `extraInfoWithCXNetSecStatus:`（0x100f5abb0）：返回 `{code: netErrorCode}`（塞进 authorizeSign 回包的 extraInfo）。
- `resetManagerConfig`（0x100f5a1e4）重置全部状态（登出/切号用）。

### 4.3 与 CXSecuritySDK 的关系

- CXNetSecManager 是**主二进制内的会话级风控/防中间人组件**（探活 + 动态 pinning + 授权握手），cxsign 用 MD5（对称可复刻）。
- CXSecuritySDK（独立 framework）负责 UA 生成、设备指纹 RSA-1024 加密、**jsSignWithParameters**（内嵌 RSA 私钥签名，任何拿到 App 的人可伪造，见 02 报告 §4.2）。二者分工：NetSecManager 管"这个域可不可信 + 给 H5 一份带 signToken 的授权数据"；CXSecurityUtils 管"JS 桥调用的参数签名"。authorizeSign 回包里的 `typeFlag/signToken/paramToken` 正是 H5 侧 sec 校验 JS 需要的握手字段（与社区记载的 H5 `window.jsSign` 链路配套）。`authorizeSignForDomin:` 的直接调用方不在已导出函数集内（JS 桥 handler），此点未闭环，待后续 JS 桥分析补证。

### 4.4 asyncSecurityGet 与普通 asyncGet 的差异（逐项）

| 维度 | 普通 asyncGetWithAPIStr:（0x101041970） | 安全版 asyncSecurityGetWithAPIStr:（0x101042d70） |
|---|---|---|
| URL query | 原样保留 | 拆回参数字典、URL 去掉 query |
| 附加参数 | 无 | `cxcid`（用户 cxsecInfo.cid）+ `cxtime`（时间戳） |
| 签名 | 无 | `cxsign` 头 = MD5(字典序 key+value 连接 + cxsecInfo.sc) |
| 超时 | 20s | 10s |
| serializer | (0 HTTP, 1 JSON) | (0 HTTP, 1 JSON) 相同 |

---

## 5. 风控面

- **detect.chaoxing.com**（strings 证据，调用方函数未进导出集）：
  - `https://detect.chaoxing.com/api/mobile-version?uid=%@&view=json`（3e999bf）——App 版本门禁配置；
  - `https://detect.chaoxing.com/api/monitor-version?uid=%@&version=%@&view=json`（3e999ff）——监控/埋点 SDK 版本配置；
  - `https://detect.chaoxing.com/api/detect/devices`（3ebe60c）、`/api/detect/device_list`（3ebe68b）——设备清单（多设备/风险设备核查）。
- **9010 / antispider**：二进制与 objc-dump 全文 grep **无任何命中**（"9010" 命中均为无关十六进制/Unicode 码位）。结论：**iOS 原生侧没有 antispiderShowVerify/9010 验证码流程**；社区记载的该流程在 H5 页面内（WebView 里的 JS 处理），原生网络栈不感知。滑块/二次校验走的是 passport2 `/secVerifyLogin/*` 端点族（01 报告 §2.1），属登录域而非请求域。
- **错误码映射与重试**：CXHttpRequest 不做错误码翻译与自动重试；失败回调里唯一统一动作是全局 `ReportErrorBlock`（上报 method/URL/UA/error，sub_1019DA6AC）。CXNetSecManager 的 netErrorCode 仅记录探测请求的 NSError.code。**复刻时不要发明"学习通式自动重试"——它没有**；请求级 single-flight 由 CXAsyncRequestThrottle 承担（§1）。

---

## 6. 最小集成蓝本（给本 App 自研 CookieClient 复刻用）

前提：本 App 已有 per-host cookie jar + 手动重定向（≤10 跳）。若目标是"以学习通客户端身份访问超星服务"，最小集合如下：

1. **必带 headers**：
   - `User-Agent`：学习通格式（02 报告 §1 的 `(schild:md5) (device:机型) …` 可直接复刻；最起码要有 `Dalvik/… (schild:…)` 风格前缀——UA 由服务器侧风控消费）；
   - `Accept-Language: <语言>-CN;q=1`（App 内语言与系统不一致时）；
   - 安全端点（考试/防作弊相关，服务端校验 cxsign 的那些）加 `cxsign` 头（§2.2 算法）。
2. **必注参数**：无中央注入器——每端点显式带 `uid`、`fid`、`puid`、`vc3`（登录响应字段，逐端点拼）；安全 GET 附 `cxcid`+`cxtime`；学伴模块端点附 `token/_time/_c_0_/inf_enc`。GET/POST 均 form-urlencoded。
3. **必管 cookie 域**：`.chaoxing.com`（`KI4SO_SERVER_EC` 等 SSO cookie，jar 按 host 收敛即可）；镜像 `.xuexitong.com`（域名改写场景，见 4）；跨域动作直接请求 `passport2.chaoxing.com/api/otherdomaincookie?domain=<目标>&backurl=<回跳>` 让服务端 Set-Cookie，**客户端不要自己伪造他域 cookie**；若嵌 WKWebView 需双通道同步（WKHTTPCookieStore + document.cookie JS 注入）。
4. **安全通道调用时机**（按学习通顺序）：
   - 登录后/首次访问安全域前：GET `https://<domain>/mooc-ans/hello.html` 探活 → GET `/examApi/domainConfig?domain=&t=&enc=`（盐 `q@Mx1mUm3P#p9u(*&^`）取 pin 公钥，本地持久化（`CX_SEC_INFO_<domain>` 键语义）；
   - H5 授权握手（authorizeSign）时：探针 `mooc_3e25960a79dbc.txt` + 上述状态组装 `{cxcid, cxtime, paramToken, signToken, extraInfo, checkCount}`；
   - 之后 20–30s 随机延迟复查一次；
   - 本 App 若只做服务端 API（不嵌 H5），可整段省略 NetSec，仅保留 cxsign 签名头。
5. **工程形态**：每请求独立会话 + 完成即销毁（学习通如此，连接复用非必需）；single-flight 合并同 id 并发请求；无自动重试、失败统一上报；默认超时 20s（安全/cookie 操作 10s）。

---

## 附：本文引用的导出文件索引

- 共享 `/tmp/xxt/report/ida-export/`：CXHttpRequest 全方法（1019d9*/1019da*/1019db*/1019dc*/1019dd2*）、CXNetSecManager 全方法（100f5a*–100f5c7*）、CXAsyncRequest/Store（10050f*–1005104*）、UserLoginManager cookie 检查（10013b188/10013b5ec）、UserAuthorityActions/CourseApi（101039238/1010426c4/1010428b4/101042d70）。
- 本人 `/tmp/xxt/report/w8-reqblocks/`：CXAsyncRequestThrottle 全方法（1005105*–100510ae0）、CXHttpRequest init/success/failure 块（1019d9a80/1019da678/1019da6ac）、syncGet 块（1019dbdd4/1019dbef4）。
- `/tmp/xxt/report/w8-netsec-blocks/`：authorizeSign 回包块（100f5a89c）、domainConfig 回包块（100f5b074）、hello.html 探测块（100f5b4d4/100f5a3e0）。
- `/tmp/xxt/report/w8-net2/`：CourseApi 普通/安全 GET（101041970/101041430）、BaseUserConfigInfo getSecurityInfo/CidStr/SecStr（1002ee11c/1002ee1fc/1002ee248）、passportCookieWriteToOtherDomain（101039238）、CXBrowserHostCookie（1017d6e10–1017d7338）、NetSec 复查/本地配置块（100f5b644/100f5b764/100f5c160/100f5ac48/100f5ad84）。
- `/tmp/xxt/report/w8-net3/`：WK cookie 检查块（10013b670）、GET success 块（1019da678）。
