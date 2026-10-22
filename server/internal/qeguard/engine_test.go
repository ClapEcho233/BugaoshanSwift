package qeguard

import (
	"context"
	"errors"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qe"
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

func (f *fakeCenter) titles() []string {
	out := make([]string, len(f.sent))
	for i, m := range f.sent {
		out[i] = m.Title
	}
	return out
}

type fakeAPI struct {
	available    []qe.Activity
	participated []qe.Activity
	details      map[string]qe.Detail
	err          error
	expireOnce   bool // 下一次请求返回 token 过期
	listCalls    int
	detailCalls  int
}

func (f *fakeAPI) Activities(_ context.Context, token string, status, page int) (qe.ActivityPage, error) {
	f.listCalls++
	if f.err != nil {
		return qe.ActivityPage{}, f.err
	}
	if f.expireOnce {
		f.expireOnce = false
		return qe.ActivityPage{}, qe.ErrUnauthenticated
	}
	if status == qe.StatusAvailable {
		return qe.ActivityPage{Items: f.available, TotalPages: 1}, nil
	}
	return qe.ActivityPage{Items: f.participated, TotalPages: 1}, nil
}

func (f *fakeAPI) Detail(_ context.Context, _, id string) (qe.Detail, error) {
	f.detailCalls++
	return f.details[id], nil
}

type fakeAuth struct{ fresh int }

func (f *fakeAuth) Token(_ context.Context, fresh bool) (string, error) {
	if fresh {
		f.fresh++
	}
	return "tok", nil
}
func (f *fakeAuth) Reset() {}

func setup(t *testing.T) (*Engine, *fakeAPI, *fakeAuth, *fakeCenter, *time.Time) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "qe.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	settings := notify.DefaultSettings()
	settings.Bark.DeviceKey = "key"
	center := &fakeCenter{settings: settings}
	api := &fakeAPI{details: map[string]qe.Detail{}}
	auth := &fakeAuth{}
	e := New(st, api, auth, center, quietLogger{})
	now := time.Date(2026, 9, 29, 18, 0, 0, 0, beijing)
	e.now = func() time.Time { return now }
	return e, api, auth, center, &now
}

func activity(id, name string) qe.Activity {
	return qe.Activity{
		ID: id, Name: name, ActionType: "美育素质", Level: "院级", Field: "望江体育场",
		ActionTime: "2026-10-08 19:00:00至2026-10-08 21:00:00",
		BMTime:     "2026-09-23 12:30:00至2026-10-08 19:00:00",
	}
}

func TestNewActivitiesSeedSilentlyThenNotify(t *testing.T) {
	e, api, _, center, now := setup(t)
	center.settings.Categories.QESign = false
	api.available = []qe.Activity{activity("a", "讲座")}
	e.Tick(context.Background())
	if len(center.sent) != 0 {
		t.Fatalf("首次只记录现有活动: %v", center.titles())
	}
	closed := activity("c", "已截止")
	closed.BMTime = "2026-09-01 08:00:00至2026-09-02 08:00:00"
	api.available = append(api.available, activity("b", "草坪音乐节"), closed)
	*now = now.Add(5 * time.Minute)
	e.Tick(context.Background())
	if len(center.sent) != 0 {
		t.Fatal("未到 15 分钟不查询")
	}
	*now = now.Add(10 * time.Minute)
	e.Tick(context.Background())
	if len(center.sent) != 1 || center.sent[0].Title != "综测新活动：草坪音乐节" {
		t.Fatalf("应只推送新出现且报名未截止的活动: %v", center.titles())
	}
	if body := center.sent[0].Body; !strings.Contains(body, "美育素质 · 院级") || !strings.Contains(body, "活动 10月8日 19:00 · 望江体育场") || !strings.Contains(body, "报名截止 10月8日 19:00") {
		t.Fatalf("正文不符: %q", body)
	}
	api.available = append(api.available, activity("d", "甲"), activity("e", "乙"))
	*now = now.Add(15 * time.Minute)
	e.Tick(context.Background())
	if len(center.sent) != 2 || center.sent[1].Title != "综测有 2 个新活动" || center.sent[1].Body != "甲、乙" {
		t.Fatalf("多个新活动应合并: %+v", center.sent)
	}

	// 关闭后再开启：期间出现的活动静默记录，不一股脑推送
	center.settings.Categories.QEActivity = false
	e.Tick(context.Background())
	api.available = append(api.available, activity("f", "丙"))
	center.settings.Categories.QEActivity = true
	*now = now.Add(15 * time.Minute)
	e.Tick(context.Background())
	if len(center.sent) != 2 {
		t.Fatalf("重新开启时不应推送关闭期间的活动: %v", center.titles())
	}
}

func signUp(id, name string) qe.Activity {
	a := activity(id, name)
	a.SignStatus, a.IsQD, a.QDStatus = "1", "1", "0"
	return a
}

func TestSignReminderOpenAndDeadline(t *testing.T) {
	e, api, _, center, now := setup(t)
	center.settings.Categories.QEActivity = false
	api.participated = []qe.Activity{signUp("s", "草坪音乐节")}
	api.details["s"] = qe.Detail{ID: "s", QDTime: "2026-09-29 18:40:00至2026-09-29 19:10:00", QDTypeName: "拍照签到"}

	e.Tick(context.Background()) // 18:00 记录时段
	if len(center.sent) != 0 || api.detailCalls != 1 {
		t.Fatalf("时段未开始不提醒: %v", center.titles())
	}
	*now = time.Date(2026, 9, 29, 18, 40, 5, 0, beijing)
	e.Tick(context.Background())
	e.Tick(context.Background())
	if len(center.sent) != 1 || center.sent[0].Title != "可以签到了：草坪音乐节" ||
		center.sent[0].Body != "签到 18:40–19:10 · 拍照签到 · 望江体育场" || center.sent[0].Category != notify.QESign {
		t.Fatalf("签到开始应提醒一次: %+v", center.sent)
	}

	// 19:00 进入截止前 10 分钟：先补查列表，仍未签到才提醒
	calls := api.listCalls
	*now = time.Date(2026, 9, 29, 19, 0, 0, 0, beijing)
	e.Tick(context.Background())
	if api.listCalls != calls+1 {
		t.Fatal("截止提醒前应补查一次列表")
	}
	if len(center.sent) != 2 || center.sent[1].Title != "签到即将截止：草坪音乐节" || !strings.HasPrefix(center.sent[1].Body, "还没有签到，19:10 截止") {
		t.Fatalf("仍未签到应提醒截止: %+v", center.sent)
	}
	e.Tick(context.Background())
	if len(center.sent) != 2 || api.listCalls != calls+1 {
		t.Fatal("截止提醒只发一次，也不重复补查")
	}
}

func TestDeadlineSkippedWhenSignedMeanwhile(t *testing.T) {
	e, api, _, center, now := setup(t)
	center.settings.Categories.QEActivity = false
	api.participated = []qe.Activity{signUp("s", "团日活动")}
	api.details["s"] = qe.Detail{ID: "s", QDTime: "2026-09-29 18:40:00至2026-09-29 19:10:00"}
	*now = time.Date(2026, 9, 29, 18, 41, 0, 0, beijing)
	e.Tick(context.Background())
	if len(center.sent) != 1 {
		t.Fatalf("应提醒签到开始: %v", center.titles())
	}
	// 用户随后签到；截止前补查发现已签，不再提醒
	api.participated[0].QDStatus = "1"
	*now = time.Date(2026, 9, 29, 19, 1, 0, 0, beijing)
	e.Tick(context.Background())
	if len(center.sent) != 1 {
		t.Fatalf("已签到不应提醒截止: %v", center.titles())
	}
	if st := e.Status(); st.PendingSigns != 0 {
		t.Fatalf("已签完的活动不再计入: %+v", st)
	}
}

func TestLateDiscoveryMergesIntoDeadline(t *testing.T) {
	e, api, _, center, now := setup(t)
	center.settings.Categories.QEActivity = false
	api.participated = []qe.Activity{signUp("s", "讲座")}
	api.details["s"] = qe.Detail{ID: "s", QDTime: "2026-09-29 18:40:00至2026-09-29 19:10:00"}
	*now = time.Date(2026, 9, 29, 19, 5, 0, 0, beijing)
	e.Tick(context.Background())
	e.Tick(context.Background())
	if len(center.sent) != 1 || center.sent[0].Title != "签到即将截止：讲座" {
		t.Fatalf("临近截止才发现时只发一条截止提醒: %v", center.titles())
	}
}

func TestTokenExpiryAndFailureNotice(t *testing.T) {
	e, api, auth, center, now := setup(t)
	center.settings.Categories.QESign = false
	api.expireOnce = true
	e.Tick(context.Background())
	if auth.fresh != 1 || e.Status().LastError != "" {
		t.Fatalf("token 过期应换新 token 重放一次: fresh=%d %+v", auth.fresh, e.Status())
	}
	api.err = errors.New("综测接口 HTTP 502")
	for i := range 6 {
		*now = now.Add(3 * time.Hour)
		e.Tick(context.Background())
		_ = i
	}
	if got := center.titles(); len(got) != 1 || got[0] != "综测提醒暂时无法获取数据" {
		t.Fatalf("连续失败只提醒一次: %v", got)
	}
	if st := e.Status(); st.LastError == "" || !st.Active {
		t.Fatalf("状态应带最近错误: %+v", st)
	}
}

func TestInactiveWithoutBark(t *testing.T) {
	e, api, _, center, _ := setup(t)
	center.settings.Bark.DeviceKey = ""
	e.Tick(context.Background())
	if api.listCalls != 0 || e.Status().Active {
		t.Fatal("未配置 Bark 时不查询综测")
	}
}
