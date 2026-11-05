package qe

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

type quietLogger struct{}

func (quietLogger) Debug(string, ...any) {}
func (quietLogger) Info(string, ...any)  {}
func (quietLogger) Warn(string, ...any)  {}
func (quietLogger) Error(string, ...any) {}

// 字段形态取自 Swift 版 XscQeTests 的真实响应 fixture（2026-09 实测）
const activityListFixture = `{
  "YearTime":[{"text":"","value":""}],
  "PageData":{"CurrentPage":1,"TotalPages":2,"TotalItems":11,"ItemsPerPage":10,
    "Items":[{"Id":"34ccadc1-1234","ActionName":"团日活动","PublishUnitName":"网安0101班",
      "ActionTime":"2026-09-16 15:30:00至2026-09-18 16:00:00","BMTime":"2026-09-16 20:02:00至2026-09-19 15:30:00",
      "ActionField":"江安一教B座B503","ActionType":"德育素质","TypeName":"班团会议","ActionLevel":"班级",
      "SignStatus":"1","RoleName":"","QDStatus":"1","QTStatus":0,"IsQD":"1","IsQT":1}]}
}`

const detailFixture = `{"Data":{"Id":"2b65e14a-c805","ActionName":"草坪音乐节","ActionField":"望江校区体育中心露天体育场",
  "IsQD":"1","IsQT":"0","QDTime":"2026-09-29 18:40:00至2026-09-29 19:10:00","QTTime":"","QDTypeName":"拍照签到"},
  "ActionRole":[]}`

func TestActivitiesAndDetail(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" || r.Header.Get("Referer") == "" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch r.URL.Path {
		case "/StudentJudge2/GetActivityPageList":
			if r.URL.Query().Get("status") != "2" || r.URL.Query().Get("pageIndex") != "1" {
				t.Errorf("查询参数不符: %s", r.URL.RawQuery)
			}
			w.Write([]byte(activityListFixture))
		case "/StudentJudge2/GetActivityDetail":
			w.Write([]byte(detailFixture))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()
	old := Base
	Base = srv.URL
	defer func() { Base = old }()

	c := NewClient()
	page, err := c.Activities(context.Background(), "tok", StatusParticipated, 1)
	if err != nil || page.TotalPages != 2 || len(page.Items) != 1 {
		t.Fatalf("列表解析失败: %+v %v", page, err)
	}
	a := page.Items[0]
	if a.ID != "34ccadc1-1234" || !a.SignedUp() || a.MissingSignIn() || !a.MissingSignOut() {
		t.Fatalf("签到状态解析不符（数字与字符串混用）: %+v", a)
	}
	d, err := c.Detail(context.Background(), "tok", "2b65e14a-c805")
	if err != nil || d.QDTypeName != "拍照签到" || d.QTTime != "" {
		t.Fatalf("详情解析失败: %+v %v", d, err)
	}
	if _, err := c.Activities(context.Background(), "expired", 1, 1); !errors.Is(err, ErrUnauthenticated) {
		t.Fatalf("401 应映射为登录过期: %v", err)
	}
}

func TestApplyAndRoles(t *testing.T) {
	var form url.Values
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/StudentJudge2/GetActivityDetail":
			// 字段形态同 Swift XscQeTests 的真实详情 fixture
			w.Write([]byte(`{"Data":{"Id":"2b65e14a-c805","ActionName":"草坪音乐节","SignStatus":"0","UserRole":null},
  "ActionRole":[{"text":"队员","value":"队员"},{"text":"负责人","value":"负责人"}],"ActionRoleIndex":0,"ActionRoleText":""}`))
		case "/StudentJudge2/SaveApplyActivity":
			if r.Method != http.MethodPost || !strings.HasPrefix(r.Header.Get("Content-Type"), "application/x-www-form-urlencoded") {
				t.Errorf("报名应为 urlencoded 表单 POST: %s %s", r.Method, r.Header.Get("Content-Type"))
			}
			r.ParseForm()
			form = r.PostForm
			if form.Get("ActionId") == "full" {
				w.Write([]byte(`{"errcode":1,"errmsg":"报名人数已满 "}`))
				return
			}
			w.Write([]byte(`{"errcode":0,"errmsg":""}`))
		default:
			w.Write([]byte(`{"Data":{}}`))
		}
	}))
	defer srv.Close()
	old := Base
	Base = srv.URL
	defer func() { Base = old }()

	c := NewClient()
	d, err := c.Detail(context.Background(), "tok", "2b65e14a-c805")
	if err != nil || d.SignedUp() {
		t.Fatalf("详情: %+v %v", d, err)
	}
	role, ok := d.DefaultRole()
	if !ok || role.Value != "队员" {
		t.Fatalf("默认角色取 ActionRoleIndex: %+v", role)
	}
	res, err := c.Apply(context.Background(), "tok", "2b65e14a-c805", role.Value)
	if err != nil || !res.OK() || form.Get("ActionId") != "2b65e14a-c805" || form.Get("UserRole") != "队员" {
		t.Fatalf("报名: %+v %v %v", res, err, form)
	}
	if res, err := c.Apply(context.Background(), "tok", "full", ""); err != nil || res.OK() || res.Msg != "报名人数已满" || form.Has("UserRole") {
		t.Fatalf("拒绝应带 errmsg、无角色时不传 UserRole: %+v %v %v", res, err, form)
	}
	if _, err := c.Apply(context.Background(), "tok", "x", ""); err != nil {
		t.Fatal(err)
	}
}

func TestDefaultRoleFallback(t *testing.T) {
	d := Detail{Roles: []Role{{Text: "", Value: ""}, {Text: "观众", Value: "1"}}, RoleIndex: 0}
	if r, ok := d.DefaultRole(); !ok || r.Value != "1" {
		t.Fatalf("默认项是空占位时取第一个有效角色: %+v", r)
	}
	d.RoleIndex = 9
	if r, ok := d.DefaultRole(); !ok || r.Value != "1" {
		t.Fatalf("越界时取第一个有效角色: %+v", r)
	}
	if _, ok := (Detail{}).DefaultRole(); ok {
		t.Fatal("没有角色时不带 UserRole")
	}
}

func TestParseRange(t *testing.T) {
	start, end, ok := ParseRange("2026-09-29 18:40:00至2026-09-29 19:10:00")
	want := time.Date(2026, 9, 29, 10, 40, 0, 0, time.UTC)
	if !ok || !start.Equal(want) || end.Sub(start) != 30*time.Minute {
		t.Fatalf("应按北京时间解析: %v %v %v", start, end, ok)
	}
	if _, _, ok := ParseRange("2026-09-29 18:40至2026-09-29 19:10"); !ok {
		t.Fatal("应兼容无秒格式")
	}
	for _, bad := range []string{"", "2026-09-29 18:40:00", "2026-09-29 19:10:00至2026-09-29 18:40:00"} {
		if _, _, ok := ParseRange(bad); ok {
			t.Errorf("%q 不应解析成功", bad)
		}
	}
}

func TestSSOExtractsToken(t *testing.T) {
	var xsc *httptest.Server
	id := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer access" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		http.Redirect(w, r, xsc.URL+"/StuIndex?id_token=jwt", http.StatusSeeOther)
	}))
	defer id.Close()
	xsc = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Error("跨源跳转不应转发统一认证 Bearer")
		}
		w.Write([]byte(`<script>sessionStorage.setItem('token','qe-token-123');sessionStorage.setItem('refresh_token','r')</script>`))
	}))
	defer xsc.Close()
	old := SSOURL
	SSOURL = id.URL + "/enduser/sp/sso/scdxplugin_jwt67"
	defer func() { SSOURL = old }()

	token, err := SSO(httpclient.New(quietLogger{}), "access")
	if err != nil || token != "qe-token-123" {
		t.Fatalf("SSO: %q %v", token, err)
	}
	if _, err := SSO(httpclient.New(quietLogger{}), "wrong"); !errors.Is(err, ErrUnauthenticated) {
		t.Fatalf("统一认证被拒应映射为登录过期: %v", err)
	}
}
