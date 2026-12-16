package store

import (
	"database/sql"
	"encoding/json"
	"errors"
)

// 抢课（xkguard）：队列与设置整体存一行 JSON（App 每次整体上传）；日志逐条存，同一句话连续出现时合并计数。
// 「删除服务器上的全部数据」一并清空（见 ClearAccount）。
func (s *Store) migrateXK() error {
	_, err := s.db.Exec(`
CREATE TABLE IF NOT EXISTS xk_state (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS xk_log (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	at INTEGER NOT NULL,
	kind TEXT NOT NULL,
	text TEXT NOT NULL,
	count INTEGER NOT NULL DEFAULT 1
);
`)
	return err
}

var xkTables = []string{"xk_state", "xk_log"}

// XKLogLimit 日志保留条数（与 App 本机抢课日志一致）
const XKLogLimit = 300

func (s *Store) GetXKState() (json.RawMessage, error) {
	var raw string
	err := s.db.QueryRow(`SELECT data FROM xk_state WHERE id=1`).Scan(&raw)
	return json.RawMessage(raw), notFound(err)
}

func (s *Store) PutXKState(data json.RawMessage) error {
	_, err := s.db.Exec(`INSERT INTO xk_state VALUES(1,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data`, string(data))
	return err
}

// XKLogEntry 抢课日志一条（at 毫秒；kind = info / success / warning / failure）
type XKLogEntry struct {
	ID    int64  `json:"id"`
	At    int64  `json:"at"`
	Kind  string `json:"kind"`
	Text  string `json:"text"`
	Count int    `json:"count"`
}

// AppendXKLog 追加一条；与最后一条同类同文时只把它的计数加一、时刻更新（退避中反复报同一个错时合并）
func (s *Store) AppendXKLog(at int64, kind, text string) (XKLogEntry, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return XKLogEntry{}, err
	}
	defer tx.Rollback()
	var last XKLogEntry
	err = tx.QueryRow(`SELECT id, kind, text, count FROM xk_log ORDER BY id DESC LIMIT 1`).
		Scan(&last.ID, &last.Kind, &last.Text, &last.Count)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return XKLogEntry{}, err
	}
	entry := XKLogEntry{At: at, Kind: kind, Text: text, Count: 1}
	if err == nil && last.Kind == kind && last.Text == text {
		entry.ID, entry.Count = last.ID, last.Count+1
		if _, err := tx.Exec(`UPDATE xk_log SET at=?, count=? WHERE id=?`, at, entry.Count, entry.ID); err != nil {
			return XKLogEntry{}, err
		}
	} else {
		res, err := tx.Exec(`INSERT INTO xk_log(at, kind, text) VALUES(?,?,?)`, at, kind, text)
		if err != nil {
			return XKLogEntry{}, err
		}
		entry.ID, _ = res.LastInsertId()
		if _, err := tx.Exec(`DELETE FROM xk_log WHERE id <= ?`, entry.ID-XKLogLimit); err != nil {
			return XKLogEntry{}, err
		}
	}
	return entry, tx.Commit()
}

// ListXKLog 最近 limit 条，新的在前
func (s *Store) ListXKLog(limit int) ([]XKLogEntry, error) {
	rows, err := s.db.Query(`SELECT id, at, kind, text, count FROM xk_log ORDER BY id DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []XKLogEntry{}
	for rows.Next() {
		var e XKLogEntry
		if err := rows.Scan(&e.ID, &e.At, &e.Kind, &e.Text, &e.Count); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

func (s *Store) ClearXKLog() error {
	_, err := s.db.Exec(`DELETE FROM xk_log`)
	return err
}
