package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

func (s *Server) chingaoRoutes() {
	register := func(pattern string, handler http.HandlerFunc) {
		s.mux.HandleFunc(pattern, s.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
			if s.chingao == nil {
				writeError(w, http.StatusServiceUnavailable, "创高守护尚未初始化")
				return
			}
			handler(w, r)
		}))
	}
	register("PUT /v1/chingao/credentials", s.handleChingaoCredentials)
	register("GET /v1/chingao/status", s.handleChingaoStatus)
	register("GET /v1/chingao/config", s.handleChingaoGetConfig)
	register("PUT /v1/chingao/config", s.handleChingaoPutConfig)
	register("POST /v1/chingao/routes", s.handleChingaoAddRoute)
	register("GET /v1/chingao/routes", s.handleChingaoListRoutes)
	register("GET /v1/chingao/routes/{id}", s.handleChingaoGetRoute)
	register("DELETE /v1/chingao/routes/{id}", s.handleChingaoDeleteRoute)
	register("POST /v1/chingao/runs", s.handleChingaoStart)
	register("GET /v1/chingao/runs", s.handleChingaoListRuns)
	register("GET /v1/chingao/runs/{id}", s.handleChingaoGetRun)
	register("POST /v1/chingao/runs/{id}/cancel", s.handleChingaoCancel)
	register("POST /v1/chingao/runs/{id}/reconcile", s.handleChingaoReconcile)
	for _, query := range []string{"fields", "records", "total", "detail"} {
		register("GET /v1/chingao/"+query, func(w http.ResponseWriter, r *http.Request) {
			raw, err := s.chingao.Query(r.Context(), query, r.URL.Query().Get("sport_id"), r.URL.Query().Get("term"))
			if chingaoError(w, err) {
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"data": raw})
		})
	}
	register("DELETE /v1/chingao/account", s.handleChingaoClear)
}

func chingaoError(w http.ResponseWriter, err error) bool {
	if err == nil {
		return false
	}
	status, message := http.StatusInternalServerError, "创高守护操作失败"
	switch {
	case errors.Is(err, chingaoguard.ErrValidation):
		status, message = http.StatusBadRequest, err.Error()
	case errors.Is(err, store.ErrConflict):
		status, message = http.StatusConflict, err.Error()
	case errors.Is(err, chingaoguard.ErrPending):
		status, message = http.StatusConflict, err.Error()
	case errors.Is(err, store.ErrNotFound):
		status, message = http.StatusNotFound, "创高凭据、配置、路线或任务不存在"
	case errors.Is(err, chingao.ErrAuth):
		status, message = http.StatusUnprocessableEntity, "创高账号或密码错误，或登录凭证已失效"
	default:
		var upstream *chingao.APIError
		if errors.As(err, &upstream) {
			status, message = http.StatusBadGateway, upstream.Error()
		}
	}
	writeError(w, status, message)
	return true
}

func decodeChingaoBody(w http.ResponseWriter, r *http.Request, value any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if err := d.Decode(value); err != nil {
		writeError(w, http.StatusBadRequest, "请求 JSON 格式或字段无效")
		return false
	}
	if err := d.Decode(new(any)); err != io.EOF {
		writeError(w, http.StatusBadRequest, "请求体只能包含一个 JSON 对象")
		return false
	}
	return true
}

func (s *Server) handleChingaoCredentials(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if !decodeChingaoBody(w, r, &req) {
		return
	}
	info, err := s.chingao.SetCredentials(r.Context(), req.Username, req.Password)
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, map[string]any{"info": info})
	}
}

func (s *Server) handleChingaoStatus(w http.ResponseWriter, r *http.Request) {
	status, err := s.chingao.Status()
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, status)
	}
}

func (s *Server) handleChingaoGetConfig(w http.ResponseWriter, r *http.Request) {
	c, err := s.chingao.Config()
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, c)
	}
}

func (s *Server) handleChingaoPutConfig(w http.ResponseWriter, r *http.Request) {
	var c chingaoguard.Config
	if !decodeChingaoBody(w, r, &c) {
		return
	}
	if !chingaoError(w, s.chingao.SetConfig(c)) {
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}
}

func (s *Server) handleChingaoAddRoute(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, chingao.MaxTrackFileBytes+(64<<10))
	if err := r.ParseMultipartForm(1 << 20); err != nil {
		if r.MultipartForm != nil {
			_ = r.MultipartForm.RemoveAll()
		}
		writeError(w, http.StatusBadRequest, "请上传不超过 8 MiB 的 KML 或 GPX 文件")
		return
	}
	defer r.MultipartForm.RemoveAll()
	file, header, err := r.FormFile("file")
	if err != nil {
		writeError(w, http.StatusBadRequest, "缺少 file 文件部件")
		return
	}
	defer file.Close()
	format := strings.TrimPrefix(strings.ToLower(filepath.Ext(header.Filename)), ".")
	system := r.FormValue("coordinate_system")
	if system == "" {
		system = "wgs84"
	}
	route, err := s.chingao.AddRoute(r.FormValue("name"), format, system, file)
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusCreated, route)
	}
}

func (s *Server) handleChingaoListRoutes(w http.ResponseWriter, r *http.Request) {
	routes, err := s.store.ListChingaoRoutes()
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, map[string]any{"routes": routes})
	}
}

func (s *Server) handleChingaoGetRoute(w http.ResponseWriter, r *http.Request) {
	route, err := s.store.GetChingaoRoute(r.PathValue("id"))
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, route)
	}
}

func (s *Server) handleChingaoDeleteRoute(w http.ResponseWriter, r *http.Request) {
	if !chingaoError(w, s.chingao.DeleteRoute(r.PathValue("id"))) {
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}
}

func publicRun(run *store.ChingaoRun) *store.ChingaoRun {
	if run == nil {
		return nil
	}
	copy := *run
	copy.Payload = nil
	copy.SensorPayload = nil
	return &copy
}

func (s *Server) handleChingaoStart(w http.ResponseWriter, r *http.Request) {
	run, err := s.chingao.Start(r.Context(), r.Header.Get("Idempotency-Key"))
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusAccepted, publicRun(run))
	}
}

func (s *Server) handleChingaoListRuns(w http.ResponseWriter, r *http.Request) {
	limit := 30
	if raw := r.URL.Query().Get("limit"); raw != "" {
		var err error
		limit, err = strconv.Atoi(raw)
		if err != nil || limit < 1 || limit > 100 {
			writeError(w, http.StatusBadRequest, "limit 必须为 1...100")
			return
		}
	}
	runs, err := s.store.ListChingaoRuns(limit)
	if chingaoError(w, err) {
		return
	}
	for i := range runs {
		runs[i].Payload = nil
		runs[i].SensorPayload = nil
	}
	writeJSON(w, http.StatusOK, map[string]any{"runs": runs})
}

func (s *Server) handleChingaoGetRun(w http.ResponseWriter, r *http.Request) {
	run, err := s.store.GetChingaoRun(r.PathValue("id"))
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, publicRun(run))
	}
}

func (s *Server) handleChingaoCancel(w http.ResponseWriter, r *http.Request) {
	run, err := s.chingao.Cancel(r.PathValue("id"))
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, publicRun(run))
	}
}

func (s *Server) handleChingaoReconcile(w http.ResponseWriter, r *http.Request) {
	run, err := s.chingao.Reconcile(r.Context(), r.PathValue("id"))
	if !chingaoError(w, err) {
		writeJSON(w, http.StatusOK, publicRun(run))
	}
}

func (s *Server) handleChingaoClear(w http.ResponseWriter, r *http.Request) {
	if !chingaoError(w, s.chingao.Clear(false)) {
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}
}
