// Package gmsm 是 Swift 版 Core/Crypto（dart_sm 0.1.4 逐行移植）的 Go 移植，
// 供服务端 guardian 复用与 App 字节级对齐：
//   - SM3 杂凑（GB/T 32905-2016）
//   - SM2 椭要曲线公钥加密（GB/T 32918.4，sm2p256v1）
//
// 登录密码加密场景只需要加密；解密保留用于回环测试与排查。
package gmsm

import "encoding/hex"

// SM3Hash 计算国密 SM3 杂凑，返回 32 字节。
// 与 Swift 版 SM3.hash 逐行对应（含 dart_sm 的 padding 细节）。
func SM3Hash(data []byte) []byte {
	inputLength := len(data) * 8
	paddingLength := inputLength % 512
	if paddingLength >= 448 {
		paddingLength = 512 - (paddingLength % 448) - 1
	} else {
		paddingLength = 448 - paddingLength - 1
	}

	size := (inputLength + paddingLength + 1 + 64) / 8
	padded := make([]byte, size)
	copy(padded, data)
	padded[len(data)] = 0x80

	// 大端 64 位消息长度
	length := uint64(inputLength)
	for i := 0; i < 8; i++ {
		padded[size-1-i] = byte(length)
		length >>= 8
	}

	v := [...]uint32{iv0, iv1, iv2, iv3, iv4, iv5, iv6, iv7}
	blockCount := len(padded) / 64
	w := make([]uint32, 68)
	m := make([]uint32, 64)

	for block := 0; block < blockCount; block++ {
		start := block * 16
		for j := 0; j < 16; j++ {
			o := (start + j) * 4
			w[j] = uint32(padded[o])<<24 | uint32(padded[o+1])<<16 |
				uint32(padded[o+2])<<8 | uint32(padded[o+3])
		}
		for j := 16; j < 68; j++ {
			w[j] = p1((w[j-16]^w[j-9])^rotl(w[j-3], 15)) ^ rotl(w[j-13], 7) ^ w[j-6]
		}
		for j := 0; j < 64; j++ {
			m[j] = w[j] ^ w[j+4]
		}

		a, b, c, d := v[0], v[1], v[2], v[3]
		e, f, g, h := v[4], v[5], v[6], v[7]

		for j := 0; j < 64; j++ {
			t := t1
			if j > 15 {
				t = t2
			}
			ss1 := rotl(rotl(a, 12)+e+rotl(t, j), 7)
			ss2 := ss1 ^ rotl(a, 12)
			var boolFn uint32
			if j <= 15 {
				boolFn = (a ^ b) ^ c
			} else {
				boolFn = (a & b) | (a & c) | (b & c)
			}
			tt1 := boolFn + d + ss2 + m[j]
			var boolE uint32
			if j <= 15 {
				boolE = (e ^ f) ^ g
			} else {
				boolE = (e & f) | (^e & g)
			}
			tt2 := boolE + h + ss1 + w[j]

			d = c
			c = rotl(b, 9)
			b = a
			a = tt1
			h = g
			g = rotl(f, 19)
			f = e
			e = p0(tt2)
		}

		v[0] ^= a
		v[1] ^= b
		v[2] ^= c
		v[3] ^= d
		v[4] ^= e
		v[5] ^= f
		v[6] ^= g
		v[7] ^= h
	}

	result := make([]byte, 32)
	for i := 0; i < 8; i++ {
		result[i*4] = byte(v[i] >> 24)
		result[i*4+1] = byte(v[i] >> 16)
		result[i*4+2] = byte(v[i] >> 8)
		result[i*4+3] = byte(v[i])
	}
	return result
}

// SM3HashHex 返回 SM3 的十六进制小写摘要。
func SM3HashHex(data []byte) string { return hex.EncodeToString(SM3Hash(data)) }

const (
	iv0 uint32 = 0x7380166f
	iv1 uint32 = 0x4914b2b9
	iv2 uint32 = 0x172442d7
	iv3 uint32 = 0xda8a0600
	iv4 uint32 = 0xa96f30bc
	iv5 uint32 = 0x163138aa
	iv6 uint32 = 0xe38dee4d
	iv7 uint32 = 0xb0fb0e4e

	t1 uint32 = 0x79cc4519
	t2 uint32 = 0x7a879d8a
)

// rotl 是 dart_sm 的 leftShift：32 位循环左移（n 先 &31；s=0 时即原值）。
func rotl(x uint32, n int) uint32 {
	s := uint(n & 31)
	if s == 0 {
		return x
	}
	return x<<s | x>>(32-s)
}

func p0(x uint32) uint32 { return x ^ rotl(x, 9) ^ rotl(x, 17) }
func p1(x uint32) uint32 { return x ^ rotl(x, 15) ^ rotl(x, 23) }
