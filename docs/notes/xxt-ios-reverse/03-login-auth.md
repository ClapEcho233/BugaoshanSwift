# 03 · 登录与会话链路（学习通 iOS 7.0.1 / ChaoXingStudy arm64 砸壳）

> 静态分析，未向 chaoxing 发任何请求。对象：`/tmp/xxt/Payload/ChaoXingStudy.app/ChaoXingStudy`。
> 证据来源：IDA Pro 9.1 headless（专属库 `/tmp/xxt/ida-w3/ChaoXingStudy.i64`，定向导出脚本 `/tmp/xxt/ida-w3/xt.py` + `/tmp/xxt/ida-w3/xref.py`，产物在 `/tmp/xxt/report/w3-*/`）、`/tmp/xxt/objc-dump.txt`、`/tmp/xxt/xxt-strings.txt`、共享导出 `/tmp/xxt/report/ida-export/`、CXSecuritySDK 全量导出 `/tmp/xxt/report/cxsec-export/`。
> 常量字符串定位方法：`xxt-strings.txt` 偏移 + 0x100000000 = vmaddr；CFSTR 对象经 `__DATA_CONST.__cfstring`（chained-fixup 编码 `0x2<<48 | (vmaddr-0x100000000)`）扫描定位后再做 IDA xref；短于 4 字符的 C 字符串 `strings -a` 不收录，需直接读文件字节。

## 0. 结论速览

| 问题 | 结论 |
|---|---|
| iOS 原生密码登录端点 | `GET https://passport2-api.chaoxing.com/v11/loginregister`（与 Android 同端点，但参数方案不同） |
| 密码是否加密 | **是**。`{"uname":…,"code":…}` 整体 JSON → **AES-128-ECB + PKCS7** → Base64 → `logininfo` 参数；key = **`z4ok6lu^oWp4_AES`**（16 字节硬编码，无 IV——ECB） |
| `/v5/login` | **只是 WebView 页面 URL**（绑定页），不是原生 API（与社区基线 agent 的修正一致） |
| 登录是几步 | 两步：① `v11/loginregister`（凭据）→ 回 `{status,type,url}`；② 对返回的 `url` POST `data=<RSA(设备指纹)>` 换会话（`UserAuthorityActions loginWithUrl:`） |
| 凭据存哪 | 密码 = Keychain（service `CXChaoXingService`，**DES-ECB key "this is Secret" 前 8 字节** 加密后存）；用户信息 = SQLite `user_infor`；多账号记录 = SQLite + Keychain access group |
| 会话载体 | `.chaoxing.com` 域 Cookie（`NSHTTPCookieStorage` 共享 jar，含 `KI4SO_SERVER_EC`），**非 token** |
| 静默续登录 | `POST sso.chaoxing.com/apis/login/userLogin.do`，只带 `data=RSA(clientInfo)`（设备指纹，**不带密码**） |

---

## 1. 登录序列（文字版序列图）

### 1.1 手动密码登录（主链路）

```
用户输入 uname/pswd
  └─ UserLoginViewController checkLogin                     @0x1016ca934
       隐私弹窗→协议勾选(btnSelect)→非空校验
  └─ UserLoginViewController goLoginPassport                @0x1016c9764
       ① uname = textName.trim + 去 \p{Cf} 不可见字符
       ② pswd = textPswd.trim
       ③ json = mj_JSONString({"uname":U, "code":P})
       ④ logininfo = Base64( AES128-ECB-PKCS7( json.utf8, key="z4ok6lu^oWp4_AES" ) )
       ⑤ GET passport2-api.chaoxing.com/v11/loginregister
            json=cx_xxt_passport & roleSelect=true & entype=i
            & logininfo=<④> & loginType=1|2 [& countrycode=+86]
            (useTokenPolicy=0 → 不带 inf_enc 签名)
  ← 服务端回 JSON {status, type, url|webUrl|bindUrl+ignoreUrl, mes|errorMsg|locked_ip}
  └─ UserLoginViewController callBackLoginWith:             @0x1016d4634
       type==1 → goLogInXueXiTongWithRequestURLStr:(url)    @0x1016c9ad8
       type==2 → TransmitHelper 打开 webUrl（网页补全流程）
       type==3 → 发 UserBindXuehaoLogin 通知（bindUrl/ignoreUrl，绑学号 WebView）
       status==false → loginFailedWithError:(locked_ip?“登录状态异常，请联系客服”:mes?:errorMsg)
  └─ [第二步] UserAuthorityActions loginWithUrl:complete:    @0x101038b9c
       ① clientInfo = BaseAppConfigInfo getClientInfo = CXSecurityUtils encryptClientInfo
          （RSA-1024 公钥加密的设备指纹 JSON，见 §7）
       ② url = url.addParamKey("len", clientInfo.length)
       ③ POST url, form { data: clientInfo }，NSURLSessionTaskPriorityHigh
       ④ 回包按 statusCode==200 + 正文 JSON 处理
  └─ UserInfoParser parseUserInforInString:toUserInfor:errorMessage:  @0x100afa560
       （mj_JSONObject → parseUserInforDictInfo @0x100afa5d8，字段表见 §2.3）
  └─ UserLoginViewController loginEventSucced               @0x1016ca214
       · currentUserInfo.setName/Pswd（内存明文持有）
       · CXKeychainManager savePasswordWithService:account:password:  @0x101130688
         （service="CXChaoXingService", account=uname, password=DES 加密后）
       · mobileLibSqlite dropTable("user_infor") → createTable_User → saveInforOfUser
       · remindApi renewNotification；quitLoginViewWithLoginFlag:1
  └─ （后续 cookie 域同步，见 §5.3）
```

### 1.2 启动静默登录（已授权用户）

```
App 启动 / 登录态失效重试
  └─ LoginRecordsViewController triggerAutoLoginEvent      @0x10004ac64
       下一登录记录有 loginkey？
       ├─ 有 → UserLoginManager triggerReordLoginWithSucced:failed:loginKey:  @0x10013a640
       │        GET passport2-api.chaoxing.com/api/switchlogin?info=<loginkey>&len=<len>
       │        ← {status:1, url} → 同上第二步 loginWithUrl:
       └─ 无 → UserLoginManager triggerAutoLoginWithSucced:failed:           @0x10013ab74
                POST sso.chaoxing.com/apis/login/userLogin.do
                body { data: RSA(clientInfo) }, url 加 ?len=
                （不带任何密码——靠设备指纹 + 残留 .chaoxing.com Cookie）
       失败重试：triggerSilentAutoLoginEvent @0x10013ae00（20s 后 dispatch_after 再来一次）
  变体端点（同为 loginWithUrl: 的薄包装，见 UserAuthorityActions）：
       · reLoginComplete:     → userLogin4Uname.do   @0x101039228
       · renewalLoginComplete: → userLogin4Uname.do  @0x101038fcc
       · autoLoginComplete:    → userLogin.do        @0x101038fbc
```

### 1.3 登录态判定（无独立"查 token"接口）

- `-[UserLoginManager checkNSHTTPLoginCookiesComplete:]` @0x10013b188：读 `NSHTTPCookieStorage` 中 `https://sso.chaoxing.com` 的 cookie，只认 `domain == ".chaoxing.com"` 的项，拼成 `name=value; domain=…; path=…; expires=…; secure` 文本（供 WebView 注入用）；有效性判据 = **存在 `KI4SO_SERVER_EC` 且 value.length < 201**。
- WKWebView 侧另有 `checkWKWebLogInCookiesInCookieStore:Complete:`（同名 cookie 在 WKHTTPCookieStore 中的核对）。

---

## 2. 原生登录端点与参数表

### 2.1 `GET /v11/loginregister`（密码/短信验证码登录，第一步）

构造函数：`-[UserLoginViewController goLoginPassport]` @ 0x1016c9764（伪代码见 `/tmp/xxt/report/w3-loginvc/1016c9764_-_UserLoginViewController_goLoginPassport_.c`）。

| 参数 | 值 | 来源/说明 |
|---|---|---|
| `json` | `cx_xxt_passport` | 固定字面量（要求 JSON 回包） |
| `roleSelect` | `true` | 固定 |
| `entype` | `i` | 常量对象 `off_10440E058`（`__objc_intobj` 常量区，payload 为指向 `__cstring+0x3e2bd96` 的 1 字符串 `"i"`）。语义推断 = 加密类型标记（服务端按它识别 logininfo 的加密方案） |
| `logininfo` | Base64(AES(json)) | 见 §2.2。明文 JSON = `{"uname":"<账号>","code":"<密码或短信码>"}`（mj_JSONString，键序如此） |
| `loginType` | `1` / `2` | `loginMode∈{1,4}`→1（账号/手机号+密码）；`loginMode==2`→2（手机号+短信验证码，`phoneCodeLogin` @0x1016cbf1c push 新页设 loginMode=2） |
| `countrycode` | 如 `+86` | 仅 loginType=2 时附加（`-[UserLoginViewController countryNumber]`） |

- **签名**：`+[BaseApi httpGetUrl:params:useTokenPolicy:complete:]` 此处 `useTokenPolicy=0` → 不加 `token/_time/_c_0_`，**无 `inf_enc`**（inf_enc 见 §8，普通 API 默认才带）。
- **方法**：GET（参数进 query，AFNetworking AFHTTPRequestSerializer）。
- 对照社区基线 A.1.2：Android 同端点但**明文** `code`/`uname` 独立参数；iOS 7.0.1 是**整体加密 logininfo** 方案，两者不互通（服务端应兼容两种，entype 区分）。

### 2.2 密码加密可复刻公式（核心交付）

```
plain  = {"uname":"< trimmed 账号 >","code":"< trimmed 密码 >"}   // mj_JSONString
key    = "z4ok6lu^oWp4_AES"                                       // 16 字节 ASCII，无 IV
cipher = AES-128-ECB(plain.UTF8, key, PKCS7Padding)
logininfo = Base64(cipher)                                        // base64EncodedStringWithOptions:0
```

证据链：
1. key 字符串 @ `__cstring` 0x103EBFDC6（strings 偏移 0x3ebfdc6），CFSTR 对象 0x104367A40，紧邻 v11/loginregister URL（0x3ebfe0d）。
2. `-[NSData aesEncryptedDataWithKey:]` @ 0x1020574b8 → `aesEncryptedDataWithKey:iv:` @0x1020574c8（iv 传 0）→ `-[NSData AES128Operation:key:iv:]` @ 0x1020574e8：

```c
objc_msgSend(key, "getCString:maxLength:encoding:", keybuf, 17, 4);  // NSUTF8StringEncoding
if (iv) objc_msgSend(iv, "getCString:maxLength:encoding:", ivbuf, 17, 4);
CCCrypt(op, 0 /*kCCAlgorithmAES*/, 3 /*kCCOptionPKCS7Padding|kCCOptionECBMode*/,
        keybuf, 0x10, ivbuf, self.bytes, self.length, out, len+16, &outLen);
```

   options=3 = PKCS7(0x01)|ECB(0x02)，key 长度 16 → **AES-128-ECB-PKCS7，IV 字段被 ECB 模式忽略**。
3. 同一 NSData 分类还有 `aesEncryptBase64WithKey:`（hex 变体）等，登录用的是「裸加密 + 手动 base64」组合，**不是** hex 变体。

### 2.3 第二步响应字段表（`parseUserInforDictInfo` @ 0x100afa5d8）

回包 = JSON（正文，"htmlValue" 只是历史命名）：

```
{ "result": 1,                      // 1=成功；否则读 errorCode/errorMsg
  "msg": {
    "uid":            → uuid（用户 id）
    "puid":           → passportId（主账号 id，mooc 域常用）
    "fid":            → ppFidStr（学校/单位 id）
    "dxfid":          → dxFidStr（大学城 fid？）
    "uname"           → name / fanyaName（登录名，非空才写）
    "switchInfo"      → loginkey（★ 多账号切换凭据，见 §6）
    "openid4|openid4fid|openid4dxfid"  → 三方 openid 组
    "clientId"        → CXSecurityUtils decryptClientInfo: → cxsecInfo（服务端下发的风控配置）
    "type"→acType, "loginId", "rights"→rightId, "industry", "boundaccount",
    "rosterrights", "copyRight"→userLevel, "inputfid", "isCertify",
    "needIntruction", "needInputCode", "name"(realName), "roleid", "nick",
    "phone", "studentcode", "email", "sex", "pic"(头像), "dept", "schoolname",
    "privacyPolicyVersion", "rights", "copyRight",
    "unitConfigInfo"/"unitConfigInfos"（多单位配置）, "specialDomains",
    "accountInfo": { "imAccount": {"username","password"} }（环信 IM 账号）,
    "controlinfo", "userConfig"
  },
  "errorCode": -5 → msg 为 dictErrorConfig（特例配置下发）,
  "errorMsg": "..." }
```

第一步响应字段（`callBackLoginWith:`）：`status`(bool)、`type`(1/2/3)、`url`/`webUrl`/`bindUrl`+`ignoreUrl`、`mes`/`errorMsg`、`locked_ip`。

---

## 3. 验证码流程

### 3.1 短信验证码（`sendcaptcha`）

`-[UserLoginViewController sendPswdToPhone]` @ 0x1016cafc0（语音版 `sendVoiceCodeToPhone` @ 0x1016cfa30 同族，`PhoneNumberViewController`/`EditUserInfoViewController` 亦复用该端点）：

```
GET https://passport2-api.chaoxing.com/api/sendcaptcha
    time  = <NSDate timeStampString>          // unix 秒字符串
    to    = <手机号>
    enc   = MD5( to + "jsDyctOCnay7uotq" + time )     // ★ 硬编码盐
    [countrycode = <+86>]                     // loginMode==2 时
```

伪代码摘录（`/tmp/xxt/report/w3-loginvc/1016cafc0_-_UserLoginViewController_sendPswdToPhone_.c`）：

```c
v13 = [NSString stringWithFormat:@"%@jsDyctOCnay7uotq%@", 手机号, 时间戳];
v14 = [v13 md5String];
… setNoNilObject:forKey: 时间戳→"time", 手机号→"to", v14→"enc" …
+[BaseApi httpGetUrl:params:useTokenPolicy:complete:](…/api/sendcaptcha, dict, 0, …)
```

收到短信后验证码作为 `code` 进 `logininfo`（loginType=2），即 `{"uname":"手机号","code":"短信码"}` 同样 AES 加密。

### 3.2 图形验证码

原生密码登录链路（goLoginPassport → v11/loginregister）**未发现**图形验证码参数（无 `validate`/`numcode` 类字段）。风控需要人工介入时服务端走 `type:2 webUrl`（跳网页补全）或 secVerify（一键登录）通道。Web 端 fanyalogin 的 `validate` 参数在原生链路未见（未逐条排除 register 找回密码页，标待深挖）。

### 3.3 一键登录 / 运营商认证（secVerify）

`LoginApi` 仅 3 个方法，全是这条链（导出 `/tmp/xxt/report/w3-loginapi/`）：

| 方法 | 地址 | 端点 |
|---|---|---|
| `+[LoginApi quickVerifyConfigWith:]` | 0x101992794 | GET `passport2.chaoxing.com/secVerifyLogin/getSecVerifyConfig` |
| `+[LoginApi quickVerifyRegisterWith:completion:]` | 0x101992840 | POST `…/secVerifyLogin/register`（参数表附加 `clientIp = FriendsManager getIPAddress`） |
| `+[LoginApi quickVerifyLoginWith:completion:]` | 0x101992960 | POST `…/secVerifyLogin/login`（同上附加 clientIp） |

UI 为 `SecVerifyViewController`（`-[UserLoginViewController quickVerifyWith:]` @0x1016d419c 推入），成功后 operator ∈ {CTCC,CMCC,CUCC} 走 `AppPrivacyManager privacyInfoForDeviceInfoWithOperator:` 存运营商授权信息（sub_1016C9BA4 中）。

---

## 4. 凭据与 cookie 存储（清单）

| 内容 | 位置 | 键/表 | 加密 | 证据 |
|---|---|---|---|---|
| 登录密码 | **Keychain**（SAMKeychain） | service=`CXChaoXingService`，account=uname | **DES-ECB-PKCS7-hex，key="this is Secret" 前 8 字节（"this is "）** | `loginEventSucced` @0x1016ca214 调 `+[CXKeychainManager savePasswordWithService:account:password:]` @0x101130688；service 名在 `viewDidLoad` @0x1016c91bc `setChainService:"CXChaoXingService"` |
| 用户全量信息 | SQLite | 表 `user_infor`（每次登录 drop+rebuild） | 无（本地库） | `mobileLibSqlite dropTable:/createTable_User/saveInforOfUser:`（loginEventSucced） |
| 最近一次输入的账号 | UserDefaults | `LAST_LOGIN_FLAG_CLIENT` = {name: uname, pswd: ""}（密码恒空串） | 无 | `saveInputLoginInfo` @0x1016ca80c |
| 多账号登录记录 | SQLite + Keychain | SQLite `saveInforOfRecord`；Keychain account=`cxloginkey`（值 JSON {puid, realName, loginkey, avatarURLStr}），access group=`4V79KUV34U.com.chaoxingKeychain.group.login`（发布版；开发版 `LTAW2ZHCAA.…`） | 无（kSecAttrAccessibleWhenUnlocked） | `LoginRecordManager` @0x1005185c8/0x100518350/0x100518a34 |
| 会话 | **Cookie（非 token）** | `NSHTTPCookieStorage` 共享 jar，域 `.chaoxing.com`（sso.chaoxing.com 下发，含 `KI4SO_SERVER_EC`，value<201 字符） | — | `checkNSHTTPLoginCookiesComplete:` @0x10013b188 |

DES 细节：`+[CXDESEncrypt encryptUseDesByHex:withKey:]` @ 0x10163b008 = `CCCrypt(0, 1 /*DES*/, 3 /*PKCS7|ECB*/, key.UTF8, 8, iv, …)` → hex 输出（`parseByteArrayToHexString`）；读取对称走 `DecryptUseDesWithEncStr:withKey:`（`readPasswordWithService:account:` @0x10113073c）。**注意**：CCCrypt 的 keyLength=8，所以密钥实际只有 `"this is "` 8 字节。

内存态：`BaseUserConfigInfo currentUserInfo` 持有 name/pswd **明文**（`setPswd:`，loginEventSucced），供后续自动登录/改密等使用。

---

## 5. Cookie 域同步与多单位

### 5.1 主域 Cookie 由第二步 POST 直接下发

第二步（loginWithUrl:）的响应 Set-Cookie 写入共享 jar（AFNetworking/NSURLSession 默认行为），域 `.chaoxing.com`。无显式 cookie 解析代码。

### 5.2 `api/cookie` / `api/cookies`（跨子域镜像）

- `+[CourseApi writeNomalLoginCookieComplete:]` @ 0x1010428b4：GET `passport2-api.chaoxing.com/api/cookie`——登录后"补写常规登录 cookie"（passport2-api 域）。
- `+[CloudTokenManager getMirrorCookieWithFid:completion:]` @ 0x101e441c8：GET `passport2-api.chaoxing.com/api/cookies`（云盘 token 域镜像，带 fid）。

### 5.3 `passportCookieWriteToOtherDomainWithComplete:`（唯一"写他域"方法）

`+[UserAuthorityActions passportCookieWriteToOtherDomainWithComplete:]` @ 0x101039238：GET（responseSerializer=2 JSON）：

```
https://passport2.chaoxing.com/api/otherdomaincookie?domain=https://passport2.newvar.com&backurl=https://agent.newvar.com
```

**7.0.1 二进制里只有 newvar.com 一个目标域**（超星关联域名）。调用点为 block `sub_101993974`（其创建函数未定位，标待深挖）。属性 `passportCookieWriteToOtherDomainBlock`（objc-dump 1663273/1663554）供异步回调。

### 5.4 多单位（fid）体系

- `+[FireflyApi asyGetFidsInfoWithParamDict:completion:]` @ 0x1004231b0 → GET `api/getuserfids`（查账号名下全部单位/fid）。
- `+[FireflyApi asyGetUnitInfoListCompletion:]` @ 0x100422eac → GET `api/getunitname?uid=<uid>`（单位名称列表）。
- 绑定新单位：`-[AddUnitViewController goToBindUnit]` @ 0x100f2fd70 打开 **WebView** `passport2-api.chaoxing.com/v11/importcourse`（`?trust=true` 变体亦在串表中）——不是原生 API。
- `api/verifybindstatus`：CFSTR 0x1042fbd20，xref 到 `-[MyLessonResViewController resetTipPanelState]` @ 0x100499c18（绑定状态轮询，具体参数未展开）。

### 5.5 v5/login 与 v6/login 的真实身份（澄清）

- `v5/login?status=openid4&type=2` / `v5/login?status=bind&retainStatus=1`：**WebView 页面 URL**。xref：`-[RootTabbarViewController getLoginNavVcWithLoginID:]` @ 0x100369488（loginID 1→openid4 页、2→bind 页，装进 `CXBrowserViewController`）；`MyLessonResViewController loginBtnBepressed` 亦用 bind 页。
- `v6/login`：机构（组织）账号登录**网页**，`-[ThirdPartyLoginViewController roganizationLogin]` @ 0x10189df28（public_mode=1 时加 query）。

---

## 6. 多账号（switchlogin）语义

- 登录成功时第二步响应 `msg.switchInfo` → `setLoginkey:`（UserInfoParser）→ 存入 LoginRecordModel/SQLite/Keychain。
- 切换账号：`-[UserLoginManager triggerReordLoginWithSucced:failed:loginKey:]` @ 0x10013a640：GET `api/switchlogin?info=<loginkey>`（参数名就是 **info**，值 = loginKey 字符串本身）→ 回 `{status:1, url}` → 复用第二步 loginWithUrl:（block `sub_10013A870`）→ 同一套 UserInfoParser。
- 失败：`setBLogin:0 / setLoginStatus:0`（block `sub_10013AB28`）。
- `fid` 级切换另有 `passport2.chaoxing.com/api/setmainfid`（串表存在，调用点未查）。

---

## 7. 设备指纹与登录的关系（clientInfo）

第二步 POST 的 `data` 参数 = `+[BaseAppConfigInfo getClientInfo]`（@0x101880750）= `+[CXSecurityUtils encryptClientInfo]`（cxsec-export 7538）：

```
json = {device_id: hash(GainUUID), cdid: CXDeviceUDID, platform:"ios",
        app_name: CFBundleName, app_ver, cdtype: 机型, os_name, os_ver,
        os_lang, cpu_ar, resolution, time_stamp: 毫秒}
data = RSA-1024-Encrypt(json, 公钥 "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQC79d8Ot0hCbxxSISC6x8SCwTBspFSzlLKHJUYqoFNu1TSRaw4hEYkOnvEaL1VyoxV6HXcDrzwYvaFZaZaPQPFnfCHZy5dQwxcmifgSHqS+oKXw40Ys4cVIqnU5d90S7EWSRdBglX489jlqVaNcQSkDx2TYmC+DbAq9FV/BU09ISQIDAQAB")
```

- **每个第二步请求（手动登录续接 / userLogin.do / switchlogin / userLogin4Uname.do）都带它**，且 URL 追加 `len=<data.length>`。
- 静默登录（userLogin.do）只靠它 + 残留 cookie，不带密码——即设备信任机制。encryptClientInfo 的逆向细节（UDID 生成等）归设备指纹专题（`docs/notes/xxt-ios-reverse/` 其他篇）。
- 回包中的 `msg.clientId` 经 `decryptClientInfo:` 还原为 cxsecInfo（服务端风控配置回传）。

`detect.chaoxing.com`：串表中未直接出现登录链路引用（风控 SDK 篇覆盖），登录链路唯一指纹载体即上述 clientInfo。

---

## 8. 通用 API 签名 inf_enc（登录链路不带，但集成时其它接口需要）

`+[BaseApi getApiUrl:params:useToken:]` @ 0x10004d938 + `-[NSString getParamStringWithParams:token:tokenKey:]` @ 0x102061cf0：

```
useToken=true（BaseApi 默认）时：
  params += token=4faa8662c59590c6f43ae9fe5b002b42
  params += _time=<unix秒>  params += _c_0_=<NSUUID>
  query = 按 NSDictionary allKeys 顺序拼 k=URLEncode(v)&…（顺序不定！）
  inf_enc = MD5( query + "&DESKey=Z(AfY@XS" )
  最终 URL = base + [?|&] + query + &inf_enc=<md5>
```

登录五端点（v11/loginregister、sendcaptcha、switchlogin、userLogin.do、oauth2/*）全部 useTokenPolicy=0 或绕过 BaseApi → **不带 inf_enc**。

---

## 9. 三方登录（部分完成）

| 通道 | 触发 | 端点 | 参数 | enc |
|---|---|---|---|---|
| 微信 | `-[ThirdPartyLoginViewController wechatLogin]` @0x10189e054 → `WXApiRequestHandler sendBaseAuthRequest`（SendAuthReq scope=`snsapi_userinfo` state=`xxx`） | `GET passport2-api.chaoxing.com/oauth2/weixin/user_info` | token, unionid, fid, refer, version=1 [, status] | `enc=MD5(token + 北京时间戳 + "OPLkMssW15ohKBW")` |
| QQ | `qqLogin` @0x10189e060 → `QQApiManager requestAuth` | `GET …/oauth2/qq/openid` | access_token, expires_in, refresh_token, fid, openid1, unionid, refer, version=1 [, status] | `enc=MD5(access_token + ts + "1BLkMeSWddddtr1hKBW")` |
| 机构 | `roganizationLogin` | v6/login 网页 | — | — |

构造：`-[UserAuthorityActions theWXThridAuthorization:unionid:fid:refer:status:]` @ 0x101039654 / `theThridAuthorization:expires_in:refresh_token:fid:openid1:unionId:refer:status:` @ 0x101039424 → `+[BaseAppConfigInfo getThirdAuthApiURLWithBaseURLString:…]` @ 0x10187f43c（enc = `MD5(tokenStr + BeijingTimeStamp + deskey)`，追加 `&enc=`；参数按字典序拼接、security 分支未 URL 编码）。**未完成**：WX/QQ SDK 回调（onResp）→ 参数取值 → 回包 `{status,type,url}` 后是否复用 callBackLoginWith: 的完整闭环（推断是，token/unionid 来自微信回跳，未逐函数验证）；`v5/login?status=openid4&type=2` 绑定页与 oauth2 的衔接。

---

## 10. 网络层要点（CXHttpRequest）

`-[CXHttpRequest asyncGetWithURLString:headerParameters:…:]` @ 0x1019da1a0：

- 每次请求新建 `AFHTTPSessionManager`；Accept: application/json, text/javascript, text/json, text/plain, **text/html**, audio/x-wav；默认超时 20s（BaseApi 包装默认 15s）；`URLDomainPolicyCheck:` 先行（域白名单校验，未展开）。
- **User-Agent**：请求头未显式给时取 `NSUserDefaults "DefaultNetAgent"`（UA 生成属设备指纹篇）。
- Cookie：默认 session（NSHTTPCookieStorage 共享 jar），无自建 cookie 存储。

---

## 11. 集成到本 App（BugaoshanSwift）的最小序列建议

与 SCU 统一认证（SM2/CAS/单例 CookieClient）的差异：学习通是**账密直登 + 双步握手 + Cookie 会话**，无票据跳转、无独立 token；本 App `CookieClient`（per-host jar + 手动重定向）可直接复用为承载层。

最小登录序列（只做密码登录）：

1. **发送**（HTTPS GET，query）：
   `https://passport2-api.chaoxing.com/v11/loginregister?json=cx_xxt_passport&roleSelect=true&entype=i&logininfo=<Base64(AES-128-ECB-PKCS7("{\"uname\":\"U\",\"code\":\"P\"}", key="z4ok6lu^oWp4_AES"))>&loginType=1`
   - 请求头至少 `User-Agent`（建议参照 DefaultNetAgent 形态；UA 专题定稿后同步）；无需 inf_enc。
   - 预期回包：`{status, type, url|…, mes/errorMsg/locked_ip}`；`locked_ip` 非空 = 风控锁，提示联系客服。
2. **type==1** 时对 `url` 追加 `len=<data.length>` 后 POST form `data=<RSA(clientInfo)>`（公钥见 §7；clientInfo 各字段按 §7 组装——服务端是否严格校验设备字段未实测，最小化可先只带 platform/app_ver/os_ver/time_stamp 试探，**待实测**）。
3. 会话 = 该 POST 响应的 `Set-Cookie`（.chaoxing.com，UID/_uid/fid/_d/vc3/KI4SO_SERVER_EC 一类），存入 CookieClient jar；后续业务请求原样带。
4. 解析正文 JSON `{result:1, msg:{uid,puid,fid,uname,switchInfo,…}}` 落库；`switchInfo`（loginkey）单独保存，可用于日后免密切换。
5. （可选）GET `api/cookie` 补写 passport2-api 域 cookie——若业务只碰 mooc1/i.chaoxing.com 可省。
6. 失效判定：业务接口 302 到登录页 / `checkNSHTTPLoginCookies` 同款判据（.chaoxing.com 域 KI4SO_SERVER_EC 缺失）；重登走 userLogin.do（POST data=clientInfo）——**无需再存密码**（若 clientInfo 校验通过），失败再回落第 1 步。

风险提示：
- v11 iOS 方案（logininfo/entype=i）与社区 Android 明文方案并存，服务端兼容性未知，联调时两种都准备。
- AES key、DES key、sendcaptcha 盐、RSA 公钥、inf_enc token 均为硬编码，随版本可能轮换；集成实现请按本报告地址可回溯。
- 本 App 现有存储约定（Keychain 键名、不落盘策略）与学习通无关，按本 App 规范存凭据即可。

---

## 12. 未完成 / 待深挖

| 项 | 状态 |
|---|---|
| 微信/QQ 回调闭环（onResp → 参数来源 → type 处理是否复用 callBackLoginWith:） | 未完成 |
| `passportCookieWriteToOtherDomainWithComplete:` 的创建调用链（block sub_101993974 的宿主函数） | 未定位 |
| `api/verifybindstatus`、`api/setmainfid`、`api/renew-pwd`、`pwd/getpwdforapp` 的参数 | 只确认端点与调用类，参数未展开 |
| `URLDomainPolicyCheck:` 域白名单实现 | 未展开 |
| 找回密码/注册（v11/register、renew-pwd）链路 | 未分析（非登录主线） |
| loginMode=4（可能是"手机号+密码"变体）的确切 UI 入口 | 推断值，未证实 |
| clientInfo 各字段是否参与服务端设备校验的最小集 | 需真实请求验证（静态无法确定） |

---

## 附：本篇证据文件索引（/tmp/xxt/report/）

- `w3-loginvc/` — UserLoginViewController/LoginHelper/LoginRecordManager 全量（145 函数）
- `w3-userauth/` — UserAuthorityActions 全量（13 函数）
- `w3-userparser/` — UserInfoParser + loginEventSucced
- `w3-aes/` — NSData/NSString AES/DES 分类（73 函数）
- `w3-keychain/`、`w3-des/` — CXKeychainManager、CXDESEncrypt
- `w3-ulm/`、`w3-ulm-blocks/` — UserLoginManager 及其 block
- `w3-loginrecords/` — LoginRecordsViewController（多账号编排）
- `w3-urlxref/`、`w3-selxref/`、`w3-msgxref/`、`w3-v5xref/` — URL/selector xref 产物
- `w3-baseapi/`、`w3-addparams/`、`w3-paramstr/` — inf_enc 签名链
- `w3-thirdauth/`、`w3-3plogin/`、`w3-wxreq/` — 三方登录
- `w3-loginapi/` — LoginApi（secVerify 三件套）
- 共享：`ida-export/`（父会话关键词导出）、`cxsec-export/`（CXSecuritySDK）
