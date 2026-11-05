package api

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/courseguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qe"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qeguard"
)

type barkRecorder struct {
	mu     sync.Mutex
	sends  []notify.BarkConfig
	pushes []notify.Push
}

func (b *barkRecorder) Send(_ context.Context, cfg notify.BarkConfig, p notify.Push) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if cfg.DeviceKey == "rejected" {
		return &notify.APIError{Status: 400, Code: 400, Message: "failed to get device token"}
	}
	b.sends = append(b.sends, cfg)
	b.pushes = append(b.pushes, p)
	return nil
}

type noQE struct{}

func (noQE) Activities(context.Context, string, int, int) (qe.ActivityPage, error) {
	return qe.ActivityPage{}, nil
}
func (noQE) Detail(context.Context, string, string) (qe.Detail, error) { return qe.Detail{}, nil }
func (noQE) Apply(context.Context, string, string, string) (qe.ApplyResult, error) {
	return qe.ApplyResult{}, nil
}
func (noQE) Token(context.Context, bool) (string, error) { return "tok", nil }
func (noQE) Reset()                                      {}

func notifyServer(t *testing.T) (*Server, string, *barkRecorder) {
	t.Helper()
	s, _, _ := authServer(t)
	bark := &barkRecorder{}
	hub := notify.NewHub(s.store, bark, quietLogger{})
	s.SetNotify(hub, courseguard.New(s.store, hub, quietLogger{}), qeguard.New(s.store, noQE{}, noQE{}, hub, quietLogger{}))
	key, err := connectDevice(s, "phone", "SCU-pass")
	if err != nil {
		t.Fatal(err)
	}
	return s, key, bark
}

func decodeOverview(t *testing.T, body []byte) notifyOverview {
	t.Helper()
	var o notifyOverview
	if err := json.Unmarshal(body, &o); err != nil {
		t.Fatalf("概览解析失败: %v %s", err, body)
	}
	return o
}

func TestNotifySettingsRoundTrip(t *testing.T) {
	s, key, _ := notifyServer(t)
	w := authRequest(s, "GET", "/v1/notify/settings", key, nil)
	if w.Code != 200 {
		t.Fatalf("GET: %d %s", w.Code, w.Body)
	}
	o := decodeOverview(t, w.Body.Bytes())
	if o.Settings.Bark.Configured() || !o.Settings.Categories.Course || o.Settings.CourseLeadMinutes != 15 ||
		o.Settings.QEPollMinutes != 15 || o.Settings.QEAutoApply {
		t.Fatalf("默认设置不符: %+v", o.Settings)
	}

	settings := notify.DefaultSettings()
	settings.Bark = notify.BarkConfig{ServerURL: "https://bark.example.com/", DeviceKey: "Abc123"}
	settings.Categories.QEActivity = false
	settings.CourseLeadMinutes = 20
	settings.QEPollMinutes, settings.QEAutoApply = 1, true
	w = authRequest(s, "PUT", "/v1/notify/settings", key, settings)
	if w.Code != 200 {
		t.Fatalf("PUT: %d %s", w.Code, w.Body)
	}
	o = decodeOverview(t, w.Body.Bytes())
	if o.Settings.Bark.ServerURL != "https://bark.example.com" || o.Settings.Categories.QEActivity || o.Settings.CourseLeadMinutes != 20 ||
		o.Settings.QEPollMinutes != 1 || !o.Settings.QEAutoApply {
		t.Fatalf("保存后应返回规范化的设置: %+v", o.Settings)
	}
	if !strings.Contains(w.Body.String(), `"next_poll_at"`) || !strings.Contains(w.Body.String(), `"pending_applies"`) {
		t.Fatalf("综测状态应带下次查询与待报名: %s", w.Body)
	}

	// 旧版 App 不认识综测间隔/自动报名：整体保存时缺这两个字段，取默认值
	if w := authRequest(s, "PUT", "/v1/notify/settings", key, map[string]any{
		"bark": settings.Bark, "categories": settings.Categories, "course_lead_minutes": 20,
	}); w.Code != 200 {
		t.Fatalf("旧版 App 保存: %d %s", w.Code, w.Body)
	} else if o := decodeOverview(t, w.Body.Bytes()); o.Settings.QEPollMinutes != 15 || o.Settings.QEAutoApply {
		t.Fatalf("缺字段应取默认值: %+v", o.Settings)
	}

	for _, minutes := range []int{0, 1441} {
		settings.QEPollMinutes = minutes
		if w := authRequest(s, "PUT", "/v1/notify/settings", key, settings); w.Code != 400 || !strings.Contains(w.Body.String(), "1...1440") {
			t.Fatalf("综测间隔 %d 应 400: %d %s", minutes, w.Code, w.Body)
		}
	}
	settings.QEPollMinutes = 15

	settings.CourseLeadMinutes = 0
	if w := authRequest(s, "PUT", "/v1/notify/settings", key, settings); w.Code != 400 || !strings.Contains(w.Body.String(), "1...120") {
		t.Fatalf("无效提前量应 400 并说明原因: %d %s", w.Code, w.Body)
	}
	if w := authRequest(s, "PUT", "/v1/notify/settings", key, map[string]any{"unknown": 1}); w.Code != 400 {
		t.Fatalf("未知字段应 400: %d", w.Code)
	}
}

func TestNotifyTestEndpoint(t *testing.T) {
	s, key, bark := notifyServer(t)
	if w := authRequest(s, "POST", "/v1/notify/test", key, map[string]any{}); w.Code != 400 {
		t.Fatalf("未配置时测试应 400: %d %s", w.Code, w.Body)
	}
	w := authRequest(s, "POST", "/v1/notify/test", key, map[string]any{"bark": map[string]string{"device_key": "draft"}})
	if w.Code != 200 || len(bark.sends) != 1 || bark.sends[0].ServerURL != notify.DefaultBarkServer {
		t.Fatalf("应按草稿配置发送（默认官方服务器）: %d %s %+v", w.Code, w.Body, bark.sends)
	}
	w = authRequest(s, "POST", "/v1/notify/test", key, map[string]any{"bark": map[string]string{"device_key": "rejected"}})
	if w.Code != 502 || !strings.Contains(w.Body.String(), "failed to get device token") {
		t.Fatalf("Bark 拒绝时应 502 并带原因: %d %s", w.Code, w.Body)
	}
	o := decodeOverview(t, authRequest(s, "GET", "/v1/notify/settings", key, nil).Body.Bytes())
	if o.Delivery.LastError == "" {
		t.Fatalf("最近一次失败应可见: %+v", o.Delivery)
	}
}

func TestPutCoursesAndClearAccount(t *testing.T) {
	s, key, _ := notifyServer(t)
	start := time.Now().Add(2 * time.Hour).UnixMilli()
	w := authRequest(s, "PUT", "/v1/notify/courses", key, map[string]any{
		"schedule_name": "2026秋",
		"entries": []map[string]any{
			{"start_at": start, "end_at": start + 90*60*1000, "name": "高等数学", "location": "一教A101", "teacher": "张"},
		},
	})
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"count":1`) {
		t.Fatalf("上传课程: %d %s", w.Code, w.Body)
	}
	o := decodeOverview(t, authRequest(s, "GET", "/v1/notify/settings", key, nil).Body.Bytes())
	if o.Course.Upcoming != 1 || o.Course.NextStartAt != start || o.Course.ScheduleName != "2026秋" {
		t.Fatalf("课程摘要不符: %+v", o.Course)
	}
	if w := authRequest(s, "PUT", "/v1/notify/courses", key, map[string]any{
		"entries": []map[string]any{{"start_at": start, "end_at": start - 1, "name": "x"}},
	}); w.Code != 400 {
		t.Fatalf("起止时刻不合理应 400: %d", w.Code)
	}
	if w := authRequest(s, "POST", "/v1/notify/qe/refresh", key, nil); w.Code != 200 {
		t.Fatalf("综测刷新: %d", w.Code)
	}

	settings := notify.DefaultSettings()
	settings.Bark.DeviceKey = "k"
	authRequest(s, "PUT", "/v1/notify/settings", key, settings)
	if w := authRequest(s, "DELETE", "/v1/account", key, nil); w.Code != 200 {
		t.Fatalf("删除: %d %s", w.Code, w.Body)
	}
	if _, err := s.store.GetNotifySettings(); err == nil {
		t.Fatal("删除服务器数据应一并清空通知设置")
	}
	if sum, _ := s.courses.Summary(); sum.Upcoming != 0 {
		t.Fatal("删除服务器数据应一并清空课程")
	}
}

// 开发者页推送测试：每类示例都走正式提醒的模板、分组与跳转，且不受类别开关影响
func TestNotifyTestKinds(t *testing.T) {
	s, key, bark := notifyServer(t)
	settings := notify.DefaultSettings()
	settings.Bark.DeviceKey = "k"
	settings.Categories = notify.Categories{} // 全部关闭也能测试
	if w := authRequest(s, "PUT", "/v1/notify/settings", key, settings); w.Code != 200 {
		t.Fatalf("保存设置: %d %s", w.Code, w.Body)
	}
	wantURL := map[string]string{
		"electricity_low": "bugaoshan://open/balance_query", "course": "bugaoshan://open/course",
		"qe_sign_due": "bugaoshan://open/qe", "chingao_review": "bugaoshan://open/chingao",
	}
	for _, kind := range TestKinds {
		before := len(bark.pushes)
		w := authRequest(s, "POST", "/v1/notify/test", key, map[string]string{"kind": kind})
		if w.Code != 200 || len(bark.pushes) != before+1 {
			t.Fatalf("%s: %d %s", kind, w.Code, w.Body)
		}
		p := bark.pushes[len(bark.pushes)-1]
		if p.Body == "" || (kind != "generic" && !strings.HasPrefix(p.Title, "【测试】")) {
			t.Errorf("%s 示例不完整: %+v", kind, p)
		}
		if url, ok := wantURL[kind]; ok && p.URL != url {
			t.Errorf("%s 跳转应为 %s: %+v", kind, url, p)
		}
	}
	if got := bark.pushes[3]; got.Level != "timeSensitive" || !strings.Contains(got.Title, "15 分钟后上课：高等数学") {
		t.Errorf("上课提醒示例应与正式提醒一致: %+v", got)
	}
	if w := authRequest(s, "POST", "/v1/notify/test", key, map[string]string{"kind": "nope"}); w.Code != 400 {
		t.Fatalf("未知类型应 400: %d", w.Code)
	}
}
