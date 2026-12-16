// Package guardian 电费守护引擎：每用户一个轮询协程（对齐轮询网格 + 失败指数退避）、会话失效自动重建、
// 低额滞回告警、连续失败/恢复通知（经 notify 通知中心推送到 Bark）。
package guardian

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/payapp"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// Client 单用户会话抽象：登录建立后可反复查询。失效由底层自愈或重建。
// 生产实现包装 scu+payapp 链；测试注入 fake。
type Client interface {
	Query(ctx context.Context, cusNo, cusName string, typ int) (payapp.RoomInfo, error)
}

// ResolvedCredentials 解密后的明文凭据（只在登录瞬间存在）
type ResolvedCredentials struct {
	SCUUsername string
	SCUPassword string
}

// ClientFactory 为给定凭据建立新会话（登录链）。
// 每次调用都拿到最新凭据——用户改密后无需重启引擎。
type ClientFactory func(ctx context.Context, creds ResolvedCredentials) (Client, error)

// Engine 调度器：管理每用户 poller，配置变更后 Reload 增删。
type Engine struct {
	store    *store.Store
	notifier notify.Notifier
	factory  ClientFactory
	kek      []byte
	log      httpclient.Logger
	interval time.Duration
	margin   float64 // 告警滞回带（度；读数单位是度）

	rootCtx context.Context // Start 时设置；poller 生命周期的根

	mu      sync.Mutex
	pollers map[int64]*poller
}

func NewEngine(st *store.Store, notifier notify.Notifier, factory ClientFactory, kek []byte,
	log httpclient.Logger, interval time.Duration, alertMargin float64) *Engine {
	if interval <= 0 {
		interval = 10 * time.Minute
	}
	return &Engine{
		store: st, notifier: notifier, factory: factory, kek: kek, log: log,
		interval: interval, margin: alertMargin,
		pollers: make(map[int64]*poller),
	}
}

// Start 装载现有活跃用户并常驻（阻塞直到 ctx 取消）。
// poller 的生命周期挂在传入的根 ctx 上（而非触发 Reload 的请求 ctx）。
func (e *Engine) Start(ctx context.Context) {
	e.mu.Lock()
	e.rootCtx = ctx
	e.mu.Unlock()
	e.Reload()
	<-ctx.Done()
	e.mu.Lock()
	for _, p := range e.pollers {
		p.cancel()
	}
	e.mu.Unlock()
}

// Reload 对账：新增活跃用户 poller、移除已失效用户 poller。
// PUT watch/credentials、DELETE account 后调用。
func (e *Engine) Reload() {
	e.mu.Lock()
	ctx := e.rootCtx
	e.mu.Unlock()
	if ctx == nil {
		e.log.Error("engine reload: Start 未调用（无根 context），跳过")
		return
	}
	ids, err := e.store.ActiveWatchUsers()
	if err != nil {
		e.log.Error("engine reload: %v", err)
		return
	}
	want := make(map[int64]bool, len(ids))
	for _, id := range ids {
		want[id] = true
	}

	e.mu.Lock()
	defer e.mu.Unlock()
	for id, p := range e.pollers {
		if !want[id] {
			e.log.Info("engine: 停止用户 %d 的守护（配置已移除）", id)
			p.cancel()
			delete(e.pollers, id)
		}
	}
	for _, id := range ids {
		if _, ok := e.pollers[id]; !ok {
			p := newPoller(e, id)
			e.pollers[id] = p
			go p.run(ctx)
			e.log.Info("engine: 启动用户 %d 的守护", id)
		}
	}
}

// Status 单用户状态（API /v1/status 数据源）
type Status struct {
	Active         bool    `json:"active"`
	WatchSet       bool    `json:"watch_configured"`
	CredSet        bool    `json:"credentials_set"`
	LastSampleTs   int64   `json:"last_sample_ts"`
	LastError      string  `json:"last_error"`
	SessionState   string  `json:"session_state"` // ok | degraded | idle
	Threshold      float64 `json:"threshold"`
	PollIntervalMs int64   `json:"poll_interval_ms"` // 客户端据此判定云端新鲜度
}

func (e *Engine) Status(userID int64) Status {
	st := Status{SessionState: "idle", PollIntervalMs: e.interval.Milliseconds()}
	if w, err := e.store.GetWatch(); err == nil {
		st.WatchSet = true
		st.Threshold = w.ThresholdYuan
	}
	if _, err := e.store.GetCredentials(); err == nil {
		st.CredSet = true
	}
	st.Active = st.WatchSet && st.CredSet
	st.LastSampleTs, _ = e.store.LastSampleTs()

	e.mu.Lock()
	if p, ok := e.pollers[userID]; ok {
		p.mu.Lock()
		st.LastError = p.lastError
		if p.degraded {
			st.SessionState = "degraded"
		} else {
			st.SessionState = "ok"
		}
		p.mu.Unlock()
	}
	e.mu.Unlock()
	return st
}

// ForcePoll 立即触发一次轮询（测试/手动刷新入口；不等待 ticker）
func (e *Engine) ForcePoll(userID int64) {
	e.mu.Lock()
	p := e.pollers[userID]
	e.mu.Unlock()
	if p != nil {
		p.trigger()
	}
}

// MARK: - poller

const (
	// failureNotifyThreshold 连续失败次数达到即推「守护异常」（默认 1h 间隔下约 3 小时）
	failureNotifyThreshold = 3
	// degradedAfterFails 登录被服务端拒绝（凭据/验证码类）连续 N 次即降级通知
	degradedAfterFails = 3
	// maxBackoff 失败指数退避封顶（间隔 1h 时 1h→2h→4h→6h 封顶）
	maxBackoff = 6 * time.Hour
)

type poller struct {
	e    *Engine
	uid  int64
	mu   sync.Mutex
	ctx  context.Context
	stop context.CancelFunc
	kick chan struct{}

	client         Client
	consecFails    int
	failedNotified bool
	degraded       bool // 登录链连续失败（疑似验证码/凭据问题），已通知用户
	lastError      string
	alerts         map[int]alertState // type → 滞回状态（内存即可，重启回 armed）
}

type alertState int

const (
	alertArmed alertState = iota
	alertAlerted
)

func newPoller(e *Engine, uid int64) *poller {
	return &poller{e: e, uid: uid, kick: make(chan struct{}, 1), alerts: map[int]alertState{}}
}

func (p *poller) cancel() {
	if p.stop != nil {
		p.stop()
	}
}

func (p *poller) trigger() {
	select {
	case p.kick <- struct{}{}:
	default:
	}
}

func (p *poller) run(parent context.Context) {
	p.ctx, p.stop = context.WithCancel(parent)
	defer p.cancel()

	// 启动即先查一次（配置齐备时），随后对齐到轮询网格（默认 1h=整点）
	delay := time.Duration(0)
	for {
		select {
		case <-p.ctx.Done():
			return
		case <-time.After(delay):
		case <-p.kick:
		}
		p.pollOnceSafely(p.ctx)
		delay = p.nextDelay()
	}
}

// pollOnceSafely 单次轮询的 panic 隔离：恢复后记录一次失败（进入退避节奏），
// 循环继续——此前 recover 挂在 run 的 defer 上，恢复即退出整个轮询协程，
// 守护会静默死亡直到下次配置变更触发 Reload
func (p *poller) pollOnceSafely(ctx context.Context) {
	defer func() {
		if r := recover(); r != nil {
			p.e.log.Error("poller(%d) panic 已恢复: %v", p.uid, r)
			p.client = nil
			p.recordFailure(fmt.Errorf("内部错误(panic): %v", r), false)
		}
	}()
	p.pollOnce(ctx)
}

// timeToNextInterval 距下一个轮询网格点的时长（Unix 纪元锚定，纪元与整点对齐）：
// interval=1h → 下一个整点（UTC 整点 = 北京整点），样本时间戳落在 XX:00；
// interval=10m → 每小时的 6 等分点（XX:00/10/20/30/40/50）；任意间隔均为
// 无漂移的固定网格。自定义 GUARDIAN_POLL_INTERVAL 与默认 1h 同一套对齐规则。
func timeToNextInterval(now time.Time, interval time.Duration) time.Duration {
	if interval <= 0 {
		interval = time.Hour
	}
	next := now.Truncate(interval).Add(interval)
	return next.Sub(now)
}

func (p *poller) nextDelay() time.Duration {
	p.mu.Lock()
	fails := p.consecFails
	p.mu.Unlock()
	if fails == 0 {
		// 成功：等到下一个轮询网格点（见 timeToNextInterval），
		// 自定义 interval 同样生效；时钟异常（NTP 回拨）产生非正时长时回退到 interval
		d := timeToNextInterval(time.Now(), p.e.interval)
		if d <= 0 {
			d = p.e.interval
		}
		return d
	}
	// 失败：指数退避 interval * 2^(fails-1)，封顶 6h；恢复成功后自然回归整点
	d := p.e.interval * time.Duration(1<<uint(min(fails, 10)))
	if d > maxBackoff || d <= 0 {
		d = maxBackoff
	}
	return d
}

func (p *poller) pollOnce(ctx context.Context) {
	if ctx.Err() != nil {
		return
	}
	watch, err := p.e.store.GetWatch()
	if err != nil {
		return // 配置刚被删，等 Reload 回收
	}
	encCreds, err := p.e.store.GetCredentials()
	if err != nil {
		return
	}

	// 1. 解密凭据（只在登录瞬间；工厂内登录失败即释放）
	password, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{
		EncDEK: encCreds.EncDEK, Body: encCreds.EncPassword,
	}, p.e.kek)
	if err != nil {
		p.recordFailure(fmt.Errorf("凭据解密失败（KEK 轮换后遗留？）: %w", err), true)
		return
	}
	creds := ResolvedCredentials{SCUUsername: encCreds.SCUUsername, SCUPassword: string(password)}

	// 2. 会话（无会话则登录建立）
	if p.client == nil {
		client, err := p.e.factory(ctx, creds)
		if err != nil {
			// 登录被服务端拒绝（凭据/验证码问题）才算登录链失败；
			// 网络超时等传输错误只退避，不打扰用户
			var loginRejected *scu.LoginError
			p.recordFailure(err, errors.As(err, &loginRejected))
			return
		}
		p.client = client
		p.mu.Lock()
		wasDegraded := p.degraded
		p.degraded = false
		p.mu.Unlock()
		if wasDegraded {
			p.pushUser(ctx, notify.ElectricityGuard, "守护已恢复", "登录链已重新建立，电费查询继续。")
		}
		p.e.store.Audit(p.uid, "session_established", creds.SCUUsername)
	}

	// 3. 查询各 type
	var types []int
	if err := json.Unmarshal([]byte(watch.Types), &types); err != nil || len(types) == 0 {
		types = []int{1, 2}
	}
	results := make(map[int]payapp.RoomInfo, len(types))
	var queryErr error
	for _, typ := range types {
		info, err := p.client.Query(ctx, watch.CusNo, watch.CusName, typ)
		if err != nil {
			queryErr = fmt.Errorf("type=%d 查询失败: %w", typ, err)
			break
		}
		results[typ] = info
	}
	if queryErr != nil {
		// 会话报废：丢弃待全量重登（payapp 层 relay 自愈已试过一次）
		p.client = nil
		p.recordFailure(queryErr, false)
		return
	}

	// 4. 全部成功：写样本 + 告警评估 + 复位
	now := time.Now().UnixMilli()
	for _, typ := range types {
		info := results[typ]
		// 样本按【请求的 type】为维度键（实测服务端回显 data.type 与请求不一致）
		_ = p.e.store.InsertSample(&store.Sample{
			UserID: p.uid, RoomKey: watch.RoomKey, Type: typ,
			Ts: now, Balance: info.Balance, Price: info.Price, Source: "cloud",
		})
		p.evaluateAlert(ctx, watch, typ, info.Balance)
	}
	p.mu.Lock()
	p.consecFails = 0
	p.failedNotified = false
	p.lastError = ""
	p.mu.Unlock()
}

// recordFailure loginChain=true 表示失败发生在登录链（工厂建立会话阶段），
// 连续 3 次即判定凭据/验证码问题进入降级；查询失败只累计退避与守护异常通知。
func (p *poller) recordFailure(err error, loginChain bool) {
	p.mu.Lock()
	p.consecFails++
	p.lastError = err.Error()
	fails := p.consecFails
	notified := p.failedNotified
	wasDegraded := p.degraded
	needDegraded := loginChain && fails >= degradedAfterFails && !wasDegraded
	p.mu.Unlock()

	p.e.store.Audit(p.uid, "poll_failure", err.Error())
	p.e.log.Warn("poller(%d) 连续失败 %d 次: %v", p.uid, fails, err)

	if needDegraded {
		p.mu.Lock()
		p.degraded = true
		// 降级推送已覆盖本次失败的含义，同刻不再叠加「守护异常」
		p.failedNotified = true
		p.mu.Unlock()
		p.pushUser(p.ctx, notify.ElectricityGuard, "电费守护需要处理",
			"登录连续失败："+err.Error()+"。请打开 App 检查统一认证密码是否已更改。")
		notified = true
	}
	if fails >= failureNotifyThreshold && !notified {
		p.mu.Lock()
		p.failedNotified = true
		p.mu.Unlock()
		p.e.notifier.Notify(p.ctx, FailureMessage(fails))
	}
}

// evaluateAlert 低额滞回：armed →(低于阈值)推送→ alerted →(回到阈值+带)→ armed。
// 每类各自独立滞回，避免充值后重复轰炸。默认 1h 轮询下告警延迟至多 1 小时。
func (p *poller) evaluateAlert(ctx context.Context, watch *store.Watch, typ int, balance float64) {
	typeName := "照明"
	if typ == payapp.TypeAC {
		typeName = "空调"
	}
	p.mu.Lock()
	state, seen := p.alerts[typ]
	if !seen {
		state = alertArmed
	}
	p.mu.Unlock()

	switch state {
	case alertArmed:
		if balance < watch.ThresholdYuan {
			p.e.notifier.Notify(ctx, LowBalanceMessage(typeName, balance, watch.ThresholdYuan))
			p.mu.Lock()
			p.alerts[typ] = alertAlerted
			p.mu.Unlock()
			p.e.store.Audit(p.uid, "alert_low_balance",
				fmt.Sprintf("type=%d balance=%.2f threshold=%.0f", typ, balance, watch.ThresholdYuan))
		}
	case alertAlerted:
		if balance > watch.ThresholdYuan+p.e.margin {
			p.mu.Lock()
			p.alerts[typ] = alertArmed
			p.mu.Unlock()
			p.e.store.Audit(p.uid, "alert_rearmed", fmt.Sprintf("type=%d balance=%.2f", typ, balance))
		}
	}
}

// LowBalanceMessage 低额提醒文案（开发者页推送测试复用同一模板）
func LowBalanceMessage(typeName string, balance, threshold float64) notify.Message {
	return notify.Message{Category: notify.ElectricityLow, Title: "电费余额不足",
		Body: fmt.Sprintf("%s余额 %.2f 度，已低于 %.0f 度，请及时充值。", typeName, balance, threshold)}
}

// FailureMessage 连续查询失败提醒文案
func FailureMessage(fails int) notify.Message {
	return notify.Message{Category: notify.ElectricityGuard, Title: "电费守护异常",
		Body: fmt.Sprintf("已连续 %d 次查询失败，恢复后将自动通知。", fails)}
}

// pushUser 经通知中心推送（Bark 未配置或该类提醒已关闭时由通知中心丢弃）
func (p *poller) pushUser(ctx context.Context, category notify.Category, title, body string) {
	p.e.notifier.Notify(ctx, notify.Message{Category: category, Title: title, Body: body})
}

// MARK: - 生产会话工厂（scu 登录 + payapp 中继）

// NewProductionClientFactory 真实链路：登录 → bind → payapp 中继。
// 查询期失效自愈已内置于 payapp.QueryRoomInfo（重 relay 一次）；
// 再失效由 poller 丢弃 client 全量重建。
func NewProductionClientFactory(ocrURL string, log httpclient.Logger) ClientFactory {
	return func(ctx context.Context, creds ResolvedCredentials) (Client, error) {
		scuClient := scu.New(ocr.NewSidecar(ocrURL).Recognize, log)
		accessToken, err := scuClient.Login(ctx, creds.SCUUsername, creds.SCUPassword, 3)
		if err != nil {
			return nil, err
		}
		shared, err := scuClient.BindSession(ctx, accessToken)
		if err != nil {
			return nil, err
		}
		if err := payapp.Relay(ctx, shared, accessToken); err != nil {
			return nil, err
		}
		return &sessionClient{shared: shared, token: accessToken, log: log}, nil
	}
}

type sessionClient struct {
	shared *httpclient.CookieClient
	token  string
	log    httpclient.Logger
}

func (s *sessionClient) Query(ctx context.Context, cusNo, cusName string, typ int) (payapp.RoomInfo, error) {
	info, err := payapp.QueryRoomInfo(ctx, s.shared, s.token, cusNo, cusName, typ)
	if err != nil && errors.Is(err, payapp.ErrUnauthenticated) {
		// relay 自愈仍失败 → 会话报废，交给 poller 全量重建
		s.log.Warn("会话失效（relay 自愈未成功），待全量重建")
	}
	return info, err
}
