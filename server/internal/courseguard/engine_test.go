package courseguard

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type quietLogger struct{}

func (quietLogger) Debug(string, ...any) {}
func (quietLogger) Info(string, ...any)  {}
func (quietLogger) Warn(string, ...any)  {}
func (quietLogger) Error(string, ...any) {}

type fakeCenter struct {
	settings notify.Settings
	sent     []notify.Message
}

func (f *fakeCenter) Notify(_ context.Context, m notify.Message) { f.sent = append(f.sent, m) }
func (f *fakeCenter) Settings() notify.Settings                  { return f.settings }

func setup(t *testing.T) (*Engine, *fakeCenter, *time.Time) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "c.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	settings := notify.DefaultSettings()
	settings.Bark.DeviceKey = "key"
	center := &fakeCenter{settings: settings}
	e := New(st, center, quietLogger{})
	now := time.Date(2026, 10, 22, 7, 50, 0, 0, beijing)
	e.now = func() time.Time { return now }
	return e, center, &now
}

func at(hour, minute int) int64 {
	return time.Date(2026, 10, 22, hour, minute, 0, 0, beijing).UnixMilli()
}

func TestRemindsOnceWithinLead(t *testing.T) {
	e, center, now := setup(t)
	if _, err := e.Replace("2026秋", []Entry{
		{StartAt: at(8, 15), EndAt: at(9, 55), Name: "高等数学", Location: "江安一教A101", Teacher: "张老师"},
		{StartAt: at(10, 15), EndAt: at(11, 55), Name: "大学英语"},
	}); err != nil {
		t.Fatal(err)
	}
	e.Tick(context.Background()) // 07:50：距 08:15 还有 25 分钟，超出默认 15 分钟
	if len(center.sent) != 0 {
		t.Fatalf("超出提前量不应提醒: %+v", center.sent)
	}
	*now = now.Add(10 * time.Minute) // 08:00
	e.Tick(context.Background())
	e.Tick(context.Background())
	if len(center.sent) != 1 {
		t.Fatalf("应只提醒一次: %+v", center.sent)
	}
	m := center.sent[0]
	if m.Category != notify.Course || m.Title != "15 分钟后上课：高等数学" || m.Body != "08:15–09:55 · 江安一教A101 · 张老师" {
		t.Fatalf("提醒文案不符: %+v", m)
	}
	// 重新上传同一课表不会重复提醒
	e.Replace("2026秋", []Entry{{StartAt: at(8, 15), EndAt: at(9, 55), Name: "高等数学", Location: "江安一教A101"}})
	e.Tick(context.Background())
	if len(center.sent) != 1 {
		t.Fatalf("重新上传后不应重复提醒: %+v", center.sent)
	}
	// 课已开始不补发
	*now = time.Date(2026, 10, 22, 10, 16, 0, 0, beijing)
	e.Tick(context.Background())
	if len(center.sent) != 1 {
		t.Fatalf("已开始的课不应补发: %+v", center.sent)
	}
}

func TestDisabledOrUnconfigured(t *testing.T) {
	e, center, now := setup(t)
	e.Replace("", []Entry{{StartAt: at(8, 15), EndAt: at(9, 0), Name: "体育"}})
	*now = time.Date(2026, 10, 22, 8, 14, 30, 0, beijing)
	center.settings.Categories.Course = false
	e.Tick(context.Background())
	center.settings.Categories.Course = true
	center.settings.Bark.DeviceKey = ""
	e.Tick(context.Background())
	if len(center.sent) != 0 {
		t.Fatal("关闭或未配置 Bark 时不提醒")
	}
	center.settings.Bark.DeviceKey = "key"
	e.Tick(context.Background())
	if len(center.sent) != 1 || center.sent[0].Title != "即将上课：体育" || center.sent[0].Body != "08:15–09:00" {
		t.Fatalf("重新开启后仍在提前量内应提醒: %+v", center.sent)
	}
}

func TestReplaceValidatesAndSkipsPast(t *testing.T) {
	e, _, _ := setup(t)
	if _, err := e.Replace("", []Entry{{StartAt: at(9, 0), EndAt: at(8, 0), Name: "x"}}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("结束早于开始应拒绝: %v", err)
	}
	if _, err := e.Replace("", []Entry{{StartAt: at(9, 0), EndAt: at(10, 0), Name: " "}}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("空课名应拒绝: %v", err)
	}
	n, err := e.Replace("", []Entry{
		{StartAt: at(6, 0), EndAt: at(7, 0), Name: "早已结束"},
		{StartAt: at(9, 0), EndAt: at(10, 0), Name: "未来"},
	})
	if err != nil || n != 1 {
		t.Fatalf("已结束的课不保存: %d %v", n, err)
	}
	sum, _ := e.Summary()
	if sum.Upcoming != 1 || sum.NextStartAt != at(9, 0) {
		t.Fatalf("摘要不符: %+v", sum)
	}
}

func TestLongerLeadAfterSettingChange(t *testing.T) {
	e, center, now := setup(t)
	e.Replace("", []Entry{{StartAt: at(8, 30), EndAt: at(9, 15), Name: "线性代数"}})
	*now = time.Date(2026, 10, 22, 8, 0, 0, 0, beijing)
	e.Tick(context.Background())
	if len(center.sent) != 0 {
		t.Fatal("默认 15 分钟，30 分钟后的课暂不提醒")
	}
	center.settings.CourseLeadMinutes = 30
	e.Tick(context.Background())
	if len(center.sent) != 1 || center.sent[0].Title != "30 分钟后上课：线性代数" {
		t.Fatalf("改为提前 30 分钟后应提醒: %+v", center.sent)
	}
}
