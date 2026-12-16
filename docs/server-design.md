# 服务端（Guardian）设计方案

> 状态：**M0–M3 已完成并部署验证**（2026-02）。
>
> **定位（用户拍板）**：非官方服务。App 不预置任何服务器地址——电费守护是**自建增强功能**，
> 用户跑一条 `setup.sh` 自行部署（密钥自动生成）获得：云端定时轮询（默认 1h）、低额推送、不缺天的趋势。
> 未自建的用户 App 行为与原版完全一致。
>
> **单用户模式**：一台服务器只服务一个客户端（部署者本人）。无注册/邀请/多用户体系；
> **2026-10-17 后端认证更新**：`GUARDIAN_STUDENT_ID` 指定学号，首次验证统一认证密码后按设备协商密钥；同学号多设备各自持有独立凭证。客户端已同步适配，旧静态令牌客户端不兼容。协议见 [设备认证协议](guardian-auth.md)。
> M0–M3 时间线：双环境实测（VPS 出口无 483）、服务端全链路真实账号冒烟、
> App 端同步/策略/设置页（240 项单测全绿）、部署物/备份/监控/审计就绪。
> 范围：定时电费查询（10 分钟一轮）+ 低额推送；多用户 ≤5；暂不做选课。
> 客户端配套改动见第 6 节；认证移植的权威参照是 Swift 版 `Core/Auth`、`Core/Crypto`、`Core/Networking` 与 Flutter 版 `docs/architecture/authentication.md` 的 16 条不变量。
>
> **2026-10-22 通知改为 Bark**：APNs 推送（下文图中的 APNs、`devices` 表与 `POST /v1/devices/apns`）已删除，全部提醒经用户自己的 Bark 推送，并新增上课提醒、综测新活动与签到签退提醒。设计与接口见 [守护通知](guardian-notify.md)。
>
> **2026-10-16 扩展**：同一 Guardian 进程增加创高守护后端，使用独立创高账号，支持手动与定时校园跑模拟，定时默认关闭。接口、持久化状态与恢复规则见 [创高守护后端](chingao-guardian.md)，iOS 端入口为「校园 → 学业 → 校园跑」。本页原有章节描述电费守护。

## 1. 总体形态

```
┌─ iOS App ────────────┐        ┌─ VPS (Docker Compose) ──────────────┐
│ 电费页当前查询(冗余)   │ HTTPS  │ guardian (Go)                       │
│ 同步云端样本→GRDB     │◄──────►│  ├─ ScuAuth+payapp链(Go移植)         │
│ 设置页:守护登录/状态   │  APNs  │  ├─ 10min调度器/低额告警             │
└──────────────────────┘◄───────┤  ├─ SQLite                           │
                                │  └─ APNs 推送(p8)                    │
                                │ ocr-sidecar (Python FastAPI+ddddocr) │
                                │ HTTP API (:1896)                     │
                                └──────────────────────────────────────┘
```

- 历史与图表**只来自云端样本**（图表直接画所选范围内全部采样，不做日聚合，
  日内用电与充值时刻可见；数千点由矢量化 `LinePlot`/`AreaPlot` 承载）
- App 本地查询只显示当前值；云端异常时才降级写入历史（见 6.2）

## 2. 移植对照（Swift → Go）

| Swift 组件 | Go 落点 | 说明 |
|---|---|---|
| `SM2Crypto` / `SM2` / `SM3`（dart_sm 逐行移植版） | `server/internal/gmsm` | 自实现，不引第三方国密库：密文格式必须与 App 字节一致（`04‖C1(64B)‖C2‖C3` base64，C1C2C3 模式），测试向量从 `SM2Tests.swift` 移植 |
| `CookieClient`（per-host jar、手动重定向≤10 跳、跨源头剥离敏感头） | `server/internal/httpclient` | 重定向策略 `http.ErrUseLastResponse`；Set-Cookie 逗号前瞻切分手工实现（Go RE2 无 lookahead） |
| `HTTPTransport`（无 cookie、系统默认重定向） | `scu` 包内独立 `http.Client` | 验证码/sm2_key/rest_token 公开端点用 |
| `ScuAuth.login/bindSession` | `server/internal/scu` | captcha → OCR → sm2_key(3 重试) → rest_token → session/save |
| `WfwAuth.warmUp` | `server/internal/wfw` | get-info 匿名链路，e==0 为唯一就绪判据 |
| `SsoRelayAuth`（payapp airWarrant，依赖 wfw） | `server/internal/payapp` | Bearer 仅同源转发；483 特判文案 |
| `PayAppApiService`（queryRoomInfo + decodeResponse） | `server/internal/payapp` | 会话失效两特征（302 到 elefees 白名单路径 /「登录超时」HTML）照搬 |
| OCR（`DdddOcrRecognizer`/`ScuOcrLite`） | ocr-sidecar | ddddocr 本就是 Python 包，FastAPI 包一层；只在重登要验证码时触发 |

## 3. 服务端数据模型（SQLite）

```sql
users(id, username, pass_hash, invite_code_used, created_at)
credentials(user_id PK, scu_username, enc_password, enc_dek)   -- 信封加密，KEK 启动注入不落盘
watches(user_id PK, cus_no, cus_name, room展示字段, room_key, types, threshold_yuan, alert_state)
devices(id, user_id, apns_token, last_seen)
samples(room_key, type, ts, balance, price, user_id, source)   -- 与客户端 balance_records 同构
audit_log(ts, user_id, event, detail)
```

- 用户管理走 admin CLI（`guardian user add` 生成一次性邀请码），不开放自助注册，天然封顶 5 人
- 查询请求体只需 `cusNo/type/cusName`；房间绑定沿用 App 内现有流程，结果 PUT 上传

## 4. 调度与告警

- 每用户一个轮询循环：10min ticker + 随机相位（≤5 用户错峰）；失败指数退避至 1h 封顶
- 会话失效 → 重登（single-flight）；重登 OCR 连续 3 次失败 → 标记 degraded + 推送「需手动处理」
- 低额告警滞回：armed →(低于阈值)推送→ alerted →(回到阈值+5度)→ armed
- 连续 6 周期（1h）失败推「守护异常」，恢复后推「已恢复」

## 5. API（v1，业务接口全部需要协商凭证）

```
PUT    /v1/watch              {cus_no, cus_name, room展示字段, types:[1,2], threshold}
POST   /v1/auth/check        {scu_username}                    -- 公开，只检查学号
POST   /v1/auth/connect      {scu_username, scu_password, device_id, client_public_key} -- 公开，验证并协商
GET    /v1/auth/sessions     -- 受保护，列出设备连接
DELETE /v1/auth/sessions/:id -- 受保护，吊销指定设备
GET    /v1/samples?since=     → {samples:[{room_key,type,ts,balance,price}], server_time}
GET    /v1/status             → {active, last_sample_ts, last_error, session_state}
POST   /v1/devices/apns       {token}          （2026-10-22 已删除，改为 Bark，见 guardian-notify.md）
GET    /v1/xk                 → {running, interval, targets, phase, phase_text, backoff_seconds, rounds, last_round_at, selected, log}  -- 选课抢课（2026-12-15）
PUT    /v1/xk                 {targets:[{course_id, term, name, class_ids, drop_first?, status, …}], interval, running}  -- 整体替换队列
DELETE /v1/xk/log             -- 清空抢课日志
DELETE /v1/account            -- 清空凭据/配置/设备/样本（含抢课队列与日志）
GET    /v1/health             -- 公开探活
```

## 6. 客户端改动

1. **`record()` 云端优先**：本地查询成功默认不写 `balance_records`；同步失败/不可达，或云端最新样本年龄 > 1h（连续 6 周期缺失）才写。云端恢复后无需清理本地降级样本——本地与云端样本同为真实读数，曲线上并存即可。
2. **同步器**（`Core/Server/GuardianManager.swift`）：游标存 `@AppStorage`（roomKey+type 最大 ts），增量拉取走**幂等插入**（`insertBalanceRecordIfAbsent`，重复拉取不产生重复行）；触发时机 = App 回到前台（RootView scenePhase，无需进电费页）+ 进电费页 + 下拉刷新。**服务端数据回退检测**：拉空且服务端 last_sample_ts 早于游标（服务器重建）时自动重置游标全量重拉——云端始终是增量权威，本地历史不做破坏性删除。
3. 设置页「守护」：**服务器地址**（必填，无任何默认地址；缺协议头自动补 https://）+ 当前登录的统一认证学号；本机保存了同学号密码时免输，否则手输 → 学号检查 → 握手协商本机凭证（存 Keychain，与服务器、学号、设备绑定）。统一认证密码随握手上传，「电费守护」页只在改密码后「更新密码」（重新握手）→ 应用房间配置 → 推送开关。断开连接清本机凭证并吊销本机设备；「删除服务器全部数据」走 `DELETE /v1/account`（吊销全部设备）。客户端细节见 [设备认证协议](guardian-auth.md)「客户端实现」。
4. 未配置守护的用户行为完全不变（原 `record()` 逻辑作为未开启分支保留）。

## 7. 里程碑

| 阶段 | 内容 | 出口标准 |
|---|---|---|
| ~~M0~~ | Go 移植登录+查询链，`cmd/probe` CLI 实测（本机 + VPS） | ✅ 双环境通过；SM2 对拍通过（含真实公钥烟测）；VPS 出口无 483；OCR 首错率约 1/2，3 次预算内自动换码可兜住 |
| ~~M1~~ | 服务端骨架：用户/信封加密/调度/告警/APNs/存储 | ✅ 全部单测绿 + 真实账号本地冒烟（注册→凭据→守护→ForcePoll→样本入库） |
| ~~M2~~ | App 端：ServerClient、同步、record 策略、设置页 | ✅ 240/240 单测绿；推送 entitlement 就位 |
| ~~M3~~ | 加固：审计、备份、监控、AGPL 合规 | ✅ admin audit/backup/healthcheck + Docker Compose/备份脚本/监控文档 |

## 8. 已核对实现事实（移植基准）

- 登录链：`GET id.scu.edu.cn/api/public/bff/v1.2/one_time_login/captcha?_enterprise_id=scdx&timestamp=ms`
  → `POST …/sm2_key`（`{}`，3 次重试）→ 密文 `04‖C1‖C2‖C3` base64（C1C2C3）
  → `POST …/rest_token`（client_id=`1371cbed…uDKtgYqL5B`, grant_type=password, scope=read,
  sm2_code, cap_code, cap_text）→ `data.access_token`；成功判定 `success == true`
- 会话绑定：`POST id.scu.edu.cn/api/bff/v1.2/commons/session/save`（Bearer，`{}`），cookie 落共享 jar
- payapp 链：先 wfw 预热（`GET wfw.scu.edu.cn/uc/wap/user/get-info` 只带 UA，跟跳，JSON `e==0`），
  再 `GET payapp.scu.edu.cn/eleFees/oauth/airWarrant`（Bearer + `Accept: text/html…`，跨源即剥 Bearer）
- 查询：`POST payapp.scu.edu.cn/eleFees/electric/queryRoomInfo`，body `{cusNo, type, cusName}`，
  `respCode=="00"`；`type: 1=照明 2=空调`。**实测：响应体回显的 `data.type` 与请求的 type 不一致**
  （type=2 请求返回 type=1 字段但余额是另一块表），样本存储必须按**请求的 type** 作为维度键（与 App `infos[type]` 同口径）
- 失效特征①：3xx Location 含 payapp.scu.edu.cn 且路径 ∈ {/elefees/index.html, /elefees/oauth/airwarrant, /elefees/oauth/lightwarrant}；
  特征②：HTML 且含「登录超时」且含 airwarrant/lightwarrant
- UA（全程伪装，id.scu token 与签发时 UA 绑定）：
  `Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0`
- 超时 15s；手动重定向 ≤10 跳
