package chingaoguard

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// 校园跑提醒：定时开始/未能开始/跳过、提交结果；手动开始不推送（结果在 App 内直接显示）。
func TestScheduledRunAnnouncements(t *testing.T) {
	e, _, now, c := setup(t)
	pusher := &recordingPusher{}
	e.notifier = pusher
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(pusher.bodies) != 1 || !strings.Contains(pusher.bodies[0], "定时跑步已开始，预计 19:32 提交成绩") {
		t.Fatalf("定时开始应推送预计提交时刻: %q", pusher.bodies)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(pusher.bodies) != 2 || !strings.Contains(pusher.bodies[1], "等待创高审核") {
		t.Fatalf("入库后应推送结果: %q", pusher.bodies)
	}
}

func TestScheduledRunFailureAndSkipAnnouncements(t *testing.T) {
	e, f, _, c := setup(t)
	pusher := &recordingPusher{}
	e.notifier = pusher
	f.allowed = false
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	for range 3 {
		if err := e.tick(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if len(pusher.bodies) != 1 || !strings.Contains(pusher.bodies[0], "今天的定时跑步未能开始：当前不在场地允许运动时段") {
		t.Fatalf("定时失败只推送一次并说明原因: %q", pusher.bodies)
	}

	e2, _, _, c2 := setup(t)
	pusher2 := &recordingPusher{}
	e2.notifier = pusher2
	if _, err := e2.Start(context.Background(), "manual"); err != nil {
		t.Fatal(err)
	}
	if len(pusher2.bodies) != 0 {
		t.Fatalf("手动开始不推送: %q", pusher2.bodies)
	}
	c2.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	if err := e2.SetConfig(c2); err != nil {
		t.Fatal(err)
	}
	if err := e2.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(pusher2.bodies) != 1 || !strings.Contains(pusher2.bodies[0], "已跳过") {
		t.Fatalf("定时与手动重叠应推送跳过: %q", pusher2.bodies)
	}
}

func TestManualRunSubmitFailureAnnounced(t *testing.T) {
	e, f, now, _ := setup(t)
	pusher := &recordingPusher{}
	e.notifier = pusher
	f.judgment = json.RawMessage(`[{"isvalid":-1}]`)
	if _, err := e.Start(context.Background(), "manual"); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(pusher.bodies) != 1 || !strings.Contains(pusher.bodies[0], "本次跑步未能提交：创高预判第 1 项未通过") {
		t.Fatalf("提交阶段失败应推送: %q", pusher.bodies)
	}
	// 失败后不再重复推送
	if err := e.tick(context.Background()); err != nil || len(pusher.bodies) != 1 {
		t.Fatalf("终态不应重复推送: %q %v", pusher.bodies, err)
	}
}
