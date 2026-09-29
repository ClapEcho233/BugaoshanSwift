// Package guardian 守护引擎：每用户一个轮询协程（10min ticker + 随机相位 +
// 失败指数退避至 1h）、会话失效自动重建、低额滞回告警、连续失败/恢复通知。
package guardian

import (
	"context"
	"fmt"

	"github.com/sideshow/apns2"
	"github.com/sideshow/apns2/token"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

// Pusher 推送接口（生产 APNs / 测试与无凭据降级 LogPusher）
type Pusher interface {
	Push(ctx context.Context, deviceToken, title, body string) error
}

// LogPusher 无 APNs 配置时的降级实现：只记日志（守护逻辑照常可测）
type LogPusher struct {
	Log httpclient.Logger
}

func (p *LogPusher) Push(_ context.Context, deviceToken, title, body string) error {
	p.Log.Info("[push:log] to=%s 「%s」 %s", shortTok(deviceToken), title, body)
	return nil
}

func shortTok(tok string) string {
	if len(tok) > 8 {
		return tok[:8] + "…"
	}
	return tok
}

// APNSPusher token-based（p8）APNs 推送
type APNSPusher struct {
	client *apns2.Client
	topic  string
}

func NewAPNSPusher(keyPath, keyID, teamID, topic string, production bool) (*APNSPusher, error) {
	authKey, err := token.AuthKeyFromFile(keyPath)
	if err != nil {
		return nil, fmt.Errorf("APNs key 加载失败: %w", err)
	}
	t := &token.Token{AuthKey: authKey, KeyID: keyID, TeamID: teamID}
	client := apns2.NewTokenClient(t)
	if production {
		client = client.Production()
	}
	return &APNSPusher{client: client, topic: topic}, nil
}

func (p *APNSPusher) Push(ctx context.Context, deviceToken, title, body string) error {
	n := &apns2.Notification{
		DeviceToken: deviceToken,
		Topic:       p.topic,
		Payload: []byte(fmt.Sprintf(
			`{"aps":{"alert":{"title":%q,"body":%q},"sound":"default"}}`, title, body)),
	}
	res, err := p.client.PushWithContext(ctx, n)
	if err != nil {
		return err
	}
	if !res.Sent() {
		return fmt.Errorf("APNs 拒绝: %d %s", res.StatusCode, res.Reason)
	}
	return nil
}

// Fanout 多设备广播
func Fanout(ctx context.Context, p Pusher, tokens []string, title, body string) {
	for _, tok := range tokens {
		if err := p.Push(ctx, tok, title, body); err != nil {
			continue // 单设备失败不影响其余
		}
	}
}
