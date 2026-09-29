package gmsm

import (
	"encoding/base64"
	"math/big"
	"strings"
	"testing"
)

// 测试向量与断言自 BugaoshanSwiftTests/SM2Tests.swift 逐条移植，
// 保证 Go 实现与 iOS App 字节级一致。

const (
	testPrivateKey = "3945208F7B2144B13F36E38AC6D39F95889393692860B51A42FB81EF4DF7C5B8"
	testPublicKey  = "04" +
		"09F9DF311E5421A150DD7D161E4BC5C672179FAD1833FC076BB08FF356F35020" +
		"CCEA490CE26775A52DC6EA718CC1AA600AED05FBF35E084A6632F6072DA9AD13"
)

var fixedK, _ = new(big.Int).SetString(
	"59276E27D506861F1667F61776DBE6F4D2A1E1EAC5A0E7FE20C2C2B67F1B0A5F", 16)

// MARK: - SM3 标准向量（GB/T 32905-2016）

func TestSM3StandardVectorAbc(t *testing.T) {
	if got := SM3HashHex([]byte("abc")); got != "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0" {
		t.Errorf("SM3(abc) = %s", got)
	}
}

func TestSM3StandardVectorAbcd64(t *testing.T) {
	if got := SM3HashHex([]byte(strings.Repeat("abcd", 16))); got != "debe9ff92275b8a138604889c18e5a4d6fdb70e5387e5765293dcba39c0c5732" {
		t.Errorf("SM3(abcd×16) = %s", got)
	}
}

func TestSM3EmptyInput(t *testing.T) {
	if got := SM3Hash(nil); len(got) != 32 {
		t.Errorf("SM3(empty) 长度 = %d", len(got))
	}
}

// MARK: - 曲线

func TestBasePointOnCurve(t *testing.T) {
	if !VerifyPublicKey(
		"04" +
			"32C4AE2C1F1981195F9904466A39C9948FE30BBFF2660BE1715A4589334C74C7" +
			"BC3736A2F4F6779C59BDCEE36B692153D0A9877CC62A474002DF32E52139F0A0") {
		t.Error("基点应在曲线上")
	}
}

// GB/T 32918 附录 A.2 标准密钥对：私钥 → 公钥推导
func TestStandardKeyPairDerivation(t *testing.T) {
	expected := "04" +
		"09F9DF311E5421A150DD7D161E4BC5C672179FAD1833FC076BB08FF356F35020" +
		"CCEA490CE26775A52DC6EA718CC1AA600AED05FBF35E084A6632F6072DA9AD13"
	if got := strings.ToUpper(PublicKeyFromPrivateKey(testPrivateKey)); got != expected {
		t.Errorf("公钥推导 = %s", got)
	}
}

// MARK: - 加解密回环（固定 k 确定性）

func roundTrip(t *testing.T, plaintext string, mode int) {
	t.Helper()
	cipher, err := Encrypt([]byte(plaintext), testPublicKey, mode, fixedK)
	if err != nil {
		t.Fatalf("加密失败: %v", err)
	}
	decrypted, err := Decrypt(cipher, testPrivateKey, mode)
	if err != nil {
		t.Fatalf("解密失败: %v", err)
	}
	if string(decrypted) != plaintext {
		t.Errorf("回环 = %q, 期望 %q", decrypted, plaintext)
	}
}

func TestEncryptDecryptRoundTripC1C2C3(t *testing.T) {
	plaintext := "Hello不高山123!@#"
	cipher, err := Encrypt([]byte(plaintext), testPublicKey, C1C2C3, fixedK)
	if err != nil {
		t.Fatalf("加密失败: %v", err)
	}
	// C1(64) + C2(len) + C3(32)
	if len(cipher) != 64+len(plaintext)+32 {
		t.Errorf("密文长度 = %d", len(cipher))
	}
	roundTrip(t, plaintext, C1C2C3)
}

func TestEncryptDecryptRoundTripC1C3C2(t *testing.T) {
	roundTrip(t, "P@ssw0rd-测试", C1C3C2)
}

// 明文超过一个 KDF 块（32 字节），验证 ct 递增路径
func TestEncryptDecryptLongPlaintext(t *testing.T) {
	roundTrip(t, strings.Repeat("a1b2c3d4e5", 8), C1C2C3) // 40 字节
}

func TestDecryptRejectsTamperedCipher(t *testing.T) {
	cipher, err := Encrypt([]byte("secret"), testPublicKey, C1C2C3, fixedK)
	if err != nil {
		t.Fatalf("加密失败: %v", err)
	}
	cipher[len(cipher)-1] ^= 0x01 // 破坏 C3
	if _, err := Decrypt(cipher, testPrivateKey, C1C2C3); err != ErrCipher {
		t.Errorf("篡改密文应被拒绝, got %v", err)
	}
}

func TestRandomPrivateKeyRange(t *testing.T) {
	for i := 0; i < 20; i++ {
		k, err := RandomPrivateKey()
		if err != nil {
			t.Fatalf("随机私钥失败: %v", err)
		}
		if k.Sign() <= 0 || k.Cmp(n) >= 0 {
			t.Errorf("私钥越界: %s", k.Text(16))
		}
	}
}

// MARK: - 应用层包装（登录密码加密）

func TestWrapperOutputFormat(t *testing.T) {
	fullKey := append([]byte{0x04},
		append(leftPadBytes(mustBig("09F9DF311E5421A150DD7D161E4BC5C672179FAD1833FC076BB08FF356F35020"), 32),
			leftPadBytes(mustBig("CCEA490CE26775A52DC6EA718CC1AA600AED05FBF35E084A6632F6072DA9AD13"), 32)...)...)
	cipherBase64, err := EncryptWithBase64Key("myPassword123", base64.StdEncoding.EncodeToString(fullKey))
	if err != nil {
		t.Fatalf("包装加密失败: %v", err)
	}
	cipherBytes, err := base64.StdEncoding.DecodeString(cipherBase64)
	if err != nil {
		t.Fatalf("密文不是 base64: %v", err)
	}

	// 04 || C1(64) || C2(12) || C3(32)
	if len(cipherBytes) != 1+64+len("myPassword123")+32 {
		t.Errorf("密文字节数 = %d", len(cipherBytes))
	}
	if cipherBytes[0] != 0x04 {
		t.Errorf("首字节 = %#x, 期望 0x04", cipherBytes[0])
	}

	// 去掉 04 前缀后可解回
	stripped := cipherBytes[1:]
	decrypted, err := Decrypt(stripped, testPrivateKey, C1C2C3)
	if err != nil {
		t.Fatalf("解密失败: %v", err)
	}
	if string(decrypted) != "myPassword123" {
		t.Errorf("回环 = %q", decrypted)
	}
}

// 公钥不带 04 前缀（64 字节裸 x||y）时自动补前缀；非法前缀拒绝
func TestWrapperAddsMissingPrefix(t *testing.T) {
	bareKey := append(
		leftPadBytes(mustBig("09F9DF311E5421A150DD7D161E4BC5C672179FAD1833FC076BB08FF356F35020"), 32),
		leftPadBytes(mustBig("CCEA490CE26775A52DC6EA718CC1AA600AED05FBF35E084A6632F6072DA9AD13"), 32)...)

	if _, err := EncryptWithBase64Key("x", base64.StdEncoding.EncodeToString([]byte{0x05})); err == nil {
		t.Error("非法前缀应报错")
	}
	// 无前缀的合法裸公钥也能工作
	if _, err := EncryptWithBase64Key("x", base64.StdEncoding.EncodeToString(bareKey)); err != nil {
		t.Errorf("裸公钥应可用: %v", err)
	}
}

func mustBig(hexStr string) *big.Int {
	v, ok := new(big.Int).SetString(hexStr, 16)
	if !ok {
		panic("无效 hex: " + hexStr)
	}
	return v
}
