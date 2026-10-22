package qeguard

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qe"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// SCUAuthenticator 生产实现：解密握手时保存的统一认证密码登录（必要时 OCR 识别验证码）→
// 建立 SSO 会话 → 换综测 token。token 过期时先用缓存的统一认证会话重换，失败再完整登录，
// 尽量少登录统一认证
type SCUAuthenticator struct {
	mu     sync.Mutex
	store  *store.Store
	kek    []byte
	ocrURL string
	log    httpclient.Logger

	shared *httpclient.CookieClient
	access string
	token  string
}

func NewSCUAuthenticator(st *store.Store, kek []byte, ocrURL string, log httpclient.Logger) *SCUAuthenticator {
	return &SCUAuthenticator{store: st, kek: kek, ocrURL: ocrURL, log: log}
}

func (a *SCUAuthenticator) Token(ctx context.Context, fresh bool) (string, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if !fresh && a.token != "" {
		return a.token, nil
	}
	a.token = ""
	if a.shared != nil {
		if token, err := qe.SSO(a.shared, a.access); err == nil {
			a.token = token
			return token, nil
		}
		a.shared, a.access = nil, ""
	}
	creds, err := a.store.GetCredentials()
	if errors.Is(err, store.ErrNotFound) {
		return "", errors.New("守护服务器尚未保存统一认证凭据，请在 App 中重新连接")
	}
	if err != nil {
		return "", err
	}
	password, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: creds.EncDEK, Body: creds.EncPassword}, a.kek)
	if err != nil {
		return "", fmt.Errorf("凭据解密失败: %w", err)
	}
	client := scu.New(ocr.NewSidecar(a.ocrURL).Recognize, a.log)
	access, err := client.Login(ctx, creds.SCUUsername, string(password), 3)
	clear(password)
	if err != nil {
		return "", err
	}
	shared, err := client.BindSession(ctx, access)
	if err != nil {
		return "", err
	}
	token, err := qe.SSO(shared, access)
	if err != nil {
		return "", err
	}
	a.shared, a.access, a.token = shared, access, token
	a.log.Info("综测：已登录")
	return token, nil
}

func (a *SCUAuthenticator) Reset() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.shared, a.access, a.token = nil, "", ""
}
