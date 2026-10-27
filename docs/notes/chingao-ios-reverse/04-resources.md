# 创高体育 iOS 5.2.7 静态分析报告（四）：资源 / 配置 / 多品牌 / 模型类

> 对象：`/tmp/chingao-ios/Payload/CGTY.app/`（主二进制 CGTY，arm64，27.0 MB；App 包整体 79 MB）
> 方法：仅静态分析（plutil / strings / otool -oV 导出 / IDA 反汇编文本 `ida/CGTY.asm`），未做任何网络请求，未修改仓库文件。
> 证据格式：`asm:行号` = ida/CGTY.asm 行号；`dump:行号` = objc-dump.txt 行号；`str:行号` = cgty-strings.txt 行号。

---

## 1. 多品牌体系：一份二进制服务多个品牌

### 1.1 品牌 id（targetType）与配置文件

`-[AppDelegate application:didFinishLaunchingWithOptions:]`（asm:593104–593230）中：

1. `[[GlobalActiveManger share] loadData]`：读取 `NSBundle.mainBundle.bundleIdentifier`，与 7 个白名单 bundle id 逐一 `isEqualToString:`（asm:189610–189662, str:138262–138268）：
   `com.chinahzchingo.huake` / `com.chinahzchingo.hkty` / `com.chinahzchingo.xajd` / `com.chinahzchingo.zdty` / `com.chingoTest.iphoneClient`（测试包）/ `com.chinahzchingo.xgdty` / `com.chinahzchingo.bjwgyty`。
   **任一不匹配则 `_exit(0)` 直接退出**（asm:189929 附近，与 `-[NewHomeVC viewDidLoad]` asm:101141–101196 的第二处闸门相同）。
2. `+[GlobalActiveManger fetchTargetType]`（dump:47977；实现 asm:189508）——**本包（CGTY/huake）中该函数为 `MOV X0,#0; RET`，硬编码返回 0**，即"创高"品牌。
3. switch(fetchTargetType) 选择 plist（asm:593118–593159）：

| targetType | 品牌 | 配置文件 | 固定 schoolId（LoginNet, asm:425169–425320） | 备注 |
|---|---|---|---|---|
| 0 | Chingo/CGTY 创高体育 | config_Chingo.plist | 用户自选（学校选择器） | 本包激活的品牌 |
| 1 | ZDTY 浙大体艺（Info_ZDTY.plist 显示名"浙大体艺"） | config_ZDTY.plist | "1" | 唯一启用友盟统计的品牌（asm:618011 setYMTJ） |
| 2 | XJTY 西安交大（bundle `xajd`，反馈服务器 ggtypt.xjtu.edu.cn） | config_XJTY.plist | "23" | |
| 3 | HKTY（schoolId=5；未随包附带 Info_HKTY.plist，显示名未验证） | config_HKTY.plist | "5" | |
| 4 | XGDTY 西工大体育（Info_XGDTY.plist 显示名"西工大体育"） | config_XGDTY.plist | "38" | |
| 5 | BJWGYTY（代码引用 config_BJWGYTY.plist，str:139172，但该 plist 未打进本包） | config_BJWGYTY.plist（缺失） | "49" | |

4. 选中 plist 用 MJExtension `+[RegisterBaseModel mj_objectWithFilename:]`（dump:423087）反序列化存入 `AppDelegate.registerBaseModel`，随后 `registerSDKWithlaunchOptions:withRegisterBaseModel:`（asm:617988–618030）依次：`registerBugly:`（Bugly.startWithAppId）→ `registerMap:`（AMapServices.setApiKey）→ targetType==1 时 `setYMTJ:`（UMConfigure.initWithAppkey, channel="App Store"）→ `configUMShare:`（`WXApi registerApp:universalLink:`）→ `configKeyboard`（IQKeyboardManager）。

**结论**：同一二进制通过 ① 签名时写死的 bundle id（白名单闸门）+ ② 编译期定值的 `fetchTargetType` 返回值（本包=0）决定品牌；各品牌差异全部在运行时以 `fetchTargetType` 的 if/switch 分支实现（全二进制共 95 处调用，asm grep 统计）。其余 4 个 config plist、Info_ZDTY/Info_XGDTY、ZDTY/XGDTY 专用启动图（`ZDTYLuanchScreen.storyboardc`、`XGDTYLaunchScreen.storyboardc`）在本包内属于"死资源"。

### 1.2 五个 config plist 完整内容（plutil -p 实测）

| 键 | Chingo（0，本包生效） | ZDTY（1） | XJTY（2） | HKTY（3） | XGDTY（4） |
|---|---|---|---|---|---|
| BuglyApiKey | 74728ec872 | 05bb9f24b3 | 97baa0ddc5 | （空） | 05bb9f24b3 |
| mapApiKey（高德） | eea5f063041eda78a6ce048970cecc66 | 0e164003e7d268dc2a7bb2ebc38c763b | ff4ba63d0d5d24a536e4692db5574fd2 | 3553d66ccb1557f3c25397473274c906 | f02e0f7582cf76438176a1b258dcf4fc |
| pushKey（JPush） | 57ee21a767e58e410f0014e1 | 579965fde0f55a3aad0006c1 | 5b4ed69cf29d98234a0000a9 | 5d424fb20cafb23729000268 | 579965fde0f55a3aad0006c1 |
| shareKey | 57ee21a767e58e410f0014e1 | 579965fde0f55a3aad0006c1 | 5b6d057da40fa31cab000260 | 5d424fb20cafb23729000268 | 5f0c0858978eea0850b00f32 |
| TJKey（友盟） | 57ee21a767e58e410f0014e1 | 579965fde0f55a3aad0006c1 | 5b6d057da40fa31cab000260 | 5d424fb20cafb23729000268 | 579965fde0f55a3aad0006c1 |
| RCIMApiKey（融云，未随包链接融云 SDK） | lmxuhwagl53bd | x18ywvqfxlj8c | n19jmcy5n8b89 | （空） | x18ywvqfxlj8c |
| qq_appKey / qq_appSecret | 1106598344 / CW2LGc2BaV0vMNox | 1107687359 / lIHmvBdiSVOQQtbm | 1107684651 / YE0gIDbm98iiXngz | 1109734016 / dD5uHd52v5uEZNlt | 1107687359 / lIHmvBdiSVOQQtbm |
| wechat_appKey / Secret | wx3dacd26925b18b42 / 0e2722654707b7aaeb46e43785fa0a9e | wx5d03b600e22ab45a / 5295549ae675611cc8bd7120d107abd9 | wxd2a9c608eb2f5b19 / ceb7c0d19e3c76919499379f3ba41194 | wx222d6d7990cdef0d / 255e21aa7b2771c990b533e8c0909688 | wxedd22233d23553fc / ffc36af5031e860b2cc85f3526eb382 |
| sina_appkey / Secret | （无 sina_appkey 键）/ 空 | 空 / 空 | （无 sina_appSecret 键） | 空 / 空 | 空 / 空 |
| universal_link | https://tyapp.chingo.cn/cgty/ | https://tyapp.chingo.cn/zdty/ | https://tyapp.chingo.cn/xjty/ | https://tyapp.chingo.cn/hkty/ | https://tyapp.chingo.cn/xgdty/ |

注意 ZDTY 与 XGDTY 共用 Bugly/pushKey/qq/RCIM；ZDTY 与 XJTY 的 pushKey≠shareKey≠TJKey（其它品牌三者相同）。`-[AppDelegate application:continueUserActivity:restorationHandler:]`（asm:618300 附近）只判断 `webpageURL.host == "tyapp.chingo.cn"` 即转交 `WXApi handleOpenUniversalLink:`。

### 1.3 品牌差异的代码落点（fetchTargetType 的 95 处调用，抽样验证）

- `-[FeedBackVC myRecord]`（asm:546604）：targetType==2（XJTY）时"我的反馈"H5 用 `http://ggtypt.xjtu.edu.cn/cgapp/appmodels/feedback/list`，否则 `http://tyapp.chingo.cn/cgapp/appmodels/feedback/list`。
- `-[LoginVC reloadLoginUI]`（asm:397683）：targetType∈[1,5]（专校品牌）隐藏 `chooseSchoolControl`；只有品牌 0（创高）是多校 SaaS 版。
- `+[LoginNet requstSchoolInfoWithSchoolModel:]`（asm:425169）：专校品牌写死 schoolId（见 1.1 表）。
- `+[ActivityAttandanceNet manualCommitWithDataArray:]`（asm:74924）：targetType 0/1 额外附 `isSignOut` 参数；`requestQRCodeTokenSuccess:`/`commitTeacherLocationWithLocation:` 同样分支。
- 品牌专用 VC 类（dump 类名表）：`ActivityGuestVC_ZDTY`、`ActivityMasterVC_ZDTY`、`ActivityMasterVC_Ms_ZDTY`、`ActivityGuestVC_XJTY`、`ActivityMasterVC_XJTY`、`ZjuAlertModel`（浙大）。
- 其它调用品牌分支的类：NewHomeVC/HomeVC versionChecking、BaseTabBarVC createSubviewController、SPHomeVC、PersonalInfoVC、PersonalVC、ActivityBubbleVC/ActivityAttandanceVC 系列、ActivityQRCodeVC/STQRCodeVC、ClearInfoTool、LoginNet(fetchPrivacyInfo)、TEAttendance 相关等。

### 1.4 API 根：所有品牌是否共用 tyapp.chingo.cn/cgapp？

**共用。** `+[NetManger getWithRealmNameStr:...]` 系（get/post/upload/download，dump:110312；全二进制 148 处调用）的 realm 参数在所有抽样调用点都硬编码 `cfstr_HttpsTyappChin "https://tyapp.chingo.cn/cgapp"`（asm:121293、192053、380669、397456、424923…；str:146b3db）。唯一例外是 1.3 中 XJTY 的反馈 H5 走 `ggtypt.xjtu.edu.cn`。另存在 `serverUrl` 键写入 NSUserDefaults（asm:803 附近，用于拼接头像等资源 URL）。即：**品牌区分只在前端配置/交互层，业务 API 全部回落到同一个 SaaS 后端**。

---

## 2. App 目录资源全景（CGTY.app/，共 133 个顶层条目）

### 2.1 按类型清点（find 统计）

| 类型 | 数量 | 说明 |
|---|---|---|
| .png | 191 | 图标/占位图，含 AppIcon_Chingo 全套、`xgdty_logo_img.png`、`common_chingo_logo_img.png`、`lookup_*.png` 5 张（GPUImage 相机滤镜 LUT，配合 sport_camera_beauty 美颜）、`QRCode*` 扫码 UI、`sport_camera_*` 运动拍照、`sport_gps_{gray,green,orange,red}.png` GPS 信号档位图 |
| .data | 45 | 全部在 `AMap.bundle/AMap3D.bundle/`：高德 3D 样式/图标（style_*/icons_*/tmc_*/3d_sky_* 等，2018–2019 时间戳） |
| .strings | 32 | 仅 MJRefresh.bundle（6 语言）与 TZImagePickerController.bundle（25 语言）的 Localizable.strings；App 自身无本地化 |
| .nib | 28 | 见 2.3 |
| .plist | 18 | 5 个 config_*、Info/Info_CGTY/Info_XGDTY/Info_ZDTY、SC_Info/Manifest.plist、各 storyboardc Info.plist、AMap offlinePackage.plist |
| .caf | 8 | 运动语音播报（`-[HXHTool playAudioWithName:]`，dump:119424 方法表）：kaishi(开始) zhunbei(准备) zanting(暂停) huifu(恢复) jiansu(减速) daoda(到达) gpsdaoda sound |
| .xml | 3 | AMap GNaviConfig.xml（数据目录配置）等 |
| .jpg | 3 | running_1/2/3.jpg（跑步占位图） |
| .metallib | 2 | tnn.bundle：tnn.metallib + tnn.simulator.metallib（腾讯 TNN Metal 算子库，服务 chingo-face-sdk 人脸识别，str:155788–155807 有 `/Users/huangjiabin/chingo-face-sdk/...face_process.cpp` 等编译路径） |
| .zip | 1 | AMap.bundle/res.zip（内含 global.db 498 KB，"GDB0" 私有格式，非 SQLite，高德行政区划库） |
| .geojson | 1 | Directions.geojson（见 2.6） |
| .car | 1 | Assets.car（49.4 MB，资源目录主体） |
| 其它 | — | CGTY 主二进制、PkgInfo、_CodeSignature/CodeResources、SC_Info/（FairPlay：CGTY.sinf/supp/supx/supf，Manifest.plist 指向 SC_Info/CGTY.sinf） |
| .db/.sqlite/.html/.js/.ttf/.otf | **0** | 无数据库、无本地 H5、无内嵌字体文件 |

字体注意：Info.plist `Fonts provided by application` 声明 `冬青黑体W3.otf`、`DINCond-Bold.otf`、`PINGFANG REGULAR.TTF`，**但这三个字体文件并不在包内**（声明失效，实际回落系统字体）。

### 2.2 bundle 目录

| bundle | 内容 | 用途 |
|---|---|---|
| AMap.bundle | AMap3D.bundle（45 个 .data + 离线样式）、GNaviConfig.xml、images/（3D 箭头/大头针）、offline/offlinePackage.plist（NSKeyedArchiver 省份/直辖市离线包清单，version "3_18_01_08_00"）、res.zip→global.db | 高德地图 SDK 资源 |
| MJRefresh.bundle | 6 语言下拉刷新文案 | 三方库 |
| TZImagePickerController.bundle | 25 语言照片选择器 | 三方库 |
| tnn.bundle | 2 个 metallib | TNN 推理框架 Metal 算子（人脸/活体检测，HXHTool 实现 ArcFaceDelegate，FixedTypeServer.startAuthImgae/startAuthModel 做人脸验证） |

### 2.3 storyboard / nib 与 VC 清单（strings 提取）

storyboardc（6 个 + Base.lproj）：

| storyboard | 场景内容（UINavigationController→rootVC） |
|---|---|
| Home.storyboardc | UINavigationController(id xtU-p4-YJM) → **BaseNavVC** → **HomeVC** |
| Prosonal.storyboardc（拼写即如此） | UINavigationController(gtR-lU-JZE) → BaseNavVC → **PersonalVC** |
| Discoverer.storyboardc | UINavigationController(jrb-lZ-tlz) → BaseNavVC → **DiscoverVC** |
| CGTYNewLuanchScreen / XGDTYLaunchScreen / ZDTYLuanchScreen / Base.lproj/LaunchScreen | 纯 UIViewController+UIImageView 启动图（UILaunchStoryboardName=CGTYNewLuanchScreen） |

顶层 .nib（自定义类/IBOutlet）：
- `IndoorSportVC.nib`（室内运动：bgImageView/stepLabel/timeLabel，引用 sp_bg_img、sport_step_img、sport_indoor_camera_img 等）
- `TEAttendanceCheckTimesCell.nib`（dateLB/timesLB）、`TEAttendanceDatePickerView.nib`、`TEAttendanceCheckTimesView.nib`（timesTableView）
- `ZMJoystick.nib`（backImage/joystickImage，操场跑位虚拟摇杆）
- `HCommonErrorView_Xib.nib`（HCommonErrorView）

### 2.4 WKWebView：H5 与 JS 桥

**包内无任何本地 .html/.js**，H5 全部为远端（`http://tyapp.chingo.cn/cgapp/h5Model/detail/19`、`.../appmodels/feedback/list` 等）。

实现 `userContentController:didReceiveScriptMessage:` 的类（dump 定位）：
- `WKJWTWebVC`（dump:46196）：**21 个 handler**（asm:185300–185410）：`customNav, back, isPost, setAppTitle, toDownload, getStatusBarHeight, remind, openView, logout, toResultTea, toAttendanceStu, toAttendanceTeaZju, toAttendanceMsZju, toSignOutTeaZju, toAttendanceStuZju, toSignOutStuZju, encrypt, toAttendanceTea, payForOrder, share, scanCode`（`*Zju` 后缀=浙大考勤跳转）；另注入 viewport meta JS。
- `WKWebModuleVC`（地图混合页，MAMapView+WKWebView，含 didUpdateUserLocation/loginSuccessWithXH）：`rebuildToken, customNav, back`（asm:462100–462140）。
- `WKJWTWebModuleVC`（requstJwtToken/loadWebWithToken，JWT 注入）：`customNav, back, isPost`。
- `WKSessionWebVC`（loadingWithRedirectUrl，session 方案）：`customNav, back, setAppTitle`。
- `WeakWebViewScriptMessageDelegate`（dump:63333，弱引用包装，防 retain 环）与友盟 `UMH5LogManager`（asm:3528578）。
`encrypt` handler 说明 H5 可调用原生加密能力（SecurityUtil）。

### 2.5 高德地图 SDK（MAMapKit，静态链接）使用点

引用 MA* 类型的 App 自有类（dump 扫描，101 个命中中排除 SDK 内部类）：
- `SPMapView`（MAMapView/MAPolyline/MAMultiPolyline，跑步轨迹绘制，HXHTool.drawPlaneRoutePath/drawActiveRoute 驱动）
- `ActivityAttancedanceMapView`、`TEAttendanceMapView`（MACircle 电子围栏 + MAPointAnnotation 师生点位，课外锻炼/考勤签到圈）
- `SDAttendanceMapVC`、`SDAttendanceMapView`（SD=课外活动考勤地图）
- `TEAttendanceVC`、`OfflineDetailViewController`（MAOfflineMap 离线地图）、`FixedTypeServer`（MACircle 固定跑区判定 + 人脸验证）、`MinRunningMapView`（MAPointAnnotation 操场跑位点/摇杆测试模块）、`HXHTool`（MASmoothPathTool 轨迹平滑）。

### 2.6 Directions.geojson：内容与用途

**它根本不是 GeoJSON**——是一份伪装成 .geojson 的**接口返回样例/mock 数据**（1834 字节）：

```json
{ "message":"OK", "code":200,
  "data":[ {id:46,xqName:"春夏学期",xn:"2016",name:"2016-2017春夏学期",stadate:"2017-03-01",xq:"2",enddate:"2017-07-31",thisTerm:true}, {…2017-2018秋冬学期…} ],
  "data2":[ {startClass:3,xn:"2016",courseId:"c002",xq:"2",endClass:4,teacherName:"张三",time:"1",startWeek:1,name:"排球",endWeek:17,place:"操场",teacherId:"1138100001"}, {…第5-6节…} ] }
```

- `data` = 学期列表（对应 TermModel，见 §3.3；服务端接口 `/api/l/v6/termlist`）
- `data2` = 课程表（课程/教师/周次/节次/地点，张三/排球/操场为明显假数据）
- 二进制中**没有任何对 "Directions.geojson" 的引用**（str/asm 全文检索仅命中无关的 `setPermittedArrowDirections:`）。结论：**开发期遗留的 mock 文件，随包误发布**。

---

## 3. records-dump.json：结构与「成绩/记录字段语义表」

### 3.1 顶层结构（896 KB，2026-10-27 从 iOS App 导出）

```
├ account            {gender:"1", name:"熊宇顺", uid:"5122196289", xh:"2025141530009"}  学号=userName
├ detail_term_used   "2026-2027-1"          查询所用学期
├ queried_at         "2026-10-27T19:48:15+08:00"
├ records_raw        [10 条] 运动记录列表（coordinatestr 为空串；对应接口 /api/l/v7/sportlist，SPRecordNet.loadRecordWithType，asm:426704）
├ details            {sportId → 记录详情}（含完整 coordinatestr 轨迹串；对应 /api/l/v7/sport/detail，SPRecordNet.fetchRecordWithSportId:term:，dump:116128）
└ term_total_raw     {datas:[{unit:"次",des:"跑步次数",value:"5"},{des:"项目次数",value:"0"}], tips:"本学期纳入考核的数据"}（对应 /api/l/v6/termSportTotal）
```

10 条记录：id 6090083–6158821，2026-10-18~10-27，`planRouteName=江安校区/江安校区2号运动场`（四川大学江安校区，lat 30.553, lng 103.996 → 与 beganPoint "30.553317|103.996410" 一致），`type=0`(跑步) `subType=1` `tableName=202601`(按月分表)，其中 5 条 tip="有效，纳入考核的跑步次数1次"、5 条 tip="数据异常"。

### 3.2 coordinatestr 轨迹点 schema（details.*.coordinatestr 为 JSON 字符串数组，每条约 495~696 点、~2 秒采样）

| 键 | 类型 | 含义 | 样本 |
|---|---|---|---|
| a | num/str | 纬度 latitude | 30.553317 |
| o | num/str | 经度 longitude | 103.996410 |
| t | num | 采样时刻 epoch 毫秒（与 beginTime/endTime 对齐：1792312629000 = 2026-10-18 16:37:09 +08） | 1792312629000 |
| ac | num/str | GPS 水平精度（米） | 5.6 / 7.5 |
| s | num/str | 瞬时速度 m/s | 3.23 |
| d | num/str | 本段位移距离（米，2 秒增量） | 6.46 |
| da | num/str | 累计距离（米，末点≈odometer×1000，如 3044.62 ↔ "3.04"） | 3044.62 |
| v | num | 点有效标志 | 1 |
| st/sta | num | 步频/步数类传感器字段（本批全 0） | 0 |

数值型字段（有效记录典型形态：s≤3.4 m/s、ac 4~8 m、间隔 2 s）；**被判"数据异常"的记录里出现两种可疑形态**：① 全字段为字符串且 ac 恒为 "30.000000"（6134135）；② 瞬时速度峰值 12.24 m/s≈44 km/h、16.5 m/s≈59 km/h（6157887/6158821）——即服务端反作弊（maxSpeed/simGps 类字段）命中的数据。

### 3.3 成绩/记录字段语义表（89 字段全列；「iOS 端属性」列 = MotionRecordModel（dump:52165，74 个 property）同名属性，未标注者表示该字段在本地模型无对应（服务端契约比本地模型宽））

身份/时间：
| 字段 | 类型 | 含义 | iOS 端属性 |
|---|---|---|---|
| id | int | 记录主键（6090083…） | `ID` (Tq) |
| sportId | str | 记录 UUID（details 的键） | `sportID` |
| xh | str | 学号 | `xh` |
| name | str | 用户名（本批空） | `name` |
| beginTime / endTime / currentDate | str | 开始/结束/服务器当前时间 "yyyy-MM-dd HH:mm:ss" | `beginTime`/`endTime`/`currentDate` |
| activeTime | str | 运动用时 "00:16:30" | `activeTime` |
| restTime / lastOdometerTime | str | 休息时间 / 最后计距时间 | `lastOdometerTime`（restTime 无） |
| date / duration | str | 日期 / 时长（空） | — |

距离/配速/生理：
| 字段 | 类型 | 含义 | iOS 端属性 |
|---|---|---|---|
| odometer | str | 里程 km（"3.04"） | `odometer` |
| calorie | str | 千卡（174.2） | `calorie` |
| stepCount | str | 步数（2743） | `stepCount` (Ti) |
| stepMinute | str | 步频 步/分（166.24） | `stepMinute` |
| stepLength | float | 步长（0） | — |
| avgPace | str | 平均配速（05'25''） | `avgPace` |
| avgSpeed / maxSpeedPerHour / minSpeedPerHour | str | 平均/最高/最低时速 km/h（11.07 / 12.11 / 0.00） | `avgSpeed`/`maxSpeedPerHour`(Tf)/`minSpeedPerHour`(Tf) |
| maxSpeed | str | 最高速度（空） | — |
| paceStr | list | 每公里分段配速 [{km:"1",t:"05'15''"}…] | `paceStr`（本地为 NSString） |
| minuteSpeedStr / minuteSpeed | list | 每分钟速度 [{min:"1",v:"11.49"}] | `minuteSpeed`（本地为 NSString） |
| paceTimeStr→(pace) | — | 配速时间串 | `paceTimeStr`、`pace` |

路线/轨迹：
| 字段 | 类型 | 含义 | iOS 端属性 |
|---|---|---|---|
| routeId | str | 跑区 id（"24"） | `routeId` |
| planRouteName / planRouteTBName | str | 跑区名（江安校区）/ 分表名 | `planRouteName` |
| beganPoint / endPoint | str | "lat|lng" 起终点 | `beganPoint`/`endPoint` |
| coordinatestr | str | 轨迹 JSON 串（见 3.2） | `coordinate`（+ `activePointStr` 途经点） |
| coordinate | list | （本批空）途经点/坐标集 | `pointConfigList` (NSArray) |
| routepolylinelist / routePolyline / routePolylineBh | str/list | 轨迹折线（Bh=贝塞尔平滑后） | `routePolylineBh` |
| needPassPointCount / alreadyPassPoint / alreadyPassPointResult / passedRouteCount / roundCount | int/str | 必经点数 / 已过点 / 结果 / 完成圈数 | `needPassPointCount`(TQ)（其余无） |
| randomPointStr | str | 随机打卡点 | `randomPointStr` |
| indoor | int | 是否室内运动 | `indoor`(Ti) |
| subType / subTypeJson / modementMode / type | str | 运动子类型/JSON/运动模式(2=室外跑?)/大类(0=跑步) | `modementMode`（type/subType 无） |
| resourceType | str | 来源类型（1） | `resourceType` |
| tableName | str | 服务端月表（202601） | — |
| sensorFile | str | 传感器数据文件名（上传 /api/l/v7/upload/sensorFile/ZipFile） | — |
| authInfos | list | 人脸验证信息（开始/中途/结束，AbnormalRecordServer.requstFaceCode） | `authInfos`/`startAuthInfos`/`endAuthInfos`（NSString） |
| sportImages | str | 运动拍照 | — |
| clientInfo / phoneVersion / changePhoneCount | str | 客户端信息/机型/换机次数（反作弊） | `phoneVersion` |
| groupOrderId | int | 约跑订单 | — |
| saySome / mood | str | 运动感言/心情 | — |

**有效性/反作弊/成绩（重点，多为服务端专用字段）**：
| 字段 | 类型 | 含义 | iOS 端属性 |
|---|---|---|---|
| isValid | str | 是否有效（"1"） | `isEffective` |
| validCount / totalValidCount | int | 有效次数/累计有效次数（1 / 0） | — |
| validOdometer / totalValidOdometer / cumulativeOdometer | float | 有效里程 | `validOdometer` |
| checkStatus | str | 审核状态（"1"） | `checkStatus` |
| checkResult | str | 审核结果 | `checkResult`(Ti) |
| considerStatus | str | 是否纳入考核（"0"） | `considerStatus`(Ti) |
| isCalculate / isDp | int | 是否已计算 / 是否代跑(dp) | — |
| credibilityScore / isCredibilityScoreValid | int | 可信度分 / 可信度分是否有效 | — |
| simGps / simSensor / avgGpsSim / virtualGps | str/float/int | GPS 模拟 / 传感器模拟 / GPS 平均相似度 / 虚拟定位标记 | `virtualGps`(Ti) |
| reduceScoreFace / reduceScorePoint / reduceScoreStep | int | 人脸/点位/步频 扣分 | — |
| isWhiteListValid / distantLtPercent / odoCoordinateNumber | int/float/str | 白名单有效 / 位移偏差百分比 / 里程点数 | — |
| creditScore | str | 体育课成绩分（空） | — |
| customReason / isValidReason | str | 异常原因 / 无效原因 | `isValidReason` |
| tip | str | 结论文案（"有效，纳入考核的跑步次数1次 "/"数据异常"） | `tip` |
| rank / scoreRule / needUpdate | str/int | 排名 / 评分规则 / 需重传 | `needUpdate` |

term_total_raw ↔ `/api/l/v6/termSportTotal`；账号字段 account.xh/uid ↔ NSUserDefaults `xh`（登录态，asm:74914 等大量读取）。相关模型类还有：`TermModel`（dump:193222：ID/xn/xq/stadate/enddate/name/isCurrentTerm… ↔ Directions.geojson data 项）、`TEManageTermlistModel`（termId/schoolYear/thisTerm）、`TEScoreModel`（教师端成绩：uid/courseId/itemName/results/score/periodTimes…）、`SDScoreSearchModel/SDAttendanceRecordModel`（成绩查询/考勤记录）。运动端记录查看/申诉 VC：`SPRecordVC/SPRecordDetailVC/RecordReconsiderVC`（申诉：reconsiderSaveWithSportIdStr:withContent:withContact:，dump:116128 方法表）。

### 3.4 本 dump 的数据观察（中性描述）

- 10 条记录全部 type=0 跑步、江安校区、单次 ~3.03–3.24 km / 16–23 分钟、avgSpeed ~11 km/h、配速 ~5'25"/km —— 高度同质（连续多日、几乎相同轨迹起终点）。
- 5 条"数据异常"记录中存在 §3.2 所述字符串型坐标 + 恒定 ac=30、或瞬时速度 12–17 m/s 的样本；`maxSpeedPerHour`、`simGps`、`credibilityScore` 等字段在 dump 中为 0/空（未回填），有效性判定文案由服务端 `tip` 下发。

---

## 4. 其它值得注意的静态数据

### 4.1 内嵌服务器地址
- 业务 API 根：`https://tyapp.chingo.cn/cgapp`（硬编码，148 处调用）；部分旧接口用 `http://`（h5Model/detail/19、appmodels/feedback/list，**明文 http**）。
- XJTY 专用：`http://ggtypt.xjtu.edu.cn/cgapp/appmodels/feedback/list`（西安交大自建域名）。
- 遗留/文档：`http://www.tyys.zju.edu.cn/ptm`（浙大体育部链接）。
- API 路径集（str 提取，约 110 个）：`/api/l/v6/*`（登录 checklogin/token、attendance/kaoqin 考勤、course/courselist 课表、special/pq/sportsTest 体质测试、group 约跑、im/chatpush 融云推送、statistics、termSportTotal…）、`/api/l/v7/*`（sportlist、sport/detail、savesports、sportsId、advance、quick、face/register、upload/sensorFile|sensorZipFile）、`/api/v2/*`（school/detail、weather、phoneset）、`/api/version`、`/api/l/school/info`、`/api/l/sport/tip`。

### 4.2 灰度/开关配置
- 服务端下发：`SportConfigModel`（dump:17993，13 项运行开关）：gpsAccuracy、ableUpdatePassword、maxPauseCount、isOpenPause（可否暂停）、isOpenAppprivacy、isReconsider（可否申诉）、faceSimilar（人脸相似度阈值）、lowestSportTime/lowestOdometer（有效门槛）、criteriaOfAssessmentUrl、closePauseTip/closeFeedback、cheatTip（作弊提示文案）；接口 `/api/l/v6/getConfig`、`/api/l/v6/set`。
- `SPConfigModel`（title/descriptions/isChecking/isOpen）+ `SPConfigVC/SPConfigRadarV`：首页"锻炼配置"展示页。
- `SportTypeModel`（34 项，per 运动项配置）：vtime/vdistance/vcount（有效时长/里程/次数）、maxSpeed/minSpeed、isUseSensor、openStart/EndPointFace、authType、sensingRange/preSensingRange（打卡感应圈）、isRandomWayPoint、finishDistance、indoor…即"各校各项目规则"由服务端灰度下发。
- NSUserDefaults 持久化键（asm/ClearInfoTool 提取）：`xh`、`tid`、`token`、`serverUrl`、`schoolId`、`username/password`（登录请求）、`USER_FRIST_OPEN`、`SP_SELECTED_SPORTID`、`attendanceTimes`、`sportTypeID`、`IS_NEW_DOENLOAD`（原文拼写）；归档文件 Documents/`AuthModel.arc`、`PERSON_INFO_PATH%@.arc`、`modelsDataPath%@.arc`、`discoverDataPath.arc`、`EDBaseInfo_1/`、`ActivityInfo/`（items_%@_%@_%@、config_%@_%@_%@、diary_%@…、studentList_%@…）。

### 4.3 证书/公钥 Pinning
- **无 pinning**：内嵌 AFNetworking `+[AFSecurityPolicy defaultPolicy]` = `setSSLPinningMode:0 (AFSSLPinningModeNone)`（asm:739880–739895）；包内无任何 .cer/.der/.pem/.crt。
- ATS：Info.plist `NSAppTransportSecurity.NSAllowsArbitraryLoads = true`（全局允许 http）。
- 传输安全实际依赖：登录口令仅 `[SecurityUtil encodeBase64Data:]` Base64（asm:397070 上下文）；H5↔原生有 `encrypt` 桥；`/api/l/v6/token`、JWT（WKJWTWebModuleVC.requstJwtToken）。

### 4.4 审计/埋点上报地址（SDK 内嵌，硬编码）
- 腾讯 Bugly（crash/rqd）：`https://ios.bugly.qq.com/rqd/sync`、`https://ios.bugly.qcloud.com/rqd/sync`、`http://rqd.uu.qq.com/rqd/sync`、`https://ios.bugly.cros.wr.pvp.net`、`https://bugly.qq.com`。
- 友盟 UMeng（仅 ZDTY 品牌启用 setYMTJ）：`https://ulogs.umeng.com|umengcloud.com(/unify_logs,/zcfg)`、`https://errnewlog(os).umeng.com(/upload,/api/crashsdk/validate,/api/crashsdk/logcollect)`、`https://utoken.umeng.com/api/postZdata|updateZdata/v2`、`msg.umengcloud.com`、UMZid 类（dump:412340）。
- 高德 AMap（定位/地图审计）：`logs.amap.com/ws/log/upload`、`adiu.amap.com/ws/device/adius`、`restsdk.amap.com(/v3/iasdkauth,/v3/config,/v4/grasproad/driving…)`、`mpsapi.amap.com`、`m5.amap.com`。
- 微信 OpenSDK：`open.weixin.qq.com/connect/...`、`long.open.weixin.qq.com`；极光 pushKey 已在 §1.2。

### 4.5 其它
- URL scheme：`cgty.club.com`（旧创高域名 scheme）+ `wx5d03b600e22ab45a`（**ZDTY 的微信 key，与包身份 huake 不符**）+ `QQ1107687359`/`tencent1107687359`（ZDTY/XGDTY 的 QQ id）——Info.plist 混入多品牌产物，与 CFBundleName=zdty 一致，说明该 Info.plist 由 ZDTY 构建模板改包而来。
- LSApplicationQueriesSchemes：`cgapplab`（旧版实验室 App）、`weixinULAPI`、`weixin`。
- UIBackgroundModes：`audio` + `location`（后台持续 GPS 跑步记录 + 语音播报）；UIDeviceFamily=1（iPhone only）；MinimumOSVersion 9.0；构建环境 Xcode 16.2 / iphoneos 18.2 SDK。
- 隐私用途描述与功能对应（相机=运动拍照/扫码、定位=运动记录、麦克风=语音播报、运动=步数）。
- App 包含完整 FairPlay SC_Info（CGTY.sinf 等）与 _CodeSignature/CodeResources（App Store 分发签名）。

---

## 5. 未完成 / 待验证清单

1. **HKTY 品牌身份未定**：包内无 Info_HKTY.plist/启动图，仅知 targetType=3、schoolId=5、bundle id com.chinahzchingo.hkty；显示名需查其它渠道（App Store / 服务器 school/detail）。
2. **config_BJWGYTY.plist 未随包**（代码 switch case 5 引用）；BJWGYTY 对应学校（schoolId=49）未验证。
3. **MotionRecordModel 之外的映射未穷尽**：records 中 ~30 个字段（credibilityScore、simGps、reduceScoreFace/Point/Step、changePhoneCount、isWhiteListValid、distantLtPercent、groupOrderId、subTypeJson 等）在本地类（dump 全类扫描 odometer/avgPace/… 探针）未找到 property，推测仅在服务端 JSON 或 H5 端使用；如需精确归属应反查 SPRecordDetailVC/AbnormalRecordServer 的取值代码。
4. **fetchTargetType 的"其它品牌构建"假设未验证**：本包返回常量 0；无法从单一 ipa 证明其他品牌包中该函数被编译成其它常量（属构建期差异），只能确认代码结构支持 6 品牌。
5. **Assets.car（49 MB）未清点**：需 assetutil/acextract 才能列出条目（本机工具受限）。
6. **tnn.metallib / chingo-face-sdk 模型细节未提取**（人脸检测/活体的具体模型结构与置信度阈值未分析）。
7. **AMap offlinePackage.plist 仅读了头部**（NSKeyedArchiver 省份清单未展开）。
8. **JS 桥 handler 的参数协议未逐个还原**（message.body 各字段含义需看各 didReceiveScriptMessage 分支，本次仅枚举了 handler 名）。
9. `SPConfigModel` 与服务端 `/api/l/v6/getConfig` 返回 JSON 的字段级对齐未做。
10. cgty-strings.txt 为 ASCII strings（无中文），中文文案证据均来自 plist/geojson/records-dump 与 asm 常量注释，未做 Unicode strings 二次提取。

## 6. 主要证据索引
- 品牌：asm 593104(AppDelegate switch) / 189508(fetchTargetType=0) / 189610(loadData 白名单+exit) / 101141(NewHomeVC 闸门) / 617988(registerSDK) / 425169(schoolId 表) / 546604(XJTY 反馈域名) / 397683(隐藏选校) / 74924(isSignOut)；str 138262-138268、139167-139172；config_*.plist plutil 实测。
- 资源：find/strings 实测；storyboard/nib VC 名见 §2.3；asm 185300-185410(JS 桥 21 handler) / 462100、349000、651020(其余 WK VC)；dump 46196/63333/51305/74708/118180。
- 记录：records-dump.json python 解析（§3）；dump 52165(MotionRecordModel) / 193222(TermModel) / 17993(SportConfigModel) / 51668(SportTypeModel) / 116111(SPRecordNet)；asm 426704(sportlist)。
- 其它：asm 739880(无 pinning) / 397070(Base64 口令) / 803(serverUrl)；Info.plist plutil 实测；str 端点清单 §4。
