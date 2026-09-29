package gmsm

import (
	"encoding/base64"
	"testing"
)

// 真实服务端下发的公钥（2026-02 id.scu.edu.cn sm2_key 端点实测样本），
// 验证 wrapper 解析真实 key 格式（base64、04 前缀、65 字节）并完成加密。
func TestRealServerPublicKeySmoke(t *testing.T) {
	const realKey = "BEYjAkARkoGAeXFP9X/whU46TwS2iJurVVQJoEPF+qFRYpL94G5Ul8zeumcyCVv+NBnKgzL4uRh5zNhWbPAG1K0="
	cipher, err := EncryptWithBase64Key("smoke-test-密码", realKey)
	if err != nil {
		t.Fatalf("真实公钥加密失败: %v", err)
	}
	if len(cipher) < 44 { // base64 至少覆盖 04+C1+C3
		t.Fatalf("密文过短")
	}
	// 校验点确实在 sm2p256v1 曲线上（服务端公钥必须通过曲线校验）
	// 解码后即 04||x||y（65 字节），不再额外补前缀
	pub := hexEncode(mustDecodeB64(realKey))
	if !VerifyPublicKey(pub) {
		t.Fatal("真实服务端公钥未通过曲线校验")
	}
}

func mustDecodeB64(s string) []byte {
	out, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return out
}
