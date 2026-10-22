// Package qe 综合素质测评（综测，xsc.scu.edu.cn/QEPhone）客户端：统一认证会话换综测 token，
// 再调 PhoneAPI 读活动列表与详情。只读，不报名、不签到。
// 对应 Swift 版 Core/Auth/XscQeAuth.swift 与 Features/Campus/Qe/QeApiService.swift，
// 端点与字段语义以 docs/notes/qe-api-map.md 为准，改动任一侧时同步另一侧。
package qe

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
)

var (
	// SSOURL 统一认证插件入口（与 zhjw 的 scdxplugin_jwt23 同族），303 到 StuIndex 并签发一次性 id_token
	SSOURL = "https://id.scu.edu.cn/enduser/sp/sso/scdxplugin_jwt67?enterpriseId=scdx&target_url=index"
	// Base PhoneAPI 根路径（测试替换为本地桩）
	Base = "https://xsc.scu.edu.cn/QEPhone/PhoneAPI/api"
)

const referer = "https://xsc.scu.edu.cn/QEPhone/Phone/index.html"

// ErrUnauthenticated 综测 token 过期（PhoneAPI 401）或统一认证会话已失效
var ErrUnauthenticated = errors.New("综测登录已过期")

// StuIndex 返回的 HTML 脚本里写着 PhoneAPI 的 Bearer token
var tokenPattern = regexp.MustCompile(`setItem\(\s*['"]token['"]\s*,\s*['"]([^'"]+)['"]`)

// SSO 用已建立 SSO 会话的统一认证客户端（scu.BindSession 的结果）换综测 token。
// 全程桌面 UA：IDaaS token 与签发时的 UA 绑定，移动端 UA 会报 827 browser mismatch
func SSO(client *httpclient.CookieClient, accessToken string) (string, error) {
	target, err := url.Parse(SSOURL)
	if err != nil {
		return "", err
	}
	resp, err := client.FollowRedirects(target, map[string]string{
		"Accept":        "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
		"User-Agent":    scu.UserAgent,
		"Authorization": "Bearer " + accessToken,
	}, nil)
	if err != nil {
		return "", fmt.Errorf("综测 SSO 请求失败: %w", err)
	}
	switch {
	case resp.StatusCode == 483:
		return "", &scu.ServiceError{Msg: "综测被校园网防火墙拦截（483），该服务器出口 IP 不可用", StatusCode: 483}
	case resp.StatusCode == 401 || resp.StatusCode == 403:
		return "", fmt.Errorf("%w: 综测 SSO 被拒（HTTP %d）", ErrUnauthenticated, resp.StatusCode)
	case resp.StatusCode < 200 || resp.StatusCode >= 300:
		return "", &scu.ServiceError{Msg: fmt.Sprintf("综测 SSO 失败（HTTP %d）", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	m := tokenPattern.FindStringSubmatch(resp.BodyString())
	if m == nil || strings.TrimSpace(m[1]) == "" {
		// 多半是落回了统一认证登录页（会话失效）
		return "", fmt.Errorf("%w: 综测登录页未返回 token", ErrUnauthenticated)
	}
	return strings.TrimSpace(m[1]), nil
}

// MARK: - PhoneAPI

type Client struct {
	http *http.Client
}

func NewClient() *Client {
	return &Client{http: &http.Client{Timeout: 15 * time.Second}}
}

// Activity 活动列表项（GetActivityPageList.PageData.Items）
type Activity struct {
	ID         string
	Name       string
	ActionTime string // 「2026-09-16 15:30:00至2026-09-18 16:00:00」
	BMTime     string // 报名时间窗，同上格式
	Field      string
	ActionType string // 五育大类（德育素质…）
	TypeName   string
	Level      string
	SignStatus string // 1 已报名
	QDStatus   string // 1 已签到
	QTStatus   string // 1 已签退
	IsQD       string // 1 需要签到
	IsQT       string // 1 需要签退
}

func (a Activity) SignedUp() bool       { return a.SignStatus == "1" }
func (a Activity) MissingSignIn() bool  { return a.IsQD == "1" && a.QDStatus != "1" }
func (a Activity) MissingSignOut() bool { return a.IsQT == "1" && a.QTStatus != "1" }

type ActivityPage struct {
	Items      []Activity
	TotalPages int
}

// 活动列表 status：1 可参与 / 2 已参与（本人已报名的全部活动）
const (
	StatusAvailable    = 1
	StatusParticipated = 2
)

func (c *Client) Activities(ctx context.Context, token string, status, page int) (ActivityPage, error) {
	query := url.Values{}
	for _, key := range []string{"yearTime", "publishUnitNo", "actionType", "activityLevel", "activityName", "cyStatus", "ddType", "typeId"} {
		query.Set(key, "")
	}
	query.Set("status", strconv.Itoa(status))
	query.Set("pageIndex", strconv.Itoa(page))
	root, err := c.get(ctx, token, "/StudentJudge2/GetActivityPageList", query)
	if err != nil {
		return ActivityPage{}, err
	}
	pageData, _ := root["PageData"].(map[string]any)
	out := ActivityPage{TotalPages: max(1, intValue(pageData["TotalPages"]))}
	items, _ := pageData["Items"].([]any)
	for _, raw := range items {
		item, ok := raw.(map[string]any)
		if !ok {
			continue
		}
		out.Items = append(out.Items, Activity{
			ID: str(item["Id"]), Name: str(item["ActionName"]),
			ActionTime: str(item["ActionTime"]), BMTime: str(item["BMTime"]),
			Field: str(item["ActionField"]), ActionType: str(item["ActionType"]),
			TypeName: str(item["TypeName"]), Level: str(item["ActionLevel"]),
			SignStatus: str(item["SignStatus"]), QDStatus: str(item["QDStatus"]), QTStatus: str(item["QTStatus"]),
			IsQD: str(item["IsQD"]), IsQT: str(item["IsQT"]),
		})
	}
	return out, nil
}

// Detail 活动详情里签到/签退相关字段（GetActivityDetail.Data）
type Detail struct {
	ID         string
	Name       string
	Field      string
	QDTime     string // 签到时段「2026-09-29 18:40:00至2026-09-29 19:10:00」，可为空
	QTTime     string // 签退时段
	QDTypeName string // 签到方式（拍照签到/位置签到…）
}

func (c *Client) Detail(ctx context.Context, token, id string) (Detail, error) {
	root, err := c.get(ctx, token, "/StudentJudge2/GetActivityDetail", url.Values{"id": {id}})
	if err != nil {
		return Detail{}, err
	}
	data, _ := root["Data"].(map[string]any)
	return Detail{
		ID: str(data["Id"]), Name: str(data["ActionName"]), Field: str(data["ActionField"]),
		QDTime: str(data["QDTime"]), QTTime: str(data["QTTime"]), QDTypeName: str(data["QDTypeName"]),
	}, nil
}

func (c *Client) get(ctx context.Context, token, path string, query url.Values) (map[string]any, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, Base+path+"?"+query.Encode(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/json, text/plain, */*")
	req.Header.Set("Referer", referer)
	req.Header.Set("User-Agent", scu.UserAgent) // 与 token 签发同源的桌面 UA
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("综测请求失败: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	switch {
	case resp.StatusCode == http.StatusUnauthorized:
		return nil, ErrUnauthenticated
	case resp.StatusCode == 483:
		return nil, &scu.ServiceError{Msg: "综测被校园网防火墙拦截（483），该服务器出口 IP 不可用", StatusCode: 483}
	case resp.StatusCode < 200 || resp.StatusCode >= 300:
		return nil, &scu.ServiceError{Msg: fmt.Sprintf("综测接口 HTTP %d", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	var root map[string]any
	if err := json.Unmarshal(body, &root); err != nil {
		return nil, errors.New("综测响应解析失败")
	}
	return root, nil
}

// MARK: - 时间

var beijing = time.FixedZone("Asia/Shanghai", 8*60*60)

var rangeLayouts = []string{"2006-01-02 15:04:05", "2006-01-02 15:04", "2006/01/02 15:04:05", "2006/01/02 15:04"}

// ParseRange 解析综测时段「2026-09-29 18:40:00至2026-09-29 19:10:00」（北京时间）；空串或格式不符返回 ok=false
func ParseRange(s string) (start, end time.Time, ok bool) {
	left, right, found := strings.Cut(s, "至")
	if !found {
		return time.Time{}, time.Time{}, false
	}
	start, okStart := parseTime(left)
	end, okEnd := parseTime(right)
	if !okStart || !okEnd || !end.After(start) {
		return time.Time{}, time.Time{}, false
	}
	return start, end, true
}

func parseTime(s string) (time.Time, bool) {
	s = strings.TrimSpace(s)
	for _, layout := range rangeLayouts {
		if t, err := time.ParseInLocation(layout, s, beijing); err == nil {
			return t, true
		}
	}
	return time.Time{}, false
}

// MARK: - JSON 宽松取值（同 Swift SafeJSON：字符串或数字都按字符串读）

func str(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case float64:
		return strconv.FormatFloat(x, 'f', -1, 64)
	case bool:
		return strconv.FormatBool(x)
	}
	return ""
}

func intValue(v any) int {
	switch x := v.(type) {
	case float64:
		return int(x)
	case string:
		n, _ := strconv.Atoi(x)
		return n
	}
	return 0
}
