// Package xkguard 守护服务器抢课：App 把抢课队列（每门课按优先级排好的课序号、可选的「抢到前先退」）
// 上传到服务器，服务器按设定间隔查余量、有余量就提交，抢到或需要处理时经 Bark 推送。
// App 关掉、手机锁屏也照常进行。
//
// 抢课只在这里跑（2026-12-16 起 App 不再有本机抢课，原 Swift 版 CourseGrabEngine 已删），规则：
//   - 每个还在抢的目标查一次课程号：想要的课序号已在已选课程里 → 算成功；
//     否则按优先级取第一个有余量的课序号提交
//   - 换课：提交前先退掉指定的已选课程（仍在已选课程里才退）；没选上立刻选回，选不回就停下这门课并提醒
//   - 被教务明确拒绝（冲突、限选、学分上限…）停下这门课；余量不足等下一轮再试
//   - 选课未开放（每天 22:00 后等）时停下这一轮，之后每 15 秒看一次选课首页；临近 9:30 开放时每秒看一次（ClosedCheckDelay）
//   - 限流、网络错误按间隔翻倍退避（封顶 30 秒；刚开放那阵除限流与登录失效外封顶 2 秒，见 InRush）；连续 3 次登录失效就停止抢课
//   - 教务 23:00–6:00 只对校园网开放：服务器在校外时整夜连不上，按网络错误退避，不停止、不登录统一认证，恢复后接着抢
package xkguard

import (
	"context"
	"fmt"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

// 目标状态
const (
	StatusActive         = "active"          // 还在抢
	StatusSucceeded      = "succeeded"       // 已选上
	StatusNeedsAttention = "needs_attention" // 需要用户处理，不再自动重试
)

// Target 一个抢课目标：一门课 + 按优先级排好的课序号（一门课只有一个目标）
type Target struct {
	CourseID string `json:"course_id"`
	// Term 学期号（zxjxjhh），提交时拼进 kcIds
	Term string `json:"term"`
	Name string `json:"name"`
	// ClassIDs 想要的课序号，优先级从高到低
	ClassIDs []string `json:"class_ids"`
	// DropFirst 换课：抢到前先退掉的已选课程
	DropFirst *zhjw.ClassRef `json:"drop_first,omitempty"`
	Status    string         `json:"status"`
	// SucceededClassID / SucceededAt 选上的课序号与时刻（毫秒）
	SucceededClassID string `json:"succeeded_class_id,omitempty"`
	SucceededAt      int64  `json:"succeeded_at,omitempty"`
	// Attention 停下的原因
	Attention string `json:"attention,omitempty"`
	// Remaining / CheckedAt 最近一次查到的余量（课序号 → 余量）与时刻（毫秒）
	Remaining map[string]int `json:"remaining,omitempty"`
	CheckedAt int64          `json:"checked_at,omitempty"`
}

func (t Target) Active() bool { return t.Status == StatusActive }

func (t Target) wants(classID string) bool {
	for _, id := range t.ClassIDs {
		if id == classID {
			return true
		}
	}
	return false
}

// 日志类别
const (
	LogInfo    = "info"
	LogSuccess = "success"
	LogWarning = "warning"
	LogFailure = "failure"
)

type logLine struct{ kind, text string }

// roundOutput 一轮的结果：已处理目标的进展照常带回，中途出错时 err 非空（由循环决定退避还是停止）
type roundOutput struct {
	targets    []Target
	logs       []logLine
	planNumber string
	// selected 本轮最后拿到的已选课程（没拿到为 nil）
	selected     []zhjw.SelectedCourse
	closedNotice string
	err          error
	// succeeded / needsAttention 本轮选上 / 转为需要处理的目标（日志原文，用于推送）
	succeeded      []string
	needsAttention []string
}

func (o *roundOutput) log(kind, text string) { o.logs = append(o.logs, logLine{kind, text}) }

func (o *roundOutput) keep(selected []zhjw.SelectedCourse) {
	if selected != nil {
		o.selected = selected
	}
}

type rounder struct {
	selector zhjw.Selector
	now      func() time.Time
}

func (r rounder) round(ctx context.Context, targets []Target, planNumber string) roundOutput {
	out := roundOutput{targets: targets, planNumber: planNumber}
	for i := range out.targets {
		if !out.targets[i].Active() {
			continue
		}
		stop, err := r.process(ctx, &out.targets[i], &out)
		if err != nil {
			out.err = err
			break
		}
		if stop {
			break
		}
	}
	return out
}

// process 处理一个目标；返回 true 表示本轮到此为止（选课未开放）
func (r rounder) process(ctx context.Context, t *Target, out *roundOutput) (bool, error) {
	list, err := r.selector.API.QueryCourses(ctx, t.CourseID)
	if err != nil {
		return false, err
	}
	if plan := list.PlanNumber(); plan != "" {
		out.planNumber = plan
	}
	out.keep(list.Selected)
	t.Remaining = map[string]int{}
	var classes []zhjw.OfferedClass
	for _, c := range list.Classes {
		if c.CourseID != t.CourseID {
			continue
		}
		classes = append(classes, c)
		if _, seen := t.Remaining[c.ClassID]; !seen {
			t.Remaining[c.ClassID] = c.Remaining
		}
	}
	t.CheckedAt = r.now().UnixMilli()

	// 已经在已选课程里（手动选上、上一轮确认慢了）：直接算成功
	for _, c := range list.Selected {
		if c.CourseID == t.CourseID && t.wants(c.ClassID) {
			r.succeed(t, c.ClassID, out, fmt.Sprintf("「%s」%s 班已在已选课程里", t.Name, c.ClassID))
			return false, nil
		}
	}

	// 按优先级取第一个有余量的课序号
	var candidate *zhjw.OfferedClass
	for _, id := range t.ClassIDs {
		for i := range classes {
			if classes[i].ClassID == id && classes[i].HasSeat() {
				candidate = &classes[i]
				break
			}
		}
		if candidate != nil {
			break
		}
	}
	if candidate == nil {
		return false, nil
	}
	out.log(LogInfo, fmt.Sprintf("「%s」%s 班有余量 %d，提交选课", t.Name, candidate.ClassID, candidate.Remaining))

	// 换课：先退（仍在已选课程里才退）
	var dropped *zhjw.SelectedCourse
	if t.DropFirst != nil {
		if current, ok := list.FindSelected(t.DropFirst.CourseID, t.DropFirst.ClassID); ok {
			report, err := r.selector.Drop(ctx, current, out.planNumber)
			if err != nil {
				return false, err
			}
			out.keep(report.Selected)
			switch report.Outcome.Kind {
			case zhjw.Dropped:
				dropped = &current
				out.log(LogInfo, fmt.Sprintf("已退掉「%s」%s 班", current.Name, current.ClassID))
			case zhjw.DropClosed:
				out.closedNotice = report.Outcome.Message
				return true, nil
			default:
				r.attention(t, out, fmt.Sprintf("退掉「%s」失败：%s", current.Name, report.Outcome.Message))
				return false, nil
			}
		}
	}

	report, err := r.selector.Select(ctx, candidate.Ref(), out.planNumber)
	if err != nil {
		// 退掉旧课后提交出错：先把旧课选回来，再把错误交给循环退避
		if dropped != nil {
			r.rollback(ctx, *dropped, t, out)
		}
		return false, err
	}
	out.keep(report.Selected)
	outcome := report.Outcome
	switch outcome.Kind {
	case zhjw.Selected:
		text := fmt.Sprintf("选上「%s」%s 班（%s）", t.Name, outcome.Hit.ClassID, outcome.Hit.StatusName)
		if dropped != nil {
			text = fmt.Sprintf("换课成功：退掉「%s」%s 班，选上「%s」%s 班", dropped.Name, dropped.ClassID, t.Name, outcome.Hit.ClassID)
		}
		r.succeed(t, outcome.Hit.ClassID, out, text)
	case zhjw.Closed:
		out.closedNotice = outcome.Message
		if dropped != nil {
			r.rollback(ctx, *dropped, t, out)
		}
		return true, nil
	case zhjw.Failed:
		out.log(LogWarning, fmt.Sprintf("「%s」%s 班没选上：%s", t.Name, candidate.ClassID, outcome.Message))
		if dropped != nil {
			r.rollback(ctx, *dropped, t, out)
		}
		if outcome.Failure == zhjw.FailurePermanent && t.Active() {
			r.attention(t, out, outcome.Message)
		}
	case zhjw.Unconfirmed:
		out.log(LogWarning, fmt.Sprintf("「%s」%s 班提交后未确认：%s", t.Name, candidate.ClassID, outcome.Message))
		if dropped != nil {
			r.rollback(ctx, *dropped, t, out)
		}
	}
	return false, nil
}

// rollback 换课没成：把退掉的课选回来。选不回就停下这个目标、提醒用户（不再自动退别的课）。
// 不随抢课停止或服务器退出而中断：退掉的课必须尽力选回
func (r rounder) rollback(ctx context.Context, dropped zhjw.SelectedCourse, t *Target, out *roundOutput) {
	report, err := r.selector.Select(context.WithoutCancel(ctx), dropped.Ref(), out.planNumber)
	if err != nil {
		r.attention(t, out, fmt.Sprintf("已退掉「%s」%s 班，选回时出错：%v", dropped.Name, dropped.ClassID, err))
		return
	}
	out.keep(report.Selected)
	if report.Outcome.Kind == zhjw.Selected {
		out.log(LogInfo, fmt.Sprintf("已选回「%s」%s 班", dropped.Name, dropped.ClassID))
		return
	}
	r.attention(t, out, fmt.Sprintf("已退掉「%s」%s 班，但没能选回：%s", dropped.Name, dropped.ClassID, report.Outcome.Message))
}

func (r rounder) succeed(t *Target, classID string, out *roundOutput, text string) {
	t.Status, t.SucceededClassID, t.SucceededAt, t.Attention = StatusSucceeded, classID, r.now().UnixMilli(), ""
	out.log(LogSuccess, text)
	out.succeeded = append(out.succeeded, text)
}

func (r rounder) attention(t *Target, out *roundOutput, text string) {
	t.Status, t.Attention = StatusNeedsAttention, text
	line := fmt.Sprintf("「%s」已停止：%s", t.Name, text)
	out.log(LogFailure, line)
	out.needsAttention = append(out.needsAttention, line)
}

// MARK: - 节奏

// Intervals 可选的查询间隔（秒）；默认 1 秒
var Intervals = []float64{0.5, 1, 2, 3, 5, 10}

const (
	DefaultInterval = 1.0
	// MaxBackoff 限流与网络错误退避的上限（秒）
	MaxBackoff = 30.0
	// ClosedCheckInterval 选课未开放时看一次选课首页的间隔（秒）
	ClosedCheckInterval = 15.0
	// MaxAuthFailures 连续几次登录失效后停止
	MaxAuthFailures = 3
)

// ClampInterval 限制在 0.5–10 秒
func ClampInterval(interval float64) float64 {
	return min(max(interval, Intervals[0]), Intervals[len(Intervals)-1])
}

// 选课每天北京时间 9:30 开放、先到先得：开放前 30 秒到开放后 5 分钟之间每秒看一次，免得晚一个 ClosedCheckInterval 才开抢
const (
	openHour, openMinute = 9, 30
	openLead             = 30 * time.Second
	openGrace            = 5 * time.Minute
	openCheckInterval    = time.Second
	// rushGrace 开放后多久算高峰：教务卡、常报错，但名额也在这时抢完
	rushGrace = 15 * time.Minute
	// RushMaxBackoff 高峰期出错退避的上限（秒）
	RushMaxBackoff = 2.0
)

var beijing = time.FixedZone("Asia/Shanghai", 8*60*60)

// openingOn now 当天（北京时间）的开放时刻
func openingOn(now time.Time) time.Time {
	now = now.In(beijing)
	return time.Date(now.Year(), now.Month(), now.Day(), openHour, openMinute, 0, 0, beijing)
}

// InRush 是否在开放前后的高峰（9:29:30–9:45）
func InRush(now time.Time) bool {
	open := openingOn(now)
	return !now.Before(open.Add(-openLead)) && now.Before(open.Add(rushGrace))
}

// ClosedCheckDelay 选课未开放时，过多久再看一次选课首页
func ClosedCheckDelay(now time.Time) time.Duration {
	open := openingOn(now)
	from, until := open.Add(-openLead), open.Add(openGrace)
	switch {
	case now.Before(from):
		return min(seconds(ClosedCheckInterval), from.Sub(now)) // 不要一觉睡过密集检查的起点
	case now.Before(until):
		return openCheckInterval
	}
	return seconds(ClosedCheckInterval)
}

// Backoff 出错后的下一次等待：在上一次退避（或设定间隔）基础上翻倍，至少 2 秒、封顶 30 秒
func Backoff(previous, interval float64) float64 {
	if previous <= 0 {
		previous = interval
	}
	return min(max(previous*2, 2), MaxBackoff)
}

func seconds(s float64) time.Duration { return time.Duration(s * float64(time.Second)) }
