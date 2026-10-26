package chingao

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"testing"
	"time"
)

// 这些预期值由提供的 Python 参考与 PyCryptodome 独立计算，不能用被测 Go 签名函数生成。
// 全部请求经内存 RoundTripper 验证，不监听端口，也不访问真实服务。
func TestClientWireMatchesIndependentProtocolVectors(t *testing.T) {
	var vectors struct {
		Username string `json:"username"`
		Password string `json:"password"`
		Payload  string `json:"payload"`
		Samples  string `json:"samples"`
		SportID  string `json:"sport_id"`
		Requests []struct {
			Name        string            `json:"name"`
			TimestampMS int64             `json:"timestamp_ms"`
			Method      string            `json:"method"`
			Path        string            `json:"path"`
			Query       string            `json:"query"`
			Body        string            `json:"body"`
			Headers     map[string]string `json:"headers"`
			Multipart   bool              `json:"multipart"`
			HTTPStatus  int               `json:"http_status"`
			Response    string            `json:"response"`
		} `json:"requests"`
	}
	raw, err := os.ReadFile("testdata/protocol-vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	if err = json.Unmarshal(raw, &vectors); err != nil {
		t.Fatal(err)
	}
	if len(vectors.Requests) != 13 {
		t.Fatal("请求向量缺失")
	}
	index, device := 0, ""
	server := newFixtureServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if index >= len(vectors.Requests) {
			t.Fatal("发出了向量之外的请求")
		}
		want := vectors.Requests[index]
		index++
		if req.Method != want.Method || req.URL.EscapedPath() != want.Path || req.URL.RawQuery != want.Query {
			t.Fatalf("%s 请求方法/路径/编码参数不一致: %s %s", want.Name, req.Method, req.URL)
		}
		for key, value := range want.Headers {
			if req.Header.Get(key) != value {
				t.Errorf("%s 请求头 %s 与独立向量不一致", want.Name, key)
			}
		}
		if device == "" {
			device = req.Header.Get("imei")
		}
		// 官方 DeviceUtils 的 imei 是 UUID(androidId.hashCode(), hash<<32) 形态（36 字符带连字符）。
		if !validDeviceID(device) || req.Header.Get("imei") != device {
			t.Error("同一客户端的设备标识应为官方 UUID 形态并在全程保持一致")
		}
		var body []byte
		var err error
		if req.Body != nil {
			body, err = io.ReadAll(req.Body)
		}
		if err != nil {
			t.Fatal(err)
		}
		if req.ContentLength != int64(len(body)) {
			t.Errorf("%s Content-Length 与发送字节不一致", want.Name)
		}
		if want.Multipart {
			// 官方 Android 只传一个文件部件；sportId/sensorZipFile 在 query（由 RawQuery 比对覆盖）。
			req.Body = io.NopCloser(bytes.NewReader(body))
			reader, err := req.MultipartReader()
			if err != nil {
				t.Fatal(err)
			}
			filename := vectors.SportID + ".txt"
			part, err := reader.NextPart()
			if err != nil {
				t.Fatal(err)
			}
			if part.FormName() != filename || part.FileName() != filename || part.Header.Get("Content-Type") != "application/octet-stream" {
				t.Fatal("传感器文件部件元信息与官方形态不一致")
			}
			value, err := io.ReadAll(part)
			if err != nil {
				t.Fatal(err)
			}
			part.Close()
			compressed, err := base64.StdEncoding.DecodeString(string(value))
			if err != nil {
				t.Fatal(err)
			}
			zip, err := gzip.NewReader(bytes.NewReader(compressed))
			if err != nil {
				t.Fatal(err)
			}
			inflated, err := io.ReadAll(zip)
			if err != nil {
				t.Fatal(err)
			}
			if err = zip.Close(); err != nil {
				t.Fatal(err)
			}
			if string(inflated) != vectors.Samples {
				t.Fatal("multipart 内容与原始样本不一致")
			}
			if _, err = reader.NextPart(); err != io.EOF {
				t.Fatal("multipart 含有额外部件")
			}
		} else if string(body) != want.Body {
			t.Errorf("%s 的加密表单或空请求体与独立向量不一致", want.Name)
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(want.HTTPStatus)
		fmt.Fprint(w, want.Response)
	}))
	client := NewClientWithHTTP(server.URL+"/cgapp-server/", server.URL+"/cgapp/", server.Client())
	client.now = func() time.Time {
		return time.UnixMilli(vectors.Requests[min(index, len(vectors.Requests)-1)].TimestampMS)
	}
	ctx := context.Background()
	account, err := client.Login(ctx, vectors.Username, vectors.Password)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = client.Fields(ctx, account); err != nil {
		t.Fatal(err)
	}
	if allowed, err := client.InSportTime(ctx, account, 24); err != nil || !allowed {
		t.Fatalf("时段查询: %v", err)
	}
	if id, err := client.SportsID(ctx, account); err != nil || id != vectors.SportID {
		t.Fatalf("运动ID: %v", err)
	}
	for _, invoke := range []func() (json.RawMessage, error){
		func() (json.RawMessage, error) { return client.Records(ctx, account) },
		func() (json.RawMessage, error) { return client.TermTotal(ctx, account) },
		func() (json.RawMessage, error) {
			return client.Detail(ctx, account, vectors.SportID, "2026/2027 秋 +1")
		},
		func() (json.RawMessage, error) {
			return client.Prejudge(ctx, account, json.RawMessage(vectors.Payload))
		},
		func() (json.RawMessage, error) {
			var summary struct {
				Odometer string `json:"odometer"`
			}
			if err := json.Unmarshal([]byte(vectors.Payload), &summary); err != nil {
				t.Fatal(err)
			}
			return client.Save(ctx, account, json.RawMessage(vectors.Payload), summary.Odometer)
		},
	} {
		if _, err = invoke(); err != nil {
			t.Fatal(err)
		}
	}
	if mode, err := client.UploadSensor(ctx, account, vectors.SportID, []byte(vectors.Samples)); err != nil || mode != "zip" {
		t.Fatalf("gzip上传: %s %v", mode, err)
	}
	if mode, err := client.UploadSensor(ctx, account, vectors.SportID, []byte(vectors.Samples)); err != nil || mode != "form" {
		t.Fatalf("加密表单降级: %s %v", mode, err)
	}
	if index != len(vectors.Requests) {
		t.Fatalf("实际请求数%d，期望%d", index, len(vectors.Requests))
	}
}
