package chingaoguard

import (
	"context"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
)

func TestBeijingScheduleAndOncePerDay(t *testing.T) {
	e, f, now, c := setup(t)
	if err := e.tick(context.Background()); err != nil || f.ids != 0 {
		t.Fatal("默认关闭定时")
	}
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}, StartDate: "2026-10-16", EndDate: "2026-10-23"}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	// 传入 UTC 绝对时刻，宿主机时区不会影响北京周五 19:30 的归属。
	*now = time.Date(2026, 10, 16, 11, 30, 0, 0, time.UTC)
	for range 3 {
		if err := e.tick(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if f.ids != 1 {
		t.Fatalf("同分钟只能启动一次: %d", f.ids)
	}
	run, err := e.store.ChingaoRunByKey("schedule/2026-10-16")
	if err != nil || run.Source != "schedule" || run.State != "running" {
		t.Fatalf("未保存调度日期: %+v %v", run, err)
	}
	_, _ = e.Cancel(run.ID)
	if err := e.Recover(); err != nil {
		t.Fatal(err)
	}
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatal("重启不能重跑当天任务")
	}
	if next := c.Schedule.next(*now); next != time.Date(2026, 10, 23, 19, 30, 0, 0, beijing).UnixMilli() {
		t.Fatalf("下次运行时间错误: %d", next)
	}
	*now = time.Date(2026, 10, 23, 11, 31, 0, 0, time.UTC)
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatal("错过的定时分钟不追补")
	}
	if c.Schedule.next(*now) != 0 {
		t.Fatal("截止日期后不应继续安排")
	}
}

func TestScheduleFailureDoesNotRetryEverySecond(t *testing.T) {
	e, f, _, c := setup(t)
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	f.allowed = false
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	for range 5 {
		if err := e.tick(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if f.fieldCalls != 1 || f.ids != 0 {
		t.Fatal("同一定时任务失败后不应自动重试")
	}
}

func TestScheduleSkipsOverlappingManualRun(t *testing.T) {
	e, f, _, c := setup(t)
	if _, err := e.Start(context.Background(), "manual"); err != nil {
		t.Fatal(err)
	}
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	run, err := e.store.ChingaoRunByKey("schedule/2026-10-16")
	if err != nil || run.State != "skipped" || f.ids != 1 {
		t.Fatal("定时与手动重叠时应记录跳过")
	}
}

func TestConfigValidation(t *testing.T) {
	e, _, _, c := setup(t)
	for _, s := range []Schedule{
		{Enabled: true}, {Enabled: true, Time: "9:30", Weekdays: []int{1}},
		{Time: "19:30", Weekdays: []int{0}}, {Time: "19:30", Weekdays: []int{1, 1}},
		{Time: "19:30", Weekdays: []int{1}, StartDate: "2026-02-30"},
		{Time: "19:30", Weekdays: []int{1}, StartDate: "2026-10-17", EndDate: "2026-10-16"},
	} {
		c.Schedule = s
		if err := e.SetConfig(c); err == nil {
			t.Fatalf("不应接受无效定时: %+v", s)
		}
	}
}

func TestNaturalDistanceRespectsFieldAndMargin(t *testing.T) {
	for _, minimumKM := range []float64{0, 0.1, 3, 4.5} {
		field := chingao.Field{MinDistanceKM: minimumKM}
		low, high := distanceTargetRange(field, 10000)
		base := minimumKM
		if base == 0 {
			base = 3
		}
		if low != base*1000+20 || high != base*1000+50 {
			t.Fatalf("目标范围错误: %.2f...%.2f", low, high)
		}
		for range 20 {
			target, err := naturalDistanceTarget(field, 10000)
			if err != nil || target < low || target > high {
				t.Fatalf("目标里程越界: %.2f / %v", target, err)
			}
		}
	}
	field := chingao.Field{MinDistanceKM: 3}
	if low, high := distanceTargetRange(field, 3027.9); low != 3020 || high != 3027 {
		t.Fatal("目标余量必须限制在保守可达距离内")
	}
	if _, err := naturalDistanceTarget(field, 3019); err == nil {
		t.Fatal("连最小余量也无法达到时必须在申请运动 ID 前失败")
	}
}
