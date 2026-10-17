package store

// ConnectGuardian 原子保存加密凭据及设备密钥摘要；密码更新时吊销旧会话。
// 不保存协商密钥明文。旧版数据库自动新增独立表，不改电费样本结构。
func (s *Store) ConnectGuardian(c *Credentials, deviceID, keyHash string, expiresAt int64, replace bool) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if replace {
		if _, err = tx.Exec(`DELETE FROM guardian_sessions`); err != nil {
			return err
		}
		_, err = tx.Exec(`INSERT INTO credentials(user_id,scu_username,enc_dek,enc_password,updated_at)
VALUES(?,?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET scu_username=excluded.scu_username,
enc_dek=excluded.enc_dek,enc_password=excluded.enc_password,updated_at=excluded.updated_at`,
			SingleUserID, c.SCUUsername, c.EncDEK, c.EncPassword, nowMs())
		if err != nil {
			return err
		}
	}
	if _, err = tx.Exec(`DELETE FROM guardian_sessions WHERE expires_at<=?`, nowMs()); err != nil {
		return err
	}
	_, err = tx.Exec(`INSERT INTO guardian_sessions(key_hash,scu_username,device_id,created_at,expires_at) VALUES(?,?,?,?,?)
ON CONFLICT(scu_username,device_id) DO UPDATE SET key_hash=excluded.key_hash,created_at=excluded.created_at,expires_at=excluded.expires_at`,
		keyHash, c.SCUUsername, deviceID, nowMs(), expiresAt)
	if err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) HasGuardianSession(keyHash, studentID string) bool {
	var count int
	err := s.db.QueryRow(`SELECT COUNT(*) FROM guardian_sessions s JOIN credentials c
ON c.scu_username=s.scu_username WHERE s.key_hash=? AND s.scu_username=? AND s.expires_at>?`,
		keyHash, studentID, nowMs()).Scan(&count)
	return err == nil && count == 1
}

func (s *Store) HasGuardianSessions(studentID string) bool {
	var count int
	err := s.db.QueryRow(`SELECT COUNT(*) FROM guardian_sessions WHERE scu_username=? AND expires_at>?`, studentID, nowMs()).Scan(&count)
	return err == nil && count > 0
}

type GuardianSession struct {
	DeviceID  string `json:"device_id"`
	CreatedAt int64  `json:"created_at"`
	ExpiresAt int64  `json:"expires_at"`
}

func (s *Store) GuardianSessions(studentID string) ([]GuardianSession, error) {
	rows, err := s.db.Query(`SELECT device_id,created_at,expires_at FROM guardian_sessions WHERE scu_username=? AND expires_at>? ORDER BY created_at,device_id`, studentID, nowMs())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	sessions := make([]GuardianSession, 0)
	for rows.Next() {
		var session GuardianSession
		if err := rows.Scan(&session.DeviceID, &session.CreatedAt, &session.ExpiresAt); err != nil {
			return nil, err
		}
		sessions = append(sessions, session)
	}
	return sessions, rows.Err()
}

func (s *Store) DeleteGuardianSession(studentID, deviceID string) error {
	_, err := s.db.Exec(`DELETE FROM guardian_sessions WHERE scu_username=? AND device_id=?`, studentID, deviceID)
	return err
}
