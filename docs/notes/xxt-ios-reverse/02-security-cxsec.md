# 学习通 iOS 7.0.1 CXSecuritySDK.framework 静态分析报告（安全 SDK：UA / 设备指纹 / RSA 签名）

> 分析对象：`/tmp/xxt/Payload/ChaoXingStudy.app/Frameworks/CXSecuritySDK.framework/CXSecuritySDK`（arm64，1.27 MB，已砸壳 cryptid=0）
> 宿主 App：学习通 7.0.1（`com.ssreader.ChaoXingStudy`，CFBundleVersion=202609161500，CFBundleShortVersionString=7.0.1，CFBundleName=ChaoXingStudy）
> 方法：纯静态。工具链：IDA 全量伪代码导出（`/tmp/xxt/report/cxsec-export/`，4361 函数全导出，索引 `index.md`；文件名 = `地址_函数名.c`）、`otool -oV`、`strings`、本机 openssl 离线验签。
> 地址换算：本框架 **__TEXT 段 vmaddr=0、fileoff=0**（非主程序那种 0x100000000 基址），导出地址同时是文件偏移。
> 静态纪律：全程未向 chaoxing 任何服务器发请求；RSA/签名验证均在本机离线完成。
> 验证产物：`/tmp/xxt/cxsec-verify/`（重建私钥 jspriv.pem、三个公钥 pem、示例签名/哈希向量）。

---

## 0. 结论速览

| 项 | 结论 |
|---|---|
| 框架构成 | 仅 4 个 ObjC 类：`CXSecurityUtils`、`DDRSAWrapper`、`GainUUID`、`SAMKeychain(+Query)`，+ 4 个类别（NSDictionary/NSMutableDictionary/UIDevice/NSString 上各若干方法），+ **静态链接的 OpenSSL 1.0.2l**（4361 个导出函数里 98% 是 libcrypto） |
| User-Agent | `前缀 (schild:md5) (device:机型) Language/语言 包名/ChaoXingStudy_proId_短版本_ios_phone_构建号_apiVersion (@Kalimdor或@Azeroth)_uuidHash`，其中 `md5 = MD5("(schild:ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu) " + 后半段)`（见 §1，可直接复刻） |
| uuidHash | `"%lu"` 格式化的 **`[OpenUDID字符串 hash]`**——即 NSString 内建 `-hash`（CFString 哈希，64 位无符号十进制），**不是**框架自造哈希；UA 尾巴与指纹 `device_id` 用同一个值 |
| 设备 ID | `GainUUID` = 开源 OpenUDID 逐行移植（UIPasteboard `org.OpenUDID.slot.0..99` 跨 App 共享 + NSUserDefaults 缓存 + md5(globallyUniqueString)+arc4random 兜底生成 40 位小写 hex）；另有独立 cdid = Keychain `CXUDIDService/CXUDIDAccount2`（IDFV 回退） |
| 指纹加密 | `encryptClientInfo`：12 字段 JSON → **RSA-1024 PKCS1 v1.5 分块加密**（明文 117 B/块 → 密文 128 B/块，串接后整体 base64），公钥硬编码（见 §3 常量表 K1） |
| JS 桥签名 | `jsSign*` 用**框架内嵌的 RSA-1024 私钥**（首 5/尾 5 字符被替换混淆，运行时还原为 PKCS#8）做 RSA-SHA256 PKCS1v1.5 签名——**任何拿到 App 二进制的人都能伪造该签名**（§4.2） |
| 越狱/代理/模拟器/反调试检测 | **没有**。框架内全部字符串/选择子/导入符号排查后不存在任何此类逻辑；`sysctlbyname` 只用于 `hw.machine`/`hw.cputype` 取机型与 CPU 架构（§5） |
| 主程序调用面 | 主二进制 selrefs 只引用 CXSecurityUtils 的 **6 个选择子**：`getGlobalUserAgent:`、`encryptClientInfo`、`decryptClientInfo:`、`getCXDeviceUDID`、`jsSignWithParameters:`、`configCXSecurityUtilsWriteLog`（§6）；UA 盐/格式串只存在于框架、主程序无副本 |

---

## 1. 框架全貌

### 1.1 类与地址清单（`otool -oV` __objc_classlist / __objc_catlist 实测）

| 类/类别 | 地址范围 | 职责 |
|---|---|---|
| `CXSecurityUtils` | 0x7084–0x8b10 | UA 生成、指纹加解密、RSA 签名/验签、JS 桥授权数据加解密、表单串拼接、cdid、日志回调 |
| `DDRSAWrapper` | 0x4000–0x5f68 | RSA 封装：一套 Security.framework（SecKey*，实例方法，CXSecurityUtils 未用）、一套 OpenSSL（`openssl_*` 类方法，实际使用） |
| `GainUUID` | 0x6178–0x6e38 | OpenUDID 设备 ID（见 §2） |
| `SAMKeychain` / `SAMKeychainQuery` | 0x8b84–0xaa3c4 | 开源 SAMKeychain（kSecClassGenericPassword 读写封装） |
| `NSDictionary(CXSecurity) NSStringValueForKey:` | imp 0x5008 | 值转字符串（NSString 直通 / NSNumber `stringValue` / 其他 nil） |
| `NSMutableDictionary(CXSecurity)` | imp 0x509c / 0x50b0 | `setNoNilObject:forKey:`（nil→@""）、`covertToJsonStringWithError:`（NSJSONSerialization options=0） |
| `UIDevice(CXSecurity)` | imp 0x5f70/0x6000/0x60d8 | `hwVersion`（sysctl `hw.machine`）、`getCPUType`（sysctl `hw.cputype`）、`getDevicePix`（bounds×scale） |
| `NSString(CXSecurity) md5String` | imp 0x6f74 | CC_MD5 → 32 位小写 hex |

### 1.2 构建信息

- Bundle：`com.cxstudy.CXSecuritySDK` 1.0.0，`LC_VERSION_MIN_IPHONEOS 11.0`，SDK 26.0，BuildMachineOSBuild 25A362（macOS 26 beta）。
- 静态链接 **OpenSSL 1.0.2l（25 May 2017）**：strings 中每个模块名带版本后缀（`RSA part of OpenSSL 1.0.2l  25 May 2017` 等）；构建机路径泄漏 `/Users/mengyafei/Downloads/OpenSSL-for-iPhone-master/bin/iPhoneOS11.1-arm64.sdk`（开源 OpenSSL-for-iPhone 脚本产物，最低 iOS 11.1 arm64，与 minos 一致）。
- `SAMKeychain.bundle` 只有 `en.lproj/SAMKeychain.strings`（无代码）；`PrivacyInfo.xcprivacy` 全空声明。

---

## 2. User-Agent 完整构造公式（`+[CXSecurityUtils getGlobalUserAgent:]` @0x7084）

### 2.1 逐步还原（证据：`7084___CXSecurityUtils_getGlobalUserAgent:_.c`）

输入：一个参数字典（主程序构造，见 §6 待确认清单）。

```
ver   = [UIDevice.currentDevice systemVersion]                 // "18.0"
ver_  = [ver stringByReplacingOccurrencesOfString:@"." withString:@"_"]   // "18_0"
prefix = [NSString stringWithFormat:
          @"Mozilla/5.0 (iPhone; CPU iPhone OS %@ like Mac OS X) "
          @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", ver_]

hw    = [UIDevice hwVersion]                    // sysctl("hw.machine")，如 "iPhone16,1"；nil→@""
devPart = [NSString stringWithFormat:@"(device:%@)", hw]

lang  = dict[@"language"] ?: @"zh_Hans"
langPart = [NSString stringWithFormat:@"Language/%@", lang]

info  = [NSBundle mainBundle].infoDictionary
bid   = info[@"CFBundleIdentifier"]                          // com.ssreader.ChaoXingStudy
build = info[@"CFBundleVersion"]                             // 202609161500
shortVer = dict[@"CXBundleShortVersionString"] ?: info[@"CFBundleShortVersionString"]   // 7.0.1

proId     = (dict[@"proId"] 非空) ? dict[@"proId"] : @"3"
apiVersion= (dict[@"apiVersion"] 非空) ? dict[@"apiVersion"] : @"1"
realm     = [dict[@"isDistVer"] boolValue] ? @"(@Kalimdor)" : @"(@Azeroth)"

uuid  = [GainUUID value]                                     // 40 位小写 hex
uuidHash = [[NSString alloc] initWithFormat:@"%lu", [uuid hash]]   // NSString -hash

body  = [NSString stringWithFormat:@"%@ %@ %@/ChaoXingStudy_%@_%@_ios_phone_%@_%@ %@_%@",
         devPart, langPart, bid, proId, shortVer, build, apiVersion, realm, uuidHash]

md5in = [NSString stringWithFormat:@"(schild:%@) %@", @"ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu", body]
schild = [md5in md5String]                                   // CC_MD5 小写 hex（0x6f74）

UA    = [NSString stringWithFormat:@"%@ (schild:%@) %@", prefix, schild, body]
```

**要点核对（相对父会话的初步结论）：**

- schild 盐 `ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu` 是框架内 CFSTR 常量，**原文确认**；md5 输入 = `"(schild:盐) " + body`（`)(` 与 body 之间恰一个空格，最终 UA 里 `(schild:md5)` 与 body 之间也是一个空格，两处格式串均为 `"%@ (schild:%@) %@"` / `"(schild:%@) %@"`）。
- `(@Kalimdor)` = `isDistVer==YES`；本 App `CustomizedConfig.plist` 的 **`appIsDistributionVersion=true`** → 渠道分发版走 `(@Kalimdor)`（开发/内测版是 `@Azeroth`，魔兽地图梗：Kalimdor=外域/正式，Azeroth=艾泽拉斯/内部）。
- `apiVersion` **框架内默认是 "1"**（不是 342）；342 来自主程序把 `CustomizedConfig.plist` 的 `ApiVersion="342"`（实测 plist 值）塞进参数字典。`proId` 框架默认 "3"，疑似来源是同一 plist `facilityGroupAreaOption.productID=3`（主库待确认，§6）。
- `CFBundleVersion` 恒取主包 Info.plist（=202609161500，格式 yyyymmddhhmm 的构建时间戳）；`CXBundleShortVersionString` 参数键优先、缺省回落 Info.plist（给内测版换版本号用的口子）。
- `%lu` 的 uuidHash 与 `encryptClientInfo` 的 `device_id` 是**同一个值**（两处代码完全同构，§3）。

### 2.2 可复刻示例（全部数值已离线实算）

取：iPhone16,1 / iOS 18.0 / zh_Hans / proId=3 / 7.0.1 / 202609161500 / apiVersion=342 / isDistVer=1 / OpenUDID=`0123456789abcdef0123456789abcdef01234567`（hash=17730090540084001928，向量来源 §2.4）：

```
body   = (device:iPhone16,1) Language/zh_Hans com.ssreader.ChaoXingStudy/ChaoXingStudy_3_7.0.1_202609161500_ios_phone_342 (@Kalimdor)_17730090540084001928
md5in  = (schild:ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu) (device:iPhone16,1) Language/zh_Hans com.ssreader.ChaoXingStudy/ChaoXingStudy_3_7.0.1_202609161500_ios_phone_342 (@Kalimdor)_17730090540084001928
schild = 5fd408d3c5453772e3a308c227100621

UA = Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 (schild:5fd408d3c5453772e3a308c227100621) (device:iPhone16,1) Language/zh_Hans com.ssreader.ChaoXingStudy/ChaoXingStudy_3_7.0.1_202609161500_ios_phone_342 (@Kalimdor)_17730090540084001928
```

---

## 3. GainUUID：OpenUDID 设备 ID 与 hash 语义

### 3.1 生成 / 缓存 / 回退链（`6684___GainUUID_valueWithError:_.c` 等）

`+[GainUUID value]`（0x6674）= `valueWithError:NULL`，逻辑为开源 OpenUDID（ylechelle/OpenUDID）的逐行移植：

1. **进程内缓存**：静态变量 `kOpenUDIDSessionCache` 命中直接返回（非首次调用不再碰剪贴板）。
2. **appUID**：NSUserDefaults `OpenUDID_appUID`，缺失则 `CFUUIDCreate` 新建（用于识别"这条 slot 是不是本 App 写的"）。
3. **本地缓存**：NSUserDefaults `OpenUDID`（应为 dict：`OpenUDID`/`OpenUDID_slot`/`OpenUDID_optOutTS`）。
4. **跨 App 共享**：遍历 100 个命名剪贴板 `org.OpenUDID.slot.0` … `org.OpenUDID.slot.99`（`+[UIPasteboard pasteboardWithName:create:NO]`），`_getDictFromPasteboard:`（0x6224）读类型 `"org.OpenUDID"` 的 NSData → `NSKeyedUnarchiver unarchivedObjectOfClasses:{NSDictionary,NSArray,NSString,NSNumber,NSDate}` → dict；统计各 slot 里 `OpenUDID` 值出现次数，`keysSortedByValueUsingSelector:` 排序后取 **lastObject（出现最多的值）**。
5. **取值优先级**：跨 App 多数票 > 本地缓存 dict 的 `OpenUDID` > `_generateFreshOpenUDID`；拿到值后写入一个空 slot（`_setDict:forPasteboard:` 0x6178，NSKeyedArchiver `requiringSecureCoding:YES` 归档 `{OpenUDID, OpenUDID_appUID, OpenUDID_createdTS, OpenUDID_slot}`）并回写 NSUserDefaults，形成冗余备份。
6. **opt-out**（`setOptOut:` 0x6e38 写 `OpenUDID_optOutTS`）：`value` 返回 `[NSString stringWithFormat:@"%040x", 0]` = 40 个 '0'，并给 NSError code 1。
7. **新生成**（`_generateFreshOpenUDID` 0x6428）：

```
fresh = [NSString stringWithFormat:@"%02x%02x...%02x%08lx", md5([[NSProcessInfo processInfo] globallyUniqueString] 的 16 字节), arc4random()]
```

即 **md5(globallyUniqueString) 的 32 位小写 hex + 8 位小写 hex 随机数 = 恰好 40 个小写 hex 字符**（与 OpenUDID 规范一致；`arc4random()` 返回 -1 时写 0）。

iOS 16+ 系统对剪贴板做了隐私限制（访问弹窗/静默失败），**新装设备上大概率走 NSUserDefaults/新生成分支**，OpenUDID 的"跨 App 共享"在新系统上实际已弱化为每 App 独立（主程序另有 Keychain cdid 兜底，§3.3）。

### 3.2 hash 族语义（`65b4` / `65fc` / `6638`）

| 方法 | 实现 | 语义 |
|---|---|---|
| `+[GainUUID hashValue]`（0x6638） | `[[GainUUID value] hash]` | **NSString 内建 `-hash`**（NSObject 协议方法，实现为 CFString 哈希），返回 NSUInteger（arm64 = 64 位） |
| `+[GainUUID hashStringValue]`（0x65b4） | `[NSString stringWithFormat:@"%lu", hashValue]` | 64 位无符号十进制字符串——**UA 尾巴与 device_id 用的就是它**（UA 代码里是就地 `initWithFormat:@"%lu"`，同一结果） |
| `+[GainUUID hashIntValue]`（0x65fc） | `(uint32_t)hashValue` | 截断 32 位 |

`GainUUID` 自己**没有**重写 `hash`——"hash" 语义 = 平台 CFString 哈希，不是框架私有算法。

### 3.3 cdid：`+[CXSecurityUtils getCXDeviceUDID]`（0x86ac）

```
v = [SAMKeychain passwordForService:@"CXUDIDService" account:@"CXUDIDAccount2"];
if (!v) {
    v = UIDevice.identifierForVendor.UUIDString ?: [NSUUID UUID].UUIDString;
    [SAMKeychain setAccessibilityType:kSecAttrAccessibleWhenUnlockedThisDeviceOnly];
    [SAMKeychain setPassword:v forService:@"CXUDIDService" account:@"CXUDIDAccount2"];
}
```

SAMKeychainQuery（0x8ff8/0x97d4）实测用 `kSecClassGenericPassword` + `kSecAttrService/Account`，无 accessGroup（不跨 keychain-group）。即 **cdid = 首次启动时的 IDFV，永久固化进 Keychain**（卸载重装不变；换 App 供应商 ID 才会变）。与 OpenUDID 的 uuidHash 是两个独立设备标识。

### 3.4 NSString hash 复刻实测（macOS 26 运行时，与 iOS 26 同源 CoreFoundation）

- 哈希**跨进程稳定**（同串同值，非每进程随机；Swift 的 `hashValue` 才是随机的，勿混淆）。
- 结构实测（黑盒拟合，n=len≤4 时逐点吻合；n=5、6 的字符权重也吻合）：对短 ASCII 串 s，
  `hash(s) = (2^n+1) · [ (n·257^n + Σ c_i·257^(n-i)) 的某种有限位宽折叠 ]`，即字符权重 = `(2^n+1)·257^(n-1-i)`、种子含串长；**折叠常数项在 n≥5 后不满足任何简单的 mod 2^32/2^64 闭式**（n≤4 时 `stream(seed=len, ×257, mod 2^32)·(2^n+1)` 精确成立）。
- 实际用途里被哈希的串**恒为 40 位小写 hex**，给出可直接对拍的向量（Apple 平台 `String(format:"%llu", (s as NSString).hash)` 实测）：

| OpenUDID（40 hex） | hash（%lu） |
|---|---|
| `0123456789abcdef0123456789abcdef01234567` | `17730090540084001928` |
| `d41d8cd98f00b204e9800998ecf8427e00000000` | `94134859304385611` |
| `ffffffffffffffffffffffffffffffffffffffff` | `11033945103491477528` |

- **集成建议**：非 Apple 平台要精确复刻 uuidHash，需移植目标 iOS 版本 CoreFoundation 的 CFString 哈希（不同大版本实现不同，旧版 CF 是 `rotate-left` 型、本机 26 运行时如上）；最省事的对拍基准是上面三个向量 + 短串向量（`"a"→1062`、`"abc"→516202353`、`"aaa"→516200022`）。服务器侧一般只把它当不透明设备号，不重算。

---

## 4. encryptClientInfo 设备指纹（0x7538）与 DDRSAWrapper

### 4.1 指纹 JSON 字段表（证据：`7538___CXSecurityUtils_encryptClientInfo_.c`）

构造顺序（NSMutableDictionary 插入序，`setNoNilObject:forKey:` 保证键齐全、nil→@""）：

| 键 | 值来源 | 示例值 |
|---|---|---|
| `device_id` | `"%lu"` of `[[GainUUID value] hash]`（同 UA 尾巴） | `17730090540084001928` |
| `cdid` | `+[CXSecurityUtils getCXDeviceUDID]`（§3.3） | `8C7F2B41-4A1C-4C64-9E1C-4DB4CD6E9B1E` |
| `platform` | 常量 `"ios"` | `ios` |
| `app_name` | Info.plist `CFBundleName` | `ChaoXingStudy`（注意不是中文"学习通"） |
| `app_ver` | `CFBundleShortVersionString` | `7.0.1` |
| `cdtype` | `+[UIDevice hwVersion]`（sysctl hw.machine） | `iPhone16,1` |
| `os_name` | `[UIDevice systemName]` | `iOS` |
| `os_ver` | `[UIDevice systemVersion]` | `18.0` |
| `os_lang` | `[NSLocale preferredLanguages][0]` | `zh-Hans-CN` |
| `cpu_ar` | `+[UIDevice getCPUType]`（sysctl hw.cputype：16777228→`ARM64`，16777223→`X86_64`，7→`X86`，12→`ARM`，其他→空串） | `ARM64` |
| `resolution` | `+[UIDevice getDevicePix]` = `"%.0f*%.0f"`(bounds×scale，宽*高像素) | `1290*2796` |
| `time_stamp` | `"%llu"` of `(long long)([NSDate date].timeIntervalSince1970 × 1000.0)` | `1760000000000` |

序列化：`covertToJsonStringWithError:`（0x50b0）= `NSJSONSerialization dataWithJSONObject:options:0`（紧凑 JSON，无排序；键序≈插入序，服务端不应依赖）。示例（292 字节）：

```json
{"device_id":"17730090540084001928","cdid":"8C7F2B41-4A1C-4C64-9E1C-4DB4CD6E9B1E","platform":"ios","app_name":"ChaoXingStudy","app_ver":"7.0.1","cdtype":"iPhone16,1","os_name":"iOS","os_ver":"18.0","os_lang":"zh-Hans-CN","cpu_ar":"ARM64","resolution":"1290*2796","time_stamp":"1760000000000"}
```

### 4.2 RSA 加密细节（`encryptString:publicKey:` 0x7c74 → DDRSAWrapper）

```
encryptString(str, pubB64):
  rsa = +[DDRSAWrapper openssl_publicKeyFromBase64: pubB64]     // 0x5230
  data = [str dataUsingEncoding:NSUTF8StringEncoding]
  cipher = +[DDRSAWrapper openssl_encryptWithPublicKey:rsa plainData:data padding:1]   // 0x5714
  return [cipher base64EncodedStringWithOptions:0]
```

- `openssl_publicKeyFromBase64:`（0x5230）：剥掉串里所有 `\n`/`\r`，按 64 列折行，包 `-----BEGIN PUBLIC KEY-----` 头，交 `openssl_publicKeyFromPEM:`（0x51d4）= **`PEM_read_bio_RSA_PUBKEY`**（即 SPKI/X.509 格式，与 `MIGf…` 前缀一致）。
- `openssl_encryptWithPublicKey:plainData:padding:`（0x5714）**分块加密**：
  - padding==1（RSA_PKCS1_PADDING）→ `blockLen = RSA_size − 11`；否则 `blockLen = RSA_size`（padding=3 无填充时不减，另减 1 的处理在 SecKey 版 0x43f4）。块数 = `ceil(len/blockLen)`（`vcvtpd_s64_f64` 向上取整）。
  - 每块 `RSA_public_encrypt(blockLen, in, out, rsa, padding)`，输出恒 `RSA_size` 字节，**原样串接**（无分隔符），最后整体一次 base64。
  - K1 是 1024 位（RSA_size=128）→ **明文 117 B/块 → 密文 128 B/块**；上例 292 B JSON → 3 块 → 384 B 密文 → **512 字符 base64**。
- **任何一块失败返回 nil**（不返回部分密文）。

`decryptClientInfo:`（0x79e0）→ `decryptString:publicKey:`（0x7dfc）→ `openssl_decryptWithPublicKey:cipherData:padding:`（0x5bf8）＝按 `RSA_size` 分块调 **`RSA_public_decrypt`**（padding=1）。注意：`RSA_public_decrypt+PKCS1` 只能解开「私钥加密（type-1 DigestInfo 形态）」的数据，**解不开 `RSA_public_encrypt`（type-2）产出的密文**——即 `decryptClientInfo` 实际只适用于服务端用私钥"签名式加密"下发的内容，或为调试残留。padding==3 分支里还有一段特殊处理：首字节为 0x00 时找第一个 0x00 截掉前导零填充（`NSData description == "<00>"` 的土办法判断）。

### 4.3 DDRSAWrapper 方法面

- **OpenSSL 路径（CXSecurityUtils 实际使用）**：`openssl_publicKeyFromPEM/Base64`（0x51d4/0x5230，SPKI）、`openssl_privateKeyFromPEM/Base64`（0x5470/0x5350，包 `BEGIN RSA PRIVATE KEY` 头）、`openssl_encryptWithPublicKey`（0x5714）、`openssl_decryptWithPrivateKey`（0x58c4，`RSA_private_decrypt` 按 RSA_size 分块）、`openssl_encryptWithPrivateRSA`（0x5a3c，`RSA_private_encrypt`）、`openssl_decryptWithPublicKey`（0x5bf8）、mod/exp 提取与 PEM↔base64 转换（0x5eb8–0x5714）。
- **Security.framework 路径（实例方法，本框架内无调用方，疑似旧接口/给宿主直用）**：`generateSecKeyPairWithKeySize:`（0x4000）、`encryptWithKey:plainData:padding:`（0x43f4，`SecKeyEncrypt`，分块逻辑同上，padding=1 减 11、否则减 1）、`decryptWithKey:`（0x45b4）、mod/exp ↔ keybits（0x424c–0x4dbc）。
- 私钥解析兼容性关键点：1.0.2l 的 `PEM_read_bio_RSAPrivateKey`（导出 0x7f6c8）**不是**宏直读，而是 `PEM_read_bio_PrivateKey` + `EVP_PKEY_get1_RSA` 的包装——所以把 **PKCS#8 DER 包上 `BEGIN RSA PRIVATE KEY` 头也能解析**（`d2i_AutoPrivateKey` 自动识别）。jsSign 的私钥正是这么用的（§5.2），本机 openssl 实测确认。

---

## 5. 签名 / 验签链与 JS 桥授权数据

### 5.1 `+[CXSecurityUtils signWithPrivateKey:srcStr:]`（0x8498）

```
输入都非空才进行：
  rsa  = openssl_privateKeyFromBase64(privateKey)      // PKCS#8 或 PKCS#1 DER 的 base64
  md   = SHA256([srcStr cStringUsingEncoding:4], lengthOfBytesUsingEncoding:4)   // 32 字节
  RSA_sign(NID_sha256=672, md, 32, sig[256], &siglen, rsa)                        // RSA-SHA256, PKCS1 v1.5
  返回 base64(sig)
失败 → 写日志（writeLog line 273）返回 nil
```

即标准 **RSA-SHA256 PKCS#1 v1.5 签名**（`openssl dgst -sha256 -sign` 等价），签名缓冲 256 B（容 2048 位钥）。

### 5.2 `jsSignWithSrcStr:`（0x82bc）——**内嵌混淆私钥，签名可伪造**

函数体内先拼两段字符数组（`["M","I","I","C","e"]` → `"MIICe"`、`["7","V","B","I","i"]` → `"7VBIi"`），对硬编码串做两次 `stringByReplacingCharactersInRange:withString:`：

1. `[0,5)` 换成 `"MIICe"`（原串前 5 字符是 `MIGfM`，伪装成公钥头）；
2. `[len-5,5)` 换成 `"7VBIi"`（原串尾部 `Yvgs=`，伪装成 base64 结尾）。

还原后为 848 字符 base64 = 636 B DER = **PKCS#8 RSA-1024 私钥**（本机 `openssl rsa` 实测解析成功、与 jsVerify 公钥同模）。完整还原值（集成常量表 §7 K3-priv）。随后 `signWithPrivateKey:srcStr:` 直接签名。

本机离线验证：`openssl dgst -sha256 -sign jspriv.pem` 对 `"test_string_for_sign"` 的签名用 jsVerify 公钥 `Verified OK`，示例签名 base64：

```
Km5p7gr6xOeDzhSmZ5vC5o4egRTtg3rWCzJYq+3Mgk332pau5pu3pzMbZ++FHB873fn7n9waKIEYaMG1rBPSsAINsnkzXzHUjG0/o/fm+yoktPvx6OlX5bU/q5coTR3QxOlz/ePmSLKUXYU2z9GIlIdZhkAdF/LOaF1DAkCGMos=
```

**安全结论：JS 桥签名密钥对私钥随客户端分发，任何人可离线伪造合法签名**（对服务器而言该签名只防君子不防分析者）。

### 5.3 `jsSignWithParameters:` / `getFormStrWithParameters:`（0x825c / 0x895c）

```
formStr = getFormStrWithParameters(dict):
  keys = dict.allKeys 按 sortedArrayUsingComparator 排序
         （比较器：[a compare:b options:770 range:a.length]，升序）
  for k in keys:
    v = [dict NSStringValueForKey:k]     // NSString 直通 / NSNumber→stringValue / 其他→nil
    v 非空 → 追加 "k v"（"%@%@" 直接拼接，无 = 无 & 无转义）
    v 为空 → 只追加 k

jsSign = sign(formStr)   // 即 §5.1，内嵌私钥
```

排序比较器实参是 block 捕获的常量 **770 = 0x302 = NSLiteralSearch|NSWidthInsensitiveSearch|NSForcedOrderingSearch**（`compare:options:range:` 的 options；证据：`8b10____44__CXSecurityUtils_getFormStrWithParameters:__block_invoke.c` 中 `*(_QWORD *)(a1+32)`，block 字面量捕获值 770）。对 ASCII 键等价于**字节序升序**（NSNumericSearch 不在其中，"p10"<"p9" 这类不会按数值排）。

### 5.4 verify 族

| 方法 | imp | 公钥 | 说明 |
|---|---|---|---|
| `verifyWithSignStr:publicKey:srcStr:` | 0x7fac | 参数传入 | `SHA256(src)` → `RSA_verify(672, md, 32, base64解码的sign, pub)`，返回 bool；失败写日志（line 213） |
| `verifyClientInfoWithSignStr:srcStr:` | 0x7f8c | **K1**（指纹公钥） | 服务端对指纹 JSON 的签名回验 |
| `verifyJSBridgeAuthorizeWithSignStr:srcStr:` | 0x7f9c | **K2**（授权公钥） | JS 桥授权数据签名回验 |
| `jsVerifyWithSignStr:srcStr:` | 0x824c | **K3**（内嵌私钥的公钥） | JS 桥签名回验 |
| `jsVerifyWithSignStr:parameters:` | 0x81c8 | K3 | 先 `getFormStrWithParameters:` 再验 |

### 5.5 JS 桥授权数据加解密（0x7abc / 0x7b98）

`encryptJSBridgeAuthorizeInfo:` = `encryptString:publicKey:` 用 **K2**；`decryptJSBridgeAuthorizeInfo:` = `decryptString:publicKey:` 用 K2。即：授权明文（推测为 JS 侧身份/token 数据，主库待确认）→ RSA-1024 PKCS1 分块加密 base64 上行；下行密文用 `RSA_public_decrypt`（只能解"私钥加密"形态，§4.2 的同款限制）。K2 与 K3 是**不同**密钥对；K3 的私钥在客户端（§5.2），K2 的私钥应只在服务端。

---

## 6. Keychain / 常量清单与「SDK 里还有什么」

### 6.1 越狱 / 代理 / 模拟器 / 反调试排查（任务点 5）

**结论：CXSecuritySDK 没有任何环境检测。** 证据：

- 4361 个导出函数 = 4 个 ObjC 类的全部方法 + 4 个类别方法 + OpenSSL libcrypto（MD5/SHA/HMAC/AES/DES/RSA/BN/EC/DH/DSA/X509/ASN1/PEM/BIO/…）。
- 框架 strings 全量扫描 `cydia|jailbreak|substrate|frida|proxy|simulator|emulator|hook|debug|ptrace|/bin/|/Applications/` 只命中 OpenSSL 内部字符串（`OPENSSL_ALLOW_PROXY_CERTS`、`debug_malloc`、engine 路径等），无检测逻辑字符串（如 `/Applications/Cydia.app`）。
- 导入符号仅 `sysctlbyname`（0xaa870，只被 `hwVersion`/`getCPUType` 调用）与 `dlopen/dlsym`（OpenSSL engine/dso 机制内部使用）。
- 框架全部 `objc_msgSend$*` 选择子桩（index.md 0xaa000–0xac200 逐条核对）只覆盖 UA/指纹/RSA/OpenUDID/Keychain/JSON 所需选择子，无 `isJailbroken`/`isProxy`/`isSimulator` 类。

主程序里是否有检测属主库分析范围（`CXNetSecManager` 33 个方法名在文件级 dump 中未能反解，§7）。

### 6.2 集成常量表

| 常量 | 值 | 出处 |
|---|---|---|
| schild 盐 | `ipL$TkeiEmfy1gTXb2XHrdLN0a@7c^vu` | 0x7084 CFSTR |
| UA 前缀 | `Mozilla/5.0 (iPhone; CPU iPhone OS %@ like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148` | 0x7084 |
| UA 默认 proId / apiVersion / language | `3` / `1` / `zh_Hans` | 0x7084 |
| 域名标记 | 分发版 `(@Kalimdor)`，否则 `(@Azeroth)` | 0x7084 |
| **K1** clientInfo 公钥（RSA-1024, e=65537, modulus `BBF5DF0EB748426F1C522120BAC7C482C1306…`） | `MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQC79d8Ot0hCbxxSISC6x8SCwTBspFSzlLKHJUYqoFNu1TSRaw4hEYkOnvEaL1VyoxV6HXcDrzwYvaFZaZaPQPFnfCHZy5dQwxcmifgSHqS+oKXw40Ys4cVIqnU5d90S7EWSRdBglX489jlqVaNcQSkDx2TYmC+DbAq9FV/BU09ISQIDAQAB` | 0x7538（加密）/0x79e0（解密）/0x7f8c（验签）三处同一常量 |
| **K2** JS 桥授权公钥（RSA-1024, e=65537） | `MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCgLPYaAVr9d80PEuMWzwtg9kYPXtYvtfI9oeSHJwvxqJNDhtXJqZ7W/i/7EoGfcuZgaFg15YOC9v+yt6OHrNeEDkMrRJNnCv6moCgQ5Yahdnngny47NMa/Bk3rZHTxyp0BBOJ3AKKawCpCRCphEfZ1SuSEN6uKsY3ha+yyDO5m/wIDAQAB` | 0x7abc / 0x7b98 / 0x7f9c |
| **K3** JS 签名公钥（与内嵌私钥同对；modulus `A2894FC63143C3781CFB111092B4EA4E3E8ADB7A…`） | `MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCiiU/GMUPDeBz7ERCStOpOPorbesMgmzRFDeRDTVF9FxQ//7FMLzNdlXxPQDc/UDNqy4bcBUzOlv0yic3hlds2Nvuhxit5LL0fXGN2xHJ5uCEQ0MwwjvrK4atJ+h0VF3a46fElSJiKMM00T77EOIgq38d7zshFzODZ+kYeEpTCiwIDAQAB` | 0x824c |
| **K3-priv** 内嵌混淆串（还原后即 PKCS#8 私钥；首 5 字符 `MIICe`、尾 5 字符 `7VBIi` 替换规则见 §5.2） | `MIGfMAIBADANBgkqhkiG9w0BAQEFAASCAmIwggJeAgEAAoGBAKKJT8YxQ8N4HPsREJK06k4+itt6wyCbNEUN5ENNUX0XFD//sUwvM12VfE9ANz9QM2rLhtwFTM6W/TKJzeGV2zY2+6HGK3ksvR9cY3bEcnm4IRDQzDCO+srhq0n6HRUXdrjp8SVImIowzTRPvsQ4iCrfx3vOyEXM4Nn6Rh4SlMKLAgMBAAECgYB0Edy/KxU6NL91Z6VPLxUX1T/yJoPL+CnmmloE2eU0kFOstFsXjal/zi2cpr4NX6eoPznKS5qi+V5NRe2ZiBunP4SiN6WZvkwYL4XCZBElstdW3/qdV4FWtCgtBqpacfOam9dT+d0q2rA4nbbpXOWhICYKfaBBG+C8IPZGfZRh0QJBAO/lNDi62pL2spQl4To1QAZUdPK5WyIlc1NEuHlXc+asBhlwI5SHvoBHXQ8+oLl6Zmj0piS9bAUu6sJB1Zj+WSkCQQCtcqGU0H645m1UzuC/Xxonnd//6eDXHdnMiOFnWdlJ9t2MhJ4qUfBmN+XH0bej+HvRl2DHPhKsJ5UegKmI7RCTAkEA2Gu69QL9dWBCMw0JZ+3qWMuQxfkakm+e3xw8IJwY352J0yEruC/OWQQInFwvu6UFBuLPkI2jCfoNqDqkbGXqIQJBAIBvXskEbqHaN2FSY8gx0vs9A47MD6sbNpknTsmqFaWYgMu5tCkgTcRTZfpGCBcKPB2iW46OH2ONV/WjTmbPLLMCQQCKMAapcf110Kwe5H6VapWD+zC0I2nFLYYF2g/ugaNvT0udASLnEmWZLeTR5nUcfaEfwci4B4hJUAwrPJQYvgs=` | 0x82bc CFSTR |
| Keychain（cdid） | service `CXUDIDService`、account `CXUDIDAccount2`、`kSecClassGenericPassword`、保存前设 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` | 0x86ac |
| OpenUDID | NSUserDefaults 键 `OpenUDID`、`OpenUDID_appUID`；剪贴板名 `org.OpenUDID.slot.0…99`；剪贴板类型 `org.OpenUDID`；opt-out 键 `OpenUDID_optOutTS` | 0x6684/0x6178/0x6224/0x6e38 |
| CustomizedConfig.plist（宿主） | `ApiVersion=342`、`appIsDistributionVersion=true`、`appVersionTag=1000`（另有 `facilityGroupAreaOption.productID=3` 疑似 proId 来源） | bundle 实测 |
| 主包 Info.plist | `CFBundleIdentifier=com.ssreader.ChaoXingStudy`、`CFBundleName=ChaoXingStudy`、`CFBundleShortVersionString=7.0.1`、`CFBundleVersion=202609161500` | bundle 实测 |
| 日志（SDK 内部 __LINE__） | 115/120（encryptClientInfo）、132（decryptClientInfo）、145/156（jsauth）、170（encryptString）、184（decryptString）、213（verify）、273（sign）——可当源码行号指纹 | 各方法 writeLog 调用 |

---

## 7. 主程序如何使用它（线索 + 待确认清单）

### 7.1 已证实（`/tmp/xxt/objc-dump.txt` selrefs 区、`/tmp/xxt/xxt-strings.txt`）

- 主二进制 `__objc_selrefs` 引用的 CXSecurityUtils 选择子**恰好 6 个**：`configCXSecurityUtilsWriteLog`（L2381473）、`decryptClientInfo:`（L2384425）、`encryptClientInfo`（L2387816）、`getCXDeviceUDID`（L2390063）、`getGlobalUserAgent:`（L2390851）、`jsSignWithParameters:`（L2398012）。**`jsSignWithSrcStr:`/`getFormStrWithParameters:`/verify 族/`encryptString:publicKey:` 不在 selrefs 里**——纯框架内部使用。
- 盐、`Mobile/15E148`、`(@Kalimdor)`、`ChaoXingStudy_3_` 等字面量**只存在于框架二进制**（主程序全文件字节扫描 0 命中）→ UA 构造完全委托给 SDK，无第二份实现。
- 主二进制存在类 **`CXNetSecManager`**（classlist name @0x103b30269，33 个方法，遵守 `NSURLSessionDelegate`）——疑似网络层安全挂载点（注入 UA/clientInfo 头？）。其方法表是 relative method list，文件级 otool dump 反解不出方法名，**需主库 IDA 确认**。
- 字符串簇 `…kUserAddFontSize\0proId\0isDistVer\0UserAgent\0…`（文件偏移 ≈0x3ec73a8 区）——getGlobalUserAgent 参数字典的构造点就在附近；同区还有 `proIdStr=%@`、`usercontact/touserpage?proId=1`、`%@?proIdStr=%@` 与属性 `V_proIdStr`（`T@"NSString",C,N,V_proIdStr`）。
- 端点字符串：`apis/message/addClientInfo`、`apis/message/getClientInfo`（clientInfo 密文上行/下行接口）；选择子 `addClientInfo`、`getClientInfo`、`getClientInfo:WithCompletion:`。
- JS 桥相关类：`CustomWkJSBridge(+Delegate)`、`MoocWkJSBridge`、`XueBanJSBridge(+Delegate)`、`MQPWKJSBridge`、`jsBridge:didReceivedNotificationName:userInfo:fromWebView:`、`shouldLoadJSBridge`、`jsKey`、`jsAuthStatusWithUserInfo:`、`jsUseBackup`——jsSign 的消费场景。

### 7.2 待主库 IDA 确认的问题清单

1. `getGlobalUserAgent:` 的调用方在哪：参数字典 `proId/apiVersion/isDistVer/language/CXBundleShortVersionString` 各自取值链（proId 是否=`facilityGroupAreaOption.productID`/运行时下发；language 是否跟随 App 内语言设置；CXBundleShortVersionString 是否给内测版传与 Info.plist 不同的值）。
2. UA 挂载点：全局 HTTP 默认头，还是仅 WKWebView `customUserAgent`（字符串簇里有裸 `UserAgent` 键，倾向后者/两者都有）。
3. `CXNetSecManager` 33 个方法做什么（是否就是上述注入点/是否含环境检测——SDK 内没有，但主程序可以有）。
4. `apis/message/addClientInfo|getClientInfo` 的请求/响应字段形态（密文字段名、verifyClientInfoWithSignStr 的对应关系——注意 verify* 不在 selrefs，签名回验可能不做或由服务端单向校验）。
5. `jsSignWithParameters:` 的具体调用场景（哪个 JS 桥协议、参数字典的键集）与 K3 签名的服务端校验逻辑。
6. `decryptClientInfo:` 的调用方（服务端是否有"私钥加密下发"的数据）。
7. `configCXSecurityUtilsWriteLog` 注册的日志落地方式（是否有上报）。

---

## 8. 附：本报告验证产物

- `/tmp/xxt/cxsec-verify/jspriv.pem`（重建的 K3 私钥，BEGIN RSA PRIVATE KEY 头包 PKCS#8，openssl 解析=1024bit）、`js.pub/client.pub/jsauth.pub`（三个公钥，modulus 已互比）。
- 签名往返：`openssl dgst -sha256 -sign jspriv.pem` ↔ `js.pub` verify = OK（§5.2 示例值）。
- NSString hash 向量与结构实验脚本（§3.4，`nsstringhash*.swift`）。
