# 创高体育 iOS 5.2.7（CGTY.app）签名与加密静态分析报告

> 分析对象：`/tmp/chingao-ios/Payload/CGTY.app/CGTY`（arm64，27MB，已砸壳，全 strip，纯 ObjC）
> API 根：`https://tyapp.chingo.cn/cgapp`
> 方法：纯静态。工具链：`otool -oV`（objc-dump.txt）、`strings -a -t x`（cgty-strings.txt）、Xcode llvm-objdump 定点反汇编、IDA 导出（ida/CGTY.asm）。
> 地址换算：本二进制 `__TEXT`/`__DATA` 段 fileoff 与 vmaddr 均满足 **vmaddr = 0x100000000 + 文件偏移**，strings 偏移可直接加基址得到 vmaddr；`__cfstring` 结构为 `{isa, flags, char* data, length}`（取 +0x10 指针、+0x18 长度即字符串内容）。
> 本文所有"CF@xxx"字面值均直接从文件按 vmaddr 读出验证，非推测。

---

## 0. 结论速览

| 项 | 结论 |
|---|---|
| 登录密码 | `base64( AES-128-ECB-PKCS7(明文口令, key="6d3121b650e42855") )`，非 MD5、非明文 |
| 请求头 `client` | `base64( AES-128-ECB-PKCS7( ClientInfoModel 的 JSON, key = 登录下发的 secret 前 16 字符，兜底 "1234567890asdfgh" ) )` |
| 请求头 `v1` | 保存运动接口(`/api/l/v6.1/savesports`) = MD5(NSUserDefaults `HEADER_V1_KEY`)；其他接口 = MD5(当前毫秒时间戳字符串)。与 Android 3.0.1 完全同构 |
| 请求头 `sign` | 两条路径：①登录态接口→ `SignUtil`（C++ 混淆签名器，secret 派生）；②匿名接口→ `MD5(key + api + 排序参数串 + 毫秒ts + " " + key)` |
| 上传载荷 | POST 表单字段 `jsonsports = base64( AES-128-ECB-PKCS7( 自拼 JSON 串, key ) )`；key 为写死常量或登录 secret 前 16 位（按上传路径不同） |
| `seg1` | **iOS 5.2.7 中不存在**（strings 全文无 `seg1` 常量、无相关头构造代码）——与 Android 的差异点 |
| token/secret 存储 | NSKeyedArchiver 归档到沙盒 `Documents/AuthModel.arc`（明文落盘，无加密、无 Keychain） |
| imei | `UIDevice.identifierForVendor.UUIDString`，持久化在 **Keychain**（`kSecClassGenericPassword`，service=account="UER_UUID"），形如 UUID，语义与 Android 的“UUID 形态持久化 imei”一致 |
| 传输层 | AFNetworking；POST 体为 `application/x-www-form-urlencoded`（默认 AFHTTPRequestSerializer） |

---

## 1. 加密原语与硬编码密钥

### 1.1 `SecurityUtil`（工具类，全 class 方法）

类块见 objc-dump.txt L186466–L186500（`name 0x10152c3a2 SecurityUtil`）。方法与 imp：

| 方法 | imp | 还原结果 |
|---|---|---|
| `+encodeBase64String:` | 0x1001ee110 | `[GTMBase64 encodeData:]`（标准 Base64，字母表 A–Za–z0–9+/） |
| `+decodeBase64String:` | 0x1001ee190 | `[GTMBase64 decodeData:]` |
| `+encodeBase64Data:` | 0x1001ee210 | `[GTMBase64 encodeData:]` → NSString |
| `+decodeBase64Data:` | 0x1001ee268 | `[GTMBase64 decodeData:]` |
| `+encryptAESData:` | 0x1001ee2c0 | `[str dataUsingEncoding:4]` → `AES256EncryptWithKey:@"6d3121b650e42855"` |
| `+encryptAESDataWithKey:withKey:` | 0x1001ee314 | `(str,key)` → `[str UTF8Data]` → `AES256EncryptWithKey:key` |
| `+decryptAESDataWithCode:` | 0x1001ee384 | 手写 hex 解码 → `AES128DecryptWithKey:@"6d3121b650e42855"` → NSString |
| `+decryptAESStringFromBase64:` | 0x1001ee594 | `[GTMBase64 decodeString:]` → `AES128DecryptWithKey:@"6d3121b650e42855"` |
| `+encryptMD5String:` | 0x1001ee614 | 8 字节尾调，转发 `[str md5Encrypt]`（**全程序无调用者，死代码**） |
| `+decryptUseDES:key:` | 0x1001ee61c | `CCCrypt(kCCDecrypt, kCCAlgorithmDES, 3, keyUTF8, 8, NULL, GTMBase64 解码后的数据, ...)` → DES-ECB-PKCS7（**无调用者，死代码**） |
| `+encryptUseDES:key:` | 0x1001ee770 | 同上加密方向（**无调用者，死代码**） |

证据（`encryptAESData:` @0x1001ee2c0，符号化反汇编）：

```
1001ee2d4  bl  objc_msgSend(dataUsingEncoding:)        ; w2=4 (NSUTF8StringEncoding)
1001ee2e4  adrp x2, 0x101635000
1001ee2e8  add  x2, x2, #0x650        ; =0x101635650  CF@"6d3121b650e42855"
1001ee2ec  bl  objc_msgSend(AES256EncryptWithKey:)
```

`decryptAESDataWithCode:` 中 hex 解码是内联手写循环（`0x1001ee3f0`–`0x1001ee4f0`：逐字符判 `0-9/A-F/a-f`、`高4位<<4|低4位`），说明该 App 中 AES 密文的线上形态为 **hex**（此方法本身无调用者）；实际网络上传用的是 base64（见 §4）。

### 1.2 AES 底层：`-[NSData AES256EncryptWithKey:]` / `AES128DecryptWithKey:`

实现位于 NSData Category（objc-dump.txt L419458–L419465，紧邻 GTMBase64/hex/gzip 等分类方法）：

- `AES256EncryptWithKey:` imp **0x10001d1d0**
- `AES128DecryptWithKey:` imp **0x10001d2d8**

`AES256EncryptWithKey:` 关键序列（0x10001d25c–0x10001d278）：

```
1001d258  add  x3, sp, #0x20      ; keyBuffer (getCString:maxLength:0x21 encoding:4)
1001d25c  mov  w0, #0x0           ; op      = kCCEncrypt
1001d260  mov  w1, #0x0           ; alg     = kCCAlgorithmAES
1001d264  mov  w2, #0x3           ; options = kCCOptionPKCS7Padding|kCCOptionECBMode
1001d268  mov  w4, #0x10          ; keyLength = 16 字节（kCCKeySizeAES128！）
1001d26c  mov  x5, #0x0           ; iv      = NULL（ECB）
1001d274  bl  _CCCrypt
1001d29c  bl  objc_msgSend(dataWithBytesNoCopy:length:)
```

`AES128DecryptWithKey:`（0x1001d38c–0x1001d3a0）：`op=kCCDecrypt(1), alg=AES, options=3, keyLength=16, iv=栈上17字节缓冲（ECB 下被忽略）`。

**结论：名为 "AES256" 实为 AES-128，模式 ECB，填充 PKCS7，密钥=传入字符串的 UTF8 前 16 字节。** 加密输出为原始密文 `NSData`（无编码，由调用方决定 base64/hex）。加密缓冲区 `malloc(len+16)`，成功后 `dataWithBytesNoCopy` 返回。

### 1.3 MD5：`-[NSString/NSData md5String]`

NSData 分类实现 imp **0x100325498**（objc-dump.txt L419344；NSString 分类在 0x10034d218 转发）：

```
1003254dc  bl  _CC_MD5                ; CC_MD5(bytes, len, digest)
100325548  add  x2, x2, #0x8d0        ; CF@"%02x%02x...%02x"（16 组）
100325550  bl  objc_msgSend(stringWithFormat:)
```

即 **MD5 小写 hex（32 字符）**。v1 头即用它。

### 1.4 硬编码密钥/常量清单（均已按 vmaddr 从文件读出验证）

| vmaddr（CFString） | 字面值 | 用途 |
|---|---|---|
| 0x101635650 | `6d3121b650e42855` | SecurityUtil 缺省 AES key（登录口令、QR 码、/api/l/v6/sportMinute/save 载荷等所有 `encryptAESData:`/`decrypt*` 调用点） |
| 0x1016352b0 | `1234567890asdfgh` | client 头/上传 AES key 的兜底值（secret 长度 <17 时） |
| 0x10162e850 | `6d3121b650e42855976d0f70dd2048e4` | 匿名 sign 密钥 A（白名单公开接口） |
| 0x10162e890 | `262b6c001ea05beceb9d560be1dbf14f` | 匿名 sign 密钥 B（其余匿名接口） |
| 0x10162e650 | `azk3t4jrcfm5772t` | `app-key` 头（默认/登录态） |
| 0x10162e870 | `cgsoft` | `app-key` 头（白名单公开接口） |
| 0x10162e5f0 | `sign` | 头名 |
| 0x10162e610 | `timestamp` | 头名 |
| 0x10162e630 | `User-Agent` | 头名 |
| 0x10162e670 | `app-key` | 头名 |
| 0x10162e690 | `cgAuthorization` | 头名（token） |
| 0x10162e6b0 | `imei` | 头名 |
| 0x10162e6d0 | `v1` | 头名 |
| 0x10162e6f0 | `client` | 头名 |
| 0x10162d9b0 | `HEADER_V1_KEY` | NSUserDefaults key（保存运动时的里程字符串） |
| 0x10162e830 | `%@%@%@%@ %@` | 匿名 sign 源串格式 |

注：`6d3121b650e42855976d0f70dd2048e4` 不是 `md5("6d3121b650e42855")`（实测 `e40a6e59b12ea0926c7334a37792aff5`），只是前缀巧合（同一密钥前 16 字符 + 追加 16 字符）。

### 1.5 相关但未启用的能力

- `CCHmac`/`CC_SHA*` 系列 stub 已导入，但业务路径未见 HAMC/SHA 参与请求签名（NSData 分类里有 `hmacMD5StringWithKey:` 等，imp 0x100325f7c 起，无业务调用）。
- `decryptAESDataWithCode:`/`decryptAESStringFromBase64:`/DES 两个方法：全程序无调用者（含 IDA 交叉引用核对），为死代码。

---

## 2. 请求头构造（client / v1 / sign / timestamp / imei / …）

### 2.1 调用链

```
NetManger -postWithRealmNameStr:parameters:... (imp 0x100126ddc)
  └─> +[RequstUtils postWithRealmNameStr:...] (imp 0x100156640)
        ├─ URL = percentEscape( stringWithFormat:@"%@%@?", serverUrl, realmNameStr )
        ├─ responseSerializer = AFJSONResponseSerializer；requestSerializer.setTimeoutInterval、setStringEncoding:NSUTF8
        ├─ if [apiStr rangeOfString:@"/l/"] != NSNotFound   // 需登录接口
        │     +[BaseNetTool setHeadersWithAPiStr:withParams:withSerializer:withSecret:withtToken:] (imp 0x100070894)
        │        （withRequst: 变体 imp 0x100070af4，逻辑相同）
        │  else
        │     +[BaseNetTool setHeadersWithoutToken:...] (imp 0x100070d54)
        └─ AFHTTPSessionManager POST:parameters:headers:progress:success:failure: (imp 0x100214bac)
```

### 2.2 `client` 头 —— `+[NameTool getMyFullName:]`（imp 0x100119cf8）

逐条还原（模型类 = `ClientInfoModel`，objc-dump L75528–L75660，字段 `s/root/t/heap/b/virtualGps`，全 NSString）：

1. `s`：解析主可执行映像 Load Commands：存在 `LC_SEGMENT_64(__RESTRICT)` 且其 sections 中有 `__restrict` → `@"0"`，否则 `@"1"`。
   证据（0x100119d64–0x100119de8）：常量 `__RESTRICT`@0x10146e71c、`__restrict`@0x10146e727，`strcmp` 段名/节名，section 遍历步长 0x50。
2. `root`：`NSFileManager fileExistsAtPath:` 检查越狱路径数组，任一存在 → `@"1"` 否则 `@"0"`：
   - `/Applications/Cydia.app`(0x1016352d0)、`/private/var/lib/apt/`(0x1016352f0)、`/private/var/lib/cydia`(0x101635310)、`/private/var/stash`(0x101635330)
3. `t`：`[NSString getCurrentTimeStamp]`（= `"%ld"` 格式化 `(long)(timeIntervalSince1970×1000.0)`，**毫秒**字符串；imp 0x10006b68c，常量 1000.0@0x100e472b8 已从文件读出验证）。
4. `heap`：常量 `@"0"`（0x100119f80 `setHeap:` x2=0x101629cd0）。
5. `b`：取 `bundleIdentifier`，若命中下列 7 个“学校定制包”之一 → `@"0"`，否则（主包）→ `@"1"`：
   `com.chinahzchingo.huake / .hkty / .xajd / .zdty / com.chingoTest.iphoneClient / .xgdty / .bjwgyty`（0x10011a04c 处 `csel x22, x22, x8, ne`，x8=`@"1"`）。
   代码里还先对 `apiStr` 做了一次 `/api/l/v6.1/savesports` 的 `isEqualToString:`，结果随即被 bundleId 比较覆盖（**死值**，未参与 b）。
6. `virtualGps`：**本方法不赋值**（nil，MJExtension 序列化时省略）。该字段仅存在于模型（FMDB 反作弊检测 `-[FMDBMethod CheckAbnormalityRecord]`/`-[HXHTool timerAction]` 会往 MotionRecord/ClientInfo 模型上设值，但头构造函数每次 new 一个 ClientInfoModel）。
7. `json = [model mj_JSONString]` → 形如 `{"s":"1","root":"0","t":"1699…","heap":"0","b":"1"}`（值全字符串）。
8. `key`：`[[GlobalActiveManger share] authModel].secret`；`length >= 17` 时 `key = [secret substringWithRange:(0,16)]`，否则 `key = @"1234567890asdfgh"`。
9. `client = [SecurityUtil encodeBase64Data:[SecurityUtil encryptAESDataWithKey:json withKey:key]]`

证据（0x10011a0b4–0x10011a124）：

```
10011a0b8  bl  objc_msgSend(length)              ; secret 长度
10011a0bc  cmp x0, #0x11                         ; >= 17 ?
10011a0cc  mov w3, #0x10 ; bl substringWithRange:  ; 取前 16 字符
10011a0e8  add x25, x25, #0x2b0   ; =0x1016352b0  CF@"1234567890asdfgh"  (兜底)
10011a0fc  bl  objc_msgSend(encryptAESDataWithKey:withKey:)
10011a114  bl  objc_msgSend(encodeBase64Data:)
```

> 即 `client = base64( AES-128-ECB-PKCS7( clientJSON, secret[0:16] or "1234567890asdfgh" ) )`。

### 2.3 `v1` 头 —— `+[NameTool getMyNickName:]`（imp 0x100119c48）

```
if ([apiStr isEqualToString:@"/api/l/v6.1/savesports"]) {      ; 0x101635270
    v = [[NSUserDefaults standardUserDefaults] objectForKey:@"HEADER_V1_KEY"];   ; 0x10162d9b0
    if (v == nil) v = @"error";                                 ; 0x101635290
} else {
    v = [NSString getCurrentTimeStamp];                         ; 毫秒字符串
}
return [v md5String];                                           ; CC_MD5 小写 hex
```

`HEADER_V1_KEY` 的写入（上传前）：

- `-[SPRecordDetailVC testHXHToolActionTest]` / `-[IndoorDetailVC testHXHToolActionTest]`（“正在上传运动记录...” 提示后）：`HEADER_V1_KEY = dataModel.odometer`
- `-[HXHTool timerAction]`(0x10014362c)/`-[HXHTool suspendTimer]`/`-[HXHTool createTimer]`：`HEADER_V1_KEY = [NSString stringWithFormat:@"%.2lf", 里程]`

即：**保存运动请求的 v1 = MD5(里程字符串)，其他请求 v1 = MD5(毫秒时间戳字符串)** —— 与 Android 3.0.1 基准一致（Android 为 MD5(里程字符串)/MD5(毫秒)）。

### 2.4 `sign` 头（登录态接口，含 `/l/`）—— `+[SignUtil signWithParams:withApiStr:withSecret:]`（imp 0x1001f2dfc）

ObjC 侧流程：

```
params' = [NSMutableDictionary screeningEmptyValueDictionary:params]   // 剔除空值
sorted  = [NSMutableDictionary getDictionarySorting:params']           // 键排序 → 单键字典数组
concat  = [NSArray newGetArrayConcatenationString:sorted]              // "k1=v1&k2=v2&…&kN=vN"
msg     = [NSString stringWithFormat:@"%@?%@", apiStr, concat]
ret     = sub_100BB7B4C(secretUTF8, msgUTF8, &outBuf)                  // C++ 原生签名器（4MB 输出缓冲）
return  [ret componentsSeparatedByString:@"|"]                         // 恰 4 个字段
```

调用方 `+[BaseNetTool setHeadersWithAPiStr:…]`（0x100070924–0x100070984）取 `[3]` 为 `sign`、`[1]` 为 `timestamp`：

```
100070928  cmp x0, #0x4                    ; 数组必须 4 个元素
100070938  mov w2, #0x3 ; objectAtIndexedSubscript: → header "sign"
10007094c  mov w2, #0x1 ; objectAtIndexedSubscript: → header "timestamp"
```

`C++ sub_100BB7B4C`（0x100bb7b4c–~0x100bb8300，重度混淆）结构要点：

- 时间源 `std::chrono::system_clock::now()`；`SMULH(now, 0x20C49BA5E353F7CF); ASR #7` = `now/1000`，该值同时是输出时间戳字段与 PRNG 种子来源。
- 种子经 **splitmix64** 混合（常量 `0xBF58476D1CE4E5B9`、`0x94D049BB133111EB`，0x100bb7d80–0x100bb7da0）后 `REV64` 字节反转写入 8 字节缓冲。
- 运行时逐字节拼装 32 字节 S 盒（0xAD,0x12,0x5B,0x6D,0x2A,0x23,0xEA,0xB38D,0x436F,0x17E0,0xD847,0x28,0xD2,0xAA,0x5F,0xC5,0x85,0x7A,0xF4,0xAD8D,0x3E30,0x9B,0x69,0x48,0xD0,0xA9…，0x100bb7c44–0x100bb7f90）。
- 内嵌自实现 base64 编解码器（`sub_100BB96FC` 字母表初始化 A–Z a–z 0–9 + '/=/'，调用参数 `0x2B '+'、0x2F '/'、0x3D '='`；`sub_100BB97EC` 为解码器，6bit×4→3byte）。
- 多级流水线（`sub_100BB738C/77FC/7ACC`），含 `qsort`（元素宽 0x18=24 字节，比较器 sub_100BB89C8）与 500(0x1F4) 字节上限的变换，去掉结果前 0x14=20 字节头。
- 输出以 `|` 连接的 4 字段串；secret 全程参与。

**该签名器为自研混淆实现，非标准算法；本报告未逐位复刻其全部变换（见 §7 残留风险）。** `secret` 由登录下发（见 §3.2）。

### 2.5 `sign` 头（匿名接口，不含 `/l/`）—— `+[BaseNetTool setHeadersWithoutToken:…]`（imp 0x100070d54）

```
params' = screeningEmptyValueDictionary(params)
ts      = [NSString stringWithFormat:@"%llu", (uint64)([[NSDate date] timeIntervalSince1970]*1000)]   // 毫秒
sorted  = getDictionarySorting(params')
concat  = [NSArray getArrayConcatenationString:sorted]     // 注意：无 "=" 无 "&"，直接 k1v1k2v2…（与 new 版不同）
if (apiStr ∈ { /api/v2/weather, /api/v2/h5model/list, /api/school, /api/v2/school/detail,
               /api/getRoute, /api/feedback, /api/version, /api/feedback/list,
               /api/v2/phoneset, /api/v3/h5model/detail })
     key = "6d3121b650e42855976d0f70dd2048e4",  appKey = "cgsoft"
else key = "262b6c001ea05beceb9d560be1dbf14f",  appKey = "azk3t4jrcfm5772t"
src = [NSString stringWithFormat:@"%@%@%@%@ %@", key, apiStr, concat, ts, key]
headers["sign"] = [src md5String]
```

变参传递证据（本二进制编译器把 `stringWithFormat:` 的变参全部放栈上，0x100070f2c–0x100070f40）：

```
100070f2c  stp  x22, x8, [sp,#0x18]   ; 第4参=ts, 第5参=key
100070f30  stp  x19, x25, [sp,#0x8]   ; 第2参=apiStr, 第3参=concat
100070f34  str  x8, [sp]              ; 第1参=key(x8=0x10162e850/0x10162e890)
100070f3c  add  x2, x2, #0x830        ; CF@"%@%@%@%@ %@"
100070f40  bl   objc_msgSend(stringWithFormat:)
```

即 **`sign = MD5( key ‖ apiStr ‖ k1v1k2v2… ‖ ts(ms) ‖ " " ‖ key )`**。

随后该函数继续设置：`app-key`、`imei`、`User-Agent`、`timestamp`(=ts 毫秒)、`v1`（同 §2.3）。无 `client`/`cgAuthorization`。

### 2.6 其余头

| 头 | 值 | 证据 |
|---|---|---|
| `timestamp` | 毫秒字符串：登录态取 SignUtil 返回数组[1]；匿名取 `%llu` 毫秒 | 0x100070984 / 0x100070df8 |
| `app-key` | `azk3t4jrcfm5772t`（登录态/默认）或 `cgsoft`（白名单匿名） | 0x10162e650 / 0x10162e870 |
| `cgAuthorization` | `authModel.token`（空 token 传 `@""`） | 0x1000709f8 |
| `imei` | `[GlobalActiveManger share].imei`（IDFV UUID，Keychain 持久化，见 §5） | 0x100070a18 |
| `User-Agent` | `+[NSString getAgent]` = `[NSString stringWithFormat:@"%@/%@(Linux;iPhone %@;iPhone %@)", CFBundleExecutable, "%.1f"×systemVersion, deviceModel, deviceModel]` | imp 0x10006cac8，格式串 0x10162e270 |

---

## 3. 登录与口令处理

### 3.1 登录请求 `POST /api/f/v6/login`（`+[LoginNet requstLoginWithAdminInfo:withSchoolIMSModel:success:failure:]`）

参数构造（`-[LoginVC loginAction]` imp 0x100122fbc → IDA L396900 起）：

```
pwd  = loginTypeInView.passwordTextField.text
enc  = [SecurityUtil encryptAESDataWithKey:pwd withKey:@"6d3121b650e42855"]
b64  = [SecurityUtil encodeBase64Data:enc]
adminInfo = { @"username": aminTextField.text, @"password": b64 }
```

LoginNet 组包（0x10012555x 区段，`cfstr_Username`/`cfstr_Password`）：

```
params = { username, password(=b64), randomCode, provinceCode }
POST serverUrl + "/api/f/v6/login"  (timeout 13s, isUseHttps=YES)
```

**口令 = base64(AES-128-ECB-PKCS7(明文, "6d3121b650e42855"))，非 MD5、非明文。** 因为走 `/f/`（无 `/l/`），头走匿名 sign 路径（key B + azk3t4jrcfm5772t）。

### 3.2 登录响应与 token/secret 派生（success block sub_100137C0C，0x100137c0c）

```
code == 200:
  personInfo = [PersonInfoModel mj_objectWithKeyValues: data.info]
  tok = data.token                                  // 形如 "A.B.C.SECRET.TS"
  parts = [tok componentsSeparatedByString:@"."]
  if parts.count == 5:
      authModel.token     = [parts[0..2] 重组 "%@.%@.%@" 再 percentEscape(NSUTF8)]   // "A.B.C"
      authModel.secret    = [parts[3] stringByAddingPercentEscapesUsingEncoding:4]
      authModel.timestamp = [parts[4] stringByAddingPercentEscapesUsingEncoding:4]
  // parts 索引证据：0x100137d84 取[0]/[1]/[2] 拼 "%@.%@.%@"(0x10162cbf0)，
  //                  0x100137d8c 取[3]→setSecret:，取[4]→setToken:/setTimestamp:
  GlobalActiveManger.personInfo = personInfo; authModel = authModel
  NSUserDefaults: xb/xh
  归档落盘：Documents/PERSON_INFO_PATH<学号>.arc、Documents/AuthModel.arc
```

即服务器把 `secret` 藏在 token 字符串第 4 段下发；客户端拆出后 `secret[0:16]` 用作 client 头与上传载荷的 AES key（兜底 `1234567890asdfgh`）。

### 3.3 修改密码（`-[PersonalChangePasswordVC sureAction:]` imp 0x100112660）

```
oldpassword = base64(AES(oldPwd, "6d3121b650e42855"))   // encryptAESData:
newpassword = base64(AES(newPwd, "6d3121b650e42855"))
username    = NSUserDefaults["xh"]
→ changePasswordWithParams:success:failure:
```

### 3.4 校验登录 `POST /api/l/v6/checklogin`（走 `/l/` 登录态头，secret 取本地归档的 authModel）

---

## 4. 上传载荷加密（运动记录）

### 4.1 载荷明文构造 `+[NetTool getSportDataStr:]`（imp 0x1000ff1c4）

主体格式串（vmaddr 已验证，**键名与 Android 同款驼峰错拼 "modementMode" 保留**）：

- 无 randomPointStr 版（0x101633f10，当 `[model.randomPointStr isEqual:@""]`）：
```
"xh":"%@","sportId":"%@","currentDate":"%@","calorie":"%@","odometer":"%@","avgSpeed":"%@",
"activeTime":"%@","beganPoint":"%@","endPoint":"%@","isValid":"%@","planRouteName":"%@",
"modementMode":"%i","routePolylineBh":"%@","endTime":"%@","beginTime":"%@","routeId":"%@",
"phoneVersion":"%@","alreadyPassPoint":"%@","name":"%@","stepCount":"%i" ,"isValidReason":"%@"
,"pace":%@ ,"avgPace":"%@","lastOdometerTime":"%@" ,"minuteSpeed":%@,"maxSpeedPerHour":"%.2f",
"minSpeedPerHour":"%.2f","stepMinute":"%@","alreadyPassPointResult":"%@","needPassPointCount":"%lu",
"virtualGps":"%i"
```
- 含 randomPointStr 版（0x101633f30）：在 `"needPassPointCount":"%lu"` 后插入 `,"randomPointStr":%@` 再接 `,"virtualGps":"%i"`。

字段来源（0x1000ff634–0x1000ff92c）：
- `xh` = `[GlobalActiveManger share].personInfo.xh`（学号），`name` = `personInfo.xm`（姓名）
- `phoneVersion` = `[NSString stringWithFormat:@"%@,%@,%@|%@", uname.machine(","→"."), "%.1f"×systemVersion, imei, CFBundleShortVersionString]`（格式串 0x101633e50，栈上 4 参 0x1000ff314–0x1000ff328 已核对）
- `alreadyPassPoint`/`alreadyPassPointResult`：`accumulatePassCount` 循环 `"%d;"` 拼接；打点结果 `"pointId:result;"`（`%@:%@;`，0x101633ef0）
- 其余取自运动模型（odometer/avgSpeed/activeTime/beganPoint/endPoint/…/routePolylineBh/stepCount/…）

### 4.2 外壳 `+[NetTool getParStr:isHavePhoto:]`（imp 0x1000ff0f8）

```
dataStr = [self getSportDataStr:model]
coord   = [model activePointStr]      // 调用方保证已被包成 "[...]"
if (isHavePhoto) fmt = '{%@,"coordinate":%@,"sportImages":%@}'   // 0x101633e10，第3参=常量 @"1"
else            fmt = '{%@,"coordinate":%@}'                     // 0x101633e30
return [NSString stringWithFormat:fmt, dataStr, coord, @"1"?]
```

注意：`sportImages` 不是图片数据，而是**标志位字符串 "1"**（照片走 `uploadPhoto:` 等接口分传）。

### 4.3 两条上传路径

| 路径 | imp | 接口 | 明文 | AES key |
|---|---|---|---|---|
| `-[MinRunningViewModel uploadRecords:needContinue:]`（自由跑/跑步实时上传） | 0x1001ad0c0 | `POST /api/l/v6/sportMinute/save`（timeout 15s） | `getParStr:model isHavePhoto:NO` → `{dataStr,"coordinate":coord}` | **写死** `6d3121b650e42855`（`encryptAESData:`） |
| `+[ChingoTestNet uploadInfoDebug:isHavePhoto:success:failure:]`（记录详情页上传、含照片时） | 0x100147328 | `POST /api/l/v7/savesports` | `getParStr:isHavePhoto:havePhoto` → `{dataStr,"coordinate":coord[,"sportImages":"1"]}` | **secret[0:16]**，长度<17 用 `1234567890asdfgh` |
| `+[ChingoTestNet uploadInfo:photoCounts:success:failure:]`（同名工具类另一变体，先 `POST /api/l/v6.1/prejudgment` 预判，再 `/api/getRoute`、`/api/l/v7/sportsId`） | （IDA L445664 起） | `POST /api/l/v7/savesports` | `{dataStr}` 或 `{dataStr,"sportImages":1}`（无 coordinate） | **secret[0:16]**，长度<17 用 `1234567890asdfgh` |

两者最终：

```
jsonsports = [SecurityUtil encodeBase64Data:[SecurityUtil encryptAESData…:payload]]
body = @{@"jsonsports": jsonsports}        // AFHTTPRequestSerializer → application/x-www-form-urlencoded
```

证据（MinRunningViewModel 0x1001ad1… 区段，IDA L586130–586175）：

```
BL _objc_msgSend$getParStr_isHavePhoto_          ; W3=0 无照片
BL _objc_msgSend$encryptAESData_                 ; 写死 key
BL _objc_msgSend$encodeBase64Data_
ADRL X8, cfstr_Jsonsports ; "jsonsports"
BL _objc_msgSend$dictionaryWithObjectsAndKeys_
...
ADRL X5, cfstr_ApiLV6Sportmin ; "/api/l/v6/sportMinute/save"
BL _objc_msgSend$postWithRealmNameStr_parameters_withTimeoutInterval_isUseHttps_apiStr_success_failure_
```

ChingoTestNet uploadInfoDebug（0x100147328，IDA L446820–446890）：

```
BL _objc_msgSend$length / substringWithRange:     ; secret 前16
ADRL X20, cfstr_1234567890asdf ; "1234567890asdfgh"  ; 兜底
BL _objc_msgSend$getParStr_isHavePhoto_
BL _objc_msgSend$encryptAESDataWithKey_withKey_
BL _objc_msgSend$encodeBase64Data_
ADRL X8, cfstr_Jsonsports ; "jsonsports"
...
ADRL X5, cfstr_ApiLV7Savespor ; "/api/l/v7/savesports"
```

上传前动作（`-[SPRecordDetailVC/IndoorDetailVC testHXHToolActionTest]`）：`NSUserDefaults["HEADER_V1_KEY"] = dataModel.odometer`（配合 §2.3 的 v1 里程规则）。

### 4.4 与 Android 基准的载荷差异

- 自由跑（无照片）载荷：省略 `sportImages`（isHavePhoto=0）、`randomPointStr`（模型为 `@""` 时整键省略）——**与 Android 相同**；`routePolylineBh` 键仍在格式串里（值可为空串），iOS 不整键省略（Android 基准为省略，此为**差异点**）。
- iOS 多出 `virtualGps`（模型反作弊标志）、`alreadyPassPointResult`、`needPassPointCount`、`minuteSpeed`、`maxSpeedPerHour`、`minSpeedPerHour`、`stepMinute`、`lastOdometerTime`、`pace/avgPace` 等字段；值同样全为字符串（`%i/%lu/%.2f` 除外）。
- `phoneVersion` 形态：iOS=`"iPhone14,2,16.1,<imei>|5.2.7"`。

---

## 5. 凭据与设备标识存储

| 数据 | 存储方式 | 证据 |
|---|---|---|
| token / secret / timestamp | NSKeyedArchiver 归档 `Documents/AuthModel.arc`（`-[GlobalActiveManger loadData]` imp 0x1000908c8 读档，0x100090b28 `CF@"Documents/AuthModel.arc"`；登录成功块 `cacheWithData:withFile:` 落盘）。**明文归档，无加密、无 Keychain** | 0x100090b28 等 |
| 个人信息 | `Documents/PERSON_INFO_PATH<学号>.arc` | 0x100090a70 `CF@"Documents/PERSON_INFO_PATH%@.arc"` |
| imei（UUID） | Keychain：`+[KeyChainTool saveData:withIdentifier:]`（imp 0x100211dac，`SecItemDelete`+`SecItemAdd`，value=`archivedDataWithRootObject:`，query=`{kSecClass: kSecClassGenericPassword, kSecAttrService: id, kSecAttrAccount: id, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock}`）；key=`"UER_UUID"`。生成逻辑在 `-[AppDelegate initLogin]`（IDA L49971 起）：读 `KeyChainTool readData:@"UER_UUID"`，为空或 `"00000000-0000-0000-0000-000000000000"` 时生成 `[[UIDevice currentDevice].identifierForVendor UUIDString]` 存回，并 `setImei:` | 多处 |
| 学号/性别等 | NSUserDefaults：`xh`、`xb`、`serverUrl`、`isUseHttps`、`HEADER_V1_KEY`、`TEDBVersion` 等 | 多处 |

登录态校验失败自动登出（`checkTokenWithSuccess:failureToken:`）。

---

## 6. 与 Android 3.0.1 对照总表

| 项 | Android 3.0.1（已知基准） | iOS 5.2.7（本次还原） | 异同 |
|---|---|---|---|
| `client` 头 | 明文 JSON `{"heap":"0","root":"0","t":"…"}` | **AES-128-ECB-PKCS7 后 base64** 的 JSON `{"s","root","t","heap","b"}`（key=secret[0:16]/兜底） | **异**：iOS 加密且多 `s`、`b` 字段 |
| `v1` 头 | 保存请求=MD5(里程字符串)，其他=MD5(毫秒) | 保存请求(`/api/l/v6.1/savesports`)=MD5(NSUserDefaults HEADER_V1_KEY=里程)，其他=MD5(毫秒串) | **同**（触发接口串 iOS 写死为 v6.1） |
| `seg1` 头/载荷头 | 载荷有 seg1 头 | **不存在**（无字符串、无构造代码） | **异**：iOS 无 seg1 |
| 载荷加密 | AES 加密 | `jsonsports = base64(AES-128-ECB-PKCS7(payload))`，key=写死 `6d3121b650e42855`（sportMinute/save）或 `secret[0:16]`（v7/savesports） | 同为 AES；**iOS 为 ECB、key 分路径** |
| 自由跑载荷省略 | 省略 sportImages/randomPointStr/routePolylineBh | 省略 sportImages（无照片时）、randomPointStr（空时整键省略）；routePolylineBh 键保留 | 基本同；routePolylineBh 差异 |
| imei | UUID 形态持久化 | IDFV UUID → Keychain(kSecClassGenericPassword, "UER_UUID") | 同语义 |
| `sign`/`app-key`/`cgAuthorization`/`timestamp` 头 | 基准未提及 | iOS 存在（两套 sign 方案） | iOS 独有/加强 |
| 口令 | —（基准未述） | base64(AES-128-ECB-PKCS7(pwd,"6d3121b650e42855")) | iOS 实测 |

---

## 7. 残留风险 / 未完全复刻项

1. **C++ 签名器 `sub_100BB7B4C` 未逐位复刻**：确认了输入(`secret`,`"api?params"`)、输出("|"分隔 4 字段，[1]=时间戳 [3]=sign)、时间源与 splitmix64 种子、自实现 base64、运行时 S 盒、qsort 流水线，但完整变换链（约 700 行混淆代码）未还原到可离线重算的程度。伪造登录态接口的 `sign` 头需要继续逆向该函数（或直接复用未砸壳前的原生调用）。
2. SignUtil 输出数组 `[0]`/`[2]` 字段语义未判定（客户端只消费 [1]/[3]）。
3. `authModel.secret` 服务器侧原文形态仅知为 `.` 分隔 token 的第 4 段且经 percentEscape；长度 ≥17、前 16 字符为有效 AES key（兜底键的存在暗示部分账号 secret 可能短于 17）。
4. `/api/l/v6.1/savesports` 在 iOS 5.2.7 仅作为 v1 头的判断常量存在，实际上传走 `/api/l/v7/savesports` 与 `/api/l/v6/sportMinute/save`；若服务端仍以 v6.1 语义校验 v1，则 iOS 的 v7 上传 v1 为 MD5(毫秒)（与 Android 行为可能不一致，需以抓包复核）。
5. 二进制中 `encryptUseDES/decryptUseDES/decryptAESDataWithCode/decryptAESStringFromBase64/encryptMD5String` 为死代码；若服务端未来启用 hex 形态 AES 响应，客户端解密路径已具备。

## 8. 关键函数地址索引

| 函数 | imp |
|---|---|
| `-[NSData AES256EncryptWithKey:]` | 0x10001d1d0 |
| `-[NSData AES128DecryptWithKey:]` | 0x10001d2d8 |
| `+[SecurityUtil encryptAESData:]` | 0x1001ee2c0 |
| `+[SecurityUtil encryptAESDataWithKey:withKey:]` | 0x1001ee314 |
| `-[NSString md5String](NSData cat.)` | 0x100325498 |
| `+[NSString getCurrentTimeStamp]` | 0x10006b68c |
| `+[NSString getAgent]` | 0x10006cac8 |
| `+[BaseNetTool setHeadersWithAPiStr:…withSerializer…]` | 0x100070894 |
| `+[BaseNetTool setHeadersWithAPiStr:…withRequst…]` | 0x100070af4 |
| `+[BaseNetTool setHeadersWithoutToken:…]` | 0x100070d54 |
| `+[SignUtil signWithParams:withApiStr:withSecret:]` | 0x1001f2dfc |
| `sub_100BB7B4C`（C++ 签名器） | 0x100bb7b4c |
| `+[NameTool getMyNickName:]`（v1） | 0x100119c48 |
| `+[NameTool getMyFullName:]`（client） | 0x100119cf8 |
| `-[LoginVC loginAction]` | 0x100122fbc |
| 登录成功解析 block（token 拆分） | 0x100137c0c |
| `-[PersonalChangePasswordVC sureAction:]` | 0x100112660 |
| `+[NetTool getParStr:isHavePhoto:]` | 0x1000ff0f8 |
| `+[NetTool getSportDataStr:]` | 0x1000ff1c4 |
| `-[MinRunningViewModel uploadRecords:needContinue:]` | 0x1001ad0c0 |
| `+[ChingoTestNet uploadInfoDebug:isHavePhoto:success:failure:]` | 0x100147328 |
| `+[RequstUtils postWithRealmNameStr:…]` | 0x100156640 |
| `-[GlobalActiveManger loadData]` | 0x1000908c8 |
| `+[KeyChainTool saveData:withIdentifier:]` | 0x100211dac |
| `-[HXHTool timerAction]` | 0x10014362c |
