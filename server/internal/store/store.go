// Package store SQLite 存储（单用户模式：凭据/守护/设备/样本各为单行，
// 无用户与注册体系——认证由首次连接协商出的设备密钥完成，见 api 包）。
// 样本表与客户端 GRDB 侧 balance_records 同构。驱动 modernc.org/sqlite（纯 Go，免 CGO）。
package store

import (
	"database/sql"
	"errors"
	"time"

	_ "modernc.org/sqlite"
)

var ErrNotFound = errors.New("store: 记录不存在")

// SingleUserID 单用户模式的固定内部 ID（表结构保留 user_id 列以减少扰动，恒为 1）
const SingleUserID int64 = 1

// Store 线程安全（database/sql 连接池；SQLite 单写多读，busy_timeout 兜并发）
type Store struct {
	db *sql.DB
}

func Open(path string) (*Store, error) {
	db, err := sql.Open("sqlite", path+"?_pragma=busy_timeout(5000)&_pragma=journal_mode(WAL)&_pragma=foreign_keys(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1) // modernc/sqlite 单写者模型，串行化最稳
	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.db.Close() }

func (s *Store) migrate() error {
	_, err := s.db.Exec(`
CREATE TABLE IF NOT EXISTS guardian_sessions (
	key_hash TEXT PRIMARY KEY,
	scu_username TEXT NOT NULL,
	device_id TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	expires_at INTEGER NOT NULL,
	UNIQUE(scu_username, device_id)
);
CREATE TABLE IF NOT EXISTS credentials (
	user_id INTEGER PRIMARY KEY,
	scu_username TEXT NOT NULL,
	enc_dek BLOB NOT NULL,
	enc_password BLOB NOT NULL,
	updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS watches (
	user_id INTEGER PRIMARY KEY,
	cus_no TEXT NOT NULL,
	cus_name TEXT NOT NULL,
	school_code TEXT NOT NULL DEFAULT '',
	school_name TEXT NOT NULL DEFAULT '',
	reg_code TEXT NOT NULL DEFAULT '',
	reg_name TEXT NOT NULL DEFAULT '',
	unit_code TEXT NOT NULL DEFAULT '',
	unit_name TEXT NOT NULL DEFAULT '',
	room_no TEXT NOT NULL DEFAULT '',
	room_key TEXT NOT NULL,
	types TEXT NOT NULL DEFAULT '[1,2]',
	threshold_yuan REAL NOT NULL DEFAULT 20,
	updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS devices (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	user_id INTEGER NOT NULL,
	apns_token TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	UNIQUE(user_id, apns_token)
);
CREATE TABLE IF NOT EXISTS samples (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	user_id INTEGER NOT NULL,
	room_key TEXT NOT NULL,
	type INTEGER NOT NULL,
	ts INTEGER NOT NULL,
	balance REAL NOT NULL,
	price REAL NOT NULL,
	source TEXT NOT NULL DEFAULT 'cloud'
);
CREATE INDEX IF NOT EXISTS idx_samples_user_type_ts ON samples(user_id, type, ts);
CREATE TABLE IF NOT EXISTS audit_log (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	ts INTEGER NOT NULL,
	user_id INTEGER,
	event TEXT NOT NULL,
	detail TEXT NOT NULL DEFAULT ''
);
-- 多用户旧版残留表（单用户化迁移）
DROP TABLE IF EXISTS tokens;
DROP TABLE IF EXISTS invites;
DROP TABLE IF EXISTS users;
`)
	if err != nil {
		return err
	}
	return s.migrateChingao()
}

func nowMs() int64 { return time.Now().UnixMilli() }

// MARK: - 凭据（信封）

type Credentials struct {
	UserID      int64
	SCUUsername string
	EncDEK      []byte
	EncPassword []byte
	UpdatedAt   int64
}

func (s *Store) PutCredentials(c *Credentials) error {
	_, err := s.db.Exec(`
INSERT INTO credentials(user_id, scu_username, enc_dek, enc_password, updated_at)
VALUES(?,?,?,?,?)
ON CONFLICT(user_id) DO UPDATE SET
	scu_username=excluded.scu_username,
	enc_dek=excluded.enc_dek,
	enc_password=excluded.enc_password,
	updated_at=excluded.updated_at`,
		SingleUserID, c.SCUUsername, c.EncDEK, c.EncPassword, nowMs())
	return err
}

func (s *Store) GetCredentials() (*Credentials, error) {
	row := s.db.QueryRow(
		`SELECT user_id, scu_username, enc_dek, enc_password, updated_at FROM credentials WHERE user_id=?`, SingleUserID)
	var c Credentials
	if err := row.Scan(&c.UserID, &c.SCUUsername, &c.EncDEK, &c.EncPassword, &c.UpdatedAt); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &c, nil
}

// MARK: - 守护配置

type Watch struct {
	UserID        int64
	CusNo         string
	CusName       string
	SchoolCode    string
	SchoolName    string
	RegCode       string
	RegName       string
	UnitCode      string
	UnitName      string
	RoomNo        string
	RoomKey       string
	Types         string // JSON 数组，如 "[1,2]"
	ThresholdYuan float64
	UpdatedAt     int64
}

func (s *Store) PutWatch(w *Watch) error {
	_, err := s.db.Exec(`
INSERT INTO watches(user_id, cus_no, cus_name, school_code, school_name, reg_code, reg_name,
	unit_code, unit_name, room_no, room_key, types, threshold_yuan, updated_at)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(user_id) DO UPDATE SET
	cus_no=excluded.cus_no, cus_name=excluded.cus_name,
	school_code=excluded.school_code, school_name=excluded.school_name,
	reg_code=excluded.reg_code, reg_name=excluded.reg_name,
	unit_code=excluded.unit_code, unit_name=excluded.unit_name,
	room_no=excluded.room_no, room_key=excluded.room_key,
	types=excluded.types, threshold_yuan=excluded.threshold_yuan,
	updated_at=excluded.updated_at`,
		SingleUserID, w.CusNo, w.CusName, w.SchoolCode, w.SchoolName, w.RegCode, w.RegName,
		w.UnitCode, w.UnitName, w.RoomNo, w.RoomKey, w.Types, w.ThresholdYuan, nowMs())
	return err
}

func (s *Store) GetWatch() (*Watch, error) {
	row := s.db.QueryRow(`
SELECT user_id, cus_no, cus_name, school_code, school_name, reg_code, reg_name,
	unit_code, unit_name, room_no, room_key, types, threshold_yuan, updated_at
FROM watches WHERE user_id=?`, SingleUserID)
	var w Watch
	if err := row.Scan(&w.UserID, &w.CusNo, &w.CusName, &w.SchoolCode, &w.SchoolName,
		&w.RegCode, &w.RegName, &w.UnitCode, &w.UnitName, &w.RoomNo, &w.RoomKey,
		&w.Types, &w.ThresholdYuan, &w.UpdatedAt); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &w, nil
}

// ActiveWatchUsers 凭据与守护配置齐备时返回唯一用户（调度器装载名单）
func (s *Store) ActiveWatchUsers() ([]int64, error) {
	var n int
	err := s.db.QueryRow(`
SELECT COUNT(*) FROM (
	SELECT 1 FROM watches w JOIN credentials c ON c.user_id = w.user_id
)`).Scan(&n)
	if err != nil || n == 0 {
		return nil, err
	}
	return []int64{SingleUserID}, nil
}

// MARK: - 设备

func (s *Store) PutDevice(apnsToken string) error {
	_, err := s.db.Exec(`
INSERT INTO devices(user_id, apns_token, created_at) VALUES(?,?,?)
ON CONFLICT(user_id, apns_token) DO UPDATE SET created_at=excluded.created_at`,
		SingleUserID, apnsToken, nowMs())
	return err
}

func (s *Store) ListDevices() ([]string, error) {
	rows, err := s.db.Query(`SELECT apns_token FROM devices WHERE user_id=?`, SingleUserID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var tok string
		if err := rows.Scan(&tok); err != nil {
			return nil, err
		}
		out = append(out, tok)
	}
	return out, rows.Err()
}

// MARK: - 样本

type Sample struct {
	ID      int64
	UserID  int64
	RoomKey string
	Type    int
	Ts      int64 // 毫秒
	Balance float64
	Price   float64
	Source  string
}

func (s *Store) InsertSample(sm *Sample) error {
	res, err := s.db.Exec(`
INSERT INTO samples(user_id, room_key, type, ts, balance, price, source)
VALUES(?,?,?,?,?,?,?)`,
		SingleUserID, sm.RoomKey, sm.Type, sm.Ts, sm.Balance, sm.Price, sm.Source)
	if err != nil {
		return err
	}
	sm.ID, _ = res.LastInsertId()
	return nil
}

func (s *Store) GetSamples(typ int, since int64, limit int) ([]Sample, error) {
	rows, err := s.db.Query(`
SELECT id, user_id, room_key, type, ts, balance, price, source
FROM samples WHERE user_id=? AND type=? AND ts>? ORDER BY ts ASC LIMIT ?`,
		SingleUserID, typ, since, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Sample
	for rows.Next() {
		var sm Sample
		if err := rows.Scan(&sm.ID, &sm.UserID, &sm.RoomKey, &sm.Type, &sm.Ts, &sm.Balance, &sm.Price, &sm.Source); err != nil {
			return nil, err
		}
		out = append(out, sm)
	}
	return out, rows.Err()
}

func (s *Store) LastSampleTs() (int64, error) {
	var ts sql.NullInt64
	err := s.db.QueryRow(`SELECT MAX(ts) FROM samples WHERE user_id=?`, SingleUserID).Scan(&ts)
	if err != nil {
		return 0, err
	}
	return ts.Int64, nil
}

func (s *Store) PruneSamplesBefore(thresholdMs int64) (int64, error) {
	res, err := s.db.Exec(`DELETE FROM samples WHERE ts < ?`, thresholdMs)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

// MARK: - 注销（App 端「删除服务器全部数据」）

// ClearAccount 清空凭据、守护数据与全部连接会话。
func (s *Store) ClearAccount() error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, table := range []string{"guardian_sessions", "credentials", "watches", "devices", "samples", "chingao_credentials", "chingao_config", "chingao_routes", "chingao_runs"} {
		if _, err := tx.Exec("DELETE FROM " + table); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// MARK: - 审计

type AuditEntry struct {
	ID     int64
	Ts     int64
	UserID int64 // 可空
	Event  string
	Detail string
}

func (s *Store) Audit(userID int64, event, detail string) {
	_, _ = s.db.Exec(`INSERT INTO audit_log(ts, user_id, event, detail) VALUES(?,?,?,?)`,
		nowMs(), userID, event, detail)
}

func (s *Store) TailAudit(n int) ([]AuditEntry, error) {
	rows, err := s.db.Query(`SELECT id, ts, user_id, event, detail FROM audit_log ORDER BY id DESC LIMIT ?`, n)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AuditEntry
	for rows.Next() {
		var e AuditEntry
		if err := rows.Scan(&e.ID, &e.Ts, &e.UserID, &e.Event, &e.Detail); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// Backup 在线备份（VACUUM INTO 生成一致快照，WAL 安全）
func (s *Store) Backup(destPath string) error {
	_, err := s.db.Exec(`VACUUM INTO ?`, destPath)
	return err
}
