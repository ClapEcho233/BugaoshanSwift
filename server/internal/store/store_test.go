package store

import (
	"path/filepath"
	"testing"
)

func openTest(t *testing.T) *Store {
	t.Helper()
	s, err := Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func TestCredentialsWatchSamples(t *testing.T) {
	s := openTest(t)
	uid := SingleUserID

	if err := s.PutCredentials(&Credentials{
		UserID: uid, SCUUsername: "2025xxx",
		EncDEK: []byte{1, 2}, EncPassword: []byte{3, 4},
	}); err != nil {
		t.Fatalf("PutCredentials: %v", err)
	}
	got, err := s.GetCredentials()
	if err != nil || got.SCUUsername != "2025xxx" {
		t.Fatalf("GetCredentials: %v %+v", err, got)
	}

	if _, err := s.GetWatch(); err != ErrNotFound {
		t.Error("未配置守护时应 ErrNotFound")
	}
	if err := s.PutWatch(&Watch{
		UserID: uid, CusNo: "2025xxx", CusName: "张三",
		SchoolCode: "01", RegCode: "02", UnitCode: "03", RoomNo: "601B",
		RoomKey: "01_02_03_601B", Types: "[1,2]", ThresholdYuan: 20,
	}); err != nil {
		t.Fatalf("PutWatch: %v", err)
	}
	if ids, _ := s.ActiveWatchUsers(); len(ids) != 1 || ids[0] != uid {
		t.Errorf("ActiveWatchUsers = %v", ids)
	}

	// 缺凭据时不应激活（清掉凭据验证）
	if err := s.ClearAccount(); err != nil {
		t.Fatalf("ClearAccount: %v", err)
	}
	if ids, _ := s.ActiveWatchUsers(); len(ids) != 0 {
		t.Errorf("清空后不应激活: %v", ids)
	}
	// 重新放回凭据与配置
	s.PutCredentials(&Credentials{UserID: uid, SCUUsername: "u", EncDEK: []byte{1}, EncPassword: []byte{2}})
	s.PutWatch(&Watch{UserID: uid, CusNo: "c", RoomKey: "k", Types: "[1,2]"})
	if ids, _ := s.ActiveWatchUsers(); len(ids) != 1 {
		t.Errorf("凭据+配置齐备应激活: %v", ids)
	}

	for i, bal := range []float64{221.39, 181.41} {
		if err := s.InsertSample(&Sample{
			UserID: uid, RoomKey: "01_02_03_601B", Type: i + 1,
			Ts: int64(1000 + i), Balance: bal, Price: 0.5464, Source: "cloud",
		}); err != nil {
			t.Fatalf("InsertSample: %v", err)
		}
	}
	sms, err := s.GetSamples(2, 0, 100)
	if err != nil || len(sms) != 1 || sms[0].Balance != 181.41 {
		t.Fatalf("GetSamples: %v %+v", err, sms)
	}
	if ts, _ := s.LastSampleTs(); ts != 1001 {
		t.Errorf("LastSampleTs = %d", ts)
	}
	sms, _ = GetSamplesSince(s, 2, 1000)
	if len(sms) != 1 {
		t.Errorf("since 过滤错误: %+v", sms)
	}
	sms, _ = GetSamplesSince(s, 2, 1001)
	if len(sms) != 0 {
		t.Errorf("since=1001 应为空")
	}
}

func GetSamplesSince(s *Store, typ int, since int64) ([]Sample, error) {
	return s.GetSamples(typ, since, 100)
}

func TestClearAccountWipesAll(t *testing.T) {
	s := openTest(t)
	uid := SingleUserID
	s.PutCredentials(&Credentials{UserID: uid, SCUUsername: "u", EncDEK: []byte{1}, EncPassword: []byte{2}})
	s.PutWatch(&Watch{UserID: uid, CusNo: "c", RoomKey: "k", Types: "[1,2]"})
	s.PutNotifySettings([]byte(`{"bark":{"device_key":"k"}}`))
	s.ReplaceCourseReminders([]CourseReminder{{StartAt: 10, EndAt: 20, Name: "高数"}}, "2026秋", 1)
	s.MarkNotified("course/10")
	s.InsertSample(&Sample{UserID: uid, RoomKey: "k", Type: 1, Ts: 1, Balance: 1, Price: 1})

	if err := s.ClearAccount(); err != nil {
		t.Fatalf("ClearAccount: %v", err)
	}
	if _, err := s.GetWatch(); err != ErrNotFound {
		t.Error("watch 应已清空")
	}
	if _, err := s.GetCredentials(); err != ErrNotFound {
		t.Error("凭据应已清空")
	}
	if _, err := s.GetNotifySettings(); err != ErrNotFound {
		t.Error("通知设置应已清空")
	}
	if due, _ := s.DueCourseReminders(0, 100); len(due) != 0 {
		t.Error("上课提醒应已清空")
	}
	if s.HasNotified("course/10") {
		t.Error("提醒去重记录应已清空")
	}
	if sms, _ := s.GetSamples(1, 0, 10); len(sms) != 0 {
		t.Error("样本应已清空")
	}
}

func TestBackupAndPrune(t *testing.T) {
	s := openTest(t)
	s.InsertSample(&Sample{UserID: SingleUserID, RoomKey: "k", Type: 1, Ts: 100, Balance: 1, Price: 1})
	if n, _ := s.PruneSamplesBefore(200); n != 1 {
		t.Errorf("清理数 = %d", n)
	}
	dest := filepath.Join(t.TempDir(), "backup.db")
	if err := s.Backup(dest); err != nil {
		t.Fatalf("Backup: %v", err)
	}
	bs, err := Open(dest)
	if err != nil {
		t.Fatalf("打开备份: %v", err)
	}
	defer bs.Close()
	if _, err := bs.GetWatch(); err != ErrNotFound {
		t.Error("备份应为空库语义")
	}
}

func TestAudit(t *testing.T) {
	s := openTest(t)
	s.Audit(SingleUserID, "credentials_updated", "2025xxx")
	s.Audit(0, "auth_rejected", "1.2.3.4")
	entries, err := s.TailAudit(10)
	if err != nil || len(entries) != 2 {
		t.Fatalf("TailAudit: %v %d", err, len(entries))
	}
	if entries[0].Event != "auth_rejected" {
		t.Errorf("审计应倒序: %+v", entries[0])
	}
}
