// Package p256 implements NIST P-256 (secp256r1) elliptic curve arithmetic and
// ECDSA signature verification for Gno.land v1.8.1.
//
// It combines fully unrolled 8x32-bit Solinas prime-field multiplication with
// native crypto/modexp-accelerated field squaring/inversion, Joint wNAF
// (stateless Verify), and 4-Slice Joint Comb precomputation (VerifyComb).
package p256

import (
	"crypto/modexp"
	"encoding/binary"
)

// fe represents a canonical element of F_p in 8 little-endian 32-bit limbs
// stored in uint64 to allow carry-free 32x32->64 products.
type fe [8]uint64

// P-256 prime p = 2^256 - 2^224 + 2^192 + 2^96 - 1
var (
	feP = fe{
		0xffffffff, 0xffffffff, 0xffffffff, 0x00000000,
		0x00000000, 0x00000000, 0x00000001, 0xffffffff,
	}
	p256PBytes = []byte{
		0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x01,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	}
	p256Pm2Bytes = []byte{
		0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x01,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfd,
	}
	expTwo = []byte{2}
)

// feCmp compares two canonical field elements: -1 if a < b, 0 if a == b, 1 if a > b.
func feCmp(a, b *fe) int {
	for i := 7; i >= 0; i-- {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}

// feFromBytesStrict decodes a 32-byte big-endian field element, rejecting
// invalid lengths and non-canonical values >= p.
func feFromBytesStrict(b []byte) (fe, bool) {
	if len(b) != 32 {
		return fe{}, false
	}
	var out fe
	out[7] = uint64(binary.BigEndian.Uint32(b[0:4]))
	out[6] = uint64(binary.BigEndian.Uint32(b[4:8]))
	out[5] = uint64(binary.BigEndian.Uint32(b[8:12]))
	out[4] = uint64(binary.BigEndian.Uint32(b[12:16]))
	out[3] = uint64(binary.BigEndian.Uint32(b[16:20]))
	out[2] = uint64(binary.BigEndian.Uint32(b[20:24]))
	out[1] = uint64(binary.BigEndian.Uint32(b[24:28]))
	out[0] = uint64(binary.BigEndian.Uint32(b[28:32]))
	if feCmp(&out, &feP) >= 0 {
		return fe{}, false
	}
	return out, true
}

func feToBytes(a *fe, dst []byte) {
	v := a[7]
	dst[0], dst[1], dst[2], dst[3] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[6]
	dst[4], dst[5], dst[6], dst[7] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[5]
	dst[8], dst[9], dst[10], dst[11] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[4]
	dst[12], dst[13], dst[14], dst[15] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[3]
	dst[16], dst[17], dst[18], dst[19] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[2]
	dst[20], dst[21], dst[22], dst[23] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[1]
	dst[24], dst[25], dst[26], dst[27] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
	v = a[0]
	dst[28], dst[29], dst[30], dst[31] = byte(v>>24), byte(v>>16), byte(v>>8), byte(v)
}

func feIsZero(a *fe) bool {
	return (a[0] | a[1] | a[2] | a[3] | a[4] | a[5] | a[6] | a[7]) == 0
}

func feEqual(a, b *fe) bool {
	return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3] &&
		a[4] == b[4] && a[5] == b[5] && a[6] == b[6] && a[7] == b[7]
}

// feCanon reduces a in [0, 2p-1] to [0, p-1].
func feCanon(a *fe) {
	if a[7] < feP[7] {
		return
	}
	var t fe
	var borrow int64
	d := int64(a[0]) - int64(feP[0])
	t[0] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[1]) - int64(feP[1]) + borrow
	t[1] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[2]) - int64(feP[2]) + borrow
	t[2] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[3]) + borrow
	t[3] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[4]) + borrow
	t[4] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[5]) + borrow
	t[5] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[6]) - 1 + borrow
	t[6] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[7]) - int64(feP[7]) + borrow
	t[7] = uint64(d & 0xffffffff)
	borrow = d >> 32
	if borrow == 0 {
		*a = t
	}
}

func feAdd(out, a, b *fe) {
	s := a[0] + b[0]
	out[0] = s & 0xffffffff
	c := s >> 32
	s = a[1] + b[1] + c
	out[1] = s & 0xffffffff
	c = s >> 32
	s = a[2] + b[2] + c
	out[2] = s & 0xffffffff
	c = s >> 32
	s = a[3] + b[3] + c
	out[3] = s & 0xffffffff
	c = s >> 32
	s = a[4] + b[4] + c
	out[4] = s & 0xffffffff
	c = s >> 32
	s = a[5] + b[5] + c
	out[5] = s & 0xffffffff
	c = s >> 32
	s = a[6] + b[6] + c
	out[6] = s & 0xffffffff
	c = s >> 32
	s = a[7] + b[7] + c
	out[7] = s & 0xffffffff
	c = s >> 32

	if c != 0 {
		t0 := int64(out[0]) + 1
		out[0] = uint64(t0 & 0xffffffff)
		k := t0 >> 32
		t1 := int64(out[1]) + k
		out[1] = uint64(t1 & 0xffffffff)
		k = t1 >> 32
		t2 := int64(out[2]) + k
		out[2] = uint64(t2 & 0xffffffff)
		k = t2 >> 32
		t3 := int64(out[3]) - 1 + k
		out[3] = uint64(t3 & 0xffffffff)
		k = t3 >> 32
		t4 := int64(out[4]) + k
		out[4] = uint64(t4 & 0xffffffff)
		k = t4 >> 32
		t5 := int64(out[5]) + k
		out[5] = uint64(t5 & 0xffffffff)
		k = t5 >> 32
		t6 := int64(out[6]) - 1 + k
		out[6] = uint64(t6 & 0xffffffff)
		k = t6 >> 32
		t7 := int64(out[7]) + 1 + k
		out[7] = uint64(t7 & 0xffffffff)
		return
	}
	feCanon(out)
}

func feSub(out, a, b *fe) {
	d := int64(a[0]) - int64(b[0])
	out[0] = uint64(d & 0xffffffff)
	borrow := d >> 32
	d = int64(a[1]) - int64(b[1]) + borrow
	out[1] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[2]) - int64(b[2]) + borrow
	out[2] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[3]) - int64(b[3]) + borrow
	out[3] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[4]) - int64(b[4]) + borrow
	out[4] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[5]) - int64(b[5]) + borrow
	out[5] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[6]) - int64(b[6]) + borrow
	out[6] = uint64(d & 0xffffffff)
	borrow = d >> 32
	d = int64(a[7]) - int64(b[7]) + borrow
	out[7] = uint64(d & 0xffffffff)
	borrow = d >> 32

	if borrow != 0 {
		s := out[0] + 0xffffffff
		out[0] = s & 0xffffffff
		c := s >> 32
		s = out[1] + 0xffffffff + c
		out[1] = s & 0xffffffff
		c = s >> 32
		s = out[2] + 0xffffffff + c
		out[2] = s & 0xffffffff
		c = s >> 32
		s = out[3] + c
		out[3] = s & 0xffffffff
		c = s >> 32
		s = out[4] + c
		out[4] = s & 0xffffffff
		c = s >> 32
		s = out[5] + c
		out[5] = s & 0xffffffff
		c = s >> 32
		s = out[6] + 1 + c
		out[6] = s & 0xffffffff
		c = s >> 32
		s = out[7] + 0xffffffff + c
		out[7] = s & 0xffffffff
	}
}

func feNeg(out, a *fe) {
	if feIsZero(a) {
		*out = fe{}
		return
	}
	feSub(out, &feP, a)
}

// feSqr computes a^2 mod p using native crypto/modexp (3x cheaper than pure-Gno squaring).
func feSqr(out, a *fe, buf []byte) {
	feToBytes(a, buf)
	r := modexp.ModExp(buf, expTwo, p256PBytes)
	out[7] = uint64(r[0])<<24 | uint64(r[1])<<16 | uint64(r[2])<<8 | uint64(r[3])
	out[6] = uint64(r[4])<<24 | uint64(r[5])<<16 | uint64(r[6])<<8 | uint64(r[7])
	out[5] = uint64(r[8])<<24 | uint64(r[9])<<16 | uint64(r[10])<<8 | uint64(r[11])
	out[4] = uint64(r[12])<<24 | uint64(r[13])<<16 | uint64(r[14])<<8 | uint64(r[15])
	out[3] = uint64(r[16])<<24 | uint64(r[17])<<16 | uint64(r[18])<<8 | uint64(r[19])
	out[2] = uint64(r[20])<<24 | uint64(r[21])<<16 | uint64(r[22])<<8 | uint64(r[23])
	out[1] = uint64(r[24])<<24 | uint64(r[25])<<16 | uint64(r[26])<<8 | uint64(r[27])
	out[0] = uint64(r[28])<<24 | uint64(r[29])<<16 | uint64(r[30])<<8 | uint64(r[31])
}

// feInv computes a^(p-2) mod p using native crypto/modexp.
func feInv(out, a *fe, buf []byte) {
	feToBytes(a, buf)
	r := modexp.ModExp(buf, p256Pm2Bytes, p256PBytes)
	out[7] = uint64(r[0])<<24 | uint64(r[1])<<16 | uint64(r[2])<<8 | uint64(r[3])
	out[6] = uint64(r[4])<<24 | uint64(r[5])<<16 | uint64(r[6])<<8 | uint64(r[7])
	out[5] = uint64(r[8])<<24 | uint64(r[9])<<16 | uint64(r[10])<<8 | uint64(r[11])
	out[4] = uint64(r[12])<<24 | uint64(r[13])<<16 | uint64(r[14])<<8 | uint64(r[15])
	out[3] = uint64(r[16])<<24 | uint64(r[17])<<16 | uint64(r[18])<<8 | uint64(r[19])
	out[2] = uint64(r[20])<<24 | uint64(r[21])<<16 | uint64(r[22])<<8 | uint64(r[23])
	out[1] = uint64(r[24])<<24 | uint64(r[25])<<16 | uint64(r[26])<<8 | uint64(r[27])
	out[0] = uint64(r[28])<<24 | uint64(r[29])<<16 | uint64(r[30])<<8 | uint64(r[31])
}

// feMul performs fully unrolled 8x32-bit multiplication followed by NIST FIPS 186-4
// §D.2.3 Solinas reduction mod p.
func feMul(out, a, b *fe) {
	a0, a1, a2, a3, a4, a5, a6, a7 := a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]
	b0, b1, b2, b3, b4, b5, b6, b7 := b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]
	var w [16]uint64
	var p, c uint64

	p = a0 * b0; w[0] = p & 0xffffffff; c = p >> 32
	p = a0*b1 + c; w[1] = p & 0xffffffff; c = p >> 32
	p = a0*b2 + c; w[2] = p & 0xffffffff; c = p >> 32
	p = a0*b3 + c; w[3] = p & 0xffffffff; c = p >> 32
	p = a0*b4 + c; w[4] = p & 0xffffffff; c = p >> 32
	p = a0*b5 + c; w[5] = p & 0xffffffff; c = p >> 32
	p = a0*b6 + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a0*b7 + c; w[7] = p & 0xffffffff; w[8] = p >> 32

	p = a1*b0 + w[1]; w[1] = p & 0xffffffff; c = p >> 32
	p = a1*b1 + w[2] + c; w[2] = p & 0xffffffff; c = p >> 32
	p = a1*b2 + w[3] + c; w[3] = p & 0xffffffff; c = p >> 32
	p = a1*b3 + w[4] + c; w[4] = p & 0xffffffff; c = p >> 32
	p = a1*b4 + w[5] + c; w[5] = p & 0xffffffff; c = p >> 32
	p = a1*b5 + w[6] + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a1*b6 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a1*b7 + w[8] + c; w[8] = p & 0xffffffff; w[9] = p >> 32

	p = a2*b0 + w[2]; w[2] = p & 0xffffffff; c = p >> 32
	p = a2*b1 + w[3] + c; w[3] = p & 0xffffffff; c = p >> 32
	p = a2*b2 + w[4] + c; w[4] = p & 0xffffffff; c = p >> 32
	p = a2*b3 + w[5] + c; w[5] = p & 0xffffffff; c = p >> 32
	p = a2*b4 + w[6] + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a2*b5 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a2*b6 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a2*b7 + w[9] + c; w[9] = p & 0xffffffff; w[10] = p >> 32

	p = a3*b0 + w[3]; w[3] = p & 0xffffffff; c = p >> 32
	p = a3*b1 + w[4] + c; w[4] = p & 0xffffffff; c = p >> 32
	p = a3*b2 + w[5] + c; w[5] = p & 0xffffffff; c = p >> 32
	p = a3*b3 + w[6] + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a3*b4 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a3*b5 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a3*b6 + w[9] + c; w[9] = p & 0xffffffff; c = p >> 32
	p = a3*b7 + w[10] + c; w[10] = p & 0xffffffff; w[11] = p >> 32

	p = a4*b0 + w[4]; w[4] = p & 0xffffffff; c = p >> 32
	p = a4*b1 + w[5] + c; w[5] = p & 0xffffffff; c = p >> 32
	p = a4*b2 + w[6] + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a4*b3 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a4*b4 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a4*b5 + w[9] + c; w[9] = p & 0xffffffff; c = p >> 32
	p = a4*b6 + w[10] + c; w[10] = p & 0xffffffff; c = p >> 32
	p = a4*b7 + w[11] + c; w[11] = p & 0xffffffff; w[12] = p >> 32

	p = a5*b0 + w[5]; w[5] = p & 0xffffffff; c = p >> 32
	p = a5*b1 + w[6] + c; w[6] = p & 0xffffffff; c = p >> 32
	p = a5*b2 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a5*b3 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a5*b4 + w[9] + c; w[9] = p & 0xffffffff; c = p >> 32
	p = a5*b5 + w[10] + c; w[10] = p & 0xffffffff; c = p >> 32
	p = a5*b6 + w[11] + c; w[11] = p & 0xffffffff; c = p >> 32
	p = a5*b7 + w[12] + c; w[12] = p & 0xffffffff; w[13] = p >> 32

	p = a6*b0 + w[6]; w[6] = p & 0xffffffff; c = p >> 32
	p = a6*b1 + w[7] + c; w[7] = p & 0xffffffff; c = p >> 32
	p = a6*b2 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a6*b3 + w[9] + c; w[9] = p & 0xffffffff; c = p >> 32
	p = a6*b4 + w[10] + c; w[10] = p & 0xffffffff; c = p >> 32
	p = a6*b5 + w[11] + c; w[11] = p & 0xffffffff; c = p >> 32
	p = a6*b6 + w[12] + c; w[12] = p & 0xffffffff; c = p >> 32
	p = a6*b7 + w[13] + c; w[13] = p & 0xffffffff; w[14] = p >> 32

	p = a7*b0 + w[7]; w[7] = p & 0xffffffff; c = p >> 32
	p = a7*b1 + w[8] + c; w[8] = p & 0xffffffff; c = p >> 32
	p = a7*b2 + w[9] + c; w[9] = p & 0xffffffff; c = p >> 32
	p = a7*b3 + w[10] + c; w[10] = p & 0xffffffff; c = p >> 32
	p = a7*b4 + w[11] + c; w[11] = p & 0xffffffff; c = p >> 32
	p = a7*b5 + w[12] + c; w[12] = p & 0xffffffff; c = p >> 32
	p = a7*b6 + w[13] + c; w[13] = p & 0xffffffff; c = p >> 32
	p = a7*b7 + w[14] + c; w[14] = p & 0xffffffff; w[15] = p >> 32

	feReduceSolinas(out, &w)
}

func feReduceSolinas(out *fe, w *[16]uint64) {
	c0, c1, c2, c3 := int64(w[0]), int64(w[1]), int64(w[2]), int64(w[3])
	c4, c5, c6, c7 := int64(w[4]), int64(w[5]), int64(w[6]), int64(w[7])
	c8, c9, c10, c11 := int64(w[8]), int64(w[9]), int64(w[10]), int64(w[11])
	c12, c13, c14, c15 := int64(w[12]), int64(w[13]), int64(w[14]), int64(w[15])

	t0 := c0 + c8 + c9 - c11 - c12 - c13 - c14
	t1 := c1 + c9 + c10 - c12 - c13 - c14 - c15
	t2 := c2 + c10 + c11 - c13 - c14 - c15
	t3 := c3 + 2*c11 + 2*c12 + c13 - c15 - c8 - c9
	t4 := c4 + 2*c12 + 2*c13 + c14 - c9 - c10
	t5 := c5 + 2*c13 + 2*c14 + c15 - c10 - c11
	t6 := c6 + 3*c14 + 2*c15 + c13 - c8 - c9
	t7 := c7 + 3*c15 + c8 - c10 - c11 - c12 - c13

	t1 += t0 >> 32; t0 &= 0xffffffff
	t2 += t1 >> 32; t1 &= 0xffffffff
	t3 += t2 >> 32; t2 &= 0xffffffff
	t4 += t3 >> 32; t3 &= 0xffffffff
	t5 += t4 >> 32; t4 &= 0xffffffff
	t6 += t5 >> 32; t5 &= 0xffffffff
	t7 += t6 >> 32; t6 &= 0xffffffff
	k := t7 >> 32; t7 &= 0xffffffff

	for k != 0 {
		t0 += k
		t3 -= k
		t6 -= k
		t7 += k

		t1 += t0 >> 32; t0 &= 0xffffffff
		t2 += t1 >> 32; t1 &= 0xffffffff
		t3 += t2 >> 32; t2 &= 0xffffffff
		t4 += t3 >> 32; t3 &= 0xffffffff
		t5 += t4 >> 32; t4 &= 0xffffffff
		t6 += t5 >> 32; t5 &= 0xffffffff
		t7 += t6 >> 32; t6 &= 0xffffffff
		k = t7 >> 32; t7 &= 0xffffffff
	}

	out[0] = uint64(t0)
	out[1] = uint64(t1)
	out[2] = uint64(t2)
	out[3] = uint64(t3)
	out[4] = uint64(t4)
	out[5] = uint64(t5)
	out[6] = uint64(t6)
	out[7] = uint64(t7)
	feCanon(out)
}
