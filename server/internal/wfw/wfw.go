// Package wfw 是 Swift 版 Core/Auth/WfwAuth.swift 预热链路的 Go 移植（M0 探测版）。
// Session = 共享根 client jar 中的 wfw cookie（eai-sess 等）。
// 唯一有效就绪判据：get-info 返回 JSON e == 0（首页只会 200 + 匿名 cookie，永远不触发 SSO）。
package wfw

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
)

var warmUpURL, _ = url.Parse("https://wfw.scu.edu.cn/uc/wap/user/get-info")

// WarmUp 匿名链路预热：get-info → /uc/wap/login → CAS → 回跳，
// 在共享 jar 中建立已绑定的会话 cookie；已绑定时直接返回 e==0 JSON。
// 对应 WfwAuth.warmUp（payapp 中继的前置依赖）。
func WarmUp(ctx context.Context, client *httpclient.CookieClient) error {
	resp, err := client.FollowRedirects(warmUpURL, map[string]string{
		// 只带 UA，不带 AJAX 头
		"User-Agent": scu.UserAgent,
	}, nil)
	if err != nil {
		return err
	}
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return fmt.Errorf("微服务登录已失效 (HTTP %d)", resp.StatusCode)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return &scu.ServiceError{Msg: fmt.Sprintf("微服务预热失败(HTTP %d)", resp.StatusCode), StatusCode: resp.StatusCode}
	}
	var parsed struct {
		E int `json:"e"`
	}
	if err := json.Unmarshal([]byte(resp.BodyString()), &parsed); err != nil || parsed.E != 0 {
		return fmt.Errorf("微服务 session 未建立（非 JSON 或 e != 0）")
	}
	return nil
}
