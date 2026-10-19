package chingaoguard

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type sessionTransport struct{ handler http.Handler }

func (transport sessionTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	recorder := httptest.NewRecorder()
	transport.handler.ServeHTTP(recorder, request)
	response := recorder.Result()
	response.Request = request
	return response, nil
}

// 经真实上游客户端、错误解析和 Engine 验证恢复链路，全程只走内存 HTTP 桩。
func TestQueryRecoversFromUpstream2001(t *testing.T) {
	for _, query := range []struct {
		kind, path, data string
	}{
		{"fields", "/api/l/v6/sporttype", `[{"id":24,"sportType":2,"sportName":"运动场","vdistance":3,"vtime":0,"minSpeed":1,"maxSpeed":17,"isUseSensor":0,"isRandomWayPoint":0}]`},
		{"records", "/api/l/v7/sportlist", `[{"sportId":"existing-run"}]`},
		{"total", "/api/l/v6/termSportTotal", `{"totalDistance":3.1}`},
		{"detail", "/api/l/v7/sport/detail", `{"sportId":"existing-run"}`},
	} {
		for _, code := range []string{`2001`, `"2001"`} {
			t.Run(query.kind+"/"+code, func(t *testing.T) {
				now := time.Now()
				logins, reads := 0, 0
				var firstDevice string
				upstream := sessionTransport{http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					device := r.Header.Get("imei")
					if firstDevice == "" {
						firstDevice = device
					}
					if device == "" || device != firstDevice {
						t.Fatal("重登必须保留同一客户端的 Android 设备标识")
					}
					switch r.URL.Host + r.URL.Path {
					case "official.invalid/cgapp/api/school":
						if len(r.Cookies()) != 0 {
							t.Fatal("学校查询不能携带校建站 Cookie")
						}
						fmt.Fprint(w, `{"code":200,"data":[{"code":"SCU","provinceCode":"51","randomCode":"22"}]}`)
					case "school.invalid/cgapp-server/api/f/v6/login":
						logins++
						if err := r.ParseForm(); err != nil || r.PostForm.Get("username") != "student" || r.PostForm.Get("password") == "" {
							t.Fatal("恢复登录应使用加密保存的同一账号凭据")
						}
						http.SetCookie(w, &http.Cookie{Name: "SESSION", Value: fmt.Sprint(logins), Path: "/cgapp-server/", Secure: true, HttpOnly: true})
						account := chingao.Account{
							Token: fmt.Sprintf("header.session-%d.signature.%s.%d", logins, sampleSecret, now.Add(time.Hour).UnixMilli()),
							Info:  chingao.UserInfo{UID: "123", XH: "student", Name: "测试", Gender: "1"},
						}
						data, _ := json.Marshal(account)
						fmt.Fprintf(w, `{"code":200,"data":%s}`, data)
					case "school.invalid/cgapp-server" + query.path:
						reads++
						if r.Method != http.MethodGet {
							t.Fatal("恢复查询不应提交任何运动")
						}
						cookie, err := r.Cookie("SESSION")
						if err != nil || cookie.Value != fmt.Sprint(logins) {
							t.Fatal("查询应携带对应登录的 Cookie")
						}
						wantAuth := fmt.Sprintf("header.session-%d.signature", logins)
						if r.Header.Get("Cgauthorization") != wantAuth {
							t.Fatal("重登后应携带新 token 重新构造请求")
						}
						if reads == 1 {
							// token 自带的过期时刻仍在一小时后，服务端已提前使会话失效。
							fmt.Fprintf(w, `{"code":%s,"data":null}`, code)
							return
						}
						fmt.Fprintf(w, `{"code":200,"data":%s}`, query.data)
					default:
						t.Fatalf("不应访问其他端点: %s %s", r.Method, r.URL)
					}
				})}
				st, err := store.Open(filepath.Join(t.TempDir(), "session.db"))
				if err != nil {
					t.Fatal(err)
				}
				defer st.Close()
				client := chingao.NewClientWithHTTP("https://school.invalid/cgapp-server/", "https://official.invalid/cgapp/", &http.Client{Transport: upstream})
				e := New(st, client, make([]byte, 32), quietLog{}, nil)
				ctx := context.Background()
				if _, err := e.SetCredentials(ctx, "student", "test-password"); err != nil {
					t.Fatal(err)
				}
				for range 2 {
					data, err := e.Query(ctx, query.kind, "existing-run", "2026-2027-1")
					if err != nil || !json.Valid(data) || (query.kind != "fields" && string(data) != query.data) {
						t.Fatalf("2001 后应恢复并继续复用会话: %s / %v", data, err)
					}
				}
				if logins != 2 || reads != 3 {
					t.Fatalf("应只重登一次并复用新会话: 登录 %d / 查询 %d", logins, reads)
				}
				credentials, err := st.GetChingaoCredentials()
				if err != nil || strings.Contains(string(credentials.Body), "test-password") {
					t.Fatal("会话恢复不能改变凭据的加密存储")
				}
			})
		}
	}
}
