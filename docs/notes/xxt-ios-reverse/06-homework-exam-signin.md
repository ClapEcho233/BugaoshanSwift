# 06 · 作业 / 考试 / 签到分析（学习通 iOS 7.0.1 静态逆向）

> 分析员：w6（作业/考试/签到）。样本 `/tmp/xxt/Payload/ChaoXingStudy.app/ChaoXingStudy`（arm64 砸壳）。
> **纪律**：全程只读，未向 chaoxing/超星/任何第三方服务器发送请求，未执行样本。
> 证据形式：函数名 + vmaddr（`0x100000000 + strings 文件偏移`）；伪代码来自 IDA 9.1 Hex-Rays（专属库 `ida-w6`，导出目录 `/tmp/xxt/report/w6-*` 与共享 `/tmp/xxt/report/ida-export/`）。
> 上游材料：`01-endpoints.md`（端点制图）、`05-community-baseline.md`（社区基线）。

---

## 0. 结论速览

| 问题 | 结论 |
|---|---|
| 课堂签到 iOS 原生提交用哪代接口？ | **原生专有第四代**：`GET <fanya域名>/usersign/addsign?signId&userId&time&phoneId&enc&ctype=stusign`，enc = `MD5(signId-uid-time-phoneId)`（§1.1，与社区三代路径都不同） |
| 四变体（普通/拍照/位置/二维码）在 iOS 哪实现？ | 提交入口只找到原生 addsign；preSign/studentSign(rcode)/pptSign 家族在 iOS 全是 **WebView H5 URL**（§1.2），无 `pptSign/stuSignajax` 原生参数构造代码 |
| 二维码签到 enc 十秒一变在 iOS 侧的机制？ | 二维码内容（enc 码）由教师端/服务端下发，学生端**不本地生成**；学生侧原生 enc 只与 signId/uid/time/phoneId 有关（§1.3） |
| 行政打卡 enc 用社区盐 `P$M$rjqrtBq&#bM!`？ | 打卡 enc 实际用 `Ou3xsbXu8_yir2ekEP`（§2.2）；`P$M$...` 盐在 iOS **存在**（0x103ea8016）但位于**考试反作弊字符串簇**（`cheatOpen`/`faceMatchType`/`[%@][%@][%@]`/`%ld%02ld...` 时间戳格式相邻），归属考试签名而非打卡（§3.3） |
| 作业/考试原生接口？ | 原生只有计数/红点（selector 级证据）+ H5 URL 拼装模板；作答全在 H5（§3） |
| 考试反作弊 pos/rd/value/_edt 签名在 iOS 二进制？ | `pos=`/`rd=`/`_edt` 字面量**未发现**；但发现了**原生考试签名簇**：盐 `P$M$rjqrtBq&#bM!` + `cheatOpen`/`faceMatchType` + 12 位时间戳格式（§3.3） |

---

## 1. 课堂签到原生链路（任务 1）

### 1.1 原生提交接口：`+[CourseApi getStudentSignData:signTime:complete:]`

**证据**：伪代码 `/tmp/xxt/report/w6-sign/10105063c__CourseApi_getStudentSignData:signTime:complete:_.c`（函数 @ `0x10105063c`；调用链由 findsel 导出 `/tmp/xxt/report/w6-signcallers/`）。

```objc
phoneId = [[NSUserDefaults standardUserDefaults] objectForKey:@"codeSignPhoneID"];   // 键串 @0x103e99ae6
uid     = [FanyaUserConfigInfo getUserUID];
enc     = [[NSString stringWithFormat:@"%@%@%@%@%@%@%@",  // 7 段模板 "%@%@%@%@%@%@%@" @0x103e99af6
            signId, @"-", uid, @"-", time, @"-", phoneId] md5String];
url     = [[CourseApi getFanyaAppDomain] stringByAppendingFormat:
           @"/usersign/addsign?signId=%@&userId=%@&time=%@&phoneId=%@&enc=%@&ctype=stusign",
           signId, uid, time, phoneId, enc];                                          // 模板 @0x103e99b05
[self asyncGetWithAPIStr:url parameters:nil complete:block];
```

**参数表（iOS 原生签到第四代路径）**：

| 参数 | 来源 | 证据 |
|---|---|---|
| `signId` | 调用方传入（签到活动 id；扫码场景来自二维码内容解析，见 §1.3） | `CheckResultViewController codeSign:andSignTime:` @ `0x101479460` |
| `userId` | `FanyaUserConfigInfo getUserUID`（本地用户 id） | 同上伪代码 |
| `time` | 调用方传入的 `signTime`（发起签到时刻，服务端校验时效） | 同上 |
| `phoneId` | `NSUserDefaults @"codeSignPhoneID"`（持久化设备标识；**生成位置未定位**，写入方未在本次导出中找到） | 键串 3e99ae6 |
| `enc` | `MD5(signId + "-" + uid + "-" + time + "-" + phoneId)`，**明文短横线分隔、无盐** | 模板串 3e99af6 + md5String 调用 |
| `ctype` | 固定 `stusign` | URL 模板 3e99b05 |
| Host | `getFanyaAppDomain`（fanya 域，域名配置注入） | 伪代码 |

### 1.2 唯一原生调用者：`CheckResultViewController`

`-[CheckResultViewController codeSign:andSignTime:]`（@ `0x101479460`，全库仅此一个调用者）：转圈 → 调 `+[CourseApi getStudentSignData:...]` → 回调 `sub_101479554`。类名「CheckResult」表明它是**扫码/验证结果页**：`signId+signTime` 成对传入，来自上游扫码/活动数据。这条原生链路只覆盖「普通签到（ctype=stusign）」一种形态。

**四变体在 iOS 的承载方式**（证据全部为 strings 中的完整 H5 URL，即 WebView 打开、无原生参数构造代码）：

| 变体 | iOS 内 URL（偏移） | 形态 |
|---|---|---|
| 签到发起/详情页 | `https://mobilelearn.chaoxing.com/newsign/preSign?isTeacherViewOpen=1&activePrimaryId=%@&courseId=%@&classId=%@`（3ed3afb） | H5 |
| 学生扫码签到（rcode） | `https://mobilelearn.chaoxing.com/newsign/studentSign?rcode=%@&uid=%@`（3e6f04c） | H5，rcode 为二维码回传码 |
| PPT 任务签到 | `https://mobilelearn.chaoxing.com/pptSign/gotasksign?appType=15&courseId=%@&classId=%@&puid=%@&source=%@`（3e33785）及教学日历变体（3e34062） | H5 |
| 圈子签到 | `/newsign/gotasksign?circleId=%@&uid=%@&tid=%@&appType=17`（3e628d4） | H5 |

对照社区基线 A.5.3 的三代路径（`v2/apis/sign/signIn` H5 / `pptSign/stuSignajax` 原生 / `widget/sign/pcStuSignController` PC）：**iOS 7.0.1 原生代码中不存在 `stuSignajax` 字符串**（strings 全量 grep 仅命中上表 H5 URL），`pptSign/stuSignajax` 是 Android 原生与 H5 内 XHR 的路径；iOS 学生端原生提交走自有的 `/usersign/addsign`。拍照图片 objectId、位置 latitude/longitude/address 等变体参数在 iOS 属 H5 页内表单（页面 JS 构造），二进制无对应模板。

### 1.3 二维码签到「enc 十秒一变」的 iOS 侧事实

- 二维码的 **enc 是二维码内容的一部分**（教师大屏二维码），学生端要么扫它（`newsign/studentSign?rcode=` H5），要么由 H5 页轮询刷新二维码。**iOS 原生代码不生成、不解码该 enc**——addsign 的 enc 只依赖 signId/uid/time/phoneId（§1.1），与二维码 enc 无关。
- `taskactivelist` 轮询：字符串 `/ppt/activeAPI/taskactivelist`（3e99090，path-only，host 走域名配置）。对该字符串做 xref 导出（`/tmp/xxt/report/w6-tal/`）**callers=0**——引用经 cfstr 数据表间接挂载，本次未能归属到函数/类，**轮询间隔与调用类未定位**（诚实标注：需在 IDA 里对 cfstr 对象 `0x103e99090` 所在 `__cfstring` 表项再查一层 xref，本轮时间耗尽）。相邻字符串（3e98dfd–3e9903b 全是 `/ppt/taskAPI/*`、`/widget/teachingPlan/*` 活动库族）表明它属于活动库/教案模块的字符串簇。
- `Attend*` 类群（25 个）实测是**行政考勤统计**（`StatisticsAPI getAttendGroupsWithUserId:deptid:Finish:` @ `0x100d5ca44`、`getAttendWorkingHours...` @ `0x100d5cdd0`，见 `/tmp/xxt/report/w6-sign/`），不是课堂签到；课堂签到/活动数据另走 `/ppt/renwuAPI/getAttend`（3e67edf，H5 簇）。

### 1.4 签到参数表（四变体对照，iOS 证据 + 社区参数集）

| 变体 | 提交端点（社区口径） | iOS 原生构造？ | iOS 侧参数证据 |
|---|---|---|---|
| 普通 | `pptSign/stuSignajax?activeId&uid&fid&courseId&classId&objectId=aaa&appType=15&latitude=-1&longitude=-1`；**iOS 原生 = `/usersign/addsign`（§1.1 全参）** | 是（addsign） | `getStudentSignData:signTime:complete:` @0x10105063c |
| 拍照 | `stuSignajax?activeId&objectId=<图片objectId>`（图片先传 pan-yz） | 否（H5） | 无原生模板；objectId 仅出现在上传/预览 URL（`p.ananas.chaoxing.com/star3/...`） |
| 位置 | `stuSignajax?address&activeId&latitude&longitude&ifTiJiao=1` | 否（H5） | 定位采集原生（`ClockInApi triggerGetUserLocationWithInfor:`，见 §2.3）但提交在 H5 |
| 二维码 | `stuSignajax?activeId&enc=<二维码内容>` | 否（H5 `studentSign?rcode=`，3e6f04c） | rcode 模板；enc 由二维码下发 |

---

## 2. 行政打卡 ClockIn（任务 2）

类群：`ClockIn*`（33 类）+ `Attend*`（25 类，统计）。核心提交逻辑全在 `ClockInApi`（单例 `sharedClockInApi`），完整伪代码已在共享导出 `/tmp/xxt/report/ida-export/`（109 个方法）。

### 2.1 提交打卡：`-[ClockInApi clockInWithNewRecord:fid:ShangBanFlag:isAutoDaka:autInterface:bluetoothName:bluetoothMac:punchValidType:Success:]`

**证据**：`/tmp/xxt/report/ida-export/100172338_-_ClockInApi_clockInWithNewRecord:...Suc.c`（@ `0x100172338`；短签名版 @ `0x100173924` 是它的包装）。

- 端点：手动 `POST https://supportoffice.chaoxing.com/api/apps/punch/user/add`，自动 `.../auto/user/add`（分支由 `isAutoDaka` 决定；host 为硬编码字符串）。
- `msign` = `[NSString stringWithFormat:@"%lu", [GainUUID value].hash]`——设备 uuid 的 hash 十进制串。
- `device` = `[NSString stringWithFormat:@"%@(%@)", UIDevice.currentDevice.name, [self getDeviceName]]`（如 `iPhone(xxx)`）。
- `facePicture` = `UIImageJPEGRepresentation(record.faceimage, 0.8)` → base64（无照片则空串）。
- `datetime` = `[self handleTimeStamp]`（含服务器时间校时，`isLegalTimeDifferenceWithServerTime:` @ `0x100171344`）。

**POST 参数表**（`setNoNullObject:forKey:` 逐项写入，空值置空串）：

`deptId, uid, duty, address, automatic, lngLat, wifiName, wifiMac, datetime, seq, sign="officeApp", enc, device, msign, facePicture, bluetoothName, bluetoothMac, punchValidType, code, remark, objectId`

### 2.2 打卡 enc 公式（实测 iOS 版，修正社区口径）

```
数据串 = "[address=%@][automatic=%d]"                       // 前缀（duty 分支）
       + "[bluetoothMac=%@][bluetoothName=%@][code=%d][datetime=%@][deptId=%ld]"
       + "[device=%@][duty=%ld][facePicture=%@][lngLat=%@][msign=%@][objectId=%@]"
       + "[punchValidType=%ld][remark=%@][seq=%ld][sign=officeApp][uid=%ld][wifiMac=%@][wifiName=%@]"
       （"(null)" 全部替换为空串；键按字母序）
enc = MD5( 数据串 + "[Ou3xsbXu8_yir2ekEP]" )
```

证据：CFSTR 格式串两条（带 code/remark/objectId 与不带，对应补卡/普通两条路径）+ `stringWithFormat:@"%@[%@]", 数据串, @"Ou3xsbXu8_yir2ekEP"` + `md5String`（伪代码 0x100172338 中段）。盐串 `Ou3xsbXu8_yir2ekEP` @ `0x103e38f04`。

**与社区基线的修正（重要）**：05 报告 A.8.3 引 Android 反编译称「office 打卡 enc = `MD5([数据][盐 P$M$rjqrtBq&#bM!][yyyyMMddHHmmss])`」。实测 iOS 打卡路径用的是 `Ou3xsbXu8_yir2ekEP`（上式），时间在数据串**内部**（`[datetime=...]`）而非拼接尾缀。而 `P$M$rjqrtBq&#bM!` 在 iOS 也存在（0x103ea8016），但紧邻 `cheatOpen`/`faceMatchType`/`[%@][%@][%@]`/`%ld%02ld%02ld%02ld%02ld%02ld`——**归属考试（反作弊）签名簇，不是打卡盐**（§3.3）。PassChaoxing 把 `P$M$...` 同时标给 office 打卡与 submit_sign 的混同由此可辨。打卡 1 小时时效由服务端校验（社区实测），iOS 侧 `handleTimeStamp` 用服务器时间参与拼接以过时间窗。

### 2.3 三因子验证：`-[ClockInApi checkClockInValidateWithFid:bluetoothMacList:Mac:OrlngLat:autInterface:successBlock:]`

**证据**：`/tmp/xxt/report/ida-export/10017401c_-_ClockInApi_checkClockInValidateWithFid:bluetoothMacList:Mac:OrlngLat:autInterface:successBlock:.c`（@ `0x10017401c`）。

```
数据串 = "[bluetoothMacList=%@][datetime=%@][deptId=%ld][latLng=%@][sign=officeApp][uid=%@][wifiMac=%@]"
         （bluetoothMacList 为数组的 mj_JSONString；键字母序）
enc    = MD5(数据串 + "[Ou3xsbXu8_yir2ekEP]")
GET https://supportoffice.chaoxing.com/api/apps/punch/user/validate
    ?deptId=%ld&wifiMac=%@&latLng=%@&datetime=%@&sign=%@&enc=%@&bluetoothMacList=%@&uid=%@
    （自动打卡分支换 /api/apps/punch/auto/user/validate）
```

**三因子采集**（同文件已导出）：

| 因子 | 采集方法（vmaddr） |
|---|---|
| WiFi | `+[ClockInApi wifiSSID]` @ `0x100175244`、`+[ClockInApi wifiMAC]` @ `0x1001752b4`（当前 WiFi SSID/MAC → 记录的 `WiFiStr`/`MacStr` 字段） |
| 蓝牙 | 蓝牙设备列表经 `mj_JSONString` 序列化为 `bluetoothMacList`（周边考勤设备 MAC 数组，配对类 `ClockInBlueToothManageModel`；设备管理端点 `/api/figure/attend/bluetooth/list|add|delete` 3e3975c–3e3984d） |
| 定位 | `-[ClockInApi triggerGetUserLocationWithInfor:]` @ `0x100171920`、`trigglePositionService` @ `0x100171814`（后台定位服务，百度 SDK），结果 `lngLat` |

`punchValidType` 参数即服务端配置的「WiFi/蓝牙/定位任一/组合」校验模式位。

### 2.4 人脸打卡与人脸 match

- 采集：`faceimage`（record 属性）→ JPEG(0.8) → base64 → `facePicture` 字段随 `/api/apps/punch/user/add` 直接提交（**iOS 不在打卡前本地预校验人脸**，match 在服务端）。
- 端点族（strings，全带 `sign=officeApp&enc=%@`）：`user/face/match`、`user/face/verify`、`user/face/verify/match`（3e38fb4–3e39691 段，01 报告 §2.19）；人脸 id 由 `passport2-api /api/getUserFaceid`（3e9bc38）下发。
- 报表族 `/daily/*`、`/monthly/*` 同盐签名（例：`/daily/counts?date=%@&datetime=%@&deptId=%ld&groupId=%ld&uid=%ld&sign=officeApp&enc=%@`，数据串 `[date=%@][datetime=%@][deptId=%ld][groupId=%ld][sign=officeApp][uid=%ld]` @0x103e88418 与 0x103e88496 相邻成对）。

---

## 3. 作业 / 考试（任务 3）

### 3.1 原生接口表（红点/计数）

| selector / 端点 | 证据 | 说明 |
|---|---|---|
| `studentCourseGetUnFinsihWorkCountWithCourseID:ClassId:complete:` | selref @ `0x103b8ba6c`，msgSend 桩已导出（ida-export/1036a6480）；模型属性 `unFinishedWorkCount`（`V_unFinishedWorkCount` 3c16229）、`getUnfinishWorkCount` sel（3cddba0） | 课程卡未完成作业数（红点数字）。实现在 Course 系 Api 类，本轮未导出其 URL 模板（诚实标注：具体 path 未定位，候选为 workexam 族） |
| `/api/workexam/redpoint` | path-only 字符串 @ `0x103e990ae` | 作业+考试合并红点。xref 未归属到函数（同 taskactivelist 的 cfstr 间接引用问题） |
| `needRefreshWorkCount` | property 3c002c5 / 3d18a9b | 红点刷新标志位 |

### 3.2 H5 承载与 URL 拼装（域名注入 + 公共参数）

iOS 二进制内的作业/考试 URL 全是**域名注入模板**（`%@` = 运行时域名键取 host，01 报告 §1）：

| URL（偏移） | 用途 |
|---|---|
| `https://mooc1-api.chaoxing.com/work/task-list?courseId=%@&classId=%@&cpi=%@`（3e45e39；`&only=1` 变体 3e331a2） | 作业列表 H5 |
| `https://mooc1-api.chaoxing.com/work/stu-work?userId=%@&enc=%@`（3e33164） | 学生作答页（enc 为服务端下发的页面签名，非本地算） |
| `%@/mooc-ans/exam/phone/task-list?courseId=%@&classId=%@&cpi=%@`（3ec6425，`%@` 域名注入） | 考试任务列表 H5 |
| `/exam/phone/selftest-list?courseId=%@&classId=%@&cpi=%@`（3e8712f）/ `.../selftest-list?isMicroCourse=true`（3e5f3a0） | 自测列表 H5 |
| `mobilelearn.chaoxing.com/task/getStuWorkAndExamSkipUrl`（3e45de3）、`getTeaWorkAndExamSkipUrl`（3e5b4c8）、`/task/stuSubmit`（3ea918b） | 作业考试跳转/提交（活动域） |

公共参数：`courseId/classId(clazzId)/cpi/uid` 明文；`enc` 从课程中间页（stucoursemiddle 隐藏域 `workEnc/examEnc`，社区 A.3.1/A.6 实测）或 `setExamEnc:`（selref @ `0x103d7ae3f`，01 报告 §6 #18）注入 WebView。**iOS 原生不计算作业/考试页 enc**——列表/作答全部 WebView 承载。

### 3.3 考试反作弊签名（pos/rd/value/_edt 与原生签名簇）

- strings 全量检索 `_edt`、`&rd=`、`?rd=`、`pos=%@`：**零命中**（唯一近似命中 `%s,bgid=%@,bgpos=%@` @0x103f8e790 属背景图日志，无关）。xxtkitty 逆向的 pos/rd/value/_edt 参数名在 iOS 原生层不存在，位于考试 H5 页面 JS。
- **但发现原生考试签名簇**（strings 3ea7f76–3ea80b6 连续段，该段前部即 `Course time`/`Exam Arrangement`/`Assessment standard` 考试 UI 文案）：

  | 字符串（偏移） | 含义 |
  |---|---|
  | `[%@][%@][%@]`（3ea8009）、`[][%@][%@]`（3ea8027） | 三段方括号拼接格式（数据/盐/时间戳形态） |
  | `P$M$rjqrtBq&#bM!`（3ea8016） | 签名盐（与 Android 反编译同串） |
  | `%ld%02ld%02ld%02ld%02ld%02ld`（3ea8049） | **yyyyMMddHHmmss 12 位时间戳格式**（年 + 5 组两位） |
  | `paramJson`（3ea8066）、`cheatOpen`（3ea8070）、`hasGroup`（3ea807a） | 考试参数 JSON / **反作弊开关** / 群组标记 |
  | `faceMatchType`（3ea80b6） | **人脸校验模式**（对应 `/visit/phone/isOpenFace` 3e385d5、`/visit/course/startface` 3e55b6b） |

  与社区 A.8.3 公式 `MD5([数据][盐 P$M$...][yyyyMMddHHmmss])` 逐元素对上（三段方括号 + 盐 + 12 位时间戳格式串）。该盐的字符串 xref 经 cfstr 间接引用（`/tmp/xxt/report/w6-salt/` callers=0），**宿主函数未定位**，推断为考试 WebView 桥/原生考试模块的请求签名（`cheatOpen` 表明反作弊由该模块与 H5 协同）。后续取证方向：对 cfstr 表项 `0x103ea8016` 所在 `__cfstring` 再查一层 xref。

---

## 4. 集成建议（任务 4：「作业截止提醒 + 签到」最小序列）

前提：本 App（BugaoshanSwift）只做**提醒**，不做代签/代答。最小可行链（全部可用已验证端点，均静态取证）：

1. **会话**：fanyalogin（AES key/iv `u2oh6Vu^HWe4_AES`，社区三源）→ cookie `_uid/_d/vc3`，域级共享到 mooc1-api/mobilelearn。
2. **课程/班级枚举**：`GET mooc1-api/mycourse/backclazzdata?view=json&rss=1` → courseId/classId/cpi（社区 A.3.1 多源）。
3. **作业截止提醒**：
   - 首选 H5 直读：课程中间页 `visit/stucoursemiddle` 取隐藏域 `enc/workEnc` → `mooc2/work/list?...&openc=<openc>&enc=<workEnc>&t=<ms>&stuenc=<页面enc>`（xuexitong-cli 2026-09 实测口径）→ li 的 data 直链含截止时间；
   - 备选 App 口径：`mooc1-api/work/task-list?courseId&classId&cpi`（iOS 同款模板，3e45e39）；
   - 增量红点：`/api/workexam/redpoint`（iOS 在用）做「有新作业」触发，再拉列表取截止时刻。
4. **签到**：
   - 监听活动：`mobilelearn/ppt/activeAPI/taskactivelist`（轮询，iOS 在用；间隔未取证，建议 ≥60s 且错峰）或 `v2/apis/active/activePanel`；
   - 识别签到活动（activeType=2）后取详情 `v2/apis/active/getPPTActiveInfo?activeId=`（otherId 定类型：2 二维码/3 手势/4 位置/5 签到码）；
   - **提醒用户去 App 手签**：普通/拍照/位置/二维码四类 iOS 全部是 H5 页（§1.2 表），深链打开对应 URL 即可；
   - 不建议自动提交 `/usersign/addsign`：enc 无盐可伪造（§1.1），但 `phoneId` 需 `codeSignPhoneID` 生成逻辑（未取证）且自动签到违反本 App 定位；签到结果查询可用 `v2/apis/sign/getAttendInfo?activeId=`（status 0/1/5/9…，社区 A.5.2）。
5. **注意**：行政打卡（§2）是另一套独立子系统（supportoffice 盐族），与课堂签到互不相干，别混用 `Ou3xsbXu8_yir2ekEP` 去算课堂签到 enc。

---

## 5. 未完成 / 待验证清单

| # | 项 | 状态 |
|---|---|---|
| 1 | `/ppt/activeAPI/taskactivelist`、`/api/workexam/redpoint` 的引用函数（轮询类/间隔） | xref callers=0（cfstr 间接引用），需对 `__cfstring` 表项再查一层 |
| 2 | `codeSignPhoneID` 的生成/写入方 | 未定位（时间耗尽） |
| 3 | `studentCourseGetUnFinsihWorkCount...` 的 URL 模板与宿主类 | selector/属性已证，path 未导出 |
| 4 | office 打卡 iOS 公式（盐 `Ou3xsbXu8_yir2ekEP`、时间在数据串内）与 Android 文档公式（`P$M$...` + 尾缀时间戳）的差异 | iOS 内两盐并存且分属不同簇，服务端是否双轨兼容静态无法判定 |
| 5 | `P$M$...`/`cheatOpen`/`faceMatchType` 簇的宿主函数（考试签名调用点） | cfstr 间接引用 callers=0，需再查一层 xref |
| 6 | 考试 H5 JS 内 pos/rd/_edt 参数 | iOS 二进制无（§3.3），未取证 |
| 6 | `Attend*` 25 类中非统计类的细分（AttendFlexiblePuchModel 弹性打卡） | 仅确认统计族两个方法，余未展开 |
