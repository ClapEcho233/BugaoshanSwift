package xkguard

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

// State 持久化的抢课设置：是否在抢、间隔、队列；PlanNumber 是查到的培养方案号（提交表单的 fajhh）
type State struct {
	Running    bool     `json:"running"`
	Interval   float64  `json:"interval"`
	Targets    []Target `json:"targets"`
	PlanNumber string   `json:"plan_number,omitempty"`
}

// 运行阶段
const (
	PhaseIdle    = "idle"    // 没在抢
	PhaseRunning = "running" // 正在查余量
	PhaseWaiting = "waiting" // 选课未开放，等开放（PhaseText 是教务原话）
	PhaseBackoff = "backoff" // 出错退避中（PhaseText 是原因）
)

// Status App 选课页的「守护服务器」状态
type Status struct {
	State
	Phase          string  `json:"phase"`
	PhaseText      string  `json:"phase_text,omitempty"`
	BackoffSeconds float64 `json:"backoff_seconds,omitempty"`
	// Rounds / LastRoundAt 本次启动以来查了几轮、最近一轮的时刻（毫秒）
	Rounds      int   `json:"rounds"`
	LastRoundAt int64 `json:"last_round_at,omitempty"`
	// Selected 最近一轮拿到的已选课程（未拿到时省略）
	Selected []zhjw.SelectedCourse `json:"selected,omitempty"`
	// Log 最近的日志，新的在前
	Log []store.XKLogEntry `json:"log"`
}

// Authenticator 教务会话（生产 SCUAuthenticator）
type Authenticator interface {
	zhjw.Session
	Reset()
}

const (
	// MaxTargets / MaxClassIDs 队列与每门课课序号的上限
	MaxTargets  = 20
	MaxClassIDs = 10
	// StatusLogLimit GET 状态带回的日志条数
	StatusLogLimit = 100
	// idleWait 没在抢时的兜底检查间隔（改动都会唤醒）
	idleWait = time.Hour
)

type Engine struct {
	store    *store.Store
	auth     Authenticator
	rounder  rounder
	notifier notify.Notifier
	log      httpclient.Logger
	now      func() time.Time
	wake     chan struct{}

	mu          sync.Mutex
	state       State
	phase       string
	phaseText   string
	backoff     float64
	rounds      int
	lastRoundAt time.Time
	selected    []zhjw.SelectedCourse
	// 以下只由 Run 协程读写（停止 / 重新开始时在锁内清零）
	authFailures int
	closedNotice string
}

// New ocr 原样返回识别结果（取末 4 位由 zhjw.Selector 做）
func New(st *store.Store, api zhjw.API, ocr func(context.Context, []byte) (string, error),
	auth Authenticator, notifier notify.Notifier, log httpclient.Logger) *Engine {
	e := &Engine{
		store: st, auth: auth, notifier: notifier, log: log, now: time.Now,
		wake:  make(chan struct{}, 1),
		phase: PhaseIdle,
	}
	e.rounder = rounder{
		selector: zhjw.Selector{API: api, OCR: ocr, Sleep: zhjw.SleepContext},
		now:      func() time.Time { return e.now() },
		pending:  map[string]pendingSubmit{},
		backlog:  &backlog{queued: map[string]time.Time{}},
		ready:    &ready{},
	}
	e.state = e.loadState()
	return e
}

func (e *Engine) loadState() State {
	state := State{Interval: DefaultInterval, Targets: []Target{}}
	raw, err := e.store.GetXKState()
	if err != nil {
		if !errors.Is(err, store.ErrNotFound) {
			e.log.Warn("抢课：读取队列失败：%v", err)
		}
		return state
	}
	if err := json.Unmarshal(raw, &state); err != nil {
		e.log.Warn("抢课：队列数据损坏，已忽略：%v", err)
		return State{Interval: DefaultInterval, Targets: []Target{}}
	}
	if state.Targets == nil {
		state.Targets = []Target{}
	}
	state.Interval = ClampInterval(state.Interval)
	return state
}

// persistLocked 保存队列（余量与查询时刻也一并保存，重启后接着显示）
func (e *Engine) persistLocked() {
	raw, err := json.Marshal(e.state)
	if err == nil {
		err = e.store.PutXKState(raw)
	}
	if err != nil {
		e.log.Warn("抢课：保存队列失败：%v", err)
	}
}

func (e *Engine) append(kind, text string) {
	if _, err := e.store.AppendXKLog(e.now().UnixMilli(), kind, text); err != nil {
		e.log.Warn("抢课：写日志失败：%v", err)
	}
}

func (e *Engine) kick() {
	select {
	case e.wake <- struct{}{}:
	default:
	}
}

// MARK: - App 接口

// ErrInvalid 上传的队列或间隔不合法
var ErrInvalid = errors.New("抢课设置无效")

func invalid(format string, args ...any) error {
	return errors.Join(ErrInvalid, fmt.Errorf(format, args...))
}

var (
	classIDPattern = regexp.MustCompile(`^[A-Za-z0-9]{1,8}$`)
	termPattern    = regexp.MustCompile(`^[0-9A-Za-z-]{1,32}$`)
)

func validRef(ref zhjw.ClassRef) bool {
	return zhjw.IsCourseID(ref.CourseID) && len(ref.CourseID) <= 20 && classIDPattern.MatchString(ref.ClassID) &&
		termPattern.MatchString(ref.Term) && len([]rune(ref.Name)) <= 100
}

// normalize 校验并补默认值（App 上传的队列）
func normalize(targets []Target) ([]Target, error) {
	if len(targets) > MaxTargets {
		return nil, invalid("抢课队列最多 %d 门课", MaxTargets)
	}
	out := make([]Target, 0, len(targets))
	seen := map[string]bool{}
	for _, t := range targets {
		t.CourseID, t.Term, t.Name = strings.TrimSpace(t.CourseID), strings.TrimSpace(t.Term), strings.TrimSpace(t.Name)
		if !validRef(zhjw.ClassRef{CourseID: t.CourseID, ClassID: "01", Term: t.Term, Name: t.Name}) {
			return nil, invalid("课程信息无效：%s", t.CourseID)
		}
		if seen[t.CourseID] {
			return nil, invalid("同一门课只能有一个抢课目标：%s", t.CourseID)
		}
		seen[t.CourseID] = true
		if len(t.ClassIDs) == 0 || len(t.ClassIDs) > MaxClassIDs {
			return nil, invalid("「%s」要有 1–%d 个课序号", t.Name, MaxClassIDs)
		}
		ids := map[string]bool{}
		for _, id := range t.ClassIDs {
			if !classIDPattern.MatchString(id) || ids[id] {
				return nil, invalid("「%s」的课序号无效或重复", t.Name)
			}
			ids[id] = true
		}
		if t.DropFirst != nil && !validRef(*t.DropFirst) {
			return nil, invalid("「%s」要先退的课程信息无效", t.Name)
		}
		switch t.Status {
		case "":
			t.Status = StatusActive
		case StatusActive, StatusSucceeded, StatusNeedsAttention:
		default:
			return nil, invalid("未知的目标状态：%s", t.Status)
		}
		out = append(out, t)
	}
	return out, nil
}

// Update App 整体上传队列、间隔与是否在抢（App 是队列的编辑方）
func (e *Engine) Update(targets []Target, interval float64, running bool) error {
	targets, err := normalize(targets)
	if err != nil {
		return err
	}
	interval = ClampInterval(interval)
	e.mu.Lock()
	wasRunning := e.state.Running
	e.state.Targets, e.state.Interval, e.state.Running = targets, interval, running
	active := 0
	for _, t := range targets {
		if t.Active() {
			active++
		}
	}
	switch {
	case running && !wasRunning:
		e.resetLoopLocked()
		e.append(LogInfo, fmt.Sprintf("守护服务器开始抢课：%d 门，间隔 %s 秒", active, formatSeconds(interval)))
		e.log.Info("抢课：开始（%d 门，间隔 %s 秒）", active, formatSeconds(interval))
	case !running && wasRunning:
		e.stopLocked("已停止抢课")
	}
	e.persistLocked()
	e.mu.Unlock()
	e.kick()
	return nil
}

// ClearLog 清空日志
func (e *Engine) ClearLog() error { return e.store.ClearXKLog() }

// Status 当前状态与最近日志
func (e *Engine) Status() (Status, error) {
	e.mu.Lock()
	out := Status{
		State: e.state, Phase: e.phase, PhaseText: e.phaseText, Rounds: e.rounds, Selected: e.selected,
	}
	// 从非 nil 的空切片拷贝：队列为空时也要编码成 []，nil 会编码成 null，App 解不了（2026-12-17 线上「守护服务响应异常」）
	out.Targets = append([]Target{}, e.state.Targets...)
	if e.phase == PhaseBackoff {
		out.BackoffSeconds = e.backoff
	}
	if !e.lastRoundAt.IsZero() {
		out.LastRoundAt = e.lastRoundAt.UnixMilli()
	}
	e.mu.Unlock()
	log, err := e.store.ListXKLog(StatusLogLimit)
	if err != nil {
		return out, err
	}
	out.Log = log
	return out, nil
}

// Reset 删除服务器数据后：丢弃登录态与运行状态（表已由 ClearAccount 清空）
func (e *Engine) Reset() {
	e.mu.Lock()
	e.auth.Reset()
	e.state = State{Interval: DefaultInterval, Targets: []Target{}}
	e.resetLoopLocked()
	e.phase, e.phaseText, e.rounds, e.lastRoundAt, e.selected = PhaseIdle, "", 0, time.Time{}, nil
	e.mu.Unlock()
	e.kick()
}

func (e *Engine) resetLoopLocked() {
	e.authFailures, e.closedNotice, e.backoff = 0, "", 0
}

// stopLocked 停止抢课并记一条日志（队列保留）
func (e *Engine) stopLocked(reason string) {
	e.state.Running = false
	e.phase, e.phaseText = PhaseIdle, ""
	e.resetLoopLocked()
	e.append(LogInfo, reason)
	e.log.Info("抢课：%s", reason)
}

// MARK: - 循环

// Run 在抢时按间隔一轮一轮查；没在抢时睡着，App 改动设置时唤醒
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
		wait := e.Step(ctx)
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		timer.Reset(wait)
	}
}

// Step 查一轮（或在未开放时看一眼选课首页），返回到下一次的等待时长
func (e *Engine) Step(ctx context.Context) time.Duration {
	e.mu.Lock()
	if !e.state.Running {
		e.phase, e.phaseText = PhaseIdle, ""
		e.mu.Unlock()
		return idleWait
	}
	if e.activeCountLocked() == 0 {
		e.stopLocked("队列里的课都处理完了，已停止")
		e.persistLocked()
		e.mu.Unlock()
		return idleWait
	}
	targets := cloneTargets(e.state.Targets)
	plan, interval, closedNotice := e.state.PlanNumber, e.state.Interval, e.closedNotice
	e.mu.Unlock()

	if closedNotice != "" {
		// 未开放时只看选课首页，开放了再查余量
		phase, err := e.rounder.selector.API.FetchPhase(ctx)
		if err != nil {
			return e.failed(ctx, err, interval)
		}
		if !phase.Open() {
			e.mu.Lock()
			e.authFailures, e.backoff = 0, 0 // 看到首页说明登录态是好的：等开放的一夜里过期几次不算「连续」失效
			e.closedNotice, e.phase, e.phaseText = phase.Notice, PhaseWaiting, phase.Notice
			e.mu.Unlock()
			return ClosedCheckDelay(e.now())
		}
		e.mu.Lock()
		e.closedNotice = ""
		e.append(LogInfo, "选课已开放，继续抢课")
		e.mu.Unlock()
	}
	e.mu.Lock()
	e.phase, e.phaseText = PhaseRunning, ""
	e.mu.Unlock()

	out := e.rounder.round(ctx, targets, plan)
	if ctx.Err() != nil {
		e.apply(out)
		return idleWait
	}
	e.apply(out)
	if out.err != nil {
		return e.failed(ctx, out.err, interval)
	}

	e.mu.Lock()
	defer e.mu.Unlock()
	e.authFailures, e.backoff = 0, 0
	delay := PollDelay(e.now(), interval)
	if out.closedNotice != "" {
		if e.closedNotice == "" {
			e.append(LogWarning, fmt.Sprintf("选课未开放：%s，每 %d 秒检查一次（9:30 前后每秒检查）", out.closedNotice, int(ClosedCheckInterval)))
		}
		e.closedNotice, e.phase, e.phaseText = out.closedNotice, PhaseWaiting, out.closedNotice
		delay = ClosedCheckDelay(e.now())
	}
	if e.state.Running && e.activeCountLocked() == 0 {
		e.stopLocked("队列里的课都处理完了，已停止")
		e.persistLocked()
		return idleWait
	}
	return delay
}

func (e *Engine) activeCountLocked() int {
	n := 0
	for _, t := range e.state.Targets {
		if t.Active() {
			n++
		}
	}
	return n
}

func cloneTargets(targets []Target) []Target {
	out := make([]Target, len(targets))
	for i, t := range targets {
		t.ClassIDs = append([]string(nil), t.ClassIDs...)
		if t.DropFirst != nil {
			ref := *t.DropFirst
			t.DropFirst = &ref
		}
		t.Remaining = nil
		out[i] = t
	}
	return out
}

// apply 合并一轮的结果：这一轮期间 App 改过的优先级、换课设置保留，只带回状态与余量；抢到 / 需要处理时推送
func (e *Engine) apply(out roundOutput) {
	e.mu.Lock()
	if out.planNumber != "" {
		e.state.PlanNumber = out.planNumber
	}
	if out.selected != nil {
		e.selected = out.selected
	}
	for _, result := range out.targets {
		if result.CheckedAt == 0 {
			continue // 本轮没处理到
		}
		for i := range e.state.Targets {
			current := &e.state.Targets[i]
			if current.CourseID != result.CourseID {
				continue
			}
			current.Remaining, current.CheckedAt = result.Remaining, result.CheckedAt
			if !result.Active() && current.Active() {
				current.Status, current.SucceededClassID, current.SucceededAt, current.Attention =
					result.Status, result.SucceededClassID, result.SucceededAt, result.Attention
			}
		}
	}
	for _, line := range out.logs {
		e.append(line.kind, line.text)
	}
	e.rounds++
	e.lastRoundAt = e.now()
	e.persistLocked()
	e.mu.Unlock()

	for _, text := range out.succeeded {
		e.notifier.Notify(context.Background(), SuccessMessage(text))
	}
	for _, text := range out.needsAttention {
		e.notifier.Notify(context.Background(), AttentionMessage(text))
	}
}

// isAuthFailure 登录失效（教务会话、统一认证 token、统一认证密码被拒）
func isAuthFailure(err error) bool {
	var login *scu.LoginError
	return errors.Is(err, zhjw.ErrUnauthenticated) || errors.Is(err, scu.ErrUnauthenticated) || errors.As(err, &login)
}

// failed 一轮中途出错：连续 3 次登录失效就停止并推送；其余按间隔翻倍退避（高峰期封顶更低）
func (e *Engine) failed(ctx context.Context, err error, interval float64) time.Duration {
	if ctx.Err() != nil {
		return idleWait
	}
	reason := describe(err, e.now())
	if isAuthFailure(err) {
		e.auth.Reset()
	}
	if errors.Is(err, zhjw.ErrUnreachable) {
		clear(e.rounder.pending) // 教务断线重启后占位没了、旧的 redisKey 也等不到结果：恢复后重新提交
		clear(e.rounder.backlog.queued)
	}
	e.mu.Lock()
	if !e.state.Running {
		e.mu.Unlock()
		return idleWait // 这一轮期间被停止
	}
	if isAuthFailure(err) {
		e.authFailures++
		if e.authFailures >= MaxAuthFailures {
			text := "登录失效，已停止抢课：" + reason
			e.stopLocked(text)
			e.persistLocked()
			e.mu.Unlock()
			e.notifier.Notify(context.Background(), StoppedMessage(text))
			return idleWait
		}
	}
	defer e.mu.Unlock()
	e.backoff = Backoff(e.backoff, interval)
	// 高峰期教务卡顿报错很常见，退避拉到 30 秒会错过名额。限流与登录失效照旧退避：再快只会被限得更久、反复登录
	if InRush(e.now()) && !isAuthFailure(err) && !errors.Is(err, zhjw.ErrRateLimited) {
		e.backoff = min(e.backoff, RushMaxBackoff)
	} else if errors.Is(err, zhjw.ErrUnreachable) && InOpenHours(e.now()) {
		// 开放时段里教务断线重启（2026-12-29 当天两次）：恢复那一刻常有空位，等太久会错过
		e.backoff = min(e.backoff, OutageMaxBackoff)
	}
	e.phase, e.phaseText = PhaseBackoff, reason
	// 等待时长只放在状态里：日志里同一个错连着出现时合并成一条
	e.append(LogWarning, reason+"，自动退避重试")
	return seconds(e.backoff)
}

func describe(err error, now time.Time) string {
	switch {
	case errors.Is(err, zhjw.ErrRateLimited):
		return "教务提示「请勿频繁刷新」"
	case errors.Is(err, zhjw.ErrUnauthenticated):
		return "教务登录已失效"
	case errors.Is(err, zhjw.ErrUnreachable):
		if zhjw.CampusOnlyAt(now) {
			return "教务 23:00–6:00 只能从校园网访问，守护服务器连不上"
		}
		return "连不上教务"
	}
	return err.Error()
}

func formatSeconds(s float64) string {
	if s == float64(int(s)) {
		return fmt.Sprintf("%d", int(s))
	}
	return fmt.Sprintf("%.1f", s)
}

// MARK: - 推送文案（开发者页的推送测试复用同一模板）

func SuccessMessage(text string) notify.Message {
	return notify.Message{Category: notify.CourseSelect, Title: "抢到课了", Body: text}
}

func AttentionMessage(text string) notify.Message {
	return notify.Message{Category: notify.CourseSelect, Title: "抢课需要处理", Body: text}
}

func StoppedMessage(text string) notify.Message {
	return notify.Message{Category: notify.CourseSelect, Title: "抢课已停止", Body: text}
}

// SampleMessage 推送测试的示例：success 抢到 / attention 需要处理
func SampleMessage(kind string) (notify.Message, bool) {
	switch kind {
	case "success":
		return SuccessMessage("换课成功：退掉「计算机网络」02 班，选上「计算机网络」01 班"), true
	case "attention":
		return AttentionMessage("「数据库系统」已停止：与已选课程上课时间冲突"), true
	}
	return notify.Message{}, false
}
