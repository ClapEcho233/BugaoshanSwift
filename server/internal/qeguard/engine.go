// Package qeguard 综测提醒：服务器定时（15 分钟）只读查询综测活动列表——
//   - 新活动：「可参与」列表里出现没见过的活动时推送（首次开启只记录现有活动，不推送）
//   - 签到/签退：已报名、还没签的活动，按详情里的签到/签退时段在开始时提醒一次，
//     时段截止前 10 分钟仍未签再提醒一次（提醒前先补查一次列表，已签就不打扰）
//
// 只查询，不报名、不签到。统一认证凭据与电费守护共用（握手时上传的那份）。
package qeguard

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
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

// API 综测只读接口（生产 qe.Client；测试注入桩）
type API interface {
	Activities(ctx context.Context, token string, status, page int) (qe.ActivityPage, error)
	Detail(ctx context.Context, token, id string) (qe.Detail, error)
}

// Authenticator 提供综测 token；fresh=true 时丢弃缓存重新换取
type Authenticator interface {
	Token(ctx context.Context, fresh bool) (string, error)
	Reset()
}

const (
	pollInterval = 15 * time.Minute
	maxBackoff   = 2 * time.Hour
	// loginRejectedDelay 统一认证密码被拒时放慢重试，避免反复用错误密码登录
	loginRejectedDelay = 6 * time.Hour
	tickInterval       = 20 * time.Second
	availablePages     = 3
	participatedPages  = 5
	detailTTL          = 6 * time.Hour
	maxDetailsPerPoll  = 20
	// deadlineWarning 时段截止前多久提醒「还没签」；时段短于 minWarnWindow 时只提醒开始
	deadlineWarning = 10 * time.Minute
	minWarnWindow   = 20 * time.Minute
	// failureNoticeAfter 连续失败这么多次（约 2 小时）推送一次「暂时无法获取」
	failureNoticeAfter = 4
	seededKey          = "qe_activity_seeded"
	seenRetention      = 90 * 24 * time.Hour
)

var beijing = time.FixedZone("Asia/Shanghai", 8*60*60)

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

type Engine struct {
	mu     sync.Mutex
	store  *store.Store
	api    API
	auth   Authenticator
	center notify.Center
	log    httpclient.Logger
	now    func() time.Time
	kick   chan struct{}

	nextPoll        time.Time
	fails           int
	failureNotified bool
	lastSuccessAt   time.Time
	lastError       string
	seedCleared     bool
	pruneAt         time.Time
	// freshTried 截止提醒前已补查过的提醒键 → 时段结束时刻（补查失败也照常提醒，不每 20 秒重查）
	freshTried map[string]int64
}

func New(st *store.Store, api API, auth Authenticator, center notify.Center, log httpclient.Logger) *Engine {
	return &Engine{
		store: st, api: api, auth: auth, center: center, log: log, now: time.Now,
		kick: make(chan struct{}, 1), freshTried: map[string]int64{},
	}
}

// Kick 尽快查询一次（App 报名成功后调用，不必等 15 分钟）
func (e *Engine) Kick() {
	select {
	case e.kick <- struct{}{}:
	default:
	}
}

// Reset 删除服务器数据后丢弃缓存的登录态与运行状态
func (e *Engine) Reset() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.auth.Reset()
	e.nextPoll, e.fails, e.failureNotified = time.Time{}, 0, false
	e.lastSuccessAt, e.lastError = time.Time{}, ""
	e.seedCleared = false
	e.freshTried = map[string]int64{}
}

func (e *Engine) Run(ctx context.Context) {
	ticker := time.NewTicker(tickInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			e.Tick(ctx)
		}
	}
}

// Tick 到点（或被 Kick、截止提醒前需要补查）时查询，再按已知时段推送签到/签退提醒
func (e *Engine) Tick(ctx context.Context) {
	e.mu.Lock()
	defer e.mu.Unlock()
	now := e.now()
	s := e.center.Settings()
	wantActivity := s.Bark.Configured() && s.Categories.QEActivity
	wantSign := s.Bark.Configured() && s.Categories.QESign
	if !wantActivity && !e.seedCleared {
		// 关闭期间出现的活动不在下次开启时一股脑推送：重新开启时先静默记录一轮
		_ = e.store.DeleteMeta(seededKey)
		e.seedCleared = true
	}
	if !wantActivity && !wantSign {
		e.nextPoll, e.fails, e.failureNotified, e.lastError = time.Time{}, 0, false, ""
		return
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
	if kicked || !now.Before(e.nextPoll) || (wantSign && e.needsFreshCheck(windows, now)) {
		e.poll(ctx, wantActivity, wantSign, now)
		windows = e.loadWindows()
	}
	if wantSign {
		for _, w := range windows {
			for _, p := range w.phases() {
				e.firePhase(ctx, w, p, now)
			}
		}
	}
}

// MARK: - 查询

func (e *Engine) poll(ctx context.Context, wantActivity, wantSign bool, now time.Time) {
	err := e.pollOnce(ctx, wantActivity, wantSign, now)
	if err == nil {
		e.fails, e.failureNotified, e.lastError = 0, false, ""
		e.lastSuccessAt = now
		e.nextPoll = now.Add(pollInterval)
		return
	}
	e.fails++
	e.lastError = err.Error()
	delay := min(pollInterval<<min(e.fails-1, 4), maxBackoff)
	var rejected *scu.LoginError
	if errors.As(err, &rejected) {
		delay = loginRejectedDelay
	}
	e.nextPoll = now.Add(delay)
	e.log.Warn("综测查询连续失败 %d 次: %v", e.fails, err)
	if e.fails >= failureNoticeAfter && !e.failureNotified {
		e.failureNotified = true
		category := notify.QEActivity
		if wantSign {
			category = notify.QESign
		}
		e.center.Notify(ctx, notify.Message{Category: category, Title: "综测提醒暂时无法获取数据",
			Body: "服务器查询综测失败：" + err.Error() + "。恢复后会自动继续。"})
	}
}

func (e *Engine) pollOnce(ctx context.Context, wantActivity, wantSign bool, now time.Time) error {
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
	fetch := func(status, pages int) ([]qe.Activity, error) {
		var items []qe.Activity
		for page := 1; page <= pages; page++ {
			var result qe.ActivityPage
			err := call(func(t string) (err error) {
				result, err = e.api.Activities(ctx, t, status, page)
				return err
			})
			if err != nil {
				return nil, err
			}
			items = append(items, result.Items...)
			if page >= result.TotalPages {
				break
			}
		}
		return items, nil
	}
	if wantActivity {
		available, err := fetch(qe.StatusAvailable, availablePages)
		if err != nil {
			return err
		}
		if err := e.checkNewActivities(ctx, available, now); err != nil {
			return err
		}
	}
	if wantSign {
		joined, err := fetch(qe.StatusParticipated, participatedPages)
		if err != nil {
			return err
		}
		return e.refreshWindows(ctx, joined, call, now)
	}
	return nil
}

// checkNewActivities 首次（或重新开启后）只记录现有活动；之后列表里没见过、报名未截止的活动即推送
func (e *Engine) checkNewActivities(ctx context.Context, items []qe.Activity, now time.Time) error {
	ids := make([]string, 0, len(items))
	for _, item := range items {
		if item.ID != "" {
			ids = append(ids, item.ID)
		}
	}
	fresh, err := e.store.AddQESeen(ids)
	if err != nil {
		return err
	}
	if seeded, _ := e.store.GetMeta(seededKey); seeded != "1" {
		e.seedCleared = false
		return e.store.PutMeta(seededKey, "1")
	}
	isFresh := map[string]bool{}
	for _, id := range fresh {
		isFresh[id] = true
	}
	var news []qe.Activity
	for _, item := range items {
		if !isFresh[item.ID] {
			continue
		}
		if _, end, ok := qe.ParseRange(item.BMTime); ok && !end.After(now) {
			continue // 报名已截止
		}
		news = append(news, item)
	}
	if len(news) > 0 {
		e.center.Notify(ctx, newActivityMessage(news))
	}
	return nil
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

func newActivityMessage(news []qe.Activity) notify.Message {
	if len(news) == 1 {
		a := news[0]
		var lines []string
		var meta []string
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
		if _, end, ok := qe.ParseRange(a.BMTime); ok {
			lines = append(lines, "报名截止 "+dateTime(end))
		}
		return notify.Message{Category: notify.QEActivity, Title: "综测新活动：" + a.Name, Body: strings.Join(lines, "\n")}
	}
	names := make([]string, 0, 5)
	for _, a := range news[:min(len(news), 5)] {
		names = append(names, a.Name)
	}
	body := strings.Join(names, "、")
	if len(news) > 5 {
		body += " 等"
	}
	return notify.Message{Category: notify.QEActivity, Title: fmt.Sprintf("综测有 %d 个新活动", len(news)), Body: body}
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
	return newActivityMessage([]qe.Activity{sampleActivity(now)})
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
}

func (e *Engine) Status() Status {
	e.mu.Lock()
	defer e.mu.Unlock()
	s := e.center.Settings()
	out := Status{
		Active:    s.Bark.Configured() && (s.Categories.QEActivity || s.Categories.QESign),
		LastError: e.lastError,
	}
	if !e.lastSuccessAt.IsZero() {
		out.LastSuccessAt = e.lastSuccessAt.UnixMilli()
	}
	now := e.now().UnixMilli()
	for _, w := range e.loadWindows() {
		pendingHere := false
		for _, p := range w.phases() {
			if !p.need || p.done {
				continue
			}
			pendingHere = true
			if p.start > now && (out.NextSignAt == 0 || p.start < out.NextSignAt) {
				out.NextSignAt = p.start
			}
		}
		if pendingHere {
			out.PendingSigns++
		}
	}
	return out
}
