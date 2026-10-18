package config

import (
	"bytes"
	"encoding/base64"
	"os"
	"path/filepath"
	"testing"
)

func TestHTTPListenAddress(t *testing.T) {
	t.Setenv("GUARDIAN_ADDR", "")
	cfg, err := FromEnv(false)
	if err != nil || cfg.Addr != ":1896" {
		t.Fatalf("默认 HTTP 地址应为 :1896: cfg=%+v, err=%v", cfg, err)
	}
	t.Setenv("GUARDIAN_ADDR", "127.0.0.1:9000")
	cfg, err = FromEnv(false)
	if err != nil || cfg.Addr != "127.0.0.1:9000" {
		t.Fatalf("应保留显式监听地址: cfg=%+v, err=%v", cfg, err)
	}
}

func TestStudentIDMustBeExplicit(t *testing.T) {
	t.Setenv("GUARDIAN_STUDENT_ID", "")
	if _, err := FromEnv(true); err == nil {
		t.Fatal("未配置学号必须拒绝启动")
	}
	t.Setenv("GUARDIAN_STUDENT_ID", " 2025000000001 ")
	cfg, err := FromEnv(true)
	if err != nil || cfg.StudentID != "2025000000001" {
		t.Fatalf("学号读取失败: %v", err)
	}
}

func TestBootstrapOnlyKEKAndPreservesOldKey(t *testing.T) {
	t.Setenv("GUARDIAN_KEK", "")
	t.Setenv("GUARDIAN_TOKEN", "legacy-token-must-not-authenticate")
	cfg := &Config{DBPath: filepath.Join(t.TempDir(), "guardian.db")}
	generated, err := BootstrapState(cfg)
	if err != nil || !generated || len(cfg.KEK) != 32 {
		t.Fatal("应只生成加密主密钥")
	}
	data, _ := os.ReadFile(StateFilePath(cfg.DBPath))
	if bytes.Contains(data, []byte("TOKEN")) {
		t.Fatal("不得生成或持久化静态配对令牌")
	}
	oldKey := append([]byte(nil), cfg.KEK...)
	legacy := "GUARDIAN_KEK=" + base64.StdEncoding.EncodeToString(oldKey) + "\nGUARDIAN_TOKEN=old-token\n"
	if err := os.WriteFile(StateFilePath(cfg.DBPath), []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	restarted := &Config{DBPath: cfg.DBPath}
	generated, err = BootstrapState(restarted)
	if err != nil || generated || !bytes.Equal(oldKey, restarted.KEK) {
		t.Fatal("升级必须保留原 KEK，避免已有凭据不可解密")
	}
}
