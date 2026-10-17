package store

import (
	"errors"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
)

func TestChingaoSingleActiveAndCompareState(t *testing.T) {
	s := openTest(t)
	run := &ChingaoRun{ID: "one", RequestKey: "manual/one", State: "running"}
	if err := s.InsertChingaoRun(run); err != nil {
		t.Fatal(err)
	}
	if err := s.InsertChingaoRun(&ChingaoRun{ID: "two", RequestKey: "manual/two", State: "preparing"}); !errors.Is(err, ErrConflict) {
		t.Fatalf("数据库必须阻止第二个活跃任务: %v", err)
	}
	var successes atomic.Int32
	var wg sync.WaitGroup
	for range 10 {
		wg.Go(func() {
			copy := *run
			copy.State = "submitting"
			if err := s.UpdateChingaoRun(&copy, "running"); err == nil {
				successes.Add(1)
			} else if !errors.Is(err, ErrConflict) {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	if successes.Load() != 1 {
		t.Fatalf("只允许一个执行者认领保存: %d", successes.Load())
	}
	run.State = "unknown"
	if err := s.UpdateChingaoRun(run, "submitting"); err != nil {
		t.Fatal(err)
	}
	if err := s.InsertChingaoRun(&ChingaoRun{ID: "three", RequestKey: "manual/one", State: "running"}); !errors.Is(err, ErrConflict) {
		t.Fatal("已结束任务的幂等键仍必须唯一")
	}
	if err := s.InsertChingaoRun(&ChingaoRun{ID: "two", RequestKey: "manual/two", State: "running"}); err != nil {
		t.Fatal(err)
	}
}

func TestClearAccountIncludesChingaoTables(t *testing.T) {
	s := openTest(t)
	if err := s.PutChingaoCredentials(ChingaoCredentials{Username: "student", Principal: "uid:xh", EncDEK: []byte{1}, Body: []byte{2}}); err != nil {
		t.Fatal(err)
	}
	if err := s.PutChingaoConfig([]byte(`{"schedule":{"enabled":true}}`)); err != nil {
		t.Fatal(err)
	}
	if err := s.PutChingaoRoute("route", []byte(`{}`)); err != nil {
		t.Fatal(err)
	}
	if err := s.InsertChingaoRun(&ChingaoRun{ID: "run", RequestKey: "request", State: "running"}); err != nil {
		t.Fatal(err)
	}
	if err := s.ClearAccount(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.GetChingaoCredentials(); !errors.Is(err, ErrNotFound) {
		t.Fatal("创高凭据应已清空")
	}
	if _, err := s.GetChingaoConfig(); !errors.Is(err, ErrNotFound) {
		t.Fatal("创高配置应已清空")
	}
	if routes, err := s.ListChingaoRoutes(); err != nil || len(routes) != 0 {
		t.Fatal("创高路线应已清空")
	}
	if runs, err := s.ListChingaoRuns(10); err != nil || len(runs) != 0 {
		t.Fatal("创高任务应已清空")
	}
}

func TestChingaoDataSurvivesReopen(t *testing.T) {
	path := filepath.Join(t.TempDir(), "persistent.db")
	s, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	run := &ChingaoRun{ID: "persisted", RequestKey: "manual/restart", State: "running", BeginAt: 1000, EndAt: 121000, Payload: []byte(`{"sportId":"remote"}`)}
	if err := s.InsertChingaoRun(run); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s, err = Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	restored, err := s.ActiveChingaoRun()
	if err != nil || restored.ID != run.ID || string(restored.Payload) != string(run.Payload) || restored.EndAt != run.EndAt {
		t.Fatalf("重开数据库丢失任务: %+v %v", restored, err)
	}
}
