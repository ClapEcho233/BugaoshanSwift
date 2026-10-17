// Package api HTTP API（v1，单用户模式）：
// 认证 = 部署时生成的配对令牌（GUARDIAN_TOKEN，App 端配置时填写），Bearer 恒值比对。
// 无注册/登录/多用户体系；端点：凭据、守护配置、样本、状态、设备、注销、健康。
package api

import (
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/config"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type Server struct {
	store   *store.Store
	engine  *guardian.Engine
	cfg     *config.Config
	mux     *http.ServeMux
	chingao *chingaoguard.Engine
}

func New(st *store.Store, engine *guardian.Engine, cfg *config.Config, chingao ...*chingaoguard.Engine) *Server {
	s := &Server{store: st, engine: engine, cfg: cfg, mux: http.NewServeMux()}
	if len(chingao) > 0 {
		s.chingao = chingao[0]
	}
	s.routes()
	return s
}

func (s *Server) Handler() http.Handler { return s.mux }

func (s *Server) routes() {
	s.mux.HandleFunc("GET /v1/health", s.handleHealth)

	authed := func(h http.HandlerFunc) http.HandlerFunc { return s.authMiddleware(h) }
	s.mux.HandleFunc("PUT /v1/watch", authed(s.handlePutWatch))
	s.mux.HandleFunc("PUT /v1/watch/credentials", authed(s.handlePutCredentials))
	s.mux.HandleFunc("GET /v1/samples", authed(s.handleGetSamples))
	s.mux.HandleFunc("GET /v1/status", authed(s.handleStatus))
	s.mux.HandleFunc("POST /v1/devices/apns", authed(s.handlePutAPNs))
	s.mux.HandleFunc("DELETE /v1/account", authed(s.handleDeleteAccount))
	s.chingaoRoutes()
}

// MARK: - 中间件

// authMiddleware 配对令牌恒值比对（常量时间，防时序侧信道）
func (s *Server) authMiddleware(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token := strings.TrimSpace(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "))
		if token == "" || token == r.Header.Get("Authorization") {
			writeError(w, http.StatusUnauthorized, "缺少 Bearer 令牌")
			return
		}
		if subtle.ConstantTimeCompare([]byte(token), []byte(s.cfg.Token)) != 1 {
			s.store.Audit(store.SingleUserID, "auth_rejected", clientIP(r))
			writeError(w, http.StatusUnauthorized, "令牌无效")
			return
		}
		next(w, r)
	}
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
		"version": "1.2.0-single-user",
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

func (s *Server) handlePutCredentials(w http.ResponseWriter, r *http.Request) {
	var req credentialsRequest
	if !decodeBody(w, r, &req) {
		return
	}
	if req.SCUUsername == "" || req.SCUPassword == "" {
		writeError(w, http.StatusBadRequest, "缺少统一认证账号/密码")
		return
	}
	env, err := cryptoutil.SealEnvelope([]byte(req.SCUPassword), s.cfg.KEK)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "加密失败")
		return
	}
	if err := s.store.PutCredentials(&store.Credentials{
		UserID: store.SingleUserID, SCUUsername: req.SCUUsername,
		EncDEK: env.EncDEK, EncPassword: env.Body,
	}); err != nil {
		writeError(w, http.StatusInternalServerError, "保存凭据失败")
		return
	}
	s.store.Audit(store.SingleUserID, "credentials_updated", req.SCUUsername)
	s.engine.Reload()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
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

type apnsRequest struct {
	Token string `json:"token"`
}

func (s *Server) handlePutAPNs(w http.ResponseWriter, r *http.Request) {
	var req apnsRequest
	if !decodeBody(w, r, &req) {
		return
	}
	if req.Token == "" {
		writeError(w, http.StatusBadRequest, "缺少 token")
		return
	}
	if err := s.store.PutDevice(req.Token); err != nil {
		writeError(w, http.StatusInternalServerError, "保存设备失败")
		return
	}
	s.store.Audit(store.SingleUserID, "device_bound", req.Token[:min(8, len(req.Token))]+"…")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleDeleteAccount(w http.ResponseWriter, r *http.Request) {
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
