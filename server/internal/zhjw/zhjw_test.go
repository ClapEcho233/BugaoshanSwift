package zhjw

// 期望值与 BugaoshanSwiftTests/CourseSelectTests.swift 同一组（fixture 同一份），改一侧同步另一侧

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

func fixture(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func ids(list []SelectedCourse) []string {
	out := []string{}
	for _, c := range list {
		out = append(out, c.CourseID+"_"+c.ClassID)
	}
	return out
}

func TestParsesSearchByCourseID(t *testing.T) {
	result, err := ParseCourseList(fixture(t, "course_select_search.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Classes) != 5 {
		t.Fatalf("classes = %d", len(result.Classes))
	}
	for _, c := range result.Classes {
		if c.CourseID != "314003030" || c.Term != "2026-2027-2-1" {
			t.Fatalf("unexpected %+v", c)
		}
	}
	first := result.Classes[0]
	want := OfferedClass{
		CourseID: "314003030", ClassID: "01", Term: "2026-2027-2-1", Name: "应用密码学", Credits: 3,
		Teacher: "赵亮*", Department: "网安学院", Campus: "江安", Remaining: 3, Capacity: 17,
		ModeCode: "02", ModeName: "志愿式",
		Restriction: "允许院系专业： 网络空间安全学院信息与计算科学（网络空间安全方向）（强基计划）\n允许修读类型 主修",
		Sessions: []ClassSession{{Weekday: 1, StartSection: 1, Length: 3, Weeks: "1-16周",
			Campus: "江安", Building: "一教D座", Room: "D107"}},
	}
	if !reflect.DeepEqual(first, want) {
		t.Fatalf("first =\n%+v\nwant\n%+v", first, want)
	}
	if !first.HasSeat() || result.Classes[1].Remaining != 0 || result.Classes[1].HasSeat() {
		t.Fatal("余量判断不对")
	}
	if got := ids(result.Selected); !reflect.DeepEqual(got, []string{"105803020_40", "107118000_09", "314003030_02", "888007010A58_09"}) {
		t.Fatalf("selected = %v", got)
	}
	wantSelected := SelectedCourse{CourseID: "314003030", ClassID: "02", Term: "2026-2027-2-1", Name: "应用密码学",
		Teacher: "杨进*", Credits: 3, Property: "必修", StatusCode: "016", StatusName: "置入", PlanNumber: "202503250895"}
	if result.Selected[2] != wantSelected {
		t.Fatalf("selected[2] = %+v", result.Selected[2])
	}
	if result.Selected[0].StatusName != "拟选" || result.PlanNumber() != "202503250895" {
		t.Fatal("状态或方案号不对")
	}
}

func TestMergesRowsOfOneClassAndKeepsEdgeCases(t *testing.T) {
	result, err := ParseCourseList(fixture(t, "course_select_rows.json"))
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, c := range result.Classes {
		got = append(got, c.CourseID+"_"+c.ClassID)
	}
	if !reflect.DeepEqual(got, []string{"101075020_01", "312023030_01", "101014060_01", "888005010A37_18"}) {
		t.Fatalf("classes = %v", got)
	}
	music := result.Classes[0]
	var weeks []string
	for _, s := range music.Sessions {
		weeks = append(weeks, s.Weeks)
	}
	if !reflect.DeepEqual(weeks, []string{"2-4周", "5-6周", "7-9周", "10-12周"}) {
		t.Fatalf("weeks = %v", weeks)
	}
	if s := music.Sessions[0]; s.Weekday != 3 || s.StartSection != 10 || s.StartSection+s.Length-1 != 12 {
		t.Fatalf("session = %+v", s)
	}
	if c := result.Classes[1]; c.ModeCode != "01" || c.ModeName != "直选式" || c.Remaining != 8 {
		t.Fatalf("direct = %+v", c)
	}
	if len(result.Classes[2].Sessions) != 0 {
		t.Fatal("毕业论文没有上课时间")
	}
	if c := result.Classes[3]; c.Remaining != -29 || c.HasSeat() {
		t.Fatalf("超额 = %+v", c)
	}
	if result.Selected == nil || len(result.Selected) != 0 {
		t.Fatal(`yxkclist 是 "[]"：空但不是缺失`)
	}
}

func TestSelectedOnlyAndMissingList(t *testing.T) {
	result, err := ParseCourseList(fixture(t, "course_select_selected.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Classes) != 0 || len(result.Selected) != 4 {
		t.Fatalf("classes=%d selected=%d", len(result.Classes), len(result.Selected))
	}
	missing, err := ParseCourseList(`{"rwRxkZlList":[]}`)
	if err != nil || missing.Selected != nil {
		t.Fatal("缺 yxkclist 应为 nil")
	}
	if _, err := ParseCourseList(`{"foo":1}`); !errors.Is(err, ErrFormat) {
		t.Fatal("缺 rwRxkZlList 应报错")
	}
}

func TestPhasePages(t *testing.T) {
	html := fixture(t, "course_select_closed.html")
	if p := ParsePhase(html); p.Open() || p.Notice != "对不起，当前为非选课阶段！" {
		t.Fatalf("closed = %+v", p)
	}
	if LooksLikeLoginPage(html) {
		t.Fatal("非选课阶段提示页不是登录页")
	}
	open := `<a href="/student/courseSelect/planCourse/index?fajhh=202503250895">方案选课</a>
<input type="hidden" id="tokenValue" name="tokenValue" value="8f2c1e">`
	if p := ParsePhase(open); p.Token != "8f2c1e" || p.PlanNumber != "202503250895" {
		t.Fatalf("open = %+v", p)
	}
	if p := ParsePhase(`<input value='abc' type="hidden" name="tokenValue"/>`); p.Token != "abc" || p.PlanNumber != "" {
		t.Fatalf("swapped = %+v", p)
	}
	if ParsePhase(`<input name="tokenValue" value="">`).Open() {
		t.Fatal("空 token 不算开放")
	}
	if !LooksLikeLoginPage(`<html><form id="loginForm" action="/j_spring_security_check"><input name="j_username"></form></html>`) {
		t.Fatal("Spring Security 表单是登录页")
	}
}

func TestCodec(t *testing.T) {
	if got := Kcms("应用密码学", "01"); got != "24212,29992,23494,30721,23398,95,48,49," {
		t.Fatal(got)
	}
	if got := Kcms("𠀀A", "02"); got != "55360,56320,65,95,48,50," {
		t.Fatal(got)
	}
	if got := KcIds("888005010A31", "01", "2026-2027-2-1"); got != "888005010A31_01_2026-2027-2-1" {
		t.Fatal(got)
	}
	form := SubmitForm(ClassRef{CourseID: "314003030", ClassID: "01", Term: "2026-2027-2-1", Name: "应用密码学"},
		"202503250895", "an83", "tok")
	want := "dealType=5&fajhh=202503250895&fj=0&kcIds=314003030_01_2026-2027-2-1" +
		"&kcms=24212%2C29992%2C23494%2C30721%2C23398%2C95%2C48%2C49%2C" +
		"&sj=0_0&kclbdm=&kzh=&xqh=&kclbdm2=&inputCode=an83&tokenValue=tok"
	if form != want {
		t.Fatalf("form =\n%s\nwant\n%s", form, want)
	}
	for keyword, part := range map[string]string{
		" 314003030 ":  "&kch=314003030&kcm=&",
		"888005010A31": "&kch=888005010A31&kcm=&",
		"密码":           "&kch=&kcm=%E5%AF%86%E7%A0%81&",
		"体育-2篮球":       "&kch=&kcm=",
	} {
		if !strings.Contains(QueryForm(keyword), part) {
			t.Fatalf("%q → %s", keyword, QueryForm(keyword))
		}
	}
	if IsCourseID("abc") {
		t.Fatal("abc 不是课程号")
	}
	if got := DropForm("312023030", "02", "1", "t"); got != "fajhh=1&kch=312023030&kxh=02&tokenValue=t" {
		t.Fatal(got)
	}
	if got := ResultForm("k", 1); got != "kcNum=1&redisKey=k" {
		t.Fatal(got)
	}
}

func TestResponses(t *testing.T) {
	cases := map[string]SubmitResponse{
		`{"result":"ok","redisKey":"rk1"}`: {RedisKey: "rk1"},
		// 2026-12-16 实测回包（redisKey 里的学号、token 已替换）
		`{"result":"ok","redisKey":"2025000000000:1797398579609","token":"00000000000000000000000000000000"}`: {RedisKey: "2025000000000:1797398579609"},
		`{"result":"验证码错误！"}`: {Message: "验证码错误！"},
		`{"result":"ok"}`:     {Message: NoResult},
		`<div class="alert alert-danger"><button>✕</button> 对不起，当前为非选课阶段！</div>`: {Message: "对不起，当前为非选课阶段！"},
	}
	for body, want := range cases {
		if got := ParseSubmit(body); got != want {
			t.Fatalf("%s → %+v", body, got)
		}
	}
	// 2026-12-16 实测：成功与院系限制被拒
	success := ParseResult(`{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}`)
	if !success.Finished || !reflect.DeepEqual(success.Messages, []string{"选课成功！"}) || success.Rejection() != "" {
		t.Fatalf("%+v", success)
	}
	rejected := ParseResult(`{"result":["","316102010_02:对不起，您不满足课程学生院系的要求！"],"isFinish":true,"schoolId":"100006"}`)
	if rejected.Rejection() != "对不起，您不满足课程学生院系的要求！" || Classify(rejected.Rejection()) != FailurePermanent {
		t.Fatalf("%+v", rejected)
	}
	if (ResultStatus{Messages: []string{"排队中"}}).Rejection() != "" {
		t.Fatal("没处理完不算拒绝")
	}
	if got := ParseDrop("删除课程成功！"); got != (DropResponse{OK: true, Message: "删除课程成功！"}) {
		t.Fatalf("%+v", got)
	}
	if got := ParseResult(`{"isFinish":false}`); got.Finished || len(got.Messages) != 0 {
		t.Fatalf("%+v", got)
	}
	if got := ParseResult("oops"); got.Finished || len(got.Messages) != 0 {
		t.Fatalf("%+v", got)
	}
	if got := ParseDrop(`{"result":"ok"}`); got != (DropResponse{OK: true}) {
		t.Fatalf("%+v", got)
	}
	if got := ParseDrop(`{"result":"该课程不允许退课"}`); got != (DropResponse{Message: "该课程不允许退课"}) {
		t.Fatalf("%+v", got)
	}
}

func TestClassifyAndCaptcha(t *testing.T) {
	for message, want := range map[string]FailureKind{
		"验证码错误！":        FailureCaptcha,
		"校验失败！":         FailureCaptcha,
		"对不起，当前为非选课阶段！": FailureClosed,
		"课余量不足":         FailureRetry,
		"该课堂已选满":        FailureRetry,
		"该课堂已提交，正在处理中，请勿重复提交！": FailureRetry, // 2026-12-29 正选实测
		"该课程已选":              FailurePermanent,
		"与已选课程上课时间冲突":        FailurePermanent,
		"超出学分上限":             FailurePermanent,
		"对不起，您不满足课程学生院系的要求！": FailurePermanent,
		"服务器内部错误":            FailureRetry,
	} {
		if got := Classify(message); got != want {
			t.Fatalf("%s → %v", message, got)
		}
	}
	for raw, want := range map[string]string{"xan83": "an83", "AN-83": "an83", "an8": "", "": ""} {
		if got := NormalizeCaptcha(raw); got != want {
			t.Fatalf("%q → %q", raw, got)
		}
	}
}

// MARK: - 组合操作

// fakeAPI 脚本化的假选课接口
type fakeAPI struct {
	mu              sync.Mutex
	phase           *Phase
	dropPhase       Phase
	submitResponses []SubmitResponse
	results         []ResultStatus
	dropResponse    DropResponse
	query           func(string) (CourseList, error)

	phaseFetches, captchaFetches, resultQueries int
	submitted, dropped                          []string
}

func newFakeAPI() *fakeAPI {
	return &fakeAPI{
		dropPhase:    Phase{Token: "dropToken"},
		dropResponse: DropResponse{OK: true},
		query:        func(string) (CourseList, error) { return CourseList{Selected: []SelectedCourse{}}, nil },
	}
}

func (f *fakeAPI) FetchPhase(context.Context) (Phase, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.phaseFetches++
	if f.phase != nil {
		return *f.phase, nil
	}
	return Phase{Token: fmt.Sprintf("token%d", f.phaseFetches)}, nil
}

func (f *fakeAPI) FetchDropPhase(context.Context) (Phase, error) { return f.dropPhase, nil }

func (f *fakeAPI) QueryCourses(_ context.Context, keyword string) (CourseList, error) {
	return f.query(keyword)
}

func (f *fakeAPI) FetchCaptcha(context.Context) ([]byte, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.captchaFetches++
	return []byte{0xFF, 0xD8}, nil
}

func (f *fakeAPI) Submit(_ context.Context, form string) (SubmitResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.submitted = append(f.submitted, form)
	if len(f.submitResponses) == 0 {
		return SubmitResponse{Message: "未安排回包"}, nil
	}
	r := f.submitResponses[0]
	f.submitResponses = f.submitResponses[1:]
	return r, nil
}

func (f *fakeAPI) QueryResult(context.Context, string, int) (ResultStatus, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.resultQueries++
	if len(f.results) == 0 {
		return ResultStatus{Finished: true}, nil
	}
	r := f.results[0]
	f.results = f.results[1:]
	return r, nil
}

func (f *fakeAPI) Drop(_ context.Context, form string) (DropResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.dropped = append(f.dropped, form)
	return f.dropResponse, nil
}

func testSelector(api API, ocr string) Selector {
	return Selector{
		API:   api,
		OCR:   func(context.Context, []byte) (string, error) { return ocr, nil },
		Sleep: func(context.Context, time.Duration) error { return nil },
	}
}

// 组合操作的样例用 fixture 里一门直选式课（不是用户已选的课）
var target = ClassRef{CourseID: "312023030", ClassID: "01", Term: "2026-2027-2-1", Name: "设施布局与材料处理（全英文）"}

func selectedCourse(courseID, classID string) SelectedCourse {
	return SelectedCourse{CourseID: courseID, ClassID: classID, Term: "2026-2027-2-1", Name: "设施布局与材料处理（全英文）",
		Credits: 3, Property: "任选", StatusCode: "008", StatusName: "拟选", PlanNumber: "202503250895"}
}

func TestSelectSucceedsAfterCaptchaRetry(t *testing.T) {
	api := newFakeAPI()
	api.submitResponses = []SubmitResponse{{Message: "验证码错误"}, {RedisKey: "rk"}}
	api.results = []ResultStatus{{}, {Finished: true, Messages: []string{"选课成功"}}}
	api.query = func(string) (CourseList, error) {
		return CourseList{Selected: []SelectedCourse{selectedCourse("312023030", "01")}}, nil
	}
	report, err := testSelector(api, "an83").Select(context.Background(), target, "202503250895")
	if err != nil {
		t.Fatal(err)
	}
	if report.Outcome.Kind != Selected || report.Outcome.Hit != selectedCourse("312023030", "01") {
		t.Fatalf("%+v", report.Outcome)
	}
	if len(api.submitted) != 2 || api.phaseFetches != 2 || api.resultQueries != 2 {
		t.Fatalf("submitted=%d phase=%d results=%d", len(api.submitted), api.phaseFetches, api.resultQueries)
	}
	if !strings.Contains(api.submitted[1], "inputCode=an83&tokenValue=token2") {
		t.Fatal("每次提交前重新取 token：" + api.submitted[1])
	}
}

func TestSelectClosedPermanentUnconfirmed(t *testing.T) {
	closedAPI := newFakeAPI()
	closedAPI.phase = &Phase{Notice: "对不起，当前为非选课阶段！"}
	closed, _ := testSelector(closedAPI, "an83").Select(context.Background(), target, "")
	if closed.Outcome != (SelectOutcome{Kind: Closed, Message: "对不起，当前为非选课阶段！"}) || len(closedAPI.submitted) != 0 {
		t.Fatalf("%+v", closed.Outcome)
	}

	conflictAPI := newFakeAPI()
	conflictAPI.submitResponses = []SubmitResponse{{Message: "与已选课程上课时间冲突"}}
	conflict, _ := testSelector(conflictAPI, "an83").Select(context.Background(), target, "")
	if conflict.Outcome != (SelectOutcome{Kind: Failed, Message: "与已选课程上课时间冲突", Failure: FailurePermanent}) {
		t.Fatalf("%+v", conflict.Outcome)
	}

	missingAPI := newFakeAPI()
	missingAPI.submitResponses = []SubmitResponse{{RedisKey: "rk"}}
	missingAPI.results = []ResultStatus{{Finished: true, Messages: []string{"选课成功！"}}}
	missing, _ := testSelector(missingAPI, "an83").Select(context.Background(), target, "")
	if missing.Outcome != (SelectOutcome{Kind: Unconfirmed, Message: "选课成功！"}) || missing.Selected == nil || len(missing.Selected) != 0 {
		t.Fatalf("%+v %v", missing.Outcome, missing.Selected)
	}

	// 处理完给了拒绝原话：按原话分类
	restrictedAPI := newFakeAPI()
	restrictedAPI.submitResponses = []SubmitResponse{{RedisKey: "rk"}}
	restrictedAPI.results = []ResultStatus{{Finished: true, Messages: []string{"对不起，您不满足课程学生院系的要求！"}}}
	restricted, _ := testSelector(restrictedAPI, "an83").Select(context.Background(), target, "")
	if restricted.Outcome != (SelectOutcome{Kind: Failed, Message: "对不起，您不满足课程学生院系的要求！", Failure: FailurePermanent}) {
		t.Fatalf("%+v", restricted.Outcome)
	}

	// 上一次提交还在排队时再提交：等它出结果，不能当成拒绝停掉这门课
	pendingAPI := newFakeAPI()
	pendingAPI.submitResponses = []SubmitResponse{{RedisKey: "rk"}}
	pendingAPI.results = []ResultStatus{{Finished: true, Messages: []string{"该课堂已提交，正在处理中，请勿重复提交！"}}}
	pending, _ := testSelector(pendingAPI, "an83").Select(context.Background(), target, "")
	if pending.Outcome != (SelectOutcome{Kind: Failed, Message: "该课堂已提交，正在处理中，请勿重复提交！", Failure: FailureRetry}) {
		t.Fatalf("%+v", pending.Outcome)
	}

	fullAPI := newFakeAPI()
	fullAPI.submitResponses = []SubmitResponse{{RedisKey: "rk"}}
	fullAPI.results = []ResultStatus{{Finished: true, Messages: []string{"课余量不足"}}}
	full, _ := testSelector(fullAPI, "an83").Select(context.Background(), target, "")
	if full.Outcome != (SelectOutcome{Kind: Failed, Message: "课余量不足", Failure: FailureRetry}) {
		t.Fatalf("%+v", full.Outcome)
	}
}

func TestCaptchaUnreadableThreeTimesGivesUp(t *testing.T) {
	api := newFakeAPI()
	report, _ := testSelector(api, "a?").Select(context.Background(), target, "")
	if report.Outcome.Kind != Failed || report.Outcome.Failure != FailureCaptcha || api.captchaFetches != 3 || len(api.submitted) != 0 {
		t.Fatalf("%+v captcha=%d", report.Outcome, api.captchaFetches)
	}
}

func TestDropConfirmsAgainstSelectedList(t *testing.T) {
	api := newFakeAPI()
	course := selectedCourse("312023030", "02")
	dropped, _ := testSelector(api, "an83").Drop(context.Background(), course, "")
	if dropped.Outcome.Kind != Dropped || !reflect.DeepEqual(api.dropped, []string{"fajhh=202503250895&kch=312023030&kxh=02&tokenValue=dropToken"}) {
		t.Fatalf("%+v %v", dropped.Outcome, api.dropped)
	}

	stuck := newFakeAPI()
	stuck.dropResponse = DropResponse{Message: "该课程不允许退课"}
	stuck.query = func(string) (CourseList, error) { return CourseList{Selected: []SelectedCourse{course}}, nil }
	failed, _ := testSelector(stuck, "an83").Drop(context.Background(), course, "")
	if failed.Outcome != (DropOutcome{Kind: DropFailed, Message: "该课程不允许退课"}) {
		t.Fatalf("%+v", failed.Outcome)
	}
}

// MARK: - HTTP 层

type nopLogger struct{}

func (nopLogger) Debug(string, ...any) {}
func (nopLogger) Info(string, ...any)  {}
func (nopLogger) Warn(string, ...any)  {}
func (nopLogger) Error(string, ...any) {}

// fixedSession 每次给同一个客户端，记录 fresh 次数
type fixedSession struct {
	client *httpclient.CookieClient
	fresh  int
}

func (s *fixedSession) Client(_ context.Context, fresh bool) (*httpclient.CookieClient, error) {
	if fresh {
		s.fresh++
	}
	return s.client, nil
}

func withServer(t *testing.T, handler http.HandlerFunc) *Client {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	old := Base
	Base = srv.URL
	t.Cleanup(func() { Base = old })
	return NewClient(&fixedSession{client: httpclient.New(nopLogger{})}, nopLogger{})
}

func TestClientSendsCourseListQuery(t *testing.T) {
	body := fixture(t, "course_select_search.json")
	var gotPath, gotForm string
	client := withServer(t, func(w http.ResponseWriter, r *http.Request) {
		_ = r.ParseForm()
		gotPath, gotForm = r.URL.Path, r.PostForm.Get("kch")
		w.Header().Set("Content-Type", "application/json;charset=UTF-8")
		_, _ = w.Write([]byte(body))
	})
	result, err := client.QueryCourses(context.Background(), "314003030")
	if err != nil || len(result.Classes) != 5 {
		t.Fatalf("%v %d", err, len(result.Classes))
	}
	if gotPath != "/student/courseSelect/freeCourse/courseList" || gotForm != "314003030" {
		t.Fatalf("%s %s", gotPath, gotForm)
	}
}

func TestClientLoginPageAndRateLimit(t *testing.T) {
	hits := 0
	client := withServer(t, func(w http.ResponseWriter, r *http.Request) {
		hits++
		_, _ = w.Write([]byte(`<html><form id="loginForm" action="/j_spring_security_check"><input name="j_username"></form></html>`))
	})
	if _, err := client.FetchPhase(context.Background()); !errors.Is(err, ErrUnauthenticated) {
		t.Fatalf("err = %v", err)
	}
	if hits != 2 || client.session.(*fixedSession).fresh != 1 {
		t.Fatalf("会话失效时重新登录再试一次：hits=%d", hits)
	}

	limited := withServer(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html><body>请勿频繁刷新本页面</body></html>`))
	})
	if _, err := limited.QueryCourses(context.Background(), "1"); !errors.Is(err, ErrRateLimited) {
		t.Fatalf("err = %v", err)
	}
}

// 选课首页回 5xx：换会话重试一次；还是 5xx 就报错退避，不能当成「不在选课时间」
func TestBrokenPageRefreshesSessionInsteadOfClosed(t *testing.T) {
	hits, broken := 0, 1
	client := withServer(t, func(w http.ResponseWriter, r *http.Request) {
		hits++
		if hits <= broken {
			w.WriteHeader(http.StatusInternalServerError)
			_, _ = w.Write([]byte(`<html><body>500 Servlet Exception</body></html>`))
			return
		}
		_, _ = w.Write([]byte(`<html><input type="hidden" id="tokenValue" name="tokenValue" value="tk"></html>`))
	})
	phase, err := client.FetchPhase(context.Background())
	if err != nil || !phase.Open() || hits != 2 || client.session.(*fixedSession).fresh != 1 {
		t.Fatalf("%+v %v hits=%d", phase, err, hits)
	}

	// 刚换过会话还是 5xx：是教务整体出错，不反复重新登录
	hits, broken = 0, 100
	_, err = client.FetchPhase(context.Background())
	if err == nil || errors.Is(err, ErrUnauthenticated) || !strings.Contains(err.Error(), "HTTP 500") {
		t.Fatalf("err = %v", err)
	}
	if hits != 1 || client.session.(*fixedSession).fresh != 1 {
		t.Fatalf("hits=%d fresh=%d", hits, client.session.(*fixedSession).fresh)
	}
}

func TestUnreachableAndCampusOnlyHours(t *testing.T) {
	client := withServer(t, func(http.ResponseWriter, *http.Request) {})
	if err := CheckReachable(context.Background()); err != nil {
		t.Fatal(err)
	}
	down := httptest.NewServer(http.NotFoundHandler())
	down.Close()
	Base = down.URL
	if err := CheckReachable(context.Background()); !errors.Is(err, ErrUnreachable) {
		t.Fatalf("err = %v", err)
	}
	if _, err := client.FetchPhase(context.Background()); !errors.Is(err, ErrUnreachable) {
		t.Fatalf("err = %v", err)
	}
	for hour, want := range map[int]bool{0: true, 5: true, 6: false, 9: false, 22: false, 23: true} {
		if got := CampusOnlyAt(time.Date(2026, 12, 29, hour, 0, 0, 0, beijing).UTC()); got != want {
			t.Fatalf("%d 点：%v", hour, got)
		}
	}
}
