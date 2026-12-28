package httpclient

// 语义测试自 BugaoshanSwiftTests/CookieClientTests.swift 移植：
// per-host jar、父域匹配、Set-Cookie 切分、手动重定向、跨源敏感头剥离、重定向上限。

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

type testLogger struct{}

func (testLogger) Debug(string, ...any) {}
func (testLogger) Info(string, ...any)  {}
func (testLogger) Warn(string, ...any)  {}
func (testLogger) Error(string, ...any) {}

func mustURL(t *testing.T, s string) *url.URL {
	t.Helper()
	u, err := url.Parse(s)
	if err != nil {
		t.Fatalf("URL 解析失败: %v", err)
	}
	return u
}

// MARK: - Cookie jar

func TestStoresAndSendsCookiesSameHost(t *testing.T) {
	var lastCookie string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/set" {
			w.Header().Set("Set-Cookie", "session=abc; Path=/; HttpOnly")
			return
		}
		lastCookie = r.Header.Get("Cookie")
	}))
	defer srv.Close()

	client := New(testLogger{})
	base := mustURL(t, srv.URL)
	setURL := base.JoinPath("/set")
	apiURL := base.JoinPath("/api")
	if _, err := client.Send(Request{Method: http.MethodGet, URL: setURL}); err != nil {
		t.Fatalf("set 请求失败: %v", err)
	}
	if _, err := client.Send(Request{Method: http.MethodGet, URL: apiURL}); err != nil {
		t.Fatalf("api 请求失败: %v", err)
	}
	if lastCookie != "session=abc" {
		t.Errorf("同 host 二次请求应带 cookie, got %q", lastCookie)
	}
}

func TestParentDomainMatch(t *testing.T) {
	client := New(testLogger{})
	client.storeCookies("scu.edu.cn", &Response{header: http.Header{
		"Set-Cookie": []string{"root=1"},
	}})
	u := mustURL(t, "https://id.scu.edu.cn/api")
	if got := client.cookiesFor(u); got["root"] != "1" {
		t.Errorf("父域 cookie 应可见, got %v", got)
	}
}

func TestNoCrossHostLeak(t *testing.T) {
	client := New(testLogger{})
	client.storeCookies("a.com", &Response{header: http.Header{
		"Set-Cookie": []string{"secret=x"},
	}})
	if got := client.cookiesFor(mustURL(t, "https://b.com/")); len(got) != 0 {
		t.Errorf("跨 host 不应泄漏, got %v", got)
	}
}

// MARK: - Set-Cookie 切分

func TestSplitSetCookieHeaderWithExpiresComma(t *testing.T) {
	raw := "a=1; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT, b=2; Path=/"
	parts := SplitSetCookieHeader(raw)
	if len(parts) != 2 {
		t.Fatalf("应切 2 段, got %d: %v", len(parts), parts)
	}
	if !strings.HasPrefix(parts[0], "a=1") || !strings.HasPrefix(parts[1], "b=2") {
		t.Errorf("切分结果错误: %v", parts)
	}
}

// MARK: - followRedirects

func TestFollowRedirectsPerHopCookies(t *testing.T) {
	var startAuth, startCookie, landingAuth string

	appSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		landingAuth = r.Header.Get("Authorization")
		_ = r.Header.Get("Cookie")
		io.WriteString(w, "ok")
	}))
	defer appSrv.Close()

	idSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/seed":
			w.Header().Set("Set-Cookie", "sso=1; Path=/")
		case "/start":
			startAuth = r.Header.Get("Authorization")
			startCookie = r.Header.Get("Cookie")
			w.Header().Set("Location", appSrv.URL+"/landing")
			w.WriteHeader(http.StatusFound)
			io.WriteString(w, "sso")
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer idSrv.Close()

	client := New(testLogger{})
	if _, err := client.Send(Request{Method: http.MethodGet, URL: mustURL(t, idSrv.URL+"/seed")}); err != nil {
		t.Fatalf("seed 失败: %v", err)
	}

	resp, err := client.FollowRedirects(
		mustURL(t, idSrv.URL+"/start"),
		map[string]string{"Authorization": "Bearer tok"},
		nil,
	)
	if err != nil {
		t.Fatalf("followRedirects 失败: %v", err)
	}
	if resp.StatusCode != 200 || resp.BodyString() != "ok" {
		t.Errorf("最终响应 = %d %q", resp.StatusCode, resp.BodyString())
	}

	// start（同源）：带 Authorization + cookie；landing（跨源）：Authorization 剥离；
	// Cookie 按 hostname 匹配（忽略端口，与 Swift 版 URL.host 语义一致），
	// 两个 httptest 服务器同为 127.0.0.1 故仍可见 —— 跨 hostname 的隔离由 TestNoCrossHostLeak 验证
	if startAuth != "Bearer tok" {
		t.Errorf("同源跳应转发 Authorization, got %q", startAuth)
	}
	if startCookie != "sso=1" {
		t.Errorf("同源跳应带 cookie, got %q", startCookie)
	}
	if landingAuth != "" {
		t.Errorf("跨源跳应剥离 Authorization, got %q", landingAuth)
	}
}

// redirectHeaders 单元级验证：跨源的 Cookie/Authorization 均被剥离，非敏感头保留
func TestRedirectHeadersStripsSensitive(t *testing.T) {
	client := New(testLogger{})
	headers := map[string]string{
		"Authorization": "Bearer tok",
		"Cookie":        "a=1",
		"User-Agent":    "UA",
	}
	got := client.redirectHeaders(
		mustURL(t, "https://id.scu.edu.cn/start"),
		mustURL(t, "https://app.scu.edu.cn/landing"),
		headers, nil)
	if _, ok := got["Authorization"]; ok {
		t.Error("跨源应剥离 Authorization")
	}
	if _, ok := got["Cookie"]; ok {
		t.Error("跨源应剥离 Cookie")
	}
	if got["User-Agent"] != "UA" {
		t.Error("非敏感头应保留")
	}
}

func TestSensitiveHeaderAllowedOrigin(t *testing.T) {
	var finalAuth string
	allowedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		finalAuth = r.Header.Get("Authorization")
	}))
	defer allowedSrv.Close()

	idSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", allowedSrv.URL+"/x")
		w.WriteHeader(http.StatusFound)
	}))
	defer idSrv.Close()

	client := New(testLogger{})
	_, err := client.FollowRedirects(
		mustURL(t, idSrv.URL+"/start"),
		map[string]string{"Authorization": "Bearer tok"},
		[]*url.URL{mustURL(t, allowedSrv.URL+"/")},
	)
	if err != nil {
		t.Fatalf("followRedirects 失败: %v", err)
	}
	if finalAuth != "Bearer tok" {
		t.Errorf("allowedOrigins 同源应转发敏感头, got %q", finalAuth)
	}
}

func TestRelativeLocationResolution(t *testing.T) {
	var lastPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lastPath = r.URL.Path
		if r.URL.Path == "/step1" {
			w.Header().Set("Location", "/step2")
			w.WriteHeader(http.StatusFound)
			return
		}
		io.WriteString(w, "done")
	}))
	defer srv.Close()

	client := New(testLogger{})
	resp, err := client.FollowRedirects(mustURL(t, srv.URL+"/step1"), nil, nil)
	if err != nil {
		t.Fatalf("followRedirects 失败: %v", err)
	}
	if resp.StatusCode != 200 || lastPath != "/step2" {
		t.Errorf("相对 Location 解析错误: status=%d path=%s", resp.StatusCode, lastPath)
	}
}

func TestMaxRedirectsExceeded(t *testing.T) {
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Location", srv.URL+"/next")
		w.WriteHeader(http.StatusFound)
	}))
	defer srv.Close()

	client := New(testLogger{})
	_, err := client.FollowRedirects(mustURL(t, srv.URL+"/start"), nil, nil)
	if err == nil || !strings.Contains(err.Error(), "重定向链超过上限") {
		t.Errorf("应抛出重定向上限错误, got %v", err)
	}
}

// SSO 跳转地址里有 id_token / access_token：传输错误的文案和日志都不能带出来
func TestTransportErrorRedactsQuery(t *testing.T) {
	down := httptest.NewServer(http.NotFoundHandler())
	down.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, down.URL+"/sigin?id_token=SECRET&access_token=SECRET", http.StatusSeeOther)
	}))
	defer srv.Close()
	log := &captureLogger{}
	_, err := New(log).FollowRedirects(mustURL(t, srv.URL+"/sso?ticket=SECRET"), nil, nil)
	var urlErr *url.Error
	if err == nil || !errors.As(err, &urlErr) {
		t.Fatalf("err = %v", err)
	}
	if strings.Contains(err.Error(), "SECRET") || !strings.Contains(err.Error(), "/sigin?access_token=***&id_token=***") {
		t.Fatal(err)
	}
	if joined := strings.Join(log.lines, "\n"); strings.Contains(joined, "SECRET") {
		t.Fatal(joined)
	}
}

type captureLogger struct{ lines []string }

func (l *captureLogger) add(format string, args ...any) {
	l.lines = append(l.lines, fmt.Sprintf(format, args...))
}
func (l *captureLogger) Debug(format string, args ...any) { l.add(format, args...) }
func (l *captureLogger) Info(format string, args ...any)  { l.add(format, args...) }
func (l *captureLogger) Warn(format string, args ...any)  { l.add(format, args...) }
func (l *captureLogger) Error(format string, args ...any) { l.add(format, args...) }
