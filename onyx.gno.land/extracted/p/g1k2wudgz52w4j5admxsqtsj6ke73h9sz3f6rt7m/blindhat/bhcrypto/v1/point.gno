package bhcrypto

import (
	"crypto/bn254"
)

// Point is a BN254 G1 point: x|y, 32 bytes each, big-endian. The identity is
// 64 zero bytes, as in EIP-196.
type Point [64]byte

// Scalar is a big-endian integer below the group order.
type Scalar [32]byte

// fieldOrder is the base field modulus p.
var fieldOrder = [32]byte{
	0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29, 0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
	0x97, 0x81, 0x6a, 0x91, 0x68, 0x71, 0xca, 0x8d, 0x3c, 0x20, 0x8c, 0x16, 0xd8, 0x7c, 0xfd, 0x47,
}

// groupOrder is r, the order of G1.
var groupOrder = [32]byte{
	0x30, 0x64, 0x4e, 0x72, 0xe1, 0x31, 0xa0, 0x29, 0xb8, 0x50, 0x45, 0xb6, 0x81, 0x81, 0x58, 0x5d,
	0x28, 0x33, 0xe8, 0x48, 0x79, 0xb9, 0x70, 0x91, 0x43, 0xe1, 0xf5, 0x93, 0xf0, 0x00, 0x00, 0x01,
}

// Generator returns G = (1, 2).
func Generator() Point {
	var g Point
	g[31] = 1
	g[63] = 2
	return g
}

// IsIdentity reports whether p is the identity.
func (p Point) IsIdentity() bool {
	for _, b := range p {
		if b != 0 {
			return false
		}
	}
	return true
}

// lessThan compares two 32-byte big-endian integers.
func lessThan(a []byte, b [32]byte) bool {
	for i := 0; i < 32; i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// DecodePoint reads 64 bytes, rejecting unreduced coordinates and points off
// the curve. The identity is accepted only when allowIdentity is set.
func DecodePoint(b []byte, allowIdentity bool) (Point, bool) {
	var p Point
	if len(b) != 64 || !lessThan(b[:32], fieldOrder) || !lessThan(b[32:], fieldOrder) {
		return p, false
	}
	copy(p[:], b)
	if p.IsIdentity() {
		return p, allowIdentity
	}
	// G1Add rejects a point off the curve; adding the identity changes nothing.
	// A rejection can arrive as an empty slice rather than nil, so check the length.
	in := make([]byte, 128)
	copy(in, b)
	if len(bn254.G1Add(in)) != 64 {
		return p, false
	}
	return p, true
}

// DecodeScalar reads 32 bytes, which must be below the group order.
func DecodeScalar(b []byte) (Scalar, bool) {
	var s Scalar
	if len(b) != 32 || !lessThan(b, groupOrder) {
		return s, false
	}
	copy(s[:], b)
	return s, true
}

// Add returns a + b. Both must be valid points.
func Add(a, b Point) Point {
	in := make([]byte, 128)
	copy(in, a[:])
	copy(in[64:], b[:])
	return mustPoint(bn254.G1Add(in))
}

// Mul returns s·p. The point must be valid; the scalar may be any 32 bytes.
func Mul(p Point, s Scalar) Point {
	in := make([]byte, 96)
	copy(in, p[:])
	copy(in[64:], s[:])
	return mustPoint(bn254.G1Mul(in))
}

// Neg returns −p, which is (x, p − y).
func Neg(p Point) Point {
	if p.IsIdentity() {
		return p
	}
	out := p
	borrow := 0
	for i := 31; i >= 0; i-- {
		d := int(fieldOrder[i]) - int(p[32+i]) - borrow
		borrow = 0
		if d < 0 {
			d += 256
			borrow = 1
		}
		out[32+i] = byte(d)
	}
	return out
}

func mustPoint(b []byte) Point {
	if len(b) != 64 {
		panic("bhcrypto: invalid point")
	}
	var p Point
	copy(p[:], b)
	return p
}
