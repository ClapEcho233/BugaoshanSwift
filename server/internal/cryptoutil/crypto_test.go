package cryptoutil

import (
	"bytes"
	"strings"
	"testing"
)

func TestSealOpenRoundTrip(t *testing.T) {
	key := make([]byte, 32)
	sealed, err := Seal([]byte("机密密码"), key)
	if err != nil {
		t.Fatalf("Seal: %v", err)
	}
	opened, err := Open(sealed, key)
	if err != nil || string(opened) != "机密密码" {
		t.Fatalf("Open: %v %q", err, opened)
	}
}

func TestOpenWrongKey(t *testing.T) {
	key1, key2 := make([]byte, 32), make([]byte, 32)
	key2[0] = 1
	sealed, _ := Seal([]byte("x"), key1)
	if _, err := Open(sealed, key2); err != ErrDecrypt {
		t.Errorf("错钥应报 ErrDecrypt, got %v", err)
	}
}

func TestEnvelopeRoundTripAndRotate(t *testing.T) {
	kek1, kek2 := make([]byte, 32), make([]byte, 32)
	kek2[31] = 9
	env, err := SealEnvelope([]byte("SCU-密码-123"), kek1)
	if err != nil {
		t.Fatalf("SealEnvelope: %v", err)
	}
	if bytes.Equal(env.EncDEK, env.Body) {
		t.Fatal("DEK 密文与正文不应相同")
	}
	got, err := OpenEnvelope(env, kek1)
	if err != nil || string(got) != "SCU-密码-123" {
		t.Fatalf("OpenEnvelope: %v %q", err, got)
	}
	// 轮换
	rotated, err := RotateEnvelope(env, kek1, kek2)
	if err != nil {
		t.Fatalf("Rotate: %v", err)
	}
	got, err = OpenEnvelope(rotated, kek2)
	if err != nil || string(got) != "SCU-密码-123" {
		t.Fatalf("轮换后解密: %v %q", err, got)
	}
	if _, err := OpenEnvelope(env, kek2); err != ErrDecrypt {
		t.Error("旧信封不应能用新 KEK 打开")
	}
}

func TestPasswordHashVerify(t *testing.T) {
	encoded, err := HashPassword("s3cret-服务密码")
	if err != nil {
		t.Fatalf("Hash: %v", err)
	}
	if !strings.HasPrefix(encoded, "$argon2id$v=19$") {
		t.Errorf("编码前缀错误: %s", encoded)
	}
	if !VerifyPassword(encoded, "s3cret-服务密码") {
		t.Error("正确密码应通过")
	}
	if VerifyPassword(encoded, "wrong") {
		t.Error("错误密码不应通过")
	}
	if VerifyPassword("garbage", "x") {
		t.Error("垃圾编码不应通过")
	}
}

func TestTokenHash(t *testing.T) {
	tok := NewToken()
	if len(tok) < 40 {
		t.Errorf("令牌过短: %s", tok)
	}
	if NewToken() == tok {
		t.Error("令牌不应重复")
	}
	h1, h2 := HashToken(tok), HashToken(tok)
	if h1 != h2 || len(h1) != 64 {
		t.Errorf("哈希不稳定: %s %s", h1, h2)
	}
}

func TestInviteCode(t *testing.T) {
	code := NewInviteCode()
	if len(code) != 8 {
		t.Fatalf("邀请码长度 = %d", len(code))
	}
	if NewInviteCode() == code {
		t.Error("邀请码不应重复")
	}
}
