package chingao

// seg1 为参考 Python 位运算的 SplitMix64 等价式，乘法按 uint64 自动回绕。
func seg1(value uint64) uint64 {
	value = (value ^ (value >> 30)) * 0xbf58476d1ce4e5b9
	value = (value ^ (value >> 27)) * 0x94d049bb133111eb
	return value ^ (value >> 31)
}
