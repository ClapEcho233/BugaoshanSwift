package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

const apiSampleSecret = "AAAANCo3DrRla1lc58i3u3zDDGii9ooYgLezmZEI6ls+W72s/SnGjlk+fxqTRBJk9Pz8cw=="

type fakeChingao struct{ *chingao.Client }

func (*fakeChingao) Login(context.Context, string, string) (*chingao.Account, error) {
	return &chingao.Account{Token: fmt.Sprintf("a.b.c.%s.%d", apiSampleSecret, time.Now().Add(time.Hour).UnixMilli()), Info: chingao.UserInfo{UID: "123", XH: "student", Name: "测试", Gender: "1"}}, nil
}

func (*fakeChingao) Fields(context.Context, *chingao.Account) ([]chingao.Field, error) {
	return []chingao.Field{{ID: 27, SportType: 2, Name: "测试场地", MinDistanceKM: 0.1, MinMinutes: 2, MinSpeedKMH: 1, MaxSpeedKMH: 17}}, nil
}

func (*fakeChingao) InSportTime(context.Context, *chingao.Account, int) (bool, error) {
	return true, nil
}

func (*fakeChingao) SportsID(context.Context, *chingao.Account) (string, error) {
	return "remote-run", nil
}

func uploadRoute(t *testing.T, base, token, filename, content string) (int, map[string]any) {
	t.Helper()
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	if err := w.WriteField("name", "操场路线"); err != nil {
		t.Fatal(err)
	}
	_ = w.WriteField("coordinate_system", "gcj02")
	part, _ := w.CreateFormFile("file", filename)
	_, _ = io.WriteString(part, content)
	_ = w.Close()
	r, _ := http.NewRequest(http.MethodPost, base+"/v1/chingao/routes", &body)
	r.Header.Set("Content-Type", w.FormDataContentType())
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

func startRun(t *testing.T, base, key string) (int, map[string]any) {
	t.Helper()
	r, _ := http.NewRequest(http.MethodPost, base+"/v1/chingao/runs", nil)
	r.Header.Set("Authorization", "Bearer "+testSessionKey)
	r.Header.Set("Idempotency-Key", key)
	resp, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

func TestChingaoAPIFlow(t *testing.T) {
	srv, st, kek := newTestServer(t, &fakeChingao{})
	code, status := doJSON(t, "GET", srv.URL+"/v1/chingao/status", testSessionKey, nil)
	if code != 200 || status["credentials_set"] != false || status["time_zone"] != "Asia/Shanghai" || status["config"].(map[string]any)["schedule"].(map[string]any)["enabled"] != false {
		t.Fatalf("初始状态错误: %d %v", code, status)
	}
	// App 据此键判断服务端支持定时波动，零值也必须出现
	if jitter, ok := status["config"].(map[string]any)["schedule"].(map[string]any)["jitter_minutes"]; !ok || jitter != float64(0) {
		t.Fatalf("状态回包应带 jitter_minutes: %v", status)
	}
	code, result := doJSON(t, "PUT", srv.URL+"/v1/chingao/credentials", testSessionKey, map[string]string{"username": "student", "password": "private-password"})
	if code != 200 || result["info"].(map[string]any)["xh"] != "student" {
		t.Fatalf("绑定失败: %d %v", code, result)
	}
	cred, err := st.GetChingaoCredentials()
	if err != nil {
		t.Fatal(err)
	}
	plain, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: cred.EncDEK, Body: cred.Body}, kek)
	if err != nil || string(plain) != "private-password" {
		t.Fatal("创高密码应加密落库")
	}
	code, route := uploadRoute(t, srv.URL, testSessionKey, "track.gpx", `<gpx><rte><rtept lat="30.55" lon="104"/><rtept lat="30.55" lon="104.002"/><rtept lat="30.552" lon="104.002"/></rte></gpx>`)
	if code != 201 {
		t.Fatalf("上传失败: %d %v", code, route)
	}
	config := map[string]any{"route_id": route["id"], "field_id": 27, "options": map[string]any{"speed_kmh": 10, "cadence": 170, "duration_seconds": 120}, "schedule": map[string]any{"enabled": false}}
	if code, result := doJSON(t, "PUT", srv.URL+"/v1/chingao/config", testSessionKey, config); code != 200 {
		t.Fatalf("配置失败: %d %v", code, result)
	}
	if code, _ := doJSON(t, "DELETE", srv.URL+"/v1/chingao/routes/"+route["id"].(string), testSessionKey, nil); code != 400 {
		t.Fatal("配置引用的路线不能删除")
	}
	if code, _ := startRun(t, srv.URL, ""); code != 400 {
		t.Fatal("启动必须携带幂等键")
	}
	code, run := startRun(t, srv.URL, "client-request-1")
	if code != 202 || run["state"] != "running" || run["payload"] != nil {
		t.Fatalf("启动返回错误: %d %v", code, run)
	}
	id := run["id"].(string)
	if code, duplicate := startRun(t, srv.URL, "client-request-1"); code != 202 || duplicate["id"] != id {
		t.Fatal("同一请求重试应返回原任务")
	}
	if code, _ := startRun(t, srv.URL, "client-request-2"); code != 409 {
		t.Fatal("应拒绝第二个并发任务")
	}
	if code, listed := doJSON(t, "GET", srv.URL+"/v1/chingao/runs", testSessionKey, nil); code != 200 || listed["runs"].([]any)[0].(map[string]any)["payload"] != nil {
		t.Fatal("任务列表应隐藏载荷")
	}
	if code, result := doJSON(t, "POST", srv.URL+"/v1/chingao/runs/"+id+"/cancel", testSessionKey, nil); code != 200 || result["state"] != "cancelled" {
		t.Fatal("应允许取消等待提交中的任务")
	}
	for _, endpoint := range []string{"status", "config", "routes", "runs", "runs/" + id} {
		code, result := doJSON(t, "GET", srv.URL+"/v1/chingao/"+endpoint, testSessionKey, nil)
		raw, _ := json.Marshal(result)
		if code != 200 || strings.Contains(string(raw), "private-password") || strings.Contains(string(raw), apiSampleSecret) {
			t.Fatalf("响应不应暴露凭据: %s", endpoint)
		}
	}
	if code, _ := doJSON(t, "DELETE", srv.URL+"/v1/chingao/account", testSessionKey, nil); code != 200 {
		t.Fatal("创高删除失败")
	}
	if _, err := st.GetChingaoCredentials(); err != store.ErrNotFound {
		t.Fatal("创高凭据应删除")
	}
	if _, err := st.GetCredentials(); err != nil {
		t.Fatal("删除创高数据不能影响电费守护")
	}
	if code, _ := doJSON(t, "PUT", srv.URL+"/v1/chingao/credentials", testSessionKey, map[string]string{"username": "student", "password": "private-password"}); code != 200 {
		t.Fatal("重新绑定失败")
	}
	if code, _ := doJSON(t, "DELETE", srv.URL+"/v1/account", testSessionKey, nil); code != 200 {
		t.Fatal("全部账号删除失败")
	}
	if _, err := st.GetChingaoCredentials(); err != store.ErrNotFound {
		t.Fatal("全部账号删除应包括创高")
	}
}

func TestRunResponsesHideSensorPayload(t *testing.T) {
	srv, st, _ := newTestServer(t, &fakeChingao{})
	if err := st.InsertChingaoRun(&store.ChingaoRun{
		ID: "private-payload", RequestKey: "manual/private-payload", State: "running",
		Payload: json.RawMessage(`{"private_track":true}`), SensorPayload: json.RawMessage(`[1.234567,9.876543]`),
		Diagnostics: &store.ChingaoRunDiagnostics{PayloadSHA256: "test-hash"},
	}); err != nil {
		t.Fatal(err)
	}
	for _, endpoint := range []string{"status", "runs", "runs/private-payload"} {
		code, response := doJSON(t, "GET", srv.URL+"/v1/chingao/"+endpoint, testSessionKey, nil)
		raw, _ := json.Marshal(response)
		if code != 200 || bytes.Contains(raw, []byte(`"payload"`)) || bytes.Contains(raw, []byte(`"sensor_payload"`)) {
			t.Fatalf("%s 暴露了完整原始数据: %s", endpoint, raw)
		}
	}
}

func TestChingaoAuthAndInputValidation(t *testing.T) {
	srv, _, _ := newTestServer(t, &fakeChingao{})
	for _, endpoint := range []string{"status", "config", "routes", "runs", "fields", "records", "total", "detail"} {
		if code, _ := doJSON(t, "GET", srv.URL+"/v1/chingao/"+endpoint, "", nil); code != 401 {
			t.Fatalf("%s 未受令牌保护", endpoint)
		}
	}
	for _, input := range []string{`{"username":"student","password":"test","extra":true}`, `{"username":"student","password":"test"}{}`, `null`} {
		r, _ := http.NewRequest("PUT", srv.URL+"/v1/chingao/credentials", strings.NewReader(input))
		r.Header.Set("Authorization", "Bearer "+testSessionKey)
		resp, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 400 {
			t.Fatalf("无效请求应 400: %s / %d", input, resp.StatusCode)
		}
	}
	if code, _ := uploadRoute(t, srv.URL, testSessionKey, "track.txt", "hello"); code != 400 {
		t.Fatal("应拒绝非路线格式")
	}
	if code, _ := uploadRoute(t, srv.URL, testSessionKey, "track.gpx", "<gpx/>"); code != 400 {
		t.Fatal("应拒绝空路线")
	}
	if code, _ := doJSON(t, "GET", srv.URL+"/v1/chingao/runs?limit=999", testSessionKey, nil); code != 400 {
		t.Fatal("应限制任务列表数量")
	}
}
