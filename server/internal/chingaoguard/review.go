package chingaoguard

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// 创高保存成功后先返回 isValid=1、checkStatus=0「提交成功，待审核」，审核结果要过一段时间才出现在
// 运动列表（2026-10 实测：通过为 checkStatus=1、tip「有效，纳入考核的跑步次数1次」；无效记录为
// isValid=-1、checkStatus=-2）。入库时仍待审核的任务保持 completed，由后台按退避间隔只读查询运动列表，
// 审核结果出来后更新 result 并推送；只查询，不会重新提交成绩。
const (
	reviewFirstDelay  = 10 * time.Minute
	reviewMaxInterval = 2 * time.Hour
	// 运动结束后最多跟进 7 天，之后只能在任务详情里手动查询。
	reviewWindow    = 7 * 24 * time.Hour
	reviewScanLimit = 20
)

// reviewPending 仅指有效且 checkStatus=0；未收录的审核状态码不跟进，由 App 原样展示。
func reviewPending(record map[string]json.RawMessage) bool {
	return scalar(record["isValid"]) == "1" && scalar(record["checkStatus"]) == "0"
}

func reviewApproved(record map[string]json.RawMessage) bool {
	return scalar(record["isValid"]) == "1" && scalar(record["checkStatus"]) == "1"
}

func decodeRecord(raw json.RawMessage) map[string]json.RawMessage {
	var record map[string]json.RawMessage
	if json.Unmarshal(raw, &record) != nil {
		return nil
	}
	return record
}

// reviewDelay：10 分钟起逐次翻倍，封顶 2 小时。
func reviewDelay(checks int) time.Duration {
	delay := reviewFirstDelay
	for range checks {
		if delay >= reviewMaxInterval {
			break
		}
		delay *= 2
	}
	return min(delay, reviewMaxInterval)
}

// recordOutcome 把运动列表里的记录映射为任务终态；调用方已确认 isValid 为 1 或 -1。
func recordOutcome(record map[string]json.RawMessage) (state, message string) {
	if scalar(record["isValid"]) != "-1" {
		return "completed", ""
	}
	message = "创高将本次运动判为无效"
	if tip := scalar(record["tip"]); tip != "" {
		message += "：" + tip
	}
	// 实测列表与详情使用 isValidReason；兼容旧资料中的 inValidReason。
	reason := scalar(record["isValidReason"])
	if reason == "" {
		reason = scalar(record["inValidReason"])
	}
	if reason != "" {
		message += "（原因码 " + reason + "）"
	}
	return "invalid", message
}

// scheduleReview 在确认入库时安排跟进；手动查询仍待审核时沿用已有的退避安排。
func (e *Engine) scheduleReview(run *store.ChingaoRun, record map[string]json.RawMessage) {
	if !reviewPending(record) {
		run.NextReviewAt = 0
		return
	}
	if run.NextReviewAt == 0 && run.ReviewChecks == 0 {
		run.NextReviewAt = e.now().Add(reviewFirstDelay).UnixMilli()
	}
	if run.NextReviewAt > 0 {
		e.wakeReview(run.NextReviewAt)
	}
}

func (e *Engine) wakeReview(at int64) {
	if t := time.UnixMilli(at); t.Before(e.reviewScanAt) {
		e.reviewScanAt = t
	}
}

// followReviews 跟进已入库待审核的任务，一次运动列表查询覆盖全部到期任务。
// 调用方持有 mu 且没有活动任务；内存里的 reviewScanAt 避免每秒扫描数据库。
func (e *Engine) followReviews(ctx context.Context) error {
	now := e.now()
	if now.Before(e.reviewScanAt) {
		return nil
	}
	// 没有待跟进任务时稍后再看；新任务确认入库时会提前唤醒。
	e.reviewScanAt = now.Add(reviewMaxInterval)
	runs, err := e.store.ChingaoRunsInState("completed", reviewScanLimit)
	if err != nil {
		return err
	}
	var due []*store.ChingaoRun
	for i := range runs {
		run := &runs[i]
		if !reviewPending(decodeRecord(run.Result)) {
			continue
		}
		if now.Sub(time.UnixMilli(run.EndAt)) > reviewWindow {
			if run.NextReviewAt != 0 {
				run.NextReviewAt = 0
				if err := e.transition(run, run.State, run.Error); err != nil {
					return err
				}
			}
			continue
		}
		if run.NextReviewAt == 0 {
			if run.ReviewChecks > 0 {
				continue // 已停止跟进
			}
			run.NextReviewAt = now.UnixMilli() // 升级前入库、仍待审核的任务：立即补查一次
		}
		if now.UnixMilli() < run.NextReviewAt {
			e.wakeReview(run.NextReviewAt)
			continue
		}
		due = append(due, run)
	}
	if len(due) == 0 {
		return nil
	}
	var current string
	raw, err := e.read(ctx, func(a *chingao.Account) (json.RawMessage, error) {
		current = principal(a)
		return e.client.Records(ctx, a)
	})
	var records []map[string]json.RawMessage
	if err == nil && json.Unmarshal(raw, &records) != nil {
		err = fmt.Errorf("创高运动列表格式无效")
	}
	byID := map[string]map[string]json.RawMessage{}
	for _, record := range records {
		byID[scalar(record["sportId"])] = record
	}
	for _, run := range due {
		if err := e.reviewOne(ctx, run, current, byID, err != nil); err != nil {
			return err
		}
	}
	if err != nil {
		return fmt.Errorf("跟进创高审核结果失败，稍后重试: %w", err)
	}
	return nil
}

func (e *Engine) reviewOne(ctx context.Context, run *store.ChingaoRun, current string, byID map[string]map[string]json.RawMessage, failed bool) error {
	run.ReviewChecks++
	if !failed && run.Principal != current {
		run.NextReviewAt = 0 // 不能用其他账号的运动列表确认
		return e.transition(run, run.State, run.Error)
	}
	record := byID[run.SportID]
	valid := scalar(record["isValid"])
	found := !failed && (valid == "1" || valid == "-1")
	if found {
		run.Result, _ = json.Marshal(record)
	}
	if !found || reviewPending(record) {
		// 查询失败、暂未列出或仍待审核：按退避继续跟进
		run.NextReviewAt = e.now().Add(reviewDelay(run.ReviewChecks)).UnixMilli()
		e.wakeReview(run.NextReviewAt)
		return e.transition(run, run.State, run.Error)
	}
	run.NextReviewAt = 0
	ensureDiagnostics(run).ReviewObservedAt = e.now().UnixMilli()
	state, message := recordOutcome(record)
	if err := e.transition(run, state, message); err != nil {
		return err
	}
	e.notifyReview(ctx, run, record)
	return nil
}

func (e *Engine) notifyReview(ctx context.Context, run *store.ChingaoRun, record map[string]json.RawMessage) {
	e.notify(ctx, reviewBody(run, record))
}

func reviewBody(run *store.ChingaoRun, record map[string]json.RawMessage) string {
	when := time.UnixMilli(run.BeginAt).In(beijing).Format("1月2日 15:04")
	body := fmt.Sprintf("%s 的跑步审核状态已更新（审核状态码 %s），请查看记录。", when, scalar(record["checkStatus"]))
	switch {
	case run.State == "invalid":
		body = fmt.Sprintf("%s 的跑步经审核被判为无效，请查看记录。", when)
	case reviewApproved(record):
		body = fmt.Sprintf("%s 的跑步已通过创高审核。", when)
	}
	return body
}

// notify 校园跑类提醒（开关与 Bark 投递由通知中心处理）
func (e *Engine) notify(ctx context.Context, body string) {
	if e.notifier == nil {
		return
	}
	e.notifier.Notify(ctx, notify.Message{Category: notify.Chingao, Title: "校园跑", Body: body})
}
