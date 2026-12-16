package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/courseguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qeguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/xkguard"
)

// 通知端点（App「守护 → 通知」）：
//
//	GET  /v1/notify/settings   设置 + 投递/上课/综测状态
//	PUT  /v1/notify/settings   整体保存设置
//	POST /v1/notify/test       发送测试通知（body 可带待保存的 bark 配置；kind 指定某类提醒的示例）
//	PUT  /v1/notify/courses    上传当前课表的未来课程（整体替换）
//	POST /v1/notify/qe/refresh 尽快查询一次综测（App 报名成功后调用；不打乱定时查询的网格）
func (s *Server) notifyRoutes() {
	register := func(pattern string, handler http.HandlerFunc) {
		s.mux.HandleFunc(pattern, s.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
			if s.notify == nil || s.courses == nil || s.qe == nil {
				writeError(w, http.StatusServiceUnavailable, "通知服务尚未初始化")
				return
			}
			handler(w, r)
		}))
	}
	register("GET /v1/notify/settings", s.handleNotifyOverview)
	register("PUT /v1/notify/settings", s.handlePutNotifySettings)
	register("POST /v1/notify/test", s.handleNotifyTest)
	register("PUT /v1/notify/courses", s.handlePutCourses)
	register("POST /v1/notify/qe/refresh", s.handleQERefresh)
}

type notifyOverview struct {
	Settings notify.Settings             `json:"settings"`
	Delivery notify.Delivery             `json:"delivery"`
	Course   store.CourseReminderSummary `json:"course"`
	QE       qeguard.Status              `json:"qe"`
}

func (s *Server) overview() (notifyOverview, error) {
	course, err := s.courses.Summary()
	if err != nil {
		return notifyOverview{}, err
	}
	return notifyOverview{
		Settings: s.notify.Settings(), Delivery: s.notify.Delivery(),
		Course: course, QE: s.qe.Status(),
	}, nil
}

func (s *Server) handleNotifyOverview(w http.ResponseWriter, r *http.Request) {
	o, err := s.overview()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "读取通知状态失败")
		return
	}
	writeJSON(w, http.StatusOK, o)
}

// decodeStrict 设置与课程只接受已知字段：App 写错字段名时明确报错，而不是静默丢失
func decodeStrict(w http.ResponseWriter, r *http.Request, v any, limit int64) bool {
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil && !errors.Is(err, io.EOF) {
		writeError(w, http.StatusBadRequest, "请求 JSON 格式或字段无效")
		return false
	}
	return true
}

func (s *Server) handlePutNotifySettings(w http.ResponseWriter, r *http.Request) {
	// 在默认值上解码：App 未提交的字段保持默认
	settings := notify.DefaultSettings()
	if !decodeStrict(w, r, &settings, 64<<10) {
		return
	}
	if _, err := s.notify.SetSettings(settings); err != nil {
		if errors.Is(err, notify.ErrInvalid) {
			writeError(w, http.StatusBadRequest, errorText(err))
			return
		}
		writeError(w, http.StatusInternalServerError, "保存通知设置失败")
		return
	}
	s.qe.Kick() // 开关、查询间隔或自动报名变化后尽快按新设置查询
	s.handleNotifyOverview(w, r)
}

// TestKinds 开发者页可测试的推送（顺序即 App 列表顺序）
var TestKinds = []string{
	"generic", "electricity_low", "electricity_guard", "course",
	"qe_activity", "qe_apply", "qe_sign_open", "qe_sign_due", "chingao_started", "chingao_result", "chingao_review",
	"course_select_success", "course_select_attention",
}

// sampleMessage 各类推送的示例：调用各模块正式提醒的同一文案模板，标题标明是测试
func sampleMessage(kind string, now time.Time) (notify.Message, bool) {
	var m notify.Message
	switch kind {
	case "electricity_low":
		m = guardian.LowBalanceMessage("照明", 8.5, 20)
	case "electricity_guard":
		m = guardian.FailureMessage(3)
	case "course":
		m = courseguard.SampleMessage(now)
	case "qe_activity":
		m = qeguard.SampleActivityMessage(now)
	case "qe_apply":
		m = qeguard.SampleApplyMessage(now)
	case "qe_sign_open":
		m = qeguard.SampleSignMessage(now, false)
	case "qe_sign_due":
		m = qeguard.SampleSignMessage(now, true)
	case "chingao_started", "chingao_result", "chingao_review":
		var ok bool
		if m, ok = chingaoguard.SampleMessage(strings.TrimPrefix(kind, "chingao_"), now); !ok {
			return m, false
		}
	case "course_select_success", "course_select_attention":
		var ok bool
		if m, ok = xkguard.SampleMessage(strings.TrimPrefix(kind, "course_select_")); !ok {
			return m, false
		}
	default:
		return m, false
	}
	m.Title = "【测试】" + m.Title
	return m, true
}

func (s *Server) handleNotifyTest(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Bark *notify.BarkConfig `json:"bark"`
		// Kind 为空或 generic = 通用测试通知；其余为 TestKinds 中的某类提醒示例
		Kind string `json:"kind"`
	}
	if !decodeStrict(w, r, &req, 16<<10) {
		return
	}
	var err error
	if req.Kind == "" || req.Kind == "generic" {
		err = s.notify.Test(r.Context(), req.Bark)
	} else {
		m, ok := sampleMessage(req.Kind, time.Now())
		if !ok {
			writeError(w, http.StatusBadRequest, "未知的推送类型")
			return
		}
		err = s.notify.SendNow(r.Context(), req.Bark, m)
	}
	if err != nil {
		if errors.Is(err, notify.ErrInvalid) {
			writeError(w, http.StatusBadRequest, errorText(err))
			return
		}
		writeError(w, http.StatusBadGateway, "测试通知发送失败："+err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handlePutCourses(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ScheduleName string              `json:"schedule_name"`
		Entries      []courseguard.Entry `json:"entries"`
	}
	if !decodeStrict(w, r, &req, 2<<20) {
		return
	}
	n, err := s.courses.Replace(req.ScheduleName, req.Entries)
	if err != nil {
		if errors.Is(err, courseguard.ErrInvalid) {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeError(w, http.StatusInternalServerError, "保存课程失败")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "count": n})
}

func (s *Server) handleQERefresh(w http.ResponseWriter, r *http.Request) {
	s.qe.Kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// errorText 去掉 errors.Join 的哨兵前缀，只留给用户看的那一句
func errorText(err error) string {
	if joined, ok := err.(interface{ Unwrap() []error }); ok {
		parts := joined.Unwrap()
		return parts[len(parts)-1].Error()
	}
	return err.Error()
}
