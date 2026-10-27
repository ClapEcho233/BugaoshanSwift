# 创高体育 iOS 5.2.7 完整逆向报告（CGTY.app）

> 2026-10-27。样本：`build/com.chinahzchingo.huake_5.2.7_und3fined.ipa`（用户提供的砸壳 dump）。
> 方法：纯静态——`otool -oV` ObjC 元数据、`strings -a -t x`、Xcode llvm-objdump 定点反汇编、IDA Pro 9.1 headless（自动分析 + Hex-Rays 批量反编译 892 个函数）。全程未向 chingo/学校服务器发送任何请求。
> 本文是五份专项报告的综合（子报告在本目录 `chingao-ios-reverse/`）；所有结论均附类/方法/vmaddr 证据，抽查项由父会话独立复核。

## 0. 样本与产物索引

| 项 | 值 |
|---|---|
| Bundle | `com.chinahzchingo.huake`，显示名「创高体育」，版本 5.2.7 (build 4)，CFBundleName=zdty（ZDTY 构建模板改包而来） |
| 二进制 | `Payload/CGTY.app/CGTY`，arm64 单架构，27MB，**cryptid=0（已解密）**，完全 strip，纯 ObjC ≈1785 类，min iOS 9.0，SDK 18.2 |
| API 根 | 硬编码 `https://tyapp.chingo.cn/cgapp`（全品牌共用）；登录选校后各校业务走 `serverUrl` |
| 多品牌 | 一份二进制 6 品牌（Chingo/ZDTY/XJTY/HKTY/XGDTY/BJWGYTY）：bundleId 白名单（7 个，不匹配 `_exit(0)`）+ 编译期常量 `fetchTargetType`（本包恒 0=创高）选 config plist |

工作区产物（重机重启会丢，已打包 `build/chingao-ios-reverse-artifacts-2026-10-27.tar.gz`）：

| 路径 | 内容 |
|---|---|
| `/tmp/chingao-ios/Payload/CGTY.app/` | 解包 App |
| `/tmp/chingao-ios/objc-dump.txt` | otool -oV 全量 ObjC 元数据（类→方法→imp 地址映射） |
| `/tmp/chingao-ios/cgty-strings.txt` | strings -a -t x（vmaddr ≈ 0x100000000 + 文件偏移） |
| `/tmp/chingao-ios/ida/CGTY.i64` / `CGTY.asm` | IDA 数据库（366MB）/ 全量反汇编文本（314MB） |
| `/tmp/chingao-ios/report/ida-export/` | 892 个 Hex-Rays 伪代码 .c + index.md 索引 |

## 1. 核心结论速览（与 Android 3.0.1 对照）

| 项 | Android 3.0.1（已实现于守护） | iOS 5.2.7（本次逆向） |
|---|---|---|
| 登录 | POST `/api/f/v6/login`，password=base64(AES-128-ECB(口令,"6d3121b650e42855")) | **完全相同**（同一端点、同一 password key、同 randomCode/provinceCode） |
| token | 5 段点分：[0..2]=cgAuthorization、[3]=secret、[4]=到期 | **完全相同**（`0x100137c0c` 登录成功块逐段拆分） |
| `app-key` 头 | `azk3t4jrcfm5772t`（学校发现 `cgsoft`） | **相同**，同样双值（白名单匿名接口 `cgsoft`，`0x100070d54`） |
| `sign` 头 | SHA256(material‖path‖business‖ms_be64‖reverse(material)) + 固定位置插 5 字符（12/28/36/38/58） | 登录态：**C++ 混淆签名器 `sub_100BB7B4C`**（secret 参与、splitmix64 时间戳种子、运行时拼 AES S 盒解出内部密钥、自定义 64 字节分组摘要、**同样在 12/28/36/38/58 插 5 个字符**——同族实现但摘要与密钥派生不同，未逐位复刻）；匿名：`MD5(key‖apiStr‖k1v1k2v2…‖ts‖" "‖key)`，**与 Android legacySign 同构**（两把静态 key 同值：`6d31…48e4`/`262b…f14f`） |
| `timestamp` 头 | seg1(毫秒)（SplitMix64 终结式） | 登录态取签名器输出第 2 段（秒级时间戳经混淆）；匿名取毫秒。**iOS 无 `seg1` 字符串/概念** |
| `v1` 头 | 保存序列=MD5(里程)，其余=MD5(毫秒) | 代码同构但特例挂在常量 `/api/l/v6.1/savesports` 上（残留端点，实发 v7），**实际所有请求 v1=MD5(毫秒)**；`HEADER_V1_KEY`(里程) 写入但现路径不消费（`0x100119c48`）。守护沿用 Android 口径（保存带 MD5(里程)）已被服务端接受，无需改 |
| `client` 头 | 明文 JSON `{"heap":"0","root":"0","t":"…"}` | **AES-128-ECB-PKCS7+Base64** 的 `{"s":"…","root":"…","t":"…","heap":"0","b":"…"}`（key=secret[:16]，兜底 `1234567890asdfgh`）；多出 `s`（__RESTRICT 段检测）、`b`（bundleId 白名单/重打包检测）；`root`=越狱路径检测（`0x100119cf8`） |
| `imei` 头 | UUID(androidId.hashCode 派生)，持久化 | **IDFV UUID**，首次启动生成后存 Keychain（`kSecClassGenericPassword`, service=account=`"UER_UUID"`），重装不变（`AppDelegate initLogin`） |
| UA | `cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)` | `CGTY/5.2.7(Linux;iPhone 16.1;iPhone iPhone14,3)`——executable 名打头、**自报 Linux**、机型来自 `getCurrentDeviceModel`（`0x10006cac8`，已复核格式串与参数） |
| `phoneVersion` 载荷字段 | `M2012K11AC,33,13|3.0.1`（机型,SDK,系统|版本） | **`机型(逗号→点),iOS版本,imei|App版本`**，如 `iPhone14.3,16.1,<UUID>|5.2.7`——**imei 嵌在 phoneVersion 里**（`0x1000ff1c4`） |
| 载荷加密 | jsonsports=Base64(AES-128-ECB(JSON, secret[:16])) | 相同；**另有一条路径**：`/api/l/v6/sportMinute/save`（自由跑）用**写死 key `6d3121b650e42855`**（`-[MinRunningViewModel uploadRecords:] 0x1001ad0c0`）；`/api/l/v7/savesports`（+prejudgment）用 secret[:16] |
| coordinate 值类型 | Gson number（`s: 10.9`） | **全字符串**（`"s":"%f"`），室外点格式：`,{"a":"%lf","v":"%@","o":"%lf","t":"%llu","s":"%f","ac":"%f","d":"%lf","da":"%f","st":"%i","sta":"%i"}`（`ParserPointStrTool makeActivePointStr… 0x1000129fc`） |
| coordinate.s 单位 | km/h（多普勒×3.6，两位小数） | **同为 km/h**：`judgeTool getSpeed` 用 2 秒位移换算（`位移m/1000/0.000556`＝×1.8，`0x100037170`），与场地 maxSpeed/minSpeed（km/h）比较；格式 `%f` 六位小数。**旧 cg-api 资料「iOS 是 m/s」应弃用**（records dump 里的 m/s 值是守护旧载荷的服务端回显，非官方 iOS 客户端数据） |
| coordinate.t | 首点 t=0 占位，其余绝对毫秒 | **无 t=0 占位，全部绝对毫秒**（`timeIntervalSince1970×1000`）；另有无 `a/o` 的步数模式格式（`"s":"%.2f"`）与无 `st/sta` 的变体 |
| 载荷独有键 | `indoor:0`（数字）恒在 | **无 `indoor`**；多出 `currentDate`（字符串）与 **`virtualGps`**（int：`altitude==0 且 verticalAccuracy==-1` 的定位回调计数，iOS 模拟定位指纹，`-[HXHTool timerAction:] 0x10014362c`）；`routePolylineBh` 键恒在（可空串），`randomPointStr` 空时整键省略（与 Android 省 null 一致），`sportImages` 仅带照片时 `"1"` |
| 数值字符串形态 | Java Double.toString 最短表示 | `%.2f`（max/min）、`%f`、`%@` 定长格式，无 `.0` 整值形态 |
| 传感器 | 10Hz 三轴合模，gzip+base64，query+octet-stream 单部件 | **10Hz CoreMotion 加速度合模**（CMPedometer 计步 + accelerometerUpdateInterval=0.1，≤36000 样本≈1h，FMDB `RecordTableList.sensor` 列）；**双通道**：`/api/l/v7/upload/sensorZipFile`（gzip→base64→写 `<sportId>.txt`→multipart 文件部件，mimeType **`image/txt`**——即旧抓包记载的 iOS 形态）与 `/api/l/v7/upload/sensorFile`（表单 `sensorFile`=base64(AES(payload,key)) 降级） |
| `POST /api/l/v6/issue` | 保存前固定一次（「结束序列」，语义未知） | **语义澄清：token 刷新端点**——`TokenUtils checkToken` 发现三元组过期时 POST，响应 `data="token.secret.timestamp"` 直接更新凭据（`0x10004ac20`）；Android 官方保存前调用它=提交前刷新 token，不是神秘结束信号 |
| 凭据存储 | — | token/secret 明文 NSKeyedArchiver `Documents/AuthModel.arc`（无 Keychain、无加密）；账号口令 NSUserDefaults 仅 Base64 |
| 安全面 | — | **无 SSL pinning**（AFSSLPinningModeNone + ATS `NSAllowsArbitraryLoads`）；启动 bundleId 白名单不匹配 `_exit(0)`（两处闸门）；导出集内未见 ptrace/反调试；WKWebView 有 `encrypt` JS 桥（H5 可调原生加密） |

## 2. 端点全景（节选，全表见 `chingao-ios-reverse/01-endpoints.md`，约 120 个）

运动主链（realm=serverUrl，`/l/` 需登录态）：

```
学校发现  GET  /api/school?page=-1                （主根，一次性）
学校详情  GET  /api/v2/school/detail?schoolId=     （写 serverUrl/provinceCode/randomCode）
登录      POST /api/f/v6/login                     username/password/randomCode/provinceCode
token刷新 POST /api/l/v6/issue                     （无参；data="token.secret.timestamp"）
场地      GET  /api/l/v6/sporttype?uid=
时段      GET  /api/l/v6.1/sporttype/inSportTime?sportTypeId=
校时      GET  /api/l/v6/currentTimeMillis
申请ID    GET  /api/l/v7/sportsId
预判      POST /api/l/v6.1/prejudgment             jsonsports
保存      POST /api/l/v7/savesports                jsonsports（60s 超时）
自由跑存  POST /api/l/v6/sportMinute/save          jsonsports（固定 key 加密！15s）
传感器    POST /api/l/v7/upload/sensorZipFile      multipart + image/txt
         POST /api/l/v7/upload/sensorFile          表单 AES 降级
照片      POST /api/l/v6/uploadpic                 multipart
人脸      GET  /api/l/v6/face/getFaceCode；POST /api/l/v7/face/register（multipart）
打卡凭据  POST /api/l/v6/sports/uploadAuthInfos    multipart
成绩      GET  /api/l/v7/sportlist?type=&xh=；GET /api/l/v7/sport/detail?sportId=&term=
学期汇总  GET  /api/l/v6/termSportTotal?xh=
防作弊文案 GET /api/l/sport/tip
```

其余：首页/个人（getConfig/models/termlist/quick_access…）、IM/融云、活动考勤（kaoqin/*）、教师端 ED（serverEDUrl 域，考勤/成绩/体质/授权课表等约 40 个）、H5 WebView 页（远端 H5 + 21 个 JS bridge handler）。

## 3. 请求头与签名细节

### 3.1 登录态（apiStr 含 `/l/`）—— `+[BaseNetTool setHeadersWithAPiStr:…]` @ `0x100070894`

`sign` = `+[SignUtil signWithParams:withApiStr:withSecret:]`（`0x1001f2dfc`）：params 筛空值→按 key 升序→拼 `k=v&…`→`"apiStr?串"`→C++ `sub_100BB7B4C(secret, msg)`→输出 `|` 分隔 4 段，取 `[3]`=sign、`[1]`=timestamp。C++ 签名器要点（`0x100BB7B4C`，~700 行重度混淆）：

- 秒级 chrono 时间戳 ÷ splitmix64（常量 `0xBF58476D1CE4E5B9`/`0x94D049BB133111EB`）做种子，vrev64 写入 8 字节时间戳缓冲；
- 硬编码散布字节拼 32 字节 AES key，解出 0x41 字节密钥块（前 20 字节对齐校验剥掉）→ 内部密钥；
- 查询串切 ≤500 字节段，qsort 排序回拼；签名缓冲 = `内部密钥 ‖ api?sortedParams ‖ ts(8B 小端反转) ‖ reversed(内部密钥)`——**与 Android sign 的拼接结构同族**（Android：material‖path‖business‖ms‖reverse(material)）；
- 摘要为自定义 64 字节分组/8×32bit 状态压缩函数（无标准 MD5/SHA 常量，疑为运行时生成常量），输出 64 hex；
- 在固定下标 12/28/36/38/58 插入 `protocol_version` 字符串的 5 个字符——**位置与 Android 插 `1/9/9/s/t` 完全一致**（Android 实际插入下标换算后同为 12/28/36/38/58）；iOS 插入的具体字符值未提取（残留工作）。

其余头：`timestamp`=sign[1]；`User-Agent`=`CGTY/5.2.7(Linux;iPhone <iOS版本>;iPhone <机型>)`；`app-key`=`azk3t4jrcfm5772t`；`cgAuthorization`=token 前三段；`imei`=IDFV UUID；`v1`=MD5(毫秒)（见 §1 表）；`client`=加密环境检测 JSON（见 §1 表）。

### 3.2 匿名（不含 `/l/`）—— `setHeadersWithoutToken:` @ `0x100070d54`

白名单接口（school/school detail/weather/h5model/getRoute/feedback/version/phoneset…）用 key `6d3121b650e42855976d0f70dd2048e4` + `app-key: cgsoft`，其余用 `262b6c001ea05beceb9d560be1dbf14f` + `azk3t4jrcfm5772t`；`sign = MD5(key ‖ apiStr ‖ k1v1k2v2… ‖ 毫秒ts ‖ " " ‖ key)`（参数按 key 排序、无 `=`/`&` 连接、尾随空格）——与 Android legacySign 同构。登录 `/api/f/v6/login` 走此路径。

### 3.3 硬编码密钥总表（均按 vmaddr 从文件读出验证）

```
azk3t4jrcfm5772t                app-key（业务）
cgsoft                          app-key（学校发现/白名单）
6d3121b650e42855                登录口令 AES key（两端相同）
6d3121b650e42855976d0f70dd2048e4 匿名 sign key A（=Android mainSecret）
262b6c001ea05beceb9d560be1dbf14f 匿名 sign key B（=Android loginSecret）
1234567890asdfgh                client/上传 AES key 兜底（secret<17 字符时）
```

Android 的 `ad8dad28…232a` 签名密钥在 iOS 二进制**不以明文出现**（C++ 侧运行时拼装/加密隐藏）；iOS AES 全部为 **AES-128-ECB-PKCS7**（`-[NSData AES256EncryptWithKey:]` 名不副实：keyLength=0x10、无 IV，`0x10001d1d0`）。

## 4. 上传载荷（jsonsports）

构造链：`+[NetTool getSportDataStr:] 0x1000ff1c4`（字段格式串）→ `getParStr:isHavePhoto: 0x1000ff0f8`（外层 `{…,"coordinate":[…]}`，有照片时追加 `"sportImages":1`）→ AES+Base64 → 表单 `jsonsports`。

iOS 字段全集（键序即格式串顺序）：`xh, sportId, currentDate, calorie, odometer, avgSpeed, activeTime, beganPoint, endPoint, isValid, planRouteName, modementMode(拼写错误保留), routePolylineBh, endTime, beginTime, routeId, phoneVersion, alreadyPassPoint, name(=姓名xm), stepCount(%i 数字), isValidReason, pace, avgPace, lastOdometerTime, minuteSpeed, maxSpeedPerHour(%.2f), minSpeedPerHour(%.2f), stepMinute, alreadyPassPointResult, needPassPointCount(%lu 字符串), [randomPointStr 空时省略], virtualGps(%i)`。

- `maxSpeedPerHour/minSpeedPerHour`：iOS 为 `%.2f` 定长；records dump 里疑似 iOS 真机记录（max 16.45/17.10、min 可为 "0.00"）表明 **iOS 语义是真实最大/最小 km/h，无 Android 的 ÷5 窗口缺陷**——服务端对两平台载荷按不同口径预期（或按 phoneVersion/clientInfo 分流）。
- `calorie`：字符串（Android 为数字）。
- `currentDate`：iOS 恒带（Android 3.0.1 无此键；服务端回显会填成 endTime）。
- `virtualGps`：模拟定位嫌疑计数（详见 §1 表），正常真机跑恒 0。

## 5. 对守护（server/internal/chingao）与原因码 24 排查的影响

1. **`coordinate.s` 单位疑云终结**：iOS 官方客户端也是 km/h（位移×1.8 换算，与场地限速同单位比较）。旧 cg-api 资料「iOS 抓包 s 为 m/s」的记载**不再可信**（本 dump 里的 m/s 值是守护 2026-10-26 修复前旧载荷的服务端回显）。守护 2026-10-26 的 km/h 修正对两端都成立。
2. **issue 语义澄清**：`/api/l/v6/issue` 是 token 刷新端点。Android 官方「结束序列先 issue」＝提交前刷新 token；守护现有实现（提交序列先 issue 一次、失败仅记 diagnostics）与两端官方行为相容，无需改。
3. **iOS 真机记录也判 24 → 账号级假设增强**：本 dump（账号 2025141530009）里 10-24/10-27 两条疑似官方 iOS 真机手动跑（stepCount 0/2601、max 16.45/17.10 真实语义、min "0.00"）同样 `tip=数据异常`——载荷形态与守护完全不同的官方客户端也被拒，支持「账号/设备层标记」假设（audit 文档 A.11）。同时注意：iOS 真机载荷的 maxSpeed 语义（真实最大值）与 Android（÷5）不同，说明服务端判定不依赖跨平台一致的 max 口径。
4. **设备维度风控存在**：服务端记录有 `changePhoneCount`/`clientInfo` 字段；iOS 的 imei（IDFV，跨重装稳定）还嵌在 `phoneVersion` 里二次出现。守护当前随机持久化 UUID 形态 imei 与两端官方都不同源——若后续对齐设备层，可考虑按官方 iOS 形态（IDFV）或 Android 形态（androidId 派生）生成，但**无证据表明 imei 形态是 24 的因素**（audit 已排除「重启换 imei」）。
5. **若将来要发 iOS 形态载荷**（未实现，仅可行性）：需 ① 逐位复刻 `sub_100BB7B4C` C++ 签名器（约 700 行混淆代码，含自定义摘要与隐藏密钥派生——当前最大缺口）；② client 头改 5 字段加密形态；③ coordinate 全字符串 + 无首点 t=0 + 无 indoor + 带 currentDate/virtualGps；④ UA `CGTY/5.2.7(Linux;iPhone …)`、phoneVersion 四段含 imei；⑤ 传感器走 multipart `image/txt` 形态。**服务端已验证接受 Android 形态**（测试账号 2026-10-26 通过保存门），故无必要切换。

## 6. 残留工作 / 未完全复刻项

1. **C++ 签名器逐位复刻**：输入/输出/缓冲布局/插入位置已还原，摘要函数与密钥块解密未到可离线重算程度；iOS 插入的 5 个具体字符值未提取。
2. SignUtil 输出 `[0]`/`[2]` 字段语义未判定（客户端只消费 [1]/[3]）。
3. iOS `sportMinute/save`（固定 key 加密）与 `savesports` 的服务端校验差异未测（无网络验证，纯静态）。
4. 低优先级：Assets.car（49MB）未清点、TNN 人脸模型细节、JS 桥 21 个 handler 的参数协议、`getCurrentDeviceModel` 返回值逐字验证（UA 模板已验证）。
5. 各专项报告自带的「未完成/待验证」清单：01 §6（9 项）、04 §5（10 项）。

## 7. 子报告目录

| 文件 | 内容 |
|---|---|
| `chingao-ios-reverse/01-endpoints.md` | ~120 端点总表（8 大类）+ 调用点/参数/header 构造 |
| `chingao-ios-reverse/02-crypto.md` | 加密/签名全还原（密钥表、AES/MD5、client/v1/sign、登录、token、存储） |
| `chingao-ios-reverse/03-decompiled.md` | IDA 反编译覆盖说明 + 关键路径伪代码摘录 |
| `chingao-ios-reverse/04-resources.md` | 多品牌体系、资源全景、JS 桥、records-dump 89 字段语义表、安全面 |
| `chingao-ios-reverse/05-android-baseline.md` | Android 3.0.1 协议基准表 + iOS 必查差异清单（47 项，本文 §1 已逐项落定） |
