package chingao

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"sort"
	"strconv"
	"strings"
)

const (
	appKey        = "azk3t4jrcfm5772t"
	passwordKey   = "6d3121b650e42855"
	loginSecret   = "262b6c001ea05beceb9d560be1dbf14f"
	mainSecret    = "6d3121b650e42855976d0f70dd2048e4"
	signingKeyHex = "ad8dad2869c5e017303e5f48858db3129bf4d07a47d85beaaaa9d26f436d232a"
)

func md5Hex(text string) string {
	sum := md5.Sum([]byte(text)) // 上游协议要求。
	return hex.EncodeToString(sum[:])
}

func legacySign(secret, path, business, timestamp string) string {
	return md5Hex(secret + path + business + timestamp + " " + secret)
}

func sortedValues(values url.Values, form bool) string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	var builder strings.Builder
	for _, key := range keys {
		for _, value := range values[key] {
			if form {
				value = strings.ReplaceAll(value, "+", " ")
			}
			builder.WriteString(key)
			builder.WriteString(value)
		}
	}
	return builder.String()
}

// queryString 按参考实现对 GET 参数进行百分号编码；表单签名使用原值并将 + 转为空格。
func queryString(values url.Values) string {
	return strings.ReplaceAll(values.Encode(), "+", "%20")
}

func querySignValues(query string) string {
	pairs := strings.Split(query, "&")
	sort.SliceStable(pairs, func(i, j int) bool {
		return strings.SplitN(pairs[i], "=", 2)[0] < strings.SplitN(pairs[j], "=", 2)[0]
	})
	var builder strings.Builder
	for _, pair := range pairs {
		if pair == "" {
			continue
		}
		key, value, _ := strings.Cut(pair, "=")
		builder.WriteString(key)
		builder.WriteString(value)
	}
	return builder.String()
}

func secretMaterial(secret string) ([]byte, error) {
	decoded, err := base64.StdEncoding.DecodeString(secret)
	if err != nil || len(decoded) != 52 {
		return nil, ErrAuth
	}
	key, _ := hex.DecodeString(signingKeyHex)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	material := make([]byte, 32)
	cipher.NewCBCDecrypter(block, decoded[4:20]).CryptBlocks(material, decoded[20:52])
	return material, nil
}

func signedHeaders(secret, path, business string, timestampMS int64) (sign, timestamp, client string, err error) {
	if timestampMS < 0 {
		return "", "", "", errors.New("invalid signing timestamp")
	}
	material, err := secretMaterial(secret)
	if err != nil {
		return "", "", "", err
	}
	var timestampBytes [8]byte
	binary.BigEndian.PutUint64(timestampBytes[:], uint64(timestampMS))
	base := make([]byte, 0, 72+len(path)+len(business))
	base = append(base, material...)
	base = append(base, path...)
	base = append(base, business...)
	base = append(base, timestampBytes[:]...)
	for index := len(material) - 1; index >= 0; index-- {
		base = append(base, material[index])
	}
	digest := sha256.Sum256(base)
	h := hex.EncodeToString(digest[:])
	sign = h[:12] + "1" + h[12:27] + "9" + h[27:34] + "9" + h[34:35] + "s" + h[35:54] + "t" + h[54:]
	timestamp = strconv.FormatUint(seg1(uint64(timestampMS)), 10)
	// 官方 3.0.1（DeviceUtils.m4593 + library/model/Client.java）的 client 头明文是
	// 全字符串字段 {"heap":"0","root":"0","t":"毫秒"}，键序 heap,root,t；
	// heap 仅在「进入过上传页后用户离开该页」时为 "1"，其余场景（含登录、上传序列）恒 "0"。
	clientJSON := []byte(fmt.Sprintf(`{"heap":"0","root":"0","t":%q}`, strconv.FormatInt(timestampMS, 10)))
	client, err = encryptECB(clientJSON, []byte(secret[:16]))
	return sign, timestamp, client, err
}

func encryptECB(plain, key []byte) (string, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", errors.New("invalid encryption key")
	}
	padding := aes.BlockSize - len(plain)%aes.BlockSize
	padded := make([]byte, len(plain)+padding)
	copy(padded, plain)
	for index := len(plain); index < len(padded); index++ {
		padded[index] = byte(padding)
	}
	for index := 0; index < len(padded); index += aes.BlockSize {
		block.Encrypt(padded[index:index+aes.BlockSize], padded[index:index+aes.BlockSize])
	}
	return base64.StdEncoding.EncodeToString(padded), nil
}

func encryptedPayload(payload json.RawMessage, secret string) (string, error) {
	if !json.Valid(payload) {
		return "", errors.New("invalid sport payload")
	}
	if len(secret) < 16 {
		return "", ErrAuth
	}
	return encryptECB(payload, []byte(secret[:16]))
}
