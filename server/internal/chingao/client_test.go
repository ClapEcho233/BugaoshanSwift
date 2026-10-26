package chingao

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func fixtureAccount(now time.Time) *Account {
	return &Account{Token: fmt.Sprintf("p0.p1.p2.%s.%d", testSecret, now.Add(time.Hour).UnixMilli()), Info: UserInfo{UID: "123", XH: "student", Name: "张三", Gender: "2"}}
}

type fixtureServer struct {
	handler http.Handler
	URL     string
}
type handlerTransport struct{ handler http.Handler }

func (transport handlerTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	recorder := httptest.NewRecorder()
	transport.handler.ServeHTTP(recorder, request)
	response := recorder.Result()
	response.Request = request
	return response, nil
}

func newFixtureServer(handler http.Handler) *fixtureServer {
	return &fixtureServer{handler: handler, URL: "https://fixture.invalid"}
}
func (server *fixtureServer) Close() {}
func (server *fixtureServer) Client() *http.Client {
	return &http.Client{Transport: handlerTransport{handler: server.handler}}
}

func TestClientLoginAndLifecycle(t *testing.T) {
	now := time.UnixMilli(1791987078000)
	account := fixtureAccount(now)
	var calls []string
	// 使用真正的生成载荷，跨登录、预判、保存核对同一套 Android 身份。
	// 身份来自 Android 3.0.1 参考，载荷字段按独立 Android Java 声明检查。
	const expectedUserAgent = "cgapp/3.0.1(Linux;Android 13;Xiaomi/TKQ1.220829.002)"
	track, err := generateTrackUntil(trackTestRoute(), trackTestOptions(), trackTestField(), rand.New(rand.NewSource(7)), 3035)
	if err != nil {
		t.Fatal(err)
	}
	payload, _, err := track.Payload(account, "run-id", now)
	if err != nil {
		t.Fatal(err)
	}
	loginVersion := ""
	server := newFixtureServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		calls = append(calls, request.URL.Path)
		writer.Header().Set("Content-Type", "application/json")
		if request.Header.Get("User-Agent") != expectedUserAgent || request.Header.Get("imei") == "" {
			t.Error("missing device headers")
		}
		if request.URL.Path == "/cgapp/api/school" {
			query := request.URL.Query()
			if query.Get("page") != "-1" || query.Get("app_key") != "cgsoft" || query.Get("timestamp") != "1791987078000" || query.Get("sign") != legacySign(mainSecret, "/api/school", "page-1", "1791987078000") {
				t.Errorf("school query = %v", query)
			}
			fmt.Fprint(writer, `{"code":200,"data":[{"code":"OTHER"},{"code":"SCU","provinceCode":51,"randomCode":"22","serverUrl":"https://untrusted.invalid/"}]}`)
			return
		}
		if request.URL.Path == "/cgapp-server/api/f/v6/login" {
			if err := request.ParseForm(); err != nil {
				t.Error(err)
			}
			if request.PostForm.Get("username") != "student" || request.PostForm.Get("password") != "zxR9LAyWx0azQIePFPOrXw==" || request.PostForm.Get("provinceCode") != "51" || request.PostForm.Get("randomCode") != "22" {
				t.Errorf("login fields did not match fixture")
			}
			loginVersion = request.PostForm.Get("version")
			if loginVersion != "3.0.1" || request.PostForm.Get("userAgent") != request.Header.Get("User-Agent") {
				t.Error("登录版本、表单 userAgent 与请求头的 Android 身份不一致")
			}
			business := make(url.Values)
			for key, values := range request.PostForm {
				business[key] = append([]string(nil), values...)
			}
			business.Del("sign")
			business.Del("app_key")
			business.Del("timestamp")
			want := legacySign(loginSecret, "/api/f/v6/login", sortedValues(business, false), "1791987078000")
			if request.Header.Get("Sign") != want || request.PostForm.Get("sign") != want || request.PostForm.Get("app_key") != appKey {
				t.Error("invalid login signature")
			}
			data, _ := json.Marshal(account)
			fmt.Fprintf(writer, `{"code":200,"data":%s}`, data)
			return
		}
		path := strings.TrimPrefix(request.URL.Path, "/cgapp-server")
		business := querySignValues(request.URL.RawQuery)
		if request.Method == http.MethodPost {
			if err := request.ParseForm(); err != nil {
				t.Error(err)
			}
			plain := decryptTestECB(t, request.PostForm.Get("jsonsports"), []byte(testSecret[:16]))
			if string(plain) != string(payload) {
				t.Error("encrypted payload did not match")
			}
			assertAndroidPayloadSchema(t, plain)
			var submitted map[string]json.RawMessage
			if err := json.Unmarshal(plain, &submitted); err != nil {
				t.Fatal(err)
			}
			var phoneVersion string
			if err := json.Unmarshal(submitted["phoneVersion"], &phoneVersion); err != nil {
				t.Fatal(err)
			}
			if phoneVersion != "M2012K11AC,33,13|"+loginVersion || loginVersion == "" {
				t.Error("运动载荷的型号、系统与 App 版本未保持登录时的 Android 身份")
			}
			// 官方 Gson 省略 null 键：自由跑不携带 randomPointStr/sportImages/routePolylineBh。
			if string(submitted["indoor"]) != "0" || string(submitted["needPassPointCount"]) != `"0"` {
				t.Error("Android 户外自由跑的打卡参数不一致")
			}
			for _, absent := range []string{"randomPointStr", "sportImages", "routePolylineBh"} {
				if _, exists := submitted[absent]; exists {
					t.Errorf("自由跑载荷不应包含 %s 键（官方 Gson 省略 null）", absent)
				}
			}
			business = sortedValues(request.PostForm, true)
		}
		want, timestamp, clientHeader, err := signedHeaders(testSecret, path, business, now.UnixMilli())
		if err != nil {
			t.Error(err)
		}
		if request.Header.Get("Sign") != want || request.Header.Get("Timestamp") != timestamp || request.Header.Get("cgAuthorization") != "p0.p1.p2" || request.Header.Get("Client") != clientHeader || request.Header.Get("app-key") != appKey {
			t.Errorf("invalid signed headers for %s", path)
		}
		switch path {
		case "/api/l/v6/sporttype":
			if request.URL.Query().Get("gender") != "2" || request.URL.Query().Get("uid") != "123" {
				t.Error("field query lost profile gender or UID")
			}
			fmt.Fprint(writer, `{"code":"200","data":[{"id":"27","sportType":"2","sportName":"运动场","vdistance":"3.0","vtime":2,"minSpeed":"1","maxSpeed":17,"isUseSensor":"0","isRandomWayPoint":0,"latlng":"30,104;31,104;31,105","tips":"至少 3 公里"}]}`)
		case "/api/l/v6.1/sporttype/inSportTime":
			if request.URL.Query().Get("sportTypeId") != "27" {
				t.Error("time check missing field ID")
			}
			fmt.Fprint(writer, `{"code":200,"data":"1"}`)
		case "/api/l/v7/sportsId":
			fmt.Fprint(writer, `{"code":200,"data":"run-id"}`)
		case "/api/l/v7/sportlist":
			if request.URL.Query().Get("type") != "1" || request.URL.Query().Get("xh") != "student" {
				t.Error("records query missing current record type or student")
			}
			fmt.Fprint(writer, `{"code":200,"data":[{"sportId":"run-id"}]}`)
		case "/api/l/v6/termSportTotal":
			if request.URL.Query().Get("xh") != "student" {
				t.Error("totals query missing student")
			}
			fmt.Fprint(writer, `{"code":200,"data":{"datas":[]}}`)
		case "/api/l/v7/sport/detail":
			if request.URL.Query().Get("sportId") != "run-id" || request.URL.Query().Get("term") != "2026-2027-1" {
				t.Error("detail query missing run or term")
			}
			fmt.Fprint(writer, `{"code":200,"data":{"sportId":"run-id"}}`)
		case "/api/l/v6.1/prejudgment":
			fmt.Fprint(writer, `{"code":200,"data":[{"isvalid":"1"}]}`)
		case "/api/l/v7/savesports":
			fmt.Fprint(writer, `{"code":200,"data":{"isValid":"1"}}`)
		default:
			t.Errorf("unexpected request %s", request.URL)
			writer.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	client := NewClientWithHTTP(server.URL+"/cgapp-server/", server.URL+"/cgapp/", server.Client())
	client.now = func() time.Time { return now }
	ctx := context.Background()
	loggedIn, err := client.Login(ctx, "student", "test-password")
	if err != nil {
		t.Fatal(err)
	}
	if loggedIn.Token != account.Token || loggedIn.Info != account.Info {
		t.Error("account did not preserve login profile")
	}
	fields, err := client.Fields(ctx, loggedIn)
	if err != nil || len(fields) != 1 {
		t.Fatalf("fields: %v %v", fields, err)
	}
	field := fields[0]
	if field.ID != 27 || field.UseSensor || field.RandomWaypoints || field.MinDistanceKM != 3 || field.MinMinutes != 2 || field.Tips != "至少 3 公里" {
		t.Errorf("field = %+v", field)
	}
	if allowed, err := client.InSportTime(ctx, loggedIn, field.ID); err != nil || !allowed {
		t.Fatalf("time: %v %v", allowed, err)
	}
	if sportID, err := client.SportsID(ctx, loggedIn); err != nil || sportID != "run-id" {
		t.Fatalf("run ID: %q %v", sportID, err)
	}
	for _, invoke := range []func() (json.RawMessage, error){
		func() (json.RawMessage, error) { return client.Records(ctx, loggedIn) },
		func() (json.RawMessage, error) { return client.TermTotal(ctx, loggedIn) },
		func() (json.RawMessage, error) { return client.Detail(ctx, loggedIn, "run-id", "2026-2027-1") },
		func() (json.RawMessage, error) { return client.Prejudge(ctx, loggedIn, payload) },
		func() (json.RawMessage, error) { return client.Save(ctx, loggedIn, payload, "3.04") },
	} {
		data, err := invoke()
		if err != nil || !json.Valid(data) {
			t.Fatalf("API method: %s %v", data, err)
		}
	}
	if len(calls) != 10 {
		t.Errorf("API lifecycle made %d calls, want 10", len(calls))
	}
}

func TestFieldRequirementsAndRoundtrip(t *testing.T) {
	upstream := `{"id":24,"sportType":2,"sportName":"场地","vdistance":3,"vtime":"2","minSpeed":1,"maxSpeed":17,"isUseSensor":true,"isRandomWayPoint":"2","latlng":"","tips":"说明"}`
	var field Field
	if err := json.Unmarshal([]byte(upstream), &field); err != nil {
		t.Fatal(err)
	}
	if !field.UseSensor || !field.RandomWaypoints {
		t.Error("sensor and waypoint flags were lost")
	}
	// 四川大学 isRandomWayPoint=1 表示关闭随机打卡。
	var off Field
	if err := json.Unmarshal([]byte(strings.Replace(upstream, `"isRandomWayPoint":"2"`, `"isRandomWayPoint":1`, 1)), &off); err != nil || off.RandomWaypoints {
		t.Errorf("isRandomWayPoint 1 read as random waypoints: %v", err)
	}
	encoded, _ := json.Marshal(field)
	var restored Field
	if err := json.Unmarshal(encoded, &restored); err != nil || !reflect.DeepEqual(field, restored) {
		t.Fatalf("stored field roundtrip failed: %s %v", encoded, err)
	}
	for _, invalid := range []string{
		strings.Replace(upstream, `"isUseSensor":true,`, "", 1),
		strings.Replace(upstream, `"isUseSensor":true`, `"isUseSensor":"unknown"`, 1),
		strings.Replace(upstream, `"isRandomWayPoint":"2",`, "", 1),
		strings.Replace(upstream, `"isRandomWayPoint":"2"`, `"isRandomWayPoint":"1.5"`, 1),
		strings.Replace(upstream, `"minSpeed":1`, `"minSpeed":"NaN"`, 1),
		strings.Replace(upstream, `"id":24`, `"id":24.5`, 1),
	} {
		if err := json.Unmarshal([]byte(invalid), &restored); err == nil {
			t.Errorf("accepted invalid field: %s", invalid)
		}
	}
}

func TestAccountExpiryPreventsRequests(t *testing.T) {
	now := time.UnixMilli(1791987078000)
	account := fixtureAccount(now)
	var count atomic.Int64
	server := newFixtureServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { count.Add(1) }))
	defer server.Close()
	client := NewClientWithHTTP(server.URL, server.URL, server.Client())
	client.now = func() time.Time { return now.Add(time.Hour) }
	if account.Valid(client.now()) {
		t.Fatal("account was valid at its expiration")
	}
	if _, err := client.Records(context.Background(), account); !errors.Is(err, ErrAuth) {
		t.Fatalf("expired account: %v", err)
	}
	if _, err := client.Save(context.Background(), nil, json.RawMessage(`{}`), ""); !errors.Is(err, ErrAuth) {
		t.Fatalf("nil account: %v", err)
	}
	if count.Load() != 0 {
		t.Fatal("an expired account made an upstream request")
	}
}

func TestErrorsDoNotExposeUpstreamSecrets(t *testing.T) {
	now := time.UnixMilli(1791987078000)
	server := newFixtureServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		fmt.Fprintf(writer, `{"code":401,"message":"password=test-password token=%s","data":null}`, testSecret)
	}))
	defer server.Close()
	client := NewClientWithHTTP(server.URL, server.URL, server.Client())
	client.now = func() time.Time { return now }
	_, err := client.Records(context.Background(), fixtureAccount(now))
	if !errors.Is(err, ErrAuth) || strings.Contains(err.Error(), "test-password") || strings.Contains(err.Error(), testSecret) {
		t.Fatalf("unsafe authentication error: %v", err)
	}
}

func TestLoginErrorsOnlyRejectConfirmedAuthenticationFailures(t *testing.T) {
	for _, testCase := range []struct {
		name       string
		httpStatus int
		apiCode    int
		wantAuth   bool
	}{
		{"parameters", 200, 400, false},
		{"authentication", 200, 401, true},
		{"permission", 200, 403, true},
		{"expired session", 200, 2001, true},
		{"rate limit", 200, 429, false},
		{"server failure", 200, 500, false},
		{"gateway failure", 200, 502, false},
		{"missing timestamp", 200, -100, false},
		{"timestamp encoding", 200, -201, false},
		{"signature mismatch", 200, -300, false},
		{"signature format", 200, -302, false},
		{"HTTP rate limit", 429, 0, false},
		{"HTTP unavailable", 503, 0, false},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			server := newFixtureServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				if request.URL.Path == "/api/school" {
					fmt.Fprint(writer, `{"code":200,"data":[{"code":"SCU","provinceCode":"51","randomCode":"22"}]}`)
					return
				}
				writer.WriteHeader(testCase.httpStatus)
				fmt.Fprintf(writer, `{"code":%d,"message":"password=test-password token=%s","data":null}`, testCase.apiCode, testSecret)
			}))
			client := NewClientWithHTTP(server.URL, server.URL, server.Client())
			_, err := client.Login(context.Background(), "student", "test-password")
			if err == nil || errors.Is(err, ErrAuth) != testCase.wantAuth {
				t.Fatalf("login error = %v, authentication rejection should be %v", err, testCase.wantAuth)
			}
			var apiErr *APIError
			if !errors.As(err, &apiErr) {
				t.Fatalf("lost API error: %v", err)
			}
			if strings.Contains(err.Error(), "test-password") || strings.Contains(err.Error(), testSecret) {
				t.Fatalf("login error disclosed upstream secrets: %v", err)
			}
		})
	}
}

func TestExpiredSessionCodeIsAuthenticationFailure(t *testing.T) {
	for _, code := range []string{`2001`, `"2001"`} {
		t.Run(code, func(t *testing.T) {
			now := time.Now()
			server := newFixtureServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				fmt.Fprintf(w, `{"code":%s,"message":"token=%s password=test-password","data":null}`, code, testSecret)
			}))
			client := NewClientWithHTTP(server.URL, server.URL, server.Client())
			_, err := client.Records(context.Background(), fixtureAccount(now))
			var apiErr *APIError
			if !errors.Is(err, ErrAuth) || !errors.As(err, &apiErr) || apiErr.Code != 2001 {
				t.Fatalf("2001 应保留错误码并触发登录恢复: %v", err)
			}
			if strings.Contains(err.Error(), testSecret) || strings.Contains(err.Error(), "test-password") {
				t.Fatal("错误信息不能回显上游凭据")
			}
		})
	}
}

func TestLoginCookiesAreRetainedRotatedAndIsolated(t *testing.T) {
	now := time.Now()
	logins, reads := 0, 0
	server := newFixtureServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/cgapp/api/school":
			if len(r.Cookies()) != 0 {
				t.Error("学校查询不能携带其他登录会话的 Cookie")
			}
			fmt.Fprint(w, `{"code":200,"data":[{"code":"SCU","provinceCode":"51","randomCode":"22"}]}`)
		case "/cgapp-server/api/f/v6/login":
			if len(r.Cookies()) != 0 {
				t.Error("重新登录不能复用旧会话的 Cookie")
			}
			logins++
			http.SetCookie(w, &http.Cookie{Name: "SESSION", Value: fmt.Sprint(logins), Path: "/cgapp-server/", HttpOnly: true, Secure: true})
			raw, _ := json.Marshal(fixtureAccount(now))
			fmt.Fprintf(w, `{"code":200,"data":%s}`, raw)
		case "/cgapp-server/api/l/v7/sportlist":
			reads++
			want := []string{"1", "rotated", "2", "rotated"}[reads-1]
			cookie, err := r.Cookie("SESSION")
			if err != nil || cookie.Value != want {
				t.Errorf("第 %d 次查询丢失对应会话的 Cookie", reads)
			}
			if reads == 1 {
				http.SetCookie(w, &http.Cookie{Name: "SESSION", Value: "rotated", Path: "/cgapp-server/", HttpOnly: true, Secure: true})
			}
			fmt.Fprint(w, `{"code":200,"data":[]}`)
		default:
			t.Fatalf("意外请求: %s", r.URL.Path)
		}
	}))
	client := NewClientWithHTTP(server.URL+"/cgapp-server/", server.URL+"/cgapp/", server.Client())
	ctx := context.Background()
	first, err := client.Login(ctx, "student", "test-password")
	if err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if _, err := client.Records(ctx, first); err != nil {
			t.Fatal(err)
		}
	}
	second, err := client.Login(ctx, "student", "new-password")
	if err != nil {
		t.Fatal(err)
	}
	for _, account := range []*Account{second, first} {
		if _, err := client.Records(ctx, account); err != nil {
			t.Fatal(err)
		}
	}
	if logins != 2 || reads != 4 {
		t.Fatalf("请求次数错误: 登录 %d / 查询 %d", logins, reads)
	}
	encoded, err := json.Marshal(first)
	if err != nil || strings.Contains(string(encoded), "SESSION") || strings.Contains(string(encoded), "rotated") {
		t.Fatal("Cookie 不得参与账号序列化")
	}
}

func TestRedirectsNeverForwardAuthorization(t *testing.T) {
	now := time.UnixMilli(1791987078000)
	var reached atomic.Bool
	server := newFixtureServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Host == "target.invalid" {
			reached.Store(true)
			fmt.Fprint(writer, `{"code":200,"data":[]}`)
			return
		}
		http.Redirect(writer, request, "https://target.invalid", http.StatusTemporaryRedirect)
	}))
	defer server.Close()
	client := NewClientWithHTTP(server.URL, server.URL, server.Client())
	client.now = func() time.Time { return now }
	if _, err := client.Records(context.Background(), fixtureAccount(now)); err == nil {
		t.Fatal("redirect was accepted")
	}
	if reached.Load() {
		t.Fatal("authorization was forwarded through a redirect")
	}
}
