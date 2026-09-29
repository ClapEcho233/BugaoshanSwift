// Package scu 是 Swift 版 Core/Auth/ScuAuth.swift 登录链的 Go 移植（M0 探测版）：
// captcha → OCR → sm2_key(3 次重试) → rest_token → session/save（cookie 落共享 jar）。
// token 接口走直连 transport（无 cookie、系统默认重定向，对应 HTTPTransport）。
package scu

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/gmsm"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

const (
	ClientID     = "1371cbeda563697537f28d99b4744a973uDKtgYqL5B"
	EnterpriseID = "scdx"

	// UserAgent 桌面 Edge UA —— 每个请求都伪装（id.scu 的 token 与签发时 UA 绑定）
	UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
		"(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0"
)

// Base 统一身份认证基地址。var 供测试注入 httptest 服务器。
var Base = "https://id.scu.edu.cn"

// DefaultHeaders 对应 ScuAuth.defaultHeaders
func DefaultHeaders() map[string]string {
	return map[string]string{
		"Accept":       "application/json, text/plain, */*",
		"Content-Type": "application/json;charset=UTF-8",
		"Origin":       Base,
		"Referer":      Base + "/frontend/login",
		"User-Agent":   UserAgent,
	}
}

// 错误分类（对应 SCUError 语义子集）
var (
	ErrUnauthenticated = errors.New("scu: 未认证/登录态失效")
	ErrService         = errors.New("scu: 服务错误")
)

// ServiceError 带状态码与文案的服务错误
type ServiceError struct {
	Msg        string
	StatusCode int
}

func (e *ServiceError) Error() string { return e.Msg }

// LoginError 登录失败（如密码错/验证码错），Msg 可直接展示
type LoginError struct{ Msg string }

func (e *LoginError) Error() string { return e.Msg }

// OCRFunc 验证码识别注入（App 侧为 ddddocr CoreML/质心模型；服务端为 sidecar）
type OCRFunc func(ctx context.Context, image []byte) (string, error)

// CaptchaResult 验证码获取结果
type CaptchaResult struct {
	Code          string
	CaptchaBase64 string
}

// Client Scu 登录客户端（探测版：无 token 持久化/刷新，登录即用）
type Client struct {
	transport *http.Client
	ocr       OCRFunc
	log       httpclient.Logger
}

func New(ocr OCRFunc, log httpclient.Logger) *Client {
	return &Client{
		transport: &http.Client{Timeout: httpclient.HTTPTimeout},
		ocr:       ocr,
		log:       log,
	}
}

// Login 完整登录：验证码 → OCR → SM2 公钥 → rest_token。
// 验证码识别错误等可重试失败自动换码重试，最多 attempts 次（默认 3）。
func (c *Client) Login(ctx context.Context, username, password string, attempts int) (string, error) {
	if attempts <= 0 {
		attempts = 3
	}
	var lastErr error
	for attempt := 1; attempt <= attempts; attempt++ {
		token, err := c.loginOnce(ctx, username, password)
		if err == nil {
			return token, nil
		}
		lastErr = err
		var loginErr *LoginError
		if errors.As(err, &loginErr) {
			// 凭据类错误（密码错/账号锁定）重试无意义；其余（验证码类/未知文案）换码重试
			if isCredentialError(loginErr.Msg) {
				return "", err
			}
			c.log.Warn("login attempt %d 失败(换码重试): %s", attempt, loginErr.Msg)
			continue
		}
		return "", err
	}
	return "", fmt.Errorf("登录失败（已重试 %d 次）: %w", attempts, lastErr)
}

// isCredentialError 判定失败文案是否凭据类（重试无意义）。
// 服务端文案不可穷举，未命中的一律换码重试，由 attempts 上限兜底。
func isCredentialError(msg string) bool {
	lower := strings.ToLower(msg)
	for _, kw := range []string{"密码", "password", "锁定", "冻结", "账号", "账户", "user"} {
		if strings.Contains(lower, strings.ToLower(kw)) {
			return true
		}
	}
	return false
}

func (c *Client) loginOnce(ctx context.Context, username, password string) (string, error) {
	c.log.Info("login: start")

	// 1. 验证码
	captcha, err := c.FetchCaptcha(ctx)
	if err != nil {
		return "", err
	}
	img, err := decodeBase64(captcha.CaptchaBase64)
	if err != nil {
		return "", &ServiceError{Msg: "验证码图片解码失败: " + err.Error()}
	}
	captchaText, err := c.ocr(ctx, img)
	if err != nil {
		return "", &ServiceError{Msg: "验证码识别失败: " + err.Error()}
	}
	c.log.Info("login: captcha ok (code=%s... text=%q)", prefix(captcha.Code, 6), captchaText)

	// 2. SM2 公钥（服务端偶发 500，3 次重试）
	publicKey, sm2Code, err := c.fetchSM2Key(ctx)
	if err != nil {
		return "", err
	}

	// 3. SM2 C1C2C3 加密密码
	encryptedPassword, err := gmsm.EncryptWithBase64Key(password, publicKey)
	if err != nil {
		return "", &ServiceError{Msg: "密码加密失败: " + err.Error()}
	}

	// 4. 请求 token
	payload := map[string]any{
		"client_id":      ClientID,
		"grant_type":     "password",
		"scope":          "read",
		"username":       username,
		"password":       encryptedPassword,
		"_enterprise_id": EnterpriseID,
		"sm2_code":       sm2Code,
		"cap_code":       captcha.Code,
		"cap_text":       captchaText,
	}
	status, body, err := c.postJSON(ctx, Base+"/api/public/bff/v1.2/rest_token", payload)
	if err != nil {
		return "", err
	}
	if status < 200 || status >= 300 {
		detail := ExtractTokenErrorMessage(body)
		if detail != "" {
			return "", &LoginError{Msg: detail}
		}
		return "", &LoginError{Msg: fmt.Sprintf("登录请求失败(HTTP %d)", status)}
	}
	var result struct {
		Success bool   `json:"success"`
		Message string `json:"message"`
		Msg     string `json:"msg"`
		Data    struct {
			AccessToken string `json:"access_token"`
		} `json:"data"`
	}
	if err := json.Unmarshal([]byte(body), &result); err != nil {
		return "", &ServiceError{Msg: "rest_token 响应解析失败: " + err.Error(), StatusCode: status}
	}
	if !result.Success {
		msg := result.Message
		if msg == "" {
			msg = result.Msg
		}
		if msg == "" {
			msg = "登录失败"
		}
		return "", &LoginError{Msg: msg}
	}
	if result.Data.AccessToken == "" {
		return "", &LoginError{Msg: "Token 字段缺失"}
	}
	c.log.Info("login: ok, token len=%d", len(result.Data.AccessToken))
	return result.Data.AccessToken, nil
}

// FetchCaptcha 获取验证码图片与 code
func (c *Client) FetchCaptcha(ctx context.Context) (*CaptchaResult, error) {
	ts := time.Now().UnixMilli()
	u := fmt.Sprintf("%s/api/public/bff/v1.2/one_time_login/captcha?_enterprise_id=%s&timestamp=%d",
		Base, EnterpriseID, ts)
	status, body, err := c.getJSON(ctx, u)
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		c.log.Warn("fetchCaptcha: HTTP %d, 非 JSON 响应", status)
		return nil, &LoginError{Msg: fmt.Sprintf("验证码接口请求失败(HTTP %d)", status)}
	}
	var parsed struct {
		Data struct {
			Captcha      string `json:"captcha"`
			Image        string `json:"image"`
			Img          string `json:"img"`
			CaptchaImage string `json:"captchaImage"`
			Code         string `json:"code"`
		} `json:"data"`
	}
	if err := json.Unmarshal([]byte(body), &parsed); err != nil {
		return nil, &LoginError{Msg: "验证码接口请求失败(HTTP " + fmt.Sprint(status) + ")"}
	}
	d := parsed.Data
	img := firstNonEmpty(d.Captcha, d.Image, d.Img, d.CaptchaImage)
	if img == "" || d.Code == "" {
		return nil, &LoginError{Msg: "验证码字段解析失败"}
	}
	return &CaptchaResult{Code: d.Code, CaptchaBase64: img}, nil
}

// fetchSM2Key 获取 SM2 公钥（服务端偶发 500，3 次重试、间隔 500ms）
func (c *Client) fetchSM2Key(ctx context.Context) (publicKey, code string, err error) {
	for attempt := 0; attempt < 3; attempt++ {
		status, body, perr := c.postJSON(ctx, Base+"/api/public/bff/v1.2/sm2_key", map[string]any{})
		if perr != nil {
			c.log.Warn("login: sm2_key attempt %d failed: %v", attempt+1, perr)
		} else {
			var parsed struct {
				Data struct {
					PublicKey string `json:"publicKey"`
					Code      string `json:"code"`
				} `json:"data"`
			}
			if jerr := json.Unmarshal([]byte(body), &parsed); jerr == nil &&
				parsed.Data.PublicKey != "" && parsed.Data.Code != "" {
				return parsed.Data.PublicKey, parsed.Data.Code, nil
			}
			c.log.Warn("login: sm2_key attempt %d invalid response (HTTP %d)", attempt+1, status)
		}
		if attempt < 2 {
			select {
			case <-time.After(500 * time.Millisecond):
			case <-ctx.Done():
				return "", "", ctx.Err()
			}
		}
	}
	return "", "", &LoginError{Msg: "SM2 公钥接口返回异常"}
}

// BindSession 建立 SSO session（session/save 成功后 cookie 落 client jar）。
// 对应 ScuAuth.doBindSession。
func (c *Client) BindSession(ctx context.Context, accessToken string) (*httpclient.CookieClient, error) {
	client := httpclient.New(c.log)
	headers := DefaultHeaders()
	headers["Authorization"] = "Bearer " + accessToken

	req := httpclient.Request{
		Method:  http.MethodPost,
		URL:     mustURL(Base + "/api/bff/v1.2/commons/session/save"),
		Headers: headers,
		Body:    []byte("{}"),
	}
	resp, err := client.Send(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		c.log.Warn("bindSession: token rejected (%d)", resp.StatusCode)
		return nil, fmt.Errorf("%w: 统一认证 token 已失效", ErrUnauthenticated)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, &ServiceError{Msg: fmt.Sprintf("session/save 请求失败(HTTP %d)", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	var result struct {
		Error   string `json:"error"`
		Success bool   `json:"success"`
	}
	if err := json.Unmarshal([]byte(resp.BodyString()), &result); err != nil {
		return nil, &ServiceError{Msg: "session/save 响应解析失败", StatusCode: resp.StatusCode}
	}
	if result.Error == "invalid_token" {
		return nil, fmt.Errorf("%w: 统一认证 token 已失效", ErrUnauthenticated)
	}
	if !result.Success {
		return nil, &ServiceError{Msg: "session/save 失败: " + resp.BodyString(), StatusCode: resp.StatusCode}
	}
	c.log.Info("bindSession: ok")
	return client, nil
}

// ExtractTokenErrorMessage 从 rest_token 失败响应体提取错误信息；
// 兼容业务格式与 OAuth 格式。对应 ScuAuth.extractTokenErrorMessage。
func ExtractTokenErrorMessage(body string) string {
	var decoded map[string]any
	if err := json.Unmarshal([]byte(body), &decoded); err != nil {
		return ""
	}
	for _, key := range []string{"message", "msg", "error_description", "description", "error"} {
		if value, ok := decoded[key].(string); ok && value != "" {
			return value
		}
	}
	return ""
}

// MARK: - 直连 transport

func (c *Client) postJSON(ctx context.Context, u string, payload map[string]any) (int, string, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return 0, "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return 0, "", err
	}
	for k, v := range DefaultHeaders() {
		req.Header.Set(k, v)
	}
	return c.do(req)
}

func (c *Client) getJSON(ctx context.Context, u string) (int, string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return 0, "", err
	}
	for k, v := range DefaultHeaders() {
		req.Header.Set(k, v)
	}
	return c.do(req)
}

func (c *Client) do(req *http.Request) (int, string, error) {
	resp, err := c.transport.Do(req)
	if err != nil {
		return 0, "", &ServiceError{Msg: "网络请求失败: " + err.Error()}
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 10<<20))
	if err != nil {
		return resp.StatusCode, "", &ServiceError{Msg: "读取响应失败: " + err.Error()}
	}
	return resp.StatusCode, string(data), nil
}

// MARK: - 工具

func mustURL(s string) *url.URL {
	u, err := url.Parse(s)
	if err != nil {
		panic("scu: 无效 URL " + s)
	}
	return u
}

func decodeBase64(s string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(s)
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if v != "" {
			return v
		}
	}
	return ""
}

func prefix(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
