# 创高守护后端

创高守护与电费守护运行在同一个 Guardian 进程中，共用服务器地址、设备协商凭证、SQLite、备份和 Bark 通知。使用创高独立账号密码，不走统一身份认证或现有体测 SSO。

iOS 端入口为「校园 → 学业 → 校园跑」（`BugaoshanSwift/Features/Campus/Chingao/`），覆盖账号、路线导入、配置、定时、手动开始/取消、任务详情与入库核对、创高成绩查看。手动与定时均支持，**定时默认关闭**。无需新增环境变量或容器，升级现有 Guardian 镜像即可提供这些 API。服务按现有单用户模式运行，只启动一个 Guardian 实例，不要多副本共用数据库。

用户已明确要求上游**只采用 Android 协议，不采用 iOS 抓包结果**。HTTP UA、登录 `userAgent/version`、运动 `phoneVersion` 使用提供的 Android 3.0.1 配置，iOS 控制端 UA 不转发。保存载荷按**官方 APK 逆向**（2026-10-26 脱壳 v3.0.1，见 [异常记录排查](notes/chingao-anomaly-audit.md) 文末）对齐：字段集合同 `UploadJsonSports`，但自由跑按官方 Gson 行为**省略** `sportImages/randomPointStr/routePolylineBh` 三键；`coordinate.s` 为 km/h（round2），`st/sta` 为分段/累计步数，首点 t=0 占位，点间毫秒抖动、endTime 晚于末点（按停延迟），`max/minSpeedPerHour` 复刻官方 ÷5 窗口语义（min 兜底 "0.10"），`minuteSpeed` 只记整分钟瞬时值，`calorie` 按体重（默认 55kg）每 5 秒分段累加，数值字符串用 Java Double.toString 形态。去掉仅由 iOS 抓包补入的 `currentDate/virtualGps`。预判和保存复用同一份 Android 载荷。源码来源、版本限制、传感器依据及异常码 24 尚未解决的边界见 [异常记录排查](notes/chingao-anomaly-audit.md)。

## 接入流程

1. 上传创高账号密码。后端先验证登录，成功后使用现有 KEK 和独立 DEK 信封加密密码。创高 token 与 Cookie 仅在内存中保存，到期或上游拒绝登录态后按需重新登录；身份绑定同时检查 uid 和学号。
2. 查询场地，取得当前账号可用的跑步场地 ID 和最低距离、时长、速度范围。
3. 上传连续的 KML / GPX 路线，并明确坐标系。普通 Google KML / GPX 默认 `wgs84`，生成时转为 `gcj02`；已经转换过的路线须标 `gcj02`，避免二次偏移。闭环路线循环绕圈，开放路线往返。
4. 保存场地、路线、起步速度、步频和最长时限。任务按场地最低里程加一小段余量结束；速度随疲劳变化，时长由实际达到目标的轨迹决定。时限不足以达到目标时，在申请运动 ID 前失败。
5. 手动启动，或显式启用定时。开始前刷新场地限制、检查允许运动时段，选择本次目标距离、生成最终轨迹并校验围栏，再申请远端运动 ID。跑步开始时刻取实际当前时间。
6. 后端等到本次轨迹的实际结束时刻，执行预判、保存、传感器上传、运动列表确认。轨迹按 2 秒采样，传感器按 10Hz 生成。预判为空、格式错误或任一项不是通过状态时，都不会发送保存请求。

`lastOdometerTime` 表示最后不足一公里的耗时，从轨迹中插值得到最后一个整公里的到达时刻，再算到结束的时间。每公里配速与末段共用舍入后的整秒边界，合计严格等于总时长。2026-10-17 已修正参考程序的“总时长减两秒”错误：本次 3.64 km / 20 分钟记录的末段应为 03:45，旧载荷却是 19:58。修正影响新载荷，不会改写或重发平台历史记录；原因码 24 是否由此触发尚未验证。

### 登录态恢复

- 每次登录建立独立的 CookieJar，与返回的 token 一起绑定到该次会话，后续请求接收上游的 Cookie 轮换、删除和过期设置。Cookie 按域名、路径和 Secure 等标准规则发送，不共享其他登录尝试或其他账号的 Cookie，也不落库或返回给 App。重新登录沿用同一客户端的 Android 设备标识。
- 请求前检查 token 内的毫秒到期时间，剩余不超过 30 秒时使用已加密保存的密码重新登录；服务重启后也按需恢复。不会为了保活周期性登录。
- **每次跑步开始（手动或定时）先丢弃缓存会话、重新登录一次**（2026-10-26 用户要求），场地、时段检查、申请运动 ID、预判、保存、传感器上传都用这次的会话；登录失败则本次任务直接 failed，不沿用旧 token 申请运动 ID。依据：10-24 起的原因码 24 出现在用户手机登录官方 App 之后，而服务器此前一直沿用旧 token（见 [异常记录排查](notes/chingao-anomaly-audit.md) 文末）。同键重试返回原任务，不会再登录。
- 每次成功登录写审计 `chingao_login`（`reason=run_start` 跑前登录 / `reason=session` 按需登录或失效重登；设置凭据时的登录仍记 `chingao_credentials_updated`），detail 附本次登录所用 `imei`，供事后按时间线对照上游判定。
- **设备标识（2026-10-26 起）**：官方 `imei` 头是 `UUID(androidId.hashCode(), hashCode<<32)` 形态、设备级长期稳定。守护首次启动随机生成一个该形态的 UUID 并持久化（`chingao_device` 表，清空创高数据不删除——如同真机 android_id 跨账号保留），重启/部署不再更换；这与「写死常量」不同，如需回退进程随机删掉 `main.go` 的注入即可。
- **请求头语义（2026-10-26 对齐官方）**：client 头明文为全字符串 `{"heap":"0","root":"0","t":"毫秒"}`；v1 头在保存序列期间 = MD5(载荷里程字符串)，其余请求 = MD5(毫秒)；登录/学校发现同样携带 v1/client（首装 client 为空串）；SCU 学校参数缓存，不再每次登录拉全量学校列表（登录业务失败自动清缓存重拉）。
- **闭环路线走线漂移（2026-10-26）**：横向慢漂移（OU 过程，σ≈0.85m、相关时间约一圈）叠加高频抖动，同一闭环路线每一圈、每次生成的走线都不同（实测逐圈差 ~2m），合成偏移仍受 1.8m 围栏总限约束；相邻点偏移变化限 max(0.3m, 段距×45%)。
- **结束序列**：提交前先 `POST api/l/v6/issue`（官方 TokenIssueUtils 行为，失败重试不阻断、只记 `diagnostics.issue_error`）；传感器 zip 上传用 Android 形态（`sportId/sensorZipFile` 走 query、单一文件部件 `application/octet-stream`），失败仍降级加密表单。
- 上游 HTTP 401/403，或 HTTP 200 响应体中的认证错误码 401/403/2001（兼容数字和字符串），统一识别为登录态失效。场地、成绩列表、学期统计、详情、时段检查和预判最多重登并重试一次，重新生成签名及必要的加密请求体。并发操作在 Engine 锁内复用新会话，重登后仍核对 uid 和学号。
- 重试后仍失效会清空会话缓存并返回认证错误，不无限重登；后续请求可再次尝试恢复。密码已改或身份不匹配时，需要在 App 更新凭据。网络故障、限流和签名错误不触发失效重登。
- 申请运动 ID、保存成绩不自动重发；遇到明确认证拒绝会清空会话缓存并将任务记为失败。保存请求超时或中断仍按原规则记为结果未知，只查询入库，不重新保存。传感器上传遇到认证失效直接返回，不用同一失效会话降级表单上传。

### 按距离结束与连续随机模型

`options.duration_seconds` 现在表示安全时限，不是必须跑满的时长。任务将场地最低里程加上随机 20...50 米作为目标；场地未规定里程时以 3 公里为基准。余量上限还会限制在保守可达距离之内，连 20 米余量也无法留出时提前报错。江安场地通常在约 3.02...3.06 公里结束；未被场地最短时间延长时，至多多出一个两秒采样间隔的位移。

达到距离目标且满足场地最短时间的首个采样点即为终点；当前江安场地没有要求跑满 20 分钟。实际时长自然取自终点采样时刻，不再额外抽取时长或为凑时间补跑。低层 `GenerateTrackToDistance` 使用时长上限，原 `GenerateTrack` 保留固定时长契约供离线调用。

目标距离只选择一次，幂等重试、重启恢复和传感器补传均复用原任务。`diagnostics.inputs.max_duration_seconds` 保存时限，`target_distance_meters` 保存目标，`inputs.options.duration_seconds` 保存实际值；任务 `begin_at/end_at`、GPS 点数、10Hz 样本数、步数、分钟速度、配速和末段耗时都使用实际值。等待和进度应以任务 `end_at` 为准。

新停止策略只对新建任务生效，已有任务使用原载荷与结束时刻，不会改写或重复提交。

速度保留 `start×(1−0.12×progress^1.2)` 的疲劳趋势，progress 仍按配置的最长时长计算。长短两个时间尺度的相关随机状态直接相加：长期漂移上限 ±0.35 km/h，短期扰动上限 ±0.65 km/h，合计不超过 ±1.0 km/h；随后按场地限速夹取。此上限不含坐标量化误差，实际速度仍从相邻坐标反算。起始 GPS 定位、后续定位漂移、精度读数、步频整次偏差与短期变化均有连续状态，步频还随实际速度轻微联动，避免周期扰动积分后每次都得到相同步数。

传感器的速度输入在相邻分钟中心之间插值，最后不足一分钟按实际长度取中心，避免整分钟交界突变；步间时长含连续漂移及少量短期扰动，并归一化到同一总时长和总步数。单次传感器样本仍只生成一次后持久化。

扩大速度扰动时，Go 与 Swift 的最不利里程估算也同步使用 −1.0 km/h；建议参数的 20 分钟保守可达距离从 3489.526 米降为 3239.526 米，正常预计结束目标仍为 3035 米。坐标转换、坐标误差上界和停止条件未改变。首次距离模式真实测试仍为原因码 24；此后扩大噪声的版本只做离线验证，不能据此认定异常已解决。协议独立向量检查及剩余证据限制见 [异常记录排查](notes/chingao-anomaly-audit.md)。

## API

下表端点均需 `Authorization: Bearer <GUARDIAN_SESSION_KEY>`。JSON 时间戳统一为 Unix 毫秒；学校钟面时间和调度固定为北京时间（UTC+8），与服务器系统时区无关。

| 方法 | 路径 | 请求 / 返回 |
|---|---|---|
| PUT | `/v1/chingao/credentials` | `{username,password}` → `{info:{uid,xh,xm,xb}}`，不返回 token |
| GET | `/v1/chingao/fields` | `{data:[场地]}`，含 `id/name/minDistanceKm/minMinutes/minSpeedKmh/maxSpeedKmh/boundary/randomWaypoints` |
| POST | `/v1/chingao/routes` | multipart：`name`、`coordinate_system`、`file`（KML / GPX，≤8 MiB、≤20000 个关键点）→ 路线对象 |
| GET | `/v1/chingao/routes` | `{routes:[{id,name,coordinate_system,points,created_at}]}` |
| GET | `/v1/chingao/routes/{id}` | 单条路线 |
| DELETE | `/v1/chingao/routes/{id}` | 删除未被当前配置引用的路线 |
| GET / PUT | `/v1/chingao/config` | 读取 / 替换完整配置，见下方示例 |
| GET | `/v1/chingao/status` | `credentials_set/username/config/active_run/latest_run/next_run_at/server_time/time_zone` |
| POST | `/v1/chingao/runs` | 必须带 `Idempotency-Key` 请求头，无请求体；202 返回本地任务 |
| GET | `/v1/chingao/runs?limit=30` | `{runs:[任务]}`，最新在前，limit 1...100 |
| GET | `/v1/chingao/runs/{id}` | 单个任务；不含上传载荷 |
| POST | `/v1/chingao/runs/{id}/cancel` | 取消 `running` 任务，不提交成绩；不撤销已保存的远端记录 |
| POST | `/v1/chingao/runs/{id}/reconcile` | 只查询入库结果，必要时补传传感器；不会重新保存成绩 |
| GET | `/v1/chingao/records` | `{data:上游运动列表}` |
| GET | `/v1/chingao/total` | `{data:上游学期统计}` |
| GET | `/v1/chingao/detail?sport_id=…&term=…` | `{data:上游运动详情}` |
| DELETE | `/v1/chingao/account` | 清空创高凭据、配置、路线和任务；保留电费配置、样本、设备连接及通知设置 |

原有 `DELETE /v1/account` 现在同时清空电费与创高数据。操作会串行等待正在执行的创高网络步骤结束，清空后不会有迟到的任务回写或继续提交；已经发送的远端请求无法撤回。

认证失败为 401；参数错误为 400；资源不存在为 404；已有活动任务、重复操作冲突或入库暂未找到为 409；创高凭据被拒为 422；上游明确返回的其他业务错误为 502。网络或内部操作失败返回通用错误，不回显上游原始消息与凭据。

### 调用示例

以下通过环境变量提供服务器与已协商的设备凭证（握手见 [设备认证协议](guardian-auth.md)，旧静态令牌不再可用；Swift 客户端已适配）。账号密码从终端读入，避免直接写入命令历史；不要将实际凭据保存进仓库。

```bash
export GUARDIAN_URL='https://你的守护域名'
read -r GUARDIAN_SESSION_KEY
export GUARDIAN_SESSION_KEY

# 上传并验证创高凭据（Python 仅用于安全构造 JSON，后端运行不依赖 Python）
python3 - <<'PY' | curl --fail-with-body "$GUARDIAN_URL/v1/chingao/credentials" \
  -X PUT -H "Authorization: Bearer $GUARDIAN_SESSION_KEY" \
  -H 'Content-Type: application/json' --data-binary @-
import getpass, json, sys
print('创高学号: ', end='', file=sys.stderr, flush=True)
with open('/dev/tty') as tty:
    username = tty.readline().strip()
password = getpass.getpass('创高密码: ')
json.dump({'username': username, 'password': password}, sys.stdout)
PY

curl --fail-with-body "$GUARDIAN_URL/v1/chingao/fields" \
  -H "Authorization: Bearer $GUARDIAN_SESSION_KEY"

curl --fail-with-body "$GUARDIAN_URL/v1/chingao/routes" \
  -H "Authorization: Bearer $GUARDIAN_SESSION_KEY" \
  -F 'name=操场路线' -F 'coordinate_system=wgs84' -F 'file=@track.kml'

# 将实际返回的路线 id 和场地 id 填入配置
curl --fail-with-body "$GUARDIAN_URL/v1/chingao/config" -X PUT \
  -H "Authorization: Bearer $GUARDIAN_SESSION_KEY" -H 'Content-Type: application/json' \
  --data-binary '{
    "route_id":"填入路线 UUID",
    "field_id":27,
    "options":{"speed_kmh":11.5,"cadence":170,"duration_seconds":1200},
    "schedule":{"enabled":false}
  }'

# 同一次启动的超时重试必须沿用同一键；下一次新运动使用新键
curl --fail-with-body "$GUARDIAN_URL/v1/chingao/runs" -X POST \
  -H "Authorization: Bearer $GUARDIAN_SESSION_KEY" -H 'Idempotency-Key: run-20261016-1'

curl --fail-with-body "$GUARDIAN_URL/v1/chingao/status" \
  -H "Authorization: Bearer $GUARDIAN_SESSION_KEY"
```

`POST /runs` 的 202 只表示返回了本次任务对象，**仍需检查 `state`**；准备阶段失败也会返回已经持久化的 `failed` 任务。相同幂等键始终返回原任务，包括失败和取消的结果；重试不会再申请运动 ID。

### 定时配置

保留配置的其他字段，把 `schedule` 替换为：

```json
{
  "enabled": true,
  "time": "19:30",
  "jitter_minutes": 10,
  "weekdays": [1, 3, 5],
  "start_date": "2026-10-16",
  "end_date": "2027-01-16"
}
```

`weekdays` 为周一 1 至周日 7。起止日期均可选，边界日包含在内。每个北京日期最多创建一个定时任务，失败、取消或修改配置后不会在同一天重复执行。定时点与已有任务重叠时记录 `skipped`。只在计划时刻起的一分钟内触发，停机错过后不追补；`next_run_at` 表示下一次计划时刻（已含波动，当天已有定时任务时跳到下一个所选日），为 0 表示没有下一次。

`jitter_minutes`（0...60，默认 0 = 准点）让每天的开始时刻在 `time` 前后各 N 分钟内均匀随机，精确到秒，避免每次都在同一时刻开始。偏移由 KEK 派生的种子对北京日期做 HMAC-SHA256 得出：外部无法预测，同一实例同一天的计划时刻在重启前后不变，因此不需要持久化，`next_run_at` 也能提前给出准确时刻。`time ± jitter_minutes` 必须落在同一北京日内（不跨午夜），否则配置被拒；波动后的时刻同样要在场地允许运动的时段内，否则当天任务以「不在允许运动时段」失败。状态与配置回包总是包含 `jitter_minutes`（零值也不省略），App 据此判断服务端是否支持；旧服务端会以未知字段拒绝该键，App 只在服务端回包带此键时才上传。

停止后续自动启动可将 `schedule.enabled` 改为 false；已经开始的任务继续运行，需要单独调用取消端点。修改配置不会改变正在运行任务的路线和载荷。活动任务期间不可更新账号凭据；换账号须先清空创高数据，防止旧任务绑定到新身份。

## 任务状态与恢复

| 状态 | 含义 |
|---|---|
| `preparing` | 正在登录、检查场地、生成轨迹与申请 ID |
| `running` | 已保存完整载荷，等待实际结束时刻，可取消 |
| `submitting` | 已持久化保存请求意图，正在调用上游 |
| `verifying` | 上游已返回保存成功，等待运动列表确认 |
| `completed` | 已在运动列表找到且 `isValid=1`；`result.checkStatus=0` 为待审核（服务端后台跟进），`1` 为审核通过 |
| `invalid` | 已入库，但运动列表标记为无效，原因见 `result` |
| `unconfirmed` | 保存成功，但五次间隔 30 秒的查询仍未确认；可手动 reconcile |
| `unknown` | 保存请求超时、响应丢失或保存阶段进程中断，无法确定是否入库；可手动 reconcile |
| `failed` | 准备、登录、预判失败，或保存被上游明确拒绝 |
| `cancelled` | 用户在提交前取消 |
| `interrupted` | 准备阶段中断，或重启时距任务结束已经超过 30 分钟，不补交 |
| `skipped` | 定时时刻已有其他任务 |

数据库只允许一个活动任务；保存前通过旧状态条件更新认领，避免并发重复发送。重启后 `running` 使用原载荷继续等待或提交（最多允许结束后 30 分钟），`verifying` 只确认入库，`submitting` 转为 `unknown`。**结果未知时不会自动重新保存**；先核对远端记录，再决定是否创建新运动。

`sensor_state` 为 `pending / zip / form / failed`。保存后先上传 gzip 文件，失败降级加密表单；两种均失败时保留入库结果，并标记 `failed`。对已确认记录再次调用 reconcile 可补传失败的传感器。崩溃发生在保存成功之后、传感器上传之前时，恢复后确认入库再补传。传感器上传不由 `isUseSensor` 决定；该标志仅代表 GPS 弱时计步补距。`isRandomWayPoint=2` 的随机打卡场地暂不支持，0/1 不视为开启。

任务的 `diagnostics` 分别保留本次输入/场地快照、各阶段时间、预判与保存业务回包及载荷 SHA-256；后续列表确认只更新 `result`，不会覆盖保存证据。传感器样本生成一次后持久化，补传复用相同字节。普通状态、任务列表和单任务 API 不返回本地 `payload`、`sensor_payload` 字段；上游业务回包仍可能含个人运动信息。诊断不记录密码、令牌或请求头，历史任务缺少的证据无法追补。

**审核跟进**：创高保存后先返回 `isValid=1`、`checkStatus=0`、`tip=提交成功，待审核`，审核结果稍后才出现在运动列表（2026-10 实测通过为 `checkStatus=1`、`tip=有效，纳入考核的跑步次数1次`）。入库时仍待审核的任务保持 `completed` 并记录 `next_review_at`：首次 10 分钟后、之后间隔逐次翻倍至 2 小时，运动结束 7 天后停止（之后可手动 reconcile）。后台在没有活动任务时用一次运动列表查询覆盖全部到期任务，审核通过时更新 `result` 与 `diagnostics.review_observed_at`；审核后被判无效时转为 `invalid`。查询失败或暂未列出同样按退避继续，只读，不重新保存。升级前已入库且仍待审核的任务会在首轮扫描时补查一次。

经通知中心（Bark，类别 `chingao`，见 `docs/guardian-notify.md`）推送：定时跑步开始/未能开始/跳过，提交失败、结果未知、未确认入库、中断，入库结果（注明是否仍待审核），审核通过或无效。手动开始的成败在 App 内直接显示，不推送。未配置 Bark 时只记日志；App 的「跑步任务」页展示全部状态，可在任务详情里取消或查询入库结果。

## 实现与验证

- `server/internal/chingao`：登录、签名、轨迹解析与生成、传感器及上游接口客户端。基于本次提供的 `cg-api/API.md`、Python 示例与 `chingao.zip` Go 参考程序整理，保留离线测试；修正参考测试中不存在的 `url.Values.Clone()` 调用，删除大段注释掉的旧位运算移植。
- `server/internal/chingaoguard`：加密凭据、身份绑定、任务、定时、恢复、入库核对。
- `server/internal/store/chingao.go`：独立表及单活动任务、请求幂等键约束，不修改 iOS 数据库或现有电费表结构。
- `server/internal/api/chingao.go`：受设备协商凭证保护的 HTTP API。

开发验证使用 `cd server && go test ./...`；并发检查使用 `go test -race ./internal/chingao ./internal/chingaoguard ./internal/api ./internal/store`。所有测试使用合成轨迹、临时数据库和离线 HTTP 桩，不登录真实账号或提交真实运动。上游兼容性仍需部署后使用实际账号和路线验证，单测通过不代表上游会接受或审核通过。

### 2026-10-16 真实联调结果

经用户明确授权，使用其提供的 GPX 和账号，在隔离临时数据库中执行了一次完整的 20 分钟手动测试，未启用定时或修改现有电费守护数据。北京时间 20:39:37 开始、20:59:37 结束，场地江安校区（24），生成 3.60 公里、601 个 GPS 点、3332 步。

登录、场地读取、运动 ID 申请、预判、保存、gzip 传感器上传及入库查询均已走通，**有效跑步测试未通过**：列表和详情均返回 `isValid=-1`、`checkStatus=-2`、`isValidReason=24`、`tip=数据异常`。复查结果未改变，`checkResult/customReason` 为空；现有资料没有原因码 24 的细分含义，尚未定位具体触发规则，不能把 HTTP 成功或入库当作有效成绩。

真实响应已去掉账号并替换运动 ID，作为 `internal/chingaoguard/testdata/invalid-record.json` 回归 fixture。实测原因字段为 **isValidReason**，后端保留原始结果，并将提示和原因码写入任务 `error`，兼容旧资料的 `inValidReason`。本次仅提交一条记录，没有重新提交；测试凭据已从临时数据库清空，未写入源码或测试文件。

用户随后确认 ZIP 中的 Go 参考实现有效，且同样等待完整跑步时长后提交。末段耗时修正前，离线逐 token 对照显示核心客户端、签名、轨迹和传感器代码一致；不能将移植差异或等待时长直接当作原因，但参考自身的字段错误仍需修正。开放 GPX 的高速折返也尚未证明触发原因码 24。完整证据、已排除解释、留存修正和剩余缺口见 [异常记录排查](notes/chingao-anomaly-audit.md)。10 月 16 日用户要求停止后，当轮未再调用真实账号接口；次日另获单次复测授权，结果见下。

### 2026-10-17 单次授权复测

用户提出“再试一次”后，按原 GPX 和参数执行一次完整 20 分钟手动复测，定时关闭。北京时间 15:12:42—15:32:42，生成 3.64 公里、601 个 GPS 点、3332 步。三项预判通过，但 **保存接口回包时已经 `isValid=-1 / inValidReason=24 / tip=数据异常`，早于本次传感器上传**；随后列表使用 `isValidReason=24` 呈现同一无效结果。

传感器回包 `code=200 / data="-1" / message=OK` 符合参考 API 文档的正常成功形态，不能因 `data=-1` 判为上传失败。完整证据已在本机留存，脱敏保存回包补入回归测试，临时凭据及辅助程序已清理；没有重复保存。详见 [复测时间与证据](notes/chingao-anomaly-audit.md#2026-10-17-单次授权复测)。原因码 24 仍未定位，后续不会自动再提交。
