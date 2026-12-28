package xkguard

// 场景与 BugaoshanSwiftTests/CourseGrabTests.swift 同一组：内存里的「教务」模拟选课、退课与余量变化

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

const term = "2026-2027-2-1"

var now = time.UnixMilli(1_800_000_000_000)

// fakeServer 有状态的假教务
type fakeServer struct {
	mu            sync.Mutex
	classes       []zhjw.OfferedClass
	selected      []zhjw.SelectedCourse
	phases        []zhjw.Phase // 依次返回的首页状态（用完后为开放）
	phaseErrors   []error      // 依次抛出的首页错误（用完后正常）
	rejectSubmit  map[string]string
	rejectDrop    string
	queryErrors   map[string]error
	errorSequence []error // 依次抛出的查询错误（用完后正常）
	onQuery       func(count int)
	events        []string
	submitted     []string
	queryCount    int
}

func newServer() *fakeServer {
	return &fakeServer{rejectSubmit: map[string]string{}, queryErrors: map[string]error{}}
}

func offered(courseID, classID string, remaining int) zhjw.OfferedClass {
	return zhjw.OfferedClass{CourseID: courseID, ClassID: classID, Term: term, Name: courseID, Remaining: remaining,
		Capacity: 30, ModeCode: "01"}
}

func chosen(courseID, classID string) zhjw.SelectedCourse {
	return zhjw.SelectedCourse{CourseID: courseID, ClassID: classID, Term: term, Name: courseID,
		StatusCode: "008", StatusName: "拟选", PlanNumber: "202500000000"}
}

func target(courseID string, classIDs ...string) Target {
	return Target{CourseID: courseID, Term: term, Name: courseID, ClassIDs: classIDs, Status: StatusActive}
}

func swap(t Target, courseID, classID string) Target {
	t.DropFirst = &zhjw.ClassRef{CourseID: courseID, ClassID: classID, Term: term, Name: courseID}
	return t
}

func (f *fakeServer) FetchPhase(context.Context) (zhjw.Phase, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.phaseErrors) > 0 {
		err := f.phaseErrors[0]
		f.phaseErrors = f.phaseErrors[1:]
		return zhjw.Phase{}, err
	}
	if len(f.phases) == 0 {
		return zhjw.Phase{Token: "tok"}, nil
	}
	p := f.phases[0]
	f.phases = f.phases[1:]
	return p, nil
}

func (f *fakeServer) FetchDropPhase(context.Context) (zhjw.Phase, error) {
	return zhjw.Phase{Token: "dropTok"}, nil
}

func (f *fakeServer) QueryCourses(_ context.Context, keyword string) (zhjw.CourseList, error) {
	f.mu.Lock()
	f.queryCount++
	hook, count := f.onQuery, f.queryCount
	f.mu.Unlock()
	if hook != nil {
		hook(count)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.events = append(f.events, "query:"+keyword)
	if len(f.errorSequence) > 0 {
		err := f.errorSequence[0]
		f.errorSequence = f.errorSequence[1:]
		return zhjw.CourseList{}, err
	}
	if err := f.queryErrors[keyword]; err != nil {
		return zhjw.CourseList{}, err
	}
	list := zhjw.CourseList{Selected: append([]zhjw.SelectedCourse{}, f.selected...)}
	for _, c := range f.classes {
		if c.CourseID == keyword {
			list.Classes = append(list.Classes, c)
		}
	}
	return list, nil
}

func (f *fakeServer) FetchCaptcha(context.Context) ([]byte, error) { return []byte{0}, nil }

func formField(form, name string) string {
	values, _ := url.ParseQuery(form)
	return values.Get(name)
}

func (f *fakeServer) Submit(_ context.Context, form string) (zhjw.SubmitResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.submitted = append(f.submitted, form)
	parts := strings.Split(formField(form, "kcIds"), "_")
	id := parts[0] + "_" + parts[1]
	f.events = append(f.events, "submit:"+id)
	if msg, ok := f.rejectSubmit[id]; ok {
		return zhjw.SubmitResponse{Message: msg}, nil
	}
	f.selected = append(f.selected, chosen(parts[0], parts[1]))
	for i := range f.classes {
		if f.classes[i].CourseID+"_"+f.classes[i].ClassID == id {
			f.classes[i].Remaining--
		}
	}
	return zhjw.SubmitResponse{RedisKey: "k"}, nil
}

func (f *fakeServer) QueryResult(context.Context, string, int) (zhjw.ResultStatus, error) {
	return zhjw.ResultStatus{Finished: true}, nil
}

func (f *fakeServer) Drop(_ context.Context, form string) (zhjw.DropResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	id := formField(form, "kch") + "_" + formField(form, "kxh")
	f.events = append(f.events, "drop:"+id)
	if f.rejectDrop != "" {
		return zhjw.DropResponse{Message: f.rejectDrop}, nil
	}
	kept := f.selected[:0]
	for _, c := range f.selected {
		if c.CourseID+"_"+c.ClassID != id {
			kept = append(kept, c)
		}
	}
	f.selected = kept
	return zhjw.DropResponse{OK: true}, nil
}

func (f *fakeServer) ids() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := []string{}
	for _, c := range f.selected {
		out = append(out, c.CourseID+"_"+c.ClassID)
	}
	return out
}

func testRounder(api zhjw.API) rounder {
	return rounder{
		selector: zhjw.Selector{
			API:   api,
			OCR:   func(context.Context, []byte) (string, error) { return "ab12", nil },
			Sleep: func(context.Context, time.Duration) error { return nil },
		},
		now: func() time.Time { return now },
	}
}

func round(f *fakeServer, targets []Target, plan string) roundOutput {
	return testRounder(f).round(context.Background(), targets, plan)
}

func lastLog(out roundOutput) logLine {
	if len(out.logs) == 0 {
		return logLine{}
	}
	return out.logs[len(out.logs)-1]
}

// MARK: - 一轮

func TestAlreadySelectedCountsAsSuccessWithoutSubmitting(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 0)}
	f.selected = []zhjw.SelectedCourse{chosen("A", "01")}
	out := round(f, []Target{target("A", "01")}, "")
	if got := out.targets[0]; got.Status != StatusSucceeded || got.SucceededClassID != "01" || got.SucceededAt != now.UnixMilli() {
		t.Fatalf("%+v", got)
	}
	if len(out.succeeded) != 1 || !reflect.DeepEqual(f.events, []string{"query:A"}) {
		t.Fatalf("%v %v", out.succeeded, f.events)
	}
}

func TestNoSeatOnlyRecordsRemaining(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 0), offered("A", "02", -3)}
	out := round(f, []Target{target("A", "01", "02")}, "")
	got := out.targets[0]
	if !got.Active() || !reflect.DeepEqual(got.Remaining, map[string]int{"01": 0, "02": -3}) || got.CheckedAt != now.UnixMilli() {
		t.Fatalf("%+v", got)
	}
	if !reflect.DeepEqual(f.events, []string{"query:A"}) || len(out.logs) != 0 {
		t.Fatalf("%v %v", f.events, out.logs)
	}
}

func TestPicksFirstClassWithSeatInPriorityOrder(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 3), offered("A", "02", 0), offered("A", "03", 1)}
	out := round(f, []Target{target("A", "02", "03", "01")}, "P")
	if got := out.targets[0]; got.Status != StatusSucceeded || got.SucceededClassID != "03" {
		t.Fatalf("%+v", got)
	}
	if !reflect.DeepEqual(f.events, []string{"query:A", "submit:A_03", "query:A"}) {
		t.Fatalf("%v", f.events)
	}
	if !strings.Contains(f.submitted[0], "fajhh=P&") || lastLog(out).kind != LogSuccess {
		t.Fatalf("%s %v", f.submitted[0], out.logs)
	}
}

func TestSwapDropsFirstThenSelects(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1)}
	f.selected = []zhjw.SelectedCourse{chosen("B", "05")}
	out := round(f, []Target{swap(target("A", "01"), "B", "05")}, "")
	if out.targets[0].Status != StatusSucceeded {
		t.Fatalf("%+v", out.targets[0])
	}
	if !reflect.DeepEqual(f.events, []string{"query:A", "drop:B_05", "query:B", "submit:A_01", "query:A"}) {
		t.Fatalf("%v", f.events)
	}
	if !reflect.DeepEqual(f.ids(), []string{"A_01"}) || !strings.Contains(lastLog(out).text, "换课成功") {
		t.Fatalf("%v %v", f.ids(), out.logs)
	}
	if len(out.selected) != 1 || out.selected[0].CourseID != "A" {
		t.Fatalf("最新已选课程 = %v", out.selected)
	}
}

func TestSwapSkipsDropWhenOldCourseIsGone(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1)}
	round(f, []Target{swap(target("A", "01"), "B", "05")}, "")
	for _, e := range f.events {
		if strings.HasPrefix(e, "drop:") {
			t.Fatal(f.events)
		}
	}
}

func TestSwapFailureSelectsOldCourseBack(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1), offered("B", "05", 0)}
	f.selected = []zhjw.SelectedCourse{chosen("B", "05")}
	// 别人抢先：提交 A 时余量没了
	f.rejectSubmit["A_01"] = "课余量已满，选课失败"
	out := round(f, []Target{swap(target("A", "01"), "B", "05")}, "")
	if !out.targets[0].Active() {
		t.Fatalf("%+v", out.targets[0])
	}
	if !reflect.DeepEqual(f.events, []string{"query:A", "drop:B_05", "query:B", "submit:A_01", "submit:B_05", "query:B"}) {
		t.Fatalf("%v", f.events)
	}
	if !reflect.DeepEqual(f.ids(), []string{"B_05"}) {
		t.Fatalf("%v", f.ids())
	}
	found := false
	for _, l := range out.logs {
		found = found || strings.Contains(l.text, "已选回")
	}
	if !found {
		t.Fatal(out.logs)
	}
}

func TestSwapRollbackFailureStopsTarget(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1)}
	f.selected = []zhjw.SelectedCourse{chosen("B", "05")}
	f.rejectSubmit["A_01"] = "课余量已满，选课失败"
	f.rejectSubmit["B_05"] = "课余量已满，选课失败"
	out := round(f, []Target{swap(target("A", "01"), "B", "05")}, "")
	if got := out.targets[0]; got.Status != StatusNeedsAttention || !strings.Contains(got.Attention, "没能选回") {
		t.Fatalf("%+v", got)
	}
	if len(out.needsAttention) != 1 {
		t.Fatal(out.needsAttention)
	}
}

func TestSwapRollbackSurvivesCancellation(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1)}
	f.selected = []zhjw.SelectedCourse{chosen("B", "05")}
	f.rejectSubmit["A_01"] = "课余量已满，选课失败"
	// 一开始就已取消（模拟服务器退出）：假教务不看 ctx，选回 B 时轮询结果的等待会看——不应被打断
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	r := testRounder(f)
	r.selector.Sleep = func(ctx context.Context, _ time.Duration) error { return ctx.Err() }
	out := r.round(ctx, []Target{swap(target("A", "01"), "B", "05")}, "")
	if !out.targets[0].Active() || !reflect.DeepEqual(f.ids(), []string{"B_05"}) {
		t.Fatalf("退掉的课没选回：%+v %v %v", out.targets[0], f.ids(), out.logs)
	}
}

func TestDropRejectedStopsTargetWithoutSubmitting(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1)}
	f.selected = []zhjw.SelectedCourse{chosen("B", "05")}
	f.rejectDrop = "该课程不允许退课"
	out := round(f, []Target{swap(target("A", "01"), "B", "05")}, "")
	if got := out.targets[0]; got.Status != StatusNeedsAttention || got.Attention != "退掉「B」失败：该课程不允许退课" {
		t.Fatalf("%+v", got)
	}
	for _, e := range f.events {
		if strings.HasPrefix(e, "submit:") {
			t.Fatal(f.events)
		}
	}
}

func TestPermanentAndRetryableRejections(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 2)}
	f.rejectSubmit["A_01"] = "与已选课程上课时间冲突"
	out := round(f, []Target{target("A", "01")}, "")
	if got := out.targets[0]; got.Status != StatusNeedsAttention || got.Attention != "与已选课程上课时间冲突" {
		t.Fatalf("%+v", got)
	}

	g := newServer()
	g.classes = []zhjw.OfferedClass{offered("A", "01", 2)}
	g.rejectSubmit["A_01"] = "课余量已满，选课失败"
	out = round(g, []Target{target("A", "01")}, "")
	if !out.targets[0].Active() || lastLog(out).kind != LogWarning {
		t.Fatalf("%+v %v", out.targets[0], out.logs)
	}
}

func TestClosedStopsRoundBeforeLaterTargets(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1), offered("C", "01", 1)}
	f.phases = []zhjw.Phase{{Notice: "对不起，当前为非选课阶段！"}}
	out := round(f, []Target{target("A", "01"), target("C", "01")}, "")
	if out.closedNotice != "对不起，当前为非选课阶段！" || !reflect.DeepEqual(f.events, []string{"query:A"}) {
		t.Fatalf("%q %v", out.closedNotice, f.events)
	}
	if !out.targets[0].Active() || !out.targets[1].Active() {
		t.Fatal(out.targets)
	}
}

func TestErrorKeepsEarlierProgressAndSkipsInactive(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 0)}
	f.queryErrors["C"] = zhjw.ErrRateLimited
	out := round(f, []Target{target("A", "01"), target("C", "01")}, "")
	if !reflect.DeepEqual(out.targets[0].Remaining, map[string]int{"01": 0}) || !errors.Is(out.err, zhjw.ErrRateLimited) {
		t.Fatalf("%+v %v", out.targets[0], out.err)
	}

	g := newServer()
	g.selected = []zhjw.SelectedCourse{chosen("Z", "01")}
	done := target("A", "01")
	done.Status = StatusNeedsAttention
	out = round(g, []Target{done, target("C", "01")}, "")
	if !reflect.DeepEqual(g.events, []string{"query:C"}) || out.planNumber != "202500000000" {
		t.Fatalf("%v %q", g.events, out.planNumber)
	}
}

func TestPacing(t *testing.T) {
	cases := []struct{ got, want float64 }{
		{ClampInterval(0.1), 0.5}, {ClampInterval(60), 10},
		{Backoff(0, 0.5), 2}, {Backoff(0, 5), 10}, {Backoff(16, 1), 30}, {Backoff(30, 1), 30},
	}
	for i, c := range cases {
		if c.got != c.want {
			t.Fatalf("case %d: %v != %v", i, c.got, c.want)
		}
	}
}

// MARK: - 循环

type nopLogger struct{}

func (nopLogger) Debug(string, ...any) {}
func (nopLogger) Info(string, ...any)  {}
func (nopLogger) Warn(string, ...any)  {}
func (nopLogger) Error(string, ...any) {}

var _ httpclient.Logger = nopLogger{}

type recorder struct {
	mu   sync.Mutex
	sent []notify.Message
}

func (r *recorder) Notify(_ context.Context, m notify.Message) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.sent = append(r.sent, m)
}

func (r *recorder) titles() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []string
	for _, m := range r.sent {
		out = append(out, m.Title)
	}
	return out
}

type fakeAuth struct {
	mu     sync.Mutex
	resets int
}

func (a *fakeAuth) Client(context.Context, bool) (*httpclient.CookieClient, error) { return nil, nil }
func (a *fakeAuth) Reset() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.resets++
}

func newEngine(t *testing.T, f *fakeServer) (*Engine, *recorder, *store.Store) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "xk.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	rec := &recorder{}
	e := New(st, f, func(context.Context, []byte) (string, error) { return "ab12", nil }, &fakeAuth{}, rec, nopLogger{})
	e.rounder.selector.Sleep = func(context.Context, time.Duration) error { return nil }
	e.now = func() time.Time { return now }
	return e, rec, st
}

// steps 依次调用 Step 直到停下，返回每次的等待
func steps(t *testing.T, e *Engine, limit int) []time.Duration {
	t.Helper()
	var waits []time.Duration
	for range limit {
		wait := e.Step(context.Background())
		if wait == idleWait {
			return waits
		}
		waits = append(waits, wait)
	}
	t.Fatalf("%d 步后仍未停下", limit)
	return nil
}

func logTexts(t *testing.T, e *Engine) []store.XKLogEntry {
	t.Helper()
	s, err := e.Status()
	if err != nil {
		t.Fatal(err)
	}
	return s.Log
}

func TestLoopStopsAfterEverythingIsSelectedAndNotifies(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	e, rec, _ := newEngine(t, f)
	if err := e.Update([]Target{target("A1", "01")}, 1, true); err != nil {
		t.Fatal(err)
	}
	steps(t, e, 5)
	s, _ := e.Status()
	if s.Running || s.Phase != PhaseIdle || s.Targets[0].Status != StatusSucceeded || s.Rounds != 1 {
		t.Fatalf("%+v", s)
	}
	if !strings.Contains(s.Log[0].Text, "都处理完了") || s.Log[1].Kind != LogSuccess {
		t.Fatalf("%+v", s.Log)
	}
	if !reflect.DeepEqual(rec.titles(), []string{"抢到课了"}) {
		t.Fatal(rec.titles())
	}
}

func TestLoopBacksOffOnRateLimitAndRecovers(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 0)}
	f.errorSequence = []error{zhjw.ErrRateLimited, zhjw.ErrRateLimited, zhjw.ErrRateLimited}
	// 第 6 次查询起放出名额
	f.onQuery = func(count int) {
		if count >= 6 {
			f.mu.Lock()
			f.classes[0].Remaining = 1
			f.mu.Unlock()
		}
	}
	e, _, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	waits := steps(t, e, 10)
	want := []time.Duration{2 * time.Second, 4 * time.Second, 8 * time.Second, time.Second, time.Second}
	if !reflect.DeepEqual(waits[:5], want) {
		t.Fatalf("waits = %v", waits)
	}
	// 同一句话合并
	for _, entry := range logTexts(t, e) {
		if entry.Kind == LogWarning && entry.Count != 3 {
			t.Fatalf("%+v", entry)
		}
	}
}

func TestLoopStopsAfterRepeatedAuthFailures(t *testing.T) {
	f := newServer()
	f.errorSequence = []error{zhjw.ErrUnauthenticated, zhjw.ErrUnauthenticated, zhjw.ErrUnauthenticated, zhjw.ErrUnauthenticated}
	e, rec, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	waits := steps(t, e, 10)
	if len(waits) != 2 {
		t.Fatalf("第 3 次登录失效就停止：%v", waits)
	}
	s, _ := e.Status()
	if s.Running || !strings.Contains(s.Log[0].Text, "登录失效，已停止抢课") {
		t.Fatalf("%+v", s.Log)
	}
	if !reflect.DeepEqual(rec.titles(), []string{"抢课已停止"}) {
		t.Fatal(rec.titles())
	}
}

func TestLoopWaitsWhileClosedThenContinues(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	closed := zhjw.Phase{Notice: "对不起，当前为非选课阶段！"}
	// 第一轮提交时未开放；之后两次看首页仍未开放；再之后开放
	f.phases = []zhjw.Phase{closed, closed, closed}
	e, _, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	first := e.Step(context.Background())
	s, _ := e.Status()
	if first != 15*time.Second || s.Phase != PhaseWaiting || s.PhaseText != closed.Notice {
		t.Fatalf("%v %+v", first, s)
	}
	if e.Step(context.Background()) != 15*time.Second || e.Step(context.Background()) != 15*time.Second {
		t.Fatal("未开放时每 15 秒看一次首页")
	}
	steps(t, e, 5)
	s, _ = e.Status()
	if s.Targets[0].Status != StatusSucceeded {
		t.Fatalf("%+v", s.Targets[0])
	}
	var texts []string
	for _, l := range s.Log {
		texts = append(texts, l.Text)
	}
	joined := strings.Join(texts, "\n")
	if !strings.Contains(joined, "选课已开放，继续抢课") || strings.Count(joined, "选课未开放") != 1 {
		t.Fatal(joined)
	}
}

func TestClosedCheckDelayTightensAroundOpening(t *testing.T) {
	at := func(h, m, s int) time.Time { return time.Date(2026, 12, 29, h, m, s, 0, beijing).UTC() }
	for _, c := range []struct {
		now  time.Time
		want time.Duration
	}{
		{at(1, 0, 0), 15 * time.Second},
		{at(9, 29, 10), 15 * time.Second},
		{at(9, 29, 20), 10 * time.Second}, // 只睡到 9:29:30
		{at(9, 29, 30), time.Second},
		{at(9, 30, 0), time.Second},
		{at(9, 34, 59), time.Second},
		{at(9, 35, 0), 15 * time.Second},
		{at(22, 0, 5), 15 * time.Second},
	} {
		if got := ClosedCheckDelay(c.now); got != c.want {
			t.Fatalf("%v：%v，应为 %v", c.now.In(beijing), got, c.want)
		}
	}
}

// 9:30 开放：按真实等待推进时钟，开放后 1 秒内就提交
func TestStartsWithinASecondOfOpening(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1), offered("B1", "01", 1)}
	e, _, _ := newEngine(t, f)
	clock := time.Date(2026, 12, 29, 9, 28, 3, 0, beijing)
	open := time.Date(2026, 12, 29, 9, 30, 0, 0, beijing)
	e.now = func() time.Time { return clock }
	_ = e.Update([]Target{target("A1", "01"), target("B1", "01")}, 1, true)
	for len(f.submitted) == 0 {
		f.phases = nil
		if clock.Before(open) {
			f.phases = []zhjw.Phase{{Notice: "对不起，当前为非选课阶段！"}}
		}
		wait := e.Step(context.Background())
		if len(f.submitted) == 0 {
			clock = clock.Add(wait)
		}
		if clock.After(open.Add(time.Minute)) {
			t.Fatal("开放后一直没提交")
		}
	}
	if late := clock.Sub(open); late < 0 || late > time.Second {
		t.Fatalf("开放后 %v 才提交", late)
	}
	if len(f.submitted) != 2 {
		t.Fatalf("有余量的课都要提交：%v", f.submitted)
	}
}

func TestBackoffIsCappedDuringRush(t *testing.T) {
	last := func(at time.Time, err error, n int) time.Duration {
		f := newServer()
		for range n {
			f.errorSequence = append(f.errorSequence, err)
		}
		e, _, _ := newEngine(t, f)
		e.now = func() time.Time { return at }
		_ = e.Update([]Target{target("A1", "01")}, 1, true)
		var wait time.Duration
		for range n {
			wait = e.Step(context.Background())
		}
		return wait
	}
	rush := time.Date(2026, 12, 29, 9, 30, 20, 0, beijing)
	before, after := rush.Add(-time.Hour), time.Date(2026, 12, 29, 9, 45, 0, 0, beijing)
	busy := errors.New("教务请求失败（HTTP 502）")
	for _, c := range []struct {
		name string
		at   time.Time
		err  error
		n    int
		want time.Duration
	}{
		{"高峰期教务报错", rush, busy, 8, 2 * time.Second},
		{"高峰期连不上", rush, zhjw.ErrUnreachable, 8, 2 * time.Second},
		{"高峰期限流照旧退避", rush, zhjw.ErrRateLimited, 4, 16 * time.Second},
		{"高峰期登录失效照旧退避", rush, zhjw.ErrUnauthenticated, 2, 4 * time.Second},
		{"高峰前", before, busy, 8, 30 * time.Second},
		{"高峰后", after, busy, 8, 30 * time.Second},
	} {
		if got := last(c.at, c.err, c.n); got != c.want {
			t.Fatalf("%s：%v，应为 %v", c.name, got, c.want)
		}
	}
}

// 开放后教务瘫 1 分钟：恢复后 2 秒内提交
func TestRecoversQuicklyFromOutageAtOpening(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	e, _, _ := newEngine(t, f)
	clock := time.Date(2026, 12, 29, 9, 30, 0, 0, beijing)
	recovered := clock.Add(time.Minute)
	e.now = func() time.Time { return clock }
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	for len(f.submitted) == 0 {
		f.errorSequence = nil
		if clock.Before(recovered) {
			f.errorSequence = []error{errors.New("教务请求失败（HTTP 502）")}
		}
		if wait := e.Step(context.Background()); len(f.submitted) == 0 {
			clock = clock.Add(wait)
		}
	}
	if late := clock.Sub(recovered); late < 0 || late > 2*time.Second {
		t.Fatalf("恢复后 %v 才提交", late)
	}
}

// 等开放的一夜里登录态会过期几次，每次都重新登录成功：不算「连续」失效，不能停
func TestClosedWaitResetsAuthFailures(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	closed := zhjw.Phase{Notice: "对不起，当前为非选课阶段！"}
	f.phases = []zhjw.Phase{closed}
	e, rec, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	e.Step(context.Background())
	for range MaxAuthFailures + 1 {
		f.phaseErrors = []error{zhjw.ErrUnauthenticated}
		f.phases = []zhjw.Phase{closed}
		e.Step(context.Background()) // 登录失效
		e.Step(context.Background()) // 重新登录后看到仍未开放
	}
	if s, _ := e.Status(); !s.Running || s.Phase != PhaseWaiting {
		t.Fatalf("不应停止：%+v", s)
	}
	steps(t, e, 5)
	if s, _ := e.Status(); s.Targets[0].Status != StatusSucceeded || len(rec.titles()) != 1 {
		t.Fatalf("%+v %v", s.Targets[0], rec.titles())
	}
}

// 夜里（23:00–6:00）教务只对校园网开放：整夜连不上也不能停，早上恢复后接着抢
func TestLoopSurvivesNightWhenZhjwIsUnreachable(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	e, rec, _ := newEngine(t, f)
	e.now = func() time.Time { return time.Date(2026, 12, 29, 1, 0, 0, 0, beijing) }
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	for range 500 {
		f.errorSequence = []error{fmt.Errorf("%w: timeout", zhjw.ErrUnreachable)}
		if wait := e.Step(context.Background()); wait > 30*time.Second {
			t.Fatalf("退避最多 30 秒，恢复后才能及时接上：%v", wait)
		}
	}
	s, _ := e.Status()
	if !s.Running || s.Phase != PhaseBackoff || !strings.Contains(s.PhaseText, "校园网") || len(rec.titles()) != 0 {
		t.Fatalf("%+v %v", s, rec.titles())
	}
	if len(s.Log) != 2 || s.Log[0].Count != 500 {
		t.Fatalf("同一个原因应合并成一条日志：%+v", s.Log)
	}
	e.now = func() time.Time { return time.Date(2026, 12, 29, 12, 0, 0, 0, beijing) }
	f.errorSequence = []error{zhjw.ErrUnreachable}
	e.Step(context.Background())
	if s, _ := e.Status(); s.PhaseText != "连不上教务" {
		t.Fatal(s.PhaseText)
	}
	steps(t, e, 5)
	if s, _ := e.Status(); s.Targets[0].Status != StatusSucceeded {
		t.Fatalf("%+v", s.Targets[0])
	}
}

func TestUpdateValidatesPersistsAndResets(t *testing.T) {
	f := newServer()
	e, _, st := newEngine(t, f)
	bad := [][]Target{
		{target("A-1", "01")},
		{target("A1", "01"), target("A1", "02")},
		{target("A1")},
		{target("A1", "01", "01")},
		{{CourseID: "A1", Term: term, Name: "A1", ClassIDs: []string{"01"}, Status: "weird"}},
	}
	for i, targets := range bad {
		if err := e.Update(targets, 1, false); !errors.Is(err, ErrInvalid) {
			t.Fatalf("case %d: %v", i, err)
		}
	}
	good := swap(Target{CourseID: "A1", Term: term, Name: "A1", ClassIDs: []string{"01", "03"}}, "B1", "05")
	if err := e.Update([]Target{good}, 0.1, false); err != nil {
		t.Fatal(err)
	}
	// 新引擎从库里接着读
	again := New(st, f, nil, &fakeAuth{}, &recorder{}, nopLogger{})
	s, _ := again.Status()
	if s.Interval != 0.5 || len(s.Targets) != 1 || s.Targets[0].Status != StatusActive || s.Targets[0].DropFirst.ClassID != "05" {
		t.Fatalf("%+v", s.State)
	}
	_ = st.ClearAccount()
	again.Reset()
	if s, _ := again.Status(); len(s.Targets) != 0 || s.Running {
		t.Fatalf("%+v", s.State)
	}
}

func TestEditsDuringRoundSurvive(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 0)}
	e, _, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	// 这一轮查询时用户把优先级改成 02, 01
	f.onQuery = func(int) {
		_ = e.Update([]Target{target("A1", "02", "01")}, 1, true)
	}
	e.Step(context.Background())
	s, _ := e.Status()
	if !reflect.DeepEqual(s.Targets[0].ClassIDs, []string{"02", "01"}) || s.Targets[0].CheckedAt == 0 {
		t.Fatalf("%+v", s.Targets[0])
	}
}

func TestSampleMessages(t *testing.T) {
	for _, kind := range []string{"success", "attention"} {
		if m, ok := SampleMessage(kind); !ok || m.Category != notify.CourseSelect || m.Body == "" {
			t.Fatal(kind)
		}
	}
}
