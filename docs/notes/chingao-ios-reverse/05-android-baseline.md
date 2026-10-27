# 05 · 创高 Android 3.0.1 协议基准 与 iOS 5.2.7 必查差异清单

> 用途：守护服务端（`/Users/clapecho233/Files/Vibe/BugaoshanSwift/server/internal/chingao/`）已按官方 APK（`net.crigh.cgsport` v3.0.1，versionCode 119，2026-10-26 动态脱壳逆向）完整实现并验证 Android 协议。本文 A 部分是 Android 基准表，B 部分是 iOS 5.2.7（dump：`com.chinahzchingo.huake` 5.2.7 build 4）逆向时要逐项核对的差异清单。iOS 发现逐项对照本表，凡不一致处单独记录，不要用 Android 基准"脑补" iOS 值。
>
> 证据边界：A 部分全部来自仓库源码/测试/fixture 与 `docs/notes/chingao-anomaly-audit.md`（重点「2026-10-26 官方 APK 完整逆向与载荷对齐」及文末两节）；B 部分标注「待证」的均为尚未证实项，附带的"dump 线索"只是字符串/回包层面的初步观察，不能当作已证结论。

---

## A. Android 3.0.1 协议基准表

### A.0 证据来源

| 来源 | 说明 |
|---|---|
| 官方 APK 动态脱壳（`/tmp/chingao-unpacked/`，2026-10-26） | 载荷组装 `UploadJsonSports.build()`、坐标 `AMAPLocationService_`（高德 `setInterval(2000)`）、汇总 `m2270/m2251/m2202/m2249`、网络层 `DeviceUtils(C0713)`/`RetrofitFactory(C0629)`、传感器 `C1187/RunnableC1193`、`TokenIssueUtils.m4487` |
| 守护实现 | `server/internal/chingao/{client,sign,seg1,android,track,sensor}.go`（含 `_test.go`） |
| 独立向量 | `testdata/protocol-vectors.json`（13 条请求向量，Python sign.py/seg1.py + PyCryptodome 独立生成）；`testdata/android-payload-schema.json`（33 顶层字段契约） |
| 排查记录 | `docs/notes/chingao-anomaly-audit.md`、`docs/chingao-guardian.md` |
| APK 逆向详报 | `docs/notes/chingao-apk-reverse.md`（类名→行为映射、风控面、时序；本表引用其 §4–§9） |

### A.1 基础地址、回包外壳与错误码

| 项 | Android 3.0.1 基准 |
|---|---|
| SCU 业务基地址 | `https://tyapp-scu.chingo.cn/cgapp-server/`（所有业务端点挂在 `/cgapp-server/api/...` 下） |
| 官方/学校发现基地址 | `https://tyapp.chingo.cn/cgapp/`（学校发现走 `/cgapp/api/school`） |
| 回包外壳 | `{"code":200,"data":…,"message":"OK"}`；`code=200` 才算接口成功 |
| 认证失效 | HTTP 401/403，或外壳 code 401/403/**2001**（兼容数字/字符串）→ 重登一次 |
| 签名类错误码 | -100 / -201 / -300 / -302（时间戳/sign 校验失败；历史真实 24 事件里从未出现，均为外层 200 + 业务对象原因码） |
| 传感器 zip 正常回包 | `{"code":200,"data":"-1","message":"OK"}` —— `data:"-1"` **是正常成功形态**（cg-api API.md §6.4），不是拒绝 |
| 重定向 | 不跟随（`http.ErrUseLastResponse`） |
| Cookie | 每次登录独立 CookieJar，与 token 绑定，接收上游轮换/删除/过期 |

### A.2 登录流程与端点

执行序列（守护侧，2026-10-26 起）：

```text
（每跑开始先丢弃缓存会话、重新登录一次，审计 chingao_login reason=run_start）
学校发现（SCU 参数已缓存则跳过；登录业务失败清缓存重拉）
→ POST /api/f/v6/login  → token + Cookie
→ 读场地 /api/l/v6/sporttype → 检查时段 /api/l/v6.1/sporttype/inSportTime
→ 生成并校验轨迹（本地）→ 申请运动 ID /api/l/v7/sportsId
→ 固定开始时间与完整载荷 → 等待实际 EndAt
→ POST /api/l/v6/issue（结束序列，失败重试 10 次不阻断）
→ POST /api/l/v6.1/prejudgment（预判）
→ POST /api/l/v7/savesports（保存；三项预判非全通过则不保存）
→ POST /api/l/v7/upload/sensorZipFile（失败降级 /api/l/v7/upload/sensorFile）
→ GET /api/l/v7/sportlist 确认入库
```

官方真机行为：**跑步期间对创高服务器零请求**（仅高德 SDK 自身流量）；`api/l/v7/sportsId` 在**开始跑步前**申请；正常时钟下每次提交前都先发一次 `api/l/v6/issue`（无参；时钟偏移异常时跳过）。保存成功后、传感器上传前，若有照片/人脸（sportType=5）先上传图片。业务码 2001 → 官方 App 只提示手动重登，**无自动重登网络层**（守护侧有按需重登+每跑重登）。其他无关上行：推送绑定 `api/l/v6/u/update/deviceToken`、融云 `api/l/v6/ryuser/gettoken`、IM 计数 `api/l/v6/im/chatpush/record/count`；防作弊文案 `GET api/l/sport/tip`。

#### 学校发现（一次性，结果缓存）

- `GET {official}/api/school?page=-1&app_key=cgsoft&timestamp=<毫秒>&sign=<legacySign>`
- legacySign = `MD5(mainSecret + "/api/school" + "page-1" + timestamp + " " + mainSecret)`，`mainSecret = 6d3121b650e42855976d0f70dd2048e4`
- 请求头：`App-Key: cgsoft`、`Timestamp`、`Sign`、`V1=MD5(毫秒)`、`Client:`（空串）、`imei`、UA
- 响应：学校数组；取 `code=="SCU"` 的 `provinceCode`/`randomCode`。官方 App 实际是两步：`GET /api/school?page=-1` 取列表入库，选校后 `GET /api/v2/school/detail?schoolId=` 取 `SERVERURL/provinceCode/randomCode`；**仅安装/选校时调用，非每次登录**。守护实现直接用列表项中 SCU 条目。**响应里的 `serverUrl` 不采纳**（地址只能来自可信配置）
- SCU 参数静态（fixture 实值 `provinceCode=51`、`randomCode=22`，线上以学校发现返回为准），首次拉取后缓存在 Client 内；登录业务失败时清缓存下次重拉。官方 App 只在选校时拉一次

#### 登录

- `POST {scu}/api/f/v6/login`，`application/x-www-form-urlencoded`，字段（签名前 6 个参与 MD5，后 3 个附加）：

| 字段 | 值 |
|---|---|
| `username` | 学号 |
| `password` | `Base64(AES-128-ECB(明文密码, key="6d3121b650e42855"))`（PKCS7） |
| `version` | `3.0.1`（appVersion） |
| `userAgent` | 与 HTTP UA 同串：`cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)` |
| `provinceCode` | 学校发现所得（SCU=51） |
| `randomCode` | 学校发现所得（SCU=22） |
| `sign` | `MD5(loginSecret + "/api/f/v6/login" + business + timestamp + " " + loginSecret)`；`loginSecret = 262b6c001ea05beceb9d560be1dbf14f`；business=上述 6 字段按 key 排序拼接 `key+value`（value 不做 +→空格替换） |
| `app_key` | `azk3t4jrcfm5772t` |
| `timestamp` | 毫秒时间戳字符串 |

- 头：`App-Key: azk3t4jrcfm5772t`、`Timestamp`、`Sign`、`V1=MD5(timestamp)`、`Client:`（**空串**——首装 SECRET 为空，官方 m4593 substring 异常被捕获后置空）、`imei`、UA
- 响应 data：`{token, info:{uid,xh,xm,xb}}`

#### token 结构（5 段，点分隔）

| 段 | 用途 |
|---|---|
| 0..2 | 拼成 `cgAuthorization` 头的值（**只取前三段**） |
| 3 | base64 的 secret：解码后必须 52 字节；`secret[:16]` 是载荷/传感器/明文 client 头的 AES-128-ECB key |
| 4 | 毫秒到期时间；剩余 ≤30s 或上游 401/403/2001 时用已加密保存的密码重登 |

### A.3 请求头总表（业务请求）

| 头 | 构造（Android 3.0.1） |
|---|---|
| `User-Agent` | `cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)`（UA 用 MANUFACTURER+Build.ID：`Xiaomi/TKQ1.220829.002`；所有上游请求统一设置） |
| `imei` | **不是硬件 IMEI**。官方 `DeviceUtils`：`new UUID(androidId.hashCode(), ((long)androidId.hashCode())<<32).toString()` → 36 字符 UUID 形态（8-4-4-4-12 小写十六进制），**设备级长期稳定**（ANDROID_ID 取不到时退化为持久化的随机 UUID；示例 `ffffffff-cce7-2bea-cce7-2bea00000000`）。守护首次启动随机生成同形态 UUID 并持久化（`chingao_device` 表，清空创高数据不删除）；每次登录审计记录所用 imei |
| `app-key` | 业务 `azk3t4jrcfm5772t`；学校发现 `cgsoft` |
| `cgauthorization` | token 前三段（仅已登录业务请求） |
| `timestamp` | `seg1(毫秒)` 的十进制（uint64，见 A.4） |
| `sign` | SHA-256 混排 hex（见 A.4），覆盖 path+business+时间戳 |
| `v1` | `MD5(prefs.key_v1)`；key_v1 为空时 `MD5(当前毫秒)`。key_v1 在 `UploadJsonSports.build(z=true)` 时写为**本次里程字符串**（如 "3.04"），保存成功回调清空 → **保存序列期间 v1 = MD5(里程)**（protocol-vectors save 向量已核对），其余请求 = MD5(毫秒)。登录/学校发现也带 `V1=MD5(timestamp)` |
| `client` | `AES-128-ECB(key=secret[:16])` + base64。明文为**全字符串 JSON** `{"heap":"0","root":"0","t":"<毫秒>"}`，键序 heap,root,t；`heap` 仅在「进过上传页后用户离开该页」时为 "1"；`root` 为 su 探测结果（C5447，只进此字段、无独立上报）；其余场景（含登录、提交序列）恒 "0"。登录/学校发现时为**空串**（首装 SECRET 为空）。这是唯一客户端风控遥测通道 |
| `Content-Type` | 表单 POST：`application/x-www-form-urlencoded`；传感器 zip：`multipart/form-data; boundary=…` |

### A.4 签名与加密算法细节

| 算法 | 定义（`sign.go` / `seg1.go`） |
|---|---|
| `seg1(ms)` | SplitMix64 终结式：`x=(x^(x>>30))*0xbf58476d1ce4e5b9; x=(x^(x>>27))*0x94d049bb133111eb; x=x^(x>>31)`（uint64 回绕）→ 十进制作 Timestamp 头 |
| `secretMaterial(secret)` | base64 解码 token 第 4 段（须 52B）；AES-256-CBC，key=hex("ad8dad2869c5e017303e5f48858db3129bf4d07a47d85beaaaa9d26f436d232a")，IV=secret[4:20]，密文=secret[20:52] → 32B material |
| 业务 sign | `SHA256(material ‖ path ‖ business ‖ ms_be64 ‖ reverse(material))` 取 64 位 hex `h`，插入固定字符：`h[0:12]+"1"+h[12:27]+"9"+h[27:34]+"9"+h[34:35]+"s"+h[35:54]+"t"+h[54:]`（69 字符）。**path 不含 `/cgapp-server` 部署前缀** |
| GET business | query 按参考实现百分号编码（空格→`%20`，中文/`+`/`/` 均编码），再按 key 排序拼 `key+value`（value 取编码后原样） |
| POST business | 表单字段按 key 排序拼 `key+value`，**value 中 `+` 替换为空格**（线上表单 Base64 的 `+` 传输为 `%2B`，签名拼接时还原为空格——与真实表单解码一致） |
| legacySign（登录/学校） | `MD5(secret + path + business + timestamp + " " + secret)`（注意尾部空格） |
| 密码加密 | AES-128-ECB，key=`6d3121b650e42855`（16 ASCII），PKCS7，base64 |
| 载荷加密 | `jsonsports = Base64(AES-128-ECB(JSON字节, key=secret[:16]))`（PKCS7） |
| client 头加密 | 同载荷 key（secret[:16]）AES-128-ECB |

静态常量（Android 3.0.1，iOS 5.2.7 dump 字符串表中已见前四个，见 B.3）：

```text
appKey        = azk3t4jrcfm5772t
passwordKey   = 6d3121b650e42855
loginSecret   = 262b6c001ea05beceb9d560be1dbf14f
mainSecret    = 6d3121b650e42855976d0f70dd2048e4
signingKeyHex = ad8dad2869c5e017303e5f48858db3129bf4d07a47d85beaaaa9d26f436d232a
```

### A.5 业务端点一览（全部在 SCU 基地址下，路径即签名 path）

| 端点 | 方法 | 参数 |
|---|---|---|
| `/api/l/v6/sporttype` | GET | `gender=<1/2>&uid=<uid>` → 场地数组 |
| `/api/l/v6.1/sporttype/inSportTime` | GET | `sportTypeId=<id>` → "1"/"0" |
| `/api/l/v7/sportsId` | GET | 无 → 运动 ID（UUID 串） |
| `/api/l/v6/issue` | POST | **无参**（结束序列，保存前一次，失败重试 10 次不阻断，语义未知） |
| `/api/l/v6.1/prejudgment` | POST | 表单 `jsonsports=<加密载荷>`；回包三项 isvalid（≥3km / 2min~2h / 允许时段） |
| `/api/l/v7/savesports` | POST | 表单 `jsonsports=<加密载荷>`（同一份载荷；保存序列 v1=MD5(里程)） |
| `/api/l/v7/upload/sensorZipFile` | POST | query `sportId`、`sensorZipFile=<sportId>.txt`；multipart 单文件部件 `application/octet-stream` |
| `/api/l/v7/upload/sensorFile` | POST | 表单 `sportId`、`sensorFile=Base64(AES-ECB(样本JSON, secret[:16]))`（zip 失败的降级） |
| `/api/l/v7/sportlist` | GET | `xh=<学号>&type=1` → 记录列表 |
| `/api/l/v6/termSportTotal` | GET | `xh=<学号>` |
| `/api/l/v7/sport/detail` | GET | `sportId=<id>&term=<学期>` |

### A.6 UploadJsonSports 顶层字段（Android DTO 声明 33 键；自由跑实际发送 30 键）

`phoneVersion` 官方构造（C0781.m5005）：`Build.MODEL,SDK_INT,Build.RELEASE|versionName` = **`M2012K11AC,33,13|3.0.1`**（无厂商前缀；UA 另用 MANUFACTURER+Build.ID，两者字符串不同属正常）。

自由跑（无照片/无随机打卡/无路线编码）：`sportImages`、`randomPointStr`、`routePolylineBh` 为 null → **Gson 默认整体省略键**（不是空串/`"[]"`）。

| 键 | JSON 类型 | 值/语义 |
|---|---|---|
| `xh` | string | 学号 |
| `sportId` | string | `api/l/v7/sportsId` 申请所得 |
| `name` | string | 姓名（登录 info.xm） |
| `activeTime` | string | `"HH:MM:SS"`，实际运动时长 = round((末点偏移+按停延迟)/1000) |
| `beginTime` | string | `"YYYY-MM-DD HH:MM:SS"` 北京时间起跑 |
| `endTime` | string | 同格式；= beginTime + activeMs，**比最后一个坐标点 t 晚 0.5~2.4s**（按停延迟，官方 endDate 是点击结束时刻） |
| `calorie` | number | 每 5 秒分段累加 `round(体重×Δkm×1.036, 1)`，体重取服务器档案默认 **55.0**（见 A.8） |
| `odometer` | string | `round(总里程km, 2)` 的 Java Double.toString 形态（如 `"3.04"`；与 bean 旧值取大） |
| `avgSpeed` | string | `round(总m/秒×3.6, 2)` km/h（如 `"11.07"`） |
| `beganPoint` / `endPoint` | string | `"lat|lon"`，各自 Java Double.toString |
| `isValid` | integer | `1` |
| `isValidReason` | string | `""` |
| `planRouteName` | string | 场地名称 |
| `modementMode` | string | 场地 sportType 的字符串 |
| `routeId` | string | 场地 ID 字符串 |
| `phoneVersion` | string | `M2012K11AC,33,13|3.0.1` |
| `alreadyPassPoint` | string | `""`（自由跑） |
| `alreadyPassPointResult` | string | `""` |
| `stepCount` | integer | 总步数 = 末点 `sta` |
| `pace` | array | `[{km:"1",t:"05'15''"},…]` 每公里配速（见 A.8） |
| `avgPace` | string | `"05'25''"` = round(60/avgSpeed,2) 分钟拆位；≤0.7 km/h → `"00'00''"` |
| `lastOdometerTime` | string | `"HH:MM:SS"` 最后不足一公里的耗时（平台展示用）；**总里程恰为整公里时为空串 `""`** |
| `minuteSpeed` | array | `[{min:"1",v:"10.9"},…]` **整分钟边界的瞬时速度**，无不足一分钟末段条目 |
| `maxSpeedPerHour` | string | 官方缺陷语义 ≈ 瞬时速度÷5（见 A.8） |
| `minSpeedPerHour` | string | 同口径最小值；未记录时兜底 `"0.10"`，**从不出现 `"0.00"`** |
| `stepMinute` | string | 平均步频 `round(步数/round(秒/60,2), 2)` |
| `needPassPointCount` | string | `"0"`（字符串；自由跑无需打卡） |
| `indoor` | integer | `0`（数字；Android 携带，iOS 抓包省略——两者均被接受，见 B.4） |
| `coordinate` | array | 坐标点（见 A.7） |
| ~~`sportImages`~~ | (string) | 自由跑省略键；官方仅本地有照片时为字符串 **"1"**（不是数组/URL） |
| ~~`randomPointStr`~~ | (string) | 自由跑省略键；官方随机打卡模式（isRandomWayPoint==2）下是**对象数组** `[{id,latlng}]`，不是 `"[]"` 字符串 |
| ~~`routePolylineBh`~~ | (string) | 自由跑省略键 |

### A.7 coordinate 数组字段（SportLatLngBean；序列化键序 a,o,ac,d,da,s,st,sta,t,v）

| 键 | 语义 |
|---|---|
| `a` / `o` | 纬度/经度，**6 位小数**（GCJ-02） |
| `ac` | `aMapLocation.getAccuracy()` 原始 float（首点 0.0；常见 3~40；≥valid_gps_accuracy 默认 100 时 v=-1） |
| `d` | 该段位移：**原始 double 累计差**（`f1576 += …` 带浮点噪声，不做两位舍入）；仅 v=1 且直线距离 ≤30m 才累计；无效段为 0 |
| `da` | 累计里程：原始 double 累计 |
| `s` | **km/h**：`round(round(AMap速度 m/s, 2)×3.6, 2)`（C0796.m5108/m5109），独立于 d/时长（多普勒速度） |
| `st` | 距上一点的步数增量（硬件计步器） |
| `sta` | 硬件计步器累计步数（与 stepCount 自洽） |
| `t` | **首点 = 0**（三参构造器 `SportLatlng(lat,lng,1)` 纪元占位）；其余 = HandlerC1118 处理时刻 `System.currentTimeMillis()`，毫秒抖动、偶发回调丢失（+2s） |
| `v` | 1=有效；0=超速（>max_speed 默认 30）/暂停超时/出围栏；-1=精度差（仍上传） |

时间形态要点：相邻点标称 2000ms，但带毫秒级抖动（SDK 向调度间隔重锚定，累计漂移亚秒级）+ 约 0.6% 概率回调丢失（间隔接近双倍）；**endTime（按停）晚于末点 t 0.5~2.4 秒**。守护实现为均值回归抖动模型（`track.go simulateCoordinatesUntil`），非完美网格。其他官方规则：相同坐标连续重复不记点；暂停期不记点；`locationType ∈ 1..5` 之外丢弃；另有 AlarmManager 2000ms 广播保活（非加密采样）。

### A.8 汇总字段官方口径（容易做错的缺陷语义）

| 字段 | 官方 3.0.1 行为 |
|---|---|
| `maxSpeedPerHour` | **÷5 窗口缺陷**：m2251 只被 10 秒周期的 m2270 调用，窗口只累计 1 个样本却按 5 秒窗折算 → 数值 ≈ `round(瞬时速度/5, 2)`（跑者 11 km/h 时约 2.2），再与服务端场地 max_speed 封顶（达到限速时取限速值）。实测上游接受 2.44 |
| `minSpeedPerHour` | 同口径窗口最小值；只在严格小于当前 max 时记录；未记录时 build() 兜底 `"0.10"`，从不出现 `"0.00"`。实测 1.97 |
| `minuteSpeed` | m2202：**整分钟边界的瞬时速度**（km/h），无不足一分钟末段条目 |
| `pace[].t` / `avgPace` | C0813：分钟保留两位小数后按位拆分、秒位向下截断（显示每段丢 ≤0.6s，分段之和不精确等于总时长）；整公里穿越时刻按秒向上取整登记 |
| `calorie` | HandlerC1135：每 5 秒 `calorie = round(calorie + round(体重×Δkm×1.036, 1), 1)`；体重取服务器档案默认 55.0 |
| 数值字符串 | `String.valueOf(double)` = **Java Double.toString 最短表示**：`"3.05"`、`"8.5"`，整数值带 `.0`（如 `"174.0"`）。不是定宽两位小数 |

### A.9 传感器数据与上传（Android 形态）

- 采集：注册 `TYPE_ACCELEROMETER`，但采样由 Handler **每 100ms 读最近一次回调**三轴：合模 `sqrt(x²+y²+z²)`、`setScale(6, HALF_UP)`；100 样本/批（≈10s）落盘 `<外部存储>/sensor/<sportId>.txt`（`[v,v,…` 增量追加，结束补 `]`）；批数 >360（≈1 小时）自动停采；三轴全 0 的样本丢弃。样本数 ≈ 墙上时长×10（见下）
- 数据形态：JSON 数组 `[9.85471,…]`（10Hz 合模 6 位小数）；**采集窗口 = 首个有效定位 → 点击按停的墙上时长**（含定位等待与暂停静止段），样本数 ≈ 墙上时间×10 而非 activeTime×10
- 上传（`InterfaceC0745.m4880`，Android 形态）：
  - `POST /api/l/v7/upload/sensorZipFile?sportId=<id>&sensorZipFile=<id>.txt`
  - 正文 = **单一文件部件**：`Content-Disposition: form-data; name="<id>.txt"; filename="<id>.txt"`，`Content-Type: application/octet-stream`
  - 部件内容 = `Base64(gzip(样本JSON))`
  - 签名只覆盖两个 query 参数（GET 同口径）
- 正常回包 `{"code":200,"data":"-1","message":"OK"}`
- 失败降级：`POST /api/l/v7/upload/sensorFile` 表单 `sportId` + `sensorFile=Base64(AES-128-ECB(样本JSON, secret[:16]))`；再失败静默保留待补传（gyroUploadStatus=0，下次登录后逐条补）
- （对照）**iOS 5.2.7 抓包形态**（旧资料 §6.4）：multipart 里 `sportId`/`sensorZipFile` 是**文本字段**、文件部件 `Content-Type: image/txt` —— 与 Android 官方形态不同。守护 2026-10-26 起已改按 Android 形态发送
- 守护的合成波形是自建步态模型（支撑/腾空/摆臂），不是 iOS 样本拟合的近恒定 9.85 波形

### A.10 结束序列（点击按停后）

```text
[时钟偏移正常] POST api/l/v6/issue（无参；TokenIssueUtils.m4487，失败重试 10 次也不阻断，守护只记 diagnostics.issue_error）
→ POST api/l/v6.1/prejudgment（载荷同 savesports，同一份明文）
→ 60 秒确认框（里程/时长达标才继续）
→ POST api/l/v7/savesports（保存序列 v1=MD5(里程)）
→ [sportType=5 人脸 / 有照片] 上传图片
→ POST sensorZipFile（失败降级 sensorFile，再失败静默待补传）
```

- 跑步全程（首定位→按停）对创高服务器零请求（仅高德 SDK 自身流量）；`api/l/v7/sportsId` 在开跑前申请

### A.11 原因码 24：现状与已排除项（截至 2026-10-27）

**表现**：保存回包（外层 code=200）业务对象直接 `isValid=-1 / inValidReason=24 / checkStatus=-2 / tip=数据异常`；随后列表 `isValidReason=24`。`checkResult/customReason/changePhoneCount/clientInfo` 均空，计分字段（`avgGpsSim/distantLtPercent/credibilityScore/…`）通过与失败记录里全为 0，无信息量。24 的服务端定义未知。

**已排除**（有证据）：

- 签名/协议实现错误：13 条独立 Python 向量全对；真实 24 事件均为外层 200，未出现 -100/-201/-300/-302
- 「等满时长导致运动 ID 过期」：有效 Go 参考同样等待
- 预判与保存载荷不一致 / 保存回包被列表覆盖：回归测试锁定
- 「上传本次传感器后才无效」：两次失败里无效均出现在保存回包，早于传感器上传
- 末段耗时字段错误（lastOdometerTime）：修正后仍 24
- 载荷统计分布：7 次线上轨迹（含通过 5 次）距离/速度/步频/配速/精度同分布
- 180° 高速折返：线上闭合环路线最大转角 92°~131° 仍 24
- 上课时段冲突、NTP 时钟、定时波动
- 「重启换 imei」单独触发：10-19/10-22 重启后首跑均通过
- 10-24 部署改动协议载荷：该次部署未改 `internal/chingao/`

**转折与现状**：

- 2026-10-26 17:45 官方对齐载荷（s=km/h、÷5 语义 max=2.45/min=1.97、首点 t=0、st/sta 累计、走线漂移）+ 测试账号 **2023151470011 首次提交即通过保存门**（`isValid=1 / checkStatus=0 / 待审核`，列表 id=6151057）——证明 Android 基准载荷能过保存判定
- 主账号（2025141460044）是否解除未验证。本工作区 `records-dump.json`（2026-10-27 19:48 查询，账号 **2025141530009**）显示：该账号 10-27 13:49 用**新形态载荷**（首点 t=0/ac=0、s≈10.9 km/h、st 合计=stepCount、间隔 1906ms 抖动、max 2.44/min 1.94）**仍判 24**；同账号另有两条疑似真机手动跑（10-24 16:02，stepCount=0、avg 9.2、max 16.45；10-27 15:42，steps 2601、avg 8.1、max 17.10）**也判 24** → 「账号级标记」假设增强（待证：这两条的客户端身份与设备）
- 已实施的账号/设备层对策：每跑开始强制重登（审计 `chingao_login` 记 imei）、设备标识持久化（官方 UUID 形态，重启不变）
- 上游回包模型是服务端填充：**同一 dump 里所有记录（含未上传 currentDate/virtualGps 的新载荷）回包都带 `currentDate=endTime`、`virtualGps=0`、`phoneVersion=""`** —— 回包字段不能反推上传契约

---

## B. iOS 5.2.7 必查差异清单（逐项「Android=X，iOS 待证」）

### B.0 iOS 侧现有材料与线索索引

| 文件 | 内容 |
|---|---|
| `Payload/CGTY.app` + `ida/CGTY.i64` | 砸壳二进制（com.chinahzchingo.huake，CFBundleShortVersionString **5.2.7**，build 4，DTPlatformVersion 18.2，MinimumOSVersion 9.0） |
| `cgty-strings.txt` | 字符串表（含关键格式串，见下） |
| `objc-dump.txt` / `class-names.txt` / `records-dump.json` | 类 dump / 上游记录回包 dump |
| 旧资料 `cg-api/API.md` §6.3–6.4 | iOS 5.2.7 抓包记载（作者转述，非完整线包） |

dump 字符串表初步线索（**仅字符串证据，未证实调用路径**）：

- 保存载荷 JSON 格式串 ×2（带/不带 `randomPointStr`）：`cgty-strings.txt:146db07 / 146dd4a`
- 坐标点 JSON 格式串 ×4（**值全部带引号=字符串**）：`1467a66 / 1467acd / 146f0da / 147179c`
- UA 格式串 `%@/%@(Linux;iPhone %@;iPhone %@)`：`146b54d`
- 静态密钥 `azk3t4jrcfm5772t`（146b66f）、`6d3121b650e42855976d0f70dd2048e4`（146b751）、`262b6c001ea05beceb9d560be1dbf14f`（146b779）、`6d3121b650e42855`（146e81f）；**`ad8dad28…` 签名密钥未以明文出现**
- `image/txt`（146f254）与 `application/octet-stream`（1473ac7）并存；`sensorZipFile`/`sensorFile` 端点字符串齐备（146f1b7/146f242/146f25e）
- `virtualGps`/`virtualGpsFlag`/`currentDate` 属性 + `RecordTableList` 建表 SQL（含 `virtualGps int default 0`、`currentDate text` 列）与本地 INSERT/UPDATE 语句（138046–138082 一带）
- `V_imei`（NSString 属性）、`V_heap`（NSString 属性）存在
- 端点字符串与 Android 同名：`/api/l/v6/issue`(146aee1)、`/api/f/v6/login`(146eef0)、`/api/l/v7/savesports`(146f17b)、`/api/l/v6.1/prejudgment`(146f163)、`/api/school`(146b6cc)、`/api/l/v7/sportsId`(146f1a4)、`/api/l/v7/sportlist`(146efa4)、`/api/l/v6/needUpdateSportlist`(146efb8)
- 学校发现 URL 格式串 `%@%@?app_key=cgsoft&timestamp=%@&%@&sign=%@`（146da74）

### B.1 身份与请求头

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 1 | UA=`cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)` | UA 格式串 `%@/%@(Linux;iPhone %@;iPhone %@)` → 形如 `cgapp/5.2.7(Linux;iPhone <系统版本>;iPhone <机型>)`。**待证**：app 名段（是否 `cgapp`）、版本段来源（Info.plist 5.2.7 还是硬编码）、系统版本与机型字段实值（`[[UIDevice currentDevice] systemVersion]` + `deviceModelString`?） |
| 2 | imei=36 字符 UUID（androidId.hashCode 派生），设备级稳定 | iOS `imei` 头的值与来源。**重点待证**：IDFV？Keychain 持久化 UUID？随机串？格式是否 36 字符 UUID。dump 仅有 `V_imei` NSString 属性，无构造证据 |
| 3 | phoneVersion=`M2012K11AC,33,13|3.0.1`（MODEL,SDK,RELEASE\|versionName，无厂商前缀） | iOS 等价字段的拼接模板与实值（`%@` 占位）。可能形如 `iPhone14,2,?,iOS x.y|5.2.7`——**待证**，不要臆造 |
| 4 | app-key=`azk3t4jrcfm5772t`（学校发现 `cgsoft`） | 字符串表已有同值 → 高度可能相同；待证是否分场景换值 |
| 5 | client 头 = AES-ECB(secret[:16]) 的 `{"heap":"0","root":"0","t":"<ms>"}` 全字符串 | dump 有 `V_heap` 属性 + 同密钥字符串 → 结构可能同源；**待证**：键序/值类型（iOS 是否同为字符串型 JSON）、heap 何时为 "1"、加密 key 是否 secret[:16] |
| 6 | v1 头：平时 MD5(毫秒)；保存序列=MD5(载荷里程字符串) | **待证**：iOS 是否也有「保存时 v1=MD5(里程)」切换；平时是否 MD5(毫秒) |
| 7 | timestamp 头=seg1(毫秒)（SplitMix64 终结式） | **待证**：iOS 的 timestamp 混淆函数是否同算法（找 0xbf58476d1ce4e5b9 / 0x94d049bb133111eb 常量或反编译对应函数） |

### B.2 登录与学校发现

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 8 | 登录 `POST /api/f/v6/login`，表单 username/password(AES-ECB 6d3121b650e42855)/version/userAgent/provinceCode/randomCode/sign/app_key/timestamp；MD5 旧签名尾部带空格 | 端点字符串同在。**待证**：表单字段集合是否一致（iOS 是否多/少字段）、version/userAgent 实值、签名拼接顺序、provinceCode/randomCode 来源 |
| 9 | 学校发现 `GET /cgapp/api/school?page=-1&app_key=cgsoft…`，一次性；SCU 缓存 provinceCode=51/randomCode=22 | dump 有 `%@%@?app_key=cgsoft&timestamp=%@&%@&sign=%@` → 形态接近。**待证**：iOS 基地址选择（tyapp.chingo.cn/cgapp vs tyapp-scu…）、page 参数、是否缓存/何时重拉 |
| 10 | token 5 段：前三段 cgAuthorization、第 4 段 52B secret、第 5 段到期毫秒；2001=登录态失效 | **待证**：iOS 的 token 解析与 Authorization 头构造是否一致 |

### B.3 签名与加密

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 11 | 静态密钥：passwordKey/loginSecret/mainSecret（iOS 字符串表**均已见**） | 基本可判同 Android；**待证**用途是否一致（如 6d3121b650e42855 在 iOS 是否也用于密码 AES key） |
| 12 | 业务 sign：material=AES-256-CBC 解 token secret（key=hex ad8dad28…232a）→ SHA256(material‖path‖business‖ms‖reverse(material)) + 字符插入 '1'/'9'/'9'/'s'/'t' | **重点待证**：`ad8dad28…` 在 iOS 二进制不以明文出现——找它是否运行时构造（hex 表/异或/分段常量）、AES-256-CBC 解密逻辑、SHA256 拼接顺序与插入位置是否相同。这是 iOS 全链路复算的第一道门槛 |
| 13 | 载荷加密：AES-128-ECB(secret[:16])+PKCS7+Base64，表单字段名 `jsonsports` | **待证**：字段名、key 派生、PKCS7 填充 |
| 14 | GET/POST 签名规范化：key 排序、`+`→空格、query 百分号编码（空格→%20） | **待证**：iOS 编码细节（NSString stringByAddingPercentEscapes 的差异会直接改变签名输入） |

### B.4 保存载荷（savesports jsonsports）顶层字段

dump 格式串（146db07/146dd4a）逐键列出 iOS 组包键：xh, sportId, **currentDate**, calorie, odometer, avgSpeed, activeTime, beganPoint, endPoint, isValid, planRouteName, modementMode, **routePolylineBh（恒在）**, endTime, beginTime, routeId, phoneVersion, alreadyPassPoint, name, stepCount, isValidReason, pace, avgPace, lastOdometerTime, minuteSpeed, maxSpeedPerHour, minSpeedPerHour, stepMinute, alreadyPassPointResult, needPassPointCount, [randomPointStr 变体], **virtualGps** —— 共 31/32 键。

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 15 | `currentDate`：**Android 3.0.1 DTO 无此键**（2026-10-26 修正时移除，当时是 iOS 抓包补入） | iOS 格式串**确认携带** `"currentDate":"%@"`。**待证其实值语义**（=beginTime？=endTime？格式），以及服务端是否用它做校验（上游回包里 currentDate 被 server 填成 endTime，见 A.11） |
| 16 | `virtualGps`：Android DTO 无此键 | **重点嫌疑项**：iOS 格式串 `"virtualGps":"%i"`（字符串化的 int）+ 属性 `_virtualGps`/`_virtualGpsFlag` + 本地库列 `virtualGps int default 0`。**待证**：正常 GPS 跑恒 "0"？何时非 0（定位太弱走虚拟补点？）？服务端是否按此分流审核 |
| 17 | `indoor`：数字 0 恒在 | **iOS 格式串无 `indoor` 键**（旧资料 §6.3 也称 iOS 抓包省略）→ 待证 iOS 自由跑是否真的不带；两形态均被接口接受（作者称），但审核侧差异未知 |
| 18 | `sportImages`：自由跑省略（Gson null 省略） | iOS 格式串同样**无 sportImages 键**（两变体都没有）→ 待证 iOS 是否只有带照片时才加键 |
| 19 | `randomPointStr`：自由跑省略 | iOS 一个变体带 `"randomPointStr":%@`、一个不带 → 待证触发条件（随机打卡场地？）与值形态 |
| 20 | `routePolylineBh`：自由跑省略（空） | iOS 格式串**恒带** `"routePolylineBh":"%@"`（自由跑可能是空串）→ 待证实值（""？编码串？） |
| 21 | `calorie`：**数字**（Gson number，55kg×Δkm×1.036 每 5s 累加，1 位小数量级） | iOS `"calorie":"%@"` → **字符串**。待证：是否每 5 秒分段公式同款、体重来源、小数形态 |
| 22 | `maxSpeedPerHour`/`minSpeedPerHour`：字符串，**÷5 窗口缺陷**（≈瞬时/5，min 兜底 "0.10"，从不 "0.00"） | iOS 格式串 `"%.2f"`（两位定长字符串）。**重点待证**：iOS 是否复刻 ÷5 缺陷？dump 的疑似真机记录（10-24 16:02 max 16.45 / 10-27 15:42 max 17.10，均 min "0.00"）**更像真实最大速度且 min 可为 0.00** → iOS 语义很可能与 Android 不同，不能照抄 ÷5 |
| 23 | `odometer`/`avgSpeed` 等：Java Double.toString 最短表示 | iOS 全部 `%@`/`%.2f` 定长/NSString → 小数位数与整值 `.0` 形态**必与 Android 不同**；待证逐字段格式（%.2f? %.1f? %f?） |
| 24 | `stepCount`：int；`stepMinute`/`needPassPointCount`："0" 字符串 | iOS `stepCount` 格式串为 `%i`（**无引号=数字**）、`needPassPointCount":"%lu"`（**有引号=字符串**）→ 类型分布与 Android（int/字符串）需逐键核对 |
| 25 | 键序（Gson 按字段声明序） | iOS 格式串键序不同（如 currentDate 在 calorie 前）→ 服务端解析大概率无关，但重放字节级对照时须按各自序 |

### B.5 coordinate 数组

iOS dump 格式串（**值全部是字符串**）：

```text
,{"a":"%lf","v":"%@","o":"%lf","t":"%llu","s":"%f","ac":"%f","d":"%lf","da":"%f","st":"%i","sta":"%i"}
,{"t":"%llu","s":"%.2f","ac":"%f","d":"%lf","da":"%f","st":"%i","sta":"%i","v":"%@"}
{"a":"%lf","v":"1","o":"%lf","t":"%llu","s":"%f","ac":"%f","d":"%f","da":"%f"}        ← 无 st/sta，疑首点
{"a":"%lf","v":"1","o":"%lf","t":"%llu","s":"%f","ac":"%f"}                           ← 精简形态（用途不明）
```

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 26 | `coordinate.s` 单位=**km/h**（round(round(m/s,2)×3.6,2)）；数字 | **最高优先级**。旧 iOS 抓包曾判 **m/s**（本 dump 里 guardian 旧载荷 s≈3.08 的记录是 m/s 形态的历史佐证，但非 iOS 官方客户端）。iOS 格式串 `"%f"`（6 位小数）/`"%.2f"` → 待证真实单位、小数位数、是否字符串 |
| 27 | 全部数值字段为 Gson number；键序 a,o,ac,d,da,s,st,sta,t,v | iOS **全键值带引号（字符串）**、键序不同 → 待证实际上传用哪个格式串（上传/本地库/h5 三处可能不同） |
| 28 | 首点：t=0、s=0、ac=0、d=0、da=0、st=0、sta=0（占位构造器） | iOS 疑首点格式串无 st/sta（或独立格式）→ 待证首点键集合与零值形态 |
| 29 | `st`=段步数增量、`sta`=累计（硬件计步器），与 stepCount 自洽 | iOS 待证：真机（CoreMotion CMPedometer?）是否累计；若恒 0 则与 stepCount 的关系如何处理 |
| 30 | `d/da` 原始 double 浮点累计（带噪声），坐标 6 位小数 | iOS `%lf`/`%f` → 待证精度（6 位小数）与是否舍入到两位 |
| 31 | `t`：Handler 时刻绝对毫秒、2000ms±抖动、偶发丢点；endTime 晚于末点 0.5~2.4s | iOS 定位来源（CLLocationManager? 间隔/距离滤波）、t 是否毫秒级抖动、首点 t 形态、endTime 与末点差值分布 |
| 32 | `ac`：原始 float 精度 3~40 | iOS 垂直/水平精度字段与量级 |

### B.6 汇总字段

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 33 | minuteSpeed=整分钟瞬时速度数组（无末段） | 待证：iOS 分钟边界取值方式（瞬时 or 均值）、是否补末段（dump 疑似真机记录 minuteSpeedStr 本地列存在） |
| 34 | pace/avgPace：分钟两位小数拆位、秒截断 | 待证 iOS 配速格式（`05'25''` 同款？）与每公里登记时刻 |
| 35 | calorie=Σround(55×Δkm×1.036,1)，number | 待证 iOS 公式与体重来源、字符串格式 |
| 36 | lastOdometerTime=末段不足 1km 耗时 | 待证 iOS 计算口径 |
| 37 | 步数/步频模型（stepCount=sta 末值、stepMinute） | 待证 iOS stepCount 来源（CMPedomter numberOfSteps?） |

### B.7 传感器上传

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 38 | Android 形态：query `sportId`+`sensorZipFile`，正文单文件部件 `application/octet-stream`，内容 Base64(gzip(JSON))；正常回包 data="-1" | **iOS 真实形态**：dump 同时有 `image/txt` 与 `application/octet-stream` 字符串 + sensorZipFile/sensorFile 两端点。旧资料判 iOS 为 multipart 文本字段 + `image/txt` 文件部件 → 待证最终确认（字段名、部件名/文件名、Content-Type、gzip/base64 层次、query vs 表单） |
| 39 | 降级链：zip 失败 → 表单 sensorFile（AES-ECB(secret[:16])） | 待证 iOS 是否同降级、字段名、加密 key |
| 40 | 采样率 10Hz、合模 6 位小数、样本数=时长秒×10、覆盖首定位→按停 | 待证 iOS：采样率（CMMotionManager 10Hz?）、维度（合模 or 三轴?）、小数位、JSON 形态 |
| 41 | 上传时机：保存回包之后 | 待证 iOS 上传时机与失败重试行为 |

### B.8 结束序列与其他端点

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 42 | 提交前先 `POST /api/l/v6/issue`（无参、失败重试 10 次不阻断）；跑步期间零请求 | iOS 有 `/api/l/v6/issue` 字符串 → 待证调用时机/参数/重试 |
| 43 | 预判→保存同一份载荷；预判不通过不保存 | 待证 iOS 是否同样先预判 |
| 44 | sportsId 申请端点 `/api/l/v7/sportsId` | 字符串同在；待证参数与时机 |
| 45 | 列表/学期/详情端点（sportlist、termSportTotal、sport/detail） | iOS 多出 `/api/l/v6/needUpdateSportlist`（146efb8）→ 待证用途与是否影响审核状态查询 |

### B.9 成绩记录/回包字段

| # | Android=已知 | iOS 待证 |
|---|---|---|
| 46 | 回包字段 `isValid/checkStatus/inValidReason(24)/isValidReason/tip/checkResult/customReason/subType/needUpdate/changePhoneCount/clientInfo`；审核通过=checkStatus 1 | 上游回包与客户端无关（本 dump 即例）；待证 iOS 端对回包的处理与本地 `RecordTableList` 落库字段映射（建表 SQL 已在 dump，可作为 iOS 端字段语义的交叉证据） |
| 47 | 原因码 24：触发规则未知；Android 基准载荷已在测试账号通过保存门 | 若 iOS 逆向目标是复刻官方 iOS 提交：24 的账号级假设（A.11）意味着除载荷外还要对齐设备标识（B.1#2）与登录来源 |

### B.10 建议核对优先级

- **P0（载荷语义，直接决定能否入库）**：#26 s 单位与类型、#27 coordinate 字符串化形态、#22 max/minSpeedPerHour 语义（÷5 vs 真实值）、#15/#16 currentDate/virtualGps（iOS 恒带键）、#28 首点形态、#31 时间戳/endTime 分布
- **P1（链路可用性）**：#12 业务签名密钥与算法、#2 imei 来源与持久化、#1/#3 UA/phoneVersion 实值、#38 传感器上传形态、#6 v1 保存序列切换
- **P2（一致性收尾）**：#21/#35 calorie、#33 minuteSpeed、#34 pace 格式、#23/#24 数值字符串/类型分布、#17/#18/#19/#20 键集合、#42 issue 时机

---

## 附：Android 侧参考文件索引

| 文件 | 内容 |
|---|---|
| `server/internal/chingao/client.go` | 端点、登录、学校缓存、设备标识（NewDeviceID/DeviceIDFromAndroidID）、传感器上传、issue |
| `server/internal/chingao/sign.go` | legacySign/signedHeaders/secretMaterial/seg1 调用、静态密钥、client 头明文形态 |
| `server/internal/chingao/seg1.go` | SplitMix64 终结式 |
| `server/internal/chingao/android.go` | appVersion/UA/phoneVersion 常量、androidSportPayload 33 键结构 |
| `server/internal/chingao/track.go` | 坐标生成、javaDouble/javaSpeed、officialSpeedWindows/officialPace/officialMinuteSpeed/officialCalorie、Payload 组装 |
| `server/internal/chingao/sensor.go` | 10Hz 合模波形、样本 JSON |
| `server/internal/chingao/testdata/protocol-vectors.json` | 13 条独立请求向量（save 的 v1=MD5("3.04") 已核对） |
| `server/internal/chingao/testdata/android-payload-schema.json` | 33 字段契约（源自 fuckcg Java 声明，带 SHA-256） |
| `docs/notes/chingao-anomaly-audit.md` | 全部排查史与 APK 逆向结论（2026-10-26 两节） |
| `docs/notes/chingao-apk-reverse.md` | APK 逆向详报：类名→行为映射、请求头生成、风控面、上传编排（未跟踪入库，本表 §4–§9 摘自该文） |
| `docs/chingao-guardian.md` | 守护行为契约（每跑重登、设备持久化、走线漂移、issue 序列） |
