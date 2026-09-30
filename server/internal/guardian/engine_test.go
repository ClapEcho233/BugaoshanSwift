package guardian

// 守护引擎测试：fake 会话工厂 + fake 推送，直接驱动 pollOnce（无 goroutine 竞态）。
// 覆盖：样本写入与按请求 type 维度、低额滞回、连续失败降级/恢复、会话报废重建。

import (
	"context"
	"errors"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/payapp"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type fakeClient struct {
	mu       sync.Mutex
	balances map[int]float64 // type → balance
	err      error
	queries  int
}

func (f *fakeClient) Query(_ context.Context, _, _ string, typ int) (payapp.RoomInfo, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.queries++
	if f.err != nil {
		return payapp.RoomInfo{}, f.err
	}
	return payapp.RoomInfo{Type: typ, Balance: f.balances[typ], Price: 0.5464}, nil
}

type fakeFactory struct {
	mu       sync.Mutex
	client   *fakeClient
	loginErr error
	calls    int
}

func (f *fakeFactory) make() ClientFactory {
	return func(ctx context.Context, creds ResolvedCredentials) (Client, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.calls++
		if f.loginErr != nil {
			return nil, f.loginErr
		}
		return f.client, nil
	}
}

type fakePusher struct {
	mu     sync.Mutex
	pushed []string // title/body 连接
}

func (f *fakePusher) Push(_ context.Context, _, title, body string) error {
	f.mu.Lock()
	f.pushed = append(f.pushed, title+"|"+body)
	f.mu.Unlock()
	return nil
}

func (f *fakePusher) titles() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := make([]string, len(f.pushed))
	copy(out, f.pushed)
	return out
}

type quietLogger struct{}

func (quietLogger) Debug(string, ...any) {}
func (quietLogger) Info(string, ...any)  {}
func (quietLogger) Warn(string, ...any)  {}
func (quietLogger) Error(string, ...any) {}

// newTestEngine 生成引擎 + 直接构造的 poller（不经 goroutine，测试全程同步驱动）
func newTestEngine(t *testing.T, factory ClientFactory, pusher Pusher) (*Engine, *poller, *store.Store) {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	t.Cleanup(func() { st.Close() })
	uid := store.SingleUserID
	st.PutCredentials(sealTestCreds(t, uid))
	st.PutWatch(&store.Watch{
		UserID: uid, CusNo: "3241110000", CusName: "测试",
		RoomKey: "01_02_03_601B", Types: "[1,2]", ThresholdYuan: 20,
	})
	// 绑定测试设备（pushUser 无设备时静默跳过）
	if err := st.PutDevice("test-device-token"); err != nil {
		t.Fatalf("PutDevice: %v", err)
	}
	e := NewEngine(st, pusher, factory, testKEK, quietLogger{}, time.Minute, 5)
	p := newPoller(e, uid)
	p.ctx = context.Background()
	return e, p, st
}

// sealTestCreds 用引擎同款 KEK 封装测试凭据（KEK 全零即可，引擎持有同一 KEK）
func sealTestCreds(t *testing.T, uid int64) *store.Credentials {
	t.Helper()
	env, err := cryptoutil.SealEnvelope([]byte("pass"), testKEK)
	if err != nil {
		t.Fatalf("seal: %v", err)
	}
	return &store.Credentials{UserID: uid, SCUUsername: "2025xxx", EncDEK: env.EncDEK, EncPassword: env.Body}
}

var testKEK = make([]byte, 32)

// MARK: - 用例

func TestPollWritesSamplesPerRequestedType(t *testing.T) {
	fc := &fakeClient{balances: map[int]float64{1: 221.39, 2: 181.41}}
	f := &fakeFactory{client: fc}
	pusher := &fakePusher{}
	_, p, st := newTestEngine(t, f.make(), pusher)

	p.pollOnce(context.Background())

	samples1, _ := st.GetSamples(1, 0, 100)
	samples2, _ := st.GetSamples(2, 0, 100)
	if len(samples1) != 1 || samples1[0].Balance != 221.39 {
		t.Fatalf("type1 样本错误: %+v", samples1)
	}
	if len(samples2) != 1 || samples2[0].Balance != 181.41 {
		t.Fatalf("type2 样本错误: %+v", samples2)
	}
	if samples1[0].RoomKey != "01_02_03_601B" {
		t.Errorf("样本 room_key 错误: %s", samples1[0].RoomKey)
	}
	// 余额充足不应推送
	if len(pusher.titles()) != 0 {
		t.Errorf("不应推送: %v", pusher.titles())
	}
	// 成功后对齐下一个整点：0 < d ≤ 1h，且 now+d 落在整点附近（秒级误差）
	d := p.nextDelay()
	if d <= 0 || d > time.Hour {
		t.Errorf("成功后应等到下一个整点, got %v", d)
	}
	if offset := time.Now().Add(d).Unix() % 3600; offset > 5 {
		t.Errorf("成功后目标时刻应落在整点附近, offset=%ds", offset)
	}
}

func TestAlertHysteresis(t *testing.T) {
	fc := &fakeClient{balances: map[int]float64{1: 15, 2: 100}}
	f := &fakeFactory{client: fc}
	pusher := &fakePusher{}
	_, p, _ := newTestEngine(t, f.make(), pusher)

	ctx := context.Background()
	// 第一次：type1 低于 20 → 推送并进入 alerted
	p.pollOnce(ctx)
	if got := pusher.titles(); len(got) != 1 || !contains(got[0], "电费余额不足") {
		t.Fatalf("应推送一次低额告警: %v", got)
	}
	// 第二次：仍低于 → 不重复推送
	p.pollOnce(ctx)
	if got := pusher.titles(); len(got) != 1 {
		t.Fatalf("滞回期内不应重复推送: %v", got)
	}
	// 充值到阈值+5 以内（24）→ 不重新武装
	fc.mu.Lock()
	fc.balances[1] = 24
	fc.mu.Unlock()
	p.pollOnce(ctx)
	if len(pusher.titles()) != 1 {
		t.Fatalf("未到阈值+5 不应重新武装")
	}
	// 充值到 25.1 → 重新武装；再降到 19 → 再次推送
	fc.mu.Lock()
	fc.balances[1] = 25.1
	fc.mu.Unlock()
	p.pollOnce(ctx)
	fc.mu.Lock()
	fc.balances[1] = 19
	fc.mu.Unlock()
	p.pollOnce(ctx)
	if got := pusher.titles(); len(got) != 2 || !contains(got[1], "电费余额不足") {
		t.Fatalf("重新武装后应再次告警: %v", got)
	}
}

func TestSessionDropAndRebuild(t *testing.T) {
	fc := &fakeClient{balances: map[int]float64{1: 100, 2: 100}}
	f := &fakeFactory{client: fc}
	pusher := &fakePusher{}
	_, p, _ := newTestEngine(t, f.make(), pusher)
	ctx := context.Background()

	p.pollOnce(ctx)
	if f.calls != 1 {
		t.Fatalf("首次应登录 1 次, got %d", f.calls)
	}
	// 查询失效（unauthenticated）→ 会话报废 → 下轮重登
	fc.mu.Lock()
	fc.err = payapp.ErrUnauthenticated
	fc.mu.Unlock()
	p.pollOnce(ctx)
	if p.client != nil {
		t.Fatal("会话应已报废")
	}
	fc.mu.Lock()
	fc.err = nil
	fc.mu.Unlock()
	p.pollOnce(ctx)
	if f.calls != 2 {
		t.Fatalf("应重新登录, calls=%d", f.calls)
	}
	if p.consecFails != 0 {
		t.Errorf("成功后应复位连续失败, got %d", p.consecFails)
	}
}

func TestDegradedLoginFailureAndRecovery(t *testing.T) {
	fc := &fakeClient{balances: map[int]float64{1: 100, 2: 100}}
	f := &fakeFactory{client: fc, loginErr: &scu.LoginError{Msg: "用户名或密码错误"}}
	pusher := &fakePusher{}
	_, p, _ := newTestEngine(t, f.make(), pusher)
	ctx := context.Background()

	for i := 0; i < 3; i++ {
		p.pollOnce(ctx)
	}
	if !p.degraded {
		t.Fatal("连续 3 次登录失败应降级")
	}
	got := pusher.titles()
	if len(got) != 1 || !contains(got[0], "需要处理") {
		t.Fatalf("应推送降级通知: %v", got)
	}
	// 第 4 次仍失败：不重复降级通知（降级推送已覆盖，不再叠加守护异常）
	p.pollOnce(ctx)
	if got := pusher.titles(); len(got) != 1 {
		t.Fatalf("降级通知不应重复: %v", got)
	}
	// 恢复：推送恢复通知 + 样本写入
	f.mu.Lock()
	f.loginErr = nil
	f.mu.Unlock()
	p.pollOnce(ctx)
	got = pusher.titles()
	if len(got) != 2 || !contains(got[1], "守护已恢复") {
		t.Fatalf("恢复后应推送恢复通知: %v", got)
	}
	if !p.degraded == false {
		t.Fatal("degraded 应复位")
	}
	if p.consecFails != 0 {
		t.Error("恢复后 consecFails 应清零")
	}
}

func TestFailureNotifyAndBackoff(t *testing.T) {
	fc := &fakeClient{balances: map[int]float64{1: 100, 2: 100}}
	f := &fakeFactory{client: fc, loginErr: errors.New("网络超时")}
	pusher := &fakePusher{}
	e, p, _ := newTestEngine(t, f.make(), pusher)
	ctx := context.Background()

	for i := 0; i < 6; i++ {
		p.pollOnce(ctx)
	}
	got := pusher.titles()
	if len(got) != 1 || !contains(got[0], "守护异常") {
		t.Fatalf("6 次失败应推守护异常: %v", got)
	}
	// 非登录链失败不触发降级
	if p.degraded {
		t.Error("网络类失败不应降级")
	}
	// 退避：interval=1m，13 次失败 → 1m<<10=1024m > 6h 封顶
	p.mu.Lock()
	p.consecFails = 13
	p.mu.Unlock()
	if d := p.nextDelay(); d != maxBackoff {
		t.Errorf("退避应封顶 6h, got %v", d)
	}
	p.mu.Lock()
	p.consecFails = 1
	p.mu.Unlock()
	p.mu.Lock()
	p.consecFails = 1
	p.mu.Unlock()
	if d := p.nextDelay(); d != e.interval*2 {
		t.Errorf("1 次失败退避 = %v, want %v", d, e.interval*2)
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

// panic 不应杀死轮询协程：单次 pollOnce panic 后状态复位、循环可继续
func TestPollOnceSafelyRecoversFromPanic(t *testing.T) {
	panicFactory := func(ctx context.Context, creds ResolvedCredentials) (Client, error) {
		return &panicClient{}, nil
	}
	pusher := &fakePusher{}
	_, p, _ := newTestEngine(t, panicFactory, pusher)

	p.pollOnceSafely(context.Background()) // 不得 panic 外溢
	p.mu.Lock()
	fails := p.consecFails
	lastErr := p.lastError
	p.mu.Unlock()
	if fails != 1 {
		t.Errorf("panic 应记一次失败, got %d", fails)
	}
	if lastErr == "" {
		t.Error("panic 应记录 lastError")
	}
	// 退避节奏生效（失败路径 = interval*2）
	if d := p.nextDelay(); d <= 0 {
		t.Error("退避延迟应为正")
	}
}

type panicClient struct{}

func (panicClient) Query(context.Context, string, string, int) (payapp.RoomInfo, error) {
	panic("boom")
}
