package chingao

import (
	"encoding/json"
	"math"
	"os"
	"testing"
)

// 从独立 Java 声明提取的契约检查实际生成和解密后的上传体，避免 Go 结构自证。
func assertAndroidPayloadSchema(t *testing.T, raw []byte) {
	t.Helper()
	data, err := os.ReadFile("testdata/android-payload-schema.json")
	if err != nil {
		t.Fatal(err)
	}
	var schema struct {
		Fields map[string]map[string]string `json:"fields"`
	}
	if err := json.Unmarshal(data, &schema); err != nil {
		t.Fatal(err)
	}
	check := func(kind string, raw []byte) map[string]json.RawMessage {
		t.Helper()
		var object map[string]json.RawMessage
		if err := json.Unmarshal(raw, &object); err != nil {
			t.Fatalf("%s 不是 JSON 对象: %v", kind, err)
		}
		fields := schema.Fields[kind]
		gsonOmit := map[string]bool{}
		if kind == "payload" {
			for name := range map[string]bool{"sportImages": true, "randomPointStr": true, "routePolylineBh": true} {
				if _, exists := object[name]; !exists {
					gsonOmit[name] = true
				}
			}
		}
		if len(fields) == 0 || len(object)+len(gsonOmit) != len(fields) {
			t.Fatalf("%s 有 %d 个字段，Android 契约要求 %d 个（含 %d 个官方 Gson 省略键）", kind, len(object), len(fields), len(gsonOmit))
		}
		for name, want := range fields {
			if gsonOmit[name] {
				continue
			}
			var value any
			if err := json.Unmarshal(object[name], &value); err != nil {
				t.Fatalf("%s.%s 缺失或格式错误: %v", kind, name, err)
			}
			matches := false
			switch value := value.(type) {
			case string:
				matches = want == "string"
			case float64:
				matches = want == "number" || want == "integer" && value == math.Trunc(value)
			case []any:
				matches = want == "array"
			}
			if !matches {
				t.Errorf("%s.%s JSON 类型为 %T，Android 要求 %s", kind, name, value, want)
			}
		}
		return object
	}
	// 官方 3.0.1 用 Gson 默认序列化 UploadJsonSports（null 键整体省略，APK 逆向 2026-10-26）。
	// 自由跑载荷不含 sportImages/randomPointStr/routePolylineBh；其余字段必须存在且类型正确。
	var topLevel map[string]json.RawMessage
	if err := json.Unmarshal(raw, &topLevel); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"sportImages", "randomPointStr", "routePolylineBh"} {
		if _, exists := topLevel[name]; exists {
			t.Errorf("自由跑载荷不应包含官方会省略的 %s 键", name)
		}
	}
	payload := check("payload", raw)
	for field, kind := range map[string]string{"coordinate": "coordinate", "minuteSpeed": "minute_speed", "pace": "pace"} {
		var elements []json.RawMessage
		if err := json.Unmarshal(payload[field], &elements); err != nil {
			t.Fatal(err)
		}
		for _, element := range elements {
			check(kind, element)
		}
	}
}
