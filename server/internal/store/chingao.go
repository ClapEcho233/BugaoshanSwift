package store

import (
	"database/sql"
	"encoding/json"
	"errors"
)

var ErrConflict = errors.New("已有运动正在执行，或请求标识已被使用")

func (s *Store) migrateChingao() error {
	_, err := s.db.Exec(`
CREATE TABLE IF NOT EXISTS chingao_credentials (
 id INTEGER PRIMARY KEY CHECK(id=1), username TEXT NOT NULL, principal TEXT NOT NULL,
 enc_dek BLOB NOT NULL, body BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS chingao_config (id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS chingao_device (id INTEGER PRIMARY KEY CHECK(id=1), imei TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS chingao_routes (id TEXT PRIMARY KEY, data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS chingao_runs (
 id TEXT PRIMARY KEY, request_key TEXT NOT NULL UNIQUE, state TEXT NOT NULL, data TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_chingao_one_active ON chingao_runs((1))
 WHERE state IN ('preparing','running','submitting','verifying');
`)
	return err
}

type ChingaoCredentials struct {
	Username, Principal string
	EncDEK, Body        []byte
}

// GetChingaoDeviceID 读取持久化设备标识；不存在时创建并写回（官方 imei 是设备级稳定值）。
func (s *Store) GetChingaoDeviceID(generate func() string) (string, error) {
	var imei string
	err := s.db.QueryRow(`SELECT imei FROM chingao_device WHERE id=1`).Scan(&imei)
	if err == nil && imei != "" {
		return imei, nil
	}
	if err != nil && err != sql.ErrNoRows {
		return "", err
	}
	imei = generate()
	if imei == "" {
		return "", errors.New("设备标识生成失败")
	}
	if _, err = s.db.Exec(`INSERT INTO chingao_device VALUES(1,?) ON CONFLICT(id) DO NOTHING`, imei); err != nil {
		return "", err
	}
	if err = s.db.QueryRow(`SELECT imei FROM chingao_device WHERE id=1`).Scan(&imei); err != nil {
		return "", err
	}
	return imei, nil
}

func (s *Store) PutChingaoCredentials(c ChingaoCredentials) error {
	_, err := s.db.Exec(`INSERT INTO chingao_credentials VALUES(1,?,?,?,?)
ON CONFLICT(id) DO UPDATE SET username=excluded.username, principal=excluded.principal,
 enc_dek=excluded.enc_dek, body=excluded.body`, c.Username, c.Principal, c.EncDEK, c.Body)
	return err
}

func (s *Store) GetChingaoCredentials() (*ChingaoCredentials, error) {
	var c ChingaoCredentials
	err := s.db.QueryRow(`SELECT username,principal,enc_dek,body FROM chingao_credentials WHERE id=1`).Scan(
		&c.Username, &c.Principal, &c.EncDEK, &c.Body)
	return &c, notFound(err)
}

func notFound(err error) error {
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	}
	return err
}

func (s *Store) PutChingaoConfig(data json.RawMessage) error {
	_, err := s.db.Exec(`INSERT INTO chingao_config VALUES(1,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data`, string(data))
	return err
}

func (s *Store) GetChingaoConfig() (json.RawMessage, error) {
	var raw string
	err := s.db.QueryRow(`SELECT data FROM chingao_config WHERE id=1`).Scan(&raw)
	return json.RawMessage(raw), notFound(err)
}

func (s *Store) PutChingaoRoute(id string, data json.RawMessage) error {
	_, err := s.db.Exec(`INSERT INTO chingao_routes(id,data) VALUES(?,?)`, id, string(data))
	return err
}

func (s *Store) GetChingaoRoute(id string) (json.RawMessage, error) {
	var raw string
	err := s.db.QueryRow(`SELECT data FROM chingao_routes WHERE id=?`, id).Scan(&raw)
	return json.RawMessage(raw), notFound(err)
}

func (s *Store) ListChingaoRoutes() ([]json.RawMessage, error) {
	rows, err := s.db.Query(`SELECT data FROM chingao_routes ORDER BY rowid DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []json.RawMessage{}
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return nil, err
		}
		out = append(out, json.RawMessage(raw))
	}
	return out, rows.Err()
}

func (s *Store) DeleteChingaoRoute(id string) error {
	result, err := s.db.Exec(`DELETE FROM chingao_routes WHERE id=?`, id)
	if err != nil {
		return err
	}
	if n, _ := result.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// ChingaoRun 的载荷只供后台恢复，不出现在普通 API 响应中。
// 已入库待审核（checkStatus=0）的任务由后台按 NextReviewAt 只读跟进运动列表，0 表示不再跟进。
type ChingaoRun struct {
	ID            string                 `json:"id"`
	RequestKey    string                 `json:"request_key"`
	Source        string                 `json:"source"`
	State         string                 `json:"state"`
	Principal     string                 `json:"principal"`
	SportID       string                 `json:"sport_id"`
	CreatedAt     int64                  `json:"created_at"`
	BeginAt       int64                  `json:"begin_at"`
	EndAt         int64                  `json:"end_at"`
	UpdatedAt     int64                  `json:"updated_at"`
	NextCheckAt   int64                  `json:"next_check_at"`
	Checks        int                    `json:"checks"`
	NextReviewAt  int64                  `json:"next_review_at,omitempty"`
	ReviewChecks  int                    `json:"review_checks,omitempty"`
	Error         string                 `json:"error"`
	SensorState   string                 `json:"sensor_state"`
	Result        json.RawMessage        `json:"result,omitempty"`
	Payload       json.RawMessage        `json:"payload,omitempty"`
	SensorPayload json.RawMessage        `json:"sensor_payload,omitempty"`
	Diagnostics   *ChingaoRunDiagnostics `json:"diagnostics,omitempty"`
}

// ChingaoRunDiagnostics 保留各阶段证据；后续列表查询不会覆盖保存接口的原始结果。
// 不记录账号密码、令牌或 HTTP 请求头。完整传感器数据独立保存在 SensorPayload，普通 API 隐藏。
type ChingaoRunDiagnostics struct {
	Inputs                json.RawMessage `json:"inputs,omitempty"`
	PayloadSHA256         string          `json:"payload_sha256"`
	SensorSHA256          string          `json:"sensor_sha256,omitempty"`
	SportsIDRequestedAt   int64           `json:"sports_id_requested_at,omitempty"`
	SportsIDReceivedAt    int64           `json:"sports_id_received_at,omitempty"`
	PayloadPreparedAt     int64           `json:"payload_prepared_at,omitempty"`
	IssueError            string          `json:"issue_error,omitempty"` // 结束序列 issue 请求失败（不阻断提交）
	PrejudgeStartedAt     int64           `json:"prejudge_started_at,omitempty"`
	PrejudgeFinishedAt    int64           `json:"prejudge_finished_at,omitempty"`
	PrejudgeResult        json.RawMessage `json:"prejudge_result,omitempty"`
	PrejudgeError         string          `json:"prejudge_error,omitempty"`
	SaveStartedAt         int64           `json:"save_started_at,omitempty"`
	SaveFinishedAt        int64           `json:"save_finished_at,omitempty"`
	SaveResult            json.RawMessage `json:"save_result,omitempty"`
	SaveError             string          `json:"save_error,omitempty"`
	SensorStartedAt       int64           `json:"sensor_started_at,omitempty"`
	SensorFinishedAt      int64           `json:"sensor_finished_at,omitempty"`
	SensorError           string          `json:"sensor_error,omitempty"`
	FirstRecordObservedAt int64           `json:"first_record_observed_at,omitempty"`
	ReviewObservedAt      int64           `json:"review_observed_at,omitempty"` // 后台跟进首次看到审核结果
}

func (s *Store) InsertChingaoRun(run *ChingaoRun) error {
	data, err := json.Marshal(run)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO chingao_runs(id,request_key,state,data) VALUES(?,?,?,?)`, run.ID, run.RequestKey, run.State, string(data))
	// SQLite 扩展错误码的低八位为约束错误 SQLITE_CONSTRAINT(19)。
	var coded interface{ Code() int }
	if errors.As(err, &coded) && coded.Code()&255 == 19 {
		return ErrConflict
	}
	return err
}

// UpdateChingaoRun 先比较旧状态再写入，只有成功认领 submitting 的执行者可发出保存请求。
func (s *Store) UpdateChingaoRun(run *ChingaoRun, expected string) error {
	data, err := json.Marshal(run)
	if err != nil {
		return err
	}
	result, err := s.db.Exec(`UPDATE chingao_runs SET state=?,data=? WHERE id=? AND state=?`, run.State, string(data), run.ID, expected)
	if err != nil {
		return err
	}
	if n, _ := result.RowsAffected(); n != 1 {
		return ErrConflict
	}
	return nil
}

func (s *Store) GetChingaoRun(id string) (*ChingaoRun, error) {
	return scanChingaoRun(s.db.QueryRow(`SELECT data FROM chingao_runs WHERE id=?`, id))
}

func (s *Store) ChingaoRunByKey(key string) (*ChingaoRun, error) {
	return scanChingaoRun(s.db.QueryRow(`SELECT data FROM chingao_runs WHERE request_key=?`, key))
}

func (s *Store) ActiveChingaoRun() (*ChingaoRun, error) {
	return scanChingaoRun(s.db.QueryRow(`SELECT data FROM chingao_runs WHERE state IN ('preparing','running','submitting','verifying') LIMIT 1`))
}

func scanChingaoRun(row interface{ Scan(...any) error }) (*ChingaoRun, error) {
	var raw string
	if err := row.Scan(&raw); err != nil {
		return nil, notFound(err)
	}
	var run ChingaoRun
	err := json.Unmarshal([]byte(raw), &run)
	return &run, err
}

func (s *Store) ListChingaoRuns(limit int) ([]ChingaoRun, error) {
	if limit < 1 || limit > 100 {
		limit = 30
	}
	rows, err := s.db.Query(`SELECT data FROM chingao_runs ORDER BY rowid DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ChingaoRun{}
	for rows.Next() {
		run, err := scanChingaoRun(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *run)
	}
	return out, rows.Err()
}

// ChingaoRunsInState 按创建先后倒序列出某一终态的任务，供后台跟进审核结果。
func (s *Store) ChingaoRunsInState(state string, limit int) ([]ChingaoRun, error) {
	rows, err := s.db.Query(`SELECT data FROM chingao_runs WHERE state=? ORDER BY rowid DESC LIMIT ?`, state, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ChingaoRun{}
	for rows.Next() {
		run, err := scanChingaoRun(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *run)
	}
	return out, rows.Err()
}

func (s *Store) ClearChingao() error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, table := range []string{"chingao_credentials", "chingao_config", "chingao_routes", "chingao_runs"} {
		if _, err := tx.Exec("DELETE FROM " + table); err != nil {
			return err
		}
	}
	return tx.Commit()
}
