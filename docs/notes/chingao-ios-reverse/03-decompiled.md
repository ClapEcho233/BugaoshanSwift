# 03 · IDA Hex-Rays 批量反编译报告（创高体育 iOS 5.2.7 / CGTY arm64）

> 静态分析，无任何网络请求。对象：`Payload/CGTY.app/CGTY`（arm64，已砸壳，全 strip，纯 ObjC ≈1785 应用类）。
> 工具链：`/Applications/IDA Professional 9.1.app/Contents/MacOS/idat`（headless，`TVHEADLESS=1`，Hex-Rays ARM64 许可正常）。
> 脚本：`/tmp/chingao-ios/ida/export.py`（批量）+ `export2~11.py`（定向补充），全部退出码 0，**Hex-Rays 无一失败，未启用 llvm-objdump 兜底**。

## 1. 反编译覆盖情况

| 轮次 | 脚本 | 目标 | 产物数 |
|---|---|---|---|
| 1 | export.py | 关键词批量（`upload|sport|run|login|sign|aes|crypt|md5|encrypt|device|imei|header|sensor|zip|gps|track|point|score|record|school|field|site|net|http|request|param|secret`，大小写不敏感）命中 **7311** 个函数（优先档 1313 / 其余 5998），按「核心类 > 优先关键词 > 应用类 > 第三方 SDK」排序截断至 600 上限；另有 175 个无条件目标（AppDelegate 启动、AFNetworking 发起点、自定义 Net 类全部方法、协议字符串 xref 26 个） | 600 |
| 2~11 | export2~11.py | 定向补充：sign 的 C++ 核心 `sub_100BB7B4C` 及其摘要/压缩函数、`NetManger`/`NameTool`/`GlobalActiveManger`/`AuthModel`/`FMDBMethod`/`StepManger`/`HXHTool`/`MotionRecordModel`、AES/MD5 分类方法、`FixedTypeServer/FreeTypeServer/RandomTypeServer/RangeTypeServer` 等 | 292 |
| 合计 | | | **892 个 .c** |

- 产物目录：`/tmp/chingao-ios/report/ida-export/`（892 个伪代码文件 + `index.md` 全量索引：地址/函数名/文件名/档位；中间索引 `index2-targeted.md`）。
- 文件名格式 `<地址16进制>_<安全函数名>.c`，文件头两行注释为原始函数名、地址与档位（uncond/pri/rest/targeted）。
- 失败列表：**0**（两轮 600+292 全部成功；`sub_100BB97EC/sub_100BB96FC` 两个地址非函数入口未导出，不影响结论）。
- 截断策略说明：关键词命中远超 600，若按字母序截断会把 SP*/TE*/Sport* 等核心应用类挤掉（AMap/BLY 等第三方 SDK 的 upload 噪声占大头），故按上述优先级排序；这是对任务「超出按 upload/sign/crypt/login/sensor/gps 优先截断」的实现选择。

## 2. 关键路径伪代码摘录

### 2.1 上传运动 JSON 构造

**`+[NetTool getSportDataStr:]` @ `0x1000ff1c4`**（文件 `1000ff1c4_NetTool_getSportDataStr.c`，tier uncond）

```c
uname(&v88);
machine = [NSString stringWithCString:v88.machine encoding:4];   // 机型, 逗号→点
sysVer  = [[UIDevice currentDevice] systemVersion];              // %.1f
imei    = [[GlobalActiveManger share] imei];
appVer  = [[NSBundle mainBundle] infoDictionary][CFBundleShortVersionString];
phoneVersion = [NSString stringWithFormat:@"%@,%@,%@|%@", machine, sysVer, imei, appVer];
// alreadyPassPoint = "1;2;...;accumulatePassCount"（循环 1..accumulatePassCount 拼分号）
// alreadyPassPointResult = authInfos 数组逐项 "pointId:result" 分号拼接
...
[NSString stringWithFormat:
 @"\"xh\":\"%@\",\"sportId\":\"%@\",\"currentDate\":\"%@\",\"calorie\":\"%@\",\"odometer\":\"%@\","
 @"\"avgSpeed\":\"%@\",\"activeTime\":\"%@\",\"beganPoint\":\"%@\",\"endPoint\":\"%@\",\"isValid\":\"%@\","
 @"\"planRouteName\":\"%@\",\"modementMode\":\"%i\",\"routePolylineBh\":\"%@\",\"endTime\":\"%@\","
 @"\"beginTime\":\"%@\",\"routeId\":\"%@\",\"phoneVersion\":\"%@\",\"alreadyPassPoint\":\"%@\","
 @"\"name\":\"%@\",\"stepCount\":\"%i\" ,\"isValidReason\":\"%@\" ,\"pace\":%@ ,\"avgPace\":\"%@\","
 @"\"lastOdometerTime\":\"%@\" ,\"minuteSpeed\":%@,\"maxSpeedPerHour\":\"%.2f\",\"minSpeedPerHour\":\"%.2f\","
 @"\"stepMinute\":\"%@\",\"alreadyPassPointResult\":\"%@\",\"needPassPointCount\":\"%lu\","
 @"\"randomPointStr\":%@,\"virtualGps\":\"%i\" ",   // randomPointStr 非空时才带该字段
 xh, sportId, currentDate, calorie, odometer, avgSpeed, activeTime, beganPoint, endPoint,
 isValid, planRouteName, movementMode, routePolylineBh, endTime, beginTime, routeId,
 phoneVersion, alreadyPassPoint, xm(姓名), stepCount, isValidReason, paceStr, avgPace,
 lastOdometerTime, minuteSpeed, maxSpeedPerHour, minSpeedPerHour, stepMinute,
 alreadyPassPointResult, needPassPointCount, randomPointStr, [record virtualGps]];
```

要点：字段名原样保留 app 拼写错误（`modementMode`）；`name` 是学生姓名 `xm`；`phoneVersion = 机型,iOS版本,imei|app版本`；`virtualGps` 仍随记录上传（语义见 §2.7）。

**`+[NetTool getParStr:isHavePhoto:]` @ `0x1000ff0f8`**（`1000ff0f8_NetTool_getParStr_isHavePhoto.c`）——AES 前的完整明文：

```c
sportData = [NetTool getSportDataStr:record];
if (isHavePhoto)
  return [NSString stringWithFormat:"{%@,\"coordinate\":%@,\"sportImages\":1}", sportData, record.activePointStr];
else
  return [NSString stringWithFormat:"{%@,\"coordinate\":%@}",        sportData, record.activePointStr];
```

### 2.2 savesports 上传（运动成绩提交）

**`+[ChingoTestNet uploadInfoDebug:isHavePhoto:success:failure:]` @ `0x100147328`**（tier uncond）

```c
secret = [[GlobalActiveManger share].authModel secret];
key    = [secret length] < 0x11 ? @"1234567890asdfgh" : [secret substringWithRange:(0,16)];  // 兜底硬编码 key
plain  = [NetTool getParStr:record isHavePhoto:photo];
enc    = [SecurityUtil encryptAESDataWithKey:plain withKey:key];       // AES-128-ECB-PKCS7, 见 §2.4
body   = @{@"jsonsports": [SecurityUtil encodeBase64Data:enc]};
server = [NSUserDefaults objectForKey:@"serverUrl"];
https  = [[NSUserDefaults objectForKey:@"isUseHttps"] boolValue];
[[NetManger shareManger] postWithRealmNameStr:server parameters:body
      withTimeoutInterval:64.0f isUseHttps:https apiStr:@"/api/l/v7/savesports" ...];
```

### 2.3 请求头构造（iOS 版 "client/v1" 等价物）

**`+[BaseNetTool setHeadersWithAPiStr:withParams:withSerializer:withSecret:withtToken:]` @ `0x100070894`**（tier uncond）

```c
parts = [SignUtil signWithParams:params withApiStr:apiStr withSecret:secret];   // 4 段, 见 §2.4 尾
if ([parts count] == 4) {
  [serializer setValue:parts[3] forHTTPHeaderField:@"sign"];
  [serializer setValue:parts[1] forHTTPHeaderField:@"timestamp"];
}
[serializer setValue:[NSString getAgent]                 forHTTPHeaderField:@"User-Agent"];
[serializer setValue:@"azk3t4jrcfm5772t"                forHTTPHeaderField:@"app-key"];   // 硬编码
[serializer setValue:token                               forHTTPHeaderField:@"cgAuthorization"];
[serializer setValue:[GlobalActiveManger share].imei     forHTTPHeaderField:@"imei"];
[serializer setValue:[NameTool getMyNickName:apiStr]     forHTTPHeaderField:@"v1"];
[serializer setValue:[NameTool getMyFullName:apiStr]     forHTTPHeaderField:@"client"];
```

**`+[NSString getAgent]` @ `0x10006cac8`**：`User-Agent = "<可执行名>/<app版本>(Linux;iPhone <iOS版本>;iPhone <机型>)"`，如 `CGTY/5.2.7(Linux;iPhone 16.1;iPhone iPhone14,3)`（自报 Linux，与 Android UA 拉齐）。

**`+[NameTool getMyNickName:]` @ `0x100119c48`** —— `v1` 头：

```c
if ([apiStr isEqualToString:@"/api/l/v6.1/savesports"])
    src = [NSUserDefaults objectForKey:@"HEADER_V1_KEY"] ?: @"error";   // v6.1 端点特例！
else
    src = [NSString getCurrentTimeStamp];
return [src md5String];   // CC_MD5 小写 hex（-[NSData md5String] @0x100325498）
```

**`+[NameTool getMyFullName:]` @ `0x100119cf8`** —— `client` 头 = AES 加密的设备环境检测 JSON：

```c
ClientInfoModel *m = [ClientInfoModel new];
[m setS:    走 _dyld_get_image_header(0) 的 load commands 找 __RESTRICT/__restrict 段 ? @"0" : @"1"];
[m setRoot: /Applications/Cydia.app、/private/var/lib/apt/、/private/var/lib/cydia、/private/var/stash 任一存在 ? @"1" : @"0"];
[m setT:    [NSString getCurrentTimeStamp]];
[m setHeap: @"0"];
[m setB:    bundleId 在白名单 {com.chinahzchingo.huake/hkty/xajd/zdty/xgdty/bjwgyty, com.chingoTest.iphoneClient} 内 ? @"0" : @"1"];  // 重打包检测
key = secret.len<17 ? @"1234567890asdfgh" : [secret substringWithRange:(0,16)];
return [[SecurityUtil encodeBase64Data:[SecurityUtil encryptAESDataWithKey:[m mj_JSONString] withKey:key]] ...];
```

### 2.4 sign 签名与 AES/MD5

**`+[SignUtil signWithParams:withApiStr:withSecret:]` @ `0x1001f2dfc`**（tier uncond）

```c
filtered = [NSMutableDictionary screeningEmptyValueDictionary:params];  // 0x10019d2e8 去空值
sorted   = [NSMutableDictionary getDictionarySorting:filtered];        // 0x10019d04c 按 key 升序（keys/values 同步选择排序）
concat   = [NSArray newGetArrayConcatenationString:sorted];            // 0x100086158 拼成 k=v&k=v
input    = [NSString stringWithFormat:@"%@?%@", apiStr, concat];       // "apiStr?查询串"
sub_100BB7B4C(secret.UTF8String, input.UTF8String, &buf);              // C++ 混淆签名核心
return [[NSString initWithUTF8String:buf] componentsSeparatedByString:@"|"];  // 输出 4 段
```

**`sub_100BB7B4C` @ `0x100BB7B4C`**（tier targeted，549 行）要点：
- 入参 `(secret, "api?params")`，出参 `|` 分隔 4 段（`[1]`=timestamp、`[3]`=sign）。
- `std::chrono::system_clock::now()/1000` 取秒级时间戳，经 **splitmix64**（常量 `0xBF58476D1CE4E5B9`/`0x94D049BB133111EB`）混淆生成种子并 vrev64 写入。
- 用**硬编码散布字节**（0xAD,0x12,0x5B,0x6D,0x2A,0x23,…）拼出 32 字节 AES 密钥，`sub_100BB738C/sub_100BB77FC`（AES init/decrypt）解出一段 0x41 字节密钥块（前 20 字节做对齐校验后剥掉），得到参与签名的内部密钥。
- `sub_100BB7ACC` 把查询串切分为 ≤500 段，`qsort`+`sub_100BB89C8` 排序后回拼；缓冲区拼装顺序：`key || api?sortedParams || timestamp(8B, 小端 vrev64) || reversed(key)`。
- 摘要为 `sub_100BB8F68 → sub_100BB9078 → sub_100BB92B4`：**64 字节分组、8×32bit 状态的自定义压缩函数**，未匹配任何标准 MD5/SHA1/SHA256/SM3 公开常量（魔改 Merkle–Damgård），结果十六进制输出（`sub_100BB8EB4`）。
- 最后把 `protocol_version` 字符串的 5 个字符插入固定下标 12/28/36/38/58 位置做扰动。

**AES**：`-[NSData AES256EncryptWithKey:]` @ `0x10001d1d0`：

```c
char key[33] = {0}; [keyStr getCString:key maxLength:33 encoding:NSUTF8StringEncoding];
CCCrypt(kCCEncrypt/*0*/, kCCAlgorithmAES/*0*/, 3/*kCCOptionPKCS7Padding|kCCOptionECBMode*/,
        key, 0x10 /*kCCKeySizeAES128!*/, NULL /*iv*/,
        self.bytes, self.length, out, self.length+16, &outLen);
```

⚠️ 名为 AES256 实为 **AES-128-ECB-PKCS7**（keyLength=16、无 IV）。上层封装 `+[SecurityUtil encryptAESDataWithKey:withKey:]` @ `0x1001ee314`（UTF8 → 上述方法），Base64 `+[SecurityUtil encodeBase64Data:]` @ `0x1001ee210`。

**MD5**：`-[NSString md5Encrypt]` @ `0x1000a8068` = `CC_MD5` **大写** hex；`-[NSString md5String]` @ `0x100334970` → `-[NSData md5String]` @ `0x100325498` = `CC_MD5` **小写** hex（`v1` 头用小写）。

### 2.5 传感器上传

**采集**：`-[StepManger startManger]` @ `0x100168f68`（tier targeted）：

```c
if ([CMPedometer isStepCountingAvailable] && [CMPedometer isDistanceAvailable]) {
    [pedometer startPedometerUpdatesFromDate:[NSDate new] withHandler:...];          // 计步
    motionManager.accelerometerUpdateInterval = 0.1;                                  // 10Hz
    [motionManager startAccelerometerUpdatesToQueue:[NSOperationQueue new] withHandler:^(...){
        // block sub_100169570/sub_1001695EC: 把加速度值包成 NSNumber<float>
        [delegate currentSensorData:[NSNumber numberWithFloat:v]]; }];
    sourceTimer = dispatch_source_create(timer, ..., dispatch_queue_create("timerQueue",0)); // 定时落库
}
```

**缓存**：`-[HXHTool currentSensorData:]` @ `0x10014532c`：`saveCount<=36000 且未暂停` 时 append 到 `sensorDataList`。落库 `-[FMDBMethod updateSensorData:sportId:]` @ `0x100025b50`：读取 `RecordTableList.sensor` 列，逗号追加合并写回（`update RecordTableList set sensor = '%@' ...`）。

**上传 A（gzip 包）**：`-[HXHTool uploadSensorData]` @ `0x100145ca0` → **`+[ChingoTestNet getHehe:success:failure:]`** @ `0x100147de4`：

```c
rows = [[FMDBMethod shareFMDB] featchSensorWithSportId:sportId];      // 0x100025dcc: select * from RecordTableList where RecordName1=...
json = [NSString stringWithFormat:@"[%@]", rows];
gz   = [ZipTool gzipCompress:[json UTF8data]];                        // gzip 压缩（非 zip 归档）
b64  = [SecurityUtil encodeBase64Data:gz];
path = [TextFileTool writeToFileWithTxt:b64 textName:[sportId stringByAppendingString:@".txt"]];
file = [NSFileHandle fileHandleForReadingAtPath:path] readDataToEndOfFile];
// ParameterModel{name=fileName=@"<sportId>.txt", fileName, data=file, mimeType=@"image/txt"}
[[NetManger shareManger] uploadWithRealmNameStr:server
      parameters:@{sportId: sportId, sensorZipFile: @"<sportId>.txt"}
      apiStr:@"/api/l/v7/upload/sensorZipFile" uploadParam:@[fileParam] withTimeoutInterval:64 ...];
```

**上传 B（AES JSON）**：`+[ChingoTestNet getNameH:success:failure:]` @ `0x10014791c`：

```c
rows = [[FMDBMethod shareFMDB] featchSensorWithSportId:sportId];
payload = [NSString stringWithFormat:@"[%@]", rows];
key = secret.len<17 ? @"1234567890asdfgh" : secret[0,16);
body = @{ @"sportId": sportId,
          @"sensorFile": b64(AES128ECB(payload, key)) };
POST /api/l/v7/upload/sensorFile   （NetManger postWithRealmNameStr…, 64s）
```

### 2.6 登录与请求总入口

**`+[LoginNet requstLoginWithAdminInfo:withSchoolIMSModel:success:failure:]` @ `0x1001379b4`**（tier uncond）：

```c
body = @{provinceCode: school.provinceCode, randomCode: school.randomCode,
         username: adminInfo[@"username"], password: adminInfo[@"password"]};   // 参数层明文(传输走 HTTPS)
[[NetManger shareManger] postWithRealmNameStr:school.serverUrl parameters:body
      withTimeoutInterval:13.0f isUseHttps:1 apiStr:@"/api/f/v6/login" ...];
```

**`-[NetManger postWithRealmNameStr:parameters:withTimeoutInterval:isUseHttps:apiStr:success:failure:]`** @ `0x100126ddc`：`apiStr` 含 `"/l/"`（需登录态的接口）→ 先走 `TokenUtils` token 刷新流程再放行；否则直接 `+[RequstUtils postWithRealmNameStr:…]` @ `0x100156640` → `BaseNetTool setHeaders(With|Without)Token…` → `AFHTTPSessionManager POST:parameters:headers:progress:success:failure:`（AFNetworking 3.x，请求发起点已在导出集内）。

### 2.7 virtualGps：iOS 端的伪 GPS 反作弊计数

**`-[HXHTool timerAction:]` @ `0x10014362c`**（tier targeted）：

```c
[self altitude];                       // d0
if (altitude == 0.0) {
    [self verticalAccuracy];           // d0
    if (verticalAccuracy == -1.0) {    // 无海拔/垂真精度缺失 → 疑似模拟定位
        [self setVirtualGpsFlag: self.virtualGpsFlag + 1];
        [self.motionRecordModel setVirtualGps: self.virtualGpsFlag];
    }
}
```

恢复运动时（`-[HXHTool restorationMovement:withMapView:withMotionRecordModel:]` @ `0x1001418a8`）`setVirtualGpsFlag: record.virtualGps` 续算；`init` 置 0；DB 列 `RecordTableList.virtualGps int default 0`（建表/升级 SQL @ `0x1000247a4`/`0x1000238e4`）；上传见 §2.1 的 `"virtualGps":"%i"`。

### 2.8 三种运动模式与启动

- 固定路线：`-[FixedTypeServer startWithSportTypeModel:withMapView:]` @ `0x1000a17d8`、`gpsType` @ `0x1000a2dec`（路过点/`accumulatePassCount` 判定、MACircle 打点）。
- 自由/区间：`-[FreeTypeServer startWithSportTypeModel:withMapView:]` @ `0x10017c140`、`-[RangeTypeServer startWithSportTypeModel:withMapView:]` @ `0x1000dab28`。
- 随机路线：`-[RandomTypeServer startWithSportTypeModel:withMapView:]` @ `0x1001af48c`、`requstRoute_isAppend:` @ `0x1001af9b4`、`parserPointArray` @ `0x1001afcc4`、`judgeAction` @ `0x1001afeb4`。
- 分发：`+[SportPrepareServer startSportWithFixedType:…]` @ `0x100192f38` / `startSportOfFreeOrRangeType:` @ `0x1001929ec` / `startSportWithRandomType:withRandomIndex:` @ `0x100192cac`。
- `-[AppDelegate application:didFinishLaunchingWithOptions:]` @ `0x1001b2128`：按 bundleId 加载多校配置 `config_Chingo/HKTY/XGDTY/XJTY/ZDTY/BJWGYTY.plist`。

## 3. 与 Android 协议可能不同的疑点

1. **virtualGps 在 iOS 5.2.7 仍存在且被上传**（§2.7）：语义是「altitude==0 且 verticalAccuracy==-1 的定位回调计数」——iOS 模拟定位的典型指纹。Android 端若靠该字段判作弊，iOS 侧阈值/含义需单独对齐；不能把 Android 的字段值直接套用。
2. **`client/v1/seg1` 在 iOS 不是 URL 路径，而是两个 HTTP 头**：`client`（AES-128-ECB 加密的设备环境 JSON：越狱检测 s/root、时间 t、heap、重打包白名单 b）与 `v1`（`md5(当前秒级时间戳)` 小写；**仅 `/api/l/v6.1/savesports` 特例为 `md5(NSUserDefaults HEADER_V1_KEY)`**，疑为服务端灰度开关）。Android 的 `seg1` 在 iOS 对应物是 `sign` 头的 4 段 `|` 输出（`[1]`=timestamp、`[3]`=sign），无独立 seg 概念。
3. **sign 算法为 iOS 专属 C++ 混淆实现**（`sub_100BB7B4C`）：splitmix64 时间戳种子 + 硬编码 AES 解密出的内部密钥 + 自定义 64 字节分组摘要（无标准 MD5/SHA 常量）+ `protocol_version` 字符插入扰动。与 Android 常见的「md5(secret+params+ts)」结构大概率不同，跨端复刻签名需逆该摘要函数。
4. **AES 参数**：iOS 实为 **AES-128-ECB-PKCS7**（`AES256EncryptWithKey:` 名不副实，CCCrypt keySize=0x10、无 IV），key=`authModel.secret` 前 16 字符，兜底硬编码 **`1234567890asdfgh`**；Android 端若为 AES-256/CBC 则不互通。
5. **固定头**：`app-key: azk3t4jrcfm5772t`（硬编码，见 `0x100070894`）、`imei` 头来自 `GlobalActiveManger.imei`（iOS 无真 IMEI，应为自定义设备号/IDFV 派生，setter 未在导出集中见到赋值源头，疑在登录响应后写入）。
6. **端点双版本并存**：`/api/l/v6.1/savesports`（旧，`v1` 头特例）与 `/api/l/v7/savesports`（新，本次反编译确认实际调用）；传感器双通道 `/api/l/v7/upload/sensorFile`（AES+Base64 的 `sensorFile` 字段）与 `/api/l/v7/upload/sensorZipFile`（gzip+Base64 写 `.txt` 后 multipart，mimeType 竟为 `image/txt`）。
7. **服务器可切换**：`serverUrl`/`isUseHttps` 存 NSUserDefaults，默认 `https://tyapp.chingo.cn/cgapp`，内置校园域如 `http://tyapp.chingo.cn/cgapp`、`http://ggtypt.xjtu.edu.cn/cgapp`；UA 自报 `Linux;iPhone …` 与 Android 对齐。
8. **反作弊集中在 `client` 头**：__RESTRICT 段检测、Cydia/apt/stash 路径、bundleId 白名单（`b=1` 即非官方包），服务端可据此风控；iOS 端未发现 Frida/调试器检测（导出集内未见 ptrace/sysctl 反调试调用）。

## 附：关键文件清单（节选）

| 路径 | 类/方法 | 地址 |
|---|---|---|
| 1000ff1c4_NetTool_getSportDataStr.c | +[NetTool getSportDataStr:] | 0x1000ff1c4 |
| 1000ff0f8_NetTool_getParStr_isHavePhoto.c | +[NetTool getParStr:isHavePhoto:] | 0x1000ff0f8 |
| 100147328_ChingoTestNet_uploadInfoDebug_isHavePhoto_success_failure.c | +[ChingoTestNet uploadInfoDebug:…] | 0x100147328 |
| 100147de4_ChingoTestNet_getHehe_success_failure.c | +[ChingoTestNet getHehe:…]（sensorZipFile） | 0x100147de4 |
| 10014791c_ChingoTestNet_getNameH_success_failure.c | +[ChingoTestNet getNameH:…]（sensorFile） | 0x10014791c |
| 100070894_BaseNetTool_setHeadersWithAPiStr_withParams_withSerializer_withSecret_withtToken.c | +[BaseNetTool setHeaders…] | 0x100070894 |
| 1001f2dfc_SignUtil_signWithParams_withApiStr_withSecret.c | +[SignUtil signWithParams…] | 0x1001f2dfc |
| 100bb7b4c_sub_100BB7B4C.c（及 100bb9078/100bb9198/100bb92b4/100bb8c98 等） | sign C++ 核心/摘要 | 0x100BB7B4C… |
| 10001d1d0_-_NSData_AES256EncryptWithKey.c | -[NSData AES256EncryptWithKey:] | 0x10001d1d0 |
| 100325498_-_NSData_md5String.c / 1000a8068_-_NSString_md5Encrypt.c | MD5 小写/大写 | 0x100325498 / 0x1000a8068 |
| 100119c48_NameTool_getMyNickName.c / 100119cf8_NameTool_getMyFullName.c | v1 / client 头 | 0x100119c48 / 0x100119cf8 |
| 10006cac8_NSString_getAgent.c | +[NSString getAgent]（UA） | 0x10006cac8 |
| 100168f68_-_StepManger_startManger.c | -[StepManger startManger]（传感器采集） | 0x100168f68 |
| 10014362c_-_HXHTool_timerAction.c | -[HXHTool timerAction:]（virtualGps 判定） | 0x10014362c |
| 100126ddc_-_NetManger_postWithRealmNameStr_….c / 100156640_RequstUtils_post….c | 自定义 client 入口 | 0x100126ddc / 0x100156640 |
| 1001379b4_LoginNet_requstLoginWithAdminInfo_….c | 登录 | 0x1001379b4 |
| 1001b2128_-_AppDelegate_application_didFinishLaunchingWithOptions.c | 启动 | 0x1001b2128 |

完整对照见 `/tmp/chingao-ios/report/ida-export/index.md`（892 项）。
