package api

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/config"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// 直接驱动 HTTP handler，无网络或真实账号。每次重新构造 Server 模拟服务重启。
func authServer(t *testing.T) (*Server, *atomic.Int32, string) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "auth.db")
	st, err := store.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	kek := make([]byte, 32)
	e := guardian.NewEngine(st, notify.Nop{}, nil, kek, quietLogger{}, time.Hour, 5)
	s := New(st, e, &config.Config{StudentID: testStudentID, KEK: kek})
	calls := &atomic.Int32{}
	s.verifyCredentials = func(_ context.Context, username, password string) error {
		calls.Add(1)
		if username != testStudentID || (password != "SCU-pass" && password != "new-pass") {
			return &scu.LoginError{Msg: "测试密码错误"}
		}
		return nil
	}
	return s, calls, path
}

func authRequest(s *Server, method, path, credential string, body any) *httptest.ResponseRecorder {
	var data bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&data).Encode(body)
	}
	r := httptest.NewRequest(method, path, &data)
	if credential != "" {
		r.Header.Set("Authorization", "Bearer "+credential)
	}
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	return w
}

// 独立按 RFC 5869 实现客户端 HKDF，避免与服务端直接共用派生函数自证。
func clientCredential(private *ecdh.PrivateKey, serverPublic string) (string, error) {
	encoded, err := base64.StdEncoding.DecodeString(serverPublic)
	if err != nil {
		return "", err
	}
	public, err := ecdh.P256().NewPublicKey(encoded)
	if err != nil {
		return "", err
	}
	shared, err := private.ECDH(public)
	if err != nil {
		return "", err
	}
	extract := hmac.New(sha256.New, []byte(testStudentID))
	extract.Write(shared)
	expand := hmac.New(sha256.New, extract.Sum(nil))
	expand.Write([]byte("BugaoshanGuardian/session/v1"))
	expand.Write([]byte{1})
	return base64.RawURLEncoding.EncodeToString(expand.Sum(nil)), nil
}

func connectDevice(s *Server, device, password string) (string, error) {
	private, err := ecdh.P256().GenerateKey(rand.Reader)
	if err != nil {
		return "", err
	}
	w := authRequest(s, "POST", "/v1/auth/connect", "", map[string]string{
		"scu_username": testStudentID, "scu_password": password, "device_id": device,
		"client_public_key": base64.StdEncoding.EncodeToString(private.PublicKey().Bytes()),
	})
	if w.Code != 200 {
		return "", fmt.Errorf("连接 %s: %d %s", device, w.Code, w.Body.String())
	}
	var result struct {
		ServerPublicKey string `json:"server_public_key"`
		ExpiresAt       int64  `json:"expires_at"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		return "", err
	}
	if result.ExpiresAt <= time.Now().UnixMilli() {
		return "", errors.New("凭证应有有效期")
	}
	credential, err := clientCredential(private, result.ServerPublicKey)
	if strings.Contains(w.Body.String(), credential) || strings.Contains(w.Body.String(), password) {
		return "", errors.New("握手回包泄露秘密")
	}
	return credential, err
}

func TestConnectChecksIdentityAndProtectsEveryBusinessRoute(t *testing.T) {
	s, calls, _ := authServer(t)
	for _, id := range []string{"", "another-student", testStudentID} {
		w := authRequest(s, "POST", "/v1/auth/check", "", map[string]string{"scu_username": id})
		want := 403
		if id == testStudentID {
			want = 200
		}
		if w.Code != want {
			t.Fatalf("check: %d %s", w.Code, w.Body.String())
		}
	}
	wrong := authRequest(s, "POST", "/v1/auth/connect", "", map[string]string{"scu_username": "other", "scu_password": "secret"})
	if wrong.Code != 403 || calls.Load() != 0 {
		t.Fatal("错学号不能校验密码或创建会话")
	}
	// 学号、旧静态令牌、未登记的合法 32 字节值，都不能访问任何业务入口。
	routes := [][2]string{
		{"PUT", "/v1/watch"}, {"GET", "/v1/status"}, {"GET", "/v1/samples?type=1"},
		{"DELETE", "/v1/account"},
		{"GET", "/v1/notify/settings"}, {"PUT", "/v1/notify/settings"}, {"POST", "/v1/notify/test"},
		{"PUT", "/v1/notify/courses"}, {"POST", "/v1/notify/qe/refresh"},
		{"GET", "/v1/auth/sessions"}, {"DELETE", "/v1/auth/sessions/device"},
		{"GET", "/v1/chingao/status"}, {"PUT", "/v1/chingao/credentials"},
		{"GET", "/v1/chingao/fields"}, {"GET", "/v1/chingao/routes"},
		{"GET", "/v1/chingao/records"}, {"GET", "/v1/chingao/total"},
		{"GET", "/v1/chingao/detail"}, {"GET", "/v1/chingao/config"},
		{"GET", "/v1/chingao/routes/1"},
		{"POST", "/v1/chingao/routes"}, {"DELETE", "/v1/chingao/routes/1"},
		{"PUT", "/v1/chingao/config"}, {"GET", "/v1/chingao/runs"},
		{"POST", "/v1/chingao/runs"}, {"GET", "/v1/chingao/runs/1"},
		{"POST", "/v1/chingao/runs/1/cancel"}, {"POST", "/v1/chingao/runs/1/reconcile"},
		{"DELETE", "/v1/chingao/account"},
	}
	for _, route := range routes {
		for _, key := range []string{"", testStudentID, "old-static-token", testSessionKey} {
			if w := authRequest(s, route[0], route[1], key, nil); w.Code != 401 {
				t.Errorf("%s %s 无有效协商凭证应拒绝，got %d", route[0], route[1], w.Code)
			}
		}
	}
	if w := authRequest(s, "PUT", "/v1/watch/credentials", "", nil); w.Code != 404 {
		t.Fatal("旧凭据入口必须移除")
	}
}

func TestLegacyCredentialsRequireVerification(t *testing.T) {
	s, calls, _ := authServer(t)
	envelope, err := cryptoutil.SealEnvelope([]byte("SCU-pass"), s.cfg.KEK)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.store.PutCredentials(&store.Credentials{SCUUsername: testStudentID, EncDEK: envelope.EncDEK, EncPassword: envelope.Body}); err != nil {
		t.Fatal(err)
	}
	key, err := connectDevice(s, "migrated-phone", "SCU-pass")
	if err != nil || calls.Load() != 1 {
		t.Fatalf("旧版存量密码必须先经真实验证: %v", err)
	}
	if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != 200 {
		t.Fatal("迁移成功后应签发设备凭证")
	}
}

func TestUpstreamFailureAndCancelledHandshakeLeaveNoSessions(t *testing.T) {
	s, _, _ := authServer(t)
	s.verifyCredentials = func(context.Context, string, string) error { return errors.New("敏感上游原始响应") }
	if _, err := connectDevice(s, "phone", "SCU-pass"); err == nil || strings.Contains(err.Error(), "敏感") {
		t.Fatal("上游失败不得签发凭证或回显原始错误")
	}
	if _, err := s.store.GetCredentials(); err != store.ErrNotFound {
		t.Fatal("失败握手不得写入密码")
	}
	if sessions, err := s.store.GuardianSessions(testStudentID); err != nil || len(sessions) != 0 {
		t.Fatal("失败握手不得写入会话")
	}
	private, _ := ecdh.P256().GenerateKey(rand.Reader)
	body, _ := json.Marshal(map[string]string{"scu_username": testStudentID, "scu_password": "SCU-pass", "device_id": "cancelled", "client_public_key": base64.StdEncoding.EncodeToString(private.PublicKey().Bytes())})
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	r := httptest.NewRequest("POST", "/v1/auth/connect", bytes.NewReader(body)).WithContext(ctx)
	s.authGate <- struct{}{} // 模拟另一台设备正在握手。
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	<-s.authGate
	if w.Code != 408 {
		t.Fatalf("取消等待应退出: %d", w.Code)
	}
}

func TestConcurrentDevicesAndReconnectIsolation(t *testing.T) {
	s, calls, _ := authServer(t)
	const count = 12
	keys := make([]string, count)
	errs := make([]error, count)
	var wg sync.WaitGroup
	for i := range count {
		wg.Go(func() { keys[i], errs[i] = connectDevice(s, fmt.Sprintf("device-%d", i), "SCU-pass") })
	}
	wg.Wait()
	seen := map[string]bool{}
	for i, key := range keys {
		if errs[i] != nil {
			t.Fatal(errs[i])
		}
		if seen[key] {
			t.Fatal("不同设备必须协商独立密钥")
		}
		seen[key] = true
		if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != 200 {
			t.Fatalf("设备 %d 未保持连接: %d", i, w.Code)
		}
	}
	if calls.Load() != 1 {
		t.Fatalf("同密码并发接入不应重复登录上游: %d", calls.Load())
	}
	newKey, err := connectDevice(s, "device-0", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	if w := authRequest(s, "GET", "/v1/status", keys[0], nil); w.Code != 401 {
		t.Fatal("重连应轮换本设备凭证")
	}
	keys[0] = newKey
	list := authRequest(s, "GET", "/v1/auth/sessions", newKey, nil)
	var body struct {
		Devices []store.GuardianSession `json:"devices"`
	}
	if err := json.Unmarshal(list.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Devices) != count || strings.Contains(list.Body.String(), "key_hash") {
		t.Fatal("重连不应积累本设备旧会话或暴露摘要")
	}
	if w := authRequest(s, "DELETE", "/v1/auth/sessions/device-1", newKey, nil); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	for i, key := range keys {
		want := 200
		if i == 1 {
			want = 401
		}
		if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != want {
			t.Fatalf("吊销后设备 %d: %d", i, w.Code)
		}
	}
}

func TestSessionsPersistAcrossRestartAndExpire(t *testing.T) {
	s, _, path := authServer(t)
	key, err := connectDevice(s, "phone", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.store.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := store.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	restartedEngine := guardian.NewEngine(reopened, notify.Nop{}, nil,
		s.cfg.KEK, quietLogger{}, time.Hour, 5)
	restarted := New(reopened, restartedEngine, s.cfg)
	if w := authRequest(restarted, "GET", "/v1/status", key, nil); w.Code != 200 {
		t.Fatal("重启后凭证应有效")
	}
	creds, _ := reopened.GetCredentials()
	if err := reopened.ConnectGuardian(creds, "phone", cryptoutil.HashCredential(key), time.Now().Add(-time.Second).UnixMilli(), false); err != nil {
		t.Fatal(err)
	}
	if w := authRequest(restarted, "GET", "/v1/status", key, nil); w.Code != 401 {
		t.Fatal("过期凭证必须拒绝")
	}
}

func TestPasswordUpdateRevokesAllOldDevices(t *testing.T) {
	s, _, _ := authServer(t)
	first, err := connectDevice(s, "phone", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	second, err := connectDevice(s, "tablet", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	s.lastAuthAttempt = time.Time{} // 跳过墙钟等待；生产仍对新密码登录限流。
	updated, err := connectDevice(s, "phone", "new-pass")
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{first, second} {
		if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != 401 {
			t.Fatal("改密必须吊销所有旧设备凭证")
		}
	}
	if w := authRequest(s, "GET", "/v1/status", updated, nil); w.Code != 200 {
		t.Fatal("改密后新凭证应有效")
	}
	if w := authRequest(s, "DELETE", "/v1/account", updated, nil); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	if w := authRequest(s, "GET", "/v1/status", updated, nil); w.Code != 401 {
		t.Fatal("删除账户后全部凭证必须失效")
	}
}

func TestBadHandshakeDoesNotReplaceCredentialsOrSessions(t *testing.T) {
	s, calls, _ := authServer(t)
	key, err := connectDevice(s, "phone", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	s.lastAuthAttempt = time.Time{}
	if _, err := connectDevice(s, "phone", "wrong-password"); err == nil {
		t.Fatal("不能凭学号和任意密码领密钥")
	}
	if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != 200 {
		t.Fatal("失败握手不能使已有设备失效")
	}
	if _, err := connectDevice(s, "other", "wrong-password"); err == nil || calls.Load() != 2 {
		t.Fatal("失败后应限流，不能重复打上游")
	}
	private, _ := ecdh.P256().GenerateKey(rand.Reader)
	for _, bad := range []map[string]string{
		{"device_id": "phone", "client_public_key": "invalid"},
		{"device_id": "phone", "client_public_key": base64.StdEncoding.EncodeToString(make([]byte, 65))},
		{"device_id": "bad/id", "client_public_key": base64.StdEncoding.EncodeToString(private.PublicKey().Bytes())},
	} {
		bad["scu_username"] = testStudentID
		bad["scu_password"] = "SCU-pass"
		if w := authRequest(s, "POST", "/v1/auth/connect", "", bad); w.Code != 400 {
			t.Fatal("非法公钥/设备标识必须拒绝")
		}
	}
	s.cfg.StudentID = "different-student"
	if w := authRequest(s, "GET", "/v1/status", key, nil); w.Code != 401 {
		t.Fatal("换学号后旧凭证不能跨账号访问")
	}
}

// 连续被统一认证拒绝达到阈值后进入退避：期间不再打上游，等待逐次翻倍、封顶 1 小时；
// 验证通过后清零。已保存且未变的密码不需要验证，退避期间照常能连。
func TestRepeatedRejectionsBackOff(t *testing.T) {
	s, calls, _ := authServer(t)
	clock := time.Date(2026, 11, 9, 12, 0, 0, 0, time.UTC)
	s.now = func() time.Time { return clock }
	connect := func(device, password string) *httptest.ResponseRecorder {
		private, _ := ecdh.P256().GenerateKey(rand.Reader)
		return authRequest(s, "POST", "/v1/auth/connect", "", map[string]string{
			"scu_username": testStudentID, "scu_password": password, "device_id": device,
			"client_public_key": base64.StdEncoding.EncodeToString(private.PublicKey().Bytes()),
		})
	}
	// 先正常连上一台设备：之后这台用同一密码重连不需要再验证
	if w := connect("phone", "SCU-pass"); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	base := calls.Load()

	// 前 authBackoffAfter 次错误密码：每次都打上游、回 401（只受最小间隔约束）
	for i := 1; i <= authBackoffAfter; i++ {
		clock = clock.Add(authMinInterval)
		if w := connect("attacker", "wrong"); w.Code != 401 {
			t.Fatalf("第 %d 次应为 401，实际 %d %s", i, w.Code, w.Body.String())
		}
	}
	if got := calls.Load() - base; got != authBackoffAfter {
		t.Fatalf("阈值内每次都应验证，实际 %d 次", got)
	}

	// 进入退避：最小间隔已过也不再验证，回 429 并给出 Retry-After
	clock = clock.Add(authMinInterval)
	w := connect("attacker", "wrong")
	if w.Code != 429 || calls.Load()-base != authBackoffAfter {
		t.Fatalf("退避期间不得再打上游: %d", w.Code)
	}
	if w.Header().Get("Retry-After") != "55" || !strings.Contains(w.Body.String(), "55 秒") {
		t.Fatalf("应提示剩余等待: %q %s", w.Header().Get("Retry-After"), w.Body.String())
	}
	// 正确的新密码在退避期间同样要等（服务器分不清是谁）
	if w := connect("phone", "new-pass"); w.Code != 429 {
		t.Fatalf("退避期间新密码也不验证: %d", w.Code)
	}
	// 已保存且未变的密码不走验证：照常重连
	if w := connect("phone", "SCU-pass"); w.Code != 200 {
		t.Fatalf("已连接设备用原密码重连不受退避影响: %d %s", w.Code, w.Body.String())
	}

	// 退避到期后再错：等待翻倍（1 → 2 → 4 … 分钟），封顶 1 小时
	for i, want := range []time.Duration{2 * time.Minute, 4 * time.Minute, 8 * time.Minute, 16 * time.Minute, 32 * time.Minute, time.Hour, time.Hour} {
		clock = s.authBlockedUntil
		if w := connect("attacker", "wrong"); w.Code != 401 {
			t.Fatalf("到期后应再验证一次: %d", w.Code)
		}
		if got := s.authBlockedUntil.Sub(clock); got != want {
			t.Fatalf("第 %d 轮退避应为 %s，实际 %s", i, want, got)
		}
	}

	// 上游故障（非明确拒绝）不计入失败次数
	failures := s.authFailures
	clock = s.authBlockedUntil
	s.verifyCredentials = func(context.Context, string, string) error { return errors.New("网络故障") }
	if w := connect("attacker", "wrong"); w.Code != 502 || s.authFailures != failures {
		t.Fatalf("上游故障不应计数: %d", w.Code)
	}

	// 验证通过即清零
	s.verifyCredentials = func(context.Context, string, string) error { return nil }
	clock = clock.Add(authMinInterval)
	if w := connect("phone", "new-pass"); w.Code != 200 {
		t.Fatalf("到期后正确的新密码应通过: %d %s", w.Code, w.Body.String())
	}
	if s.authFailures != 0 || !s.authBlockedUntil.IsZero() {
		t.Fatal("验证通过后应清零退避状态")
	}
}

func TestAuthBackoffSchedule(t *testing.T) {
	for failures, want := range map[int]time.Duration{
		0: 0, authBackoffAfter - 1: 0, authBackoffAfter: time.Minute, authBackoffAfter + 1: 2 * time.Minute,
		authBackoffAfter + 5: 32 * time.Minute, authBackoffAfter + 6: time.Hour, 1000: time.Hour,
	} {
		if got := authBackoff(failures); got != want {
			t.Fatalf("authBackoff(%d) = %s，应为 %s", failures, got, want)
		}
	}
}
