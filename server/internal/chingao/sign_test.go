package chingao

import (
	"crypto/aes"
	"encoding/base64"
	"net/url"
	"testing"
)

const testSecret = "AAAANCo3DrRla1lc58i3u3zDDGii9ooYgLezmZEI6ls+W72s/SnGjlk+fxqTRBJk9Pz8cw=="

func TestSeg1ReferenceVectors(t *testing.T) {
	// 向量来自提供的 Python seg1 实现。
	for _, vector := range []struct{ input, output uint64 }{
		{0, 0},
		{1600000000000, 4361652316675290546},
		{1791987078000, 3671542319119185268},
		{1900000000000, 10782232367860624683},
		{18446744073709551615, 13029008266876403067},
	} {
		if actual := seg1(vector.input); actual != vector.output {
			t.Errorf("seg1(%d) = %d, want %d", vector.input, actual, vector.output)
		}
	}
}

func TestSigningReferenceVectors(t *testing.T) {
	// 向量按参考哈希配方及 OpenSSL AES-CBC 解密结果独立计算。
	for _, vector := range []struct{ path, business, sign string }{
		{"/api/l/v7/sportsId", "", "8fdb715ad6e3106e53965df28a8493a4b92896scee788b3df28b4f8752t011091293b"},
		{"/api/l/v6/sporttype", "gender1uid123", "1c209d0f6cd6195aa353b7d3cb1f9da6edc397sc063cacdbf996c58c58te74f21ef88"},
		{"/api/l/v7/savesports", "jsonsportsABC def/ghi==", "c91e34bdc45313107146f71c8e1995a80fff98s50984b1c2bd215210a3t1cb46b91c2"},
	} {
		sign, timestamp, client, err := signedHeaders(testSecret, vector.path, vector.business, 1791987078000)
		if err != nil {
			t.Fatal(err)
		}
		if sign != vector.sign || timestamp != "3671542319119185268" {
			t.Errorf("signing %s: %q, %q", vector.path, sign, timestamp)
		}
		if plain := decryptTestECB(t, client, []byte(testSecret[:16])); string(plain) != `{"heap":"0","root":"0","t":"1791987078000"}` {
			t.Errorf("client plaintext = %s", plain)
		}
	}
}

func TestPasswordEncryptionReferenceVector(t *testing.T) {
	actual, err := encryptECB([]byte("test-password"), []byte(passwordKey))
	if err != nil {
		t.Fatal(err)
	}
	if actual != "zxR9LAyWx0azQIePFPOrXw==" { // OpenSSL AES-128-ECB, PKCS7.
		t.Fatalf("password ciphertext = %q", actual)
	}
}

func TestSigningCanonicalization(t *testing.T) {
	query := queryString(url.Values{"uid": {"a+b c"}, "gender": {"1"}})
	if query != "gender=1&uid=a%2Bb%20c" {
		t.Fatalf("query = %q", query)
	}
	if value := querySignValues("uid=a%2Bb%20c&gender=1"); value != "gender1uida%2Bb%20c" {
		t.Fatalf("GET signature values = %q", value)
	}
	if value := sortedValues(url.Values{"jsonsports": {"ABC+def/ghi=="}}, true); value != "jsonsportsABC def/ghi==" {
		t.Fatalf("POST signature values = %q", value)
	}
}

func decryptTestECB(t *testing.T, encoded string, key []byte) []byte {
	t.Helper()
	ciphertext, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(ciphertext) == 0 || len(ciphertext)%aes.BlockSize != 0 {
		t.Fatalf("invalid encrypted fixture: %v", err)
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	for index := 0; index < len(ciphertext); index += aes.BlockSize {
		block.Decrypt(ciphertext[index:index+aes.BlockSize], ciphertext[index:index+aes.BlockSize])
	}
	padding := int(ciphertext[len(ciphertext)-1])
	if padding <= 0 || padding > aes.BlockSize {
		t.Fatal("invalid encrypted fixture padding")
	}
	for _, value := range ciphertext[len(ciphertext)-padding:] {
		if value != byte(padding) {
			t.Fatal("invalid encrypted fixture padding bytes")
		}
	}
	return ciphertext[:len(ciphertext)-padding]
}
