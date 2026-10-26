package chingaoguard

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type quietLog struct{}

func (quietLog) Debug(string, ...any) {}
func (quietLog) Info(string, ...any)  {}
func (quietLog) Warn(string, ...any)  {}
func (quietLog) Error(string, ...any) {}

const sampleSecret = "AAAANCo3DrRla1lc58i3u3zDDGii9ooYgLezmZEI6ls+W72s/SnGjlk+fxqTRBJk9Pz8cw=="
const routeXML = `<gpx><trk><trkseg><trkpt lat="30.55" lon="104"/><trkpt lat="30.55" lon="104.002"/><trkpt lat="30.552" lon="104.002"/><trkpt lat="30.552" lon="104"/><trkpt lat="30.55" lon="104"/></trkseg></trk></gpx>`

type fakeClient struct {
	saveResult                              json.RawMessage
	sensorPayloads                          []string
	prejudgePayload, savePayload            json.RawMessage
	expectedSensorSamples                   int
	field                                   *chingao.Field
	*chingao.Client                         // 未覆写的接口在本组测试中不调用
	now                                     func() time.Time
	logins, fieldCalls, ids, saves, sensors int
	judgment, records                       json.RawMessage
	saveError, loginError, sensorError      error
	fieldError, idError                     error
	allowed, randomPoints, authOnce         bool
	timeAuthOnce, prejudgeAuthOnce          bool
	timeChecks, prejudges                   int
	idAccount, prejudgeAccount, saveAccount *chingao.Account
	panicSave, panicPrejudge                bool
	xh                                      string
	recordCalls                             int
	recordsError                            error
}

func (f *fakeClient) Login(_ context.Context, _, password string) (*chingao.Account, error) {
	f.logins++
	if f.loginError != nil {
		return nil, f.loginError
	}
	xh := f.xh
	if xh == "" {
		xh = "student"
	}
	return &chingao.Account{Token: fmt.Sprintf("p0.p1.p2.%s.%d", sampleSecret, f.now().Add(time.Hour).UnixMilli()), Info: chingao.UserInfo{UID: "123", XH: xh, Name: "测试", Gender: "1"}}, nil
}

func (f *fakeClient) Fields(context.Context, *chingao.Account) ([]chingao.Field, error) {
	f.fieldCalls++
	if f.authOnce {
		f.authOnce = false
		return nil, chingao.ErrAuth
	}
	if f.fieldError != nil {
		return nil, f.fieldError
	}
	if f.field != nil {
		return []chingao.Field{*f.field}, nil
	}
	return []chingao.Field{{ID: 27, SportType: 2, Name: "测试运动场", MinDistanceKM: 0.1, MinMinutes: 2, MinSpeedKMH: 1, MaxSpeedKMH: 17, RandomWaypoints: f.randomPoints}}, nil
}

func (f *fakeClient) InSportTime(context.Context, *chingao.Account, int) (bool, error) {
	f.timeChecks++
	if f.timeAuthOnce {
		f.timeAuthOnce = false
		return false, chingao.ErrAuth
	}
	return f.allowed, nil
}

func (f *fakeClient) SportsID(_ context.Context, account *chingao.Account) (string, error) {
	f.ids++
	f.idAccount = account
	return fmt.Sprintf("remote-%d", f.ids), f.idError
}

func (f *fakeClient) Prejudge(_ context.Context, account *chingao.Account, payload json.RawMessage) (json.RawMessage, error) {
	f.prejudges++
	f.prejudgeAccount = account
	f.prejudgePayload = append(json.RawMessage(nil), payload...)
	if f.prejudgeAuthOnce {
		f.prejudgeAuthOnce = false
		return nil, chingao.ErrAuth
	}
	if f.panicPrejudge {
		panic("模拟预判内部异常")
	}
	return f.judgment, nil
}

func (f *fakeClient) Issue(context.Context, *chingao.Account) error { return nil }

func (f *fakeClient) DeviceID() string { return "ffffffff-cce7-2bea-cce7-2bea00000000" }

func (f *fakeClient) Save(_ context.Context, account *chingao.Account, payload json.RawMessage, _ string) (json.RawMessage, error) {
	f.saveAccount = account
	f.savePayload = append(json.RawMessage(nil), payload...)
	f.saves++
	if f.panicSave {
		panic("模拟保存内部异常")
	}
	if f.saveError != nil {
		return nil, f.saveError
	}
	if len(f.saveResult) > 0 {
		return f.saveResult, nil
	}
	return json.RawMessage(`{"sportId":"remote-1","isValid":"1","checkStatus":"0"}`), nil
}

func (f *fakeClient) UploadSensor(_ context.Context, _ *chingao.Account, _ string, raw []byte) (string, error) {
	f.sensors++
	f.sensorPayloads = append(f.sensorPayloads, string(raw))
	var samples []float64
	if json.Unmarshal(raw, &samples) != nil {
		return "", errors.New("传感器样本不是合法数组")
	}
	// 样本数 = activeTime×10（含按停延迟）；默认只做范围检查，关心精确计数的测试自行设置。
	expected := f.expectedSensorSamples
	if expected > 0 && len(samples) != expected || expected <= 0 && (len(samples) < 1200 || len(samples) > 1500) {
		return "", errors.New("传感器样本数不符合本次实际运动时长")
	}
	return "zip", f.sensorError
}

func (f *fakeClient) Records(context.Context, *chingao.Account) (json.RawMessage, error) {
	f.recordCalls++
	if f.recordsError != nil {
		return nil, f.recordsError
	}
	return f.records, nil
}

func setup(t *testing.T) (*Engine, *fakeClient, *time.Time, Config) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "chingao.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	now := time.Date(2026, 10, 16, 19, 30, 0, 0, beijing)
	f := &fakeClient{now: func() time.Time { return now }, allowed: true, judgment: json.RawMessage(`[{"isvalid":"1"}]`), records: json.RawMessage(`[{"sportId":"remote-1","isValid":1,"checkStatus":"0"}]`)}
	e := New(st, f, make([]byte, 32), quietLog{}, nil)
	e.now = f.now
	// 此场地要求至少两分钟，目标里程更早达到；状态机测试因此仍使用两分钟。
	e.chooseDistance = func(field chingao.Field, _ float64) (float64, error) { return field.MinDistanceKM*1000 + 30, nil }
	if _, err = e.SetCredentials(context.Background(), "student", "test-password"); err != nil {
		t.Fatal(err)
	}
	route, err := e.AddRoute("测试路线", "gpx", "gcj02", strings.NewReader(routeXML))
	if err != nil {
		t.Fatal(err)
	}
	c := Config{RouteID: route.ID, FieldID: 27, Options: chingao.Options{SpeedKMH: 10, Cadence: 170, DurationSeconds: 120}}
	if err = e.SetConfig(c); err != nil {
		t.Fatal(err)
	}
	return e, f, &now, c
}

func mustState(t *testing.T, e *Engine, id, state string) *store.ChingaoRun {
	t.Helper()
	run, err := e.store.GetChingaoRun(id)
	if err != nil || run.State != state {
		t.Fatalf("任务应为 %s，实际 %+v / %v", state, run, err)
	}
	return run
}

func TestManualLifecycleAndIdempotency(t *testing.T) {
	e, f, now, _ := setup(t)
	ctx := context.Background()
	c, _ := e.Config()
	if c.Schedule.Enabled {
		t.Fatal("默认定时必须关闭")
	}
	cred, _ := e.store.GetChingaoCredentials()
	plain, err := cryptoutil.OpenEnvelope(&cryptoutil.Envelope{EncDEK: cred.EncDEK, Body: cred.Body}, e.kek)
	if err != nil || string(plain) != "test-password" || strings.Contains(string(cred.Body), "test-password") {
		t.Fatalf("凭据未正确加密: %v", err)
	}
	run, err := e.Start(ctx, "request-1")
	if err != nil || run.State != "running" {
		t.Fatalf("启动失败: %+v %v", run, err)
	}
	duplicate, err := e.Start(ctx, "request-1")
	if err != nil || duplicate.ID != run.ID || f.ids != 1 {
		t.Fatal("同键重试不应新建运动")
	}
	if _, err := e.Start(ctx, "request-2"); !errors.Is(err, store.ErrConflict) {
		t.Fatalf("并行任务应拒绝: %v", err)
	}
	if _, err := e.SetCredentials(ctx, "student", "new-password"); !errors.Is(err, store.ErrConflict) {
		t.Fatalf("运动中不能切换凭据: %v", err)
	}
	status, err := e.Status()
	if err != nil || status.ActiveRun == nil || len(status.ActiveRun.Payload) != 0 {
		t.Fatal("状态应显示任务且隐藏上传载荷")
	}
	*now = now.Add(119 * time.Second)
	if err := e.tick(ctx); err != nil || f.saves != 0 {
		t.Fatal("未到结束时刻不能提交")
	}
	// 结束时刻含首定位延迟与按停延迟（0.5~2.4s），直接对齐任务实际 EndAt。
	*now = time.UnixMilli(run.EndAt)
	if err := e.tick(ctx); err != nil {
		t.Fatal(err)
	}
	finished := mustState(t, e, run.ID, "completed")
	if string(f.prejudgePayload) != string(finished.Payload) || string(f.savePayload) != string(finished.Payload) {
		t.Fatal("预判与保存必须使用启动时持久化的同一份载荷")
	}
	if f.saves != 1 || f.sensors != 1 || finished.SensorState != "zip" || !strings.Contains(string(finished.Result), `"checkStatus":"0"`) {
		t.Fatalf("未完成保存、传感器上传和入库确认: %+v", finished)
	}
	if err := e.tick(ctx); err != nil || f.saves != 1 {
		t.Fatal("完成后不能再次提交")
	}
}

func TestDistanceTargetSelectedOnceAndAllOutputsFollowActualEnd(t *testing.T) {
	e, f, now, config := setup(t)
	f.field = &chingao.Field{ID: 27, SportType: 2, Name: "测试场地", MinDistanceKM: 3, MinSpeedKMH: 1, MaxSpeedKMH: 17}
	config.Options.SpeedKMH = 11.5
	config.Options.DurationSeconds = 1200
	if err := e.SetConfig(config); err != nil {
		t.Fatal(err)
	}
	selections := 0
	e.chooseDistance = func(chingao.Field, float64) (float64, error) { selections++; return 3034, nil }
	run, err := e.Start(context.Background(), "distance-stop")
	if err != nil || run.State != "running" {
		t.Fatalf("启动失败: %+v / %v", run, err)
	}
	duplicate, err := e.Start(context.Background(), "distance-stop")
	if err != nil || duplicate.ID != run.ID || selections != 1 {
		t.Fatal("同一任务不能重新选择目标里程")
	}
	actualSeconds := int(math.Round(float64(run.EndAt-run.BeginAt) / 1000))
	if actualSeconds >= 1200 || actualSeconds < 900 {
		t.Fatalf("距离驱动时长异常: %d", actualSeconds)
	}
	f.expectedSensorSamples = actualSeconds * 10
	var payload struct {
		ActiveTime string `json:"activeTime"`
		Coordinate []struct {
			Time  int64   `json:"t"`
			Total float64 `json:"da"`
		} `json:"coordinate"`
	}
	if err := json.Unmarshal(run.Payload, &payload); err != nil {
		t.Fatal(err)
	}
	last := len(payload.Coordinate) - 1
	wantTime := fmt.Sprintf("%02d:%02d:%02d", actualSeconds/3600, actualSeconds/60%60, actualSeconds%60)
	// activeTime 覆盖首定位→按停的墙上时长；末点时刻早于 EndAt 不超过 2.5 秒（按停延迟）。
	lastGap := run.EndAt - payload.Coordinate[last].Time
	if payload.ActiveTime != wantTime || lastGap <= 0 || lastGap > 2500 {
		t.Fatalf("载荷与结束时刻不吻合: activeTime=%s lastGap=%dms", payload.ActiveTime, lastGap)
	}
	// 墙上时长 = 名义时长 + 首定位延迟 + 按停延迟 + 偶发回调丢失（每次 +2s）。
	if nominal := last * 2; actualSeconds < nominal || actualSeconds-nominal > 16 {
		t.Fatalf("名义采样时长 %ds 与墙上时长 %ds 偏差过大", nominal, actualSeconds)
	}
	if payload.Coordinate[last].Total < 3034 || payload.Coordinate[last-1].Total >= 3034 {
		t.Fatal("应在首次跨过目标里程的采样点停止")
	}
	var inputs struct {
		Max     int             `json:"max_duration_seconds"`
		Target  float64         `json:"target_distance_meters"`
		Options chingao.Options `json:"options"`
	}
	var nominal struct {
		Coordinate []json.RawMessage `json:"coordinate"`
	}
	if err := json.Unmarshal(run.Payload, &nominal); err != nil {
		t.Fatal(err)
	}
	if json.Unmarshal(run.Diagnostics.Inputs, &inputs) != nil || inputs.Max != 1200 || inputs.Target != 3034 || inputs.Options.DurationSeconds != (len(nominal.Coordinate)-1)*2 {
		t.Fatal("诊断应保存上限、目标距离和名义采样时长")
	}
	restarted := New(e.store, f, e.kek, quietLog{}, nil)
	restarted.now = e.now
	restarted.chooseDistance = func(chingao.Field, float64) (float64, error) { t.Fatal("重启不应重选目标"); return 0, nil }
	*now = time.UnixMilli(run.EndAt - 1000)
	if err := restarted.tick(context.Background()); err != nil || f.saves != 0 {
		t.Fatal("实际结束前不能提交")
	}
	*now = time.UnixMilli(run.EndAt)
	if err := restarted.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	finished := mustState(t, restarted, run.ID, "completed")
	if finished.SensorState != "zip" || len(f.sensorPayloads) != 1 {
		t.Fatal("传感器样本数应跟随实际时长")
	}
}

func TestRunInputsSurviveConfigChanges(t *testing.T) {
	e, _, now, config := setup(t)
	run, err := e.Start(context.Background(), "input-snapshot")
	if err != nil {
		t.Fatal(err)
	}
	config.Options.SpeedKMH = 12
	if err := e.SetConfig(config); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	finished := mustState(t, e, run.ID, "completed")
	var inputs struct {
		Options     chingao.Options `json:"options"`
		Field       chingao.Field   `json:"field"`
		RoutePoints int             `json:"route_points"`
		RouteSHA256 string          `json:"route_sha256"`
	}
	if finished.Diagnostics == nil || json.Unmarshal(finished.Diagnostics.Inputs, &inputs) != nil {
		t.Fatal("应保留本次配置与场地快照")
	}
	if inputs.Options.SpeedKMH != 10 || inputs.Options.CoordinateSystem != "gcj02" || inputs.Field.ID != 27 || inputs.RoutePoints != 5 || len(inputs.RouteSHA256) != 64 {
		t.Fatalf("运行输入被后续配置覆盖或丢失: %+v", inputs)
	}
}

func TestCancelAndConcurrentStarts(t *testing.T) {
	e, f, now, _ := setup(t)
	var wg sync.WaitGroup
	ids := make(chan string, 8)
	for range 8 {
		wg.Go(func() {
			run, err := e.Start(context.Background(), "same-key")
			if err != nil {
				t.Error(err)
				return
			}
			ids <- run.ID
		})
	}
	wg.Wait()
	close(ids)
	id := ""
	for current := range ids {
		if id != "" && current != id {
			t.Fatal("并发幂等请求创建了多个任务")
		}
		id = current
	}
	if f.ids != 1 {
		t.Fatalf("远端 ID 申请次数 %d", f.ids)
	}
	if _, err := e.Cancel(id); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil || f.saves != 0 {
		t.Fatal("取消后不能保存")
	}
	mustState(t, e, id, "cancelled")
}

func TestPreflightAndJudgmentFailures(t *testing.T) {
	for _, test := range []string{"outside-time", "random-points", "bad-route", "rejected", "empty-checks", "invalid-checks"} {
		t.Run(test, func(t *testing.T) {
			e, f, now, c := setup(t)
			switch test {
			case "outside-time":
				f.allowed = false
			case "random-points":
				f.randomPoints = true
			case "bad-route":
				c.Options.DurationSeconds = 2
				if err := e.SetConfig(c); err != nil {
					t.Fatal(err)
				}
			case "rejected":
				f.judgment = json.RawMessage(`[{"isvalid":-1}]`)
			case "empty-checks":
				f.judgment = json.RawMessage(`[]`)
			case "invalid-checks":
				f.judgment = json.RawMessage(`{"isvalid":"1"}`)
			}
			run, err := e.Start(context.Background(), "fails")
			if err != nil {
				t.Fatal(err)
			}
			*now = now.Add(3 * time.Minute)
			if err := e.tick(context.Background()); err != nil {
				t.Fatal(err)
			}
			mustState(t, e, run.ID, "failed")
			if f.saves != 0 || (test == "outside-time" || test == "random-points" || test == "bad-route") && f.ids != 0 {
				t.Fatal("前置失败不能消耗运动 ID 或提交")
			}
		})
	}
}

func TestUnknownSaveOnlyReconciles(t *testing.T) {
	e, f, now, _ := setup(t)
	f.saveError = errors.New("模拟保存后丢失响应")
	f.records = json.RawMessage(`[]`)
	run, _ := e.Start(context.Background(), "lost-response")
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	mustState(t, e, run.ID, "unknown")
	if err := e.Recover(); err != nil {
		t.Fatal(err)
	}
	if err := e.tick(context.Background()); err != nil || f.saves != 1 {
		t.Fatal("结果未知时不得自动重发保存")
	}
	if _, err := e.Reconcile(context.Background(), run.ID); !errors.Is(err, ErrPending) {
		t.Fatalf("未找到记录应保留未知: %v", err)
	}
	f.records = json.RawMessage(`[{"sportId":"remote-1","isValid":"1"}]`)
	if _, err := e.Reconcile(context.Background(), run.ID); err != nil {
		t.Fatal(err)
	}
	mustState(t, e, run.ID, "completed")
	if f.saves != 1 || f.sensors != 1 {
		t.Fatal("核对只查询记录并补传传感器，不重发成绩")
	}
}

func TestRecoveryAcrossRestart(t *testing.T) {
	for _, state := range []string{"preparing", "running", "submitting", "verifying", "expired"} {
		t.Run(state, func(t *testing.T) {
			e, f, now, _ := setup(t)
			run, _ := e.Start(context.Background(), "restart")
			if state != "running" && state != "expired" {
				run.State = state
				run.SensorState = "pending"
				if err := e.store.UpdateChingaoRun(run, "running"); err != nil {
					t.Fatal(err)
				}
			}
			if state == "expired" {
				*now = now.Add(time.Hour)
			} else {
				*now = now.Add(3 * time.Minute)
			}
			// 使用同一数据库的新引擎，丢弃原会话与全部内存任务状态。
			restarted := New(e.store, f, e.kek, quietLog{}, nil)
			restarted.now = e.now
			if err := restarted.Recover(); err != nil {
				t.Fatal(err)
			}
			if err := restarted.tick(context.Background()); err != nil {
				t.Fatal(err)
			}
			want := map[string]string{"preparing": "interrupted", "running": "completed", "submitting": "unknown", "verifying": "completed", "expired": "interrupted"}[state]
			mustState(t, restarted, run.ID, want)
			wantSaves := 0
			if state == "running" {
				wantSaves = 1
			}
			if f.saves != wantSaves {
				t.Fatalf("%s 恢复重复保存: %d", state, f.saves)
			}
			if state == "verifying" && f.sensors != 1 {
				t.Fatal("保存已成功但上传中断，应补传传感器")
			}
		})
	}
}

func TestPanicDoesNotRepeatOrResubmit(t *testing.T) {
	for _, saving := range []bool{false, true} {
		t.Run(fmt.Sprint(saving), func(t *testing.T) {
			e, f, now, _ := setup(t)
			f.panicSave, f.panicPrejudge = saving, !saving
			run, _ := e.Start(context.Background(), "panic")
			*now = now.Add(3 * time.Minute)
			e.tickSafely(context.Background())
			want := "interrupted"
			if saving {
				want = "unknown"
			}
			mustState(t, e, run.ID, want)
			e.tickSafely(context.Background())
			if saving && f.saves != 1 || !saving && f.saves != 0 {
				t.Fatal("异常后不能重复调用保存")
			}
		})
	}
}

func TestReadAuthRetryAndPrincipalBinding(t *testing.T) {
	e, f, now, _ := setup(t)
	f.authOnce = true
	if _, err := e.Query(context.Background(), "fields", "", ""); err != nil || f.logins != 2 || f.fieldCalls != 2 {
		t.Fatalf("读取失效应只重登一次: %v", err)
	}
	run, _ := e.Start(context.Background(), "identity")
	*now = now.Add(2 * time.Hour)
	f.xh = "other-student"
	e.account = nil
	if _, err := e.Query(context.Background(), "records", "", ""); !errors.Is(err, ErrValidation) {
		t.Fatalf("账号身份不能变化: %v", err)
	}
	if _, err := e.Reconcile(context.Background(), run.ID); !errors.Is(err, store.ErrConflict) {
		t.Fatal("运行中不能确认尚未提交的任务")
	}
}

func TestRejectedFreshSessionIsNotCached(t *testing.T) {
	e, f, _, _ := setup(t)
	f.fieldError = chingao.ErrAuth
	if _, err := e.Query(context.Background(), "fields", "", ""); !errors.Is(err, chingao.ErrAuth) {
		t.Fatalf("重登后仍失效应返回认证错误: %v", err)
	}
	if f.logins != 2 || f.fieldCalls != 2 || e.account != nil {
		t.Fatalf("单次查询最多重登一次，且不能缓存被拒的新会话: 登录 %d / 查询 %d", f.logins, f.fieldCalls)
	}
	f.fieldError = nil
	if _, err := e.Query(context.Background(), "fields", "", ""); err != nil || f.logins != 3 {
		t.Fatalf("下一次查询应重新建立会话: %v", err)
	}
}

func TestSessionRefreshesBeforeExpiryAndAfterRestart(t *testing.T) {
	for _, state := range []string{"near expiry", "expired", "restart"} {
		t.Run(state, func(t *testing.T) {
			e, f, now, _ := setup(t)
			switch state {
			case "near expiry":
				*now = now.Add(time.Hour - 15*time.Second)
			case "expired":
				*now = now.Add(time.Hour)
			case "restart":
				e = New(e.store, f, e.kek, quietLog{}, nil)
				e.now = f.now
			}
			if _, err := e.Query(context.Background(), "fields", "", ""); err != nil || f.logins != 2 || f.fieldCalls != 1 {
				t.Fatalf("查询前应使用加密保存的凭据建立新会话: %v / 登录 %d / 查询 %d", err, f.logins, f.fieldCalls)
			}
			if _, err := e.Query(context.Background(), "fields", "", ""); err != nil || f.logins != 2 {
				t.Fatalf("有效会话应复用: %v", err)
			}
		})
	}
}

func TestConcurrentQueriesShareSessionRecovery(t *testing.T) {
	e, f, _, _ := setup(t)
	f.authOnce = true
	const count = 8
	results := make(chan error, count)
	for range count {
		go func() {
			_, err := e.Query(context.Background(), "fields", "", "")
			results <- err
		}()
	}
	for range count {
		if err := <-results; err != nil {
			t.Fatal(err)
		}
	}
	if f.logins != 2 || f.fieldCalls != count+1 {
		t.Fatalf("并发查询应复用一次重登结果: 登录 %d / 查询 %d", f.logins, f.fieldCalls)
	}
}

func TestFailedSessionRefreshDoesNotRetainOldAccount(t *testing.T) {
	for _, failure := range []string{"login", "principal"} {
		t.Run(failure, func(t *testing.T) {
			e, f, now, _ := setup(t)
			*now = now.Add(time.Hour)
			if failure == "login" {
				f.loginError = chingao.ErrAuth
			} else {
				f.xh = "other-student"
			}
			if _, err := e.Query(context.Background(), "fields", "", ""); err == nil || e.account != nil || f.fieldCalls != 0 {
				t.Fatalf("重登失败或身份不符时不能保留旧会话或继续查询: %v", err)
			}
		})
	}
}

func TestRunStartsWithFreshLogin(t *testing.T) {
	e, f, now, _ := setup(t)
	ctx := context.Background()
	old := e.account
	if _, err := e.Query(ctx, "fields", "", ""); err != nil || f.logins != 1 {
		t.Fatalf("普通查询应复用有效会话: %v / 登录 %d", err, f.logins)
	}
	run, err := e.Start(ctx, "fresh-login")
	if err != nil || run.State != "running" {
		t.Fatalf("启动失败: %+v %v", run, err)
	}
	if f.logins != 2 || f.idAccount == old || f.idAccount != e.account {
		t.Fatalf("跑步前必须重新登录，申请 ID 使用新会话: 登录 %d", f.logins)
	}
	if _, err := e.Start(ctx, "fresh-login"); err != nil || f.logins != 2 {
		t.Fatal("同键重试返回原任务，不应再次登录")
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(ctx); err != nil {
		t.Fatal(err)
	}
	mustState(t, e, run.ID, "completed")
	if f.logins != 2 || f.saveAccount != f.idAccount {
		t.Fatalf("提交沿用跑前建立的会话，不再额外登录: 登录 %d", f.logins)
	}
	entries, err := e.store.TailAudit(100)
	if err != nil {
		t.Fatal(err)
	}
	var reasons []string
	for _, entry := range entries {
		if entry.Event == "chingao_login" {
			reasons = append(reasons, entry.Detail)
		}
	}
	if len(reasons) != 1 || !strings.HasPrefix(reasons[0], "reason=run_start imei=") {
		t.Fatalf("跑前登录应记审计（含设备标识）: %v", reasons)
	}
}

func TestRunFailsWhenFreshLoginFails(t *testing.T) {
	e, f, _, _ := setup(t)
	f.loginError = errors.New("创高登录失败")
	run, err := e.Start(context.Background(), "login-fails")
	if err != nil {
		t.Fatal(err)
	}
	mustState(t, e, run.ID, "failed")
	if f.ids != 0 || e.account != nil {
		t.Fatal("跑前登录失败时不能沿用旧会话申请运动 ID")
	}
}

func TestRunChecksRecoverAuthenticationAndUseFreshSession(t *testing.T) {
	for _, stage := range []string{"time check", "prejudge"} {
		t.Run(stage, func(t *testing.T) {
			e, f, now, _ := setup(t)
			old := e.account
			f.timeAuthOnce = stage == "time check"
			f.prejudgeAuthOnce = stage == "prejudge"
			run, err := e.Start(context.Background(), "recover-check")
			if err != nil || run.State != "running" {
				t.Fatalf("只读检查失效后应恢复任务: %+v / %v", run, err)
			}
			*now = now.Add(3 * time.Minute)
			if err := e.tick(context.Background()); err != nil {
				t.Fatal(err)
			}
			mustState(t, e, run.ID, "completed")
			// 设置凭据 1 次 + 跑前重登 1 次 + 失效后重登 1 次
			if f.logins != 3 || f.ids != 1 || f.saves != 1 || f.saveAccount == old || f.saveAccount != f.prejudgeAccount {
				t.Fatalf("重登后须用新会话完成预判和一次保存: 登录 %d / ID %d / 保存 %d", f.logins, f.ids, f.saves)
			}
			if stage == "time check" && (f.timeChecks != 2 || f.idAccount == old) {
				t.Fatal("时段检查重登后，申请 ID 必须使用新会话")
			}
			if stage == "prejudge" && f.prejudges != 2 {
				t.Fatal("预判失效后应只重试一次")
			}
		})
	}
}

func TestRunDoesNotRepeatMutationsAfterAuthenticationFailure(t *testing.T) {
	for _, stage := range []string{"ID", "save"} {
		t.Run(stage, func(t *testing.T) {
			e, f, now, _ := setup(t)
			if stage == "ID" {
				f.idError = chingao.ErrAuth
			} else {
				f.saveError = chingao.ErrAuth
			}
			run, err := e.Start(context.Background(), "auth-mutation")
			if err != nil {
				t.Fatal(err)
			}
			*now = now.Add(3 * time.Minute)
			for range 2 {
				if err := e.tick(context.Background()); err != nil {
					t.Fatal(err)
				}
			}
			mustState(t, e, run.ID, "failed")
			wantSaves := 0
			if stage == "save" {
				wantSaves = 1
			}
			// 设置凭据 1 次 + 跑前重登 1 次；被拒后不再登录
			if f.logins != 2 || f.ids != 1 || f.saves != wantSaves || e.account != nil {
				t.Fatal("写操作被拒只能清缓存，不能自动重登重发")
			}
			if _, err := e.Query(context.Background(), "fields", "", ""); err != nil || f.logins != 3 {
				t.Fatalf("后续查询应重登恢复: %v", err)
			}
		})
	}
}

func TestReadDoesNotReloginForOtherFailures(t *testing.T) {
	for _, failure := range []error{
		errors.New("模拟网络中断"), context.Canceled,
		&chingao.APIError{Code: 429, Message: "请求限流"},
		&chingao.APIError{Code: -300, Message: "签名错误"},
		&chingao.APIError{Code: 500, Message: "上游故障"},
	} {
		t.Run(failure.Error(), func(t *testing.T) {
			e, f, _, _ := setup(t)
			old := e.account
			f.fieldError = failure
			if _, err := e.Query(context.Background(), "fields", "", ""); !errors.Is(err, failure) || f.logins != 1 || f.fieldCalls != 1 || e.account != old {
				t.Fatalf("其他错误不应触发重登或清理有效会话: %v", err)
			}
		})
	}
}

func TestVerificationAndInvalidRecord(t *testing.T) {
	e, f, now, _ := setup(t)
	f.records = json.RawMessage(`[]`)
	run, _ := e.Start(context.Background(), "verify")
	*now = now.Add(3 * time.Minute)
	for range 5 {
		if err := e.tick(context.Background()); err != nil {
			t.Fatal(err)
		}
		*now = now.Add(30 * time.Second)
	}
	mustState(t, e, run.ID, "unconfirmed")
	f.records = json.RawMessage(`[{"sportId":"remote-1","isValid":"-1","inValidReason":"3"}]`)
	if _, err := e.Reconcile(context.Background(), run.ID); err != nil {
		t.Fatal(err)
	}
	mustState(t, e, run.ID, "invalid")
	if f.saves != 1 {
		t.Fatal("确认期间不能重发成绩")
	}
}

func TestRealInvalidRecordKeepsReasonVisible(t *testing.T) {
	e, f, now, _ := setup(t)
	// 来自 2026-10-16 经用户授权的真实联调，移除账号并替换运动 ID。
	fixture, err := os.ReadFile("testdata/invalid-record.json")
	if err != nil {
		t.Fatal(err)
	}
	f.records = fixture
	run, err := e.Start(context.Background(), "real-invalid-fixture")
	if err != nil {
		t.Fatal(err)
	}
	// 精确对齐 EndAt，保证下方“运动 ID 持有时长”证据可核对。
	*now = time.UnixMilli(run.EndAt)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	invalid := mustState(t, e, run.ID, "invalid")
	if !strings.Contains(invalid.Error, "数据异常") || !strings.Contains(invalid.Error, "原因码 24") {
		t.Fatalf("无效原因应直接出现在状态中: %q", invalid.Error)
	}
	if f.saves != 1 || invalid.SensorState != "zip" {
		t.Fatal("入库无效与传感器上传结果应分别保留")
	}
	if invalid.Diagnostics == nil || len(invalid.Diagnostics.PrejudgeResult) == 0 || len(invalid.Diagnostics.SaveResult) == 0 {
		t.Fatal("必须分别保留预判、保存与入库查询的结果")
	}
	var saved map[string]json.RawMessage
	if err := json.Unmarshal(invalid.Diagnostics.SaveResult, &saved); err != nil || scalar(saved["isValid"]) != "1" {
		t.Fatal("后续入库无效不能覆盖保存接口曾返回的成功结果")
	}
	if invalid.Diagnostics.SaveFinishedAt > invalid.Diagnostics.SensorStartedAt || invalid.Diagnostics.SensorFinishedAt > invalid.Diagnostics.FirstRecordObservedAt {
		t.Fatal("各阶段的发生顺序应可核对")
	}
	if held := invalid.Diagnostics.SaveStartedAt - invalid.Diagnostics.SportsIDReceivedAt; held < 120000 || held > 136000 {
		t.Fatalf("应能从证据中核对运动 ID 的持有时长: %dms", held)
	}
	if len(invalid.SensorPayload) == 0 || len(invalid.Diagnostics.SensorSHA256) != 64 || len(invalid.Diagnostics.PayloadSHA256) != 64 {
		t.Fatal("原始载荷及传感器样本应可在本地复核")
	}
	status, err := e.Status()
	if err != nil || status.LatestRun == nil || len(status.LatestRun.SensorPayload) != 0 {
		t.Fatal("状态 API 不应暴露完整传感器数组")
	}
}

func TestSaveRejectionRemainsDistinguishableFromLaterInvalidation(t *testing.T) {
	e, f, now, _ := setup(t)
	// 2026-10-17 再次授权联调的保存回包：外层 200，但此时业务状态已经无效。
	fixture, err := os.ReadFile("testdata/invalid-save.json")
	if err != nil {
		t.Fatal(err)
	}
	f.saveResult = fixture
	f.records = json.RawMessage(`[{"sportId":"remote-1","isValid":"-1","isValidReason":"24","tip":"数据异常"}]`)
	run, err := e.Start(context.Background(), "already-invalid-at-save")
	if err != nil {
		t.Fatal(err)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	invalid := mustState(t, e, run.ID, "invalid")
	var saved map[string]json.RawMessage
	if invalid.Diagnostics == nil || json.Unmarshal(invalid.Diagnostics.SaveResult, &saved) != nil || scalar(saved["isValid"]) != "-1" {
		t.Fatal("应能确定保存回包在传感器上传之前已经无效")
	}
	if scalar(saved["inValidReason"]) != "24" {
		t.Fatal("保存回包实际使用 inValidReason，应与列表中的 isValidReason 分别原样保留")
	}
}

func TestSensorFailureCanBeRetriedWithoutResaving(t *testing.T) {
	e, f, now, _ := setup(t)
	f.sensorError = errors.New("模拟辅助上传失败")
	run, _ := e.Start(context.Background(), "sensor-retry")
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if completed := mustState(t, e, run.ID, "completed"); completed.SensorState != "failed" {
		t.Fatal("辅助上传失败应保留独立状态")
	}
	f.sensorError = nil
	if _, err := e.Reconcile(context.Background(), run.ID); err != nil {
		t.Fatal(err)
	}
	if completed := mustState(t, e, run.ID, "completed"); completed.SensorState != "zip" || f.sensors != 2 || f.saves != 1 {
		t.Fatal("补传不能重复保存成绩")
	}
	if len(f.sensorPayloads) != 2 || f.sensorPayloads[0] != f.sensorPayloads[1] {
		t.Fatal("补传必须复用同一份传感器数据，不能重新随机生成不同样本")
	}
}

func TestClearKeepsElectricityAndStopsRun(t *testing.T) {
	e, f, now, c := setup(t)
	if err := e.store.PutCredentials(&store.Credentials{SCUUsername: "scu", EncDEK: []byte{1}, EncPassword: []byte{2}}); err != nil {
		t.Fatal(err)
	}
	_, _ = e.Start(context.Background(), "clear")
	if err := e.Clear(false); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(3 * time.Minute)
	if err := e.tick(context.Background()); err != nil || f.saves != 0 {
		t.Fatal("清空后不能迟到提交")
	}
	if _, err := e.store.GetCredentials(); err != nil {
		t.Fatal("只清理创高时应保留电费凭据")
	}
	if _, err := e.store.GetChingaoRoute(c.RouteID); !errors.Is(err, store.ErrNotFound) {
		t.Fatal("路线应清空")
	}
	if err := e.Clear(true); err != nil {
		t.Fatal(err)
	}
	if _, err := e.store.GetCredentials(); !errors.Is(err, store.ErrNotFound) {
		t.Fatal("全账号删除应同步清空电费数据")
	}
}
