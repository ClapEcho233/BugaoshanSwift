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
		if len(fields) == 0 || len(object) != len(fields) {
			t.Fatalf("%s 有 %d 个字段，Android 契约要求 %d 个", kind, len(object), len(fields))
		}
		for name, want := range fields {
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
