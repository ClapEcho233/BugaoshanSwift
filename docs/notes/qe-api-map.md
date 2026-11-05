# 综测（综合素质测评）API 与认证对照 — qe-api-map.md

> 逆向来源：云上川大 App 抓包（2026-09-28-204709.har + 综测流程分析.md）+
> 综测 H5 SPA 静态资源分析（xsc.scu.edu.cn/QEPhone/Phone/ webpack chunks）+
> 真机链路实测（2026-09-28，模拟器已登录态验证全链路打通）。
> 本文件为综测功能的单一事实来源；实现见 `Core/Auth/XscQeAuth.swift`、`Features/Campus/Qe/`。
> 守护服务器的综测提醒另有一份 Go 移植（`server/internal/qe`：SSO 首选入口 + 活动列表/详情 + 自动报名用的 `SaveApplyActivity`，见 `docs/guardian-notify.md`），改动端点或字段时两侧同步。

## 1. 认证链路（L2 `XscQeAuth`，已实测打通）

```
ScuAuth(L3) ──Bearer + 桌面UA──▶ id.scu.edu.cn/enduser/sp/sso/scdxplugin_jwt67
                                 ?enterpriseId=scdx&target_url=index
    └─ 303（插件自动签发 RS256 id_token，aud=scdxplugin_jwt67，一次性 10min）
         ▶ xsc.scu.edu.cn/QEPhone/PhoneAPI/AppLogin/StuIndex?id_token=…
              └─ 200 HTML: sessionStorage.setItem('token','…') / ('refresh_token','…')
```

- **入口**：与 zhjw 的 `scdxplugin_jwt23` 完全同族（sp/sso 插件入口）；云上川大 App
  走的是另一条加密门户链（`portal/sso/go_2bed3***?appId=1917`，token+sign 均由
  建行后端生成），我们无需解密——sp/sso 直连即可。
- **★ UA 绑定（关键坑）**：IDaaS token 与**签发时的 User-Agent 绑定**。
  必须全程用与 ScuAuth 登录一致的桌面 Edge UA（`Constants.userAgent`）；
  用移动端 UA 会报 401 `{code:827, "Invalid token, browser mismatch [...]"}`。
  xsc 的 PhoneAPI/StuIndex 路径对桌面 UA 不拦截（仅 `/QEPhone/` 根路径 WAF 拦）。
- **综测 token**：非 JWT 不透明串（~470 字符），PhoneAPI 全程 `Authorization: Bearer`，
  无 Cookie、无签名。过期（HTTP 401）→ 清 token 重走 SSO（`recoverExpiredSession`）。
- **refresh_token**：H5 未见使用端点（401 直接重登），仅留存。
- **兑底入口**：`portal/sso/go_{uuid}?access_token=`（Web 登录页 JS 逆向形态，
  无需 sign/stID）作为第二候选保留。
- **持久化**：Keychain `qe_session_v1` = `{token, refreshToken, scuPrincipal}`，
  principal 不一致不恢复（对齐 CcylAuth）。

## 2. PhoneAPI 端点（Base `https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api`）

### 首页与活动

| 端点 | 方法/参数 | 说明 |
|---|---|---|
| `StudentJudge2/GetIndex` | GET | 五育统计 `FiveEduColumn[{TypeName,TypeId,OverNum,GetScore,JLScore}]`、`StuInfo`、`KSScore`（课程成绩）、`IsReportConfirm`（**true = 待确认**，确认后 false；H5 首页 `1==IsReportConfirm` 时弹「请确认我的评价报告！」） |
| `StudentJudge2/GetActivityPageList` | GET query: status(**1 可参与 / 2 已参与**，H5 chunk 82 页签；2 = 本人已报名的全部活动), typeId(0001德…0005劳/空全部), pageIndex, yearTime, publishUnitNo, actionType, activityLevel, activityName, cyStatus, ddType | 响应含筛选字典 YearTime/ActionType/ActivityLevel/CYStatus + `PageData{CurrentPage,TotalPages,TotalItems,ItemsPerPage,Items[]}`；Item 关键字段：Id, ActionName, ActionTime, BMTime, ActionField, ActionType(大类), TypeName(具体), ActionLevel, SignStatus(1已报名), QDStatus/QTStatus(1已签), IsQD/IsQT(需签) |
| `StudentJudge2/GetActivityDetail?id=` | GET | `Data{...同上+ LimitNum名额, QDTime/QTTime, QDTypeName, QDMemo, CollegeNoLimit, SpecialtyNameLimit}` + `ActionRole[]`（可选参与角色 {text,value}）+ `ActionRoleIndex`（H5 默认选中项，实测 0）；注意详情的活动时间键是 `ActivityTime`，列表是 `ActionTime` |
| `StudentJudge2/SaveApplyActivity` | POST **form**: ActionId, UserRole(可选) | `{errcode, errmsg}` |
| `StudentJudge2/CancelApply?id=` | GET | 同上 |

### 签到/签退

| 端点 | 方法/参数 | 说明 |
|---|---|---|
| `StudentJudge/GetSignInActivityList?pageIndex=` | GET | 分页信封直接在根上；Item：Id, ActionName, ActionType, ActionTime, ActionField, QDTypeName, FZR, **IsSIgn**(0不在时间/1可签/2已签到/3已签退), QDType |
| `StudentJudge/GetSignInActivityInfo?Id=&QDType=` | GET | 响应体本身即 Info 对象（H5 `Info = n.data`；提交时**原样回传**再补用户输入）：Id, ActionName, QDTypeName, QDMemo, QDTime/QTTime, ServiceUploadUrl, FileList[{Address}], QDParam, Content, Lat/Lng/SignPlcae（注意服务端拼写 SignPlcae） |
| `StudentJudge/SaveStuActivitySgin` | POST **form**: `$qs.stringify({model: Info})` → **qs 方括号嵌套表单** `model[Id]=…&model[FileList][0][Address]=…`（null 记空值、空数组省略，见 `QsFormEncoding`）。**不是** `model=<Info JSON 字符串>`——那样服务端绑定不到 Id，回 errmsg「没有活动信息」（2026-10-16 拍照签到实测踩坑） | `{errcode, errmsg}`（注意端点名 Sgin 是服务端拼写错误） |
| `StudentJudge/GetActivityLocation` | POST form: Id, lng, lat | 位置签到前服务端反查：`{errcode, data:{lat,lng,addr}}` 规范化签到地址 |
| 照片/附件上传 | POST `Info.ServiceUploadUrl`（App 按绝对 URL 直接请求）form: bytes=data:URL(base64), t=s, cf=ActionSign | `{et:1, data:"路径|..."}` → 路径 append 进 FileList |

**QDType 语义**（来自 H5 goSubmit 校验逻辑）：
`1` 验证码（QDParam）；`3`/`5` 照片（FileList）；`4` 附件（FileList）；
`5`/`6`/`8` 位置（SignPlcae；5 = 照片+位置）；其余（2/7 等）扫码（Content）。

### 综合素质评价报告

| 端点 | 方法/参数 | 说明 |
|---|---|---|
| `StudentJudge2/GetEvaluationReportPage` | GET | 报告确认页：`OrderConfig{OrderName,YearTime,JudgeJc,StatusName(未确认),BETime,Tip,Remark}` + `StudentInfo{Name,StudentId,CollegeName,SpecialtyName,ClassName}` + `JudgeScore{SumScore,StudyScore,TypeScore1~5(德~劳),StudyPercent,*RankBL,StatusName}` + 根级 `StudyLastScore`（学业折算式「88.74×80.00%=70.99」）+ `ActionTypeList[{TypeId,TypeName,LastScore(计分式),AddActionList/SubActionList[{ActiveThing,ProjectName,YearTime,StuScore}]}]` + `KSScore[]` |
| `StudentJudge2/SaveReportConfirm` | GET（无参数，H5 chunk 57 同形） | 确认提交 `{errcode, errmsg}`，errcode 0 成功 |
| `StudentJudge2/GetEvaluationReportList?yearTime=` | GET | 学年列表：YearTime 字典 + **`PageData` 直接是条目数组**（非分页信封）：Id, YearTime, StudyScore, TypeScore1~5(德~劳), SumScore, SumClassRank(「3/11」), SumSpecialtyRank |
| `StudentJudge2/GetEvaluationReport?Id=&typeId=` | GET | typeId：`2`=专业学习，`0001`~`0005`=五育；响应：TitleName（「德育成绩排名(前5%)」）, ClassName, FiveEduActionAllScore（**数字**，活动分合计，学业页签无）, FiveEduActionScore[{ActionThing,Credit,ProjectName,YearTerm,TypeName}], KSScore[]（学业页签） |

**实测字段坑（2026-09-28 真实响应核对）**：

- `KSScore[]`：`Score` 在首页/确认页为空，成绩在 `ZKScore`（正考）/ `BKScore`（补考）/ `HKScore`（缓考）；报告详情页 `Score` 有值。另有 `Credit`、`CourseTypeName`、`GradePoint`。
- 所有筛选字典（YearTime/ActivityLevel/…）首项为 `{text:"",value:""}` 的「全部」占位，解析时过滤。
- **`GetEvaluationReport` 服务端慢**：单次 2.3~4.2s（与响应体大小无关，435B 也要 2s+；同 host 其他端点 0.1~0.5s，
  token 已缓存、鉴权 0ms）。6 个页签并发请求可重叠，约 5.5s 全部返回 → 详情页进页即并行预取全部页签，
  结果进 `QeReportDetailCache`（内存，登出清空）。
- **确认状态看 `JudgeScore.StatusName`**（"0" 未确认 → H5 才显示确认按钮；"1" 已确认）。
  `OrderConfig.StatusName` 是批次级文案，本人确认后仍为「未确认」，不能用来判断（2026-09-28 实测确认前后对比）。
- `*RankBL` 与 TitleName 中的百分比实测恒为 5，与真实名次（如 3/11）不符，语义不明，UI 不展示。
- 首页 `FiveEduColumn`（OverNum/GetScore/JLScore，「6 次」）与实际不符（如本学年团日已签到仍显示已获得 0），**UI 不再使用**。
  五育活动数改为自算：拉全部 `status=2` 已参与活动，`SignStatus=1` 且（`IsQD≠1` 或 `QDStatus=1`）且（`IsQT≠1` 或 `QTStatus=1`）
  计入；`ActionType` 首字映射五育，`YearTime` 取「XXXX-XXXX学年」分组（`QeFiveEduTally`）。列表 `Score` 实测恒为空，无直接「已计入」字段。

## 3. UI 结构（Features/Campus/Qe）

- `QePage`：登录门 → GetIndex + GetEvaluationReportList 并行 → 「报告待确认」入口（`IsReportConfirm == false`）
  + 最新学年报告概览（综合/学业/排名 + 五育分）+ 自算五育活动数（按学年切换，点入已参与列表）+ 入口（活动报名 / 签到签退 / 历年报告）。
- `QeActivitiesPage` → `QeActivityDetailPage`（报名/取消报名/参与角色）。
- `QeSignInListPage` → `QeSignPage`（按 QDType 分形态：验证码/拍照+相册/附件/定位+服务端反查/扫码内容）。
- `QeReportPage` → `QeReportDetailPage`（学业+五育页签）；`QeReportConfirmPage` 确认。

## 4. 与 H5 的差异（有意为之）

- 扫码签到：H5 调原生扫码；iOS 侧暂为手动输入二维码内容（SCU 活动实际签到方式以
  拍照/位置/验证码为主）。
- 照片上传体：H5 是 FormData(bytes=dataURL)，代码里写了 urlencoded 头，但 axios 遇到 FormData 会删掉
  Content-Type，实际发的是 multipart。iOS 侧按 urlencoded 表单（bytes/t/cf 同字段）发送，2026-10-16 实测
  上传返回 et=1 与文件地址（之后提交失败是签到提交的编码问题，与上传无关）。
- refresh_token 不使用（与 H5 行为一致）。
