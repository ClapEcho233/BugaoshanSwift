// Package payapp 是缴费平台（电费）查询链的 Go 移植（M0 探测版）：
// SSO 中继（airWarrant，前置 wfw 预热）+ electric/queryRoomInfo 查询与会话失效识别。
// 对应 Swift 版 SsoRelayAuth(payapp) 与 PayAppApiService。
package payapp

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strings"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/wfw"
)

// Base 缴费平台基地址
const Base = "https://payapp.scu.edu.cn/eleFees"

// 余额类型（与 SCU 缴费平台 API 一致）
const (
	TypeElectric = 1 // 照明电费
	TypeAC       = 2 // 空调电费
)

var airWarrantURL, _ = url.Parse(Base + "/oauth/airWarrant")

// ErrUnauthenticated payapp 会话失效（对应 SCUError.unauthenticated）
var ErrUnauthenticated = errors.New("payapp: 登录状态已失效")

// Relay 执行 payapp SSO 中继：跟随 airWarrant 重定向链，子站 cookie 落共享 jar。
// 对应 SsoRelayAuth.doLogin（payapp 实例，依赖 wfw 先预热）。
func Relay(ctx context.Context, client *httpclient.CookieClient, accessToken string) error {
	// 依赖链：payapp → wfw（ensureAuthDependencies([wfwAuth])）
	if err := wfw.WarmUp(ctx, client); err != nil {
		return fmt.Errorf("wfw 预热失败: %w", err)
	}

	resp, err := client.FollowRedirects(airWarrantURL, map[string]string{
		"Accept":        "text/html,application/xhtml+xml,*/*",
		"User-Agent":    scu.UserAgent,
		"Authorization": "Bearer " + accessToken,
		// Bearer 仅在与初始 URL（payapp）同源的跳上转发，跨源自动剥离（httpclient 负责）
	}, nil)
	if err != nil {
		return err
	}
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return fmt.Errorf("payapp SSO 中继被拒 (HTTP %d)", resp.StatusCode)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 400 {
		if resp.StatusCode == 483 {
			// 创宇盾按出口 IP 拦截（机房/代理出口常见）；换网络出口，非登录态问题
			return &scu.ServiceError{
				Msg:        "payapp 被校园网防火墙拦截（483）。该出口 IP 不可用，请更换服务器出口网络",
				StatusCode: 483,
			}
		}
		return &scu.ServiceError{Msg: fmt.Sprintf("缴费平台 SSO 登录失败(HTTP %d)", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	return nil
}

// RoomInfo 房间余额信息（对应 PayAppApiService.RoomInfo）
type RoomInfo struct {
	Type       int
	CusNo      string
	CusName    string
	RoomNo     string
	SchoolName string
	RegName    string
	UnitName   string
	Price      float64
	Balance    float64
}

func (r RoomInfo) String() string {
	typeName := "照明"
	if r.Type == TypeAC {
		typeName = "空调"
	}
	return fmt.Sprintf("[%s] %s %s 余额 %.2f 度 (电价 %.4f 元/度)",
		typeName, r.UnitName, r.RoomNo, r.Balance, r.Price)
}

// QueryRoomInfo 查询房间余额。会话失效时自动重新中继一次再试
// （对应 API 服务层 withAuthRetry 的一次重放语义）。
func QueryRoomInfo(ctx context.Context, client *httpclient.CookieClient, accessToken, cusNo, cusName string, typ int) (RoomInfo, error) {
	info, err := queryRoomInfoOnce(ctx, client, cusNo, cusName, typ)
	if err == nil {
		return info, nil
	}
	if !errors.Is(err, ErrUnauthenticated) {
		return RoomInfo{}, err
	}
	// 会话失效：重新 SSO 中继后重放一次
	if err := Relay(ctx, client, accessToken); err != nil {
		return RoomInfo{}, err
	}
	return queryRoomInfoOnce(ctx, client, cusNo, cusName, typ)
}

func queryRoomInfoOnce(ctx context.Context, client *httpclient.CookieClient, cusNo, cusName string, typ int) (RoomInfo, error) {
	body := map[string]any{"cusNo": cusNo, "type": typ, "cusName": cusName}
	raw, err := json.Marshal(body)
	if err != nil {
		return RoomInfo{}, err
	}
	u, _ := url.Parse(Base + "/electric/queryRoomInfo")
	resp, err := client.Send(httpclient.Request{
		Method:  http.MethodPost,
		URL:     u,
		Headers: businessHeaders(),
		Body:    raw,
	})
	if err != nil {
		return RoomInfo{}, err
	}
	jsonBody, err := DecodeResponse(resp, "electric/queryRoomInfo")
	if err != nil {
		return RoomInfo{}, err
	}
	data, _ := jsonBody["data"].(map[string]any)
	if data == nil {
		return RoomInfo{}, fmt.Errorf("房间信息解析失败")
	}
	return RoomInfo{
		Type:       int(number(data["type"])),
		CusNo:      str(data["cusNo"]),
		CusName:    str(data["cusName"]),
		RoomNo:     str(data["roomNo"]),
		SchoolName: str(data["schoolName"]),
		RegName:    str(data["regName"]),
		UnitName:   str(data["unitName"]),
		Price:      number(data["price"]),
		Balance:    number(data["balance"]),
	}, nil
}

// businessHeaders 对应 PayAppApiService.headers
func businessHeaders() map[string]string {
	return map[string]string{
		"Accept":       "application/json, text/plain, */*",
		"Content-Type": "application/json;charset=UTF-8",
		"Origin":       Base,
		"Referer":      Base,
		"User-Agent":   scu.UserAgent,
	}
}

// DecodeResponse payapp 响应解码（含两种登录失效特征识别）。
// 对应 PayAppApiService.decodeResponse：
//  1. 重定向到已知认证目标 → 会话失效
//  2. 「登录超时」HTML 页 → 会话失效
//  3. respCode != "00" → 业务错误
func DecodeResponse(resp *httpclient.Response, api string) (map[string]any, error) {
	body := resp.BodyString()

	// 1. 重定向到已知认证目标
	if resp.StatusCode >= 300 && resp.StatusCode < 400 {
		if location := resp.Header("Location"); location != "" {
			resolved, err := resp.FinalURL.Parse(location)
			lower := ""
			if err == nil {
				lower = strings.ToLower(resolved.String())
			} else {
				lower = strings.ToLower(location)
			}
			if strings.Contains(lower, "payapp.scu.edu.cn") &&
				(strings.Contains(lower, "/elefees/index.html") ||
					strings.Contains(lower, "/elefees/oauth/airwarrant") ||
					strings.Contains(lower, "/elefees/oauth/lightwarrant")) {
				return nil, fmt.Errorf("%w: 缴费平台登录状态已失效", ErrUnauthenticated)
			}
		}
	}

	// 2. 登录超时 HTML 页
	contentType := resp.Header("Content-Type")
	lower := strings.ToLower(body)
	looksHTML := strings.Contains(contentType, "text/html") ||
		strings.Contains(lower, "<html") || strings.Contains(lower, "<!doctype html")
	if looksHTML && strings.Contains(body, "登录超时") &&
		(strings.Contains(lower, "/elefees/oauth/airwarrant") ||
			strings.Contains(lower, "/elefees/oauth/lightwarrant")) {
		return nil, fmt.Errorf("%w: 缴费平台登录状态已失效", ErrUnauthenticated)
	}

	var parsed map[string]any
	if err := json.Unmarshal([]byte(body), &parsed); err != nil {
		return nil, &scu.ServiceError{
			Msg:        fmt.Sprintf("[%s] 响应解析失败", api),
			StatusCode: resp.StatusCode,
		}
	}
	respCode := str(parsed["respCode"])
	if respCode != "00" {
		desc := str(parsed["respDesc"])
		if desc == "" {
			desc = fmt.Sprintf("查询失败(%s)", respCode)
		}
		return nil, fmt.Errorf("%s", desc)
	}
	return parsed, nil
}

// MARK: - 宽松 JSON 取值（对应 SafeJSON 语义子集）

func str(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case float64:
		return trimFloat(x)
	case bool:
		if x {
			return "true"
		}
		return "false"
	case nil:
		return ""
	default:
		return fmt.Sprint(x)
	}
}

func number(v any) float64 {
	switch x := v.(type) {
	case float64:
		return x
	case string:
		var f float64
		fmt.Sscanf(x, "%g", &f)
		return f
	default:
		return 0
	}
}

func trimFloat(f float64) string {
	s := fmt.Sprintf("%.10g", f)
	return s
}
