# 学习通 iOS 7.0.1 静态分析报告（七）：WKWebView JS 桥 / Cookie 同步 / H5 资源资产

> 对象：`/tmp/xxt/Payload/ChaoXingStudy.app/`（主二进制 ChaoXingStudy，arm64，79.9 MB；__TEXT 0x100000000–0x1041a8000，chained-fixup）
> 方法：仅静态分析（strings / otool -oV 导出 / 定点 otool -tV 反汇编），未做任何网络请求，未修改仓库其他文件。主库 IDA 反汇编产物（/tmp/xxt/ida/）本轮未使用。
> 证据格式：`str:偏移` = xxt-strings.txt 的 hex 偏移（vmaddr = 0x100000000+偏移）；`dump:行号` = objc-dump.txt 行号；`0x…` = 主二进制 vmaddr。cfstring/selref 均经自写解码脚本按 chained-fixup 掩码（低 36 位）逐一还原，非 otool 注释。

## 概览：六套并存的桥

学习通没有用 WebViewJavascriptBridge 之类的现成库（strings 无 registerHandler/WVJB，全文检索仅命中无关代码）。原生↔H5 共有六套并行机制：

| # | 桥 | 通道 | 宿主类（dump 实测持有 `V_jsBridge` 属性者） |
|---|---|---|---|
| 1 | **CustomWkJSBridge** | `jsbridge://` iframe 伪 scheme，经 WKNavigationDelegate 拦截 | TopicWKWebViewCell、CXWebProtocolUtils、HomePageSearchViewController、MyRichTextEditor、MyHomepageViewController、MyClassChapterContentViewController、RecWebCompatView、CXBrowserViewController、OnlineLessonAISummaryView（dump:370798/395260/520281/566732/674245/1029529/1225556/1234433） |
| 2 | **MoocWkJSBridge** | `nativeapi://` 伪 scheme + 读书跳转 | MyClassChapterContentViewController、CXCoursePlayerViewController、CoursePlayerViewController（dump:981670/985112/1173773） |
| 3 | **XueBanJSBridge**（学伴） | 同 CustomWkJSBridge 的 jsbridge:// 协议（方法表逐一同名） | XueBanOptionWeb、XueBanWebBrowser（dump:1689327/1719351） |
| 4 | **MQPWKJSBridge** | WKScriptMessageHandler（支付宝 mPaaS 自带，非学习通自研） | MQPWebVC（dump:2191104） |
| 5 | **NBSJSBridgeModule**（听云 APM） | `window.webkit.messageHandlers.nbsJsBridge` 等 5 个 handler | str:342735/342738/342743/342744 |
| 6 | **散装 WKScriptMessageHandler**（按页面注册） | `getLessonData`、`commonMessage`、`commonRequest`、`log` 及 richEditor 的 40+ 编辑器事件 handler | CurriculumHomePageController（str:3e80185）、笔记编辑器（str:3e89e13/3e89e21） |

Android 端同名对象是 `androidjsbridge`（JS 侧 `window.androidjsbridge.postNotification(name, JSON.stringify(userInfo))`，见 CXJSBridge.js 与 crawl.js 的平台分支），iOS 与 Android 走同一套通知名（`CLIENT_*`）。

---

## 1. CustomWkJSBridge：jsbridge:// 协议完整还原（定点反汇编）

### 1.1 类结构（dump:77904 附近，方法名经 selref 还原）

类 `CustomWkJSBridge`（NSObject，conforms WKNavigationDelegate），23 个方法：

```
init                                    0x10014b834
dealloc                                 0x10014b898
notificationQueueForWebView:            0x10014b8e4
postNotificationName:userInfo:toWebView: 0x10014b9c8   // 原生→JS 回推
triggerJSEvent:userInfo:toWebView:       0x10014bb8c
dispatchNotification:fromWebView:        0x10014bcd0   // 核心：scheme 消息分发
webView:decidePolicyForNavigationAction:decisionHandler: 0x10014c1f0  // jsbridge:// 拦截
webView:decidePolicyForNavigationResponse:…             0x10014c3a4
（其余 WKNavigationDelegate 方法 0x10014c5b4–0x10014cce0）
needLocalCheckForURL:                    0x10014cd90
```
ivar：`_infoList`(NSMutableDictionary)、`_delegate`、`_allowLoadUrls`(NSArray)。

### 1.2 JS 端（CXJSBridge.bundle/CXJSBridge.js，随包明文，2012 年版权注释）

- `jsBridge.postNotification(name, userInfo)`：把 `{name, userInfo}` 存入 `notificationDict[++id]`，再创建隐藏 iframe `src='jsbridge://PostNotificationWithId-' + id`（DOMContentLoaded 时还会先发一次 `jsbridge://NotificationReady`）。
- `jsBridge.bind(name, cb)` / `trigger(name, userInfo)`：接收原生回调。
- `popNotificationObject(id)`：返回并删除缓存的通知 JSON（iOS 原生会回调它取参数）。
- 首包自带 jquery-1.7.2.min.js。

### 1.3 原生侧拦截与分发（反汇编证据）

`webView:decidePolicyForNavigationAction:decisionHandler:` @ **0x10014c1f0**：
1. `[[navigationAction request] URL].scheme.lowercaseString isEqualToString:@"jsbridge"`（cfstring "jsbridge" @ 0x1042d4d60，stub 解出 scheme/lowercaseString/isEqualToString: 调用 0x103615d20/0x1035cd340/0x1035b7820）；
2. 命中则取 `[URL host]`（stub 0x1035a40c0）调 `[self dispatchNotification:host fromWebView:webView]`（stub 0x10356b760），随后 `decisionHandler(0)` 取消导航；
3. 未命中则转发给 `delegate` 的同名方法（respondsToSelector 探测 @ 0x10014c314），默认 `decisionHandler(1)` 放行。

`dispatchNotification:fromWebView:` @ **0x10014bcd0**：
- name == `NotificationReady` → `evaluateJavaScript("jsBridge.setDevice('ios')")`（cfstring 0x1042d4ce0）；
- name hasPrefix `PostNotificationWithId`（0x1042d4d00）→ 截掉前缀取 id（substringFromIndex，stub 0x1036a8180；分隔符 "-" cfstring 0x1042cd040）→ `evaluateJavaScript([NSString stringWithFormat:@"jsBridge.popNotificationObject(%@)", id])`（0x1042d4d20，stub 0x103574f40=evaluateJavaScript:completionHandler:）；
- **取参回调** @ 0x10014bfe8（evaluateJavaScript 的 completion block）：对返回值 `mj_JSONObject`（stub 0x1035d48c0）后取 `name`（NSStringValueForKey:，cfstring 0x1042c4180）与 `userInfo`（0x1042d4c40），再调 **`[delegate jsBridge:didReceivedNotificationName:userInfo:fromWebView:]`**（selref 0x10478ae80，stub 0x1035c1ce0）——这就是宿主页面处理 `CLIENT_*` 的入口；
- 其他 name → `NSLog("TGJSBridge: WARNING: Received unknown TGJSBridge command %@://%@")`（cfstring 0x1042d4d40）。⚠️ 学习通仍保留内部代号 **TGJSBridge**（天工桥？）。

原生→JS：`postNotificationName:userInfo:toWebView:` @ 0x10014b9c8 把通知存 `infoList` 后走同一条 `jsBridge.trigger('%@',%@)` / `jsBridge.trigger('%@')`（cfstring 0x1042d4c60/0x1042d4c80）执行链（另一 block @ 0x10014be78 遍历 `notificationQueueForWebView:` 逐条触发）。

### 1.4 CustomWkJSBridgeDelegate 协议（dump:370617 起，selref 还原）

除 WKNavigationDelegate/WKUIDelegate 全套外，业务方法（宿主 VC 实现它们即获得对应能力）：

| 协议方法（selref） | 作用 |
|---|---|
| `jsBridge:didReceivedNotificationName:userInfo:fromWebView:` (0x10478ae80) | 总分发：所有 CLIENT_* 消息入口 |
| `requestURLForWebWithHeader:withRequestMethod:postData:URLStr:resetCookie:` (0x10479c3b8) | **H5 委托原生发 HTTP**（CLIENT_OPEN_URL loadType=3），可重置 cookie |
| `subRequestURLForWebWithHeader:withRequestMethod:postData:URLStr:` / `subRequestURLForWebComplete:response:error:` | 同上的子请求/回调形态 |
| `loadWebPageWithTitle:andURLStr:` / `openNewWebpageWithUserInfor:` | 开新 WebView 页 |
| `displayMessageWithUserInfor:` / `displayMessageAtBottom:` | toast |
| `showMenuWithUserInfo:` / `showTransferComponentWithUserInfo:` / `toggleTransmitCenterWithImage:imageUrl:fileSize:` / `toggleReportViewWithUserInfo:` | 菜单/转发/举报组件 |
| `feedBackURLOpenEventWithDictInfo:` / `clickItemWithOperateType:` / `changeRefreshStatusWithUserInfor:` | URL 打开事件回流/条目点击/刷新态 |

### 1.5 桥消息协议表（H5→原生）

消息 = `通知名(name)` + `userInfo(NSDictionary)`，经 `jsbridge://PostNotificationWithId-N` 两段式投递。字段名没有统一 envelope（无 handlerName/callbackId 之类），每条命令自定义字段。**通知名全集 = strings 里 344 处 `CLIENT_*`（`grep -o "CLIENT_[A-Z_0-9]*" | sort -u` 共约 340 个）**。包内 testJsBridge.html（测试页，明文）给出官方示例：

| 通知名 | userInfo 字段（实测/示例） | 能力 |
|---|---|---|
| CLIENT_EXIT_LEVEL | `{level}` | 退出第 N 层 WebView |
| CLIENT_EXIT_WEBAPP / CLIENT_EXIT_ALL / CLIENT_BACK_HOME | `{message}` | 退出 webapp/全部/回首页 |
| CLIENT_LOGOUT | `{}` | 退出登录 |
| CLIENT_LOGIN / CLIENT_LOGIN_STATUS / CLIENT_THIRD_LOGIN / CLIENT_OTHERS_LOGIN | — | 登录态/第三方登录 |
| CLIENT_BARCODE_SCANNER | `{manualInputTitle}`；回 `{message}`=扫码结果 | 扫码（含手输标题） |
| CLIENT_SPEECH_RECOGNIZER | `{message}`；回 `{message}`=识别文本 | 语音识别 |
| CLIENT_DOWNLOAD_BOOK | `{bookName,remoteUrl,coverUrl,type(pdf|epub),uniqueID}` | 图书下载（SSReader 内核） |
| CLIENT_OPEN_URL | `{title,loadType,webUrl,postData,reqHeader}`：**loadType 1=新开页、2=外部 scheme、3=原生静默代发 HTTP 并回传结果**（curriculum.bundle/js/crawl.js、schedule.js 实测） | 打开 URL / 原生代理请求 |
| CLIENT_DISPLAY_MESSAGE / CLIENT_SHOW_MESSAGE | `{message}` | toast |
| CLIENT_PHOTO_OCR / CLIENT_OCR_SCAN / CLIENT_OCR_REC / CLIENT_OCR_PRINT / CLIENT_OCR_ERASURE (+_RESULT/_EXPORT) | `{receiveOcrContent}` | 拍照 OCR（AipOcrSdk/senseid 模型 det*.bin 见 §5） |
| CLIENT_FACE_COLLECTION / CLIENT_FACE_REC / CLIENT_FACE_RECOGNITION_BLINK | — | 人脸采集/识别（yawn/lefteye 模型） |
| CLIENT_SELECT_CLOUDRES / CLIENT_DOWN_CLOUD_FILE / CLIENT_CLOUD_FILE_DOWN_STATUS / CLIENT_SAVE_CLOUD | — | 云盘选件/下载 |
| CLIENT_OPEN_PAY / CLIENT_CAN_PAY | — | 支付（走 AlipaySDK/MQP） |
| CLIENT_VIDEO_PLAYER / CLIENT_VIDEO_PLAYER_EXTEND / CLIENT_AUDIO_PLAYER / CLIENT_AUDIO_RECORD / CLIENT_REALTIME_AUDIO_RECORD | `{videolist:[{seriesid,title,videopathm3u8,videopathmp4,candownload}]}`（app.utils.js 实测） | 音视频播放/录音 |
| CLIENT_GET_USERINFO / CLIENT_GET_INIT_DATA / CLIENT_GET_USER_GROUPS / CLIENT_GET_COURSE_LIST / CLIENT_GET_IP / CLIENT_GET_RECOMMEND_CONFIG | — | 取登录态/初始化数据 |
| CLIENT_CUSTOM_MENU / CLIENT_CUSTOM_TOPBTN / CLIENT_CUSTOM_LEFTBTN / CLIENT_TOOLBAR_TITLE / CLIENT_TOOLBAR_COLOR / CLIENT_TOOLBAR_TYPE / CLIENT_CUSTOM_STATUSBAR | `{show,menu,width,option}`（crawl.js 实测：注入右上按钮 + JS 回调名） | 导航栏定制 |
| CLIENT_SAVE_IMAGE / CLIENT_EDIT_IMAGE / CLIENT_PREVIEW_IMAGES / CLIENT_CHOOSE_IMAGE(+_RESULT) | — | 图片 |
| CLIENT_USER_LOCATION / CLIENT_CUSTOM_LOCATION | — | 定位 |
| CLIENT_SHARE（CLIENT_TRIGGER_EVENT / CLIENT_WEB_NOTIFY） | — | 分享/事件 |
| CLIENT_OPEN_MINI_PROGRAM / CLIENT_AICHAT_APP / CLIENT_OPEN_AIASSISTANT | — | 小程序/AI 助手 |
| CLIENT_SCREEN_RECORDER(+_STATUS) / CLIENT_SCREEN_CAST_* / CLIENT_START_WISDOM_SCREEN / CLIENT_EXAM_LIVE_CONTROL / CLIENT_JOIN_AV_MEETING / CLIENT_CXMEETING* | — | 录屏/投屏/智慧屏/会议 |
| CLIENT_WEB_EXTRAINFO | `{typeflag, ...}` | 通用扩展通道：crawl.js 用 `typeflag:'CXWEB_DATA_RELOAD'` 回传导入结果、`CXWEB_DATA_CRAWL_HTML` 抓页结果（crawl.js 中此用法已注释） |
| CLIENT_CUSTOM_APP_STATUS / CLIENT_ADD_CUSTOM_APP / CLIENT_DEL_CUSTOM_APP | — | 桌面快捷应用管理 |

（完整 340 个名单见 strings：`grep -o "CLIENT_[A-Z_0-9]*" xxt-strings.txt | sort -u`；上表为实测调用方与官方示例交叉核对后的归类，未逐一深挖每个分支。）

### 1.6 散装 WKScriptMessageHandler（注册名实测）

| handler 名 | 注册方 | 消息形态 | 回调方式 |
|---|---|---|---|
| `getLessonData`（str:3e80185） | CurriculumHomePageController（课表容器） | `window.webkit.messageHandlers.getLessonData.postMessage([{week,queryType,reload,requestUrl}, "Schedule.renderPage"])`（schedule.js:878 实测） | 原生请求 `requestUrl`（kb.chaoxing.com/apis/curriculum/getAllLessons）后回调 JS 全局函数名（第二元素） |
| `commonMessage` / `commonRequest`（str:3e89e21/3e89e13） | 笔记富文本编辑器（editorpack） | `commonMessage.postMessage([name, args])`；`commonRequest.postMessage([{url,params,type,headers}, callbackName])`（editorpack.bundle/js/client.js 实测） | 客户端代发 HTTP + 回调 |
| `executeParentJs`、`onClickAttachment`、`onClickBtn`、`sendClassStatus`、`openfocusPos`、`beginPaste`、`reuploadFile`、`updateVoiceTime`、`onImageClick`、`openLink`、`connectURL`…（richEditor.bundle 45 个，`grep -oh "messageHandlers\.\w*" | sort -u`） | richEditor.bundle 各 insert*.html | 各自为政 | 原生 → JS |
| `log` | 全局注入的 console.log 包装（str:3e3a9ca/3e5dc42/3e801c0 三份拷贝） | `console.log = function(str){ window.webkit.messageHandlers.log.postMessage(str); … }` | 日志收集 |
| `nbsJsBridge`/`nbs_jsError`/`nbs_performance`/`nbs_performance_entries`/`nbsDOMChanged` | 听云 NBS（str:342735–342744 注入 JS 明文） | APM 性能/错误 | — |

### 1.7 MoocWkJSBridge：nativeapi://（课堂/阅读容器）

方法表（selref 还原，dump:1350411）：`attackmentType:`（拼写即如此）、`dispatchNativApiNotification:fromWebView:`、`dispatchBookNotification:fromWebView:`、`readBook:`、`webView:decidePolicyForNavigationAction:`、`+jsBridgeWithDelegate:`。

`webView:decidePolicyForNavigationAction:` @ **0x10165d6cc**（反汇编实测）：
1. scheme.lowercaseString == `"nativeapi"`（cfstring 0x104365dc0）→ `[URL absoluteString]`（stub 0x10350d620）→ `[self dispatchNativApiNotification:absoluteString fromWebView:]`（stub 0x10356b720）→ cancel；
2. `readBook:` 分支（stub 0x1035f7940）→ `dispatchBookNotification:fromWebView:`；
3. 否则 `objc_msgSendSuper` 放行。

template.html（App 包根目录，读书笔记预览模板）实测 H5→原生信号：`document.location = "nativeapi://webLoadFinish"`；同文件注入 `document.domain = '%@'` 与 `window.AttachmentSetting = %@`。nativeapi 消息体为 JSON 字符串，`attackmentType:`/`dispatchNativApiNotification` 按 `appid/appName/deviceId/deviceName/os` 键解析（cfstring 0x104303860/0x1042d3e60/0x1042e6a60/0x104365de0/0x104365e00，组装 `ChatDeviceInfo{appid=%ld, appName=%@, deviceId=%@, …}` 上报 `https://detect.chaoxing.com/api/detect/devices`，str:3ebe514/3ebe60c——设备指纹反作弊）。

### 1.8 XueBanJSBridge（学伴 = 内嵌第二浏览器）

方法表与 CustomWkJSBridge 逐一同名（init/notificationQueueForWebView:/postNotificationName:…/dispatchNotification:…/WKNavigationDelegate 17 个/allowLoadUrls/setAllowLoadUrls:/delegate，imp 0x101c9e770–0x101c9fc80，dump:1679921）——**同一套 jsbridge:// 协议的复制**，宿主 XueBanOptionWeb/XueBanWebBrowser。其能力通过 **XueBanConfig**（dump:1662546，165 个属性）以 block 形式注入，完整原生能力清单（属性名即能力）：

登录/身份：getPuidBlock、getFidBlock、getFidsBlock、getInviteCodeFidBlock、getStuAccountListBlock、getUserRealNameBlock、getUserLogoBlock、getSecurityCidBlock、getIsAuthorizedBlock、getIsLoginBlock、toggleLoginBlock、switchAccountAllowedBlock、dxfid（大学城 fid）
内容：getAiCourseBlock、requestCoursePracticeListBlock、getCoursePracticeClazzIdsBlock、searchLocalResourceBlock、Search_Local_Vec、searchCustomIntentBlock、didOpenResBlock、isReaderSupportedBlock、readerOpenBlock、cutoutImageUrlForResBlock、placeholderImageForResBlock、titelForSiteInResBlock/detailTitleForSiteInResBlock
系统：**passportCookieWriteToOtherDomainBlock**（§3）、getLocationBlock、getCommonDataBlock、getAppSetLinkBlock、getGeneralSetVCBlock、getUploadLogVCBlock、getLoginRecordVCBlock、initWebBrowserBlock、initMessageSetupBlock、initCommonRecentBlock、initReportBlock、getCXKetangIsOpenBlock、getUserCopyrightBlock、getIndustryIdBlock、logAppBlock/logAppToRecentBlock、cmdConvertToMenuBlock、didCmdCommandBlock、didCustomIntentBlock
编辑/输入：Mediator_Note_viewControllerForNoteEditorWithSpeciaFile_params_callBack_block、Mediator_SpeechRecognizerTool_{Start,Hold,reStart,End}_Block、custom_generateOCRVC_block、local_imageCopyWithImage_block、didWriteNoteBlock、didClickAttachmentBlock、didClickUrlBlock、didSendMessageBlock、didMobEventBlock、didSaveDataBlock、toggleTransmitCenter_transmitObject_block
投屏/直播：PreferredExtensionForScreenShare、AppGroupIdentifier、BroadCast_Audio_Data_Block、Stop_BroadCast_Audio

---

## 2. H5 可调用的原生能力清单（汇总）

按 §1 各协议归纳，H5 页面（chaoxing.com 域）实际可触达的原生能力：

1. **账号与登录态**：取 uid/puid/fid(s)/学号列表/姓名/头像/安全 cid（XueBanConfig blocks）、登出、切换/多账号、三方登录（CLIENT_THIRD_LOGIN）
2. **网络代理**：`CLIENT_OPEN_URL loadType=3` 让原生带 cookie/UA 代发任意 GET/POST（含自定义 reqHeader，如教务系统抓取带 Referer），响应 JSON 回传 H5——**绕过 WKWebView 的 CORS 与 cookie 隔离**
3. **扫码/OCR/语音**：CLIENT_BARCODE_SCANNER（含手输）、CLIENT_PHOTO_OCR/OCR_SCAN/OCR_ERASURE、CLIENT_SPEECH_RECOGNIZER/VOICE_INPUT、听写 Mediator_SpeechRecognizerTool
4. **支付**：CLIENT_OPEN_PAY（支付宝 SDK，见 §1 MQPWKJSBridge；微信/QQ/微博 OAuth 见 str:3e97e91/3e97ed9）
5. **文件与云盘**：CLIENT_DOWNLOAD_BOOK（pdf/epub 走 SSReader）、CLIENT_SELECT_CLOUDRES/DOWN_CLOUD_FILE/SAVE_CLOUD、CLIENT_CHOOSE_ALLTYPE/CHOOSE_IMAGE、WiFi 传书本地服务（SSReader.bundle/WiFiTransfer）
6. **多媒体**：CLIENT_VIDEO_PLAYER（m3u8/mp4 列表）、录音、投屏/录屏/直播控制
7. **设备与传感器**：定位（CLIENT_USER_LOCATION）、IP、WiFi 信息、屏幕旋转/锁定、夜间模式状态、震动
8. **UI 注入**：右上菜单/顶栏按钮/标题/分段控件/toast/水印/浮动球（CLIENT_CUSTOM_MENU 等）
9. **人脸核身**：CLIENT_FACE_COLLECTION/REC/BLINK（模型 §5）
10. **页面栈**：开新页/退出 N 层/回首页/最小化（CLIENT_EXIT_LEVEL…）

---

## 3. Cookie 同步与 UA 注入

### 3.1 登录 cookie 的三个来源与同步链

- **passport 体系**（原生登录）：`https://passport2-api.chaoxing.com/v6/login`（str:3ebff95）、`/v5/login?status=openid4&type=2`、`/v11/loginregister`、`https://sso.chaoxing.com/apis/login/userLogin.do|userLogin4Uname.do`（str:3e35dc3/3e97db9）、`/api/switchlogin`（3e35d90）。登出/换号：`passport2.chaoxing.com/api/removeLoginInfo|recoverLoginInfo|getRecoverLoginInfo`（3e386b0–3e38721）。
- **写入 WKWebView**：
  - `syncCookiesToWkWebview`（sel str:3dd01ba）、`synLoginCookieToWkWeb`（3dd00f5）、`synLoginCookieIfNeeded:`/`synLoginCookieSucced:`（3dd00c7/3dd00df）——NSHTTPCookieStorage → WKHTTPCookieStore 迁移（类遵循 `WKHTTPCookieStoreObserver`，str:3b2d6eb，方法 `cookiesDidChangeInCookieStore:`/`setCookie:completionHandler:`，str:3c92588/3d6e6d0）；
  - **evaluateJavaScript 直写**：cfstring `document.cookie='%@';`（str:3e5543c，紧邻 `.xuexitong.com` 3e5542d）——对 xuexitong.com 域页面用 JS 直接种 cookie；
  - 专用隐藏 WebView：属性 `cookieWebview`（`T@"WKWebView",&,N,V_cookieWebview`，str:3be4e02）+ `cookieLostEventBeTrigger`（3b51817）——cookie 丢失监控。
- **跨域 cookie 签发**：`passportCookieWriteToOtherDomainBlock`（XueBanConfig 属性，dump:1663555）+ 方法 `passportCookieWriteToOtherDomainWithComplete:`（sel str:3d26caa/setter 3d99924）——请求 `https://passport2.chaoxing.com/api/otherdomaincookie?domain=<目标域>&backurl=<回跳>`（str:3e97df0，内置目标 `passport2.newvar.com/agent.newvar.com`）让 passport 给任意第三方域种登录 cookie；云盘另有 `get-MirrorCookieWithFid:completion:`（str:3ee9241）+ `https://passport2-api.chaoxing.com/api/cookie|/api/cookies`（3e9822e/3ee920a）按 fid 取镜像 cookie。
- **H5 内免登跳转**（scheme 互跳）：`cxstudy://cxstudy/login` → `https://fysso.chaoxing.com/sso/xstsso`（泛雅 SSO，str:3e54dd4/3e54dec）→ `cxauthz://xuexitong.com/authz` / `cxauthzapp://…` → `cxfirefly://xuexitog.com/onekeylogin`（3e54e12/3e54e30/3e54e76），clientid=`1000500`、事件 `CXWEB_PASSPORT_AUTH`（3e54e51/3e54e5a）。App 自身注册的 URL schemes（Info.plist 实测）：`chaoxingshareback`、`cxStudy`、`cxauthz`、`wb762431003`、`chaoxingshare`、`GoetheBook`、`QQ1105393464`；可查询 cxfirefly/weixin/mqq*/tim 等 37 个。

### 3.2 UA

- **主二进制内 chaoxing 自有 WebView 不调用 `setCustomUserAgent:`**（selref 0x1047a8c70 全部调用点反查：仅 AlipaySDK 的 MQPWebView，UA 模板 `"%@ AlipaySDK(%@/%@/%@)"` cfstring 0x1043e3a80）。即 iOS 端 WKWebView 用系统默认 Safari UA。
- H5 端判断"在学习通内"的方式：curriculum.bundle/js/tools.js `getClientVersion()` 解析 UA 正则 `.*\/ChaoXingStudy_(\d+)_(\d+[^_]*)_(\w+)_(\w+)_(\d+)_(\d+) \(([^)]*)\)_([-]?\w+).*`（字段：appId、版本、os、终端、内部版本、**apiVersion**、机型信息、终端标识）——这是 **Android 端 UA 格式**；iOS 页面改判 `window.webkit.messageHandlers.<name>` 是否存在（schedule.js:878 分支实测），UA 匹配不到时 tools.js 的 clientVersion 直接返回原始 UA 字符串。
- 原生网络层 UA 另有 `DefaultNetAgent`（str:3e2d4b3）与 `Mozilla/5.0 (%@; CPU %@ %@ like Mac OS X) AppleWebKit/%@ (KHTML, like Gecko) Mobile/%@`（str:3faa40b，AlipaySDK 内部）。

### 3.3 证书锚定（WebView 侧 SSL pinning）

`CustomWkJSBridge webView:didReceiveAuthenticationChallenge:` @ **0x10014caa4**（反汇编实测）：host `containsString:@"chaoxing.com"`（cfstring 0x1042d4d80）→ 读 mainBundle `rootcxwebv.der`（pathForResource:ofType: 0x1042d4da0，str:3e365b2）→ `SecCertificateCreateWithData`（0x10014ce80）→ `SecTrustSetAnchorCertificates`（0x10014cee4）→ `SecTrustEvaluate`（0x10014cef4）。**即对 \*.chaoxing.com 附加自有锚证书**。该 der 实为张叶子证书：`CN=*.chaoxing.com, O=北京世纪超星信息技术发展有限责任公司, issuer=WoTrus OV Server CA`，有效期 2024-01-26 → **2025-02-19（已过期）**，SHA256 `D6:EE:C3:36:29:A8:62:57:84:04:1D:BB:64:A0:27:4D:C4:FD:AB:85:F4:49:DD:15:43:6B:C0:A0:AA:9F:25:4E`。过期证书+仅作附加锚（非替换），实际效果存疑，未验证运行时行为。

---

## 4. 明文常量表（直接可抄）

全部为主二进制 __cfstring/__cstring 或包内文件明文（chained-fixup 掩码后逐一读出）：

### 4.1 API enc/签名盐（`enc = MD5(源串+盐)` 家族）

| 盐（明文） | 用途与源串格式 | 证据 |
|---|---|---|
| `~!wk@*em~` | 作业 H5：`https://mooc1-api.chaoxing.com/work/stu-work?userId=<uid>&enc=<md5(uid+盐)>`（stringByAppendingString→md5String，0x1001043d0–0x100104408） | cfstring 0x1042d0760 / 0x1042d0780 |
| `Ou3xsbXu8_yir2ekEP` | WiFi 打卡：enc=MD5(`[datetime=..][deptId=..][sign=officeApp][uid=..]`去"(null)" + `[盐]`)，请求 `https://supportoffice.chaoxing.com/api/apps/punch/user/list?...&sign=officeApp&enc=..`（auto/user/validate/month/day 同构，源串模板 str:3e3912a/3e39621/3e396c5 等） | cfstring 0x1042d6de0，反汇编 0x100173b78–0x100173c1c（stringWithFormat 0x1042d70a0 → replace "(null)" → 拼盐 0x1042d6dc0 → md5String stub 0x1035d22a0） |
| `D1hU4w9OZ9` | 单位应用列表：enc=UPPER(MD5(`yyyy-MM-dd + uid + ? + D1hU4w9OZ9`))，`https://v1.chaoxing.com/appInter/getFidApps?fid=..&uid=..&enc=..&dwcode=..`（0x1000c6b6c–0x1000c6c24：date+getUserUID→format 0x1042ce300→md5→uppercaseString） | cfstring 0x1042ce300/0x1042ce320/0x1042ce340 |
| `F0hZ~/@-4]Pv` | 教师培训页：enc=MD5(`courseid=..&clazzid=..&cpi=..&ut=t&t=<timeStampString>` + 盐)，`https://sx.chaoxing.com/training/page/teacher/app?<参数>&enc=..`（0x100069678–0x1000696d4） | cfstring 0x1042c8600/0x1042c8620/0x1042c8640 |
| `%Biuhi*ttg%$` | IM token：`http://wap.imapi.chaoxing.com/api/token/client/<x>` 附近 | cstring 0x103faf35f |
| `1BLkMeSWddddtr1hKBW` / `OPLkMssW15ohKBW` | 分别紧邻 `passport2-api.chaoxing.com/oauth2/qq/openid` 与 `/oauth2/weixin/user_info`（OAuth 密钥候选，用途未深挖） | str:3e97ec5/3e97f14 |
| `132jksdiau34ukjasdflkj!@#234afdji78#%234ADf v`、`sdkj908342<ADF>/#w%4t5o8uwrouyouhj8934038p350|+_SDFadwr!234gasM,.spfdlp[WEey3dfsfgsf4890^:9!@#56&8938497890789054ioerua^3~!2&*(_+*(80w&uidfs9ghidfower239-89taerC(!7a`、`Afgasdkol!@#$564746Lfat0[9i FDLAas090132!$@##$2354(*^78~*54sdfakl;ml;lak;j2a#$2342!@#128-reg;o[werqPWEQRioADSF1234&*(6908_)55454!` | 三条长混淆盐（无 cfstring 引用，推测被 CXSecuritySDK/CXSecurity 加密库以 C 串消费，**未深挖**） | str:3e30f5a/3e30f8b/3e31031 |
| 打卡通用签名源串 | `[datetime=%@][fid=%@][sign=%@][uid=%@][%@]`（末位拼盐）、`/api/apps/punch/notice/config/find|save?...&sign=..&enc=..` | str:3e47bb2/3e47bdd/3e47c72 |

### 4.2 其他明文常量

| 常量 | 含义 | 证据 |
|---|---|---|
| appId `10008360`、appKey `4a1e131bd4f6b1f779efed0134c34ef9`、robotId `cedc415f1a59454081f19cb09620c97d` | AI 迎新助手机器人配置（testJsBridge.html 示例 deep link `cxfirefly://xuexitog.com/openrobotconfig?robotType=0&robotName=AI迎新助手&robotId=..&appId=..&appKey=..`） | testJsBridge.html |
| clientid `1000500` | cxstudy://cxstudy/login 一键登录 client | str:3e54e6e |
| 通用版 appId `3`、移动图书馆 2.0 `1000057`、国科大定制 `1000311` | H5 端 appId 语义（tools.js 注释实测；国科大把"超星"替换为"在线"） | curriculum.bundle/js/tools.js |
| QQ 互联 id：tencent1105329081/tencent102006183/tencent1105393464/tencent102818790 | 多套 QQ 分享/登录 | str:3e2f9ed–3e2fa37 |
| 微博 key wb762431003、itms-apps 6745313843 | URL types | Info.plist |
| `sign=officeApp` | 打卡 API 固定 sign 值 | cfstring 0x1042d6d80 |
| 域名根 `https://supportoffice.chaoxing.com` | 打卡 API 根 | cfstring 0x1042d6fa0 |
| 听云 NBS 公钥/对称密钥体系 | `{cipher}`+AESSecretKey+RSA/SM4（str:3f9f73f 等） | 属三方 SDK，未深挖 |

---

## 5. 资源资产表（H5/JS 相关）

### 5.1 含 JS/HTML 的 bundle（App 根目录 37 个 bundle + PlugIns 5 个 appex，实测 find）

| bundle（大小） | JS/HTML 资产 | 用途 / 关键发现 |
|---|---|---|
| **CXJSBridge.bundle**（100K） | CXJSBridge.js（104 行）+ jquery-1.7.2.min.js | §1.2 桥协议实现，全 App 共用（curriculum.bundle 内还有一份相同拷贝+md5 校验） |
| **curriculum.bundle**（372K） | schedule.html、js/{schedule.js(1828行), app.utils.js(1698), crawl.js(307), tools.js(432), map.js(223), CXJSBridge.js, jquery.min.js}、css/、md5.txt | **课表 H5（可热更）**：`CurriculumHomePageController` 先请求 `https://kb.chaoxing.com/apis/curriculum/getSchedulePlugin` 下载 zip（cfstring `%@/%@.zip` str:3e9f436）解压到 `private_document/curriculum/`（str:3e9f389），版本存 NSUserDefaults `CurriculumV_version`（3e9f3d1）；md5.txt 为全文件完整性清单。端点：kb.chaoxing.com `/curriculum/importSchedule(New)`、`/school/getUserSchoolList`、`apis/curriculum/getAllLessons|getLesson|updateLessonConfig|getZhiboktStatus|updateAction`、res/app/curriculum/*.html（login/selectSchool/addSchedule/setting/history/scheduleDetail*）。**抓取逻辑**：crawl.js 注入教务系统页面（正方/青果/强智，按页面含"正方/青果/强智"识别 servicer=1/2/3），遍历 iframe 用 CLIENT_OPEN_URL loadType=3+reqHeader{Referer} 抓 HTML 上传 importSchedule。schedule.js 还把 getLessonData 参数做兼容编码（apiVersion≤59 时 schoolYear/semester 压进 queryType） |
| **richEditor.bundle**（6.1M） | 45 个 insert*/preview*.html + js/{editor.js(zss_editor), attachment_common.js, video.js(video.js+VHS 2.2.4), axios, stomp.js+sockjs(WebSocket), echarts.min.js, S2.js, html-docx.js, FileSaver.js, marked, radialIndicator, tex-svg, chart.render.js, replace.js, audio.js} | 笔记/话题富文本编辑器全家桶。端点（editor.js 明文）：`https://noteyd.chaoxing.com/screen/note_note/files/status/`、`https://noteyd.chaoxing.com/res/plugin/meditor/`、`https://mooc1-api.rhky.com/ananas/audiostatus/`、`https://d0.cldisk.com/download/`、测试环境 `http://test.chaoxing.com/meditor/`；自定义图片协议 `imgtp://`/`imgtps://`（str:3e89de8）。45 个 WKScriptMessageHandler 见 §1.6 |
| **editorpack.bundle**（6.0M） | edit.html、preview.html、dist/editor.bundle.js(4.7M)、js/client.js、jquery-3.7.1 | 新版笔记编辑器；client.js 定义 `clientMessage(name,[args])`/`clientRequest(json,callback)` 双通道（commonMessage/commonRequest handler）。editor.bundle.js 内 clientMessage 消息名 31 个：addNoteHeji/allAnnexLoaded/changeScreenLockControl/checkPastedImages/clickPartComment/contentClick/editorContentFinishedRender/focusEditor/iframeCanScrollx/iframeScrollx/isExistContent/onClickAttachment/onClickBtn/onEditingItemStatusChanged/onImageClick/onMarktimeClick/onPasteEvent/openfocusPos/openLink/readBlobImage/reuploadImage/revoiceTit/saveDrafNoteData/searchResultMessage/showacopyPrompt/showHint/showiframeForward/showimageForward/updateUIAttachment/ydocFinishedRender |
| **SSReader.bundle**（11M） | WiFiTransfer/index.html + js/{transfer.js,config.js,ajaxfileupload.js,bitcandies.upload5.js,lang*.js} | **WiFi 传书本机 HTTP 服务页面**：本机起服务，浏览器访问上传图书（epub/txt/pdf/pdz/pdzx），API 路径 book_list/book_upload/book_delete/book_down/client_name（config.js 明文）；样式还引用 `http://mc.m.5read.com/style/wifi/style.css`（超星系 5read 域） |
| **mapapi.bundle**（8.8M） | default.metallib、images/、files/ | 百度/高德混合地图 SDK 资源（baidumap_logo 等） |
| **AlipaySDK.bundle**（32K） | bridge.js | 支付宝 H5 收银台桥（ayjsbridge://、window.AlipayJSBridge.callBackFromNativeFunc，str:3faaef6/3fab08b） |
| Course.bundle（1.3M）、TeacherCourseImage（460K）、CXCommonUI、CXAttachment、CXCloudStorage、CXPhotoCameraPicker、CXScanner、CXWatermark、CXStudyImagePreview、CXExtension、bigExpressionAnimation（1.2M）、smallExpressionAnimation、testPageImages（64K）、BRPickerView、BRAddressPickerView、Kal、MJRefresh、SVProgressHUD、ZFPlayer、KSYGPUResource、builtInBook（内置书 TSYD000408.pdzx）、insertObject、SupportingFiles（国际区号 json）、UMPushResource、SQLCipher、SAMKeychain、Reachability_Privacy、AIBundle、CXAIStudyMateUI（16M，cxai_find_question_*.json AI 找题题库）、CXAIAssistantResource（6.4M，鼓励语/语音 loading Lottie） | 纯图片/配置，无 JS | — |
| Frameworks/chaoxingKBLib.framework | assets/profile/chaoxing_aar/html_{permission,about,privacy_policy,protection_policy,3rd_sharing}.html | 自定义键盘隐私页（5 份本地 HTML）；其余为输入法资源 |
| App 根：testJsBridge.html、template.html | 见 §1.2/§1.7 | 桥自测页 + 读书笔记模板 |
| App 根：det1-3.{bin,param}、fas1-2、live、ms_live、rw_dl_live、ss_live、landmark、lefteye、yawn | — | 人脸/活体检测模型（配合 senseid_ids.framework、AipOcrSdk：OCR+人脸，服务 §1.5 的 CLIENT_FACE_*/CLIENT_OCR_*） |
| App 根：CXColorMapping.json、CXDomainConfig.plist、CXNoteDomainConfig.plist、CourseConfig.plist、CustomizedConfig.plist、DeviceInfo.plist、PlayRecords.sql、rootcxwebv.der | — | 暗色色板映射；域名字典两份（CXNoteDomainConfig 154 键覆盖全部业务域：kb/learn/mobilelearn/mooc1*/passport2*/noteyd/groupyd/im/message/notice/photo/pan/…，节选见附录）；课程与定制配置；播放记录 SQL；§3.3 锚证书 |

### 5.2 CXNoteDomainConfig.plist 域名字典（plutil -p 实测，共 154 键，节选与 H5 复刻直接相关者）

`kbDomainHttps=https://kb.xuexitong.com`、`learnDomain(Https)=http(s)://learn.chaoxing.com`、`mobilelearnDomain(Https)=http(s)://mobilelearn.chaoxing.com`、`mooc1ApiDomain(Https)=https://mooc1.xuexitong.com`、`mooc2AnsDomain=https://mooc2-ans.xuexitong.com`、`passport2ApiDomainHttps=https://passport2-api.chaoxing.com`、`passport2Domain(Https)=https://passport2.xuexitong.com`、`NoteDomain(Https)=https://noteyd.xuexitong.com`、`GroupDomain=https://groupyd.xuexitong.com`、`ktDomain(Https)=https://k.xuexitong.com`、`messageDomainHttps=https://message.xuexitong.com`、`appsDomain=http://apps.chaoxing.com`、`homeDomain=http://home.yd.chaoxing.com`、`photoDomain=https://photo.xuexitong.com`、`panDomainHttps=https://pan-yz.chaoxing.com`、`RobotHttps=https://robot.chaoxing.com`。注意 **chaoxing.com 与 xuexitong.com 双域名并存**（mirror 开关 `CXDomainMirror=false`，CXDomainConfig.plist）。

---

## 6. 登录态如何交给 H5（复刻 H5 调用的最小集建议）

### 6.1 机制（实测归纳）

1. **cookie 为主**：passport2/v6/login 下发 `UID/fid/vc3/DSSTO…` 系 cookie（NSHTTPCookieStorage 持久化），WebView 打开前 `syncCookiesToWkWebview`/`synLoginCookieToWkWeb` 灌进 WKHTTPCookieStore；xuexitong.com 域再补 `document.cookie='…'` JS 直写；第三方域走 `passport2.chaoxing.com/api/otherdomaincookie?domain=…` 远程种 cookie；跨产品域用 `passport2-api/api/cookie(s)` 镜像 cookie。
2. **URL 参数为辅**：大量 H5 入口直接把身份拼在 query 上：`fid/uid/enc/dwcode`（v1.chaoxing.com getFidApps）、`uid/tid`（mobilelearn ppt 系）、`courseId/classId/puid`（课堂 widget）、`userId/enc`（作业）、`uid/sign/enc/datetime`（打卡，§4.1）、`skey/id/stype`（scribe 阅读器）。
3. **JS 注入为兜底**：`jsBridge.setDevice('ios')`、`window.AttachmentSetting = %@`（template.html）、console.log 包装、听云 APM 注入。
4. **免登 scheme 互跳**：H5 → `cxstudy://cxstudy/login` → 原生取 token → `fysso.chaoxing.com/sso/xstsso` / `cxauthz://…` 回跳（clientid=1000500）。

### 6.2 自建客户端复刻建议（最小集）

- **UA**：iOS 端官方 App 自己都**不改 UA**（§3.2），服务器对 UA 无强校验（H5 靠 cookie/参数识别）。保守做法：保持系统 Safari UA 或自拟含 `ChaoXingStudy_<appId>_<ver>_ios_phone_<build>_<apiVer> (model)_<flag>` 的 Android 形态 UA（tools.js 正则），并确认目标接口不被 UA 分流。
- **cookie 最小集**：passport2.chaoxing.com 域登录一次（v6/login），保留响应 Set-Cookie 的全套（至少 UID/fid/vc3 类会话 cookie）+ 目标子域跳转链上的 cookie；对 xuexitong.com 域接口需用同域 cookie（App 内是双域名并存，见 §5.2）。
- **参数签名**：命中下表接口必须按 §4.1 拼 `enc`：
  - 作业 `mooc1-api.chaoxing.com/work/stu-work` → `enc=md5(userId+"~!wk@*em~")`
  - 打卡 `supportoffice.chaoxing.com/api/apps/punch/*` → `enc=md5(bracket串+"[Ou3xsbXu8_yir2ekEP]")`、`sign=officeApp`
  - `v1.chaoxing.com/appInter/getFidApps` → `enc=upper(md5(date+uid+?+"D1hU4w9OZ9"))`
  - `sx.chaoxing.com/training/…` → `enc=md5(query+"F0hZ~/@-4]Pv")`
- **课表导入链**（自建客户端最有价值的复刻对象）：`kb.chaoxing.com/school/getUserSchoolList` → 用户登录教务（WebView）→ 抓 HTML → `POST kb.chaoxing.com/curriculum/importScheduleNew {curriculumUuid, html, schoolUrl, servicer(1正方/2青果/3强智)}` → 轮询/回调拿课程（或直接 `apis/curriculum/getAllLessons?week=&queryType=`）。官方 App 的原生代理（loadType=3）只是为了带 cookie 绕 CORS——自建客户端直接服务端化即可。
- **风控提示**：detect.chaoxing.com/api/detect/devices 上报 ChatDeviceInfo（appid/deviceId/os/ip/loginTime…），请求头与设备指纹一致性未深挖，复刻时保持低频。

---

## 7. 未完成 / 待验证清单

1. `dispatchNativApiNotification:` 的完整命令集（nativeapi:// 后的子命令名）未逐枚举——需对 0x10165d3e4–0x10165d6cc 反汇编分支表逐 cfstring 还原（本轮只证明了 scheme 与设备信息键）。
2. `getLessonData` 原生实现（CurriculumHomePageController）发 getAllLessons 时**是否附 cookie/额外签名**未反汇编确认（schedule.js 注释只提到"加密时不带 query 参数"，具体算法未还原）。
3. CXSecuritySDK.framework（1.2M）与三条长盐（§4.1）的关系未分析；`getSecurityCidBlock` 暗示存在 cid 级安全握手。
4. `WebClockInApi` 的 36 个方法只还原了 19 个 selref；WiFi 打卡 `msign` 字段（str:3e38d54 出现 `[msign=%@]`）算法未深挖。
5. 明文域间信任（passport 种 cookie 到 newvar.com 等第三方域）的完整域清单未枚举（仅实测 newvar 一例）。
6. rootcxwebv.der 已过期仍作锚证书的运行时效果未验证（静态推断：SecTrustEvaluate 失败时大概率回落系统信任链，未证明）。
7. 富文本编辑器 45 个 handler 的注册类与宿主 VC 映射未逐一对号（handler 名来自 bundle JS，注册代码在 MyRichTextEditor/编辑 VC，未反汇编）。
8. PlayRecords.sql 未读（推测为播放记录建表模板）。

## 8. 证据索引

- 桥协议：CXJSBridge.bundle/CXJSBridge.js、testJsBridge.html（包内明文）；CustomWkJSBridge 方法表 dump:77904 区（selref 0x104784a70…0x1047d23e0 逐一还原）；反汇编 0x10014bcd0(dispatchNotification)/0x10014bfe8(取参 block)/0x10014c1f0(decidePolicy，cfstring "jsbridge" 0x1042d4d60)；协议方法 selref 0x10478ae80(jsBridge:didReceived…)/0x10479c3b8(requestURLForWeb…)/0x1047c4208/0x1047c4200。
- MoocWkJSBridge：方法表 dump:1350411（imp 0x10165d3e4–0x10165d6cc）；反汇编 0x10165d6cc（cfstring "nativeapi" 0x104365dc0、设备键 0x104303860/0x1042d3e60/0x1042e6a60/0x104365de0/0x104365e00）；detect 端点 str:3ebe514/3ebe60c。
- XueBanJSBridge：dump:1679921（imp 0x101c9e7bc–0x101c9fc80）；XueBanConfig 属性表 dump:1662546–1663641（165 属性含 passportCookieWriteToOtherDomainBlock @ dump:1663555）。
- MQPWKJSBridge：dump:2192446（WKScriptMessageHandler，imp 0x10307d9f4–0x10307dc28）；AlipaySDK 证据 str:3faae6b–3fab08b。
- cookie：sel str:3d26caa/3d99924/3dd00c7/3dd00df/3dd00f5/3dd01ba；cfstring document.cookie str:3e5543c、`.xuexitong.com` str:3e5542d；otherdomaincookie str:3e97df0；mirror cookie str:3ee920a/3ee9241；WKHTTPCookieStoreObserver str:3b2d6eb。
- UA：setCustomUserAgent selref 0x1047a8c70（唯一调用族 = AlipaySDK，模板 cfstring 0x1043e3a80）；H5 UA 正则 curriculum.bundle/js/tools.js:187–215。
- 盐/常量：cfstring 0x1042d0760(~!wk@*em~)、0x1042d6de0(Ou3xsbXu8_yir2ekEP)、0x1042ce300(D1hU4w9OZ9)、0x1042c8620(F0hZ~/@-4]Pv)；cstring 0x103faf35f(%Biuhi*ttg%$)；str:3e97ec5/3e97f14（OAuth 盐）；str:3e30f5a/3e30f8b/3e31031（三条长盐）；反汇编 0x100173b78（打卡 enc）、0x1001043d0（作业 enc）、0x1000c6b6c（getFidApps enc）、0x100069678（training enc）。
- 资源：App 包 find/plutil/openssl 实测（§5）；curriculum 热更证据 cfstring str:3e9f389/3e9f3d1/3e9f436；domain 字典 CXNoteDomainConfig.plist plutil 全文。
- scheme：str:3e2f952–3e2f9de（cxstudy:/cxauthz:/cxauthzapp:/cxfirefly:/chaoxingshare:/tencent*）、str:3e54dd4–3e54ed4（一键登录链 + clientid 1000500）；Info.plist CFBundleURLTypes/LSApplicationQueriesSchemes plutil 实测。
