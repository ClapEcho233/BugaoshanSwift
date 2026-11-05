package qeguard

import (
	"context"
	"errors"
	"fmt"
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

type applyReply struct {
	result qe.ApplyResult
	err    error
}

type fakeAPI struct {
	available    []qe.Activity
	participated []qe.Activity
	details      map[string]qe.Detail
	err          error
	expireOnce   bool // 下一次请求返回 token 过期
	listCalls    int
	detailCalls  int
	// replies 各活动依次返回的报名结果（用完后报名成功）；calls 请求顺序（list:<status> / detail:<id> / apply:<id>:<role>）
	replies map[string][]applyReply
	calls   []string
	// onApply 报名成功时把活动标为已报名（模拟服务端）
	applied map[string]bool
}

func (f *fakeAPI) Activities(_ context.Context, token string, status, page int) (qe.ActivityPage, error) {
	f.listCalls++
	f.calls = append(f.calls, fmt.Sprintf("list:%d", status))
	if f.err != nil {
		return qe.ActivityPage{}, f.err
	}
	if f.expireOnce {
		f.expireOnce = false
		return qe.ActivityPage{}, qe.ErrUnauthenticated
	}
	if status == qe.StatusAvailable {
		items := make([]qe.Activity, len(f.available))
		for i, a := range f.available {
			if f.applied[a.ID] {
				a.SignStatus = "1"
			}
			items[i] = a
		}
		return qe.ActivityPage{Items: items, TotalPages: 1}, nil
	}
	return qe.ActivityPage{Items: f.participated, TotalPages: 1}, nil
}

func (f *fakeAPI) Detail(_ context.Context, _, id string) (qe.Detail, error) {
	f.detailCalls++
	f.calls = append(f.calls, "detail:"+id)
	return f.details[id], nil
}

func (f *fakeAPI) Apply(_ context.Context, _, id, role string) (qe.ApplyResult, error) {
	f.calls = append(f.calls, "apply:"+id+":"+role)
	if queue := f.replies[id]; len(queue) > 0 {
		f.replies[id] = queue[1:]
		if queue[0].err == nil && queue[0].result.OK() {
			f.applied[id] = true
		}
		return queue[0].result, queue[0].err
	}
	f.applied[id] = true
	return qe.ApplyResult{}, nil
}

func (f *fakeAPI) applyCalls() []string {
	var out []string
	for _, c := range f.calls {
		if strings.HasPrefix(c, "apply:") {
			out = append(out, c)
		}
	}
	return out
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
	api := &fakeAPI{details: map[string]qe.Detail{}, replies: map[string][]applyReply{}, applied: map[string]bool{}}
	auth := &fakeAuth{}
	e := New(st, api, auth, center, quietLogger{})
	// 18:00 整点之后 10 秒：首轮立即查询，下一格是 18:15:02.5
	now := time.Date(2026, 9, 29, 18, 0, 10, 0, beijing)
	e.now = func() time.Time { return now }
	e.offset = func() time.Duration { return 2500 * time.Millisecond }
	return e, api, auth, center, &now
}

func at(hour, minute, sec, ms int) time.Time {
	return time.Date(2026, 9, 29, hour, minute, sec, ms*int(time.Millisecond), beijing)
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
		t.Fatal("未到下一格（18:15:02.5）不查询")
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
	*now = at(18, 40, 5, 0)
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

// MARK: - 查询网格

func TestSlotAfter(t *testing.T) {
	day := func(d, h, m, s int) time.Time { return time.Date(2026, 9, d, h, m, s, 0, beijing) }
	cases := []struct {
		at       time.Time
		interval time.Duration
		want     time.Time
	}{
		{day(29, 12, 0, 2), time.Minute, day(29, 12, 1, 0)},
		{day(29, 12, 0, 0), time.Minute, day(29, 12, 1, 0)}, // 恰在网格点上：取下一格
		{day(29, 11, 59, 59), time.Hour, day(29, 12, 0, 0)},
		{day(29, 12, 3, 0), 5 * time.Minute, day(29, 12, 5, 0)},
		{day(29, 1, 0, 0), 90 * time.Minute, day(29, 1, 30, 0)}, // 按北京零点起算，不按 Unix 纪元
		{day(29, 23, 58, 0), 7 * time.Minute, day(30, 0, 0, 0)}, // 不整除一天的间隔跨零点重新对齐
		{day(29, 23, 59, 30), 24 * time.Hour, day(30, 0, 0, 0)},
		{day(29, 12, 0, 2).UTC(), 15 * time.Minute, day(29, 12, 15, 0)}, // 与传入时区无关
	}
	for _, c := range cases {
		if got := slotAfter(c.at, c.interval); !got.Equal(c.want) {
			t.Errorf("slotAfter(%v, %v) = %v，应为 %v", c.at.In(beijing), c.interval, got.In(beijing), c.want)
		}
	}
}

func everyMinute(center *fakeCenter) {
	center.settings.QEPollMinutes = 1
	center.settings.Categories.QESign = false
}

func TestPollAlignsToGridPlusOffset(t *testing.T) {
	e, api, _, center, now := setup(t)
	everyMinute(center)
	*now = at(11, 59, 59, 500) // 首轮恰在整点前：查完后整点那一格照常查
	e.Tick(context.Background())
	if api.listCalls != 1 || e.Status().NextPollAt != at(12, 0, 2, 500).UnixMilli() {
		t.Fatalf("下一次应在 12:00:02.5: calls=%d next=%v", api.listCalls, time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}
	*now = at(12, 0, 2, 0)
	e.Tick(context.Background())
	if api.listCalls != 1 {
		t.Fatal("网格点后 2.5 秒才查，整点当秒不查")
	}
	if wait := e.untilNextWake(); wait != 500*time.Millisecond {
		t.Fatalf("应睡到 12:00:02.5: %v", wait)
	}
	*now = at(12, 0, 2, 500)
	e.Tick(context.Background())
	if api.listCalls != 2 || e.Status().NextPollAt != at(12, 1, 2, 500).UnixMilli() {
		t.Fatalf("查完排到下一分钟第 2.5 秒: calls=%d next=%v", api.listCalls, time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}

	// App 触发的额外查询不打乱网格
	*now = at(12, 0, 30, 0)
	e.Kick()
	e.Tick(context.Background())
	if api.listCalls != 3 || e.Status().NextPollAt != at(12, 1, 2, 500).UnixMilli() {
		t.Fatalf("Kick 查询后网格不变: calls=%d next=%v", api.listCalls, time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}

	// 查询比间隔还慢时跳过错过的格，不连着补查
	*now = at(12, 1, 2, 500)
	e.Tick(context.Background())
	*now = at(12, 3, 40, 0)
	e.Tick(context.Background())
	if e.Status().NextPollAt != at(12, 4, 2, 500).UnixMilli() {
		t.Fatalf("迟到时排到现在之后的一格: %v", time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}

	// 改成 1 小时：按新网格重排到下一个整点后 2.5 秒
	center.settings.QEPollMinutes = 60
	*now = at(12, 3, 50, 0)
	e.Tick(context.Background())
	if e.Status().NextPollAt != at(13, 0, 2, 500).UnixMilli() {
		t.Fatalf("改间隔后应按新网格排: %v", time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}
	if wait := e.untilNextWake(); wait != tickInterval {
		t.Fatalf("离下次查询还远时每 20 秒醒一次（签到提醒）: %v", wait)
	}
}

func TestFailureBackoffStaysOnGrid(t *testing.T) {
	e, api, _, center, now := setup(t)
	everyMinute(center)
	*now = at(12, 0, 2, 500)
	api.err = errors.New("综测接口 HTTP 502")
	e.Tick(context.Background())
	if e.Status().NextPollAt != at(12, 1, 2, 500).UnixMilli() {
		t.Fatalf("首次失败下一格重试: %v", time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}
	*now = at(12, 1, 2, 500)
	e.Tick(context.Background())
	if e.Status().NextPollAt != at(12, 3, 2, 500).UnixMilli() {
		t.Fatalf("第二次失败退避 2 分钟、仍落在网格上: %v", time.UnixMilli(e.Status().NextPollAt).In(beijing))
	}
	// 恢复后回到每分钟
	api.err = nil
	*now = at(12, 3, 2, 500)
	e.Tick(context.Background())
	if st := e.Status(); st.LastError != "" || st.NextPollAt != at(12, 4, 2, 500).UnixMilli() {
		t.Fatalf("恢复后回到正常网格: %+v", st)
	}
	if len(center.sent) != 0 {
		t.Fatalf("几分钟的失败不推送: %v", center.titles())
	}
}

// MARK: - 自动报名

func autoApply(center *fakeCenter) {
	center.settings.QEAutoApply = true
	center.settings.Categories.QESign = false
}

func TestAutoApplyNewActivity(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	api.available = []qe.Activity{activity("old", "开启前就能报名的讲座")}
	e.Tick(context.Background())
	if len(api.applyCalls()) != 0 || len(center.sent) != 0 {
		t.Fatalf("开启前已开放报名的活动不自动报名: %v %v", api.applyCalls(), center.titles())
	}

	api.available = append(api.available, activity("new", "草坪音乐节"))
	api.details["new"] = qe.Detail{ID: "new", RoleIndex: 0,
		Roles: []qe.Role{{Text: "队员", Value: "队员"}, {Text: "负责人", Value: "负责人"}}}
	*now = at(18, 15, 2, 500)
	e.Tick(context.Background())
	if got := api.applyCalls(); len(got) != 1 || got[0] != "apply:new:队员" {
		t.Fatalf("新活动应立即以默认角色报名: %v", got)
	}
	if len(center.sent) != 1 || center.sent[0].Category != notify.QEApply || center.sent[0].Title != "已自动报名：草坪音乐节" {
		t.Fatalf("报上后只推送「已自动报名」，不再单独推送新活动: %+v", center.sent)
	}
	if body := center.sent[0].Body; !strings.Contains(body, "报名身份：队员") || !strings.HasSuffix(body, "不需要的话记得在 App 里取消报名") {
		t.Fatalf("正文不符: %q", body)
	}
	*now = at(18, 30, 2, 500)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 1 || len(center.sent) != 1 {
		t.Fatal("已报名的活动不重复报名")
	}
}

func TestAutoApplyWorksWithoutBark(t *testing.T) {
	e, api, _, center, now := setup(t)
	center.settings.Bark.DeviceKey = ""
	autoApply(center)
	e.Tick(context.Background())
	api.available = []qe.Activity{activity("new", "讲座")}
	*now = at(18, 15, 2, 500)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 1 || !e.Status().Active {
		t.Fatalf("自动报名不依赖 Bark: %v %+v", api.applyCalls(), e.Status())
	}
}

func TestAutoApplyGrabsUpcomingAtStart(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	center.settings.QEPollMinutes = 60
	upcoming := activity("u", "新生杯辩论赛")
	upcoming.BMTime = "2026-09-29 18:30:00至2026-09-30 12:00:00" // 报名在两个整点之间开始
	api.available = []qe.Activity{upcoming}
	api.details["u"] = qe.Detail{ID: "u"}
	e.Tick(context.Background()) // 18:00:10 首轮：报名尚未开始的活动（开启前就出现的也算）排队
	st := e.Status()
	if st.PendingApplies != 1 || st.NextApplyAt != at(18, 30, 0, 0).UnixMilli() || api.detailCalls != 1 {
		t.Fatalf("应排队并预读详情: %+v detail=%d", st, api.detailCalls)
	}
	*now = at(18, 29, 50, 0)
	if wait := e.untilNextWake(); wait != 12500*time.Millisecond {
		t.Fatalf("应睡到报名开始后 2.5 秒: %v", wait)
	}
	*now = at(18, 30, 1, 0)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 0 {
		t.Fatal("报名开始后 2.5 秒才报")
	}
	api.calls = nil
	*now = at(18, 30, 2, 500)
	e.Tick(context.Background())
	if len(api.calls) < 2 || api.calls[0] != "apply:u:" || api.calls[1] != "list:1" {
		t.Fatalf("先报名再拉列表，且不再读详情: %v", api.calls)
	}
	if len(center.sent) != 1 || center.sent[0].Title != "已自动报名：新生杯辩论赛" {
		t.Fatalf("应推送报名结果: %v", center.titles())
	}
	if st := e.Status(); st.PendingApplies != 0 || st.NextPollAt != at(19, 0, 2, 500).UnixMilli() {
		t.Fatalf("报上后出队，整点网格不受影响: %+v", st)
	}
}

func TestAutoApplyRetriesThenGivesUp(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	center.settings.QEPollMinutes = 1
	e.Tick(context.Background())
	full := applyReply{result: qe.ApplyResult{Code: 1, Msg: "报名人数已满"}}
	api.replies["x"] = []applyReply{full, full, full}
	api.available = []qe.Activity{activity("x", "热门讲座")}
	for _, minute := range []int{1, 2, 3, 4} {
		*now = at(18, minute, 2, 500)
		e.Tick(context.Background())
	}
	if got := api.applyCalls(); len(got) != 3 {
		t.Fatalf("每轮一次，最多 3 次: %v", got)
	}
	if len(center.sent) != 2 || center.sent[0].Title != "综测新活动：热门讲座" ||
		!strings.Contains(center.sent[0].Body, "自动报名未成功（报名人数已满），稍后重试") {
		t.Fatalf("首次没报上随新活动提醒说明: %+v", center.sent)
	}
	if last := center.sent[1]; last.Category != notify.QEApply || last.Title != "自动报名失败：热门讲座" || last.Body != "报名 3 次没有成功：报名人数已满" {
		t.Fatalf("放弃时推送失败: %+v", last)
	}
	if e.Status().PendingApplies != 0 {
		t.Fatal("放弃后出队")
	}
}

func TestAutoApplyUncertainConfirmedByList(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	center.settings.Categories.QEActivity = false
	center.settings.QEPollMinutes = 1
	e.Tick(context.Background())
	api.available = []qe.Activity{activity("x", "讲座")}
	api.replies["x"] = []applyReply{{err: errors.New("综测请求失败: context deadline exceeded")}}
	*now = at(18, 1, 2, 500)
	e.Tick(context.Background())
	if len(center.sent) != 0 {
		t.Fatalf("结果未知时先不推送: %v", center.titles())
	}
	api.applied["x"] = true // 其实报上了
	*now = at(18, 2, 2, 500)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 1 || len(center.sent) != 1 || center.sent[0].Title != "已自动报名：讲座" {
		t.Fatalf("列表显示已报名即确认成功、不再重报: %v %v", api.applyCalls(), center.titles())
	}
}

func TestAutoApplySkipsWhenAlreadySignedUp(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	e.Tick(context.Background())
	api.available = []qe.Activity{activity("x", "讲座")}
	api.details["x"] = qe.Detail{ID: "x", SignStatus: "1"} // 列表还没反映，详情已报名
	*now = at(18, 15, 2, 500)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 0 || len(center.sent) != 0 {
		t.Fatalf("详情显示已报名时不报名、不提醒: %v %v", api.applyCalls(), center.titles())
	}
}

func TestDisablingAutoApplyDropsQueue(t *testing.T) {
	e, api, _, center, now := setup(t)
	autoApply(center)
	upcoming := activity("u", "辩论赛")
	upcoming.BMTime = "2026-09-29 19:00:00至2026-09-30 12:00:00"
	api.available = []qe.Activity{upcoming}
	e.Tick(context.Background())
	if e.Status().PendingApplies != 1 {
		t.Fatal("应排队")
	}
	center.settings.QEAutoApply = false
	*now = at(18, 5, 0, 0)
	e.Tick(context.Background())
	if e.Status().PendingApplies != 0 {
		t.Fatal("关闭自动报名即清空队列")
	}
	*now = at(19, 0, 2, 500)
	e.Tick(context.Background())
	if len(api.applyCalls()) != 0 {
		t.Fatal("关闭后不再报名")
	}
}
