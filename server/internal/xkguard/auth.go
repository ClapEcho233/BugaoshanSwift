package xkguard

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

// SCUAuthenticator 生产实现：解密握手时保存的统一认证密码登录（必要时 OCR 识别验证码）→
// 建立 SSO 会话 → 教务 SSO 中继。教务会话失效时先用缓存的统一认证会话重新中继，失败再完整登录，
// 尽量少登录统一认证（与 qeguard.SCUAuthenticator 同一思路）。教务夜里只对校园网开放，服务器在校外会整夜连不上：
// 要登录前先看教务连不连得上，连不上就直接报错；登录成功而中继断线时留着统一认证会话，恢复后只重新中继
type SCUAuthenticator struct {
	mu     sync.Mutex
	store  *store.Store
	kek    []byte
	ocrURL string
	log    httpclient.Logger

	shared *httpclient.CookieClient
	access string
	ready  bool
}

func NewSCUAuthenticator(st *store.Store, kek []byte, ocrURL string, log httpclient.Logger) *SCUAuthenticator {
	return &SCUAuthenticator{store: st, kek: kek, ocrURL: ocrURL, log: log}
}

func (a *SCUAuthenticator) Client(ctx context.Context, fresh bool) (*httpclient.CookieClient, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if !fresh && a.ready {
		return a.shared, nil
	}
	a.ready = false
	if err := zhjw.CheckReachable(ctx); err != nil {
		return nil, err
	}
	if a.shared != nil {
		err := zhjw.Relay(a.shared, a.access)
		if err == nil {
			a.ready = true
			return a.shared, nil
		}
		if errors.Is(err, zhjw.ErrUnreachable) {
			return nil, err
		}
		a.shared, a.access = nil, ""
	}
	creds, err := a.store.GetCredentials()
	if errors.Is(err, store.ErrNotFound) {
		return nil, errors.New("守护服务器尚未保存统一认证凭据，请在 App 中重新连接")
	}
	if err != nil {
		return nil, err
	}
	password, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: creds.EncDEK, Body: creds.EncPassword}, a.kek)
	if err != nil {
		return nil, fmt.Errorf("凭据解密失败: %w", err)
	}
	client := scu.New(ocr.NewSidecar(a.ocrURL).Recognize, a.log)
	access, err := client.Login(ctx, creds.SCUUsername, string(password), 3)
	clear(password)
	if err != nil {
		return nil, err
	}
	shared, err := client.BindSession(ctx, access)
	if err != nil {
		return nil, err
	}
	a.shared, a.access = shared, access
	if err := zhjw.Relay(shared, access); err != nil {
		return nil, err
	}
	a.ready = true
	a.log.Info("抢课：已登录教务")
	return shared, nil
}

func (a *SCUAuthenticator) Reset() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.shared, a.access, a.ready = nil, "", false
}
