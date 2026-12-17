package api

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/xkguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

// idleZhjw 不会被调用：这些测试只改队列、不开始抢
type idleZhjw struct{ zhjw.API }

type idleAuth struct{}

func (idleAuth) Client(context.Context, bool) (*httpclient.CookieClient, error) { return nil, nil }
func (idleAuth) Reset()                                                         {}

func decodeXK(t *testing.T, body []byte) xkguard.Status {
	t.Helper()
	var s xkguard.Status
	if err := json.Unmarshal(body, &s); err != nil {
		t.Fatalf("抢课状态解析失败: %v %s", err, body)
	}
	return s
}

// assertEmptyArrays 队列与日志为空时必须编码成 []：App 把这两个字段当数组解码，Go 的 nil 切片会编码成 null。
// 只用 Go 解码检查不出来（null 与 [] 解出来都是长度 0）
func assertEmptyArrays(t *testing.T, body []byte) {
	t.Helper()
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(body, &raw); err != nil {
		t.Fatalf("抢课状态解析失败: %v %s", err, body)
	}
	for _, key := range []string{"targets", "log"} {
		if string(raw[key]) != "[]" {
			t.Fatalf("%s 应为 []，实际 %s（%s）", key, raw[key], body)
		}
	}
}

func TestXKEndpoints(t *testing.T) {
	s, key, _ := notifyServer(t)
	if w := authRequest(s, "GET", "/v1/xk", key, nil); w.Code != 503 {
		t.Fatalf("未接入应 503: %d", w.Code)
	}
	s.SetCourseSelect(xkguard.New(s.store, idleZhjw{}, nil, idleAuth{}, notify.Nop{}, quietLogger{}))

	w := authRequest(s, "GET", "/v1/xk", key, nil)
	if w.Code != 200 {
		t.Fatalf("GET: %d %s", w.Code, w.Body)
	}
	if st := decodeXK(t, w.Body.Bytes()); st.Running || st.Interval != 1 || st.Phase != "idle" || len(st.Targets) != 0 {
		t.Fatalf("默认状态不符: %+v", st)
	}
	assertEmptyArrays(t, w.Body.Bytes())

	body := map[string]any{
		"interval": 2,
		"running":  false,
		"targets": []map[string]any{{
			"course_id": "304010030", "term": "2026-2027-2-1", "name": "计算机网络", "class_ids": []string{"01", "03"},
			"drop_first": map[string]any{"course_id": "304010030", "class_id": "02", "term": "2026-2027-2-1", "name": "计算机网络"},
		}},
	}
	w = authRequest(s, "PUT", "/v1/xk", key, body)
	if w.Code != 200 {
		t.Fatalf("PUT: %d %s", w.Code, w.Body)
	}
	st := decodeXK(t, w.Body.Bytes())
	if st.Interval != 2 || len(st.Targets) != 1 || st.Targets[0].Status != "active" || st.Targets[0].DropFirst.ClassID != "02" {
		t.Fatalf("保存后应返回规范化的队列: %+v", st)
	}

	// 清空队列后同样是 []
	w = authRequest(s, "PUT", "/v1/xk", key, map[string]any{"interval": 2, "running": false, "targets": []any{}})
	if w.Code != 200 {
		t.Fatalf("清空队列: %d %s", w.Code, w.Body)
	}
	assertEmptyArrays(t, w.Body.Bytes())

	body["targets"] = []map[string]any{{"course_id": "304010030", "term": "2026-2027-2-1", "name": "x", "class_ids": []string{}}}
	if w := authRequest(s, "PUT", "/v1/xk", key, body); w.Code != 400 || !strings.Contains(w.Body.String(), "课序号") {
		t.Fatalf("没有课序号应 400 并说明原因: %d %s", w.Code, w.Body)
	}
	if w := authRequest(s, "PUT", "/v1/xk", key, map[string]any{"unknown": 1}); w.Code != 400 {
		t.Fatalf("未知字段应 400: %d", w.Code)
	}
	if w := authRequest(s, "DELETE", "/v1/xk/log", key, nil); w.Code != 200 {
		t.Fatalf("清空日志: %d %s", w.Code, w.Body)
	}
	if w := authRequest(s, "POST", "/v1/notify/test", key, map[string]any{"kind": "course_select_success"}); strings.Contains(w.Body.String(), "未知的推送类型") {
		t.Fatalf("推送测试类型应被认出: %d %s", w.Code, w.Body)
	}
	if _, ok := sampleMessage("course_select_attention", s.now()); !ok {
		t.Fatal("course_select_attention 应有示例")
	}

	// 删除服务器数据：队列一并清空
	if w := authRequest(s, "DELETE", "/v1/account", key, nil); w.Code != 200 {
		t.Fatalf("删除: %d %s", w.Code, w.Body)
	}
	if st, _ := s.xk.Status(); len(st.Targets) != 0 {
		t.Fatalf("删除后队列应为空: %+v", st)
	}
}
