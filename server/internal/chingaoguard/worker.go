package chingaoguard

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

const maxResumeDelay = 30 * time.Minute

// Run 与 HTTP 请求独立存活；运动等待阶段只读持久化任务，不长期占用请求或协程。
// 应在对外监听前 Recover，随后仅运行一个 Run 循环。
func (e *Engine) Run(ctx context.Context) {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			e.tickSafely(ctx)
		}
	}
}

func (e *Engine) tickSafely(ctx context.Context) {
	defer func() {
		if r := recover(); r != nil {
			e.log.Error("创高守护执行异常，保留任务待恢复: %v", r)
			// 保存阶段可能已产生远端效果；一律不能自动再次发送。
			if err := e.recoverInterrupted(true); err != nil {
				e.log.Error("创高守护恢复失败: %v", err)
			}
		}
	}()
	if err := e.tick(ctx); err != nil && ctx.Err() == nil {
		e.log.Error("创高守护: %v", err)
	}
}

func (e *Engine) Recover() error {
	return e.recoverInterrupted(false)
}

func (e *Engine) recoverInterrupted(afterPanic bool) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	run, err := e.store.ActiveChingaoRun()
	if errors.Is(err, store.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	switch run.State {
	case "preparing":
		err = e.transition(run, "interrupted", "准备阶段进程中断，未提交成绩；请使用新请求标识重新启动")
	case "submitting":
		err = e.transition(run, "unknown", "提交阶段进程中断，结果未知；请查询入库确认，服务端不会重发")
	case "running":
		if afterPanic {
			err = e.transition(run, "interrupted", "提交前发生内部异常，未发送保存请求")
		}
	case "verifying":
		if afterPanic {
			err = e.transition(run, "unconfirmed", "保存已成功，入库确认发生内部异常，请稍后手动核对")
		}
	}
	e.announce(context.Background(), run)
	return err
}

func (e *Engine) tick(ctx context.Context) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	run, err := e.store.ActiveChingaoRun()
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return err
	}
	if err == nil {
		// 每个分支结束后按任务的新状态推送结果（仍在运行/等待确认时不推送）
		switch run.State {
		case "running":
			if e.now().UnixMilli() >= run.EndAt {
				if e.now().Sub(time.UnixMilli(run.EndAt)) > maxResumeDelay {
					err = e.transition(run, "interrupted", "任务结束已超过 30 分钟，不补交过期运动")
				} else {
					err = e.submit(ctx, run)
				}
				e.announce(ctx, run)
				return err
			}
		case "verifying":
			if e.now().UnixMilli() >= run.NextCheckAt {
				err = e.verify(ctx, run, true)
				e.announce(ctx, run)
				return err
			}
		case "submitting":
			// 持久化写回失败时也可能留在这里；下一轮只标记未知，不再次保存。
			err = e.transition(run, "unknown", "提交状态未完成写回，结果未知；请查询入库确认")
			e.announce(ctx, run)
			return err
		case "preparing":
			err = e.transition(run, "interrupted", "准备阶段未完成，未提交成绩")
			e.announce(ctx, run)
			return err
		}
	}
	c, err := e.Config()
	if err != nil {
		return err
	}
	key := c.Schedule.slot(e.now(), e.jitterSeed)
	if key == "" {
		if run == nil {
			return e.followReviews(ctx)
		}
		return nil
	}
	if _, err := e.store.ChingaoRunByKey(key); err == nil {
		return nil
	} else if !errors.Is(err, store.ErrNotFound) {
		return err
	}
	if run != nil {
		// 当天定时点有手动任务正在执行，记录跳过，不在分钟内反复尝试。
		skipped := &store.ChingaoRun{ID: uuid.NewString(), RequestKey: key, Source: "schedule", State: "skipped", CreatedAt: e.now().UnixMilli(), Error: "定时时刻已有任务执行"}
		if err := e.store.InsertChingaoRun(skipped); err != nil {
			return err
		}
		e.notify(ctx, "今天的定时跑步已跳过：当时已有一次跑步正在进行。")
		return nil
	}
	started, err := e.start(ctx, key, "schedule")
	if started != nil {
		e.announceScheduledStart(ctx, started)
	}
	return err
}

func (e *Engine) submit(ctx context.Context, run *store.ChingaoRun) error {
	diagnostics := ensureDiagnostics(run)
	a, err := e.session(ctx)
	if err != nil {
		return e.transition(run, "failed", err.Error())
	}
	if principal(a) != run.Principal {
		return e.transition(run, "failed", "任务账号与当前登录身份不一致")
	}
	// 官方结束序列在正常时钟下先 POST api/l/v6/issue 再预判（TokenIssueUtils.m4487）；
	// 该请求失败不阻断提交，只记诊断。
	if err := e.client.Issue(ctx, a); err != nil && ctx.Err() == nil {
		ensureDiagnostics(run).IssueError = err.Error()
	}
	diagnostics.PrejudgeStartedAt = e.now().UnixMilli()
	if err := e.transition(run, "running", ""); err != nil {
		return err
	}
	judgment, err := e.read(ctx, func(current *chingao.Account) (json.RawMessage, error) {
		if principal(current) != run.Principal {
			return nil, invalid("任务账号与当前登录身份不一致")
		}
		return e.client.Prejudge(ctx, current, run.Payload)
	})
	diagnostics.PrejudgeFinishedAt = e.now().UnixMilli()
	diagnostics.PrejudgeResult = judgment
	if err != nil {
		diagnostics.PrejudgeError = err.Error()
		return e.transition(run, "failed", err.Error())
	}
	if err := passed(judgment); err != nil {
		run.Result = judgment
		return e.transition(run, "failed", err.Error())
	}
	a = e.account // 预判可能重登，保存及传感器必须使用更新后的同一会话。
	if err := ensureSensorPayload(run); err != nil {
		return e.transition(run, "failed", err.Error())
	}
	if err := ctx.Err(); err != nil {
		return err // 保存前关闭服务时仍保持 running，重启后可恢复
	}
	diagnostics.SaveStartedAt = e.now().UnixMilli()
	if err := e.transition(run, "submitting", ""); err != nil {
		return err
	}
	// 官方在保存序列期间把 v1 头换成 MD5(里程字符串)（UploadJsonSports.build 置入 key_v1）。
	var payloadSummary struct {
		Odometer string `json:"odometer"`
	}
	_ = json.Unmarshal(run.Payload, &payloadSummary)
	result, err := e.client.Save(ctx, a, run.Payload, payloadSummary.Odometer)
	diagnostics.SaveFinishedAt = e.now().UnixMilli()
	diagnostics.SaveResult = result
	if err != nil {
		diagnostics.SaveError = err.Error()
		if errors.Is(err, chingao.ErrAuth) {
			e.account = nil
			return e.transition(run, "failed", err.Error()) // 明确被拒，不重发保存。
		}
		var apiError *chingao.APIError
		if errors.As(err, &apiError) && apiError.Code < 500 && apiError.Code != 408 && apiError.Code != 429 {
			return e.transition(run, "failed", err.Error())
		}
		return e.transition(run, "unknown", "保存请求未获得确定结果；请查询入库确认，服务端不会重发")
	}
	run.Result, run.SensorState = result, "pending"
	run.NextCheckAt = e.now().UnixMilli()
	// 先保存远端已接受的事实，再尝试辅助上传。重启不会回到 Save。
	if err := e.transition(run, "verifying", ""); err != nil {
		return err
	}
	if err := e.uploadSensor(ctx, a, run); err != nil {
		return err
	}
	return e.verify(ctx, run, true)
}

func ensureDiagnostics(run *store.ChingaoRun) *store.ChingaoRunDiagnostics {
	if run.Diagnostics == nil {
		run.Diagnostics = &store.ChingaoRunDiagnostics{}
	}
	if run.Diagnostics.PayloadSHA256 == "" && len(run.Payload) > 0 {
		run.Diagnostics.PayloadSHA256 = sha256Hex(run.Payload)
	}
	return run.Diagnostics
}

func sha256Hex(raw []byte) string {
	digest := sha256.Sum256(raw)
	return hex.EncodeToString(digest[:])
}

func ensureSensorPayload(run *store.ChingaoRun) error {
	if len(run.SensorPayload) == 0 {
		samples, err := chingao.SensorSamples(run.Payload)
		if err != nil {
			return err
		}
		run.SensorPayload = samples
	}
	ensureDiagnostics(run).SensorSHA256 = sha256Hex(run.SensorPayload)
	return nil
}

// uploadSensor 的返回错误只代表持久化失败；上游上传失败独立记录，不覆盖保存事实。
func (e *Engine) uploadSensor(ctx context.Context, a *chingao.Account, run *store.ChingaoRun) error {
	diagnostics := ensureDiagnostics(run)
	if err := ensureSensorPayload(run); err != nil {
		run.SensorState, diagnostics.SensorError = "failed", err.Error()
		return e.transition(run, run.State, run.Error)
	}
	diagnostics.SensorStartedAt = e.now().UnixMilli()
	if err := e.transition(run, run.State, run.Error); err != nil {
		return err
	}
	mode, err := e.client.UploadSensor(ctx, a, run.SportID, run.SensorPayload)
	diagnostics.SensorFinishedAt = e.now().UnixMilli()
	diagnostics.SensorError = ""
	if err != nil {
		if errors.Is(err, chingao.ErrAuth) {
			e.account = nil
		}
		run.SensorState, diagnostics.SensorError = "failed", err.Error()
	} else {
		run.SensorState = mode
	}
	return e.transition(run, run.State, run.Error)
}

func scalar(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var n json.Number
	if json.Unmarshal(raw, &n) == nil {
		return n.String()
	}
	return ""
}

func passed(raw json.RawMessage) error {
	var checks []map[string]json.RawMessage
	if json.Unmarshal(raw, &checks) != nil || len(checks) == 0 {
		return errors.New("创高预判返回的数据无效，未提交成绩")
	}
	for i, check := range checks {
		if scalar(check["isvalid"]) != "1" {
			return fmt.Errorf("创高预判第 %d 项未通过，未提交成绩", i+1)
		}
	}
	return nil
}

func (e *Engine) verify(ctx context.Context, run *store.ChingaoRun, automatic bool) error {
	raw, err := e.read(ctx, func(a *chingao.Account) (json.RawMessage, error) {
		if principal(a) != run.Principal {
			return nil, invalid("不能用其他账号确认本次运动")
		}
		return e.client.Records(ctx, a)
	})
	if err == nil {
		var records []map[string]json.RawMessage
		if json.Unmarshal(raw, &records) != nil {
			err = errors.New("创高运动列表格式无效")
		} else {
			for _, record := range records {
				if scalar(record["sportId"]) != run.SportID {
					continue
				}
				valid := scalar(record["isValid"])
				if valid != "1" && valid != "-1" {
					err = errors.New("创高运动有效状态尚不明确")
					break
				}
				wasPending := run.State == "completed" && reviewPending(decodeRecord(run.Result))
				run.Result, _ = json.Marshal(record)
				diagnostics := ensureDiagnostics(run)
				if diagnostics.FirstRecordObservedAt == 0 {
					diagnostics.FirstRecordObservedAt = e.now().UnixMilli()
				}
				if wasPending && !reviewPending(record) {
					diagnostics.ReviewObservedAt = e.now().UnixMilli() // 手动查询先于后台跟进看到审核结果
				}
				if run.SensorState == "pending" || run.SensorState == "" || (!automatic && run.SensorState == "failed") {
					// 保存成功后崩溃，或保存响应丢失时，确认入库后补传辅助数据。
					if err := e.uploadSensor(ctx, e.account, run); err != nil {
						return err
					}
				}
				state, message := recordOutcome(record)
				e.scheduleReview(run, record)
				// 自动确认的结果由 tick 按新状态推送（announce）；手动查询在 App 内直接显示
				return e.transition(run, state, message)
			}
		}
	}
	if !automatic {
		if err == nil {
			return ErrPending
		}
		return err
	}
	run.Checks++
	run.NextCheckAt = e.now().Add(30 * time.Second).UnixMilli()
	message := "已保存，等待运动列表确认"
	if err != nil {
		message = err.Error()
	}
	state := "verifying"
	if run.Checks >= 5 {
		state = "unconfirmed"
		message = "保存已返回成功，但尚未确认入库；请稍后手动查询，服务端不会重发"
	}
	return e.transition(run, state, message)
}

func (e *Engine) Reconcile(ctx context.Context, id string) (*store.ChingaoRun, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	run, err := e.store.GetChingaoRun(id)
	if err != nil {
		return nil, err
	}
	if run.SportID == "" || (run.State != "unknown" && run.State != "unconfirmed" && run.State != "completed" && run.State != "invalid" && run.State != "verifying") {
		return nil, store.ErrConflict
	}
	if err := e.verify(ctx, run, false); err != nil {
		return nil, err
	}
	return run, nil
}

// announce 任务进入终态后推送结果；仍在运行、等待确认或手动取消时不推送
func (e *Engine) announce(ctx context.Context, run *store.ChingaoRun) {
	if body := outcomeBody(run); body != "" {
		e.notify(ctx, body)
	}
}

func outcomeBody(run *store.ChingaoRun) string {
	var body string
	switch run.State {
	case "completed", "invalid":
		record := decodeRecord(run.Result)
		body = "本次运动已提交并确认入库，审核结果请查看创高记录。"
		switch {
		case run.State == "invalid":
			body = "本次运动已入库，但被创高标记为无效，请查看记录。"
		case reviewPending(record):
			body = "本次运动已提交成功，等待创高审核；审核结果出来后会再通知你。"
		case reviewApproved(record):
			body = "本次运动已通过创高审核。"
		}
	case "failed":
		body = "本次跑步未能提交：" + run.Error
	case "unknown":
		body = "本次跑步的提交结果未知，请在 App 中查询入库结果；服务端不会重新提交。"
	case "unconfirmed":
		body = "本次跑步已提交，但暂未在创高记录中确认入库，请稍后在 App 中查询。"
	case "interrupted":
		body = "本次跑步已中断：" + run.Error
	}
	return body
}

// announceScheduledStart 定时任务开始（或准备阶段即失败）时推送；手动开始的结果在 App 内直接显示
func (e *Engine) announceScheduledStart(ctx context.Context, run *store.ChingaoRun) {
	if body := startBody(run); body != "" {
		e.notify(ctx, body)
	}
}

func startBody(run *store.ChingaoRun) string {
	switch run.State {
	case "running":
		end := time.UnixMilli(run.EndAt).In(beijing).Format("15:04")
		return fmt.Sprintf("定时跑步已开始，预计 %s 提交成绩。", end)
	case "failed":
		return "今天的定时跑步未能开始：" + run.Error
	}
	return ""
}

// SampleMessage 开发者页推送测试（与正式提醒同一模板）：started 定时开始 / result 入库待审核 / review 审核通过
func SampleMessage(kind string, now time.Time) (notify.Message, bool) {
	run := &store.ChingaoRun{BeginAt: now.UnixMilli(), EndAt: now.Add(17 * time.Minute).UnixMilli()}
	var body string
	switch kind {
	case "started":
		run.State = "running"
		body = startBody(run)
	case "result":
		run.State, run.Result = "completed", json.RawMessage(`{"isValid":"1","checkStatus":"0"}`)
		body = outcomeBody(run)
	case "review":
		run.State = "completed"
		body = reviewBody(run, map[string]json.RawMessage{"isValid": json.RawMessage(`"1"`), "checkStatus": json.RawMessage(`"1"`)})
	default:
		return notify.Message{}, false
	}
	return notify.Message{Category: notify.Chingao, Title: "校园跑", Body: body}, true
}
