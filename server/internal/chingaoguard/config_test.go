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
	if next := c.Schedule.next(*now, e.jitterSeed, nil); next != time.Date(2026, 10, 23, 19, 30, 0, 0, beijing).UnixMilli() {
		t.Fatalf("下次运行时间错误: %d", next)
	}
	*now = time.Date(2026, 10, 23, 11, 31, 0, 0, time.UTC)
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatal("错过的定时分钟不追补")
	}
	if c.Schedule.next(*now, e.jitterSeed, nil) != 0 {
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
		{JitterMinutes: 10}, {Enabled: true, Time: "19:30", Weekdays: []int{1}, JitterMinutes: -1},
		{Enabled: true, Time: "19:30", Weekdays: []int{1}, JitterMinutes: MaxJitterMinutes + 1},
		{Enabled: true, Time: "00:10", Weekdays: []int{1}, JitterMinutes: 15},
		{Enabled: true, Time: "23:50", Weekdays: []int{1}, JitterMinutes: 10},
	} {
		c.Schedule = s
		if err := e.SetConfig(c); err == nil {
			t.Fatalf("不应接受无效定时: %+v", s)
		}
	}
}

func TestConfigAcceptsJitterWithinDay(t *testing.T) {
	e, _, _, c := setup(t)
	for _, s := range []Schedule{
		{Enabled: true, Time: "00:15", Weekdays: []int{1}, JitterMinutes: 15},
		{Enabled: true, Time: "23:44", Weekdays: []int{1}, JitterMinutes: 15},
		{Enabled: true, Time: "19:30", Weekdays: []int{1}, JitterMinutes: MaxJitterMinutes},
	} {
		c.Schedule = s
		if err := e.SetConfig(c); err != nil {
			t.Fatalf("应接受同日内的波动窗口: %+v / %v", s, err)
		}
	}
}

func TestScheduleJitterIsBoundedStableAndSpread(t *testing.T) {
	s := Schedule{Enabled: true, Time: "19:30", Weekdays: []int{1, 2, 3, 4, 5, 6, 7}, JitterMinutes: 15}
	seed, other := jitterSeed(make([]byte, 32)), jitterSeed([]byte("another-kek-another-kek-another!"))
	day := time.Date(2026, 9, 1, 0, 0, 0, 0, beijing)
	offsets := map[int64]bool{}
	var early, late, differs int
	for i := range 365 {
		date := day.AddDate(0, 0, i)
		planned, ok := s.at(date, seed)
		again, _ := s.at(date.Add(13*time.Hour), seed) // 同一北京日任意时刻取到同一计划
		if !ok || !planned.Equal(again) {
			t.Fatalf("同日计划时刻必须稳定: %v / %v", planned, again)
		}
		base := time.Date(date.Year(), date.Month(), date.Day(), 19, 30, 0, 0, beijing)
		offset := planned.Sub(base)
		if offset < -15*time.Minute || offset > 15*time.Minute || planned.Nanosecond() != 0 {
			t.Fatalf("波动越界: %v", offset)
		}
		offsets[int64(offset/time.Second)] = true
		if offset < -5*time.Minute {
			early++
		} else if offset > 5*time.Minute {
			late++
		}
		if p, _ := s.at(date, other); !p.Equal(planned) {
			differs++
		}
	}
	if len(offsets) < 300 || early < 80 || late < 80 {
		t.Fatalf("波动应在窗口内铺开: 不同偏移 %d 个，提前 %d 天，推后 %d 天", len(offsets), early, late)
	}
	if differs < 360 {
		t.Fatalf("不同实例的波动应互不相同: %d", differs)
	}
	s.JitterMinutes = 0
	if planned, _ := s.at(day, seed); !planned.Equal(time.Date(2026, 9, 1, 19, 30, 0, 0, beijing)) {
		t.Fatal("不波动时必须准点")
	}
}

func TestJitteredScheduleStartsAtPlannedSecond(t *testing.T) {
	e, f, now, c := setup(t)
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}, JitterMinutes: 20}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	friday := time.Date(2026, 10, 16, 0, 0, 0, 0, beijing)
	planned, _ := c.Schedule.at(friday, e.jitterSeed)
	*now = friday.Add(9 * time.Hour) // 当天早上：下一次就是今天的计划时刻
	if status, err := e.Status(); err != nil || status.NextRunAt != planned.UnixMilli() {
		t.Fatalf("下次时刻应为今天的波动后时刻: %d / %v", status.NextRunAt, err)
	}
	*now = planned.Add(-time.Second)
	if err := e.tick(context.Background()); err != nil || f.ids != 0 {
		t.Fatal("计划时刻之前不应启动")
	}
	*now = planned.Add(59 * time.Second)
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatalf("计划时刻起一分钟内应启动: %d / %v", f.ids, err)
	}
	if _, err := e.store.ChingaoRunByKey("schedule/2026-10-16"); err != nil {
		t.Fatal("定时键仍按北京日期")
	}
	nextFriday, _ := c.Schedule.at(friday.AddDate(0, 0, 7), e.jitterSeed)
	if status, err := e.Status(); err != nil || status.NextRunAt != nextFriday.UnixMilli() {
		t.Fatalf("今天已跑过，下次应为下周五: %d / %v", status.NextRunAt, err)
	}
}

func TestNextSkipsDayAlreadyRun(t *testing.T) {
	e, f, now, c := setup(t)
	c.Schedule = Schedule{Enabled: true, Time: "19:30", Weekdays: []int{5}}
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatal("19:30 应启动")
	}
	run, _ := e.store.ChingaoRunByKey("schedule/2026-10-16")
	_, _ = e.Cancel(run.ID)
	// 跑完后把时刻改晚：当天不会再跑，下次时刻不能写成今天
	c.Schedule.Time = "21:00"
	if err := e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	if status, _ := e.Status(); status.NextRunAt != time.Date(2026, 10, 23, 21, 0, 0, 0, beijing).UnixMilli() {
		t.Fatalf("下次时刻应跳过今天: %d", status.NextRunAt)
	}
	*now = time.Date(2026, 10, 16, 21, 0, 0, 0, beijing)
	if err := e.tick(context.Background()); err != nil || f.ids != 1 {
		t.Fatal("同一北京日只跑一次")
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
