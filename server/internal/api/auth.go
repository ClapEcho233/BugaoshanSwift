package api

import (
	"context"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"math"
	"net/http"
	"strconv"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

const (
	sessionKeyInfo  = "BugaoshanGuardian/session/v1"
	sessionLifetime = 90 * 24 * time.Hour

	// 握手里需要向统一认证验证密码的请求：两次之间至少隔 authMinInterval；
	// 连续被拒 authBackoffAfter 次后进入退避，从 authBackoffBase 起每多错一次翻倍、封顶 authBackoffMax。
	// 没有退避时知道服务器地址和学号的人每天能试约 1.7 万次密码，每次都以该学号真实登录统一认证
	// （服务器替他过验证码），既是猜密码的通道，也可能触发学校风控锁号；退避后稳态每小时 1 次。
	authMinInterval  = 5 * time.Second
	authBackoffAfter = 5
	authBackoffBase  = time.Minute
	authBackoffMax   = time.Hour
)

// authBackoff 连续失败 failures 次后，下一次验证前要等多久（未到阈值为 0）
func authBackoff(failures int) time.Duration {
	if failures < authBackoffAfter {
		return 0
	}
	wait := authBackoffBase
	for i := authBackoffAfter; i < failures && wait < authBackoffMax; i++ {
		wait *= 2
	}
	return min(wait, authBackoffMax)
}

// waitText 等待时长的中文说法（向上取整到分钟；不足一分钟写秒）
func waitText(wait time.Duration) string {
	if wait < time.Minute {
		return fmt.Sprintf("%d 秒", int(math.Ceil(wait.Seconds())))
	}
	return fmt.Sprintf("%d 分钟", int(math.Ceil(wait.Minutes())))
}

// 登录校验不记录上游原始响应、验证码或凭据。
type silentAuthLogger struct{}

func (silentAuthLogger) Debug(string, ...any) {}
func (silentAuthLogger) Info(string, ...any)  {}
func (silentAuthLogger) Warn(string, ...any)  {}
func (silentAuthLogger) Error(string, ...any) {}

func productionVerifier(ocrURL string) func(context.Context, string, string) error {
	return func(ctx context.Context, username, password string) error {
		_, err := scu.New(ocr.NewSidecar(ocrURL).Recognize, silentAuthLogger{}).Login(ctx, username, password, 3)
		return err
	}
}

// 公开端点只回答给定学号能否连接，不回显服务端配置的学号，也不发访问凭证。
func (s *Server) handleCheckStudent(w http.ResponseWriter, r *http.Request) {
	var req struct {
		StudentID string `json:"scu_username"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	if req.StudentID == "" || s.cfg.StudentID == "" || req.StudentID != s.cfg.StudentID {
		writeError(w, http.StatusForbidden, "当前登录学号与服务器配置不一致")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// 只有验证统一认证密码后才协商设备密钥；不能凭自报学号领取接口权限。
func (s *Server) handleConnect(w http.ResponseWriter, r *http.Request) {
	var req struct {
		credentialsRequest
		ClientPublicKey string `json:"client_public_key"`
		DeviceID        string `json:"device_id"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	if req.SCUUsername == "" || s.cfg.StudentID == "" || req.SCUUsername != s.cfg.StudentID {
		writeError(w, http.StatusForbidden, "当前登录学号与服务器配置不一致")
		return
	}
	if !validDeviceID(req.DeviceID) {
		writeError(w, http.StatusBadRequest, "缺少或无效的 device_id")
		return
	}
	if req.SCUPassword == "" {
		writeError(w, http.StatusBadRequest, "缺少统一认证密码")
		return
	}
	publicBytes, err := base64.StdEncoding.DecodeString(req.ClientPublicKey)
	if err != nil {
		writeError(w, http.StatusBadRequest, "协商公钥无效")
		return
	}
	publicKey, err := ecdh.P256().NewPublicKey(publicBytes)
	if err != nil {
		writeError(w, http.StatusBadRequest, "协商公钥无效")
		return
	}
	// 同学号多设备串行落库；相同且已验证的密码复用，不互相触发登录限流。
	// 队列等待也受请求超时/取消约束。
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	select {
	case s.authGate <- struct{}{}:
		defer func() { <-s.authGate }()
	case <-ctx.Done():
		writeError(w, http.StatusRequestTimeout, "连接验证已取消或超时")
		return
	}
	old, err := s.store.GetCredentials()
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusInternalServerError, "读取凭据失败")
		return
	}
	replace := true
	if old != nil && old.SCUUsername == req.SCUUsername {
		plain, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: old.EncDEK, Body: old.EncPassword}, s.cfg.KEK)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "读取凭据失败")
			return
		}
		replace = subtle.ConstantTimeCompare(plain, []byte(req.SCUPassword)) != 1
	}
	// 旧版上传的凭据不能直接充当身份验证，首次迁移仍需验证统一认证。
	// 已保存且未变的密码（上面比对通过、已有设备连接）不走这里，所以退避不影响已连接设备重连。
	if replace || !s.store.HasGuardianSessions(req.SCUUsername) {
		now := s.now()
		if wait := s.authBlockedUntil.Sub(now); wait > 0 {
			w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(wait.Seconds()))))
			writeError(w, http.StatusTooManyRequests, "密码验证连续失败次数过多，请 "+waitText(wait)+"后再试")
			return
		}
		if now.Sub(s.lastAuthAttempt) < authMinInterval {
			w.Header().Set("Retry-After", "5")
			writeError(w, http.StatusTooManyRequests, "连接验证过于频繁，请稍后重试")
			return
		}
		s.lastAuthAttempt = now
		if err := s.verifyCredentials(ctx, req.SCUUsername, req.SCUPassword); err != nil {
			var loginErr *scu.LoginError
			if errors.As(err, &loginErr) {
				// 只有统一认证明确拒绝才计数；网络/OCR 等故障不计（仍受最小间隔约束）
				s.authFailures++
				if wait := authBackoff(s.authFailures); wait > 0 {
					s.authBlockedUntil = s.now().Add(wait)
					s.store.Audit(store.SingleUserID, "auth_backoff", fmt.Sprintf("%s failures=%d wait=%s", clientIP(r), s.authFailures, wait))
				}
				s.store.Audit(store.SingleUserID, "auth_rejected", clientIP(r))
				writeError(w, http.StatusUnauthorized, "统一认证账号或密码验证失败")
			} else {
				s.store.Audit(store.SingleUserID, "auth_rejected", clientIP(r))
				writeError(w, http.StatusBadGateway, "暂时无法验证统一认证，请稍后重试")
			}
			return
		}
		s.authFailures = 0
		s.authBlockedUntil = time.Time{}
	}
	if ctx.Err() != nil {
		writeError(w, http.StatusRequestTimeout, "连接验证已取消或超时")
		return
	}
	privateKey, err := ecdh.P256().GenerateKey(rand.Reader)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "密钥协商失败")
		return
	}
	sharedSecret, err := privateKey.ECDH(publicKey)
	if err != nil {
		writeError(w, http.StatusBadRequest, "协商公钥无效")
		return
	}
	key, err := hkdf.Key(sha256.New, sharedSecret, []byte(req.SCUUsername), sessionKeyInfo, 32)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "密钥协商失败")
		return
	}
	// Bearer 是双方各自从 ECDH/HKDF 算出的密钥，不通过握手响应传输。
	credential := base64.RawURLEncoding.EncodeToString(key)
	expiresAt := time.Now().Add(sessionLifetime).UnixMilli()
	envelope, err := cryptoutil.SealEnvelope([]byte(req.SCUPassword), s.cfg.KEK)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "加密失败")
		return
	}
	creds := &store.Credentials{SCUUsername: req.SCUUsername, EncDEK: envelope.EncDEK, EncPassword: envelope.Body}
	if err := s.store.ConnectGuardian(creds, req.DeviceID, cryptoutil.HashCredential(credential), expiresAt, replace); err != nil {
		writeError(w, http.StatusInternalServerError, "保存连接失败")
		return
	}
	s.store.Audit(store.SingleUserID, "session_connected", clientIP(r))
	if replace {
		s.engine.Reload()
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"server_public_key": base64.StdEncoding.EncodeToString(privateKey.PublicKey().Bytes()),
		"expires_at":        expiresAt,
	})
}

// 设备列表只含标识和有效期，不返回凭证摘要或密钥。
func (s *Server) handleListSessions(w http.ResponseWriter, r *http.Request) {
	sessions, err := s.store.GuardianSessions(s.cfg.StudentID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "读取设备连接失败")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"devices": sessions})
}

// 删除指定设备的连接，不影响同学号的其他设备及守护任务。
func (s *Server) handleDeleteSession(w http.ResponseWriter, r *http.Request) {
	select {
	case s.authGate <- struct{}{}:
		defer func() { <-s.authGate }()
	case <-r.Context().Done():
		return
	}
	if !s.authorized(r) {
		writeError(w, http.StatusUnauthorized, "连接凭证无效或已过期")
		return
	}
	if err := s.store.DeleteGuardianSession(s.cfg.StudentID, r.PathValue("deviceID")); err != nil {
		writeError(w, http.StatusInternalServerError, "吊销设备连接失败")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// 安装实例标识只允许可直接放入 URL 的字符，推荐客户端持久化 UUID。
func validDeviceID(value string) bool {
	if len(value) == 0 || len(value) > 128 {
		return false
	}
	for _, c := range value {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}
