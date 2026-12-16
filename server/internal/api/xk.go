package api

import (
	"errors"
	"net/http"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/xkguard"
)

// 抢课端点（App 选课页「在守护服务器上抢课」）：
//
//	GET    /v1/xk      队列、运行状态、最近一轮已选课程与最近 100 条日志
//	PUT    /v1/xk      整体上传队列、查询间隔与是否在抢（App 是队列的编辑方）
//	DELETE /v1/xk/log  清空日志
func (s *Server) xkRoutes() {
	register := func(pattern string, handler http.HandlerFunc) {
		s.mux.HandleFunc(pattern, s.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
			if s.xk == nil {
				writeError(w, http.StatusServiceUnavailable, "抢课服务尚未初始化")
				return
			}
			handler(w, r)
		}))
	}
	register("GET /v1/xk", s.handleXKStatus)
	register("PUT /v1/xk", s.handlePutXK)
	register("DELETE /v1/xk/log", s.handleClearXKLog)
}

// SetCourseSelect 接入抢课（未接入时 /v1/xk 返回 503）
func (s *Server) SetCourseSelect(engine *xkguard.Engine) { s.xk = engine }

func (s *Server) handleXKStatus(w http.ResponseWriter, r *http.Request) {
	status, err := s.xk.Status()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "读取抢课状态失败")
		return
	}
	writeJSON(w, http.StatusOK, status)
}

func (s *Server) handlePutXK(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Targets  []xkguard.Target `json:"targets"`
		Interval float64          `json:"interval"`
		Running  bool             `json:"running"`
	}
	req.Interval = xkguard.DefaultInterval
	if !decodeStrict(w, r, &req, 256<<10) {
		return
	}
	if err := s.xk.Update(req.Targets, req.Interval, req.Running); err != nil {
		if errors.Is(err, xkguard.ErrInvalid) {
			writeError(w, http.StatusBadRequest, errorText(err))
			return
		}
		writeError(w, http.StatusInternalServerError, "保存抢课队列失败")
		return
	}
	s.handleXKStatus(w, r)
}

func (s *Server) handleClearXKLog(w http.ResponseWriter, r *http.Request) {
	if err := s.xk.ClearLog(); err != nil {
		writeError(w, http.StatusInternalServerError, "清空日志失败")
		return
	}
	s.handleXKStatus(w, r)
}
