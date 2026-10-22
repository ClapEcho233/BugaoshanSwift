package notify

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// Hub 生产通知中心：读服务器保存的设置，按类别开关过滤后异步投递到 Bark。
// 投递在独立协程里进行，调用方（各守护引擎多在持锁状态下）不会被 Bark 的网络请求阻塞。
type Hub struct {
	store  *store.Store
	sender Sender
	log    httpclient.Logger
	queue  chan job
	// retryDelays 投递失败后的重试间隔（测试缩短）
	retryDelays []time.Duration

	mu       sync.Mutex
	delivery Delivery
}

type job struct {
	cfg  BarkConfig
	push Push
}

// Delivery 最近一次投递结果（App 通知设置页显示「最近一次推送失败：…」）
type Delivery struct {
	LastSuccessAt int64  `json:"last_success_at"`
	LastFailureAt int64  `json:"last_failure_at"`
	LastError     string `json:"last_error"`
}

func NewHub(st *store.Store, sender Sender, log httpclient.Logger) *Hub {
	return &Hub{
		store: st, sender: sender, log: log,
		queue:       make(chan job, 64),
		retryDelays: []time.Duration{5 * time.Second, 30 * time.Second},
	}
}

// Settings 当前设置：每次读库（单行，开销可忽略），删除服务器数据后立即回到默认值
func (h *Hub) Settings() Settings {
	s := DefaultSettings()
	raw, err := h.store.GetNotifySettings()
	if err != nil {
		if !errors.Is(err, store.ErrNotFound) {
			h.log.Error("读取通知设置失败: %v", err)
		}
		return s
	}
	// 在默认值上解码：旧版本保存时没有的字段保持默认
	if err := json.Unmarshal(raw, &s); err != nil {
		h.log.Error("通知设置损坏，按默认值处理: %v", err)
		return DefaultSettings()
	}
	return s
}

// SetSettings 校验后整体保存
func (h *Hub) SetSettings(s Settings) (Settings, error) {
	if err := s.Normalize(); err != nil {
		return s, err
	}
	raw, err := json.Marshal(s)
	if err != nil {
		return s, err
	}
	if err := h.store.PutNotifySettings(raw); err != nil {
		return s, err
	}
	h.store.Audit(store.SingleUserID, "notify_settings_updated", "")
	return s, nil
}

// Notify 按类别开关过滤；Bark 未配置时只记日志。队列满时丢弃（单用户场景不会积压）
func (h *Hub) Notify(_ context.Context, m Message) {
	s := h.Settings()
	if !s.Enabled(m.Category) {
		h.log.Debug("[notify:%s 已关闭] 「%s」%s", m.Category, m.Title, m.Body)
		return
	}
	if !s.Bark.Configured() {
		h.log.Info("[notify:未配置 Bark] 「%s」%s", m.Title, m.Body)
		return
	}
	select {
	case h.queue <- job{cfg: s.Bark, push: render(m)}:
	default:
		h.log.Warn("通知队列已满，丢弃「%s」", m.Title)
	}
}

// Test 同步发送通用测试通知，cfg 为空时用已保存的配置（App 保存 Bark 配置前先用它验证 Key）
func (h *Hub) Test(ctx context.Context, cfg *BarkConfig) error {
	return h.SendNow(ctx, cfg, Message{
		Category: Test, Title: "不高山下", Body: "这是一条测试通知，守护提醒将以这种方式送达。",
	})
}

// SendNow 同步发送一条消息（开发者页的各类推送测试）：不看类别开关，分组、打断级别与跳转同正式提醒
func (h *Hub) SendNow(ctx context.Context, cfg *BarkConfig, m Message) error {
	var target BarkConfig
	if cfg != nil {
		target = *cfg
		if err := target.Normalize(); err != nil {
			return err
		}
	} else {
		target = h.Settings().Bark
	}
	if !target.Configured() {
		return invalid("尚未填写 Bark Device Key")
	}
	err := h.sender.Send(ctx, target, render(m))
	h.record(err)
	return err
}

// Run 投递协程（阻塞到 ctx 取消）
func (h *Hub) Run(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case j := <-h.queue:
			h.deliver(ctx, j)
		}
	}
}

func (h *Hub) deliver(ctx context.Context, j job) {
	var err error
	for attempt := 0; ; attempt++ {
		err = h.sender.Send(ctx, j.cfg, j.push)
		if err == nil || !Retryable(err) || attempt >= len(h.retryDelays) {
			break
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(h.retryDelays[attempt]):
		}
	}
	h.record(err)
	if err != nil {
		h.log.Warn("Bark 推送失败「%s」: %v", j.push.Title, err)
	}
}

func (h *Hub) record(err error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := time.Now().UnixMilli()
	if err == nil {
		h.delivery.LastSuccessAt = now
		h.delivery.LastError = ""
	} else {
		h.delivery.LastFailureAt = now
		h.delivery.LastError = err.Error()
	}
}

func (h *Hub) Delivery() Delivery {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.delivery
}

func render(m Message) Push {
	st := styles[m.Category]
	return Push{Title: m.Title, Body: m.Body, Group: st.group, Level: st.level, URL: st.url}
}
