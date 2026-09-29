package gmsm

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"math/big"
)

// SM2 国密公钥加密（GB/T 32918.4，sm2p256v1），自 Swift 版 Core/Crypto/SM2.swift 移植。
// 密文排版支持 C1C2C3 / C1C3C2，C1 为 64 字节裸 x||y（无 04 前缀），与 dart_sm 输出一致。

const (
	C1C2C3 = 0
	C1C3C2 = 1
)

var (
	// sm2p256v1 曲线参数
	p, _  = new(big.Int).SetString("FFFFFFFEFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF00000000FFFFFFFFFFFFFFFF", 16)
	a, _  = new(big.Int).SetString("FFFFFFFEFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF00000000FFFFFFFFFFFFFFFC", 16)
	b, _  = new(big.Int).SetString("28E9FA9E9D9F5E344D5A9E4BCF6509A7F39789F515AB8F92DDBCBD414D940E93", 16)
	n, _  = new(big.Int).SetString("FFFFFFFEFFFFFFFFFFFFFFFFFFFFFFFF7203DF6B21C6052B53BBF40939D54123", 16)
	gx, _ = new(big.Int).SetString("32C4AE2C1F1981195F9904466A39C9948FE30BBFF2660BE1715A4589334C74C7", 16)
	gy, _ = new(big.Int).SetString("BC3736A2F4F6779C59BDCEE36B692153D0A9877CC62A474002DF32E52139F0A0", 16)
)

var G = Point{X: gx, Y: gy, Z: big.NewInt(1)}

var (
	ErrInvalidPublicKey = errors.New("gmsm: 无效公钥")
	ErrInfinityPoint    = errors.New("gmsm: 无穷远点")
	ErrRandomFailed     = errors.New("gmsm: 随机数生成失败")
	ErrCipher           = errors.New("gmsm: 密文校验失败")
)

// Point 是 Jacobian 坐标点；X/Y 为 nil 表示无穷远点。
type Point struct {
	X, Y, Z *big.Int
}

func (pt Point) IsInfinity() bool { return pt.X == nil && pt.Y == nil }

// Multiply 计算 k*pt（左到右二进制倍点累加；数学结果与 dart_sm 窗口法一致）。
func (pt Point) Multiply(k *big.Int) Point {
	if pt.IsInfinity() {
		return pt
	}
	if k.Sign() == 0 {
		return Point{}
	}
	q := Point{}
	for i := k.BitLen() - 1; i >= 0; i-- {
		q = q.Twice()
		if k.Bit(i) == 1 {
			q = q.Add(pt)
		}
	}
	return q
}

func (pt Point) negate() Point {
	if pt.Y == nil {
		return pt
	}
	return Point{X: pt.X, Y: new(big.Int).Mod(new(big.Int).Sub(p, pt.Y), p), Z: pt.Z}
}

// Add Jacobian 一般加法（dart_sm ECPointFp.add 移植，w1..w11 公式逐行对应）。
func (pt Point) Add(other Point) Point {
	if pt.IsInfinity() {
		return other
	}
	if other.IsInfinity() {
		return pt
	}
	x1, y1, z1 := pt.X, pt.Y, pt.Z
	x2, y2, z2 := other.X, other.Y, other.Z

	w1 := mulmod(x1, z2)
	w2 := mulmod(x2, z1)
	w3 := nonNegMod(new(big.Int).Sub(w1, w2), p)
	w4 := mulmod(y1, z2)
	w5 := mulmod(y2, z1)
	w6 := nonNegMod(new(big.Int).Sub(w4, w5), p)

	if w3.Sign() == 0 {
		if w6.Sign() == 0 {
			return pt.Twice()
		}
		return Point{}
	}

	w7 := mod(new(big.Int).Add(w1, w2), p)
	w8 := mulmod(z1, z2)
	w9 := mulmod(w3, w3)
	w10 := mulmod(w3, w9)
	w6sq := mulmod(w6, w6)
	w11 := nonNegMod(new(big.Int).Sub(mulmod(w8, w6sq), mulmod(w7, w9)), p)

	x3 := mulmod(w3, w11)
	w9w1 := mulmod(w9, w1)
	y3 := nonNegMod(new(big.Int).Sub(
		mulmod(w6, nonNegMod(new(big.Int).Sub(w9w1, w11), p)),
		mulmod(w4, w10)), p)
	z3 := mulmod(w10, w8)

	return Point{X: x3, Y: y3, Z: z3}
}

// Twice Jacobian 倍点（dart_sm ECPointFp.twice 移植）。
func (pt Point) Twice() Point {
	if pt.IsInfinity() {
		return pt
	}
	x1, y1, z1 := pt.X, pt.Y, pt.Z

	x1sq := mulmod(x1, x1)
	z1sq := mulmod(z1, z1)
	// w1 = 3x1² + a·z1²
	w1 := nonNegMod(new(big.Int).Add(
		new(big.Int).Mul(big.NewInt(3), x1sq),
		mulmod(a, z1sq)), p)
	w2 := mod(new(big.Int).Mul(y1, new(big.Int).Mul(big.NewInt(2), z1)), p)
	w3 := mulmod(y1, y1)
	w4 := mulmod(mulmod(w3, x1), z1)
	w5 := mulmod(w2, w2)
	w6 := nonNegMod(new(big.Int).Sub(mulmod(w1, w1), new(big.Int).Mul(big.NewInt(8), w4)), p)

	x3 := mulmod(w2, w6)
	inner := nonNegMod(new(big.Int).Sub(new(big.Int).Mul(big.NewInt(4), w4), w6), p)
	y3 := nonNegMod(new(big.Int).Sub(
		mulmod(w1, inner),
		new(big.Int).Mul(big.NewInt(2), mulmod(w5, w3))), p)
	z3 := mulmod(w2, w5)

	return Point{X: x3, Y: y3, Z: z3}
}

// mulmod 返回 x*y mod p。
func mulmod(x, y *big.Int) *big.Int {
	return new(big.Int).Mod(new(big.Int).Mul(x, y), p)
}

func mul(x, m *big.Int) *big.Int { return new(big.Int).Mul(x, m) }
func mod(x, m *big.Int) *big.Int { return new(big.Int).Mod(x, m) }

// nonNegMod 非负取模（Dart BigInt % 语义）。
func nonNegMod(x, m *big.Int) *big.Int {
	r := new(big.Int).Mod(x, m)
	if r.Sign() < 0 {
		r.Add(r, m)
	}
	return r
}

// affine 返回仿射坐标（x/z、y/z mod p）；无穷远点报错。
func (pt Point) affine() (*big.Int, *big.Int, error) {
	if pt.X == nil || pt.Y == nil || pt.Z == nil {
		return nil, nil, ErrInfinityPoint
	}
	inv := new(big.Int).ModInverse(pt.Z, p)
	if inv == nil {
		return nil, nil, ErrInfinityPoint
	}
	x := new(big.Int).Mod(new(big.Int).Mul(pt.X, inv), p)
	y := new(big.Int).Mod(new(big.Int).Mul(pt.Y, inv), p)
	return x, y, nil
}

// Encrypt 加密。返回字节布局：C1(64B, 无04前缀) + C2 + C3（c1c2c3）
// 或 C1 + C3 + C2（c1c3c2）。k 为 nil 时随机生成（生产）；测试注入固定 k。
func Encrypt(msg []byte, publicKeyHex string, cipherMode int, k *big.Int) ([]byte, error) {
	pub, err := DecodePoint(publicKeyHex)
	if err != nil {
		return nil, err
	}

	priv := k
	if priv == nil {
		priv, err = RandomPrivateKey()
		if err != nil {
			return nil, err
		}
	}

	// C1 = k*G
	c1Point := G.Multiply(priv)
	c1, err := pointToXYBytes(c1Point)
	if err != nil {
		return nil, err
	}

	// 共享点 p = k * Pb
	shared := pub.Multiply(priv)
	sx, sy, err := shared.affine()
	if err != nil {
		return nil, err
	}
	x2 := leftPadBytes(sx, 32)
	y2 := leftPadBytes(sy, 32)

	// C3 = SM3(x2 || M || y2)
	c3 := SM3Hash(concat(x2, msg, y2))

	// C2 = M XOR KDF(x2||y2, len)
	z := concat(x2, y2)
	c2 := make([]byte, len(msg))
	copy(c2, msg)
	xorKDFInPlace(c2, z)

	if cipherMode == C1C2C3 {
		return concat(c1, c2, c3), nil
	}
	return concat(c1, c3, c2), nil
}

// Decrypt 解密（C1 无 04 前缀、64 字节）。C3 校验失败返回 ErrCipher。
func Decrypt(cipher []byte, privateKeyHex string, cipherMode int) ([]byte, error) {
	d, ok := new(big.Int).SetString(privateKeyHex, 16)
	if !ok {
		return nil, ErrInvalidPublicKey
	}
	if len(cipher) < 96 {
		return nil, ErrCipher
	}

	c1Bytes := cipher[:64]
	var c3, c2 []byte
	if cipherMode == C1C2C3 {
		c3 = cipher[len(cipher)-32:]
		c2 = cipher[64 : len(cipher)-32]
	} else {
		c3 = cipher[64:96]
		c2 = cipher[96:]
	}

	c1Hex := "04" + hexEncode(c1Bytes)
	c1Point, err := DecodePoint(c1Hex)
	if err != nil {
		return nil, err
	}

	shared := c1Point.Multiply(d)
	sx, sy, err := shared.affine()
	if err != nil {
		return nil, err
	}
	x2 := leftPadBytes(sx, 32)
	y2 := leftPadBytes(sy, 32)

	msg := make([]byte, len(c2))
	copy(msg, c2)
	xorKDFInPlace(msg, concat(x2, y2))

	check := SM3Hash(concat(x2, msg, y2))
	for i := range check {
		if check[i] != c3[i] {
			return nil, ErrCipher
		}
	}
	return msg, nil
}

// RandomPrivateKey 生成 [1, n-1] 内随机私钥（dart_sm：随机位串后 % (n-1) + 1）。
func RandomPrivateKey() (*big.Int, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return nil, ErrRandomFailed
	}
	r := new(big.Int).SetBytes(buf)
	r.Mod(r, new(big.Int).Sub(n, big.NewInt(1)))
	r.Add(r, big.NewInt(1))
	return r, nil
}

// PublicKeyFromPrivateKey 由私钥推导公钥（130 hex，04 前缀）。
func PublicKeyFromPrivateKey(privateKeyHex string) string {
	d, _ := new(big.Int).SetString(privateKeyHex, 16)
	if d == nil {
		d = big.NewInt(0)
	}
	pub := G.Multiply(d)
	x, y, _ := pub.affine()
	return "04" + leftPadHex(x, 64) + leftPadHex(y, 64)
}

// VerifyPublicKey 校验公钥点是否在曲线上。
func VerifyPublicKey(publicKeyHex string) bool {
	pt, err := DecodePoint(publicKeyHex)
	if err != nil || pt.X == nil || pt.Y == nil {
		return false
	}
	lhs := mod(mul(pt.Y, pt.Y), p)
	rhs := mod(new(big.Int).Add(
		new(big.Int).Add(mul(mod(mul(pt.X, pt.X), p), pt.X), mul(a, pt.X)), b), p)
	return lhs.Cmp(rhs) == 0
}

// DecodePoint 解析 "04 || x(64hex) || y(64hex)"（dart_sm decodePointHex 的 case 4/6/7 分支）。
func DecodePoint(hexStr string) (Point, error) {
	s := hexStr
	if len(s) >= 2 && (s[:2] == "0x" || s[:2] == "0X") {
		s = s[2:]
	}
	if len(s) < 4 {
		return Point{}, ErrInvalidPublicKey
	}
	prefix, err := parseHexUint8(s[:2])
	if err != nil || (prefix != 4 && prefix != 6 && prefix != 7) {
		return Point{}, ErrInvalidPublicKey
	}
	body := s[2:]
	if len(body)%2 != 0 || len(body) < 128 {
		return Point{}, ErrInvalidPublicKey
	}
	l := len(body) / 2
	x, okx := new(big.Int).SetString(body[:l], 16)
	y, oky := new(big.Int).SetString(body[l:], 16)
	if !okx || !oky {
		return Point{}, ErrInvalidPublicKey
	}
	return Point{X: x, Y: y, Z: big.NewInt(1)}, nil
}

// EncryptWithBase64Key 登录密码加密（对应 Swift SM2Crypto.encryptWithBase64Key）：
// 输入服务端返回的 base64 公钥，输出 04||C1||C2||C3 的 base64 密文。
func EncryptWithBase64Key(plaintext, publicKeyBase64 string) (string, error) {
	pubKeyBytes, err := base64.StdEncoding.DecodeString(publicKeyBase64)
	if err != nil || len(pubKeyBytes) == 0 {
		return "", ErrInvalidPublicKey
	}
	// dart_sm 的 decodePointHex 需要完整的 04||x||y（130 hex）；没有 04 前缀则补上
	allBytes := pubKeyBytes
	if allBytes[0] != 0x04 {
		allBytes = append([]byte{0x04}, allBytes...)
	}
	pubKeyHex := hexEncode(allBytes)

	// 服务端 Python 端按 C1C2C3 解密
	cipher, err := Encrypt([]byte(plaintext), pubKeyHex, C1C2C3, nil)
	if err != nil {
		return "", err
	}
	// dart_sm 输出 C1(无04) + C2 + C3；Python 期望 04 || C1 || C2 || C3（base64）
	return base64.StdEncoding.EncodeToString(append([]byte{0x04}, cipher...)), nil
}

// MARK: - 工具

// xorKDFInPlace 就地异或 KDF 流（t_i = SM3(z || ct_be32)，ct 从 1 起）。
func xorKDFInPlace(out []byte, z []byte) {
	var ct uint32 = 1
	var offset = 0
	var t []byte
	nextT := func() {
		input := make([]byte, 0, len(z)+4)
		input = append(input, z...)
		var be [4]byte
		be[0] = byte(ct >> 24)
		be[1] = byte(ct >> 16)
		be[2] = byte(ct >> 8)
		be[3] = byte(ct)
		input = append(input, be[:]...)
		t = SM3Hash(input)
		ct++
		offset = 0
	}
	nextT()
	for i := range out {
		if offset == len(t) {
			nextT()
		}
		out[i] ^= t[offset]
		offset++
	}
}

func pointToXYBytes(pt Point) ([]byte, error) {
	x, y, err := pt.affine()
	if err != nil {
		return nil, err
	}
	return concat(leftPadBytes(x, 32), leftPadBytes(y, 32)), nil
}

func leftPadBytes(value *big.Int, length int) []byte {
	serialized := value.Bytes() // 大端、无前导零
	if len(serialized) > length {
		panic(fmt.Sprintf("gmsm: 值超出目标长度 %d > %d", len(serialized), length))
	}
	out := make([]byte, length)
	copy(out[length-len(serialized):], serialized)
	return out
}

func leftPadHex(value *big.Int, length int) string {
	hexStr := value.Text(16)
	pad := length - len(hexStr)
	if pad <= 0 {
		return hexStr
	}
	out := ""
	for i := 0; i < pad; i++ {
		out += "0"
	}
	return out + hexStr
}

func hexEncode(b []byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, 0, len(b)*2)
	for _, x := range b {
		out = append(out, digits[x>>4], digits[x&0x0f])
	}
	return string(out)
}

func parseHexUint8(s string) (uint8, error) {
	var v uint8
	for i := 0; i < len(s); i++ {
		c := s[i]
		var d uint8
		switch {
		case c >= '0' && c <= '9':
			d = c - '0'
		case c >= 'a' && c <= 'f':
			d = c - 'a' + 10
		case c >= 'A' && c <= 'F':
			d = c - 'A' + 10
		default:
			return 0, ErrInvalidPublicKey
		}
		v = v<<4 | d
	}
	return v, nil
}

func concat(parts ...[]byte) []byte {
	total := 0
	for _, part := range parts {
		total += len(part)
	}
	out := make([]byte, 0, total)
	for _, part := range parts {
		out = append(out, part...)
	}
	return out
}
