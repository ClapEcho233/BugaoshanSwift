# 二课（CCYL）签到签退机制逆向研究

> 来源：对 `dekt.scu.edu.cn/ccylmp` H5 前端（uni-app Vue2，webpack 分包）的静态逆向 + 未认证实测。
> 目的：为「报名后自动签到签退」功能提供事实依据。日期：2025-09。

## 1. 三条链接的本质

| 链接 | 本质 |
|---|---|
| `…/ccylmp/pages/main/index/signing?id=<id>&type=in&state=1` | 签到二维码内容（H5 签到页） |
| `…/ccylmp/pages/main/index/signing?id=<id>&type=out&state=1` | 签退二维码内容（同一页面，type 区分） |
| `…/ccylmp/pages/main/activity/activity-detail?id=<id>` | 活动详情 H5 页（普通页面） |

关键结论：

- **二维码是静态 URL**：由组织方「签到二维码」页（chunk `pages-main-activity-qr-code`）用 qrcode canvas 生成，
  文本即 `HOST替换ccyl-api为ccylmp + /pages/main/index/signing?id=<activityId>&type=in|out&state=1`。
  **无 nonce、无时效签名、无场次概念**——同一个二维码整场活动通用，有效性完全由服务端时间窗把关。
- `id` = 活动 ID（`activityId`，与 `get-detail`/`sign-up-act` 同一 ID 空间）。
- `state=1` 的唯一作用：H5 `getUserInfo` 中 `token && "1" != state` 才跳过登录——即带 `state=1`
  时强制重新走 OAuth。对原生实现无意义。
- 签到页 `onLoad` 只使用 `params.id` 和 `params.type`，不读取其他参数。

## 2. H5 前端签到流程（signing chunk 完整还原）

```
onLoad(params)
 ├─ title = type=="in" ? "签到" : "签退"
 ├─ doGetLocation()
 │   ├─ uni.showLoading("定位中...")
 │   ├─ $utils.getLocation(cb)          // 原生地图 SDK，gcj02 坐标系
 │   └─ cb(location) → hasLocation=true → doSign(location)
 └─ $wxLogin.getUserInfo(...)           // 并行确保登录（H5: WFW OAuth）
```

```
doSign(location):
  url  = type=="in" ? SignIn : SignOut
  body = { id: params.id,               // 活动 ID
           lon: location.longitude,     // 数字，gcj02
           lat: location.latitude }     // 数字，gcj02
  $request(url, body, onSuccess, onFail)
  // code==0 → 成功页；code!=0 → 失败页显示 msg；401 → reLaunch 重新登录
```

签退成功后的 `goIndex` 弹「立即对该活动作出评价?」→ 跳 evaluation 页（可选，不影响签退结果）。

**前端不做任何时间窗/距离/重复校验**——全部依赖服务端。

## 3. API 契约

请求封装（bc61 模块 `doRequet`）：`uni.request` POST JSON，header 仅
`{token: <登录返回的 token>}`；信封 `{code, msg}`：`0`=成功、`401`=未认证、其他=业务失败。
与现有 `CcylService`（Swift）的 base headers / 信封 / 401 处理**完全一致**，直接复用。

| 端点 | 方法 | Body | 说明 |
|---|---|---|---|
| `/app/activity/sign-in-act` | POST | `{"id":"<activityId>","lon":<num>,"lat":<num>}` | 签到 |
| `/app/activity/sign-out-act` | POST | `{"id":"<activityId>","lon":<num>,"lat":<num>}` | 签退 |

- 实测（无 token）：HTTP 200 + `{"msg":"token不能为空","code":401}`——即「HTTP 200 + 业务 code 401」
  的既有过期语义，`CcylApiService.run` 的 recoverExpiredSession 重试逻辑可直接覆盖。
- `lon/lat` 为**普通明文数字，无签名无加密**。

## 4. 服务端可校验的数据基础（前端数据模型推断）

活动创建（add-activity chunk）：组织方经 `uni.chooseLocation({type:"gcj02"})` 选点，
提交 `activityAddress / activityLon / activityLat`；开关 `isSignIn / isSignOut`（"1"/"0"）。

`list-mine` / `get-detail` 返回的活动对象（现有 `CyclActivity` 模型已逐字段解析）包含：
`startTime / endTime / enrollStartTime / enrollEndTime / isSignIn / isSignOut / activityLon / activityLat /
quota / status / doing`。

推断的服务端校验（前端无从确认具体阈值）：

1. **已报名**：签到者须有 `sign-up-act` 记录（QR 面向已报名参与者）。
2. **时间窗**：签到在 `startTime` 附近开放、签退在活动进行中/结束后开放（QR 是静态的，只能靠时间区分）。
3. **距离**：服务端存有活动 gcj02 坐标，提交坐标明文可比对。**由于提交值无任何防伪，
   直接提交 `activityLon/activityLat`（`list-mine` 即可拿到）可确定性通过任何距离校验**。
4. 重复签到/签退的返回形态未知（预计 `code!=0` + msg 如「已签到」），需真机联调确认。

## 5. H5 登录链路（参考，原生不必复刻）

`state=1` 强制登录时：跳 `wfw.scu.edu.cn/uc/api/oauth/index?state=123&redirect=<本页URL>&appid=200200424102227986`
→ 回调带 `code` → `POST /app/auth/loginByUc {"code"}` → 存 token。
iOS 端已有 `CcylAuth`（sp_logged → loginByUc）等价实现。

## 6. 自动签到签退实现方案（建议）

### 数据流

```
list-mine（轮询/刷新）
  → 过滤: isSignIn=="1" 且 startTime <= now 且 未签到  → sign-in-act(id, activityLon, activityLat)
  → 过滤: isSignOut=="1" 且 endTime   <= now 且 已签到未签退 → sign-out-act(id, activityLon, activityLat)
  → 本地持久化每活动签到/签退状态（防重放；服务端幂等性未知，宁缺勿重）
```

- **坐标策略**：默认直接用活动自身坐标（稳定、必过距离校验）；可选「优先设备定位，异常回退活动坐标」。
  注意坐标系为 gcj02（若用 CoreLocation 的 WGS84 需转换，或干脆不用设备定位）。
- **token 过期**：走 `CcylApiService.run` 既有单次恢复重试。
- **失败重试**：指数退避轮询（如 startTime 前后 ±15min 窗口内每 1–5min 尝试），msg 区分
  「已签到」类终态（停止重试）与临时失败（继续）。

### iOS 触发时机（系统限制，需组合）

| 场景 | 手段 |
|---|---|
| App 前台 | 打开/定时器到期即扫描执行 |
| App 后台 | BGAppRefreshTask 尽力而为（不保证整点） |
| 兜底 | 本地通知（startTime/endTime 提醒）；用户点开 App 后前台任务立即补签 |

签到窗开启后服务端长期接受签到（QR 静态），因此「晚补」通常可行；「早签」大概率被服务端拒绝，
不必抢在 startTime 之前重试过猛。

### 代码落点

1. `CcylService`：+`signInActivity(token:activityId:lon:lat:)` / `signOutActivity(...)`（照抄
   `signUpActivity` 模式，body 为 `["id":…, "lon":…, "lat":…]`，lon/lat 用 Double）。
2. `CcylApiService`：+同名包装（`run` 重试封装内）。
3. 新增 `CcylAutoSignScheduler`（可放 `Features/Campus/Ccyl/`）：状态持久化 + 轮询 + 前台触发。
4. UI：我的活动 Tab 加自动签开关与状态徽标。
5. 测试：`StubURLProtocol` 打桩信封（0 / 401 / 业务失败 / 已签到类 msg）。

## 7. 实现状态（2025-09 已落地）

| 层 | 文件 | 内容 |
|---|---|---|
| 服务 | `Features/Campus/Ccyl/CcylApiService.swift` | `CcylService.signInActivity/signOutActivity`（body {id,lon,lat}）+ `CcylApiService` 包装（token 过期重试）+ `transportOverride` 测试注入点 |
| 调度 | `Features/Campus/Ccyl/CcylAutoSign.swift` | `CcylAutoSignPlanner`（纯决策：时间窗/开关/去重/节流/坐标校验）+ `CcylAutoSignManager`（前台 60s 轮询 + 单飞执行 + UserDefaults 持久化 + "已签到"类终态识别） |
| UI | `CcylPages.swift` | 我参与的活动 Tab：自动签开关/摘要/立即检查 + 卡片已签到/已签退/失败徽标 |
| DI | `AppEnvironment` | `ccylAutoSign` 随 bootstrap 恢复轮询；存储键 `ccyl_auto_sign_enabled/records` |
| 测试 | `BugaoshanSwiftTests/CcylSigningTests.swift` | 14 例：请求形状（lon/lat 为 JSON number）/信封/时间解析/决策器全分支/终态文案/记录编解码 |

策略常量：签到窗 [startTime, endTime]、签退窗 [endTime, endTime+6h]、重试间隔 90s、轮询 60s。
坐标策略：活动自身 activityLon/Lat（明文提交必过距离校验）；坐标缺失则跳过该活动。

## 8. 已真机确认项（2026-09-27 模拟器实测）

- [x] 请求格式正确：服务端返回业务响应而非参数错误，伪造坐标被接受（距离校验不拦或按活动坐标判定通过）
- [x] **时间窗存在**：已结束活动签到 → `msg="当前时间不能签到!"`（HTTP 200 + code≠0）
- [x] **签到→签退顺序依赖**：未签到直接签退 → `msg="签到后才能签退!"`
- [x] 重复签到文案仍未知（需活动进行中实测）

## 9. 其他待确认项

- [ ] 重复签到的确切响应（msg 文案与 code）——决定重试终止条件。
- [ ] 签到/签退时间窗的准确边界（是否允许 startTime 前签到、endTime 后多久仍可签退）。
- [ ] `lon/lat` 是否必填、能否传 0（若服务端不校验则可简化，但仍建议传活动坐标）。
- [ ] 未报名直接签到的响应形态（确认前置校验存在）。
