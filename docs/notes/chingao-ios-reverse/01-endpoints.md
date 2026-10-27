# 创高体育 iOS 5.2.7 — API 端点全景（纯静态分析报告）

> 样本：`/tmp/chingao-ios/Payload/CGTY.app/CGTY`（arm64, cryptid=0, 已 strip, ~1785 ObjC 类）
> 方法：cgty-strings.txt（strings -a -t x）+ objc-dump.txt（otool -oV）+ ida/CGTY.asm（IDA 全量反汇编文本）交叉定位。
> 全程未向 chingo/学校服务器发送任何请求，未修改仓库文件。
> vmaddr 规则：__TEXT vmaddr=0x100000000、fileoff=0；文中 imp 均为 vmaddr。

---

## 1. 总览

- **主 API 根**：`https://tyapp.chingo.cn/cgapp`（登录前接口硬编码该根；登录选校后各校有自己的 serverUrl）。
- **双服务器体系**：
  - `serverUrl`（NSUserDefaults，由 `/api/v2/school/detail` 返回的 SchoolMSModel 写入，见 `+[LoginSaveMSModelTool saveSchoolMSModel:]` @0x10014d51c、`-[WebLoginVC setSchoolMSModel:]` @0x1001090cc）：主业务（运动数据、成绩、IM 等）。
  - `serverEDUrl`（NSUserDefaults，教务服务器 URL，来自首页菜单模型 `url` 字段，菜单码 `JXGL-JS` 时写入，见 `-[HomeContentView collectionView:didSelectItemAtIndexPath:]`）：教师端考勤/成绩/课表等 ED 接口。
  - `ActivityAttandanceNet`（活动考勤单例）自带 `serverUrl/tokenUrl` 属性，来自活动配置接口。
- **传输栈**：`NetManger`(单例 @0x100126700) → `RequstUtils`(get 0x100155ed0 / post 0x100156640 / upload 0x100127310→AF multipart / download 0x100127c0c) → `HAFNetSessionManger share`(@0x100111a94, AFHTTPSessionManager 子类) → AFNetworking。
- **鉴权路由规则**（`-[NetManger get…/post…]` @0x1001267c8/0x100126ddc）：apiStr 含 `/l/` → 先 `-[TokenUtils checkTokenWithSuccess:failureToken:]`(@0x10004ac20) 校验 token 三元组（token.secret.timestamp，来自登录/issue 响应按 `.` 切分）是否过期，过期则 POST `/api/l/v6/issue` 刷新；再由 `+[BaseNetTool setHeadersWithAPiStr:…]` 带 token 头。不含 `/l/`（登录/学校列表/路线/天气/反馈等）→ `setHeadersWithoutToken:…`。
- URL 拼接：`"%@%@?"` = realm(serverUrl) + apiStr；参数经 AFNetworking 序列化追加；每个参数值做 `#%<>[\]^`{|}"]+` 反集 percent-encode。
- 响应判定：`code==200(0xC8)` 成功，业务数据在 `data`，失败取 `message`+`code` 构造 NSError。
- Content-Type 接受集（responseSerializer）：text/html、text/javascript、application/json、text/json、text/plain。

---

## 2. 端点总表

### 2.1 登录前/配置（硬编码主根 `https://tyapp.chingo.cn/cgapp`，无 token）

| 端点 | 动词 | 调用点（类/方法/imp） | 参数 |
|---|---|---|---|
| `/api/school` | GET | `+[LoginNet requstSchoolList:success:failure:]` 0x100137230 | page=-1 |
| `/api/v2/school/detail` | GET | `+[LoginNet requstSchoolInfoWithSchoolModel:Success:failure:]` 0x10013756c | schoolId（部分 targetType 加 type：1/23/5/38/49） |
| `/api/f/v6/login` | POST | `+[LoginNet requstLoginWithAdminInfo:withSchoolIMSModel:success:failure:]` 0x1001379b4 | username, password, randomCode, provinceCode |
| `/api/version` | GET | `+[ConfigNet checkIsNeedUpdateWithSchoolId:success:failure:]` 0x10005f714 | versionName(CFBundleShortVersionString), schoolid, systemType=1 |
| `/api/v3/h5model/detail` | GET | `+[LoginNet fetchPrivacyInfoWithSuccess:failure:]` 0x1001381fc | code（按 bundle 选 ZJU/XJTU/HUST/NWPU/Privacy/Bisu…iOS 隐私页键） |
| `/api/getRoute` | GET | `+[ChingoTestNet getInfo:distance:pointStr:isAppend:success:failure:]` 0x100146a8c | schoolid, distance, currPoint, isAppend=1(仅补点时)；realm 硬编码主根 |
| `/api/v2/weather` | GET | `+[SPHomeNet requstWeatherWithCityName:success:failure:]` 0x100162634 | ID(校ID), schoolid, city；realm 硬编码主根 |
| `/api/feedback` | POST(multipart) | `+[PersonNet feedBackRequstWithImgArr:contentText:lxfs:schoolid:withImgNameArr:withImgStr:withFid:success:failure:]` 0x100179414 | xh, xm, schoolid, content, images(文件), lxfs, fid, phoneVersion(%@版本), E(deviceToken)；image/png |
| `/api/feedback/list` | GET | `+[PersonNet getFeedbackListWithsuccess:failure:]` 0x100179cb8 | xh, ID(校ID), schoolid；realm 硬编码主根（XJTU 包用 http://ggtypt.xjtu.edu.cn/cgapp/appmodels/feedback/list，其余 http://tyapp.chingo.cn/cgapp/appmodels/feedback/list 打开 H5，见 `-[FeedBackVC myRecord]`） |
| `/api/v2/h5model/list` | GET | `+[PersonNet requstIssueInfoWithSuccess:failure:]` 0x100179a18 | ID, schoolid；realm 硬编码主根 |
| `/api/v2/phoneset` | — | 字符串存在；无 token 白名单成员；调用点未定位（见 §6） | — |

### 2.2 运动主流程（realm=serverUrl，需 token，全 `/api/l/…`）

| 端点 | 动词 | 调用点（类/方法/imp） | 参数 |
|---|---|---|---|
| `/api/l/v6/issue` | POST | `-[TokenUtils checkTokenWithSuccess:failureToken:]` 0x10004ac20（token 过期时直连 AF POST，URL=serverUrl+api+"?"，15s）；`+[HomeNet getISSUEWithSuccess:failure:]` 0x1001fd038（15s，nil 参数） | 无；响应 data="token.secret.timestamp" → authModel.setToken/setSecret/setTimestamp（Android 结束序列等价物） |
| `/api/l/v6/sporttype` | GET | `+[SPHomeNet requstSportType:failure:]` 0x100161ce8 | uid |
| `/api/l/v6.1/sporttype/inSportTime` | GET | `+[SPHomeNet inSportTimeWithsportTypeId:success:failure:]` 0x100163924 | sportTypeId |
| `/api/l/v6/currentTimeMillis` | GET | `+[SPHomeNet validationTimeFromServerWithSuccess:failure:]` 0x10016352c | 无 |
| `/api/l/v6/getrank` | GET | `+[SPHomeNet rqustRanklistWithType:success:failure:]` 0x1001629a4 | xh, type, lu |
| `/api/l/v6/termSportTotal` | GET | `+[SPHomeNet requstTermSportTotalWithSuccess:failure:]` 0x100163008 | xh |
| `/api/l/v6/criteriaOfAssessmentURl` | GET | `+[SPHomeNet requstCriteriaOfAssessmentWithSuccess:failure:]` 0x100162d88 | 无 |
| `/api/l/v6.1/sports/invalidconf` | GET | `+[SPHomeNet fetchSportInvaildListConfigWithSuccess:failure:]` 0x1001621a8 | 无 |
| `/api/l/sport/tip` | GET | `+[SPHomeNet requstCheatTipsWithSuccess:failure:]` 0x10016430c | 无 |
| `/api/l/v6/face/getFaceCode` | GET | `+[SPHomeNet getFeatureCodeWithsuccess:failure:]` 0x100163c28 | xh |
| `/api/l/v7/face/register` | POST(multipart) | `+[SPHomeNet uploadFeaturePhoto:success:failure:]` 0x100163ef4 | xh, faceImage(文件 "face.jpg", image/jpg, compressQualityWithMaxLength 压缩) |
| `/api/l/v6/face/getFaceImage` | GET | `+[SportPrepareServer fetchFaceImageWithSuccess:failure:]` 0x100192724 | 无（jpg） |
| `/api/l/v7/sportsId` | GET | `+[ChingoTestNet getNameInfo:failure:]` 0x10014708c | 无（申请运动 ID；timeout 15s） |
| `/api/l/v6.1/prejudgment` | POST | `+[ChingoTestNet uploadInfo:photoCounts:success:failure:]` 0x100146560 | jsonsports（15s；上传预判） |
| `/api/l/v7/savesports` | POST | `+[ChingoTestNet uploadInfoDebug:isHavePhoto:success:failure:]` 0x100147328 | jsonsports（60s=0x42700000；Android UploadJsonSports 的 iOS 等价） |
| `/api/l/v6.1/savesports` | — | 仅 `+[NameTool getMyNickName:]` 0x100119c48 / `getMyFullName:` 0x100119cf8 作 isEqualToString 分支比较（v1/client 头取值特殊化），无直接请求调用点（见 §6） | — |
| `/api/l/v7/upload/sensorFile` | POST | `+[ChingoTestNet getNameH:success:failure:]` 0x10014791c | sensorFile=("[…]" AES+Base64), sportId |
| `/api/l/v7/upload/sensorZipFile` | POST(multipart) | `+[ChingoTestNet getHehe:success:failure:]` 0x100147de4 | sportId；sensorZipFile=gzip(传感器JSON).txt 文件（mimeType image/txt，60s） |
| `/api/l/v6/uploadpic` | POST(multipart) | `+[ChingoTestNet uploadInfoName:withSportID:success:failure:]` 0x1001483b4 | xh, images(文件 "%@%i.png", image/png), sportId |
| `/api/l/v6/sports/uploadAuthInfos` | POST(multipart) | `+[ChingoTestNet uploadOtherInfo:imageListName:withAuthInfos:withAuthType:withSportID:success:failure:]` 0x1001488e4 | xh, sportId, authInfos(去\n), authType；png（30s） |
| `/api/l/v7/sportlist` | GET | `+[SPRecordNet loadRecordWithType:success:failure:]` 0x100138998 | type, xh（成绩列表） |
| `/api/l/v7/sport/detail` | GET | `+[SPRecordNet fetchRecordWithSportId:term:success:failure:]` 0x100139b48 | sportId, term（成绩详情） |
| `/api/l/v6/statistics` | GET | `+[SPRecordNet requstStatisticsWithBeginTime:WithEndTime:withXH:withType:withStatus:success:failure:]` 0x10013853c | xh, beginTime, endTime, type, validStatus |
| `/api/l/v6/needUpdateSportlist` | GET | `+[SPRecordNet checkRecordWithSuccess:failure:]` 0x100138d34 | xh |
| `/api/l/v6/needUpdateSport/sure` | GET | `+[SPRecordNet sureUpdateWithSportIdStr:success:failure:]` 0x100139090 | sportId, xh |
| `/api/l/v6.1/sports/reconsider` | GET | `+[SPRecordNet fetchReconsiderContentWithSportId:Success:failure:]` 0x1001396f0 | sportId |
| `/api/l/v6.1/sports/reconsider/save` | POST | `+[SPRecordNet reconsiderSaveWithSportIdStr:withContent:withContact:success:failure:]` 0x10013932c | sportId, content, contact |

### 2.3 自由跑/最低配速（realm=serverUrl，jsonsports 同构）

| 端点 | 动词 | 调用点 | 参数 |
|---|---|---|---|
| `/api/l/v6/sportMinute/save` | POST | `-[MinRunningViewModel uploadRecords:needContinue:]` 0x1001ad0c | jsonsports（AES+Base64，同 savesports 载荷构造） |
| `/api/l/v6/sportMinute/list` | GET | `-[MinRunRecordsVC requestRecords]` 0x1001d267c | — |
| `/api/l/v6/sportMinute/needUpdateList` | GET | `-[MinRunRecordsVC updateRecords]` 0x1001d2a68 | — |
| `/api/l/v6/sportTypeMinute/list` | GET | `-[MinRunChooseRouteViewModel requestRouteModelInfo]` 0x1000b02f4 | — |

### 2.4 首页/个人（realm=serverUrl）

| 端点 | 动词 | 调用点 | 参数 |
|---|---|---|---|
| `/api/l/school/info` | GET | `+[HomeNet getSchoolInfoWithSuccess:failure:]` 0x1001fce1c | schoolid |
| `/api/l/v6/getConfig` | GET | `+[HomeNet getSchoolConfigWithSuccess:failure:]` 0x1001fbb00 | xh, uid |
| `/api/l/v6/models` | GET | `+[HomeNet getModelsWithSuccess:failure:]` 0x1001fbee4；`+[TEClassHomeNet getModelsWithModulType:success:failure:]` 0x1001b3974 | uid/xh, modelLocation=1 |
| `/api/l/v6/termlist` | GET | `+[HomeNet getTermListWithSuccess:failure:]` 0x1001fb5d8；`+[TEManageNet takeTermlistWithsuccess:failure:]` 0x10012f288（ED: tid） | 无 / tid |
| `/api/l/v6.1/hangconf` | GET | `+[ConfigNet fetchHangconfigWithType:success:failure:]` 0x10005f918 | code |
| `/api/l/v6/notifications` | GET | `+[HomeNet getNewsSuccess:failure:]` 0x1001fc664 | 无 |
| `/api/l/v6/activity` | GET | `+[HomeNet getNoticeDataWithCount:WithPage:Withsuccess:failure:]` 0x1001fc934 | page, count |
| `/api/l/v7/quick_access/config` | GET | `+[HomeNet getQuickAccessSuccess:failure:]` 0x1001fd7fc | 无 |
| `/api/l/v7/home_notice` | GET | `+[HomeNet getNoticeSuccess:failure:]` 0x1001fdc4c | 无 |
| `/api/l/v6/zju/student/need_lottery` | GET | `+[HomeNet getAlertInfoSuccess:failure:]` 0x1001fd440 | 无（另含 ZJU H5 http://www.tyys.zju.edu.cn/ptm） |
| `/api/l/v6/zju/student/only_once` | — | `+[HomeNet addAlertCountSuccess:failure:]` 0x1001fd6c8 | — |
| `/api/l/v7/advance_notice` | GET | `+[INfoNet getActivitiesListSuccess:failure:]` 0x1000f8ffc | 无 |
| `/api/l/v7/model_access/config` | GET | `+[INfoNet getModelListSuccess:failure:]` 0x1000f9440 | 无 |
| `/api/l/v6/u/info` | GET | `+[PersonNet getUserInfoWithSuccess:failure:]` 0x10017850c | xh |
| `/api/l/v6/updatepassword` | POST | `+[PersonNet changePasswordWithParams:success:failure:]` 0x1001788d4 | 入参字典透传 |
| `/api/l/v6/u/update/nickname` | POST | `+[PersonNet modifyNicknameUrl:withDictionary:WithComplentionBlock:failure:]` 0x100178a60 | 字典透传 |
| `/api/l/v6/u/update/pic` | POST(multipart) | `+[PersonNet upHeadPortraitWithUrlString:withParameterDictionary:withUpData:success:failure:]` 0x100178fd0 | uid, picName="headPortrait.png"，image/png |
| `/api/l/v6/user/updatePhoneNumber` | POST | `+[PersonNet uploadPersonNumberWithNumber:block:failure:]` 0x100178ce4 | uid, xh, phoneNumber |
| `/api/l/v6/token` | GET | `+[WebNet getTokenWithUrl:success:failure:]` 0x10006e61c | xh, uid（H5 WebView 免登 token） |
| （H5 任意 URL） | GET | `+[WebNet getJWTTokenWithUrl:success:failure:]` 0x10006ed48 | uid（取 URL realm 后 GET 原url） |
| `/api/l/v6/checklogin` | — | `+[STNetRequst loginWebWithSessionid:ur:Success:failure:]` 0x1000d7b3c | xh, username, sessionid（WebView 会话换登录态） |

### 2.5 IM/群组（realm=serverUrl，全部 `+[STNetRequst …]` 类方法）

| 端点 | 调用点/imp |
|---|---|
| `/api/l/v6/im/chatpush` | getChatPushList:failure: 0x1000d6660 |
| `/api/l/v6/im/chatpush/record/count` | getChatPushNewCount::failure: 0x1000d67d0 |
| `/api/l/v6/im/chatpush/record` | getChatPushRecordWithPushID::failure: 0x1000d6974 |
| `/api/l/v6/im/chatgroup/infos` | getGroupsListWithUID::failure: 0x1000d6b80 |
| `/api/l/v6/group/grouplist` | getGroupsListWithCGUID::failure: 0x1000d6d7c |
| `/api/l/v6/group/members` | getGroupsMembersListWithCGGroupID::failure: 0x1000d6f78 |
| `/api/l/v6/ryuser/gettoken` | getTokenWithCGUID::failure: 0x1000d7174（融云 token） |
| `/api/l/v6/ryuser/userinfo` | getUserInfoWithCGUID::failure: 0x1000d7370 |
| `/api/l/v6/group/detail` | getGroupInfoWithCGGroupID::failure: 0x1000d756c |
| `/api/l/v6/group/updategroup` | updateGroupInfoWithCGDic::failure: 0x1000d7768 |
| `/api/l/v6/group/notice/list` | getGroupNoticeListWithCGGroupID::failure: 0x1000d7940 |

### 2.6 活动考勤（realm=`[ActivityAttandanceNet shared].serverUrl`，`+[ActivityAttandanceNet …]`）

| 端点 | 动词 | 调用点/imp | 参数 |
|---|---|---|---|
| `/api/l/v6/kaoqin/items` | GET | requestItemsInfoSuccess:failure: 0x10003dc64 | tid, xh |
| `/api/l/v6/kaoqin/getset` | GET | requestConfigInfoSuccess:failure: 0x10003df74 | — |
| `/api/l/v6/kaoqin/getstatuslist` | GET | requestStudentListSuccess:failure: 0x10003e3a0 | — |
| `/api/l/v6/kaoqin/open` | POST | requstCheckWithType:location:stauts:Success:failure: 0x10003e620 | — |
| `/api/l/v6/kaoqin/manual` | POST | manualCommitWithDataArray:Success:failure: 0x10003e97c | itemsId, data[], planId, xh, tid, isSignOut |
| `/api/l/v6/kaoqin/getqr` | GET | requestQRCodeTokenSuccess:failure: 0x10003f1ac | isSignOut |
| `/api/l/v6/kaoqin/content` | GET/POST | requestTeacherDiaryData… 0x10003f4a0 / commitTeacherDiaryDataWithContent:… 0x10003f8fc | — |
| `/api/l/v6/kaoqin/my` | GET | requestSearchMyAttandanceSuccess:failure: 0x10003fc9c | — |
| `/api/l/v6/kaoqin/position` | GET/POST | requestTeacherLocation… 0x100040040 / commitTeacherLocationWithLocation:… 0x10003ed48 | — |
| `/api/l/v6/kaoqin/gps` | POST | GPSAttandanceWithLocation:teacherGPSStr:tid:Success:failure: 0x10004038c | itemsId, uid, xh, gps, tgps, tid, planId |
| `/api/l/v6/kaoqin/qr` | POST | QRCodeAttandanceWithtoken:tid:Success:failure: 0x10004077c | itemsId, uid, xh, token, tid, planId |
| `/api/l/v6/kaoqin/selfsignout` | POST | siginoutSuccess:failure: 0x100040a7c | itemsId, uid, xh, planId |
| `/api/l/v6/kaoqin/pic` | POST(multipart) | uploadAttandancePicWithType:saySome:imgArr:Success:failure: 0x100040df0 | itemsId, uid, xh, planId, type, ld, saySome, timestamp；image/png |
| `/api/l/v6/attendance/manualsubmit` | POST | `-[TEAttendanceCollectionViewModel uploadAttendanceListWithWeek:unUploadArr:]` 0x100014830 / sendAllUnUploadData 0x100014e98 → commitAttendance（见 2.7） | 通用提交体 |
| `/api/l/v6/attendance/qrsubmit` | POST | `-[STQRCodeVC attendanceRequestWithContent:]` 0x1000fc9d4 → commitAttendance（isQr=1） | 通用提交体 |
| `/api/l/v6/attendance/gpssubmit` | POST | `-[SDAttendanceMapVC uploadAttendanceInfo]` 0x10007d798 → commitAttendance | 通用提交体 |
| `/app/mySignList`、`/app/v2/myattendance` | H5 | `-[ActivitySignInOrOutVC uploadPic]` 0x100098244 | WebView URL=活动serverUrl+路径 |
| `/app/tochoujiang`、`/app/v2/mymanage`、`/app/signToGrant` | H5 | `-[ActivityAttandanceVC bubbleCellSelected:]` 0x1001f4440；`-[ActivityGuestVC_XJTY bubbleCellSelected:]` 0x1000f3064 | "%@%@" 拼接 |

### 2.7 教师端 ED 接口（realm=NSUserDefaults `serverEDUrl`）

通用提交器：`+[TEAttendanceNet commitAttendanceWithInterfaceName:courseId:teachingWeek:token:isQr:isManual:UpData:success:failure:]` @0x1001e06b8 → POST serverEDUrl+interfaceName，参数 courseId, teachingWeek, token, uid, operator, data[]（学生考勤 mj_JSONString），15s。

| 端点 | 动词 | 调用点/imp | 参数 |
|---|---|---|---|
| `/api/l/v6/courselist` | GET | `+[TEManageNet takeCourseDataSucces:failure:]` 0x10012f634 | tid, termId, schoolYear |
| `/api/l/v6/course` | GET | `+[TEAttendanceNet fetchCourseDetailWithServerURL:courseId:Success:failure:]` 0x1001dfdc8 | courseId |
| `/api/l/v6/attendance/attendancelist` | GET | `+[TEAttendanceNet takeAttendanceListWithSuccess:failure:]` 0x1001df14c | — |
| `/api/l/v6/attedance/confirm` | GET | `+[TEAttendanceNet fetchMakeSureOfAttendanceResultWithCourseID:week:success:failure:]` 0x1001df430 | courseId, week |
| `/api/l/v6/set` | GET | `+[TEAttendanceNet takeAttendanceConfigInfoWithSuccess:failure:]` 0x1001df668 | — |
| `/api/l/v6/attendance/qr` | GET | `+[TEAttendanceNet takeAttendanceQRCodeImageTokenAndSuccess:failure:]` 0x1001e0078 | — |
| `/api/l/v6/attendance/potionsubmit` | POST | `+[TEAttendanceNet commitTeacherLocationWithPosition:success:failure:]` 0x1001e01e8 | position |
| `/api/l/v6/attendance/open` | — | `+[TEAttendanceNet checkCanBeginAttendanceWithSuccess:failure:]` 0x1001e03b0 | — |
| `/api/l/v6/attendance/close` | — | `+[TEAttendanceNet endAttendanceSuccess:failure:]` 0x1001e0b94 | — |
| `/api/l/v6/teachingcalendar` | GET | `+[TEAttendanceNet takeDiaryDataWithSuccess:failure:]` 0x1001e0e9c | — |
| `/api/l/v6/teachingcalendar/submit` | POST | `+[TEAttendanceNet commitDiaryContent:success:failure:]` 0x1001e1184 | content |
| `/api/l/v6/course_times` (+/add/update/delete) | GET/POST | `+[TEAttendanceNet fetchCourseTimesWithCourseId:…]` 0x1001e1b48 / add 0x1001e1710 / update 0x1001e14c4 / delete 0x1001e192c | courseId, date, times |
| `/api/l/v6/teacherlist` | GET | `+[TETipsayNet takeAllTeacherListSuccess:failure:]` 0x100071228 | tid |
| `/api/l/v6/authorize/courselist` | GET | `+[TETipsayNet takeMyTipsayListSuccess:failure:]` 0x100071450 | tid, termId, schoolYear |
| `/api/l/v6/authorize/courselistto` | GET | `+[TETipsayNet takeMyAuthorizationListSuccess:failure:]` 0x1000719a0 | — |
| `/api/l/v6/authorize` | POST | `+[TETipsayNet authorizationClassWithOtherTeacherid:…]` 0x100071ef0；V2（+reason/type）0x100072104 | authorizedTid, courseId, teachingWeek |
| `/api/l/v6/authorize/course/type` | GET | `+[TETipsayNet fetchAuthorizationTypeSuccess:failure:]` 0x100072390 | — |
| `/api/l/v6/authorize/cancel` | POST | `+[TETipsayNet cancelAuthorizationWithCourseId:teachingWeek:…]` 0x100072638 | courseId, teachingWeek |
| `/api/l/v6/studentlist` | GET | `+[TEStudentNet takeStudentsInfoWithSuccess:failure:]` 0x10007c1f8 | courseId |
| `/api/l/v6/tempstudent/add` | POST | `+[TEStudentNet uploadTempStudentWithStudentModel:Success:failure:]` 0x10007c724 | uid, name, gender, courseId |
| `/api/l/v6/tempstudent/delete` | POST | `+[TEStudentNet deleteTempStudent:Success:failure:]` 0x10007ca0c | — |
| `/api/l/v6/pq/itemlist` | GET | `+[TEQualityNet takePQItemlistSuccess:failure:]` 0x10002c274 | — |
| `/api/l/v6/pq/resultlist` | GET | `+[TEQualityNet takePQResultlistItemModel:remark:…]` 0x10002c4cc | — |
| `/api/l/v6/pq/entry` | POST | `+[TEQualityNet upLoadPQResultWithUnUploadArr:itemId:…]` 0x10002c7a0 | uid, remark, termId, tid, courseId, itemId, operator, data[] |
| `/api/l/v6/special/itemlist` | GET | `+[TESpecialNet takeSpecialItemListSuccess:failure:]` 0x1000ee8c4 | — |
| `/api/l/v6/special/resultlist` | GET | `+[TESpecialNet takeSpecialResultsWithItemId:remark:itemModel:…]` 0x1000eeb0c | — |
| `/api/l/v6/special/entry` | POST | `+[TESpecialNet uploadSpecialResultWithUnUploadArr:itemId:…]` 0x1000eedc0 | data[] |
| `/api/l/v6/special/oneresults` | GET | `+[TESpecialNet NewTakeSpecialResultsWithInfoModel:…]` 0x1000ef4c0 | — |
| `/api/l/v6/special/oneentry` | POST | `+[TESpecialNet NewUploadSpecialResultWithUnUploadArr:]` 0x1000ef868 | data[] |
| `/api/l/v6/special/courselist` | GET | `+[TEManageGroupNet takeTeachGroupListWithTermModel:Success:failure:]` 0x10017abf8 | 学期模型字段 |
| `/api/l/v6/periodlist` | GET | `+[TEPhysicalNet takePeriodlistWithSuccess:failure:]` 0x1001b3bb4 | — |
| `/api/l/v6/course/testoptionlist` | GET | `+[TEPhysicalNet takePhysicalNetItemListWithServerUrl:Success:failure:]` 0x1001b3d24 | — |
| `/api/l/v6/course/resultlist` | GET | `+[TEPhysicalNet takePhysicalResultsWithServerUrl:PeriodId:ItemId:…]` 0x1001b3e68 | periodId, itemId |
| `/api/l/v6/course/saveresult` | POST | `+[TEPhysicalNet uploadPhysicalScoreWithPeriodModel:withItemId:…]` 0x1001b40b8 | courseId, itemId, periodId, data[] |
| `/api/l/v6/other/item_list` | GET | `+[TEOtherItemNet fetchOtherItemListSuccess:failure:]` 0x1001d1964 | — |
| `/api/l/v6/other/score_list` | GET | `+[TEOtherItemNet fetchScoreWithItem:remark:…]` 0x1001d1bac | page, courseId, itemId, remark |
| `/api/l/v6/other/score_entry` | POST | 字符串存在，无 ADRL 调用点（见 §6） | — |
| `/api/l/v6/group/submit` | POST | `+[TEPacketNet uploadPacketMSWithSuccess:failure:]` 0x100160498 | uid, examGroupId, examGroupOrder, groupId, groupOrder, otherGroupId, otherGroupOrder, courseId, data[] |
| `/api/l/v6/sportsTest/entry` | — | `-[PhysicalTestViewModel checkCanInputRequestWithUid:]` 0x1001de208 | uid |
| `/api/l/v6/sportsTest/getStudentList` | — | `-[PhysicalTestViewModel dimSearchRequest:]` 0x1001de5e0 | 关键字 |
| `/api/l/v6/student/courselist` | GET | `+[SDCourseNet takeSDCourseSuccess:failure:]` 0x1001fee04 | uid, termId, schoolYear |
| `/api/l/v6/attendance/potion` | GET | `+[SDCourseNet takePositionSuccess:failure:]` 0x1001ff12c | — |
| `/api/l/v6/student/attendancelist` | GET | `+[SDCourseNet takeSDAttendanceRecordsSuccess:failure:]` 0x1001ff374 | — |
| `/api/l/v6/student/results/v1` | GET | `+[SDCourseNet takeSDScoreWithSuccess:failure:]` 0x1001ff61c | uid, courseId |
| `/api/l/v6/weixiao/userinfo` | — | `-[PhysicalTestQRCodeVC disposeCompletWithQRCodeNormalModel:QRCodeType:]` 0x1000ccf30 | 微校扫码 |

### 2.8 H5 WebView 页面（URL=serverUrl+path(+"?courseId=&uid=")，经 WKWebView 打开，配 §2.4 token 接口）

`/api/l/v6.1/termSportTotal/history`（`-[SPHomeVC chooseFunctionWithType:]`、`-[HomeFunSearchVC toWebRecord]` 0x1000c6c80）；`/api/l/v6/web/student/results`（`-[HomeFunSearchVC fetchStResult]` 0x1000c784c、`-[SDCourseFunctionView collectionView:didSelectItemAtIndexPath:]` 0x1000f2530）；`/api/l/v6/classscore`（`-[HomeFunSearchVC pushToTEScore]` 0x1000c7c8c）；`/api/l/v6/resultByCourseTeacher`、`/api/l/v6/sportsResults`、`/api/l/v6/prescription`、`/api/l/v6/classscore`（教师课堂首页 `-[TEClassHomePageVC tableView:didSelectRowAtIndexPath:]` 经字符串表 off_1015E02A0）；`/api/l/v6/studentdetail`（`-[TEStudentVC collectionView:didSelectItemAtIndexPath:]` 0x1001b1264）。隐私页：http://tyapp.chingo.cn/cgapp/h5Model/detail/19（`-[LoginVC showPrivacyInfo]`、`-[PersonalVC tableView:didSelectRowAtIndexPath:]`）；反馈记录页见 §2.1；ZJU：http://www.tyys.zju.edu.cn/ptm。

### 2.9 第三方 SDK 域（非 chingo，仅枚举）

高德 AMap（restsdk.amap.com/v3|v4、logs.amap.com、adiu.amap.com、mpsapi.amap.com、cgicol/apsctl.amap.com）、Bugly（ios.bugly.qq.com/rqd/sync 等）、友盟 Umeng（ulogs/errnewlog/utoken.umeng.com 等）、微信开放平台（open.weixin.qq.com）、TestFlight。

---

## 3. jsonsports 载荷（savesports / prejudgment / sportMinute/save 共用）

构造：`+[NetTool getSportDataStr:]` 0x1000ff1c4 + `+[NetTool getParStr:isHavePhoto:]` 0x1000ff0f8 → AES(`SecurityUtil encryptAESDataWithKey:withKey:` 0x1001ee314, key=authModel.secret 前 16 字符，不足用 "1234567890asdfgh") → Base64 → 参数名 `jsonsports`。有照片时外层追加 `"sportImages":[…]`、`"coordinate":…`。

JSON 字段（取自 `+[NetTool getSportDataStr:]` 内嵌格式串，stru_101633E50 附近）：
```
"xh","sportId","currentDate","calorie","odometer","avgSpeed","activeTime","beganPoint","endPoint","isValid","planRouteName","modementMode"(movementMode 原样拼写),"routePolylineBh","endTime","beginTime","routeId","phoneVersion","alreadyPassPoint","name","stepCount","isValidReason","pace","avgPace","lastOdometerTime","minuteSpeed","maxSpeedPerHour","minSpeedPerHour","stepMinute","alreadyPassPointResult","needPassPointCount","virtualGps"
```
- `phoneVersion` = `"%@,%@,%@|%@"` = uname().machine(逗号→点，如 iPhone14.2) , iOS系统版本(%.1f) , imei(GlobalActiveManger.share.imei @0x100091168) | App版本(CFBundleShortVersionString)。
- `alreadyPassPointResult` 由 authInfos 解析 "pointId:result;…" 拼接。
- 传感器上传源：FMDB `featchSensorWithSportId:`（"[…]"包裹）；zip 版先 gzip→Base64→写 "%@.txt"→multipart。

---

## 4. 请求头构造（全部证据在 `BaseNetTool`/`NameTool`/`SignUtil`）

### 4.1 需登录（`setHeadersWithAPiStr:withParams:withSerializer:withSecret:withtToken:` @0x100070894；`…withRequst:…` @0x100070af4 同构，作用于 NSMutableURLRequest）
| Header | 值来源 |
|---|---|
| `sign` | `+[SignUtil signWithParams:withApiStr:withSecret:]` 0x1001f2dfc：筛空+字典序拼接+`"%@?%@"`(api?params)→原生 C++ sub_100BB7B4C（secret 参与）→结果按 `\|` 切分数组，取前两段（加密细节另 agent） |
| `timestamp` | 当前时间戳字符串 |
| `User-Agent` | `+[NSString getAgent]` = `"%@/%@(Linux;iPhone %@;iPhone %@)"`（appName/appVer, 设备型号, iOS 版本） |
| `app-key` | 常量 `azk3t4jrcfm5772t` |
| `cgAuthorization` | authModel.token |
| `imei` | `GlobalActiveManger share imei`（@0x100091168） |
| `v1` | `+[NameTool getMyNickName:]` 0x100119c48 = md5( NSUserDefaults "HEADER_V1_KEY"；apiStr=="/api/l/v6.1/savesports" 时特殊；否则 md5(时间戳) ) |
| `client` | `+[NameTool getMyFullName:]` 0x100119cf8 = AES+Base64( ClientInfoModel{s(dyld __RESTRICT 标志), root(越狱检测: Cydia.app//private/var/lib/apt//private/var/lib/cydia//private/var/stash), t(时间戳), heap="0", b(bundle 匹配 huake/hkty/xajd/zdty/chingoTest/xgdty/bjwgyty)} mj_JSONString, key=secret[:16] ) |
| Cookie | App 不手工设置 Cookie（AFNetworking/NSURLSession 默认 cookie 处理；sessionid 仅作为 checklogin 的请求参数） |

### 4.2 无 token（`setHeadersWithoutToken:withParams:withSerializer:withSecret:` @0x100070d54）
- 白名单接口（weather/h5model/list/school/school/detail/getRoute/feedback/version/feedback/list/phoneset/h5model/detail）：secret=`6d3121b650e42855976d0f70dd2048e4`、app-key=`cgsoft`。
- 其余无 token 接口：secret=`262b6c001ea05beceb9d560be1dbf14f`、app-key=`azk3t4jrcfm5772t`。
- 设头：sign(=md5(`"%@%@%@%@ %@"` 排序参数+secret)), app-key, imei, User-Agent, timestamp, v1。（无 cgAuthorization、无 client）
- ED/活动服务器 GET 签名变体：`+[NetTool getRequstGetStr:interfaceName:withRealmStr:]` 0x1000feef4 → `"%@%@?app_key=cgsoft&timestamp=%@&%@&sign=%@"`（md5，secret 同 6d31…）；POST 变体 `postRequstGetPara:interfaceName:` 0x1000fed1c（params 注入 sign/timestamp/app_key=cgsoft）。

---

## 5. 证据片段（IDA asm 摘录，行号=ida/CGTY.asm）

1. savesports（L446930 附近，函数头 L446747）：
```
ADRL X5, cfstr_ApiLV7Savespor ; "/api/l/v7/savesports"
MOV W8, #0x42700000 ; 60.0s
BL _objc_msgSend$postWithRealmNameStr_parameters_withTimeoutInterval_isUseHttps_apiStr_success_failure_
```
前置：`cfstr_1234567890asdf ; "1234567890asdfgh"`、`encryptAESDataWithKey_withKey_`、`encodeBase64Data_`、`cfstr_Jsonsports ; "jsonsports"`。
2. 传感器 zip（L447566 起）：`gzipCompress_`→`encodeBase64Data_`→`"%@.txt"`→`setMimeType:` `"image/txt"`→`cfstr_Sensorzipfile ; "sensorZipFile"`→`uploadWithRealmNameStr_…`，`MOV W8,#0x42700000`。
3. token 刷新（L91203 起）：`cfstr_Serverurl`+`"/api/l/v6/issue"`+`"%@%@?"`→`setHeadersWithAPiStr_…`→`POST_parameters_headers_progress_success_failure_`，`FMOV D0,#15.0`。
4. header（L145586 起）：依次 `setValue:forHTTPHeaderField:` sign / timestamp / User-Agent / app-key(azk3t4jrcfm5772t) / cgAuthorization / imei / v1(NameTool getMyNickName:) / client(NameTool getMyFullName:)。
5. jsonsports 格式串（L346470 附近）：`"xh":"%@","sportId":"%@",…,"phoneVersion":"%@",…,"virtualGps":"%i"`。
6. 登录（L425467 起）：username/password/randomCode/provinceCode → `/api/f/v6/login`；响应 token 按 `"."` 切 3 段 setToken/setSecret/setTimestamp。
7. 双服务器：`-[HomeContentView collectionView:didSelectItemAtIndexPath:]`（L81307 附近）`"JXGL-JS"`→`setObject:forKey:"serverEDUrl"`；`LoginSaveMSModelTool saveSchoolMSModel:`（L454889 起）→ `"serverUrl"`。

---

## 6. 未完成 / 待验证清单

1. `/api/v2/phoneset`：字符串与无 token 白名单均含它，但 ADRL 调用点未定位（可能仅由服务器配置下发使用或死代码）。
2. `/api/l/v6.1/savesports`：仅被 NameTool 用于头部分支比较，未见直接请求调用点 —— 疑似 v6.1 上传通道已由 v7(/api/l/v7/savesports) 取代，残留字符串。
3. `/api/l/v6/other/score_entry`、`/api/l/v6/prescription`、`/api/l/v6/resultByCourseTeacher`、`/api/l/v6/sportsResults`、`/api/l/v6/classscore`：仅出现在数据表 off_1015E02A0（TEClassHomePageVC WebView 跳转表），无 HTTP 请求构造点（WebView 承载）。
4. `+[NSString getAgent]` 的 imp 地址未从 clsmap 提取（函数位于 asm L139986；fnindex 有、imp 值漏抓）。
5. TEScoreNet uploadResultWithUnUploadArr:（0x1000bd6b4）的 apiStr 未在摘录中出现（由 itemModel 动态提供，疑 special/entry 家族），未逐一展开。
6. getNameH(sensorFile)/uploadInfoName(uploadpic) 的 timeout 寄存器值（W8）未回溯确认；同类上传均为 60s，推测一致。
7. `HomeNet addAlertCountSuccess:`(only_once)、`TEAttendanceNet checkCanBeginAttendance:`(open)/`endAttendance:`(close)、`requstCheckWithType:`(open) 的 GET/POST 归类按同族推断，未逐条看动词。
8. 各端点响应模型字段（除 savesports/issue/login/getRoute 外）未展开；jsonsports 加密细节（AES 模式/IV、sign 的原生 C++ 实现 sub_100BB7B4C）按分工留给加密专项 agent。
9. 微信/高德/友盟/Bugly SDK 内部端点未逐一归属调用类（非本任务重点）。
