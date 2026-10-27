# 创高体育（net.crigh.cgsport）v3.0.1 APK 完整逆向报告

> 逆向时间：2026-10-26 · 方法：本地动态脱壳 + jadx 反编译 + 逐类人工分析 · 全程离线/只读，未调用真实业务接口（除用户授权的登录与只读查询）
> 本报告为创高守护（server/internal/chingao）协议对齐的依据文档；修复实现与真实验证见文末与 `chingao-anomaly-audit.md`。

---

## 1. 样本信息

| 项 | 值 |
|---|---|
| 文件 | `创高体育_3.0.1_APKPure.apk`（66MB，2024-11-06 构建） |
| 包名 | `net.crigh.cgsport` |
| 版本 | versionName 3.0.1 / versionCode 119 |
| SDK | minSdk 21 / targetSdk 28 / compileSdk 28 |
| 加固 | `com.security.shell.V5App`（DVMP 虚拟机保护，见 §2） |
| 主要第三方 | 高德定位/地图 6.6.0/7.4.0、融云 IM、Umeng、hellocharts、LitePal(SQLCipher 加密)、TNN/opencv（人脸）、Retrofit+RxJava、Gson |
| 业务包 | `net.crigh.cgsport.*`（约 709 个类，脱壳后）；混淆壳包装类 `p036.*`/`pnf.*` |

## 2. 加固与脱壳

- 壳结构：`classes.dex` 仅 56KB（桩），真实代码加密存放于 `assets/csnb854f953.data`（27MB）；解壳逻辑在 `libstub000.so`（DVMP 字节码虚拟机，Java 侧经 `AnonymousClass27.l(id, args)` native 分发，无法静态还原）；另有 `libapk0000.so`（JNI 注册）、`libantitrace.so`。
- 保护器特征：`code_cache/dsn0` 为解密产物目录；`assets/output-<abi>.data` 为 XOR 0x53 加密的受保护 SO（本 APK 未使用该条目）。
- **脱壳方法（实测有效）**：本机 Android 模拟器（arm64）安装启动 → 壳在 Application 启动期本地解密（无需网络）→ `adb root` 后拉取 `/data/data/net.crigh.cgsport/code_cache/dsn0/`（含 classes.dex/classes2.dex/classes3.dex 与资源）→ jadx -d 反编译。
- 产物：`/tmp/chingao-unpacked/apk-src/`（62MB 源码，**位于 /tmp，macOS 会定期清理，需保留请移走**）。关键类均完整还原（DVMP 只保护壳自身的方法分发，业务 dex 落地后为普通字节码）。

## 3. App 架构与关键类映射

| 功能 | 反编译类（原名） |
|---|---|
| 上传载荷组装 | `model/UploadJsonSports`（build 方法一次组装 33 字段） |
| 轨迹/汇总核心 | `mysport_/AMAPLocationService_`（3246 行：定位回调、点构造 m2299、汇总 m2270、速度窗口 m2251、公里切分 m2249、传感器文件 m2282、结束 m2286） |
| GPS 点模型 | `model/SportLatLngBean`（a/o/ac/d/da/s/st/sta/t/v）+ 运行态 `SportLatlng` |
| 上传编排 | `mvp/presenter/SportUploadPresenter`（保存→照片→传感器链、key_v1 生命周期） |
| 网络模型 | `mvp/model/SportUploadModel`（AES 加密、gzip、multipart） |
| Retrofit 工厂 | `p036/…/C0629`（RetrofitFactory：四组 OkHttpClient + 拦截器） |
| 请求头组装 | `C0629.m4440`（app-key 分支）、`C0615`（CommonInterceptor1，token 分支） |
| 设备身份 | `p036/…/C0713`（DeviceUtils：imei/v1/client）、`C0714`（MD5） |
| 密钥拼装 | `C0723`+`C0609`（BuildConfig，常量经分段拼接 + LCM 混淆） |
| 加密/签名 | `net/crigh/api/encrypt/ChingoEncrypt`（native，伪装于 AMap so；算法已被 Go/Python 侧等价复刻并经独立向量验证） |
| 登录 | `mvp/presenter/LoginPresenter`（token 五段拆分存储） |
| 记录列表解析 | `p036/…/C1341`（远端记录入库：paceStr/minuteSpeedStr/coordinatestr） |
| 详情页图表 | `mysport_/SportCometeActivity`（hellocharts，读本地 CminuteSpeedstr） |
| 传感器采集 | `p036/…/C1187` + `RunnableC1193`（10Hz 合模） |
| 计步 | `C1203`（STEP_COUNTER→STEP_DETECTOR→加速度兜底） |
| root/模拟器检测 | `C5447.m19051`（su 探测）、`C0773`（模拟器特征，无调用方） |

## 4. 网络层

### 4.1 服务地址

- 学校业务站（SCU）：`https://tyapp-scu.chingo.cn/cgapp-server/`（来自学校详情接口的 `SERVERURL`，App 不硬编码）
- 官方总站（学校发现/登录前置）：`https://tyapp.chingo.cn/cgapp/`

### 4.2 请求头（完整自定义头集合）

```
Content-Type / imei / v1 / timestamp / sign / cgAuthorization(业务) / User-Agent / client / app-key
```
无其他隐藏头（无 device-id/channel/version 等）。组装代码 `C0629.m4440` 与 `C0615.m4408`。

| 头 | 生成逻辑 |
|---|---|
| `User-Agent` | `cgapp/<versionName>(Linux;Android <RELEASE>;<MANUFACTURER>/<Build.ID>)`，登录表单 `userAgent` 字段同值 |
| `imei` | **`new UUID(androidId.hashCode(), ((long)androidId.hashCode())<<32).toString()`**（36 字符带连字符，设备级长期稳定；ANDROID_ID 取不到时退化为持久化的随机 UUID）。示例：`ffffffff-cce7-2bea-cce7-2bea00000000` |
| `v1` | `MD5(prefs.key_v1)`；key_v1 为空时 `MD5(当前毫秒)`。key_v1 在 `UploadJsonSports.build(z=true)` 时被写为**本次里程字符串**（如 "3.04"），保存成功回调清空 → **保存序列期间 v1 = MD5(里程)**，其余请求 = MD5(毫秒) |
| `client` | `AES-128-ECB(Gson(Client), SECRET[:16])`；明文 `{"heap":"0","root":"0","t":"<毫秒>"}` **全字符串字段、键序 heap,root,t**。heap 仅在「进入过上传页后离开该页」时为 "1"，其余场景（含登录、提交序列）恒 "0"；root 为 su 探测结果；首次安装 SECRET 为空 → 该头为空串 |
| `sign`/`timestamp` | native ChingoEncrypt(secret, path+business)；GET/带 query 的 POST 按 query 参数、表单 POST 按表单字段（Base64 的 `+` 换空格参与签名） |
| `app-key` | 业务站 `azk3t4jrcfm5772t`（分段拼装还原）；总站 `cgsoft` |

### 4.3 密钥常量（分段拼装还原，与守护实现逐字符一致）

- 签名 AES-256 KEY `ad8dad28…232a`、登录密码 AES-128 key `6d3121b650e42855`、登录 MD5 secret `262b6c00…f14f`、学校列表 MD5 secret `6d3121b6…48e4`、jsonsports AES key = SECRET 前 16 字符。

### 4.4 登录链

1. `GET /api/school?page=-1`（官方总站，legacySign）取学校列表 → 入库；选校后 `GET /api/v2/school/detail?schoolId=` 取 `SERVERURL/provinceCode/randomCode`。**仅安装/选校时调用，非每次登录**。
2. `POST api/f/v6/login` 表单 6 字段（username/password(AES)/version/userAgent/provinceCode/randomCode）+ native 注入的 sign/app_key/timestamp；登录头同样携带 imei/v1/client。
3. token 五段 `p0.p1.p2.secret.expiryMs`：cgAuthorization=前 3 段、SECRET=第 4 段、过期毫秒=第 5 段，存 SharedPreferences。
4. 业务码 2001 → Toast 重新登录，**官方无自动重登网络层**（靠用户手动）。

## 5. 运动上传载荷（UploadJsonSports）

### 5.1 序列化行为

`new GsonBuilder().addSerializationExclusionStrategy(LitepalFieldExclusionStategy).create()`：
- Gson 默认 **serializeNulls=false：null 字段整体省略键**。自由跑载荷**不含** `sportImages`（仅拍照时 "1"）、`randomPointStr`（仅随机打卡模式且 isRandomWayPoint==2 时为对象数组 `[{id,latlng}]`）、`routePolylineBh`（自由跑 null）。
- 浮点按 `Double.toString`（最短表示，整数带 `.0`）。
- `activeTime` 由内部 "MM'SS''" 形态转换（`'`→`:` 去 `''`）。

### 5.2 字段全表（33 键；◆=官方省略键，◇=与旧守护实现有差异并已修复）

| 字段 | 类型 | 赋值来源（build/m2270） |
|---|---|---|
| xh | String | uid（学号） |
| sportId | String | 开始跑步前申请的 UUID |
| calorie | double | **Σ 每 5 秒 round(体重kg×Δkm×1.036, 1)**，体重=服务器档案默认 55.0 |
| odometer | String | `String.valueOf(round(末点da/1000, 2))`，与 bean 旧值取大（Java 最短表示） |
| avgSpeed | String | `round(总里程m/秒计数器×3.6, 2)`（m2289 再 m5109） |
| activeTime | String | 秒计数器 HH:MM:SS（含按停前收尾） |
| beganPoint/endPoint | String | 首末点 `Double.toString(a)+"|"+Double.toString(o)` |
| beginTime/endTime | String | 本地钟 yyyy-MM-dd HH:mm:ss；endTime=点击结束时刻，**晚于末点 t 约 0.5~2.4s** |
| isValid | int | 本地自评（m5021） |
| planRouteName/routeId/modementMode | String | 场地名/场地 ID/sportType |
| indoor | int | 0 |
| phoneVersion | String | `Build.MODEL,SDK_INT,RELEASE|versionName` = `M2012K11AC,33,13|3.0.1`（**无厂商前缀**）◇ |
| alreadyPassPoint/alreadyPassPointResult | String | 打卡串，自由跑 "" |
| needPassPointCount | String | 必经点计数 String.valueOf(n)，自由跑 "0" |
| name | String | 用户姓名 |
| stepCount | int | max(计步器, bean.totalStep) |
| isValidReason | String | 本地校验原因，合格 "" |
| pace | List{km,t} | 每公里一条；t=C0813.m5236(秒)：分钟两位小数拆位、秒**向下截断**◇ |
| avgPace | String | m5230：`round(60/avgSpeed,2)` 拆位；≤0.7km/h → "00'00''"◇ |
| lastOdometerTime | String | 总秒 − 最后整公里秒（HH:MM:SS）；总里程恰为整公里时 "" |
| minuteSpeed | List{min,v} | **整分钟边界的瞬时 GPS 速度**（m2202，秒计数 %60==0 时记录），无不足一分钟末段◇ |
| maxSpeedPerHour | String | **官方缺陷语义**：m2251 仅被 10 秒周期线程调用、窗口只累计 1 个样本却 ÷5 → ≈瞬时速度/5（约 2.x）◇；再与服务端 max_speed 封顶 |
| minSpeedPerHour | String | ÷5 窗口最小值；未记录时兜底 **"0.10"（从不出现 "0.00"）**◇ |
| stepMinute | String | round(步数/round(分钟,2), 2) |
| sportImages | String◆ | 仅本地有照片时 "1"，否则键省略 |
| randomPointStr | List◆ | 仅随机打卡模式，否则键省略（**类型是对象数组，不是 "[]" 字符串**）◇ |
| routePolylineBh | String◆ | 自由跑键省略◇ |
| coordinate | List<SportLatLngBean> | 见 §6 |

## 6. GPS 轨迹采集（AMAPLocationService_）

### 6.1 定位配置（C0245.activate）

```
Hight_Accuracy / setInterval(2000) / setNeedAddress / setWifiActiveScan / setMockEnable(false) / setHttpTimeOut(80000) / setSensorEnable(true)
```
另有 `AlarmManager.setRepeating(2000ms)` 广播保活（后台重启定位客户端，不是加密采样）。

### 6.2 点构造（HandlerC1118 → m2299）

| 字段 | 语义 |
|---|---|
| a/o | `round(latlng, 6)`（BigDecimal HALF_UP） |
| ac | `aMapLocation.getAccuracy()` 原始 float（首点 0.0；常见 3~40，≥valid_gps_accuracy(默认100) 时 v=-1） |
| d | 本段计距位移（仅 v=1 且直线 ≤30m 才累计；原始 double） |
| da | 累计里程原始 double（带浮点噪声） |
| s | **round(round(AMap 速度 m/s,2)×3.6,2) = km/h**，独立于 d/时长（多普勒） |
| t | Handler 处理时刻 `System.currentTimeMillis()`（毫秒抖动、偶发回调丢失；**首点为三参构造器 t=0 占位、s/ac/d/da/st/sta 全零**） |
| st/sta | 距上一点步数增量 / 硬件计步器累计步数（与 stepCount 自洽） |
| v | 1=有效；0=超速(>max_speed 默认30)/暂停超时/出围栏；-1=精度差（仍上传） |

其他规则：相同坐标连续重复不记点；暂停期不记点；`locationType∈1..5` 之外丢弃。

### 6.3 与真机形态的差异（守护已对齐）

旧守护的三大合成指纹已修复：s 单位（m/s→km/h）、st/sta 恒 0→步数、时间戳完美 2000ms 网格→毫秒抖动 + endTime 晚于末点；另有首点形态、ac 分布、d/da 浮点噪声、数值字符串 Java Double.toString、闭环路线走线漂移（守护新增 OU 慢漂移，逐圈差 ~2m）等。

## 7. 传感器采集与上传

- 注册 `TYPE_ACCELEROMETER`，但采样由 Handler **每 100ms 读最近一次回调**三轴：合模 `sqrt(x²+y²+z²)`、`setScale(6, HALF_UP)`；100 样本/批（≈10s）落盘 `<外部存储>/sensor/<sportId>.txt`（`[v,v,…` 增量追加，结束补 `]`）；批数 >360（≈1 小时）自动停采；三轴全 0 的拍子丢弃。
- **采集窗口 = 首个有效定位 → 点击按停的墙上时长**（含定位等待与暂停静止段），样本数 ≈ 墙上时间×10 而非 activeTime×10。
- 上传链：保存成功后 `POST api/l/v7/upload/sensorZipFile`（**Android 形态：sportId/sensorZipFile 为 URL query 参数、单一文件部件 Content-Type application/octet-stream**，体=base64(gzip(数组文本))，签名覆盖 query）→ 失败降级 `POST api/l/v7/upload/sensorFile`（表单 AES 密文）→ 再失败静默保留待补传（gyroUploadStatus=0，下次登录后逐条补）。
- 传感器 zip 正常回包即 `{"code":200,"data":"-1","message":"OK"}`。

## 8. 结束序列与全程时序

```
选运动类型 → GET api/l/v7/sportsId（开始前申请）
跑步中 → 对创高服务器零请求（仅高德 SDK 自身流量）
点击结束 → [时钟偏移正常时] POST api/l/v6/issue（无参，TokenIssueUtils.m4487，重试 10 次不阻断）
        → POST api/l/v6.1/prejudgment（载荷同 savesports，plain Gson）
        → 60 秒确认框（里程/时长达标才继续）
        → POST api/l/v7/savesports
        → [sportType=5 人脸 / 有照片] 上传图片
        → POST sensorZipFile（失败降级 sensorFile）
```
其他上行：登录后推送绑定 `api/l/v6/u/update/deviceToken`、融云 `api/l/v6/ryuser/gettoken`、网络切换 `api/l/v6/im/chatpush/record/count`（IM/推送模块，跑步链路无关）。

## 9. 客户端风控面

| 项 | 实现 | 结论 |
|---|---|---|
| root 检测 | C5447：su 执行 `echo root` 退出码 0 | **只进 client 头 root 字段**，无独立上报/阻断 |
| 模拟器检测 | C0773：baseband/flavor/board/cgroup 特征 | **Java 层无任何调用方**（可能被 native 调用，无证据） |
| mock 定位 | AMap `setMockEnable(false)` | SDK 层标记，与创高服务器无直接交互 |
| SafetyNet/签名校验 | 无 | — |
| client 头遥测 | root+heap(界面一致性)+t | 唯一客户端风控通道 |
| 防作弊文案 | `GET api/l/sport/tip` | 服务端文案展示 |

## 10. 记录展示（详情页图表）

- 远端记录经 `C1341` 从列表接口解析 `paceStr/minuteSpeedStr/coordinatestr` 入 LitePal；`SportCometeActivity` 用 hellocharts 画「分钟/速度」：直接绘制 minuteSpeedStr 的 v 浮点，Y 视口 `[-1, ceil(max)+1]`。
- **实测**（2026-10-26，3.0.1 + 模拟器）：守护提交的 9.83~11.52 km/h 分钟速度渲染为正常起伏折线（3 分钟峰/9 分钟谷/11 分钟次峰/16 分钟最低，与数据逐点吻合）。用户手机（更新版本）显示的「平线 6」为该版本自身图表逻辑（疑似画配速 min/km），与数据无关。

## 11. 逆向发现 → 守护修复对照

| # | 发现 | 修复（server/internal/chingao 等） |
|---|---|---|
| 1 | coordinate.s 单位 km/h | ✅ track.go：round(round(mps,2)×3.6,2) |
| 2 | st/sta 步数、与 stepCount 自洽 | ✅ 整数累计 |
| 3 | 首点 t=0/s=0/ac=0 占位 | ✅ |
| 4 | 时间戳毫秒抖动 + endTime 晚于末点 | ✅ 均值回归抖动 + 按停延迟 0.5~2.4s |
| 5 | d/da 原始 double 累计 | ✅ |
| 6 | maxSpeed ÷5 缺陷语义、min 兜底 "0.10" | ✅ officialSpeedWindows |
| 7 | minuteSpeed 整分钟瞬时、无末段 | ✅ |
| 8 | calorie 体重分段公式 | ✅ officialCalorie（默认 55kg） |
| 9 | 数值字符串 Java Double.toString | ✅ javaDouble + coordinate.MarshalJSON |
| 10 | Gson 省略 sportImages/randomPointStr/routePolylineBh | ✅ omitempty 指针字段 |
| 11 | phoneVersion 无 "Xiaomi " 前缀 | ✅ |
| 12 | imei UUID 公式、设备级稳定 | ✅ NewDeviceID + chingao_device 持久化 |
| 13 | client 头字符串形态/键序/heap="0" | ✅ sign.go |
| 14 | v1 保存序列 = MD5(里程) | ✅ Save(v1Odometer) |
| 15 | 登录/学校发现也带 v1/client 头 | ✅ |
| 16 | 传感器上传 query+octet-stream | ✅ uploadSensorZip |
| 17 | 结束序列 issue 请求 | ✅ Client.Issue（失败不阻断） |
| 18 | 学校发现仅一次 | ✅ SCU 参数缓存（登录失败清缓存） |
| 19 | 跑步中零请求 | 本就一致 |
| 20 | 闭环走线逐圈不同 | ✅ 走线 OU 慢漂移（守护增强，逐圈差 ~2m） |

## 12. 真实验证（2026-10-26，用户授权测试账号 2023151470011）

- 跑步详情：16:52 / 3.04km / 2801 步 / 504 点，操场 405m 闭环 7.5 圈（走线漂移生效）。
- **保存回包 `isValid=1 / checkStatus=0 / tip=提交成功，待审核`** —— 10-24 起连续四次「保存即拒 24」后首次重新通过保存门；÷5 语义 max/minSpeed（2.45/1.97）、16 条整分钟速度、漂移轨迹均被上游接受。
- 官方 3.0.1 App 渲染验证正常（§10）。
- 边界：测试账号为首次提交，主账号是否解除待验证；审核结果未复查。

## 13. 工具链与产物路径

| 项 | 路径/命令 |
|---|---|
| 脱壳产物 | `/tmp/chingao-unpacked/apk-src/`（62MB，jadx 源码；/tmp 会被系统清理） |
| 壳桩分析 | `/tmp/chingao-apk/stub-src/`（V5App 反编译） |
| jadx | `/opt/homebrew/bin/jadx` 1.5.6（需 JAVA 17+：`export JAVA_HOME=/opt/homebrew/opt/openjdk@21/...`） |
| 分析报告（过程稿） | `/tmp/chingao-lanes/report-apk-payload.md`、`report-apk-network.md` |
| 复现脱壳 | cmdline-tools + arm64 镜像 → `am start` → `adb root` → `adb pull /data/data/net.crigh.cgsport/code_cache`（SDK 本机已删，重装见 brew cask android-commandlinetools） |

---
*报告中所有「官方行为」均出自反编译源码并经二次人工核验（类名:行为可回溯到 /tmp/chingao-unpacked 源码）；涉及真实账号的操作均有用户当次明确授权。*
