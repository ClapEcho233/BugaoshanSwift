// Package config 服务端配置：环境变量 + 零配置密钥自举（新用户只需一个域名即可起服）。
package config

import (
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type Config struct {
	// Addr HTTP 监听地址（默认 :8080，生产由 caddy 反代）
	Addr string
	// DBPath SQLite 路径（默认 ./guardian.db；容器内 /data/guardian.db）
	DBPath string
	// KEK 主密钥（32 字节）：加密凭据 DEK。
	// 为空时由 BootstrapState 自动生成并持久化（状态文件随数据卷保存）
	KEK []byte
	// Token 客户端配对令牌：单用户模式唯一的认证凭据（App「连接并验证」填写）。
	// 为空时由 BootstrapState 自动生成并持久化
	Token string
	// OCRURL 验证码识别 sidecar 地址
	OCRURL string
	// APNs 推送（可选：缺失时降级为日志推送，守护与告警逻辑照常）
	APNSKeyPath string
	APNSKeyID   string
	APNSTeamID  string
	APNSTopic   string
	// PollInterval 轮询间隔（默认 1h，测试可缩短）
	PollInterval time.Duration
	// AlertRearmMargin 告警滞回带（回到阈值+该值才重新武装，默认 5 元）
	AlertRearmMargin float64
	// SampleRetention 样本保留时长（默认 366 天）
	SampleRetention time.Duration
}

// FromEnv 从环境变量装配（KEK/Token 缺省留给 BootstrapState 自举）
func FromEnv(strict bool) (*Config, error) {
	c := &Config{
		Addr:             envOr("GUARDIAN_ADDR", ":8080"),
		DBPath:           envOr("GUARDIAN_DB", "guardian.db"),
		OCRURL:           envOr("GUARDIAN_OCR_URL", "http://127.0.0.1:8000"),
		APNSKeyPath:      os.Getenv("GUARDIAN_APNS_KEY_PATH"),
		APNSKeyID:        os.Getenv("GUARDIAN_APNS_KEY_ID"),
		APNSTeamID:       os.Getenv("GUARDIAN_APNS_TEAM_ID"),
		APNSTopic:        os.Getenv("GUARDIAN_APNS_TOPIC"),
		PollInterval:     time.Hour,
		AlertRearmMargin: 5,
		SampleRetention:  366 * 24 * time.Hour,
	}
	if v := os.Getenv("GUARDIAN_POLL_INTERVAL"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil {
			return nil, fmt.Errorf("GUARDIAN_POLL_INTERVAL 无效: %w", err)
		}
		c.PollInterval = d
	}
	return c, nil
}

// MARK: - 密钥自举

// BootstrapState 解析/生成 KEK 与配对令牌（零配置起服）：
// 优先级：进程环境变量 > 状态文件（GUARDIAN_DB 同目录 guardian.env，随数据卷持久化）> 现场生成并写回。
// didGenerate=true 表示首次部署新生成（调用方应提示用户查看令牌）。
// 安全取舍：状态文件与数据库同盘保存——自建单用户场景的便捷优先；
// 需要密钥不落盘的部署可显式设置 GUARDIAN_KEK/GUARDIAN_TOKEN 环境变量（优先级更高）。
func BootstrapState(c *Config) (didGenerate bool, err error) {
	if kek := os.Getenv("GUARDIAN_KEK"); kek != "" {
		if c.KEK, err = base64.StdEncoding.DecodeString(kek); err != nil || len(c.KEK) != 32 {
			return false, fmt.Errorf("GUARDIAN_KEK 必须是 32 字节 base64")
		}
	}
	if tok := os.Getenv("GUARDIAN_TOKEN"); len(tok) >= 16 {
		c.Token = tok
	}

	stateFile := StateFilePath(c.DBPath)
	if len(c.KEK) != 32 || len(c.Token) < 16 {
		_ = loadStateFile(stateFile, c)
	}
	if len(c.KEK) != 32 || len(c.Token) < 16 {
		if len(c.KEK) != 32 {
			c.KEK = randBytes(32)
		}
		if len(c.Token) < 16 {
			c.Token = base64.RawURLEncoding.EncodeToString(randBytes(24))
		}
		if err := saveStateFile(stateFile, c); err != nil {
			return false, fmt.Errorf("写入密钥状态文件失败: %w", err)
		}
		return true, nil
	}
	return false, nil
}

func StateFilePath(dbPath string) string {
	return filepath.Join(filepath.Dir(dbPath), "guardian.env")
}

// loadStateFile 读取既有状态文件（KEY=VALUE；环境变量已设的项不覆盖）
func loadStateFile(path string, c *Config) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, "GUARDIAN_") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		switch k {
		case "GUARDIAN_KEK":
			if len(c.KEK) != 32 {
				if kek, err := base64.StdEncoding.DecodeString(strings.TrimSpace(v)); err == nil && len(kek) == 32 {
					c.KEK = kek
				}
			}
		case "GUARDIAN_TOKEN":
			if len(c.Token) < 16 {
				c.Token = strings.TrimSpace(v)
			}
		}
	}
	return nil
}

func saveStateFile(path string, c *Config) error {
	kekB64 := base64.StdEncoding.EncodeToString(c.KEK)
	content := fmt.Sprintf("# guardian 自动生成的密钥（首启时创建）。删除此文件 = 全部凭据不可恢复\nGUARDIAN_KEK=%s\nGUARDIAN_TOKEN=%s\n", kekB64, c.Token)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	return os.WriteFile(path, []byte(content), 0o600)
}

// ReadToken 读取当前生效的配对令牌（admin token 命令用）：
// 环境变量 > 状态文件
func ReadToken(dbPath string) string {
	if tok := os.Getenv("GUARDIAN_TOKEN"); len(tok) >= 16 {
		return tok
	}
	var c Config
	_ = loadStateFile(StateFilePath(dbPath), &c)
	return c.Token
}

func randBytes(n int) []byte {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic("读取熵源失败: " + err.Error())
	}
	return b
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
