package scu

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

// rest_token 错误文案提取（业务格式与 OAuth 格式）、登录重试策略、
// session/save 协议形态的移植测试。

type testLogger struct{}

func (testLogger) Debug(string, ...any) {}
func (testLogger) Info(string, ...any)  {}
func (testLogger) Warn(string, ...any)  {}
func (testLogger) Error(string, ...any) {}

func TestExtractTokenErrorMessage(t *testing.T) {
	cases := []struct {
		body string
		want string
	}{
		{`{"message":"用户名或密码错误"}`, "用户名或密码错误"},
		{`{"msg":"验证码错误"}`, "验证码错误"},
		{`{"error_description":"invalid_grant"}`, "invalid_grant"},
		{`{"error":"bad_request"}`, "bad_request"},
		{`{"success":false}`, ""}, // 无可用字段
		{`not a json`, ""},        // 非 JSON
		{`{"message":""}`, ""},    // 空串不算
	}
	for _, c := range cases {
		if got := ExtractTokenErrorMessage(c.body); got != c.want {
			t.Errorf("ExtractTokenErrorMessage(%s) = %q, want %q", c.body, got, c.want)
		}
	}
}

func TestIsCredentialError(t *testing.T) {
	cases := []struct {
		msg  string
		want bool
	}{
		{"用户名或密码错误", true},
		{"账号已锁定", true},
		{"password incorrect", true},
		{"验证码错误", false},
		{"登录过于频繁，请稍后再试", false},
	}
	for _, c := range cases {
		if got := isCredentialError(c.msg); got != c.want {
			t.Errorf("isCredentialError(%q) = %v, want %v", c.msg, got, c.want)
		}
	}
}

// BindSession 的 token 拒绝与成功路径（session/save 真实协议形态）
func TestBindSession(t *testing.T) {
	cases := []struct {
		name    string
		status  int
		body    string
		wantErr bool
	}{
		{"成功", 200, `{"success":true}`, false},
		{"HTTP 401 拒绝", 401, `{"error":"invalid_token"}`, true},
		{"invalid_token 响应", 200, `{"error":"invalid_token"}`, true},
		{"success false", 200, `{"success":false}`, true},
		{"服务端 5xx", 500, `boom`, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if c.status == 200 {
					w.Header().Set("Content-Type", "application/json")
				}
				w.WriteHeader(c.status)
				w.Write([]byte(c.body))
			}))
			defer srv.Close()

			origBase := Base
			Base = srv.URL
			defer func() { Base = origBase }()

			client := New(nil, testLogger{})
			_, err := client.BindSession(context.Background(), "tok")
			if c.wantErr && err == nil {
				t.Errorf("期望失败")
			}
			if !c.wantErr && err != nil {
				t.Errorf("期望成功, got %v", err)
			}
		})
	}
}

var _ httpclient.Logger = testLogger{}
