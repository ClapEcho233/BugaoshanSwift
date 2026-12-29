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

// 选课开放时段内、不在每分钟放出名额前后（PollDelay）的一刻
var now = time.UnixMilli(1_800_000_030_000)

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
	queueOnly     bool                // 提交只排队、不立即选上
	results       []zhjw.ResultStatus // 依次返回的提交结果（用完后为已处理完）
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
	if f.queueOnly {
		return zhjw.SubmitResponse{RedisKey: "k"}, nil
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
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.results) == 0 {
		return zhjw.ResultStatus{Finished: true}, nil
	}
	r := f.results[0]
	f.results = f.results[1:]
	return r, nil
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
		now:     func() time.Time { return now },
		pending: map[string]pendingSubmit{},
		backlog: &backlog{queued: map[string]time.Time{}},
		ready:   &ready{},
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

// 提交后教务一直在排队：接着查那次提交的结果，不重复提交；被拒了下一轮再提交
func TestQueuedSubmissionIsPolledNotResubmitted(t *testing.T) {
	f := newServer()
	f.queueOnly = true
	f.classes = []zhjw.OfferedClass{offered("101", "01", 1)}
	f.results = make([]zhjw.ResultStatus, 1) // 第二轮还没处理好
	f.results = append(f.results, zhjw.ResultStatus{Finished: true, Messages: []string{"课余量不足"}})
	r, targets := testRounder(f), []Target{target("101", "01")}
	for i, want := range []int{1, 1, 1, 2} {
		out := r.round(context.Background(), targets, "")
		if out.err != nil || len(f.submitted) != want || !targets[0].Active() {
			t.Fatalf("第 %d 轮：err=%v 提交 %d 次 %+v", i+1, out.err, len(f.submitted), targets[0])
		}
	}

	// 排队期间选上了：查已选课程时直接算成功
	r = testRounder(f)
	r.round(context.Background(), targets, "")
	f.selected = append(f.selected, chosen("101", "01"))
	r.round(context.Background(), targets, "")
	if targets[0].Status != StatusSucceeded || len(f.submitted) != 3 {
		t.Fatalf("%+v 提交 %d 次", targets[0], len(f.submitted))
	}
}

// 教务说「请勿重复提交」、手里没有那次提交的 redisKey（重启过）：隔一分钟再提交，不误停
func TestDuplicateSubmissionHoldsBeforeRetry(t *testing.T) {
	f := newServer()
	f.queueOnly = true
	f.classes = []zhjw.OfferedClass{offered("101", "01", 1)}
	f.results = []zhjw.ResultStatus{{Finished: true, Messages: []string{"该课堂已提交，正在处理中，请勿重复提交！"}}}
	r, targets, clock := testRounder(f), []Target{target("101", "01")}, now
	r.now = func() time.Time { return clock }
	for i, step := range []struct {
		wait time.Duration
		want int
	}{{0, 1}, {time.Second, 1}, {PendingHold - time.Second, 1}, {time.Second, 2}} {
		clock = clock.Add(step.wait)
		r.round(context.Background(), targets, "")
		if len(f.submitted) != step.want || !targets[0].Active() {
			t.Fatalf("第 %d 步：提交 %d 次 %+v", i+1, len(f.submitted), targets[0])
		}
	}
}

// 教务队列积压（有一次提交迟迟没有结果）：余量 0 的课也先排队，每 5 分钟一次；要先退课的不排；不积压了就不排
func TestBacklogQueuesFullClassesAhead(t *testing.T) {
	f := newServer()
	f.queueOnly = true
	f.classes = []zhjw.OfferedClass{offered("A", "01", 1), offered("B", "02", 0), offered("C", "01", 0)}
	f.selected = []zhjw.SelectedCourse{chosen("D", "01")}
	clock := time.Date(2026, 12, 29, 11, 0, 0, 0, beijing)
	r, targets := testRounder(f), []Target{target("A", "01"), target("B", "02"), swap(target("C", "01"), "D", "01")}
	r.now = func() time.Time { return clock }
	count := func(id string) (n int) {
		for _, e := range f.events {
			if e == "submit:"+id {
				n++
			}
		}
		return n
	}

	r.round(context.Background(), targets[1:], "") // 还不知道积压：不提交
	if count("B_02") != 0 {
		t.Fatal(f.events)
	}
	stuck := make([]zhjw.ResultStatus, 100)
	f.results = stuck
	r.round(context.Background(), targets, "") // 有余量的照常提交；刚提交、还没满一分钟，不算积压
	if count("A_01") != 1 || count("B_02") != 0 {
		t.Fatal(f.events)
	}
	clock = clock.Add(PendingWait)
	f.results = stuck
	r.round(context.Background(), targets, "")
	if count("B_02") != 1 || count("C_01") != 0 {
		t.Fatal(f.events)
	}
	for _, step := range []struct {
		wait time.Duration
		want int
	}{{2 * time.Minute, 1}, {3 * time.Minute, 2}} {
		clock = clock.Add(step.wait)
		f.results = stuck
		r.round(context.Background(), targets[1:], "")
		if count("B_02") != step.want {
			t.Fatalf("%v 后：%v", step.wait, f.events)
		}
	}

	// 很快有了结果：不积压了
	clock = clock.Add(QueueAheadEvery)
	f.results = []zhjw.ResultStatus{{Finished: true, Messages: []string{"课余量不足"}}}
	r.round(context.Background(), targets[1:], "")
	r.round(context.Background(), targets[1:], "")
	clock = clock.Add(QueueAheadEvery)
	r.round(context.Background(), targets[1:], "")
	if count("B_02") != 3 || count("C_01") != 0 || !targets[1].Active() || len(f.ids()) != 1 {
		t.Fatal(f.events)
	}
}

// 放出名额前备好 token 与验证码，看到余量时直接提交，不再现取；用过或放太久就现取
func TestPreparedCaptchaIsUsedAtRelease(t *testing.T) {
	f := newServer()
	f.classes = []zhjw.OfferedClass{offered("A", "01", 0), offered("B", "01", 0)}
	ocrCalls := 0
	r, targets := testRounder(f), []Target{target("A", "01"), target("B", "01")}
	r.selector.OCR = func(context.Context, []byte) (string, error) { ocrCalls++; return "ab12", nil }
	clock := time.Date(2026, 12, 29, 11, 0, 55, 0, beijing)
	r.now = func() time.Time { return clock }
	for range 2 {
		r.round(context.Background(), targets, "")
		clock = clock.Add(time.Second)
	}
	if ocrCalls != 1 || len(f.submitted) != 0 {
		t.Fatalf("只备一次：%d %v", ocrCalls, f.events)
	}
	f.classes[0].Remaining, f.classes[1].Remaining = 1, 1
	clock = time.Date(2026, 12, 29, 11, 1, 2, 0, beijing)
	r.round(context.Background(), targets, "")
	if ocrCalls != 2 || targets[0].Status != StatusSucceeded || targets[1].Status != StatusSucceeded {
		t.Fatalf("第一门用备好的、第二门现取：%d %+v", ocrCalls, targets)
	}

	// 放太久的不用
	f.classes = append(f.classes, offered("C", "01", 0))
	more := []Target{target("C", "01")}
	clock = time.Date(2026, 12, 29, 11, 1, 56, 0, beijing)
	r.round(context.Background(), more, "")
	f.classes[2].Remaining = 1
	clock = clock.Add(readyLife)
	r.round(context.Background(), more, "")
	if ocrCalls != 4 || more[0].Status != StatusSucceeded {
		t.Fatalf("%d %+v", ocrCalls, more)
	}
}

// 教务每分钟整分后几秒统一放出退掉的名额：这几秒密集查，平时按间隔、但不睡过起点；不在选课时段照旧
func TestPollDelayAlignsWithMinuteRelease(t *testing.T) {
	at := func(hour, second, ms int) time.Time {
		return time.Date(2026, 12, 29, hour, 5, second, ms*int(time.Millisecond), beijing)
	}
	for _, c := range []struct {
		now      time.Time
		interval float64
		want     time.Duration
	}{
		{at(11, 30, 0), 1, time.Second},
		{at(11, 58, 0), 5, 1700 * time.Millisecond},
		{at(11, 59, 200), 1, 500 * time.Millisecond},
		{at(11, 59, 700), 1, releaseGap},
		{at(11, 0, 500), 1, releaseGap},
		{at(11, 7, 600), 10, releaseGap},
		{at(11, 8, 0), 1, time.Second},
		{at(8, 2, 0), 1, time.Second},
		{at(22, 2, 0), 1, time.Second},
	} {
		if got := PollDelay(c.now, c.interval); got != c.want {
			t.Fatalf("%v 间隔 %v：%v", c.now, c.interval, got)
		}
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
		{"开放时段教务断线", after, zhjw.ErrUnreachable, 8, 5 * time.Second},
		{"开放前断线", before, zhjw.ErrUnreachable, 8, 30 * time.Second},
		{"当天关闭后断线", time.Date(2026, 12, 29, 22, 0, 0, 0, beijing), zhjw.ErrUnreachable, 8, 30 * time.Second},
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
// 教务断线后旧的 redisKey 等不到结果（2026-12-29 实测）：恢复后立刻重新提交
func TestOutageForgetsQueuedSubmission(t *testing.T) {
	f := newServer()
	f.queueOnly = true
	f.classes = []zhjw.OfferedClass{offered("A1", "01", 1)}
	f.results = make([]zhjw.ResultStatus, 3*zhjw.ResultPolls)
	e, _, _ := newEngine(t, f)
	_ = e.Update([]Target{target("A1", "01")}, 1, true)
	e.Step(context.Background())
	e.Step(context.Background())
	if len(f.submitted) != 1 {
		t.Fatalf("排队时不重复提交：%d", len(f.submitted))
	}
	f.errorSequence = []error{fmt.Errorf("%w: EOF", zhjw.ErrUnreachable)}
	e.Step(context.Background())
	e.Step(context.Background())
	if len(f.submitted) != 2 {
		t.Fatalf("断线恢复后应重新提交：%d", len(f.submitted))
	}
}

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
