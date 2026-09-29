// Package cryptoutil 服务端加密工具：
//   - 信封加密：每用户随机 DEK 加密 SCU 密码，DEK 由主密钥 KEK 加密落库
//     （KEK 启动注入不落盘；密码明文只在解密瞬间存在于内存）
//   - 口令哈希 argon2id（服务账号密码）
//   - API 令牌生成与哈希（只存哈希，令牌本身只在签发时可见）
package cryptoutil

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"

	"golang.org/x/crypto/argon2"
)

var ErrDecrypt = errors.New("cryptoutil: 解密失败（密钥不符或数据损坏）")

// Seal AES-256-GCM 加密：nonce(12B) 前缀 + 密文。
func Seal(plaintext, key []byte) ([]byte, error) {
	if len(key) != 32 {
		return nil, fmt.Errorf("密钥必须 32 字节")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	return gcm.Seal(nonce, nonce, plaintext, nil), nil
}

func Open(ciphertext, key []byte) ([]byte, error) {
	if len(key) != 32 {
		return nil, fmt.Errorf("密钥必须 32 字节")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	if len(ciphertext) < gcm.NonceSize() {
		return nil, ErrDecrypt
	}
	nonce, data := ciphertext[:gcm.NonceSize()], ciphertext[gcm.NonceSize():]
	plaintext, err := gcm.Open(nil, nonce, data, nil)
	if err != nil {
		return nil, ErrDecrypt
	}
	return plaintext, nil
}

// Envelope 信封加密载荷：DEK(KEK 加密) + 密文(DEK 加密)
type Envelope struct {
	EncDEK []byte
	Body   []byte
}

// SealEnvelope 用 KEK 生成新 DEK 并加密明文
func SealEnvelope(plaintext, kek []byte) (*Envelope, error) {
	dek := make([]byte, 32)
	if _, err := rand.Read(dek); err != nil {
		return nil, err
	}
	encDEK, err := Seal(dek, kek)
	if err != nil {
		return nil, err
	}
	body, err := Seal(plaintext, dek)
	if err != nil {
		return nil, err
	}
	return &Envelope{EncDEK: encDEK, Body: body}, nil
}

// OpenEnvelope 解信封：KEK 解 DEK，DEK 解密文
func OpenEnvelope(env *Envelope, kek []byte) ([]byte, error) {
	dek, err := Open(env.EncDEK, kek)
	if err != nil {
		return nil, err
	}
	return Open(env.Body, dek)
}

// RotateEnvelope KEK 轮换：旧 KEK 解开，新 KEK 重封
func RotateEnvelope(env *Envelope, oldKEK, newKEK []byte) (*Envelope, error) {
	plaintext, err := OpenEnvelope(env, oldKEK)
	if err != nil {
		return nil, err
	}
	return SealEnvelope(plaintext, newKEK)
}

// MARK: - 口令哈希（argon2id，RFC 9106 推荐参数域 m=64MiB t=1 p=2 单人服务够用且防 GPU）

const (
	argonTime    = 1
	argonMemory  = 64 * 1024
	argonThreads = 2
	argonKeyLen  = 32
	argonSaltLen = 16
)

func HashPassword(password string) (string, error) {
	salt := make([]byte, argonSaltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	key := argon2.IDKey([]byte(password), salt, argonTime, argonMemory, argonThreads, argonKeyLen)
	return fmt.Sprintf("$argon2id$v=19$m=%d,t=%d,p=%d$%s$%s",
		argonMemory, argonTime, argonThreads,
		base64.RawStdEncoding.EncodeToString(salt),
		base64.RawStdEncoding.EncodeToString(key)), nil
}

func VerifyPassword(encoded, password string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[1] != "argon2id" || parts[2] != "v=19" {
		return false
	}
	var m uint32
	var t uint32
	var p uint8
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &m, &t, &p); err != nil {
		return false
	}
	salt, err := base64.RawStdEncoding.DecodeString(parts[4])
	if err != nil {
		return false
	}
	want, err := base64.RawStdEncoding.DecodeString(parts[5])
	if err != nil {
		return false
	}
	got := argon2.IDKey([]byte(password), salt, t, m, p, uint32(len(want)))
	return len(got) == len(want) && constantTimeEqual(got, want)
}

func constantTimeEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	var v byte
	for i := range a {
		v |= a[i] ^ b[i]
	}
	return v == 0
}

// MARK: - API 令牌

// NewToken 生成 256 位随机令牌（base64url，无填充）
func NewToken() string {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(buf)
}

// HashToken 令牌哈希（只落库哈希；令牌本体只在签发响应里出现一次）
func HashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// NewInviteCode 一次性邀请码（8 位 Crockford base32，去掉易混字符）
func NewInviteCode() string {
	const alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
	buf := make([]byte, 8)
	rand.Read(buf)
	for i := range buf {
		buf[i] = alphabet[int(buf[i])%len(alphabet)]
	}
	return string(buf)
}
