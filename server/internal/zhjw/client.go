package zhjw

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
)

var (
	// Base 教务根地址（教务只有 http；测试替换为本地桩）
	Base = "http://zhjw.scu.edu.cn"
	// SSOURL 统一认证插件入口：桌面 UA + Bearer → 重定向链 → 教务会话 cookie 落在共享 jar
	// （与 Swift SubsystemAuthFactory.zhjw 逐字一致）
	SSOURL = "https://id.scu.edu.cn/enduser/sp/sso/scdxplugin_jwt23?enterpriseId=scdx&target_url=index"
)

var (
	// ErrUnauthenticated 教务会话失效（302 / 空回包 / 登录页）
	ErrUnauthenticated = errors.New("教务登录已失效")
	// ErrRateLimited 教务「请勿频繁刷新」：由调用方退避，不自动重试
	ErrRateLimited = errors.New("教务提示请勿频繁刷新")
	// ErrUnreachable 连不上教务（超时、拒绝连接、断线）。教务夜里只对校园网开放，见 CampusOnlyAt
	ErrUnreachable = errors.New("连不上教务")
)

// reachTimeout CheckReachable 的超时：够 TCP 重传几次，又比正常请求（15 秒、重试一次）快得多
const reachTimeout = 8 * time.Second

var beijing = time.FixedZone("Asia/Shanghai", 8*60*60)

// CampusOnlyAt 教务 23:00–次日 6:00 只对校园网开放，校外（守护服务器多半在校外）这段时间连不上。
// 选课每天 9:30–22:00，不在这段时间里
func CampusOnlyAt(t time.Time) bool {
	hour := t.In(beijing).Hour()
	return hour >= 23 || hour < 6
}

// CheckReachable 教务能不能连上：拿到任何 HTTP 响应都算能。
// 登录统一认证之前先看一眼，免得教务连不上时每次重试都白登录一次
func CheckReachable(ctx context.Context) error {
	reqCtx, cancel := context.WithTimeout(ctx, reachTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, Base+"/", nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", scu.UserAgent)
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return fmt.Errorf("%w: %w", ErrUnreachable, err)
	}
	resp.Body.Close()
	return nil
}

// classifyTransport 对教务主机的传输错误归为 ErrUnreachable；SSO 链上统一认证那一跳的错误原样返回
func classifyTransport(err error) error {
	var urlErr *url.Error
	if !errors.As(err, &urlErr) {
		return err
	}
	failed, err1 := url.Parse(urlErr.URL)
	base, err2 := url.Parse(Base)
	if err1 != nil || err2 != nil || failed.Host != base.Host {
		return err
	}
	return fmt.Errorf("%w: %w", ErrUnreachable, err)
}

// Relay 在已建立 SSO 会话的统一认证客户端（scu.BindSession 的结果）上跟随教务 SSO 入口，
// 教务 cookie 落进同一个 jar。对应 Swift SsoRelayAuth.doLogin（zhjw 实例）
func Relay(client *httpclient.CookieClient, accessToken string) error {
	target, err := url.Parse(SSOURL)
	if err != nil {
		return err
	}
	resp, err := client.FollowRedirects(target, map[string]string{
		"Accept":        "text/html,application/xhtml+xml,*/*",
		"User-Agent":    scu.UserAgent,
		"Authorization": "Bearer " + accessToken,
	}, nil)
	if err != nil {
		return fmt.Errorf("教务 SSO 请求失败: %w", classifyTransport(err))
	}
	switch {
	case resp.StatusCode == 401 || resp.StatusCode == 403:
		return fmt.Errorf("%w: 教务 SSO 被拒（HTTP %d）", ErrUnauthenticated, resp.StatusCode)
	case resp.StatusCode == 483:
		return &scu.ServiceError{Msg: "教务被校园网防火墙拦截（483），该服务器出口 IP 不可用", StatusCode: 483}
	case resp.StatusCode < 200 || resp.StatusCode >= 400:
		return &scu.ServiceError{Msg: fmt.Sprintf("教务 SSO 登录失败（HTTP %d）", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	return nil
}

// API 选课接口（拆成接口是为了让抢课逻辑能用假接口测试）
type API interface {
	// FetchPhase 选课首页：开放与否 + 提交用的 tokenValue
	FetchPhase(ctx context.Context) (Phase, error)
	// FetchDropPhase 退课页：退课用的 tokenValue
	FetchDropPhase(ctx context.Context) (Phase, error)
	// QueryCourses 课程列表查询（关键字为课程号或课名）；回包同时带已选课程
	QueryCourses(ctx context.Context, keyword string) (CourseList, error)
	FetchCaptcha(ctx context.Context) ([]byte, error)
	Submit(ctx context.Context, form string) (SubmitResponse, error)
	QueryResult(ctx context.Context, redisKey string, courseCount int) (ResultStatus, error)
	Drop(ctx context.Context, form string) (DropResponse, error)
}

// Session 提供已登录教务的客户端；fresh 为 true 时丢弃缓存重新登录
type Session interface {
	Client(ctx context.Context, fresh bool) (*httpclient.CookieClient, error)
}

// Client 生产实现：路径与表单见 docs/agents/reverse-apis.md「选课」
type Client struct {
	session Session
	log     httpclient.Logger

	mu          sync.Mutex
	refreshedAt time.Time // 上次因页面 5xx 换会话的时刻
	lastPending string    // 上次记进日志的排队回包
}

func NewClient(session Session, log httpclient.Logger) *Client {
	return &Client{session: session, log: log}
}

func indexReferer() string { return Base + "/student/courseSelect/courseSelect/index" }

func (c *Client) htmlHeaders() map[string]string {
	return map[string]string{"Accept": "text/html,*/*", "Referer": Base + "/", "User-Agent": scu.UserAgent}
}

func (c *Client) ajaxHeaders() map[string]string {
	return map[string]string{
		"Accept":           "application/json, text/javascript, */*; q=0.01",
		"Content-Type":     "application/x-www-form-urlencoded; charset=UTF-8",
		"Referer":          indexReferer(),
		"User-Agent":       scu.UserAgent,
		"X-Requested-With": "XMLHttpRequest",
	}
}

// run 会话失效时重新登录再试一次（对应 Swift withAuthRetry）
func (c *Client) run(ctx context.Context, req func() httpclient.Request, check func(*httpclient.Response) error) (*httpclient.Response, error) {
	var lastErr error
	for attempt := range 2 {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		client, err := c.session.Client(ctx, attempt > 0)
		if err != nil {
			return nil, err
		}
		resp, err := client.Send(req())
		if err != nil {
			return nil, classifyTransport(err)
		}
		if err := check(resp); err != nil {
			if errors.Is(err, ErrUnauthenticated) || (errors.Is(err, errPageBroken) && attempt == 0 && c.mayRefresh()) {
				lastErr = err
				continue
			}
			return nil, err
		}
		return resp, nil
	}
	return nil, lastErr
}

// mayRefresh 页面 5xx 时能不能换会话重试：教务整体出错时换会话没用，限制频率免得反复中继
func (c *Client) mayRefresh() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if time.Since(c.refreshedAt) < pageRefreshInterval {
		return false
	}
	c.refreshedAt = time.Now()
	return true
}

func mustURL(path string) *url.URL {
	u, err := url.Parse(Base + path)
	if err != nil {
		panic(err)
	}
	return u
}

func checkPage(resp *httpclient.Response) error {
	body := resp.BodyString()
	if strings.Contains(body, "请勿频繁刷新") {
		return ErrRateLimited
	}
	if resp.StatusCode == http.StatusFound || strings.TrimSpace(body) == "" || LooksLikeLoginPage(body) {
		return ErrUnauthenticated
	}
	return nil
}

// errPageBroken 选课首页 / 退课页返回 5xx
var errPageBroken = errors.New("教务页面出错")

const pageRefreshInterval = time.Minute

// checkHTML 页面请求的检查。5xx 不能交给 ParsePhase：错误页里没有 tokenValue，会被当成「不在选课时间」
// （2026-12-29 实测：开放时段里旧会话的选课首页一直回 500，重新登录就好，课程列表接口不受影响）
func checkHTML(resp *httpclient.Response) error {
	if resp.StatusCode >= http.StatusInternalServerError {
		return fmt.Errorf("%w（HTTP %d）", errPageBroken, resp.StatusCode)
	}
	return checkPage(resp)
}

func checkAjax(resp *httpclient.Response) error {
	if err := checkPage(resp); err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 400 {
		return &scu.ServiceError{Msg: fmt.Sprintf("教务请求失败（HTTP %d）", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	return nil
}

func (c *Client) getPage(ctx context.Context, path string) (string, error) {
	resp, err := c.run(ctx, func() httpclient.Request {
		return httpclient.Request{Method: http.MethodGet, URL: mustURL(path), Headers: c.htmlHeaders()}
	}, checkHTML)
	if err != nil {
		return "", err
	}
	return resp.BodyString(), nil
}

func (c *Client) post(ctx context.Context, path, form string) (string, error) {
	resp, err := c.run(ctx, func() httpclient.Request {
		return httpclient.Request{Method: http.MethodPost, URL: mustURL(path), Headers: c.ajaxHeaders(), Body: []byte(form)}
	}, checkAjax)
	if err != nil {
		return "", err
	}
	return resp.BodyString(), nil
}

func (c *Client) FetchPhase(ctx context.Context) (Phase, error) {
	html, err := c.getPage(ctx, "/student/courseSelect/courseSelect/index")
	if err != nil {
		return Phase{}, err
	}
	return ParsePhase(html), nil
}

func (c *Client) FetchDropPhase(ctx context.Context) (Phase, error) {
	html, err := c.getPage(ctx, "/student/courseSelect/quitCourse/index")
	if err != nil {
		return Phase{}, err
	}
	return ParsePhase(html), nil
}

func (c *Client) QueryCourses(ctx context.Context, keyword string) (CourseList, error) {
	body, err := c.post(ctx, "/student/courseSelect/freeCourse/courseList", QueryForm(keyword))
	if err != nil {
		return CourseList{}, err
	}
	return ParseCourseList(body)
}

func (c *Client) FetchCaptcha(ctx context.Context) ([]byte, error) {
	resp, err := c.run(ctx, func() httpclient.Request {
		return httpclient.Request{
			Method: http.MethodGet, URL: mustURL("/student/courseSelect/selectCourse/getYzmPic"),
			Headers: map[string]string{"Accept": "image/*,*/*", "Referer": indexReferer(), "User-Agent": scu.UserAgent},
		}
	}, func(resp *httpclient.Response) error {
		if strings.Contains(resp.Header("Content-Type"), "text/html") || resp.StatusCode == http.StatusFound {
			return checkPage(resp)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK || len(resp.Body) == 0 {
		return nil, &scu.ServiceError{Msg: "选课验证码获取失败", StatusCode: resp.StatusCode}
	}
	return resp.Body, nil
}

func (c *Client) Submit(ctx context.Context, form string) (SubmitResponse, error) {
	body, err := c.post(ctx, "/student/courseSelect/selectCourse/checkInputCodeAndSubmit", form)
	if err != nil {
		return SubmitResponse{}, err
	}
	response := ParseSubmit(body)
	if response.RedisKey == "" {
		c.log.Info("选课：提交被拒：%s", prefix(response.Message, 80))
	} else {
		c.log.Info("选课：提交已受理")
	}
	return response, nil
}

func (c *Client) QueryResult(ctx context.Context, redisKey string, courseCount int) (ResultStatus, error) {
	body, err := c.post(ctx, "/student/courseSelect/selectResult/query", ResultForm(redisKey, courseCount))
	if err != nil {
		return ResultStatus{}, err
	}
	status := ParseResult(body)
	if !status.Finished {
		c.logPending(body)
	}
	return status, nil
}

// logPending 排队中的原始回包，内容变了才记一条（学号、redisKey 去掉）
func (c *Client) logPending(body string) {
	text := reLongDigits.ReplaceAllString(prefix(body, 300), "<…>")
	c.mu.Lock()
	changed := text != c.lastPending
	c.lastPending = text
	c.mu.Unlock()
	if changed {
		c.log.Info("选课：还在排队 %s", text)
	}
}

var reLongDigits = regexp.MustCompile(`\d{10,}`)

func (c *Client) Drop(ctx context.Context, form string) (DropResponse, error) {
	body, err := c.post(ctx, "/student/courseSelect/delCourse/deleteOne", form)
	if err != nil {
		return DropResponse{}, err
	}
	response := ParseDrop(body)
	if response.OK {
		c.log.Info("选课：退课已受理")
	} else {
		c.log.Info("选课：退课被拒：%s", prefix(response.Message, 80))
	}
	return response, nil
}

func prefix(s string, n int) string {
	if r := []rune(s); len(r) > n {
		return string(r[:n])
	}
	return s
}

// MARK: - 登录页检测

var (
	reTitle       = regexp.MustCompile(`<title[^>]*>([^<]*)</title>`)
	reSpringForm  = regexp.MustCompile(`<form[^>]+action\s*=\s*["'][^"']*j_spring_security_check`)
	reMetaRefresh = regexp.MustCompile(`content\s*=\s*["'][^"']*url=([^"'>\s]+)`)
	reJSLocation  = regexp.MustCompile(`location\s*\.\s*(?:href|replace|assign)\s*[=(]\s*["']([^"']+)["']`)
	reFormAction  = regexp.MustCompile(`<form[^>]+action\s*=\s*["']([^"']*)["']`)
	reLoginWord   = regexp.MustCompile(`\blogin\b`)
)

// LooksLikeLoginPage HTML 登录页检测（Swift LoginPageDetector 的移植）：非 '<' 开头直接 false；
// 标题、Spring Security 表单、跳转目标、表单 action 四个强特征任一命中即登录页。
// 刻意不用 type=password（改密页也有）与裸子串 login（loginStatus 误报）
func LooksLikeLoginPage(body string) bool {
	trimmed := strings.TrimLeft(body, " \t\r\n")
	if !strings.HasPrefix(trimmed, "<") {
		return false
	}
	lower := strings.ToLower(body)
	loginWord := func(s string) bool {
		s = strings.ToLower(s)
		return strings.Contains(s, "登录") || reLoginWord.MatchString(s)
	}
	if m := reTitle.FindStringSubmatch(lower); m != nil && loginWord(m[1]) {
		return true
	}
	if reSpringForm.MatchString(lower) {
		return true
	}
	if m := reMetaRefresh.FindStringSubmatch(lower); m != nil && loginWord(m[1]) {
		return true
	}
	if m := reJSLocation.FindStringSubmatch(lower); m != nil && loginWord(m[1]) {
		return true
	}
	if m := reFormAction.FindStringSubmatch(lower); m != nil && m[1] != "" && loginWord(m[1]) {
		return true
	}
	return false
}
