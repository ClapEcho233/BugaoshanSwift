package store

import "encoding/json"

// 通知相关表：Bark 设置、已发提醒去重、上课提醒（App 上传的绝对时刻）、综测监控状态。
// 「删除服务器上的全部数据」一并清空（见 ClearAccount）。
func (s *Store) migrateNotify() error {
	_, err := s.db.Exec(`
CREATE TABLE IF NOT EXISTS notify_settings (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS notify_sent (key TEXT PRIMARY KEY, sent_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS course_reminders (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	start_at INTEGER NOT NULL,
	end_at INTEGER NOT NULL,
	name TEXT NOT NULL,
	location TEXT NOT NULL DEFAULT '',
	teacher TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_course_reminders_start ON course_reminders(start_at);
CREATE TABLE IF NOT EXISTS qe_seen_activities (id TEXT PRIMARY KEY, seen_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS qe_sign_windows (id TEXT PRIMARY KEY, data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS guardian_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- APNs 设备令牌（推送已改为 Bark）
DROP TABLE IF EXISTS devices;
`)
	return err
}

// notifyTables ClearAccount 时清空的通知表
var notifyTables = []string{"notify_settings", "notify_sent", "course_reminders", "qe_seen_activities", "qe_sign_windows", "guardian_meta"}

// MARK: - 设置

func (s *Store) GetNotifySettings() (json.RawMessage, error) {
	var raw string
	err := s.db.QueryRow(`SELECT data FROM notify_settings WHERE id=1`).Scan(&raw)
	return json.RawMessage(raw), notFound(err)
}

func (s *Store) PutNotifySettings(data json.RawMessage) error {
	_, err := s.db.Exec(`INSERT INTO notify_settings VALUES(1,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data`, string(data))
	return err
}

// MARK: - 已发提醒去重

// MarkNotified 登记一条提醒；已登记过返回 false（同一提醒只发一次，重启后同样生效）
func (s *Store) MarkNotified(key string) (bool, error) {
	res, err := s.db.Exec(`INSERT OR IGNORE INTO notify_sent(key, sent_at) VALUES(?,?)`, key, nowMs())
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n == 1, nil
}

func (s *Store) HasNotified(key string) bool {
	var n int
	err := s.db.QueryRow(`SELECT COUNT(*) FROM notify_sent WHERE key=?`, key).Scan(&n)
	return err == nil && n > 0
}

func (s *Store) PruneNotified(beforeMs int64) error {
	_, err := s.db.Exec(`DELETE FROM notify_sent WHERE sent_at < ?`, beforeMs)
	return err
}

// MARK: - 上课提醒

// CourseReminder 一次上课（App 按当前课表把节次换算成的北京时间绝对时刻，毫秒）
type CourseReminder struct {
	StartAt  int64
	EndAt    int64
	Name     string
	Location string
	Teacher  string
}

// ReplaceCourseReminders 整体替换（App 每次上传完整的未来课程）
func (s *Store) ReplaceCourseReminders(entries []CourseReminder, scheduleName string, uploadedAt int64) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`DELETE FROM course_reminders`); err != nil {
		return err
	}
	stmt, err := tx.Prepare(`INSERT INTO course_reminders(start_at, end_at, name, location, teacher) VALUES(?,?,?,?,?)`)
	if err != nil {
		return err
	}
	defer stmt.Close()
	for _, e := range entries {
		if _, err := stmt.Exec(e.StartAt, e.EndAt, e.Name, e.Location, e.Teacher); err != nil {
			return err
		}
	}
	for key, value := range map[string]string{
		"course_uploaded_at":   jsonNumber(uploadedAt),
		"course_schedule_name": scheduleName,
	} {
		if _, err := tx.Exec(`INSERT INTO guardian_meta(key, value) VALUES(?,?)
ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, value); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func jsonNumber(v int64) string {
	raw, _ := json.Marshal(v)
	return string(raw)
}

// DueCourseReminders 上课时刻落在 (afterMs, untilMs] 的课
func (s *Store) DueCourseReminders(afterMs, untilMs int64) ([]CourseReminder, error) {
	rows, err := s.db.Query(`SELECT start_at, end_at, name, location, teacher FROM course_reminders
WHERE start_at > ? AND start_at <= ? ORDER BY start_at, id`, afterMs, untilMs)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []CourseReminder
	for rows.Next() {
		var e CourseReminder
		if err := rows.Scan(&e.StartAt, &e.EndAt, &e.Name, &e.Location, &e.Teacher); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// CourseReminderSummary 已上传课程中尚未开始的节数与最近一节的上课时刻
type CourseReminderSummary struct {
	Upcoming     int    `json:"upcoming"`
	NextStartAt  int64  `json:"next_start_at"`
	UploadedAt   int64  `json:"uploaded_at"`
	ScheduleName string `json:"schedule_name"`
}

func (s *Store) CourseReminderSummary(nowMs int64) (CourseReminderSummary, error) {
	var out CourseReminderSummary
	var next *int64
	if err := s.db.QueryRow(`SELECT COUNT(*), MIN(start_at) FROM course_reminders WHERE start_at > ?`, nowMs).
		Scan(&out.Upcoming, &next); err != nil {
		return out, err
	}
	if next != nil {
		out.NextStartAt = *next
	}
	if raw, err := s.GetMeta("course_uploaded_at"); err == nil {
		_ = json.Unmarshal([]byte(raw), &out.UploadedAt)
	}
	out.ScheduleName, _ = s.GetMeta("course_schedule_name")
	return out, nil
}

func (s *Store) PruneCourseReminders(beforeMs int64) error {
	_, err := s.db.Exec(`DELETE FROM course_reminders WHERE end_at < ?`, beforeMs)
	return err
}

// MARK: - 综测监控

// AddQESeen 登记见过的综测活动，返回本次新登记（之前没见过）的 ID。
// 已见过的刷新 seen_at：清理只删除长期不再出现在列表里的活动，仍在列表里的不会被当成新活动
func (s *Store) AddQESeen(ids []string) ([]string, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	var fresh []string
	now := nowMs()
	for _, id := range ids {
		res, err := tx.Exec(`INSERT OR IGNORE INTO qe_seen_activities(id, seen_at) VALUES(?,?)`, id, now)
		if err != nil {
			return nil, err
		}
		if n, _ := res.RowsAffected(); n == 1 {
			fresh = append(fresh, id)
			continue
		}
		if _, err := tx.Exec(`UPDATE qe_seen_activities SET seen_at=? WHERE id=?`, now, id); err != nil {
			return nil, err
		}
	}
	return fresh, tx.Commit()
}

func (s *Store) PruneQESeen(beforeMs int64) error {
	_, err := s.db.Exec(`DELETE FROM qe_seen_activities WHERE seen_at < ?`, beforeMs)
	return err
}

func (s *Store) PutQESignWindow(id string, data json.RawMessage) error {
	_, err := s.db.Exec(`INSERT INTO qe_sign_windows(id, data) VALUES(?,?)
ON CONFLICT(id) DO UPDATE SET data=excluded.data`, id, string(data))
	return err
}

func (s *Store) DeleteQESignWindow(id string) error {
	_, err := s.db.Exec(`DELETE FROM qe_sign_windows WHERE id=?`, id)
	return err
}

func (s *Store) ListQESignWindows() (map[string]json.RawMessage, error) {
	rows, err := s.db.Query(`SELECT id, data FROM qe_sign_windows`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]json.RawMessage{}
	for rows.Next() {
		var id, raw string
		if err := rows.Scan(&id, &raw); err != nil {
			return nil, err
		}
		out[id] = json.RawMessage(raw)
	}
	return out, rows.Err()
}

// MARK: - 通用键值

func (s *Store) GetMeta(key string) (string, error) {
	var value string
	err := s.db.QueryRow(`SELECT value FROM guardian_meta WHERE key=?`, key).Scan(&value)
	return value, notFound(err)
}

func (s *Store) PutMeta(key, value string) error {
	_, err := s.db.Exec(`INSERT INTO guardian_meta(key, value) VALUES(?,?)
ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, value)
	return err
}

func (s *Store) DeleteMeta(key string) error {
	_, err := s.db.Exec(`DELETE FROM guardian_meta WHERE key=?`, key)
	return err
}
