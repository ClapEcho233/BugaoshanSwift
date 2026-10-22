package notify

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"
)

// Push 发给 Bark 的一条推送
type Push struct {
	Title string
	Body  string
	Group string
	Level string
	URL   string
}

// Sender Bark 投递（生产 BarkSender；测试注入记录器）
type Sender interface {
	Send(ctx context.Context, cfg BarkConfig, p Push) error
}

// BarkSender 调用 bark-server 的 V2 接口 POST {server}/push（JSON 体带 device_key）
type BarkSender struct {
	client *http.Client
}

func NewBarkSender() *BarkSender {
	return &BarkSender{client: &http.Client{Timeout: 15 * time.Second}}
}

// APIError Bark 服务器明确拒绝（如 Device Key 不存在返回 400）
type APIError struct {
	Status  int
	Code    int
	Message string
}

func (e *APIError) Error() string {
	if e.Message != "" {
		return fmt.Sprintf("Bark 拒绝推送（%d）：%s", e.Code, e.Message)
	}
	return fmt.Sprintf("Bark 拒绝推送（HTTP %d）", e.Status)
}

// Retryable 网络错误、5xx 与 429 值得重试；4xx 是配置问题，重试无用
func Retryable(err error) bool {
	var api *APIError
	if errors.As(err, &api) {
		return api.Status >= 500 || api.Status == http.StatusTooManyRequests
	}
	return err != nil
}

func (b *BarkSender) Send(ctx context.Context, cfg BarkConfig, p Push) error {
	// 字段一律用字符串：bark-server 把未识别的字段原样转给 Bark App 解析
	payload := map[string]string{
		"device_key": cfg.DeviceKey,
		"title":      p.Title,
		"body":       p.Body,
		"isArchive":  "1", // 保存到 Bark 的历史消息
	}
	for key, value := range map[string]string{"group": p.Group, "level": p.Level, "url": p.URL} {
		if value != "" {
			payload[key] = value
		}
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, cfg.ServerURL+"/push", bytes.NewReader(raw))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json; charset=utf-8")
	resp, err := b.client.Do(req)
	if err != nil {
		return fmt.Errorf("连接 Bark 服务器失败: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	var result struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	}
	decodeErr := json.Unmarshal(body, &result)
	if resp.StatusCode/100 == 2 && decodeErr == nil && result.Code == http.StatusOK {
		return nil
	}
	return &APIError{Status: resp.StatusCode, Code: result.Code, Message: result.Message}
}
