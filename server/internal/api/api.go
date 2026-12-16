// Package api HTTP API（v1，单用户模式）：
// 初次验证配置学号与统一认证密码，ECDH 协商设备密钥；业务接口使用协商凭证。
// 无注册/登录/多用户体系；端点：凭据、守护配置、样本、状态、设备、通知（Bark）、抢课、注销、健康。
package api

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/config"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/courseguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qeguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/xkguard"
)

// Version 服务端版本，/v1/health 原样返回。构建镜像时由 -ldflags "-X …/internal/api.Version=…" 注入
// （见 Dockerfile 的 VERSION 构建参数）；本机 go run / go test 时为 dev。
var Version = "dev"

type Server struct {
	store           *store.Store
	engine          *guardian.Engine
	cfg             *config.Config
	mux             *http.ServeMux
	chingao         *chingaoguard.Engine
	notify          *notify.Hub
	courses         *courseguard.Engine
	qe              *qeguard.Engine
	xk              *xkguard.Engine
	authGate        chan struct{}
	lastAuthAttempt time.Time
	// 握手验证连续失败计数与退避截止时刻（见 auth.go authBackoff；只在持有 authGate 时读写）
	authFailures      int
	authBlockedUntil  time.Time
	now               func() time.Time
	verifyCredentials func(context.Context, string, string) error
}

func New(st *store.Store, engine *guardian.Engine, cfg *config.Config, chingao ...*chingaoguard.Engine) *Server {
	s := &Server{store: st, engine: engine, cfg: cfg, mux: http.NewServeMux()}
	if len(chingao) > 0 {
		s.chingao = chingao[0]
	}
	s.authGate = make(chan struct{}, 1)
	s.now = time.Now
	s.verifyCredentials = productionVerifier(cfg.OCRURL)
	s.routes()
	return s
}

func (s *Server) Handler() http.Handler { return s.mux }

// SetNotify 接入通知中心、上课提醒与综测提醒（未接入时 /v1/notify/* 返回 503）
func (s *Server) SetNotify(hub *notify.Hub, courses *courseguard.Engine, qe *qeguard.Engine) {
	s.notify, s.courses, s.qe = hub, courses, qe
}

func (s *Server) routes() {
	s.mux.HandleFunc("GET /v1/health", s.handleHealth)
	s.mux.HandleFunc("POST /v1/auth/check", s.handleCheckStudent)
	s.mux.HandleFunc("POST /v1/auth/connect", s.handleConnect)

	authed := func(h http.HandlerFunc) http.HandlerFunc { return s.authMiddleware(h) }
	s.mux.HandleFunc("GET /v1/auth/sessions", authed(s.handleListSessions))
	s.mux.HandleFunc("DELETE /v1/auth/sessions/{deviceID}", authed(s.handleDeleteSession))
	s.mux.HandleFunc("PUT /v1/watch", authed(s.handlePutWatch))
	s.mux.HandleFunc("GET /v1/samples", authed(s.handleGetSamples))
	s.mux.HandleFunc("GET /v1/status", authed(s.handleStatus))
	s.mux.HandleFunc("DELETE /v1/account", authed(s.handleDeleteAccount))
	s.chingaoRoutes()
	s.notifyRoutes()
	s.xkRoutes()
}

// MARK: - 中间件

// authMiddleware 仅接受已验证并协商的设备密钥；按配置学号绑定，过期/吊销即拒绝。
func (s *Server) authMiddleware(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !s.authorized(r) {
			s.store.Audit(store.SingleUserID, "auth_rejected", clientIP(r))
			writeError(w, http.StatusUnauthorized, "连接凭证无效或已过期")
			return
		}
		next(w, r)
	}
}

func (s *Server) authorized(r *http.Request) bool {
	credential, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		return false
	}
	key, err := base64.RawURLEncoding.Strict().DecodeString(credential)
	return err == nil && len(key) == 32 && s.cfg.StudentID != "" &&
		s.store.HasGuardianSession(cryptoutil.HashCredential(credential), s.cfg.StudentID)
}

func clientIP(r *http.Request) string {
	ip := r.RemoteAddr
	if fwd := r.Header.Get("X-Forwarded-For"); fwd != "" {
		ip = strings.TrimSpace(strings.Split(fwd, ",")[0])
	}
	return ip
}

// MARK: - 公开端点

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":      true,
		"time":    time.Now().UnixMilli(),
		"version": Version,
	})
}

// MARK: - 守护配置

type watchRequest struct {
	CusNo         string  `json:"cus_no"`
	CusName       string  `json:"cus_name"`
	SchoolCode    string  `json:"school_code"`
	SchoolName    string  `json:"school_name"`
	RegCode       string  `json:"reg_code"`
	RegName       string  `json:"reg_name"`
	UnitCode      string  `json:"unit_code"`
	UnitName      string  `json:"unit_name"`
	RoomNo        string  `json:"room_no"`
	Types         []int   `json:"types"`
	ThresholdYuan float64 `json:"threshold_yuan"`
}

func (s *Server) handlePutWatch(w http.ResponseWriter, r *http.Request) {
	var req watchRequest
	if !decodeBody(w, r, &req) {
		return
	}
	if req.CusNo == "" || req.CusName == "" {
		writeError(w, http.StatusBadRequest, "缺少 cus_no / cus_name")
		return
	}
	if len(req.Types) == 0 {
		req.Types = []int{1, 2}
	}
	if req.ThresholdYuan <= 0 {
		req.ThresholdYuan = 20
	}
	types, _ := json.Marshal(req.Types)
	watch := &store.Watch{
		UserID: store.SingleUserID, CusNo: req.CusNo, CusName: req.CusName,
		SchoolCode: req.SchoolCode, SchoolName: req.SchoolName,
		RegCode: req.RegCode, RegName: req.RegName,
		UnitCode: req.UnitCode, UnitName: req.UnitName,
		RoomNo: req.RoomNo,
		// room_key 规则与 App RoomBinding.roomKey 一致（下划线分隔，仅房间属性）
		RoomKey:       strings.Join([]string{req.SchoolCode, req.RegCode, req.UnitCode, req.RoomNo}, "_"),
		Types:         string(types),
		ThresholdYuan: req.ThresholdYuan,
	}
	if err := s.store.PutWatch(watch); err != nil {
		writeError(w, http.StatusInternalServerError, "保存守护配置失败")
		return
	}
	s.store.Audit(store.SingleUserID, "watch_updated",
		fmt.Sprintf("room=%s threshold=%.0f", watch.RoomKey, watch.ThresholdYuan))
	s.engine.Reload()
	s.engine.ForcePoll(store.SingleUserID) // 新绑定立即查一次，不等相位
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

type credentialsRequest struct {
	SCUUsername string `json:"scu_username"`
	SCUPassword string `json:"scu_password"`
}

// MARK: - 样本与状态

func (s *Server) handleGetSamples(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	var typ int
	var since int64
	fmt.Sscanf(q.Get("type"), "%d", &typ)
	fmt.Sscanf(q.Get("since"), "%d", &since)
	if typ == 0 {
		writeError(w, http.StatusBadRequest, "缺少 type 参数")
		return
	}
	samples, err := s.store.GetSamples(typ, since, 5000)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "读取样本失败")
		return
	}
	out := make([]map[string]any, 0, len(samples))
	for _, sm := range samples {
		out = append(out, map[string]any{
			"room_key": sm.RoomKey, "type": sm.Type, "ts": sm.Ts,
			"balance": sm.Balance, "price": sm.Price,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"samples":     out,
		"server_time": time.Now().UnixMilli(),
	})
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.engine.Status(store.SingleUserID))
}

func (s *Server) handleDeleteAccount(w http.ResponseWriter, r *http.Request) {
	select {
	case s.authGate <- struct{}{}:
		defer func() { <-s.authGate }()
	case <-r.Context().Done():
		return
	}
	if !s.authorized(r) {
		writeError(w, 401, "连接凭证无效或已过期")
		return
	}
	clear := s.store.ClearAccount
	if s.chingao != nil {
		clear = func() error { return s.chingao.Clear(true) }
	}
	if err := clear(); err != nil {
		writeError(w, http.StatusInternalServerError, "删除失败")
		return
	}
	s.store.Audit(store.SingleUserID, "account_cleared", "")
	s.engine.Reload()
	if s.qe != nil {
		s.qe.Reset() // 丢弃缓存的综测登录态，凭据已删除
	}
	if s.xk != nil {
		s.xk.Reset() // 抢课队列与日志已随数据清空；丢弃教务登录态与运行状态
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// MARK: - 工具

func decodeBody(w http.ResponseWriter, r *http.Request, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	if err := json.NewDecoder(r.Body).Decode(v); err != nil {
		writeError(w, http.StatusBadRequest, "请求体解析失败: "+err.Error())
		return false
	}
	return true
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]any{"error": msg})
}
