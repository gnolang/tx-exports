// Package field implements constant-size 256-bit Montgomery arithmetic over
// the BN254 scalar field Fr:
//
//	R = 21888242871839275222246405745257275088548364400416034343698204186575808495617
//	  = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001
//
// Because Gno's standard library intentionally omits math/big, all operations
// use fixed [4]uint64 limbs with math/bits for predictable, low-gas execution.
package field

import (
	"encoding/binary"
	"math/bits"
)

// BN254 scalar field modulus R in little-endian 64-bit limbs.
const (
	q0 uint64 = 0x43e1f593f0000001
	q1 uint64 = 0x2833e84879b97091
	q2 uint64 = 0xb85045b68181585d
	q3 uint64 = 0x30644e72e131a029

	// qInvNeg = -R^(-1) mod 2^64.
	qInvNeg uint64 = 0xc2e1f593efffffff
)

// Element represents an element of BN254 Fr in Montgomery form (val * 2^256 mod R).
type Element [4]uint64

// Precomputed Montgomery constants.
var (
	// r1 = 2^256 mod R (Montgomery representation of 1).
	r1 = Element{
		0xac96341c4ffffffb,
		0x36fc76959f60cd29,
		0x666ea36f7879462e,
		0x0e0a77c19a07df2f,
	}

	// r2 = 2^512 mod R (used to enter Montgomery form).
	r2 = Element{
		0x1bb8e645ae216da7,
		0x53fe3ab1e35c59e3,
		0x8c49833d53bb8085,
		0x0216d0b17f4e44a5,
	}
)

// Zero returns the additive identity 0.
func Zero() Element {
	return Element{}
}

// One returns the multiplicative identity 1 in Montgomery form.
func One() Element {
	return r1
}

// FromUint64 converts a uint64 into a BN254 Fr element.
func FromUint64(v uint64) Element {
	return Mul(Element{v, 0, 0, 0}, r2)
}

// IsCanonicalBytes reports whether b is a 32-byte big-endian encoding of a
// canonical BN254 scalar strictly less than R.
func IsCanonicalBytes(b []byte) bool {
	if len(b) != 32 {
		return false
	}
	l3 := binary.BigEndian.Uint64(b[0:8])
	l2 := binary.BigEndian.Uint64(b[8:16])
	l1 := binary.BigEndian.Uint64(b[16:24])
	l0 := binary.BigEndian.Uint64(b[24:32])
	return lessThanQ(l0, l1, l2, l3)
}

// FromBytes parses a canonical 32-byte big-endian integer (< R) into Montgomery form.
// Returns (Zero(), false) if the value is >= R.
func FromBytes(b [32]byte) (Element, bool) {
	l3 := binary.BigEndian.Uint64(b[0:8])
	l2 := binary.BigEndian.Uint64(b[8:16])
	l1 := binary.BigEndian.Uint64(b[16:24])
	l0 := binary.BigEndian.Uint64(b[24:32])
	if !lessThanQ(l0, l1, l2, l3) {
		return Element{}, false
	}
	return Mul(Element{l0, l1, l2, l3}, r2), true
}

// FromBytesSlice parses a canonical 32-byte big-endian slice (< R).
func FromBytesSlice(b []byte) (Element, bool) {
	if len(b) != 32 {
		return Element{}, false
	}
	var arr [32]byte
	copy(arr[:], b)
	return FromBytes(arr)
}

// FromHash32 maps an arbitrary 32-byte hash digest (e.g. SHA-256 / Keccak-256)
// deterministically into BN254 Fr by clearing the top 3 bits so the resulting
// 253-bit integer is always strictly less than R (< 2^254).
func FromHash32(h [32]byte) Element {
	h[0] &= 0x1f // clear top 3 bits -> value < 2^253 < R
	el, _ := FromBytes(h)
	return el
}

// ToBytes converts the field element out of Montgomery form into canonical
// 32-byte big-endian representation.
func (e Element) ToBytes() [32]byte {
	std := Mul(e, Element{1, 0, 0, 0})
	var out [32]byte
	binary.BigEndian.PutUint64(out[0:8], std[3])
	binary.BigEndian.PutUint64(out[8:16], std[2])
	binary.BigEndian.PutUint64(out[16:24], std[1])
	binary.BigEndian.PutUint64(out[24:32], std[0])
	return out
}

// IsZero reports whether e == 0.
func (e Element) IsZero() bool {
	return (e[0] | e[1] | e[2] | e[3]) == 0
}

// Equal reports whether a == b.
func Equal(a, b Element) bool {
	return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3]
}

// Add returns (a + b) mod R.
func Add(a, b Element) Element {
	var res Element
	var c uint64
	res[0], c = bits.Add64(a[0], b[0], 0)
	res[1], c = bits.Add64(a[1], b[1], c)
	res[2], c = bits.Add64(a[2], b[2], c)
	res[3], _ = bits.Add64(a[3], b[3], c)
	return reduceOnce(res)
}

// Sub returns (a - b) mod R.
func Sub(a, b Element) Element {
	var res Element
	var borrow uint64
	res[0], borrow = bits.Sub64(a[0], b[0], 0)
	res[1], borrow = bits.Sub64(a[1], b[1], borrow)
	res[2], borrow = bits.Sub64(a[2], b[2], borrow)
	res[3], borrow = bits.Sub64(a[3], b[3], borrow)
	if borrow != 0 {
		var c uint64
		res[0], c = bits.Add64(res[0], q0, 0)
		res[1], c = bits.Add64(res[1], q1, c)
		res[2], c = bits.Add64(res[2], q2, c)
		res[3], _ = bits.Add64(res[3], q3, c)
	}
	return res
}

// Mul returns (a * b * 2^(-256)) mod R using 4-limb CIOS Montgomery multiplication.
// Because R < 2^254, the high accumulator limb never overflows uint64.
func Mul(a, b Element) Element {
	var t0, t1, t2, t3, t4 uint64
	var hi, lo, s, c, c0, c2, m uint64

	for i := 0; i < 4; i++ {
		ai := a[i]

		// Step 1: t += ai * b
		hi, lo = bits.Mul64(ai, b[0])
		t0, c = bits.Add64(t0, lo, 0)
		c0, _ = bits.Add64(hi, c, 0)

		hi, lo = bits.Mul64(ai, b[1])
		s, c = bits.Add64(t1, lo, 0)
		t1, c2 = bits.Add64(s, c0, 0)
		c0, _ = bits.Add64(hi, c+c2, 0)

		hi, lo = bits.Mul64(ai, b[2])
		s, c = bits.Add64(t2, lo, 0)
		t2, c2 = bits.Add64(s, c0, 0)
		c0, _ = bits.Add64(hi, c+c2, 0)

		hi, lo = bits.Mul64(ai, b[3])
		s, c = bits.Add64(t3, lo, 0)
		t3, c2 = bits.Add64(s, c0, 0)
		t4 = t4 + hi + c + c2

		// Step 2: m = t0 * qInvNeg mod 2^64; t = (t + m * q) >> 64
		m = t0 * qInvNeg

		hi, lo = bits.Mul64(m, q0)
		_, c = bits.Add64(t0, lo, 0)
		c0, _ = bits.Add64(hi, c, 0)

		hi, lo = bits.Mul64(m, q1)
		s, c = bits.Add64(t1, lo, 0)
		t0, c2 = bits.Add64(s, c0, 0)
		c0, _ = bits.Add64(hi, c+c2, 0)

		hi, lo = bits.Mul64(m, q2)
		s, c = bits.Add64(t2, lo, 0)
		t1, c2 = bits.Add64(s, c0, 0)
		c0, _ = bits.Add64(hi, c+c2, 0)

		hi, lo = bits.Mul64(m, q3)
		s, c = bits.Add64(t3, lo, 0)
		t2, c2 = bits.Add64(s, c0, 0)
		t3 = t4 + hi + c + c2
		t4 = 0
	}

	return reduceOnce(Element{t0, t1, t2, t3})
}

// Square returns a^2 mod R.
func Square(a Element) Element {
	return Mul(a, a)
}

// Pow5 returns a^5 mod R (Poseidon S-box).
func Pow5(a Element) Element {
	a2 := Mul(a, a)
	a4 := Mul(a2, a2)
	return Mul(a4, a)
}

func lessThanQ(l0, l1, l2, l3 uint64) bool {
	if l3 != q3 {
		return l3 < q3
	}
	if l2 != q2 {
		return l2 < q2
	}
	if l1 != q1 {
		return l1 < q1
	}
	return l0 < q0
}

func reduceOnce(e Element) Element {
	if lessThanQ(e[0], e[1], e[2], e[3]) {
		return e
	}
	var out Element
	var borrow uint64
	out[0], borrow = bits.Sub64(e[0], q0, 0)
	out[1], borrow = bits.Sub64(e[1], q1, borrow)
	out[2], borrow = bits.Sub64(e[2], q2, borrow)
	out[3], _ = bits.Sub64(e[3], q3, borrow)
	return out
}
