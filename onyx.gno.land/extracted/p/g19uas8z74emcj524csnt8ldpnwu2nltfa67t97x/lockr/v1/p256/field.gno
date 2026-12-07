package p256

import (
	"crypto/modexp"
)

// u256 represents a 256-bit unsigned integer in 4 little-endian 64-bit limbs.
type u256 [4]uint64

var (
	pLimbs = u256{
		0xffffffffffffffff,
		0x00000000ffffffff,
		0x0000000000000000,
		0xffffffff00000001,
	}
	nLimbs = u256{
		0xf3b9cac2fc632551,
		0xbce6faada7179e84,
		0xffffffffffffffff,
		0xffffffff00000000,
	}
	halfNLimbs = u256{
		0x79dce5617e3192a8,
		0xde737d56d38bcf42,
		0x7fffffffffffffff,
		0x7fffffff80000000,
	}
	bStd = u256{
		0x3bce3c3e27d2604b,
		0x651d06b0cc53b0f6,
		0xb3ebbd55769886bc,
		0x5ac635d8aa3a93e7,
	}
	gxStd = u256{
		0xf4a13945d898c296,
		0x77037d812deb33a0,
		0xf8bce6e563a440f2,
		0x6b17d1f2e12c4247,
	}
	gyStd = u256{
		0xcbb6406837bf51f5,
		0x2bce33576b315ece,
		0x8ee7eb4a7c0f9e16,
		0x4fe342e2fe1a7f9b,
	}

	feOne = u256{1, 0, 0, 0}

	expTwo          = []byte{2}
	pBytes          []byte
	pMinus2Bytes    []byte
	pPlus1Div4Bytes []byte
	nBytes          []byte
	nMinus2Bytes    []byte
)

func init() {
	pBytes = u256ToBytes(pLimbs)
	pMinus2 := pLimbs
	pMinus2[0] -= 2
	pMinus2Bytes = u256ToBytes(pMinus2)

	// (P + 1) / 4 = 0x3fffffffc0000000400000000000000000000000400000000000000000000000
	pPlus1Div4Bytes = u256ToBytes(u256{
		0x0000000000000000,
		0x0000000040000000,
		0x4000000000000000,
		0x3fffffffc0000000,
	})

	nBytes = u256ToBytes(nLimbs)
	nMinus2 := nLimbs
	nMinus2[0] -= 2
	nMinus2Bytes = u256ToBytes(nMinus2)
}

// feSqrt computes a modular square root of a mod P using a^((P+1)/4) mod P
// (valid since P â‰¡ 3 mod 4 for NIST P-256). Returns (root, true) iff a is a quadratic residue.
func feSqrt(a u256) (u256, bool) {
	var buf [32]byte
	putU256(buf[:], a)
	res := modexp.ModExp(buf[:], pPlus1Div4Bytes, pBytes)
	y := u256From32(res)
	if feSquare(y) != a {
		return u256{}, false
	}
	return y, true
}

func u256FromBytes(b []byte) (u256, bool) {
	n := len(b)
	if n > 32 {
		return u256{}, false
	}
	var p [32]byte
	off := 32 - n
	for i := 0; i < n; i++ {
		p[off+i] = b[i]
	}
	return u256{
		uint64(p[24])<<56 | uint64(p[25])<<48 | uint64(p[26])<<40 | uint64(p[27])<<32 | uint64(p[28])<<24 | uint64(p[29])<<16 | uint64(p[30])<<8 | uint64(p[31]),
		uint64(p[16])<<56 | uint64(p[17])<<48 | uint64(p[18])<<40 | uint64(p[19])<<32 | uint64(p[20])<<24 | uint64(p[21])<<16 | uint64(p[22])<<8 | uint64(p[23]),
		uint64(p[8])<<56 | uint64(p[9])<<48 | uint64(p[10])<<40 | uint64(p[11])<<32 | uint64(p[12])<<24 | uint64(p[13])<<16 | uint64(p[14])<<8 | uint64(p[15]),
		uint64(p[0])<<56 | uint64(p[1])<<48 | uint64(p[2])<<40 | uint64(p[3])<<32 | uint64(p[4])<<24 | uint64(p[5])<<16 | uint64(p[6])<<8 | uint64(p[7]),
	}, true
}

func putU256(dst []byte, a u256) {
	v := a[3]
	dst[0], dst[1], dst[2], dst[3] = byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32)
	dst[4], dst[5], dst[6], dst[7] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[2]
	dst[8], dst[9], dst[10], dst[11] = byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32)
	dst[12], dst[13], dst[14], dst[15] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[1]
	dst[16], dst[17], dst[18], dst[19] = byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32)
	dst[20], dst[21], dst[22], dst[23] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[0]
	dst[24], dst[25], dst[26], dst[27] = byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32)
	dst[28], dst[29], dst[30], dst[31] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
}

func u256ToBytes(a u256) []byte {
	out := make([]byte, 32)
	putU256(out, a)
	return out
}

func u256From32(p []byte) u256 {
	return u256{
		uint64(p[24])<<56 | uint64(p[25])<<48 | uint64(p[26])<<40 | uint64(p[27])<<32 | uint64(p[28])<<24 | uint64(p[29])<<16 | uint64(p[30])<<8 | uint64(p[31]),
		uint64(p[16])<<56 | uint64(p[17])<<48 | uint64(p[18])<<40 | uint64(p[19])<<32 | uint64(p[20])<<24 | uint64(p[21])<<16 | uint64(p[22])<<8 | uint64(p[23]),
		uint64(p[8])<<56 | uint64(p[9])<<48 | uint64(p[10])<<40 | uint64(p[11])<<32 | uint64(p[12])<<24 | uint64(p[13])<<16 | uint64(p[14])<<8 | uint64(p[15]),
		uint64(p[0])<<56 | uint64(p[1])<<48 | uint64(p[2])<<40 | uint64(p[3])<<32 | uint64(p[4])<<24 | uint64(p[5])<<16 | uint64(p[6])<<8 | uint64(p[7]),
	}
}

func u256IsZero(a u256) bool {
	return (a[0] | a[1] | a[2] | a[3]) == 0
}

func u256Cmp(a, b u256) int {
	if a[3] != b[3] {
		if a[3] < b[3] {
			return -1
		}
		return 1
	}
	if a[2] != b[2] {
		if a[2] < b[2] {
			return -1
		}
		return 1
	}
	if a[1] != b[1] {
		if a[1] < b[1] {
			return -1
		}
		return 1
	}
	if a[0] != b[0] {
		if a[0] < b[0] {
			return -1
		}
		return 1
	}
	return 0
}

func u256Bit(a u256, i int) uint {
	return uint((a[i>>6] >> uint(i&63)) & 1)
}

func u256BitLen(a u256) int {
	for i := 3; i >= 0; i-- {
		if v := a[i]; v != 0 {
			n := 0
			for v > 0 {
				v >>= 1
				n++
			}
			return i*64 + n
		}
	}
	return 0
}

// --- Zero-Call Inline Field Arithmetic mod P + Native crypto/modexp ---

func feAdd(a, b u256) u256 {
	var r u256
	var c uint64

	s := a[0] + b[0]
	if s < a[0] {
		c = 1
	}
	r[0] = s

	s = a[1] + b[1] + c
	if s < a[1] || (c == 1 && s == a[1]) {
		c = 1
	} else {
		c = 0
	}
	r[1] = s

	s = a[2] + b[2] + c
	if s < a[2] || (c == 1 && s == a[2]) {
		c = 1
	} else {
		c = 0
	}
	r[2] = s

	s = a[3] + b[3] + c
	if s < a[3] || (c == 1 && s == a[3]) {
		c = 1
	} else {
		c = 0
	}
	r[3] = s

	if c != 0 || u256Cmp(r, pLimbs) >= 0 {
		return subP(r)
	}
	return r
}

func subP(a u256) u256 {
	var r u256
	var brw uint64
	d := a[0] - pLimbs[0]
	if d > a[0] {
		brw = 1
	}
	r[0] = d

	t := a[1] - pLimbs[1] - brw
	if a[1] < pLimbs[1] || (brw == 1 && a[1] == pLimbs[1]) {
		brw = 1
	} else {
		brw = 0
	}
	r[1] = t

	t = a[2] - brw
	if a[2] < brw {
		brw = 1
	} else {
		brw = 0
	}
	r[2] = t

	r[3] = a[3] - pLimbs[3] - brw
	return r
}

func feSub(a, b u256) u256 {
	var r u256
	var brw uint64
	d := a[0] - b[0]
	if d > a[0] {
		brw = 1
	}
	r[0] = d

	d = a[1] - b[1] - brw
	if a[1] < b[1] || (brw == 1 && a[1] == b[1]) {
		brw = 1
	} else {
		brw = 0
	}
	r[1] = d

	d = a[2] - b[2] - brw
	if a[2] < b[2] || (brw == 1 && a[2] == b[2]) {
		brw = 1
	} else {
		brw = 0
	}
	r[2] = d

	d = a[3] - b[3] - brw
	if a[3] < b[3] || (brw == 1 && a[3] == b[3]) {
		brw = 1
	} else {
		brw = 0
	}
	r[3] = d

	if brw != 0 {
		var c uint64
		s := r[0] + pLimbs[0]
		if s < r[0] {
			c = 1
		}
		r[0] = s
		s = r[1] + pLimbs[1] + c
		if s < r[1] || (c == 1 && s == r[1]) {
			c = 1
		} else {
			c = 0
		}
		r[1] = s
		s = r[2] + c
		if s < r[2] {
			c = 1
		} else {
			c = 0
		}
		r[2] = s
		r[3] = r[3] + pLimbs[3] + c
	}
	return r
}

func feDouble(a u256) u256 {
	return feAdd(a, a)
}

func feHalf(a u256) u256 {
	var c uint64
	if a[0]&1 != 0 {
		s := a[0] + pLimbs[0]
		if s < a[0] {
			c = 1
		}
		a[0] = s
		s = a[1] + pLimbs[1] + c
		if s < a[1] || (c == 1 && s == a[1]) {
			c = 1
		} else {
			c = 0
		}
		a[1] = s
		s = a[2] + c
		if s < a[2] {
			c = 1
		} else {
			c = 0
		}
		a[2] = s
		s = a[3] + pLimbs[3] + c
		if s < a[3] || (c == 1 && s == a[3]) {
			c = 1
		} else {
			c = 0
		}
		a[3] = s
	}
	return u256{
		(a[0] >> 1) | (a[1] << 63),
		(a[1] >> 1) | (a[2] << 63),
		(a[2] >> 1) | (a[3] << 63),
		(a[3] >> 1) | (c << 63),
	}
}

func feSquare(a u256) u256 {
	var buf [32]byte
	putU256(buf[:], a)
	return u256From32(modexp.ModExp(buf[:], expTwo, pBytes))
}

func feMul(a, b u256) u256 {
	s := feAdd(a, b)
	d := feSub(a, b)
	return feHalf(feHalf(feSub(feSquare(s), feSquare(d))))
}

func feInv(a u256) u256 {
	var buf [32]byte
	putU256(buf[:], a)
	return u256From32(modexp.ModExp(buf[:], pMinus2Bytes, pBytes))
}

// --- Scalar Arithmetic mod N ---

func scalarInvModN(s u256) (u256, bool) {
	if u256IsZero(s) {
		return u256{}, false
	}
	var buf [32]byte
	putU256(buf[:], s)
	return u256From32(modexp.ModExp(buf[:], nMinus2Bytes, nBytes)), true
}

func scalarMulModN(a, b u256) u256 {
	sum := addModN(a, b)
	diff := subModN(a, b)
	var buf [32]byte
	putU256(buf[:], sum)
	s2 := u256From32(modexp.ModExp(buf[:], expTwo, nBytes))
	putU256(buf[:], diff)
	d2 := u256From32(modexp.ModExp(buf[:], expTwo, nBytes))
	return halfModN(halfModN(subModN(s2, d2)))
}

func addModN(a, b u256) u256 {
	var r u256
	var c uint64
	s := a[0] + b[0]
	if s < a[0] {
		c = 1
	}
	r[0] = s
	s = a[1] + b[1] + c
	if s < a[1] || (c == 1 && s == a[1]) {
		c = 1
	} else {
		c = 0
	}
	r[1] = s
	s = a[2] + b[2] + c
	if s < a[2] || (c == 1 && s == a[2]) {
		c = 1
	} else {
		c = 0
	}
	r[2] = s
	s = a[3] + b[3] + c
	if s < a[3] || (c == 1 && s == a[3]) {
		c = 1
	} else {
		c = 0
	}
	r[3] = s
	if c != 0 || u256Cmp(r, nLimbs) >= 0 {
		return subRaw(r, nLimbs)
	}
	return r
}

func subModN(a, b u256) u256 {
	if u256Cmp(a, b) >= 0 {
		return subRaw(a, b)
	}
	// a - b + N
	r := subRaw(a, b)
	var c uint64
	s := r[0] + nLimbs[0]
	if s < r[0] {
		c = 1
	}
	r[0] = s
	s = r[1] + nLimbs[1] + c
	if s < r[1] || (c == 1 && s == r[1]) {
		c = 1
	} else {
		c = 0
	}
	r[1] = s
	s = r[2] + nLimbs[2] + c
	if s < r[2] || (c == 1 && s == r[2]) {
		c = 1
	} else {
		c = 0
	}
	r[2] = s
	r[3] = r[3] + nLimbs[3] + c
	return r
}

func subRaw(a, b u256) u256 {
	var r u256
	var brw uint64
	d := a[0] - b[0]
	if d > a[0] {
		brw = 1
	}
	r[0] = d
	d = a[1] - b[1] - brw
	if a[1] < b[1] || (brw == 1 && a[1] == b[1]) {
		brw = 1
	} else {
		brw = 0
	}
	r[1] = d
	d = a[2] - b[2] - brw
	if a[2] < b[2] || (brw == 1 && a[2] == b[2]) {
		brw = 1
	} else {
		brw = 0
	}
	r[2] = d
	r[3] = a[3] - b[3] - brw
	return r
}

func halfModN(a u256) u256 {
	var c uint64
	if a[0]&1 != 0 {
		s := a[0] + nLimbs[0]
		if s < a[0] {
			c = 1
		}
		a[0] = s
		s = a[1] + nLimbs[1] + c
		if s < a[1] || (c == 1 && s == a[1]) {
			c = 1
		} else {
			c = 0
		}
		a[1] = s
		s = a[2] + nLimbs[2] + c
		if s < a[2] || (c == 1 && s == a[2]) {
			c = 1
		} else {
			c = 0
		}
		a[2] = s
		s = a[3] + nLimbs[3] + c
		if s < a[3] || (c == 1 && s == a[3]) {
			c = 1
		} else {
			c = 0
		}
		a[3] = s
	}
	return u256{
		(a[0] >> 1) | (a[1] << 63),
		(a[1] >> 1) | (a[2] << 63),
		(a[2] >> 1) | (a[3] << 63),
		(a[3] >> 1) | (c << 63),
	}
}

func scalarSubN(a u256) u256 {
	return subRaw(nLimbs, a)
}
