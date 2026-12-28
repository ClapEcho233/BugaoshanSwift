// Package httpclient 是 Swift 版 Core/Networking/CookieClient.swift 的 Go 移植：
//   - 按 host 隔离的内存 cookie jar，发送时只带当前请求域（精确 host 或父域）的 cookie
//   - 手动跟随重定向（≤10 跳），每跳只带目标域 cookie、收集 Set-Cookie
//   - 跨源跳剥离 authorization / proxy-authorization / cookie 敏感头
//   - 传输错误重试一次；15s 超时
//
// 与 Swift 版的已知差异（探测场景可接受，正式服务端如需再对齐）：
//   - Swift 仅对 networkConnectionLost 重试；此处对任意传输层错误重试一次
//   - 未实现 reusable/close 生命周期（Go 侧由上层重建 client 表达）
package httpclient

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	// HTTPTimeout 所有请求默认超时（对应 Constants.httpTimeout）
	HTTPTimeout = 15 * time.Second
	// MaxRedirects 手动重定向上限
	MaxRedirects = 10
)

var sensitiveRedirectHeaders = map[string]bool{
	"authorization":       true,
	"proxy-authorization": true,
	"cookie":              true,
}

// Request 请求值类型（对应 Swift HTTPRequest）
type Request struct {
	Method  string
	URL     *url.URL
	Headers map[string]string
	Body    []byte
}

// Response 响应值类型（对应 Swift HTTPResponse）
type Response struct {
	StatusCode int
	header     http.Header
	Body       []byte
	FinalURL   *url.URL
}

// Header 大小写不敏感取首个值
func (r *Response) Header(name string) string { return r.header.Get(name) }

// SetCookies 原始 Set-Cookie 列表
func (r *Response) SetCookies() []string { return r.header.Values("Set-Cookie") }

func (r *Response) BodyString() string { return string(r.Body) }

// NewResponse 构造响应（跨包测试与上层桩使用）
func NewResponse(statusCode int, headers map[string]string, body []byte, finalURL *url.URL) *Response {
	h := http.Header{}
	for k, v := range headers {
		h.Set(k, v)
	}
	return &Response{StatusCode: statusCode, header: h, Body: body, FinalURL: finalURL}
}

// Logger 极简日志接口（上层注入）
type Logger interface {
	Debug(format string, args ...any)
	Info(format string, args ...any)
	Warn(format string, args ...any)
	Error(format string, args ...any)
}

// CookieClient cookie 感知 HTTP 客户端。
// 并发安全：jar 与共享状态由互斥锁保护（Go 侧对应 Swift actor 隔离）。
type CookieClient struct {
	mu  sync.Mutex
	jar map[string]map[string]string
	hc  *http.Client
	log Logger
}

// New 创建独立实例（重定向由本层手动处理，不跟随）
func New(log Logger) *CookieClient {
	return &CookieClient{
		jar: make(map[string]map[string]string),
		hc: &http.Client{
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				return http.ErrUseLastResponse
			},
			Timeout: HTTPTimeout,
		},
		log: log,
	}
}

// Send 普通请求（自动 jar cookie；不跟随重定向，3xx 原样返回）
func (c *CookieClient) Send(req Request) (*Response, error) {
	headers := cloneHeaders(req.Headers)
	if cookies := c.cookiesFor(req.URL); len(cookies) > 0 {
		headers["Cookie"] = joinCookies(cookies)
	}
	resp, err := c.performWithRetry(req.Method, req.URL, headers, req.Body, req.URL)
	if err != nil {
		return nil, err
	}
	c.log.Debug("%s %s%s -> %d", req.Method, req.URL.Host, req.URL.Path, resp.StatusCode)
	return resp, nil
}

// FollowRedirects 逐跳 GET：每跳只带当前跳目标域 cookie，收集 Set-Cookie 存回对应域；
// 敏感头仅在初始 URL 或 allowedOrigins 同源时转发。
func (c *CookieClient) FollowRedirects(
	to *url.URL,
	headers map[string]string,
	allowedOrigins []*url.URL,
) (*Response, error) {
	current := to
	var lastResponse *Response

	c.log.Debug("followRedirects: start url=%s", RedactURL(to))
	for i := 0; i <= MaxRedirects; i++ {
		hopHeaders := c.redirectHeaders(to, current, headers, allowedOrigins)
		if cookies := c.cookiesFor(current); len(cookies) > 0 {
			hopHeaders["Cookie"] = joinCookies(cookies)
		}

		resp, err := c.performWithRetry(http.MethodGet, current, hopHeaders, nil, current)
		if err != nil {
			return nil, err
		}

		if resp.StatusCode >= 300 && resp.StatusCode < 400 {
			location := resp.Header("Location")
			if location == "" {
				c.log.Debug("followRedirects: no location, end hop=%d status=%d", i, resp.StatusCode)
				return resp, nil
			}
			next, err := current.Parse(location)
			if err != nil {
				return nil, fmt.Errorf("SSO 重定向地址无法解析（来自 %s）", RedactURL(current))
			}
			c.log.Debug("redirect hop=%d %d %s -> %s", i, resp.StatusCode, current.Host, RedactURL(next))
			current = next
			lastResponse = resp
			continue
		}
		c.log.Debug("followRedirects: end hop=%d status=%d url=%s", i, resp.StatusCode, RedactURL(current))
		return resp, nil
	}
	c.log.Error("followRedirects: max redirects exceeded, last url=%s", RedactURL(current))
	status := 0
	if lastResponse != nil {
		status = lastResponse.StatusCode
	}
	return nil, fmt.Errorf("SSO 重定向链超过上限 (last %d)", status)
}

// MARK: - 脱敏

// RedactURL 写日志与错误文案前先过这里：查询参数只留名字、不留值（SSO 跳转地址里有 id_token / access_token）
func RedactURL(u *url.URL) string {
	out := *u
	out.User, out.Fragment, out.RawFragment = nil, "", ""
	query := out.Query()
	out.RawQuery = ""
	if len(query) == 0 {
		return out.String()
	}
	names := make([]string, 0, len(query))
	for name := range query {
		names = append(names, name+"=***")
	}
	sort.Strings(names)
	return out.String() + "?" + strings.Join(names, "&")
}

// redactURLError net/http 的 *url.Error 文案带完整地址，换成脱敏后的（类型不变，调用方仍可 errors.As）
func redactURLError(err error) error {
	var urlErr *url.Error
	if !errors.As(err, &urlErr) {
		return err
	}
	redacted := *urlErr
	if u, parseErr := url.Parse(urlErr.URL); parseErr == nil {
		redacted.URL = RedactURL(u)
	} else {
		redacted.URL = ""
	}
	return &redacted
}

// MARK: - Cookie jar

// cookiesFor 域匹配：精确 host 或父域（对应 Swift cookies(for:)）
func (c *CookieClient) cookiesFor(u *url.URL) map[string]string {
	host := strings.ToLower(u.Hostname())
	c.mu.Lock()
	defer c.mu.Unlock()
	result := make(map[string]string)
	for jarHost, cookies := range c.jar {
		if host == jarHost || strings.HasSuffix(host, "."+jarHost) {
			for k, v := range cookies {
				result[k] = v
			}
		}
	}
	return result
}

// storeCookies 解析并存储 Set-Cookie（按 storeCookiesHost 落 jar）
func (c *CookieClient) storeCookies(host string, resp *Response) {
	raws := resp.SetCookies()
	if len(raws) == 0 {
		return
	}
	host = strings.ToLower(host)

	c.mu.Lock()
	defer c.mu.Unlock()
	var stored []string
	for _, raw := range raws {
		for _, part := range SplitSetCookieHeader(raw) {
			first := part
			if idx := strings.Index(part, ";"); idx >= 0 {
				first = part[:idx]
			}
			first = strings.TrimSpace(first)
			eq := strings.Index(first, "=")
			if eq <= 0 {
				continue
			}
			name := strings.TrimSpace(first[:eq])
			value := strings.TrimSpace(first[eq+1:])
			if c.jar[host] == nil {
				c.jar[host] = make(map[string]string)
			}
			c.jar[host][name] = value
			stored = append(stored, name)
		}
	}
	if len(stored) > 0 {
		c.log.Debug("set-cookie host=%s count=%d [%s]", host, len(stored), strings.Join(stored, ","))
	}
}

// nameEqRe 对应 Swift 正则的前瞻部分 `^[A-Za-z][^,=\s]*\s*=`（Go RE2 无 lookahead，
// 在每个逗号处用锚定正则探测实现同等语义）。
var nameEqRe = regexp.MustCompile(`^[A-Za-z][^,=\s]*\s*=`)

// SplitSetCookieHeader `,\s*(?=[A-Za-z][^,=\s]*\s*=)`：仅当逗号后紧跟 `name=` 形态才切分，
// 避免切断 expires 日期中的逗号。
func SplitSetCookieHeader(raw string) []string {
	var parts []string
	var current strings.Builder
	i := 0
	for i < len(raw) {
		if raw[i] == ',' {
			j := i + 1
			for j < len(raw) && isSpace(raw[j]) {
				j++
			}
			if j < len(raw) && nameEqRe.MatchString(raw[j:]) {
				parts = append(parts, current.String())
				current.Reset()
				i = j
				continue
			}
		}
		current.WriteByte(raw[i])
		i++
	}
	parts = append(parts, current.String())
	return parts
}

func isSpace(b byte) bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '\v' || b == '\f'
}

func joinCookies(cookies map[string]string) string {
	// jar 内同名已去重；顺序取稳定字典序（与 Dart/Swift 版语义等价：服务端只认键值）
	names := make([]string, 0, len(cookies))
	for name := range cookies {
		names = append(names, name)
	}
	sort.Strings(names)
	var sb strings.Builder
	for idx, name := range names {
		if idx > 0 {
			sb.WriteString("; ")
		}
		sb.WriteString(name)
		sb.WriteString("=")
		sb.WriteString(cookies[name])
	}
	return sb.String()
}

// MARK: - 敏感头过滤

func (c *CookieClient) redirectHeaders(
	initialURL, currentURL *url.URL,
	headers map[string]string,
	allowedOrigins []*url.URL,
) map[string]string {
	if len(headers) == 0 {
		return map[string]string{}
	}
	mayForwardSensitive := IsSameOrigin(initialURL, currentURL)
	if !mayForwardSensitive {
		for _, origin := range allowedOrigins {
			if IsSameOrigin(origin, currentURL) {
				mayForwardSensitive = true
				break
			}
		}
	}
	if mayForwardSensitive {
		return cloneHeaders(headers)
	}
	filtered := make(map[string]string, len(headers))
	for k, v := range headers {
		if !sensitiveRedirectHeaders[strings.ToLower(k)] {
			filtered[k] = v
		}
	}
	return filtered
}

// IsSameOrigin 同源判定（scheme/host/port，端口取缺省值）
func IsSameOrigin(left, right *url.URL) bool {
	return effectivePort(left) == effectivePort(right) &&
		strings.ToLower(left.Scheme) == strings.ToLower(right.Scheme) &&
		strings.ToLower(left.Hostname()) == strings.ToLower(right.Hostname())
}

func effectivePort(u *url.URL) int {
	if p := u.Port(); p != "" {
		var port int
		if _, err := fmt.Sscanf(p, "%d", &port); err == nil {
			return port
		}
	}
	switch strings.ToLower(u.Scheme) {
	case "https":
		return 443
	case "http":
		return 80
	default:
		return -1
	}
}

// MARK: - 传输（含重试）

func (c *CookieClient) performWithRetry(
	method string,
	u *url.URL,
	headers map[string]string,
	body []byte,
	storeCookiesURL *url.URL,
) (*Response, error) {
	resp, err := c.performOnce(method, u, headers, body, storeCookiesURL)
	if err != nil {
		c.log.Warn("send: transport error, retrying: %v", err)
		return c.performOnce(method, u, headers, body, storeCookiesURL)
	}
	return resp, nil
}

func (c *CookieClient) performOnce(
	method string,
	u *url.URL,
	headers map[string]string,
	body []byte,
	storeCookiesURL *url.URL,
) (*Response, error) {
	var reqBody io.Reader
	if len(body) > 0 {
		reqBody = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, u.String(), reqBody)
	if err != nil {
		return nil, fmt.Errorf("构造请求失败: %w", err)
	}
	for name, value := range headers {
		req.Header.Set(name, value)
	}
	resp, err := c.hc.Do(req)
	if err != nil {
		return nil, fmt.Errorf("网络请求失败: %w", redactURLError(err))
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("读取响应失败: %w", err)
	}
	out := &Response{
		StatusCode: resp.StatusCode,
		header:     resp.Header,
		Body:       data,
		FinalURL:   resp.Request.URL,
	}
	c.storeCookies(storeCookiesURL.Hostname(), out)
	return out, nil
}

func cloneHeaders(h map[string]string) map[string]string {
	out := make(map[string]string, len(h))
	for k, v := range h {
		out[k] = v
	}
	return out
}
