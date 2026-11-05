// Package qeguard 综测监控：服务器按设置的间隔（默认 15 分钟，最小 1 分钟）查询综测活动列表。
// 查询时刻按北京时间对齐到间隔的整点再晚 2~3 秒（1 分钟 = 每分钟第 2~3 秒，1 小时 = 整点后 2~3 秒）：
// 活动多在整点开放报名，整点当秒去查常常还查不到。
//   - 新活动：「可参与」列表里出现没见过的活动时推送（首次开启只记录现有活动，不推送）
//   - 自动报名（可选）：之后出现的新活动立即报名；报名尚未开始的活动（含开启前就已出现的）排队，
//     到报名开始后 2~3 秒专门查一次并报名。没报上的在之后几轮查询里重试，共 3 次；结果推送（qe_apply）
//   - 签到/签退：已报名、还没签的活动，按详情里的签到/签退时段在开始时提醒一次，
//     时段截止前 10 分钟仍未签再提醒一次（提醒前先补查一次列表，已签就不打扰）
//
// 不签到、不取消报名。统一认证凭据与电费守护共用（握手时上传的那份）。
package qeguard

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qe"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// API 综测接口（生产 qe.Client；测试注入桩）
type API interface {
	Activities(ctx context.Context, token string, status, page int) (qe.ActivityPage, error)
	Detail(ctx context.Context, token, id string) (qe.Detail, error)
	Apply(ctx context.Context, token, id, role string) (qe.ApplyResult, error)
}

// Authenticator 提供综测 token；fresh=true 时丢弃缓存重新换取
type Authenticator interface {
	Token(ctx context.Context, fresh bool) (string, error)
	Reset()
}

const (
	maxBackoff = 2 * time.Hour
	// loginRejectedDelay 统一认证密码被拒时放慢重试，避免反复用错误密码登录
	loginRejectedDelay = 6 * time.Hour
	tickInterval       = 20 * time.Second
	// pollOffsetMin/pollOffsetSpan 查询时刻在网格点之后的随机延迟 [2s, 3s)
	pollOffsetMin     = 2 * time.Second
	pollOffsetSpan    = time.Second
	availablePages    = 3
	participatedPages = 5
	detailTTL         = 6 * time.Hour
	maxDetailsPerPoll = 20
	// deadlineWarning 时段截止前多久提醒「还没签」；时段短于 minWarnWindow 时只提醒开始
	deadlineWarning = 10 * time.Minute
	minWarnWindow   = 20 * time.Minute
	// failureNoticeAfter/failureNoticeSpan 连续失败至少 4 次、且已持续 1 小时以上才推送一次「暂时无法获取」
	// （15 分钟间隔约 2 小时；1 分钟间隔不会因几分钟的抖动就推送）
	failureNoticeAfter = 4
	failureNoticeSpan  = time.Hour
	seededKey          = "qe_activity_seeded"
	seenRetention      = 90 * 24 * time.Hour
	// maxApplyAttempts 每个活动最多报名几次（每轮查询至多一次）；maxAppliesPerPoll 一轮最多报名几个；
	// maxQueue 待报名队列上限
	maxApplyAttempts  = 3
	maxAppliesPerPoll = 10
	maxQueue          = 50
)

var beijing = time.FixedZone("Asia/Shanghai", 8*60*60)

// slotAfter t 之后（不含 t）的第一个查询网格点：北京时间每天零点起每 interval 一格，跨零点重新对齐
// （间隔整除 24 小时时就是固定网格：1 分钟 = 每分钟整，5 分钟 = XX:00/05/10…，1 小时 = 整点）
func slotAfter(t time.Time, interval time.Duration) time.Time {
	bj := t.In(beijing)
	day := time.Date(bj.Year(), bj.Month(), bj.Day(), 0, 0, 0, 0, beijing)
	next := day.Add((t.Sub(day)/interval + 1) * interval)
	if tomorrow := day.Add(24 * time.Hour); next.After(tomorrow) {
		return tomorrow
	}
	return next
}

// Window 一个已报名、尚未签完的活动的签到/签退时段（持久化，重启后照常提醒）
type Window struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Field    string `json:"field"`
	Method   string `json:"method"` // 签到方式名（拍照签到/位置签到…）
	NeedIn   bool   `json:"need_in"`
	NeedOut  bool   `json:"need_out"`
	DoneIn   bool   `json:"done_in"`
	DoneOut  bool   `json:"done_out"`
	InStart  int64  `json:"in_start"` // 毫秒；0 = 详情未给时段
	InEnd    int64  `json:"in_end"`
	OutStart int64  `json:"out_start"`
	OutEnd   int64  `json:"out_end"`
	// FetchedAt 详情（时段）拉取时刻；CheckedAt 签到状态最近一次由列表确认的时刻
	FetchedAt int64 `json:"fetched_at"`
	CheckedAt int64 `json:"checked_at"`
}

type phase struct {
	kind, label string
	need, done  bool
	start, end  int64
}

func (w Window) phases() []phase {
	return []phase{
		{"in", "签到", w.NeedIn, w.DoneIn, w.InStart, w.InEnd},
		{"out", "签退", w.NeedOut, w.DoneOut, w.OutStart, w.OutEnd},
	}
}

// candidate 待自动报名的活动。只在内存里：重启后下一轮列表会把报名尚未开始的活动重新排队，
// 已开始报名、报过但没成功的不再重试
type candidate struct {
	activity   qe.Activity
	start, end time.Time // 报名时段；零值 = 列表没给
	// applyAt 报名开始 + 2~3 秒：到点专门查一次（入队时报名已开始则为零值）
	applyAt time.Time
	// role/roleText 报名时提交的参与角色（详情 ActionRole 的默认项）；roleKnown 已读过详情
	role, roleText string
	roleKnown      bool
	attempts       int
	lastError      string
	// uncertain 最近一次报名请求没拿到答复（超时等），可能其实已经报上
	uncertain bool
}

// open 现在在报名时段内（时段未知时视为开放）
func (c *candidate) open(now time.Time) bool {
	return (c.start.IsZero() || !now.Before(c.start)) && (c.end.IsZero() || now.Before(c.end))
}

// mode 当前设置下要做的事
type mode struct{ activity, sign, autoApply bool }

func modeOf(s notify.Settings) mode {
	bark := s.Bark.Configured()
	return mode{activity: bark && s.Categories.QEActivity, sign: bark && s.Categories.QESign, autoApply: s.QEAutoApply}
}

// watchNew 需要看「可参与」列表（新活动提醒或自动报名）；自动报名不依赖 Bark
func (m mode) watchNew() bool { return m.activity || m.autoApply }
func (m mode) active() bool   { return m.watchNew() || m.sign }

type callFunc func(fn func(token string) error) error

type Engine struct {
	mu     sync.Mutex
	store  *store.Store
	api    API
	auth   Authenticator
	center notify.Center
	log    httpclient.Logger
	now    func() time.Time
	// offset 查询时刻在网格点之后的延迟（测试固定）
	offset func() time.Duration
	kick   chan struct{}
	wake   chan struct{}

	// interval 排程所用的查询间隔；nextSlot 下一次定时查询的网格点，nextPoll 实际时刻（网格点 + 2~3 秒）
	interval        time.Duration
	nextSlot        time.Time
	nextPoll        time.Time
	lastPollAt      time.Time
	fails           int
	firstFailAt     time.Time
	failureNotified bool
	lastSuccessAt   time.Time
	lastError       string
	seedCleared     bool
	pruneAt         time.Time
	// freshTried 截止提醒前已补查过的提醒键 → 时段结束时刻（补查失败也照常提醒，不每 20 秒重查）
	freshTried map[string]int64
	queue      map[string]*candidate
}

func New(st *store.Store, api API, auth Authenticator, center notify.Center, log httpclient.Logger) *Engine {
	return &Engine{
		store: st, api: api, auth: auth, center: center, log: log, now: time.Now,
		offset: func() time.Duration { return pollOffsetMin + rand.N(pollOffsetSpan) },
		kick:   make(chan struct{}, 1), wake: make(chan struct{}, 1),
		freshTried: map[string]int64{}, queue: map[string]*candidate{},
	}
}

// Kick 尽快查询一次（App 报名成功后、保存设置后调用）；不打乱定时网格
func (e *Engine) Kick() {
	for _, ch := range []chan struct{}{e.kick, e.wake} {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

// Reset 删除服务器数据后丢弃缓存的登录态与运行状态
func (e *Engine) Reset() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.auth.Reset()
	e.interval, e.nextSlot, e.nextPoll, e.lastPollAt = 0, time.Time{}, time.Time{}, time.Time{}
	e.fails, e.firstFailAt, e.failureNotified = 0, time.Time{}, false
	e.lastSuccessAt, e.lastError = time.Time{}, ""
	e.seedCleared = false
	e.freshTried = map[string]int64{}
	e.queue = map[string]*candidate{}
}

// Run 睡到下一次定时查询 / 排队活动的报名开始时刻（最长 20 秒，签到提醒按此检查）
func (e *Engine) Run(ctx context.Context) {
	timer := time.NewTimer(0)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
		case <-e.wake:
		}
		e.Tick(ctx)
		timer.Reset(e.untilNextWake())
	}
}

func (e *Engine) untilNextWake() time.Duration {
	e.mu.Lock()
	defer e.mu.Unlock()
	now := e.now()
	wait := tickInterval
	consider := func(at time.Time) {
		if !at.IsZero() && at.Sub(now) < wait {
			wait = max(at.Sub(now), 0)
		}
	}
	consider(e.nextPoll)
	for _, c := range e.queue {
		if c.attempts == 0 && c.applyAt.After(e.lastPollAt) {
			consider(c.applyAt)
		}
	}
	return wait
}

// Tick 到点（或被 Kick、排队活动报名开始、截止提醒前需要补查）时查询，再按已知时段推送签到/签退提醒
func (e *Engine) Tick(ctx context.Context) {
	e.mu.Lock()
	defer e.mu.Unlock()
	now := e.now()
	s := e.center.Settings()
	m := modeOf(s)
	if !m.watchNew() && !e.seedCleared {
		// 关闭期间出现的活动不在下次开启时一股脑推送：重新开启时先静默记录一轮
		_ = e.store.DeleteMeta(seededKey)
		e.seedCleared = true
	}
	if !m.autoApply {
		clear(e.queue) // 关闭自动报名即放弃排队中的活动
	}
	if !m.active() {
		e.nextSlot, e.nextPoll = time.Time{}, time.Time{}
		e.fails, e.firstFailAt, e.failureNotified, e.lastError = 0, time.Time{}, false, ""
		return
	}
	if interval := s.QEPollInterval(); interval != e.interval {
		e.interval = interval
		if !e.nextPoll.IsZero() && e.fails == 0 {
			e.scheduleAfter(now.Add(-pollOffsetMin)) // 改了间隔：按新网格排下一次
		}
	}
	if now.After(e.pruneAt) {
		e.pruneAt = now.Add(24 * time.Hour)
		_ = e.store.PruneQESeen(now.Add(-seenRetention).UnixMilli())
	}
	for key, end := range e.freshTried {
		if end < now.UnixMilli() {
			delete(e.freshTried, key)
		}
	}
	kicked := false
	select {
	case <-e.kick:
		kicked = true
	default:
	}
	windows := e.loadWindows()
	scheduled := !now.Before(e.nextPoll)
	if kicked || scheduled || e.applyDue(now) || (m.sign && e.needsFreshCheck(windows, now)) {
		e.poll(ctx, m, now, scheduled)
		windows = e.loadWindows()
	}
	if m.sign {
		for _, w := range windows {
			for _, p := range w.phases() {
				e.firePhase(ctx, w, p, now)
			}
		}
	}
}

// applyDue 有排队活动的报名在上次查询之后开始了
func (e *Engine) applyDue(now time.Time) bool {
	for _, c := range e.queue {
		if c.attempts == 0 && c.applyAt.After(e.lastPollAt) && !now.Before(c.applyAt) {
			return true
		}
	}
	return false
}

// scheduleAfter 排下一次定时查询：t 之后的第一个网格点 + 2~3 秒
func (e *Engine) scheduleAfter(t time.Time) {
	if e.interval <= 0 {
		e.interval = notify.DefaultQEPollMinutes * time.Minute
	}
	e.nextSlot = slotAfter(t, e.interval)
	e.nextPoll = e.nextSlot.Add(e.offset())
}

// MARK: - 查询

func (e *Engine) poll(ctx context.Context, m mode, now time.Time, scheduled bool) {
	failing := e.fails > 0
	e.lastPollAt = now
	err := e.pollOnce(ctx, m, now)
	done := e.now()
	if err == nil {
		e.fails, e.firstFailAt, e.failureNotified, e.lastError = 0, time.Time{}, false, ""
		e.lastSuccessAt = now
		switch {
		case scheduled:
			// 下一格：晚于刚查过的网格点，且不早于现在（查询耗时超过间隔时跳过错过的格）
			base := done.Add(-pollOffsetMin)
			if base.Before(e.nextSlot) {
				base = e.nextSlot
			}
			e.scheduleAfter(base)
		case failing:
			e.scheduleAfter(done.Add(-pollOffsetMin)) // 从退避中恢复
		}
		// 其余额外查询（App 触发、截止前补查、报名开始时）不打乱定时网格
		return
	}
	e.fails++
	if e.firstFailAt.IsZero() {
		e.firstFailAt = now
	}
	e.lastError = err.Error()
	// 失败退避：间隔 ×2^(n-1)，封顶 2 小时（不短于间隔本身），落在退避之后的第一个网格点
	delay := max(min(e.interval<<min(e.fails-1, 4), maxBackoff), e.interval)
	var rejected *scu.LoginError
	if errors.As(err, &rejected) {
		delay = max(loginRejectedDelay, e.interval)
	}
	e.scheduleAfter(done.Add(delay - e.interval - pollOffsetMin))
	e.log.Warn("综测查询连续失败 %d 次: %v", e.fails, err)
	if e.fails >= failureNoticeAfter && now.Sub(e.firstFailAt) >= failureNoticeSpan && !e.failureNotified {
		e.failureNotified = true
		category := notify.QEApply
		switch {
		case m.sign:
			category = notify.QESign
		case m.activity:
			category = notify.QEActivity
		}
		e.center.Notify(ctx, notify.Message{Category: category, Title: "综测提醒暂时无法获取数据",
			Body: "服务器查询综测失败：" + err.Error() + "。恢复后会自动继续。"})
	}
}

// round 一轮查询的结果：查询结束时（中途出错也一样）统一推送
type round struct {
	tried   map[string]bool // 本轮报过名的活动（每轮至多一次）
	applies int
	details int
	news    []newActivity
	applied []applied
	failed  []*candidate
}

type newActivity struct {
	qe.Activity
	note string // 自动报名的状态（只有一个新活动时写进正文）
}

type applied struct {
	activity qe.Activity
	role     string
}

func (e *Engine) pollOnce(ctx context.Context, m mode, now time.Time) error {
	token, err := e.auth.Token(ctx, false)
	if err != nil {
		return err
	}
	// token 过期时换新 token 重放一次
	call := func(fn func(token string) error) error {
		err := fn(token)
		if !errors.Is(err, qe.ErrUnauthenticated) {
			return err
		}
		if token, err = e.auth.Token(ctx, true); err != nil {
			return err
		}
		return fn(token)
	}
	r := &round{tried: map[string]bool{}}
	defer e.announce(ctx, r)
	if m.autoApply {
		// 报名刚开始的排队活动先报名、再拉列表：抢报时少等几个列表请求
		for _, c := range e.sortedQueue() {
			if c.attempts == 0 && c.open(now) {
				e.apply(ctx, c, call, r)
			}
		}
	}
	if m.watchNew() {
		if err := e.scanAvailable(ctx, m, call, now, r); err != nil {
			return err
		}
	}
	if m.sign {
		var joined []qe.Activity
		for page := 1; page <= participatedPages; page++ {
			var result qe.ActivityPage
			err := call(func(t string) (err error) {
				result, err = e.api.Activities(ctx, t, qe.StatusParticipated, page)
				return err
			})
			if err != nil {
				return err
			}
			joined = append(joined, result.Items...)
			if page >= result.TotalPages {
				break
			}
		}
		return e.refreshWindows(ctx, joined, call, now)
	}
	return nil
}

func (e *Engine) announce(ctx context.Context, r *round) {
	if len(r.news) > 0 {
		e.center.Notify(ctx, newActivityMessage(r.news))
	}
	if len(r.applied) > 0 {
		e.center.Notify(ctx, appliedMessage(r.applied))
	}
	for _, c := range r.failed {
		e.center.Notify(ctx, applyFailedMessage(c))
	}
}

// scanAvailable 逐页读「可参与」列表：登记见过的活动，首次（或重新开启后）只记录；
// 之后列表里没见过、报名未截止的活动即为新活动。开启自动报名时顺带维护待报名队列。
// 每页处理完再拉下一页：新活动在第一页时不必等后面几页就报名
func (e *Engine) scanAvailable(ctx context.Context, m mode, call callFunc, now time.Time, r *round) error {
	seeded, _ := e.store.GetMeta(seededKey)
	listed := map[string]bool{}
	complete := false
	for page := 1; page <= availablePages; page++ {
		var result qe.ActivityPage
		err := call(func(t string) (err error) {
			result, err = e.api.Activities(ctx, t, qe.StatusAvailable, page)
			return err
		})
		if err != nil {
			return err
		}
		ids := make([]string, 0, len(result.Items))
		for _, item := range result.Items {
			if item.ID != "" {
				ids = append(ids, item.ID)
			}
		}
		fresh, err := e.store.AddQESeen(ids)
		if err != nil {
			return err
		}
		isFresh := map[string]bool{}
		for _, id := range fresh {
			isFresh[id] = true
		}
		for _, item := range result.Items {
			if item.ID == "" || listed[item.ID] {
				continue
			}
			listed[item.ID] = true
			e.consider(ctx, m, item, seeded == "1" && isFresh[item.ID], call, now, r)
		}
		if page >= result.TotalPages {
			complete = true
			break
		}
	}
	if seeded != "1" {
		e.seedCleared = false
		if err := e.store.PutMeta(seededKey, "1"); err != nil {
			return err
		}
	}
	for id, c := range e.queue {
		switch {
		case !c.end.IsZero() && !now.Before(c.end):
			e.drop(c, r) // 报名已截止
		case complete && !listed[id]:
			e.drop(c, r) // 不在列表里了（下架等）
		}
	}
	return nil
}

// consider 处理「可参与」列表里的一项：新活动提醒 + 自动报名（新活动立即报名；报名尚未开始的排队；没报上的重试）
func (e *Engine) consider(ctx context.Context, m mode, item qe.Activity, fresh bool, call callFunc, now time.Time, r *round) {
	start, end, hasBM := qe.ParseRange(item.BMTime)
	c := e.queue[item.ID]
	if c != nil {
		c.activity = item
	}
	if item.SignedUp() {
		if c != nil {
			delete(e.queue, item.ID)
			if c.uncertain {
				// 上次报名请求没收到答复，其实已经报上
				r.applied = append(r.applied, applied{c.activity, c.roleText})
			}
		}
		return
	}
	if hasBM && !end.After(now) {
		if c != nil {
			e.drop(c, r) // 报名已截止
		}
		return
	}
	note := ""
	if m.autoApply {
		switch {
		case c == nil && hasBM && start.After(now):
			// 报名还没开始：排队，到点抢报；先读详情备好参与角色
			if c = e.enqueue(item, start, end, now); c != nil {
				e.prefetchRole(ctx, c, call, r)
			}
		case c == nil && fresh:
			c = e.enqueue(item, start, end, now)
		}
		if c != nil && c.open(now) && !r.tried[item.ID] {
			switch e.apply(ctx, c, call, r) {
			case outcomeApplied, outcomeSignedUp:
				return // 推送「已自动报名」即可，不再单独推送新活动
			case outcomeFailed:
				note = "自动报名未成功（" + c.lastError + "），稍后重试"
			}
		} else if c != nil && c.start.After(now) {
			note = "报名 " + dateTime(c.start) + " 开始，届时自动报名"
		}
	}
	if fresh && m.activity {
		r.news = append(r.news, newActivity{item, note})
	}
}

func (e *Engine) enqueue(item qe.Activity, start, end, now time.Time) *candidate {
	if len(e.queue) >= maxQueue {
		e.log.Warn("综测待自动报名的活动已达 %d 个，跳过「%s」", maxQueue, item.Name)
		return nil
	}
	c := &candidate{activity: item, start: start, end: end}
	if start.After(now) {
		c.applyAt = start.Add(e.offset())
	}
	e.queue[item.ID] = c
	return c
}

func (e *Engine) sortedQueue() []*candidate {
	out := make([]*candidate, 0, len(e.queue))
	for _, c := range e.queue {
		out = append(out, c)
	}
	sort.Slice(out, func(i, j int) bool {
		if !out[i].start.Equal(out[j].start) {
			return out[i].start.Before(out[j].start)
		}
		return out[i].activity.ID < out[j].activity.ID
	})
	return out
}

// prefetchRole 排队时先读详情取参与角色，报名开始时少一个请求；失败无妨，报名时再读
func (e *Engine) prefetchRole(ctx context.Context, c *candidate, call callFunc, r *round) {
	if c.roleKnown || r.details >= maxDetailsPerPoll {
		return
	}
	r.details++
	var d qe.Detail
	if err := call(func(t string) (err error) {
		d, err = e.api.Detail(ctx, t, c.activity.ID)
		return err
	}); err == nil {
		c.setRole(d)
	}
}

func (c *candidate) setRole(d qe.Detail) {
	c.roleKnown = true
	if role, ok := d.DefaultRole(); ok {
		c.role, c.roleText = role.Value, role.Text
	}
}

type outcome int

const (
	outcomeFailed   outcome = iota // 没报上，之后重试
	outcomeApplied                 // 报上了
	outcomeSignedUp                // 详情显示已经报名（在 App 里自己报的）
	outcomeGaveUp                  // 多次没报上，已放弃
	outcomeDeferred                // 本轮报名数已满，下一轮再报
)

// apply 报名一次：没读过详情时先读（取参与角色，已报名就不再报）
func (e *Engine) apply(ctx context.Context, c *candidate, call callFunc, r *round) outcome {
	id := c.activity.ID
	if r.applies >= maxAppliesPerPoll {
		return outcomeDeferred
	}
	r.tried[id] = true
	r.applies++
	c.attempts++
	if !c.roleKnown {
		var d qe.Detail
		if err := call(func(t string) (err error) {
			d, err = e.api.Detail(ctx, t, id)
			return err
		}); err != nil {
			return e.applyFailed(c, err.Error(), false, r)
		}
		if d.SignedUp() {
			delete(e.queue, id)
			return outcomeSignedUp
		}
		c.setRole(d)
	}
	var res qe.ApplyResult
	err := call(func(t string) (err error) {
		res, err = e.api.Apply(ctx, t, id, c.role)
		return err
	})
	switch {
	case err != nil:
		// 401 换 token 后仍被拒说明没报上；其余（超时、网关错误）结果未知
		return e.applyFailed(c, err.Error(), !errors.Is(err, qe.ErrUnauthenticated), r)
	case !res.OK():
		msg := res.Msg
		if msg == "" {
			msg = fmt.Sprintf("errcode %d", res.Code)
		}
		return e.applyFailed(c, msg, false, r)
	}
	delete(e.queue, id)
	e.store.Audit(store.SingleUserID, "qe_auto_applied", id+" "+c.activity.Name)
	e.log.Info("综测：已自动报名「%s」", c.activity.Name)
	r.applied = append(r.applied, applied{c.activity, c.roleText})
	return outcomeApplied
}

func (e *Engine) applyFailed(c *candidate, msg string, uncertain bool, r *round) outcome {
	c.lastError, c.uncertain = msg, uncertain
	e.log.Warn("综测自动报名「%s」第 %d 次未成功: %s", c.activity.Name, c.attempts, msg)
	if c.attempts >= maxApplyAttempts {
		e.drop(c, r)
		return outcomeGaveUp
	}
	return outcomeFailed
}

// drop 移出待报名队列；报过名却没报上的推送「自动报名失败」
func (e *Engine) drop(c *candidate, r *round) {
	delete(e.queue, c.activity.ID)
	if c.attempts > 0 {
		r.failed = append(r.failed, c)
	}
}

// refreshWindows 用「已参与」列表更新待签活动：签到状态每轮更新，时段（详情）6 小时内不重复拉取
func (e *Engine) refreshWindows(ctx context.Context, joined []qe.Activity, call func(func(string) error) error, now time.Time) error {
	existing := e.loadWindows()
	byID := map[string]Window{}
	for _, w := range existing {
		byID[w.ID] = w
	}
	pending := map[string]bool{}
	details := 0
	for _, a := range joined {
		if a.ID == "" || !a.SignedUp() || (!a.MissingSignIn() && !a.MissingSignOut()) {
			continue
		}
		if _, end, ok := qe.ParseRange(a.ActionTime); ok && end.Before(now.Add(-24*time.Hour)) {
			continue // 活动早已结束
		}
		pending[a.ID] = true
		w, ok := byID[a.ID]
		if !ok {
			w = Window{ID: a.ID}
		}
		w.Name, w.Field = a.Name, a.Field
		w.NeedIn, w.NeedOut = a.IsQD == "1", a.IsQT == "1"
		w.DoneIn, w.DoneOut = a.QDStatus == "1", a.QTStatus == "1"
		w.CheckedAt = now.UnixMilli()
		if (w.FetchedAt == 0 || now.Sub(time.UnixMilli(w.FetchedAt)) > detailTTL) && details < maxDetailsPerPoll {
			details++
			var d qe.Detail
			err := call(func(t string) (err error) {
				d, err = e.api.Detail(ctx, t, a.ID)
				return err
			})
			if err != nil {
				return err
			}
			w.InStart, w.InEnd = rangeMillis(d.QDTime)
			w.OutStart, w.OutEnd = rangeMillis(d.QTTime)
			w.Method = d.QDTypeName
			if d.Field != "" {
				w.Field = d.Field
			}
			w.FetchedAt = now.UnixMilli()
		}
		raw, _ := json.Marshal(w)
		if err := e.store.PutQESignWindow(w.ID, raw); err != nil {
			return err
		}
	}
	for id := range byID {
		if !pending[id] {
			if err := e.store.DeleteQESignWindow(id); err != nil {
				return err
			}
		}
	}
	return nil
}

func rangeMillis(s string) (int64, int64) {
	start, end, ok := qe.ParseRange(s)
	if !ok {
		return 0, 0
	}
	return start.UnixMilli(), end.UnixMilli()
}

func (e *Engine) loadWindows() []Window {
	raw, err := e.store.ListQESignWindows()
	if err != nil {
		e.log.Error("读取综测签到时段失败: %v", err)
		return nil
	}
	out := make([]Window, 0, len(raw))
	for _, data := range raw {
		var w Window
		if json.Unmarshal(data, &w) == nil {
			out = append(out, w)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// MARK: - 签到/签退提醒

func openKey(w Window, p phase) string {
	return fmt.Sprintf("qe-sign/%s/%s/open/%d", w.ID, p.kind, p.start)
}

func dueKey(w Window, p phase) string {
	return fmt.Sprintf("qe-sign/%s/%s/due/%d", w.ID, p.kind, p.end)
}

// warnable 时段足够长、已进入截止前 10 分钟、尚未提醒过
func (e *Engine) warnable(w Window, p phase, now time.Time) bool {
	if !p.need || p.done || p.start == 0 || p.end-p.start < minWarnWindow.Milliseconds() {
		return false
	}
	warnAt := p.end - deadlineWarning.Milliseconds()
	return now.UnixMilli() >= warnAt && now.UnixMilli() < p.end && !e.store.HasNotified(dueKey(w, p))
}

// needsFreshCheck 截止提醒前签到状态还是进入提醒期之前查到的：先补查一次列表，已签就不提醒
func (e *Engine) needsFreshCheck(windows []Window, now time.Time) bool {
	need := false
	for _, w := range windows {
		for _, p := range w.phases() {
			key := dueKey(w, p)
			if !e.warnable(w, p, now) || w.CheckedAt >= p.end-deadlineWarning.Milliseconds() {
				continue
			}
			if _, tried := e.freshTried[key]; !tried {
				e.freshTried[key] = p.end
				need = true
			}
		}
	}
	return need
}

func (e *Engine) firePhase(ctx context.Context, w Window, p phase, now time.Time) {
	if !p.need || p.done || p.start == 0 {
		return
	}
	nowMs := now.UnixMilli()
	if nowMs < p.start || nowMs >= p.end {
		return
	}
	end := time.UnixMilli(p.end)
	if fresh, _ := e.store.MarkNotified(openKey(w, p)); fresh {
		if end.Sub(now) <= deadlineWarning {
			// 发现时已临近截止：合并成一条，不再单独提醒截止
			_, _ = e.store.MarkNotified(dueKey(w, p))
			e.center.Notify(ctx, signMessage(w, p, true))
			return
		}
		e.center.Notify(ctx, signMessage(w, p, false))
		return
	}
	if !e.warnable(w, p, now) {
		return
	}
	_, tried := e.freshTried[dueKey(w, p)]
	if w.CheckedAt < p.end-deadlineWarning.Milliseconds() && !tried {
		return // 等补查结果（本轮 Tick 已触发查询）
	}
	if fresh, _ := e.store.MarkNotified(dueKey(w, p)); fresh {
		e.center.Notify(ctx, signMessage(w, p, true))
	}
}

// MARK: - 文案

func clock(ms int64) string { return time.UnixMilli(ms).In(beijing).Format("15:04") }

func dateTime(t time.Time) string { return t.In(beijing).Format("1月2日 15:04") }

func signMessage(w Window, p phase, deadline bool) notify.Message {
	parts := []string{}
	title := fmt.Sprintf("可以%s了：%s", p.label, w.Name)
	if deadline {
		title = fmt.Sprintf("%s即将截止：%s", p.label, w.Name)
		parts = append(parts, fmt.Sprintf("还没有%s，%s 截止", p.label, clock(p.end)))
	} else {
		parts = append(parts, fmt.Sprintf("%s %s–%s", p.label, clock(p.start), clock(p.end)))
	}
	for _, text := range []string{w.Method, w.Field} {
		if text != "" {
			parts = append(parts, text)
		}
	}
	return notify.Message{Category: notify.QESign, Title: title, Body: strings.Join(parts, " · ")}
}

// activityLines 活动的类型级别、时间地点（新活动与已自动报名共用）
func activityLines(a qe.Activity) []string {
	var lines, meta []string
	for _, text := range []string{a.ActionType, a.TypeName, a.Level} {
		if text != "" {
			meta = append(meta, text)
		}
	}
	if len(meta) > 0 {
		lines = append(lines, strings.Join(meta, " · "))
	}
	if start, _, ok := qe.ParseRange(a.ActionTime); ok {
		line := "活动 " + dateTime(start)
		if a.Field != "" {
			line += " · " + a.Field
		}
		lines = append(lines, line)
	}
	return lines
}

// joinNames 多个活动合并成一条时的正文：最多列 5 个
func joinNames(names []string) string {
	body := strings.Join(names[:min(len(names), 5)], "、")
	if len(names) > 5 {
		body += " 等"
	}
	return body
}

func newActivityMessage(news []newActivity) notify.Message {
	if len(news) == 1 {
		a := news[0]
		lines := activityLines(a.Activity)
		if _, end, ok := qe.ParseRange(a.BMTime); ok {
			lines = append(lines, "报名截止 "+dateTime(end))
		}
		if a.note != "" {
			lines = append(lines, a.note)
		}
		return notify.Message{Category: notify.QEActivity, Title: "综测新活动：" + a.Name, Body: strings.Join(lines, "\n")}
	}
	names := make([]string, len(news))
	for i, a := range news {
		names[i] = a.Name
	}
	return notify.Message{Category: notify.QEActivity, Title: fmt.Sprintf("综测有 %d 个新活动", len(news)), Body: joinNames(names)}
}

const cancelHint = "不需要的话记得在 App 里取消报名"

func appliedMessage(items []applied) notify.Message {
	if len(items) == 1 {
		a := items[0]
		lines := activityLines(a.activity)
		if a.role != "" {
			lines = append(lines, "报名身份："+a.role)
		}
		lines = append(lines, cancelHint)
		return notify.Message{Category: notify.QEApply, Title: "已自动报名：" + a.activity.Name, Body: strings.Join(lines, "\n")}
	}
	names := make([]string, len(items))
	for i, a := range items {
		names[i] = a.activity.Name
	}
	return notify.Message{Category: notify.QEApply, Title: fmt.Sprintf("已自动报名 %d 个综测活动", len(items)),
		Body: joinNames(names) + "\n" + cancelHint}
}

func applyFailedMessage(c *candidate) notify.Message {
	body := fmt.Sprintf("报名 %d 次没有成功：%s", c.attempts, c.lastError)
	if c.uncertain {
		body = "报名请求没有收到答复（" + c.lastError + "），可能已经报上，请在 App 里确认"
	}
	return notify.Message{Category: notify.QEApply, Title: "自动报名失败：" + c.activity.Name, Body: body}
}

// MARK: - 推送测试（开发者页，与正式提醒同一模板）

func sampleActivity(now time.Time) qe.Activity {
	start := now.In(beijing).Truncate(time.Hour).Add(48 * time.Hour)
	layout := "2006-01-02 15:04:05"
	return qe.Activity{
		ID: "sample", Name: "草坪音乐节", ActionType: "美育素质", TypeName: "文艺活动", Level: "院级",
		Field:      "望江校区体育中心",
		ActionTime: start.Format(layout) + "至" + start.Add(2*time.Hour).Format(layout),
		BMTime:     now.In(beijing).Format(layout) + "至" + start.Format(layout),
	}
}

func SampleActivityMessage(now time.Time) notify.Message {
	return newActivityMessage([]newActivity{{Activity: sampleActivity(now)}})
}

// SampleApplyMessage 自动报名成功（报名身份取活动的默认参与角色）
func SampleApplyMessage(now time.Time) notify.Message {
	return appliedMessage([]applied{{sampleActivity(now), "队员"}})
}

// SampleSignMessage deadline=false 为签到开始，true 为截止前提醒
func SampleSignMessage(now time.Time, deadline bool) notify.Message {
	start := now.Truncate(time.Minute)
	if deadline {
		start = start.Add(-20 * time.Minute)
	}
	w := Window{ID: "sample", Name: "草坪音乐节", Field: "望江校区体育中心", Method: "拍照签到", NeedIn: true}
	p := phase{"in", "签到", true, false, start.UnixMilli(), start.Add(30 * time.Minute).UnixMilli()}
	return signMessage(w, p, deadline)
}

// MARK: - 状态

// Status App 通知设置页的「综测」状态行
type Status struct {
	Active        bool   `json:"active"`
	LastSuccessAt int64  `json:"last_success_at"`
	LastError     string `json:"last_error"`
	// PendingSigns 已报名、还有签到/签退未完成的活动数；NextSignAt 最近一个尚未开始的时段
	PendingSigns int   `json:"pending_signs"`
	NextSignAt   int64 `json:"next_sign_at"`
	// NextPollAt 下一次定时查询（毫秒，网格点 + 2~3 秒；0 = 未在查询）
	NextPollAt int64 `json:"next_poll_at"`
	// PendingApplies 待自动报名的活动数；NextApplyAt 其中最早的报名开始时刻（0 = 都已开始报名）
	PendingApplies int   `json:"pending_applies"`
	NextApplyAt    int64 `json:"next_apply_at"`
}

func (e *Engine) Status() Status {
	e.mu.Lock()
	defer e.mu.Unlock()
	out := Status{Active: modeOf(e.center.Settings()).active(), LastError: e.lastError}
	if !e.lastSuccessAt.IsZero() {
		out.LastSuccessAt = e.lastSuccessAt.UnixMilli()
	}
	if out.Active && !e.nextPoll.IsZero() {
		out.NextPollAt = e.nextPoll.UnixMilli()
	}
	now := e.now()
	for _, c := range e.queue {
		out.PendingApplies++
		if start := c.start.UnixMilli(); c.start.After(now) && (out.NextApplyAt == 0 || start < out.NextApplyAt) {
			out.NextApplyAt = start
		}
	}
	nowMs := now.UnixMilli()
	for _, w := range e.loadWindows() {
		pendingHere := false
		for _, p := range w.phases() {
			if !p.need || p.done {
				continue
			}
			pendingHere = true
			if p.start > nowMs && (out.NextSignAt == 0 || p.start < out.NextSignAt) {
				out.NextSignAt = p.start
			}
		}
		if pendingHere {
			out.PendingSigns++
		}
	}
	return out
}
