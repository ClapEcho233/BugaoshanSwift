package notify

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type quietLogger struct{}

func (quietLogger) Debug(string, ...any) {}
func (quietLogger) Info(string, ...any)  {}
func (quietLogger) Warn(string, ...any)  {}
func (quietLogger) Error(string, ...any) {}

func TestBarkSenderPostsV2JSON(t *testing.T) {
	var got map[string]string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/push" {
			t.Errorf("应 POST /push，实际 %s %s", r.Method, r.URL.Path)
		}
		if err := json.NewDecoder(r.Body).Decode(&got); err != nil {
			t.Errorf("请求体应为 JSON: %v", err)
		}
		w.Write([]byte(`{"code":200,"message":"success","timestamp":1}`))
	}))
	defer srv.Close()

	err := NewBarkSender().Send(context.Background(), BarkConfig{ServerURL: srv.URL, DeviceKey: "abc"},
		render(Message{Category: Course, Title: "15 分钟后上课：高等数学", Body: "08:15–09:55"}))
	if err != nil {
		t.Fatalf("Send: %v", err)
	}
	want := map[string]string{
		"device_key": "abc", "title": "15 分钟后上课：高等数学", "body": "08:15–09:55",
		"group": "上课提醒", "level": "timeSensitive", "url": "bugaoshan://open/course", "isArchive": "1",
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q，期望 %q", k, got[k], v)
		}
	}
}

func TestBarkSenderRejection(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		w.Write([]byte(`{"code":400,"message":"failed to get device token"}`))
	}))
	defer srv.Close()
	err := NewBarkSender().Send(context.Background(), BarkConfig{ServerURL: srv.URL, DeviceKey: "bad"}, Push{Title: "t"})
	var api *APIError
	if !errors.As(err, &api) || api.Code != 400 || api.Message != "failed to get device token" {
		t.Fatalf("应解析出 Bark 错误: %v", err)
	}
	if Retryable(err) {
		t.Fatal("Key 无效属于配置问题，不应重试")
	}
	if !Retryable(&APIError{Status: 502}) || !Retryable(errors.New("timeout")) {
		t.Fatal("5xx 与网络错误应重试")
	}
}

func TestSettingsNormalize(t *testing.T) {
	s := DefaultSettings()
	s.Bark = BarkConfig{ServerURL: "  https://bark.example.com/ ", DeviceKey: " Key_123 "}
	if err := s.Normalize(); err != nil {
		t.Fatalf("Normalize: %v", err)
	}
	if s.Bark.ServerURL != "https://bark.example.com" || s.Bark.DeviceKey != "Key_123" {
		t.Fatalf("应去空白与末尾斜杠: %+v", s.Bark)
	}
	empty := BarkConfig{}
	if err := empty.Normalize(); err != nil || empty.ServerURL != DefaultBarkServer {
		t.Fatalf("空服务器应回落官方地址: %+v %v", empty, err)
	}
	for _, bad := range []BarkConfig{
		{ServerURL: "ftp://x", DeviceKey: "k"},
		{ServerURL: "api.day.app", DeviceKey: "k"},
		{ServerURL: "https://api.day.app", DeviceKey: "a/b"},
	} {
		if err := bad.Normalize(); !errors.Is(err, ErrInvalid) {
			t.Errorf("%+v 应被拒绝", bad)
		}
	}
	s.CourseLeadMinutes = 0
	if err := s.Normalize(); !errors.Is(err, ErrInvalid) {
		t.Fatal("提前 0 分钟应被拒绝")
	}
}

type recordingSender struct {
	mu     sync.Mutex
	pushes []Push
	fail   int // 前 fail 次返回可重试错误
}

func (r *recordingSender) Send(_ context.Context, _ BarkConfig, p Push) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail > 0 {
		r.fail--
		return &APIError{Status: 503}
	}
	r.pushes = append(r.pushes, p)
	return nil
}

func (r *recordingSender) count() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.pushes)
}

func newHub(t *testing.T, sender Sender) (*Hub, *store.Store) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "n.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	h := NewHub(st, sender, quietLogger{})
	h.retryDelays = []time.Duration{time.Millisecond, time.Millisecond}
	return h, st
}

func TestHubFiltersAndRetries(t *testing.T) {
	sender := &recordingSender{fail: 2}
	h, _ := newHub(t, sender)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go h.Run(ctx)

	// 默认未配置 Bark：不投递
	h.Notify(ctx, Message{Category: Course, Title: "a"})
	s := DefaultSettings()
	s.Bark.DeviceKey = "key"
	s.Categories.QEActivity = false
	if _, err := h.SetSettings(s); err != nil {
		t.Fatal(err)
	}
	h.Notify(ctx, Message{Category: QEActivity, Title: "关闭的类别"})
	h.Notify(ctx, Message{Category: Course, Title: "上课"})

	deadline := time.Now().Add(2 * time.Second)
	for sender.count() < 1 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if sender.count() != 1 || sender.pushes[0].Title != "上课" {
		t.Fatalf("只应投递开启类别的一条（经两次重试）: %+v", sender.pushes)
	}
	if d := h.Delivery(); d.LastSuccessAt == 0 || d.LastError != "" {
		t.Fatalf("应记录投递成功: %+v", d)
	}
}

func TestHubSettingsDefaultsAndPartialJSON(t *testing.T) {
	h, st := newHub(t, &recordingSender{})
	if got := h.Settings(); got.Bark.Configured() || !got.Categories.Chingao || got.CourseLeadMinutes != DefaultCourseLeadMinutes {
		t.Fatalf("默认设置不符: %+v", got)
	}
	// 旧版本保存的设置缺少字段时，缺的字段保持默认
	st.PutNotifySettings(json.RawMessage(`{"bark":{"server_url":"https://api.day.app","device_key":"k"},"categories":{"course":false}}`))
	got := h.Settings()
	if !got.Bark.Configured() || got.Categories.Course || !got.Categories.QESign || got.CourseLeadMinutes != DefaultCourseLeadMinutes {
		t.Fatalf("部分字段应保持默认: %+v", got)
	}
}

func TestHubTestUsesDraftConfig(t *testing.T) {
	sender := &recordingSender{}
	h, _ := newHub(t, sender)
	if err := h.Test(context.Background(), nil); !errors.Is(err, ErrInvalid) {
		t.Fatalf("未配置时测试应报错: %v", err)
	}
	if err := h.Test(context.Background(), &BarkConfig{DeviceKey: "draft"}); err != nil || sender.count() != 1 {
		t.Fatalf("应按草稿配置发送: %v", err)
	}
}
