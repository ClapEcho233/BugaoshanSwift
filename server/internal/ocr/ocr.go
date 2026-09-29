// Package ocr 是验证码识别 sidecar 客户端。
// sidecar（ocr-sidecar/，Python FastAPI + ddddocr）持有 ONNX 模型；
// 只在 cookie 过期重登要验证码时才被调用。
package ocr

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"time"
)

// Sidecar HTTP 识别客户端
type Sidecar struct {
	BaseURL string
	Client  *http.Client
}

func NewSidecar(baseURL string) *Sidecar {
	return &Sidecar{
		BaseURL: baseURL,
		Client:  &http.Client{Timeout: 15 * time.Second},
	}
}

// Recognize 识别图片字节，返回验证码文本。
// 对应 App 侧注入的 DdddOcrRecognizer/ScuOcrLite（CoreML/质心模板）。
func (s *Sidecar) Recognize(ctx context.Context, image []byte) (string, error) {
	payload, err := json.Marshal(map[string]string{
		"image": base64.StdEncoding.EncodeToString(image),
	})
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.BaseURL+"/ocr", bytes.NewReader(payload))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.Client.Do(req)
	if err != nil {
		return "", fmt.Errorf("OCR sidecar 不可达: %w", err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", err
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("OCR sidecar HTTP %d: %s", resp.StatusCode, data)
	}
	var parsed struct {
		Text string `json:"text"`
	}
	if err := json.Unmarshal(data, &parsed); err != nil {
		return "", fmt.Errorf("OCR sidecar 响应解析失败: %w", err)
	}
	return parsed.Text, nil
}
