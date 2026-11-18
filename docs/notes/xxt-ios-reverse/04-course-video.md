# 04 · 课程与视频学习链路（学习通 iOS 7.0.1 逆向）

- 样本：超星学习通 iOS 7.0.1（`com.ssreader.ChaoXingStudy`，arm64 砸壳）
- 本报告只做静态分析，未向 chaoxing 发任何请求。
- 证据标注约定：函数名 + 起始地址（vmaddr，文件偏移 + 0x100000000）；字符串给出 `__cstring` 地址。
- 交叉引用材料：`/tmp/xxt/report/ida-export/`（共享全量导出，CourseApi 18 方法在内）、本人专属 IDA 库 `/tmp/xxt/ida-w4/` 定向导出（`/tmp/xxt/report/w4-mm|w4-movie|w4-vps|w4-vpsinit|w4-cpvc|w4-vi|w4-vi2|w4-vl|w4-setatt|w4-mcc|w4-cpi|w4-gas|w4-blocks|w4-anajob|w4-tsp|w4-cp/`，各目录自带 index.md）。
- 「社区基线」= 另一 agent 产出的社区逆向结论（`05-community-baseline.md`），引用处注明。

---

## 1. 端点序列总览（文字版序列图）

```
[登录后]
 ① 课程列表
    -[CXLessonListManager asyGetAllLessonFromServerComplete:] @ 0x1017d177c
    GET {mooc}/mycourse/backclazzdata?view=json&rss=1
    （mooc 域 = [CourseApi getMoocDomain]，默认 mooc1-api.chaoxing.com 一族）
    → 返回「我学的课/我教的课」clazz 列表：courseId、clazzId、personId(cpi) 等来源

 ② 章节目录（knowledge 树 + 任务点附件）
    +[CourseApi clazzProfileWithClazzID:personId:] @ 0x10104c268   （同步 httpGetWithUrl:）
    GET {mooc}/gas/clazz?id={clazzId}&personid={cpi}&fields=id,bbsid,hideclazz,classscore,
        isstart,forbidintoclazz,allowdownload,chatid,name,state,isfiled,information,
        visiblescore,begindate,coursesetting.fields(...),
        course.fields(id,belongschoolid,appinfo,name,infocontent,objectid,app,
        bulletformat,mappingcourseid,imageurl,
        knowledge.fields(id,newchapterrule,name,indexOrder,parentnodeid,status,layer,
        label,jobcount,isReview,begintime,endtime,
        attachment.fields(id,type,objectid,extension).type(video)))&view=json
        （字符串 0x103e99278；同族变体 0x103e994ec 带 jobfinishcount/status，
         由 +[CourseApi chapterStatusProfileWithClazzID:personId:complete:] @ 0x10104ce94 使用）
    → knowledge 树（parentnodeid/layer 构树）+ 每章 attachment（type=video 任务点）

 ③ 进入章节 → 章节卡片
    -[MyClassChapterContentViewController loadData] @ 0x10101765c
    +[CourseApi chapterProfileWithID:course:complete:] @ 0x10104def4
    GET {mooc}/gas/card?id={cardId}&courseid={courseId}&fields=id,title,description,usetp&view=json
    → -[MyClassChapterContentViewController loadDataOK:urlStr:] @ 0x101017ef8
       desc（HTML）loadHTMLString + urlStr 用 CustomWkWebView loadRequest:（混合渲染）

 ④ H5 章节页（WebView）拿到任务点数据后回调原生
    -[MyClassChapterContentViewController jsBridge:didReceivedNotificationName:userInfo:fromWebView:]
      @ 0x101019c68：通知名（lowercaseString 后）=="video" →
      -[CoursePlayInfo initWithUserInfo:] @ 0x100765054 解析播放信息 →
    -[MyClassChapterContentViewController playWithInfo:] @ 0x101018c1c
      构造 CoursePlayerViewController 全屏 present（UINavigationViewController 包一层、隐藏导航栏）
    → 原生播放器接管（见 §4）

 ⑤ 播放期间进度上报（原生直发，不经 H5）
    -[VideoProgressService …] @ 0x1018792c8… →
    +[CourseApi commitVideoProgress…] @ 0x10104ef88 →
    GET {reportUrl}?clazzId=…&view=json（reportUrl 由 ④ 的 userInfo 整串下发，
    即社区基线的 /multimedia/log/a/{cpi}/{dtoken} 形态；二进制内无 "multimedia/log" 字符串佐证）

 ⑥ 下一任务点
    +[CourseApi getNextAttVideoInfoWithCurPlayInfo:finished:] @ 0x101059754
    GET {mooc}/knowledge/getnextknowledgevideo?courseId={}&clazzId={}&knowledgeId={}&cardId={}&attachmentId={}&cpi={}&isPhone=1
    （自动连播路径；-[CoursePlayerViewController prepareEventToBeforeNextPlay] @ 0x1013373b0 侧触发）
```

相关但未完全展开的同族端点（字符串证据）：`/job/myjobsnodesmap`(0x103e9981b，任务点节点图)、`/gas/knowledge?fields=name,id,optype,card.fields(...)`(0x103e9a5e8)、`/knowledge/marg?clazzid=&courseid=&knowledgeid=&cardid=&userid=&control=&view=json`(0x103e99a4b)、`/log/setlog?uid=&courseId=&classId=&chapterId=&encode=&personid=`(0x103e99972，旧版日志)。

## 2. /ananas/job 与 multimedia/log 的关系（核心问题）

**结论：iOS 7.0.1 里 `/ananas/job` 是死代码，与现行视频进度上报无调用关系。**

- `+[CourseApi getReaderTaskInfo:withknowledgeid:withcourseid:withclasszzid:withjtoken:]` @ 0x10105da44 构造 `{mooc}/ananas/job?jobid=%@&knowledgeid=%@&courseid=%@&clazzid=%@&jtoken=%@`（字符串 0x103e9ad3b），同步 `httpGetWithUrl:`，取回包 `dataJson` 字典。
- 但全二进制**没有任何调用者**：`__objc_selrefs:selRef_getReaderTaskInfo_…`（asm 23849205 行处定义）除类方法表登记外无代码引用；IDA 侧 `findsel getReaderTaskInfo` 结果 callers=0（`/tmp/xxt/report/w4-reader/index.md`）。
- 语义推断（据方法名 Reader「阅读」+ jtoken）：**文档/图书类任务点（阅读任务）的 job 信息接口**，属旧「阅读器」链路；视频链路在现版本不走它。
- 现行视频任务点的 jobid 由 §1 ④ 的 H5 userInfo（`jobid` 键）直接带出，不需要 App 端再查 `/ananas/job`。
- 另一同族 `+[CourseApi getTeacherStaticsProcessJobInfo:courseID:clazzID:knowledgeID:jobID:page:pageSize:]` @ 0x101050e34 → `{mooc}/api/phone/{module}?courseid=…&jobid=…`（字符串 0x103e99bd7），唯一调用点 sub_101261160（w4-tsp）传 module="jobfinishedList"/"jobunfinishedList"——**教师端**查看某任务点完成/未完成学生列表，与学生学习链无关。
- 章节整体进度另有独立端点：
  - `+[CourseApi commitClassProgressWithUserId:andClazzId:andCourseId:andNodes:complete:]` @ 0x10104ec58 → `{mooc}/job/submitstudy?node=%@&userid=%@&clazzid=%@&courseid=%@&personid=%@&view=json`（字符串 0x103e99857；personid 取 `[CourseApi getPersonIdWithClazzIDStr:]`）
  - `+[CourseApi myClassProgressWithUserId:…personId:complete:]` @ 0x10104e334 → 经 `GetCourseCookieInfoComplete:` 分支（块体未展开，待深挖）。

## 3. 播放地址获取公式

**原生端不自己解析 dtoken / 不拼 ananas s1/s2 域名；播放地址整串由 H5 章节页下发。**

`-[CoursePlayInfo initWithUserInfo:]` @ 0x100765054（由 jsBridge "video" 的 userInfo 初始化）关键字段：

| userInfo 键 | CoursePlayInfo 属性 | 说明 |
|---|---|---|
| `cdn` | playCdnArray/lineArray/pxArray（CdnInfo{name,networkType,resolution,px,line,url}） | 多线路多清晰度；每条 `url` 追加 `?_rd={unix_ts}`（或 `&_rd=`）防缓存；**第一条 cdn url 作为默认 playUrl** |
| `http` | playUrl 兜底 | 无 cdn 数组时直接用该键 |
| `objectId` | objectID | 视频对象 id（进度上报用） |
| `duration` / `vbegin` / `vend` | duration | vbegin、vend 都有 → duration = vend−vbegin（剪辑片段） |
| `playTime` | playTime | 断点续播位置（≥duration 则取 0） |
| `headOffset` / `headOffsetVersion` | dragTime / offsetVer | 片头偏移（跳片头） |
| `fastforward` | fastforward | 是否允许拖动 |
| `doublespeed` | speedDisable（=="0" 时禁用倍速） | |
| `reportUrl` | reportUrl | **进度上报 base URL（multimedia/log 全路径，含 cpi/dtoken）** |
| `reportTimeInterval` | reportTimeInterval | 定时上报间隔（秒，int） |
| `jobid` / `rt` / `type` / `otherInfo` | jobId 等 | 上报参数原样透传（type→dtype=Video|Audio） |
| `courseid`/`clazzId`/`knowledgeid`/`cardid`/`aid`/`cpi`/`mid`/`videoSize`/`belongschoolid` | 各 id | |
| `initDataUrl` | testPageurl | 弹题页 |
| `captureConfig` / `faceRecConfig` / `showVideoWaterMark`+`markData` / `danmu` / `videoAutoPlay` / `videoNoteAttachment` 等 | | 拍照监考/人脸识别/水印/弹幕等开关（faceRecConfig.enable==1 时 captureConfig 置 nil） |

实际取 URL：`-[CoursePlayerViewController getPlayURL:]` @ 0x101335f40：

```
1) 已下载：{DownloadManager.destinationPath}/{seriesid}-{videoid}.mp4 存在 → file:// 本地播放
2) m_m3u8_url 以 "/" 开头 → file:// 路径
3) 否则 → makeUTF8EncodingUrl: 后的网络 URL（m3u8/mp4 直链，来自 cdn[].url / http 键）
```

- 二进制中的 `s1.ananas.chaoxing.com`/`s2.ananas.chaoxing.com`（0x103e47cce/e5）只出现在 `PingViewController`（网络诊断 ping 工具，asm 1101169 行 ADRL 处），**不是**播放 URL 拼装点。
- 域名直拼旁证：`http://p.ananas.chaoxing.com/star3/%s_%sf/%s.jpg`（0x103faddfe，缩略图）；音频状态端点 `https://mooc1-api.chaoxing.com/ananas/audiostatus/`（0x103e924ca）。
- 本地断点：`-[CoursePlayerViewController saveRecentPlayInfor]` @ 0x101336694 → `CourseVideoDB upsertVideo:`（SQLite `play_list` 表，含 `video_id,current_play_time,m3u8_url,…`，建表语句 0x103e5a27d 一带）。
- `decryptUrlIfNeeded:` / `encryptUrlIfNeeded:`（0x101335c48 / 0x101335d34）存在私有视频 URL 加解密路径（`encrypted`/`decPath` 属性）——**待深挖**（何种来源的 URL 需解密）。
- 普通资源视频（非章节任务点）走 `+[videoInfo videoList:info:]` @ 0x100415f10：数组项键 `title/videoid/videopathm3u8/videopathmp4/clarityList(ClarityItem)/subtitleUrl`，外层 `title/seriesid`；入口 `-[CXWebProtocolUtils openVideoOnlineWithUserInfor:]` @ 0x10067652c（videoItemUrl 兜底、candownload 开关）。学习通「章节任务点视频」不.Parse 这套键——是 cdn 数组那套。

## 4. 进度上报完整协议

### 4.1 enc 构造表（+ 完成判定输入）

`+[CourseApi commitVideoProgressWithClazzID:andPlayingTime:andDuration:andOriginalDuration:andClipTime:andObjectID:andOtherInfo:andJobID:andUserID:andIsDrag:andType:andRt:andBaseUrl:complete:]` @ 0x10104ef88：

```
enc = MD5(  "[clazzId][userid][jobid][objectId][playingTime_ms][d_yHJ!$pdA~5][duration_ms][clipTime]"  )
格式串 "[%@][%@][%@][%@][%ld][%@][%d][%@]" @ 0x103e998a7；盐 "d_yHJ!$pdA~5" @ 0x103e998c9
```

| enc 段 | 来源 | 备注 |
|---|---|---|
| clazzId | self->_clazzID（VC 的 clazzId） | |
| userid | `[FanyaUserConfigInfo getUserUID]` | 与登录 uid 同源 |
| jobid | videoSubmitInfo["jobid"]（nil→""） | H5 下发 |
| objectId | videoSubmitInfo["objectid"] | |
| playingTime_ms | **isdrag==1 时取 playingTime "A-B" 中 '-' 之后 B 段**（`rangeOfString:"-"` → `substringFromIndex:(location+1)` → `integerValue`）；否则 playingTime 整数。×1000（asm `MUL X22,X0,#0x3E8` 正号，0x10104F0xx 一带逐条核过） | 社区基线的 ×1000 结论在 iOS 侧为**正** 1000 |
| 盐 | d_yHJ!$pdA~5 | |
| duration_ms | **originalDuration**.intValue × 1000（注意：URL 的 duration 参数用 duration，enc 里用 originalDuration；当前调用链两者同值——见 4.3） | |
| clipTime | 见 4.3 | |

URL（base = reportUrl，模板 0x103e998d6）：

```
{reportUrl}?clazzId={clazzId}&playingTime={playingTime原样(isdrag=1时为"A-B")}
 &duration={duration}&clipTime={clipTime}&objectId={objectid}&otherInfo={otherInfo}
 &jobid={jobid}&userid={uid}&isdrag={0|1|2|4}&enc={enc}&dtype={type(Video|Audio)}
 &rt={rt}&view=json
```

经 `asyncSecurityGetWithAPIStr:parameters:complete:` @ 0x101042d70 发送：URL query 解析入参字典 → 追加 `cxcid`（BaseUserConfigInfo.getSecurityCidStr）与 `cxtime`（时间戳）→ `cxsignWithGetFormInfo:postFormInfo:` @ 0x101042a8c 计算签名放 **header** `cxsign` → CXHttpRequest `asyncGetWithURLString:…timeoutInterval:10.0`。（cxsign 算法属另一 agent 的 02-security 报告范围）

### 4.2 clipTime 四象限（-[VideoProgressService submitFinalVideoProgressWithInfo:] @ 0x101879838）

| vbegin | vend | clipTime |
|---|---|---|
| 有 | 有 | `vbegin_vend` |
| 无 | 无 | `0_{duration}`（常态） |
| 无 | 有 | `0_{vend}` |
| 有 | 无 | `vbegin_{duration}` |

同函数前置条件：`videoSubmitInfo["reportUrl"].length >= 6`，否则整个上报跳过；`inBrowseMode`（浏览模式，如预览/教师角色某些场景）直接不建 submitService（`-[CoursePlayerViewController addProgressServiceWithAttInfo:]` @ 0x101337d5c）。

### 4.3 参数装配链（duration == originalDuration 的原因）

`submitFinalVideoProgressWithInfo:` 从 `videoSubmitInfo`（= CoursePlayInfo.userInfo，H5 原始 dict）取 `duration/vbegin/vend/reportUrl/objectid/jobid/rt/otherInfo/type`，其中 duration 与 originalDuration 两个实参传的是**同一个** `stringWithFormat:@"%ld", [duration integerValue]` 结果（v40==v41，0x101879838 内逐行可见）。playingTime 取外层 info["currentTime"]，isDrag 取 info["isDrag"]。

### 4.4 上报时机与 isdrag 值域（iOS 原生侧实证）

上报全部经 `-[VideoProgressService …]`（类全量在 /tmp/xxt/report/w4-vps/）：

| 时机 | 触发 | isdrag | playingTime | 证据 |
|---|---|---|---|---|
| 定时 | NSTimer（interval = reportTimeInterval 秒，NSRunLoopCommonModes；`timerWithTimeInterval:target:selector:userInfo:repeats:`，userInfo 即 videoSubmitInfo）→ `calculateVideoProgressWithTimer:` @ 0x101879658 | 0 | 当前播放秒（`getCurrentPlaybackTime` block 回调 VC 的 currentPlaybackTime） | isDrag=常量 @0（NSConstantIntegerNumber off_10440E748，值 0） |
| 拖动(seek) | `handlePlayerSeekingFrom:to:` @ 0x10133554c → `postNotificationWithDragType:`(1) @ 0x10133599c → NSNotification `"submitFanyaVideoProgress"`（object=player）→ `toSubmitVideoProgress:` @ 0x101879778 主线程转 `submitFinal…` | 1 | **"A-B"**（startChangeProgressValue-endChangeProgressValue）；与 lastSubmitInfo 去重后只发一次 | |
| 播放自然结束 | `handlePlayerDidToEnd` @ 0x1013358c0 连发 `postNotificationWithDragType:`(2) 与 (4) | **2、4**（两条连报） | 均为普通秒数（非 1 分支走 `"%zd"` currentPlaybackTime） | 社区基线的 "4=?" 在 iOS 侧 = 结束确认报 |
| 暂停/恢复 | `pauseTimer`/`resumeTimer` @ 0x101879574/0x1018795e0（setFireDate distantFuture/now+interval），不补报 | — | — | |
| 退出播放器 | `worksToDoBeforeGoback` @ 0x101333214：存本地断点（m_current_playtime=currentRoundTime、dragTime=havePlayTime、后台线程 `saveRecentPlayInfor`）→ `submitService stop`（停表，无额外补报） | — | — | |

**防作弊语义（iOS 侧已知部分）：**
- 前向拖动越过已观看时长**不上报**：`postNotificationWithDragType:` 中 `if (endChangeProgressValue > havePlayTime) goto skip`（0x10133599c）——快进到未看点时本地直接丢弃该报文。
- 回包 `result==2` → 通知 `"VideoProgressSubmitIllegalOperateNotification"` → `-[CoursePlayerViewController submitIllegalOperate:]` @ 0x101332800：`rollbackStatus==1` 时 seek 回 `rollbackPoint` 并 toast「拖动提示」（Localization key `key Course Video Drag Tips`），否则展示 `errorMsg`。
- 回包 `result==0`（失败）→ 以 submitAgain=true 重试，计数器（ivc+28）≥3 次后 `stop` 并通知 `"VideoProgressSubmitTerminationNotification"`；`"VideoProgressSubmitFailed"`、`"VideoProgressSubmitAgainResult"`(成功 bool) 同族。
- 回包带 `infoModel`（VerificationModel）→ `"VideoProgressSubmitNeedVerify"` → 验证码挑战（`showVerifyCodeWithMode:completion:` @ 0x101332a18）。
- **完成判定**：成功 = `result==1`（完成块 sub_101879C70；`isPassed` 是社区基线对回包字段的描述，iOS 代码读的是 `result`，两者关系待与真实回包比对——待深挖）。播放器侧另有「100%」 UI 推断（进度条），未见本地 100% 硬校验。
- `havePlayTime` 累计、`currentRoundTime`、`fastforward`(禁拖) 的完整状态机在 `handlePlayerPlayStateChanged:` @ 0x1013355ac / `currentPlaybackTime` @ 0x101332168——**待深挖**（被超时打断，未逐行展开）。

## 5. CoursePlayerViewController 结构（已确证部分）

- 播放内核：**ZFPlayer**（`ZFPlayerController` + `ZFPlayerMediaPlayback`，开源库）；`CXAVPlayerManager`（0x100dac0xx 一带，AVFoundation 封装：prepareToPlay/reloadPlayer/rate/assetURL/`setDefaultRequestHeaders` 等）是其 AVPlayer 适配层。全屏 present（`UINavigationController` + 隐藏导航栏，modal 全屏）。
- 生命周期 `viewDidLoad` @ 0x101336710：UtilPlayerManager 独占检查 → CXMediaService startWithActiver:inScene: → addObservers → `submitService start`（计时器上 runloop）→ seekingInitTime = currVideoInfo.m_current_playtime → createPlayer/layout → markInfo 有值时叠 `UtilWatermakView` 水印。
- 数据源：`attVideoInfo`(CoursePlayInfo) + `videoListData`([videoInfo]) + `currVideoInfo`；`setVideoes:` 过滤后存。
- 弹幕 `handleBarrage` @ 0x101338c2c、字幕 `loadSubTitlesData`/`loadSrtUrl:`（`/mooc-ans/richvideo/allsubtitle` 0x103e99aaa）、知识点时间轴 `loadVideoknowledgeInfo` @ 0x10133a248 → `getMovieknowledgeInfo`（`/richvideo/get-video-points`，参数 {courseid,clazzid,aid,mid,cpi,ut: t|s}）、弹题 testPage（initDataUrl）、投屏（CXScreenCastManager/CXWebSocketPlayerManager）、监考（CXVideoMonitorManager 窗口监控 + faceRec 人脸 Web）。
- 邻接类：`CXCoursePlayerViewController`（0x10102xxxx 一带，带 funWebView/editor 的复合壳，仅 `att_course_video` subjectType==54「笔记视频」时走 `getVideoInfoWithCourseVideoAtt`）；`CXMoviePlayerViewController`（0x100f0xxxx，通用媒体播放壳，120 方法全量在 w4-movie/）——**章节任务点视频的真正学习播放器是 `CoursePlayerViewController`（无 CX 前缀）**。

## 6. 直播（zhibo）区分（简述）

直播是独立子系统：`CXLiveManger`（quitCXLiveComponent）、`https://zhibo.chaoxing.com/%@`(0x103e6c7b6)、`live.chaoxing.com/zhibo/noteLive|liveReview`、`zhibo.chaoxing.com/apis/live/{createLive,watch/end,put/watchMoment,saveOrUpdateKnowledgeLiveJobStudent…}`(0x103ea24d4–0x103ea276c)。录播课视频（本报告对象）不经这些端点；进入视频页前 `openVideoOnlineWithUserInfor` 会先 `quitCXLiveComponent`。直播链路细节范围外。

## 7. 集成最小序列（复刻「视频学习」）

前置：登录 Cookie（passport2 域 uid），`FanyaUserConfigInfo getUserUID`。

```
1. GET {mooc}/mycourse/backclazzdata?view=json&rss=1
   → 取 courseId、clazzId、personId(cpi)、课程名。（教师课另走 /mycourse/getmymanageclazzdata）
2. GET {mooc}/gas/clazz?id={clazzId}&personid={cpi}&fields=…knowledge.fields(…attachment.fields(id,type,objectid,extension).type(video))…&view=json
   → 章节树（parentnodeid/layer）、任务点 jobcount、video 附件 objectid。
   （这一步给的是目录与「有没有任务点」；jobid/dtoken 还不在此）
3. GET {mooc}/gas/card?id={cardId}&courseid={courseId}&fields=id,title,description,usetp&view=json
   → 章节卡片内容（HTML/WebView 载体）。
4.【关键】章节内容 H5 页内部请求拿到任务点播放数据（含 cdn 线路、jobid、reportUrl=multimedia/log 全路径含 dtoken、duration、objectId、rt、otherInfo、reportTimeInterval…），以 jsBridge("video", userInfo) 形态交付——
   App 端复刻时等价于：自己调 H5 所用的任务点接口（mooc1-ans 域 knowledge/card 数据，本报告未抓 H5 内部请求，见「待深挖」），或让 WebView 加载同页并拦截 bridge。
   校验项：reportUrl 非空（≥6 字符）、fastforward/doublespeed/headOffset/playTime 等开关。
5. 播放：cdn[0].url + "?_rd={ts}"（或 http 键）作为初始 URL；切线=按 cdn[].line/px；m3u8/mp4 直链直接 AVPlayer。
6. 上报循环（VC 侧状态机）：
   a. 每 reportTimeInterval 秒：isdrag=0、playingTime=当前秒；
   b. 用户 seek：isdrag=1、playingTime="from-to"；B>havePlayTime（前向越点）丢弃；
   c. 播完：连发 isdrag=2、isdrag=4 两条（普通秒数）；
   enc=MD5 八段拼接（§4.1，playingTime_ms 用 B 段×1000）；
   GET {reportUrl}?clazzId=…&playingTime=…&duration=…&clipTime=0_{duration}&objectId=…&otherInfo=…&jobid=…&userid=…&isdrag=…&enc=…&dtype=Video&rt=…&view=json
   header 带 cxsign（02-security 报告的签名算法），query 会被补 cxcid/cxtime。
   回包 result==1 成功；0 重试≤3；2 非法（按 rollbackPoint 回跳）；infoModel → 验证码。
7. 连播：GET {mooc}/knowledge/getnextknowledgevideo?courseId=&clazzId=&knowledgeId=&cardId=&attachmentId=&cpi=&isPhone=1。
```

必须先取的字段链：courseId/clazzId ← ①；cpi(personId) ← ①；knowledgeId/cardId ← ②；objectid ← ②③；**dtoken 与 jobid、rt、otherInfo、reportTimeInterval ← ④（H5 下发的 userInfo 整包）**；enc ← 运行时算。

## 8. 待深挖（本报告未完成项）

1. `havePlayTime`/`currentRoundTime`/`headOffset` 的完整累计与拖动状态机（`handlePlayerPlayStateChanged:`、`currentPlaybackTime`、`playWithInitialTime:`）——被超时打断。
2. H5 章节页（WebView）内部到底调哪些 mooc1-ans 接口产出 userInfo（dtoken/jobid/otherInfo 的服务端源头）；`otherInfo` 字符串内部结构（社区基线称含 job 上下文，未在二进制内证实）。
3. 回包 `isPassed` 与 iOS 读取的 `result` 字段关系；`rt` 参数取值域。
4. `myClassProgressWithUserId:`（章节整体进度拉取，GetCourseCookieInfoComplete 分支块体）与 `/job/myjobsnodesmap`。
5. 音频（dtype=Audio）链路：`CXAudioNewPlayerManager`/`CXAudioStreamManager` 与 `/ananas/audiostatus/`（同 commitVideoProgress 通道，type=Audio）。
6. `decryptUrlIfNeeded:/encryptUrlIfNeeded:`（私有视频 URL 加密）的算法与适用对象。
7. `/knowledge/marg`（control 参数）、`/log/setlog` 的调用方与语义。
8. `CXCoursePlayerViewController`（笔记视频壳）与 `CXMoviePlayerViewController`（通用媒体壳）的下载/倍速/清晰度细节（方法清单已导出在 w4-movie/、w4-cpvc/ 未逐条读）。

---
*导出目录索引：w4-mm=LessonList、w4-movie=CXMoviePlayerViewController(120)、w4-cpvc=CoursePlayerViewController(353)+CXCoursePlayerViewController、w4-vps=VideoProgressService(14)、w4-vpsinit/w4-cvp=调用点、w4-blocks=上报完成块、w4-cpi=CoursePlayInfo、w4-mcc/w4-setatt=章节内容页与 attVideoInfo 注入点、w4-vi2=videoList 解析、w4-gas=/gas/clazz 引用、w4-anajob=/ananas/job 引用、w4-reader=getReaderTaskInfo 调用者(空)、w4-tsp=teacherStatics 调用点。*
