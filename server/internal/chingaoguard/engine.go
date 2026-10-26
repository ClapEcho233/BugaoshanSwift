package chingaoguard

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// Client 保留可注入边界，测试只使用离线响应，不发送真实跑步记录。
type Client interface {
	Login(context.Context, string, string) (*chingao.Account, error)
	Fields(context.Context, *chingao.Account) ([]chingao.Field, error)
	InSportTime(context.Context, *chingao.Account, int) (bool, error)
	SportsID(context.Context, *chingao.Account) (string, error)
	Prejudge(context.Context, *chingao.Account, json.RawMessage) (json.RawMessage, error)
	Save(context.Context, *chingao.Account, json.RawMessage, string) (json.RawMessage, error)
	UploadSensor(context.Context, *chingao.Account, string, []byte) (string, error)
	Records(context.Context, *chingao.Account) (json.RawMessage, error)
	TermTotal(context.Context, *chingao.Account) (json.RawMessage, error)
	Detail(context.Context, *chingao.Account, string, string) (json.RawMessage, error)
	// Issue 复刻官方结束序列的 POST api/l/v6/issue；实现方失败时返回错误，调用方不阻断提交。
	Issue(context.Context, *chingao.Account) error
	// DeviceID 返回当前设备标识，写审计供事后对照（服务器此前不记录登录所用 imei）。
	DeviceID() string
}

type Route struct {
	ID               string               `json:"id"`
	Name             string               `json:"name"`
	CoordinateSystem string               `json:"coordinate_system"`
	Points           []chingao.TrackPoint `json:"points"`
	CreatedAt        int64                `json:"created_at"`
}

type Engine struct {
	mu             sync.Mutex // 串行化账号切换、配置变更和任务状态转换
	store          *store.Store
	client         Client
	kek            []byte
	jitterSeed     []byte // 定时波动种子，由 KEK 派生
	account        *chingao.Account
	log            httpclient.Logger
	notifier       notify.Notifier // nil = 不推送（测试）
	now            func() time.Time
	chooseDistance func(chingao.Field, float64) (float64, error)
	reviewScanAt   time.Time // 下次扫描待审核任务的时刻；零值 = 启动后首轮即扫描
}

// 请求前留出一次上游请求的时间，避免携带即将到期的 token。
const sessionRefreshLeeway = 30 * time.Second

func New(st *store.Store, client Client, kek []byte, log httpclient.Logger, notifier notify.Notifier) *Engine {
	return &Engine{store: st, client: client, kek: kek, jitterSeed: jitterSeed(kek), log: log, notifier: notifier, now: time.Now, chooseDistance: naturalDistanceTarget}
}

func principal(a *chingao.Account) string { return a.Info.UID + ":" + a.Info.XH }

func (e *Engine) idle() error {
	_, err := e.store.ActiveChingaoRun()
	if err == nil {
		return store.ErrConflict
	}
	if !errors.Is(err, store.ErrNotFound) {
		return err
	}
	return nil
}

func (e *Engine) SetCredentials(ctx context.Context, username, password string) (*chingao.UserInfo, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := e.idle(); err != nil {
		return nil, err
	}
	username = strings.TrimSpace(username)
	if username == "" || len(username) > 128 || password == "" || len(password) > 1024 {
		return nil, invalid("创高账号或密码为空或过长")
	}
	a, err := e.client.Login(ctx, username, password)
	if err != nil {
		return nil, err
	}
	if a == nil || !a.Valid(e.now()) || a.Info.XH != username {
		return nil, invalid("创高返回账号与上传学号不匹配")
	}
	old, err := e.store.GetChingaoCredentials()
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return nil, err
	}
	if err == nil && old.Principal != principal(a) {
		return nil, invalid("更换账号前请先删除创高守护数据")
	}
	envelope, err := cryptoutil.SealEnvelope([]byte(password), e.kek)
	if err != nil {
		return nil, err
	}
	if err = e.store.PutChingaoCredentials(store.ChingaoCredentials{Username: username, Principal: principal(a), EncDEK: envelope.EncDEK, Body: envelope.Body}); err != nil {
		return nil, err
	}
	e.account = a
	e.store.Audit(store.SingleUserID, "chingao_credentials_updated", "")
	return &a.Info, nil
}

func (e *Engine) session(ctx context.Context) (*chingao.Account, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	c, err := e.store.GetChingaoCredentials()
	if err != nil {
		return nil, err
	}
	if e.account != nil && e.account.Valid(e.now().Add(sessionRefreshLeeway)) && principal(e.account) == c.Principal {
		return e.account, nil
	}
	return e.login(ctx, c, "session")
}

// relogin 丢弃缓存会话，用加密保存的密码重新登录；调用方须持有 mu。
func (e *Engine) relogin(ctx context.Context, reason string) (*chingao.Account, error) {
	e.account = nil
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	c, err := e.store.GetChingaoCredentials()
	if err != nil {
		return nil, err
	}
	return e.login(ctx, c, reason)
}

// login 每次成功都记审计，便于事后按时间线对照上游判定（服务器此前不记录创高登录时刻）。
func (e *Engine) login(ctx context.Context, c *store.ChingaoCredentials, reason string) (*chingao.Account, error) {
	// 失效、即将到期或身份不符的会话不能在重登失败后继续留在缓存。
	e.account = nil
	password, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: c.EncDEK, Body: c.Body}, e.kek)
	if err != nil {
		return nil, errors.New("创高凭据解密失败，请重新上传")
	}
	a, err := e.client.Login(ctx, c.Username, string(password))
	clear(password)
	if err != nil {
		return nil, err
	}
	if a == nil || !a.Valid(e.now()) || principal(a) != c.Principal {
		return nil, invalid("创高登录账号与已绑定身份不一致")
	}
	e.account = a
	e.store.Audit(store.SingleUserID, "chingao_login", "reason="+reason+" imei="+e.client.DeviceID())
	return a, nil
}

// read 仅对读取请求做一次失效重登；申请 ID、提交成绩均不在这里重试。
func (e *Engine) read(ctx context.Context, fn func(*chingao.Account) (json.RawMessage, error)) (json.RawMessage, error) {
	var raw json.RawMessage
	err := e.readSession(ctx, func(a *chingao.Account) error {
		var err error
		raw, err = fn(a)
		return err
	})
	if err != nil {
		return nil, err
	}
	return raw, nil
}

// readSession 也供时段检查、预判等无提交副作用的请求使用；调用方须持有 mu。
func (e *Engine) readSession(ctx context.Context, fn func(*chingao.Account) error) error {
	a, err := e.session(ctx)
	if err != nil {
		return err
	}
	for attempt := 0; ; attempt++ {
		err := fn(a)
		if !errors.Is(err, chingao.ErrAuth) {
			return err
		}
		e.account = nil // 重试也被拒绝时，同样不能缓存该会话。
		if attempt == 1 {
			return err
		}
		a, err = e.session(ctx)
		if err != nil {
			return err
		}
	}
}

func (e *Engine) Query(ctx context.Context, kind, id, term string) (json.RawMessage, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.read(ctx, func(a *chingao.Account) (json.RawMessage, error) {
		switch kind {
		case "fields":
			fields, err := e.client.Fields(ctx, a)
			if err != nil {
				return nil, err
			}
			return json.Marshal(fields)
		case "records":
			return e.client.Records(ctx, a)
		case "total":
			return e.client.TermTotal(ctx, a)
		case "detail":
			if id == "" || term == "" || len(id) > 128 || len(term) > 128 {
				return nil, invalid("必须提供 sport_id 和 term")
			}
			return e.client.Detail(ctx, a, id, term)
		}
		return nil, invalid("未知查询类型")
	})
}

func (e *Engine) AddRoute(name, format, system string, reader io.Reader) (*Route, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 200 || (system != "wgs84" && system != "gcj02") {
		return nil, invalid("路线名称不能为空且不超过 200 字节，坐标系必须为 wgs84 或 gcj02")
	}
	points, err := chingao.ParseTrack(reader, format)
	if err != nil {
		return nil, invalid(err.Error())
	}
	route := &Route{ID: uuid.NewString(), Name: name, CoordinateSystem: system, Points: points, CreatedAt: e.now().UnixMilli()}
	raw, _ := json.Marshal(route)
	if err := e.store.PutChingaoRoute(route.ID, raw); err != nil {
		return nil, err
	}
	return route, nil
}

func (e *Engine) DeleteRoute(id string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	c, err := e.Config()
	if err != nil {
		return err
	}
	if c.RouteID == id {
		return invalid("请先在守护配置中选择其他路线")
	}
	return e.store.DeleteChingaoRoute(id)
}

func (e *Engine) Config() (Config, error) {
	raw, err := e.store.GetChingaoConfig()
	if errors.Is(err, store.ErrNotFound) {
		return Config{}, nil // 零值定时默认关闭
	}
	var c Config
	if err == nil {
		err = json.Unmarshal(raw, &c)
	}
	return c, err
}

func (e *Engine) SetConfig(c Config) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := c.Validate(); err != nil {
		return err
	}
	if _, err := e.store.GetChingaoRoute(c.RouteID); err != nil {
		return err
	}
	if c.Schedule.Enabled {
		if _, err := e.store.GetChingaoCredentials(); err != nil {
			return err
		}
	}
	raw, _ := json.Marshal(c)
	if err := e.store.PutChingaoConfig(raw); err != nil {
		return err
	}
	e.store.Audit(store.SingleUserID, "chingao_config_updated", fmt.Sprintf("schedule_enabled=%t jitter_minutes=%d", c.Schedule.Enabled, c.Schedule.JitterMinutes))
	return nil
}

func (e *Engine) Start(ctx context.Context, key string) (*store.ChingaoRun, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if strings.TrimSpace(key) != key || len(key) == 0 || len(key) > 128 {
		return nil, invalid("Idempotency-Key 必须为 1...128 字节的非空标识")
	}
	for _, r := range key {
		if r < 33 || r > 126 {
			return nil, invalid("Idempotency-Key 只能包含可打印 ASCII 字符")
		}
	}
	return e.start(ctx, "manual/"+key, "manual")
}

func (e *Engine) start(ctx context.Context, key, source string) (*store.ChingaoRun, error) {
	if run, err := e.store.ChingaoRunByKey(key); err == nil {
		return run, nil
	} else if !errors.Is(err, store.ErrNotFound) {
		return nil, err
	}
	if err := e.idle(); err != nil {
		return nil, err
	}
	c, err := e.Config()
	if err != nil {
		return nil, err
	}
	if err = c.Validate(); err != nil {
		return nil, err
	}
	raw, err := e.store.GetChingaoRoute(c.RouteID)
	if err != nil {
		return nil, err
	}
	var route Route
	if err := json.Unmarshal(raw, &route); err != nil {
		return nil, err
	}
	run := &store.ChingaoRun{ID: uuid.NewString(), RequestKey: key, Source: source, State: "preparing", CreatedAt: e.now().UnixMilli()}
	if err = e.store.InsertChingaoRun(run); err != nil {
		return nil, err
	}
	// 准备阶段的失败也保存为该幂等键的最终结果，定时任务不会每秒重新登录。
	if err = e.prepare(ctx, run, c, route); err != nil {
		if updateErr := e.transition(run, "failed", err.Error()); updateErr != nil {
			return nil, updateErr
		}
	}
	return run, nil
}

func (e *Engine) prepare(ctx context.Context, run *store.ChingaoRun, c Config, route Route) error {
	// 每次跑步都先重新登录，不沿用之前的会话（用户要求）：10-24 起的原因码 24 出现在
	// 用户于手机登录官方 App 之后，而服务器一直沿用此前的 token。
	if _, err := e.relogin(ctx, "run_start"); err != nil {
		return err
	}
	fieldsRaw, err := e.read(ctx, func(a *chingao.Account) (json.RawMessage, error) {
		fields, err := e.client.Fields(ctx, a)
		if err != nil {
			return nil, err
		}
		return json.Marshal(fields)
	})
	if err != nil {
		return err
	}
	var fields []chingao.Field
	if err := json.Unmarshal(fieldsRaw, &fields); err != nil {
		return err
	}
	var field chingao.Field
	for _, f := range fields {
		if f.ID == c.FieldID && f.SportType == 2 {
			field = f
			break
		}
	}
	if field.ID == 0 {
		return invalid("所选跑步场地不存在或不可用")
	}
	var allowed bool
	err = e.readSession(ctx, func(a *chingao.Account) error {
		var err error
		allowed, err = e.client.InSportTime(ctx, a, field.ID)
		return err
	})
	if err != nil {
		return err
	}
	if !allowed {
		return errors.New("当前不在场地允许运动时段")
	}
	opts := c.Options
	opts.CoordinateSystem = route.CoordinateSystem
	targetMeters, err := e.chooseDistance(field, chingao.ConservativeDistanceMeters(opts, field))
	if err != nil {
		return err
	}
	track, err := chingao.GenerateTrackToDistance(route.Points, opts, field, targetMeters)
	if err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	diagnostics := ensureDiagnostics(run)
	opts.DurationSeconds = track.DurationSeconds()
	// 固定本次实际输入，避免后续配置更新或场地规则变化破坏诊断依据。
	routePoints, err := json.Marshal(route.Points)
	if err != nil {
		return err
	}
	diagnostics.Inputs, err = json.Marshal(map[string]any{
		"options": opts, "field": field, "route_id": route.ID,
		"route_points": len(route.Points), "route_sha256": sha256Hex(routePoints),
		"max_duration_seconds": c.Options.DurationSeconds, "target_distance_meters": targetMeters,
	})
	if err != nil {
		return err
	}
	a, err := e.session(ctx)
	if err != nil {
		return err
	}
	diagnostics.SportsIDRequestedAt = e.now().UnixMilli()
	run.SportID, err = e.client.SportsID(ctx, a)
	diagnostics.SportsIDReceivedAt = e.now().UnixMilli()
	if err != nil {
		if errors.Is(err, chingao.ErrAuth) {
			e.account = nil
		}
		return err
	}
	// 不再截断到整秒：官方 GPS 时间戳与 beginTime 带毫秒抖动，载荷内自行对齐北京时间。
	begin := e.now()
	payload, end, err := track.Payload(a, run.SportID, begin)
	if err != nil {
		return err
	}
	run.Principal, run.Payload = principal(a), payload
	diagnostics.PayloadPreparedAt = e.now().UnixMilli()
	ensureDiagnostics(run)
	run.BeginAt, run.EndAt = begin.UnixMilli(), end.UnixMilli()
	return e.transition(run, "running", "")
}

func (e *Engine) transition(run *store.ChingaoRun, state, message string) error {
	old := run.State
	run.State, run.Error, run.UpdatedAt = state, message, e.now().UnixMilli()
	if err := e.store.UpdateChingaoRun(run, old); err != nil {
		run.State = old
		return err
	}
	if old != state {
		e.store.Audit(store.SingleUserID, "chingao_run_"+state, run.ID)
	}
	return nil
}

func (e *Engine) Cancel(id string) (*store.ChingaoRun, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	run, err := e.store.GetChingaoRun(id)
	if err != nil {
		return nil, err
	}
	if run.State == "cancelled" {
		return run, nil
	}
	if run.State != "running" {
		return nil, store.ErrConflict
	}
	err = e.transition(run, "cancelled", "用户取消，未提交成绩")
	return run, err
}

// Clear 串行等待正在执行的网络步骤结束，防止删除后迟到回写或重新提交。
func (e *Engine) Clear(all bool) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.account = nil
	var err error
	if all {
		err = e.store.ClearAccount()
	} else {
		err = e.store.ClearChingao()
	}
	if err == nil {
		e.store.Audit(store.SingleUserID, "chingao_cleared", "")
	}
	return err
}

type Status struct {
	CredentialsSet bool              `json:"credentials_set"`
	Username       string            `json:"username"`
	Config         Config            `json:"config"`
	ActiveRun      *store.ChingaoRun `json:"active_run"`
	LatestRun      *store.ChingaoRun `json:"latest_run"`
	NextRunAt      int64             `json:"next_run_at"`
	ServerTime     int64             `json:"server_time"`
	TimeZone       string            `json:"time_zone"`
}

func (e *Engine) Status() (Status, error) {
	now := e.now()
	s := Status{ServerTime: now.UnixMilli(), TimeZone: "Asia/Shanghai"}
	c, err := e.Config()
	if err != nil {
		return s, err
	}
	s.Config, s.NextRunAt = c, c.Schedule.next(now, e.jitterSeed, func(key string) bool {
		_, err := e.store.ChingaoRunByKey(key)
		return err == nil
	})
	cred, err := e.store.GetChingaoCredentials()
	if err == nil {
		s.CredentialsSet, s.Username = true, cred.Username
	} else if !errors.Is(err, store.ErrNotFound) {
		return s, err
	}
	run, err := e.store.ActiveChingaoRun()
	if err == nil {
		run.Payload = nil
		run.SensorPayload = nil
		s.ActiveRun = run
	} else if !errors.Is(err, store.ErrNotFound) {
		return s, err
	}
	runs, err := e.store.ListChingaoRuns(1)
	if err != nil {
		return s, err
	}
	if len(runs) > 0 {
		runs[0].Payload = nil
		runs[0].SensorPayload = nil
		s.LatestRun = &runs[0]
	}
	return s, nil
}
