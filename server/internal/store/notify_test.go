package store

import (
	"encoding/json"
	"testing"
)

func TestMarkNotifiedOnce(t *testing.T) {
	s := openTest(t)
	first, err := s.MarkNotified("course/1")
	if err != nil || !first {
		t.Fatalf("首次登记应成功: %v %v", first, err)
	}
	if again, _ := s.MarkNotified("course/1"); again {
		t.Fatal("同一提醒不应登记两次")
	}
	if !s.HasNotified("course/1") || s.HasNotified("course/2") {
		t.Fatal("HasNotified 与登记不一致")
	}
	if err := s.PruneNotified(nowMs() + 1); err != nil || s.HasNotified("course/1") {
		t.Fatalf("过期去重记录应被清理: %v", err)
	}
}

func TestCourseRemindersReplaceAndDue(t *testing.T) {
	s := openTest(t)
	entries := []CourseReminder{
		{StartAt: 1000, EndAt: 2000, Name: "高等数学", Location: "一教A101"},
		{StartAt: 3000, EndAt: 4000, Name: "大学英语"},
		{StartAt: 5000, EndAt: 6000, Name: "体育"},
	}
	if err := s.ReplaceCourseReminders(entries, "2026秋", 42); err != nil {
		t.Fatalf("Replace: %v", err)
	}
	due, err := s.DueCourseReminders(1000, 3000)
	if err != nil || len(due) != 1 || due[0].Name != "大学英语" {
		t.Fatalf("(1000,3000] 只应有大学英语: %+v %v", due, err)
	}
	sum, err := s.CourseReminderSummary(2500)
	if err != nil || sum.Upcoming != 2 || sum.NextStartAt != 3000 || sum.UploadedAt != 42 || sum.ScheduleName != "2026秋" {
		t.Fatalf("摘要不符: %+v %v", sum, err)
	}
	// 整体替换：旧条目全部消失
	if err := s.ReplaceCourseReminders(entries[:1], "2027春", 43); err != nil {
		t.Fatal(err)
	}
	if sum, _ := s.CourseReminderSummary(0); sum.Upcoming != 1 || sum.ScheduleName != "2027春" {
		t.Fatalf("替换后摘要不符: %+v", sum)
	}
	if err := s.PruneCourseReminders(2001); err != nil {
		t.Fatal(err)
	}
	if sum, _ := s.CourseReminderSummary(0); sum.Upcoming != 0 || sum.NextStartAt != 0 {
		t.Fatalf("已结束的课应被清理: %+v", sum)
	}
}

func TestQESeenAndWindows(t *testing.T) {
	s := openTest(t)
	fresh, err := s.AddQESeen([]string{"a", "b"})
	if err != nil || len(fresh) != 2 {
		t.Fatalf("首次登记: %v %v", fresh, err)
	}
	fresh, _ = s.AddQESeen([]string{"b", "c"})
	if len(fresh) != 1 || fresh[0] != "c" {
		t.Fatalf("只有 c 是新的: %v", fresh)
	}
	if err := s.PutQESignWindow("a", json.RawMessage(`{"id":"a"}`)); err != nil {
		t.Fatal(err)
	}
	if err := s.PutQESignWindow("a", json.RawMessage(`{"id":"a","name":"x"}`)); err != nil {
		t.Fatal(err)
	}
	windows, _ := s.ListQESignWindows()
	if len(windows) != 1 || string(windows["a"]) != `{"id":"a","name":"x"}` {
		t.Fatalf("签到时段应覆盖写入: %v", windows)
	}
	if err := s.DeleteQESignWindow("a"); err != nil {
		t.Fatal(err)
	}
	if windows, _ := s.ListQESignWindows(); len(windows) != 0 {
		t.Fatal("删除后应为空")
	}
	if _, err := s.GetMeta("x"); err != ErrNotFound {
		t.Fatal("缺省键应 ErrNotFound")
	}
	s.PutMeta("x", "1")
	if v, _ := s.GetMeta("x"); v != "1" {
		t.Fatal("PutMeta 未生效")
	}
	s.DeleteMeta("x")
	if _, err := s.GetMeta("x"); err != ErrNotFound {
		t.Fatal("DeleteMeta 未生效")
	}
}
