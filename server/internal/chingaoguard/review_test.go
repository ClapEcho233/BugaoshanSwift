package chingaoguard

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type recordingPusher struct{ bodies []string }

func (p *recordingPusher) Push(_ context.Context, _, _, body string) error {
	p.bodies = append(p.bodies, body)
	return nil
}

const pendingRecords = `[{"sportId":"remote-1","isValid":"1","checkStatus":"0","tip":"提交成功，待审核"}]`

// completedPending 跑完一次并确认入库，此时创高仍待审核（2026-10 实测保存回包形态）。
func completedPending(t *testing.T) (*Engine, *fakeClient, *time.Time, *recordingPusher, *store.ChingaoRun) {
	t.Helper()
	e, f, now, _ := setup(t)
	pusher := &recordingPusher{}
	e.push = pusher
	if err := e.store.PutDevice("device"); err != nil {
		t.Fatal(err)
	}
	save, err := os.ReadFile("testdata/pending-save.json")
	if err != nil {
		t.Fatal(err)
	}
	f.saveResult, f.records = save, json.RawMessage(pendingRecords)
	run, err := e.Start(context.Background(), "review")
	if err != nil {
		t.Fatal(err)
	}
	*now = now.Add(2 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	completed := mustState(t, e, run.ID, "completed")
	if completed.NextReviewAt != now.Add(reviewFirstDelay).UnixMilli() {
		t.Fatalf("待审核入库后应安排 10 分钟后跟进: %d", completed.NextReviewAt)
	}
	if len(pusher.bodies) != 1 || !strings.Contains(pusher.bodies[0], "等待创高审核") {
		t.Fatalf("入库通知应说明仍待审核: %q", pusher.bodies)
	}
	return e, f, now, pusher, completed
}

func tickAt(t *testing.T, e *Engine, now *time.Time, after time.Duration) {
	t.Helper()
	*now = now.Add(after)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func TestPendingReviewFollowedUntilApproved(t *testing.T) {
	e, f, now, pusher, run := completedPending(t)
	calls := f.recordCalls
	tickAt(t, e, now, 5*time.Minute)
	if f.recordCalls != calls {
		t.Fatal("未到跟进时刻不能查询运动列表")
	}
	tickAt(t, e, now, 5*time.Minute)
	pending := mustState(t, e, run.ID, "completed")
	if f.recordCalls != calls+1 || pending.ReviewChecks != 1 || pending.NextReviewAt != now.Add(20*time.Minute).UnixMilli() {
		t.Fatalf("仍待审核时应退避继续跟进: calls=%d %+v", f.recordCalls-calls, pending)
	}
	approved, err := os.ReadFile("testdata/approved-record.json")
	if err != nil {
		t.Fatal(err)
	}
	f.records = approved
	tickAt(t, e, now, 19*time.Minute)
	if f.recordCalls != calls+1 {
		t.Fatal("退避期间不能提前查询")
	}
	tickAt(t, e, now, time.Minute)
	done := mustState(t, e, run.ID, "completed")
	record := decodeRecord(done.Result)
	if !reviewApproved(record) || done.NextReviewAt != 0 || done.Diagnostics.ReviewObservedAt != now.UnixMilli() {
		t.Fatalf("审核通过后应更新记录并停止跟进: %+v", done)
	}
	if len(pusher.bodies) != 2 || !strings.Contains(pusher.bodies[1], "10月16日 19:30 的跑步已通过创高审核") {
		t.Fatalf("审核通过应推送: %q", pusher.bodies)
	}
	var saved map[string]json.RawMessage
	if json.Unmarshal(done.Diagnostics.SaveResult, &saved) != nil || scalar(saved["checkStatus"]) != "0" {
		t.Fatal("跟进只更新 result，不能覆盖保存回包证据")
	}
	tickAt(t, e, now, 3*time.Hour)
	if f.recordCalls != calls+2 || f.saves != 1 || f.ids != 1 {
		t.Fatal("审核结果确定后不再查询，也不能重新提交")
	}
}

func TestReviewTurningInvalidUpdatesState(t *testing.T) {
	e, f, now, pusher, run := completedPending(t)
	f.records = json.RawMessage(`[{"sportId":"remote-1","isValid":"-1","checkStatus":"-2","isValidReason":"24","tip":"数据异常"}]`)
	tickAt(t, e, now, reviewFirstDelay)
	invalid := mustState(t, e, run.ID, "invalid")
	if !strings.Contains(invalid.Error, "数据异常（原因码 24）") || invalid.NextReviewAt != 0 {
		t.Fatalf("审核后无效应转为 invalid 并写明原因: %+v", invalid)
	}
	if len(pusher.bodies) != 2 || !strings.Contains(pusher.bodies[1], "被判为无效") {
		t.Fatalf("审核无效应推送: %q", pusher.bodies)
	}
}

func TestReviewFailureBacksOffWithoutHammering(t *testing.T) {
	e, f, now, _, run := completedPending(t)
	f.recordsError = errors.New("模拟网络错误")
	*now = now.Add(reviewFirstDelay)
	if err := e.tick(context.Background()); err == nil {
		t.Fatal("跟进失败应返回一次错误供日志记录")
	}
	failed := mustState(t, e, run.ID, "completed")
	if failed.ReviewChecks != 1 || failed.NextReviewAt != now.Add(20*time.Minute).UnixMilli() {
		t.Fatalf("失败也要退避: %+v", failed)
	}
	calls := f.recordCalls
	for range 30 {
		tickAt(t, e, now, time.Second)
	}
	if f.recordCalls != calls {
		t.Fatal("失败后不能每秒重试")
	}
}

func TestMissingRecordKeepsFollowingUntilWindowEnds(t *testing.T) {
	e, f, now, _, run := completedPending(t)
	f.records = json.RawMessage(`[]`)
	tickAt(t, e, now, reviewFirstDelay)
	if missing := mustState(t, e, run.ID, "completed"); missing.NextReviewAt == 0 || !reviewPending(decodeRecord(missing.Result)) {
		t.Fatal("暂未列出时保留原记录并继续跟进")
	}
	calls := f.recordCalls
	tickAt(t, e, now, reviewWindow)
	expired := mustState(t, e, run.ID, "completed")
	if f.recordCalls != calls || expired.NextReviewAt != 0 {
		t.Fatalf("超过跟进期限应停止: calls=%d %+v", f.recordCalls-calls, expired)
	}
	e.reviewScanAt = time.Time{}
	tickAt(t, e, now, time.Second)
	if f.recordCalls != calls {
		t.Fatal("停止跟进的任务不能被当作升级前任务重新接管")
	}
}

func TestPendingRunFromBeforeUpgradeIsAdopted(t *testing.T) {
	e, f, now, _, run := completedPending(t)
	// 升级前入库的任务没有跟进字段；重启后内存扫描时刻为零值。
	run.NextReviewAt = 0
	if err := e.store.UpdateChingaoRun(run, "completed"); err != nil {
		t.Fatal(err)
	}
	e.reviewScanAt = time.Time{}
	calls := f.recordCalls
	tickAt(t, e, now, time.Second)
	if f.recordCalls != calls+1 {
		t.Fatal("升级前仍待审核的任务应立即补查一次")
	}
	if adopted := mustState(t, e, run.ID, "completed"); adopted.ReviewChecks != 1 || adopted.NextReviewAt == 0 {
		t.Fatalf("补查后应纳入正常退避: %+v", adopted)
	}
}

func TestManualReconcileRecordsReviewResult(t *testing.T) {
	e, f, now, _, run := completedPending(t)
	f.records = json.RawMessage(`[{"sportId":"remote-1","isValid":"1","checkStatus":"1"}]`)
	*now = now.Add(time.Minute)
	reconciled, err := e.Reconcile(context.Background(), run.ID)
	if err != nil {
		t.Fatal(err)
	}
	if reconciled.NextReviewAt != 0 || reconciled.Diagnostics.ReviewObservedAt != now.UnixMilli() {
		t.Fatalf("手动查询看到审核结果后应停止跟进: %+v", reconciled)
	}
	calls := f.recordCalls
	tickAt(t, e, now, reviewFirstDelay)
	if f.recordCalls != calls {
		t.Fatal("已有审核结果时不再后台查询")
	}
}

func TestReviewDelayBacksOff(t *testing.T) {
	want := []time.Duration{10 * time.Minute, 20 * time.Minute, 40 * time.Minute, 80 * time.Minute, 2 * time.Hour, 2 * time.Hour}
	for checks, expected := range want {
		if got := reviewDelay(checks); got != expected {
			t.Fatalf("第 %d 次跟进后间隔应为 %v，实际 %v", checks, expected, got)
		}
	}
}
