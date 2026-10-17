package api

// API 端到端测试（单用户模式）：httptest + 内存 SQLite + fake 引擎工厂。
// 覆盖：协商凭证认证（对/错/缺失）、凭据信封存储、守护配置、状态、样本、APNs 绑定、注销清空。

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/config"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type quietLogger struct{}

func (quietLogger) Debug(string, ...any) {}
func (quietLogger) Info(string, ...any)  {}
func (quietLogger) Warn(string, ...any)  {}
func (quietLogger) Error(string, ...any) {}

const testSessionKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
const testStudentID = "2025141530009"

func newTestServer(t *testing.T, clients ...chingaoguard.Client) (*httptest.Server, *store.Store, []byte) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "api-test.db"))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	t.Cleanup(func() { st.Close() })

	kek := make([]byte, 32)
	cfg := &config.Config{
		StudentID: testStudentID, KEK: kek, PollInterval: time.Hour, AlertRearmMargin: 5,
	}
	// 引擎工厂指向不存在的地址：真实登录必然失败但只走退避路径，不影响 API 断言
	engine := guardian.NewEngine(st, &guardian.LogPusher{Log: quietLogger{}},
		func(ctx context.Context, creds guardian.ResolvedCredentials) (guardian.Client, error) {
			return nil, fmt.Errorf("测试工厂不登录")
		}, kek, quietLogger{}, time.Hour, 5)

	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go engine.Start(ctx)
	// 等 Start 设置 rootCtx（Reload 依赖）
	time.Sleep(50 * time.Millisecond)

	var cg []*chingaoguard.Engine
	if len(clients) > 0 {
		cg = append(cg, chingaoguard.New(st, clients[0], kek, quietLogger{}, nil))
	}
	envelope, err := cryptoutil.SealEnvelope([]byte("SCU-pass"), kek)
	if err != nil {
		t.Fatal(err)
	}
	if err := st.ConnectGuardian(&store.Credentials{SCUUsername: testStudentID, EncDEK: envelope.EncDEK, EncPassword: envelope.Body}, "seed-device", cryptoutil.HashCredential(testSessionKey), time.Now().Add(time.Hour).UnixMilli(), true); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(New(st, engine, cfg, cg...).Handler())
	t.Cleanup(srv.Close)
	return srv, st, kek
}

func doJSON(t *testing.T, method, url string, token string, body any) (int, map[string]any) {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		json.NewEncoder(&buf).Encode(body)
	}
	req, _ := http.NewRequest(method, url, &buf)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("%s %s: %v", method, url, err)
	}
	defer resp.Body.Close()
	var out map[string]any
	json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

func TestSessionAuth(t *testing.T) {
	srv, st, _ := newTestServer(t)

	// 无令牌 / 错令牌 → 401，且审计留痕
	if code, _ := doJSON(t, "GET", srv.URL+"/v1/status", "", nil); code != 401 {
		t.Fatalf("无令牌应 401, got %d", code)
	}
	if code, _ := doJSON(t, "GET", srv.URL+"/v1/status", "wrong-token-xxxxxxxxxxxx", nil); code != 401 {
		t.Fatalf("错令牌应 401, got %d", code)
	}
	entries, _ := st.TailAudit(5)
	found := false
	for _, e := range entries {
		if e.Event == "auth_rejected" {
			found = true
		}
	}
	if !found {
		t.Error("拒绝应写入审计")
	}
	// 健康检查公开
	if code, body := doJSON(t, "GET", srv.URL+"/v1/health", "", nil); code != 200 || body["ok"] != true {
		t.Fatalf("health: %d %v", code, body)
	}
}

func TestFullFlow(t *testing.T) {
	srv, st, kek := newTestServer(t)

	// 1. 握手保存的凭据信封可解回
	creds, err := st.GetCredentials()
	if err != nil {
		t.Fatalf("凭据未落库: %v", err)
	}
	plain, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: creds.EncDEK, Body: creds.EncPassword}, kek)
	if err != nil || string(plain) != "SCU-pass" {
		t.Fatalf("信封解密失败: %v %q", err, plain)
	}
	if string(creds.EncPassword) == "SCU-pass" {
		t.Fatal("密文不应等于明文")
	}

	// 2. 守护配置（room_key 由服务端拼接）
	code, _ := doJSON(t, "PUT", srv.URL+"/v1/watch", testSessionKey, map[string]any{
		"cus_no": "2025141530009", "cus_name": "测试",
		"school_code": "01", "reg_code": "02", "unit_code": "03", "room_no": "601B",
		"types": []int{1, 2}, "threshold_yuan": 20,
	})
	if code != 200 {
		t.Fatalf("守护配置失败: %d", code)
	}
	watch, _ := st.GetWatch()
	if watch.RoomKey != "01_02_03_601B" || watch.ThresholdYuan != 20 {
		t.Fatalf("watch 落库错误: %+v", watch)
	}

	// 3. 状态
	code, body := doJSON(t, "GET", srv.URL+"/v1/status", testSessionKey, nil)
	if code != 200 || body["active"] != true || body["watch_configured"] != true {
		t.Fatalf("状态错误: %d %v", code, body)
	}

	// 4. 样本拉取（engine 未真实轮询，写入一条手工样本验证端点）
	st.InsertSample(&store.Sample{UserID: store.SingleUserID, RoomKey: "01_02_03_601B",
		Type: 1, Ts: 1000, Balance: 221.39, Price: 0.5464, Source: "cloud"})
	code, body = doJSON(t, "GET", srv.URL+"/v1/samples?type=1&since=0", testSessionKey, nil)
	if code != 200 {
		t.Fatalf("样本拉取失败: %d", code)
	}
	samples := body["samples"].([]any)
	if len(samples) != 1 {
		t.Fatalf("样本数 = %d", len(samples))
	}
	first := samples[0].(map[string]any)
	if first["balance"] != 221.39 || first["room_key"] != "01_02_03_601B" {
		t.Fatalf("样本字段错误: %v", first)
	}

	// 5. APNs 绑定
	code, _ = doJSON(t, "POST", srv.URL+"/v1/devices/apns", testSessionKey, map[string]string{"token": "apns-device-token"})
	if code != 200 {
		t.Fatalf("APNs 绑定失败: %d", code)
	}
	if devices, _ := st.ListDevices(); len(devices) != 1 || devices[0] != "apns-device-token" {
		t.Fatalf("设备落库错误: %v", devices)
	}

	// 6. 注销 → 全部清空
	code, _ = doJSON(t, "DELETE", srv.URL+"/v1/account", testSessionKey, nil)
	if code != 200 {
		t.Fatalf("注销失败: %d", code)
	}
	if _, err := st.GetWatch(); err != store.ErrNotFound {
		t.Fatal("watch 应已清空")
	}
	if _, err := st.GetCredentials(); err != store.ErrNotFound {
		t.Fatal("凭据应已清空")
	}
	if sms, _ := st.GetSamples(1, 0, 10); len(sms) != 0 {
		t.Fatal("样本应已清空")
	}
}

func TestWatchValidation(t *testing.T) {
	srv, _, _ := newTestServer(t)
	// 缺 cus_no
	if code, _ := doJSON(t, "PUT", srv.URL+"/v1/watch", testSessionKey, map[string]any{
		"cus_name": "x",
	}); code != 400 {
		t.Errorf("缺 cus_no 应 400, got %d", code)
	}
	// 凭据缺密码
	if code, _ := doJSON(t, "POST", srv.URL+"/v1/auth/connect", "", map[string]string{
		"scu_username": testStudentID, "device_id": "phone",
	}); code != 400 {
		t.Errorf("缺密码应 400, got %d", code)
	}
	// 样本缺 type
	if code, _ := doJSON(t, "GET", srv.URL+"/v1/samples", testSessionKey, nil); code != 400 {
		t.Errorf("缺 type 应 400, got %d", code)
	}
}
