package keyproof

import (
	"crypto/modexp"
	"math/bits"
)

// fe is a 256-bit integer, 4 little-endian 64-bit limbs. It is used both as a
// field element mod p and as a scalar mod n.
type fe [4]uint64

// secp256k1 field prime p = 2^256 - 2^32 - 977 and group order n.
var fp = fe{0xFFFFFFFEFFFFFC2F, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
var fn = fe{0xBFD25E8CD0364141, 0xBAAEDCE6AF48A03B, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF}

var pBytes, pm2Bytes, sqrtExp, nBytes, nm2Bytes []byte

func init() {
	pBytes = feBytes(fp)
	pm2Bytes = feBytes(fe{0xFFFFFFFEFFFFFC2D, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF})
	sqrtExp = feBytes(fe{0xFFFFFFFFBFFFFF0C, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0x3FFFFFFFFFFFFFFF})
	nBytes = feBytes(fn)
	nm2Bytes = feBytes(fe{0xBFD25E8CD036413F, 0xBAAEDCE6AF48A03B, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF})
}

var oneByte = []byte{1}

func feBytes(a fe) []byte {
	out := make([]byte, 32)
	for i := 0; i < 4; i++ {
		w := a[i]
		for j := 0; j < 8; j++ {
			out[31-8*i-j] = byte(w >> (8 * uint(j)))
		}
	}
	return out
}

// feFromBytes reads a big-endian value of at most 32 bytes (callers check length).
func feFromBytes(b []byte) fe {
	var a fe
	for i := 0; i < 4; i++ {
		var w uint64
		for j := 0; j < 8; j++ {
			w |= uint64(b[len(b)-1-8*i-j]) << (8 * uint(j))
		}
		a[i] = w
	}
	return a
}

func feAdd(a, b fe) fe {
	var r, d fe
	var c, bo uint64
	for i := 0; i < 4; i++ {
		r[i], c = bits.Add64(a[i], b[i], c)
	}
	for i := 0; i < 4; i++ {
		d[i], bo = bits.Sub64(r[i], fp[i], bo)
	}
	if c != 0 || bo == 0 {
		return d
	}
	return r
}

func feSub(a, b fe) fe {
	var r fe
	var bo, c uint64
	for i := 0; i < 4; i++ {
		r[i], bo = bits.Sub64(a[i], b[i], bo)
	}
	if bo != 0 {
		for i := 0; i < 4; i++ {
			r[i], c = bits.Add64(r[i], fp[i], c)
		}
	}
	return r
}

func feIsZero(a fe) bool { return a[0]|a[1]|a[2]|a[3] == 0 }

func feLess(a, b fe) bool {
	for i := 3; i >= 0; i-- {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// feRawSub returns a-b mod 2^256 (caller guarantees a >= b when it matters).
func feRawSub(a, b fe) fe {
	var r fe
	var bo uint64
	for i := 0; i < 4; i++ {
		r[i], bo = bits.Sub64(a[i], b[i], bo)
	}
	return r
}

// mulMod: 4x4 limb schoolbook product (8 limbs), reduced by the native ModExp(x,1,m).
func mulMod(a, b fe, m []byte) fe {
	var x [8]uint64
	for i := 0; i < 4; i++ {
		var carry uint64
		for j := 0; j < 4; j++ {
			hi, lo := bits.Mul64(a[i], b[j])
			var c uint64
			lo, c = bits.Add64(lo, x[i+j], 0)
			hi += c
			lo, c = bits.Add64(lo, carry, 0)
			hi += c
			x[i+j] = lo
			carry = hi
		}
		x[i+4] = carry
	}
	out := make([]byte, 64)
	for i := 0; i < 8; i++ {
		w := x[i]
		for j := 0; j < 8; j++ {
			out[63-8*i-j] = byte(w >> (8 * uint(j)))
		}
	}
	return feFromBytes(modexp.ModExp(out, oneByte, m))
}

func feMul(a, b fe) fe { return mulMod(a, b, pBytes) }
func feInv(a fe) fe    { return feFromBytes(modexp.ModExp(feBytes(a), pm2Bytes, pBytes)) }

// scMul / scInv: arithmetic mod the group order n.
func scMul(a, b fe) fe { return mulMod(a, b, nBytes) }
func scInv(a fe) fe    { return feFromBytes(modexp.ModExp(feBytes(a), nm2Bytes, nBytes)) }

// scalarAdd returns (a+b) mod n, for a,b < n.
func scalarAdd(a, b fe) fe {
	var r, d fe
	var c, bo uint64
	for i := 0; i < 4; i++ {
		r[i], c = bits.Add64(a[i], b[i], c)
	}
	for i := 0; i < 4; i++ {
		d[i], bo = bits.Sub64(r[i], fn[i], bo)
	}
	if c != 0 || bo == 0 {
		return d
	}
	return r
}

// Aff is an affine point (or the point at infinity).
type Aff struct {
	x, y fe
	inf  bool
}

func affAdd(a, b Aff) Aff {
	if a.inf {
		return b
	}
	if b.inf {
		return a
	}
	var l fe
	if a.x == b.x {
		if a.y != b.y || feIsZero(a.y) {
			return Aff{inf: true}
		}
		x2 := feMul(a.x, a.x)
		num := feAdd(feAdd(x2, x2), x2)
		l = feMul(num, feInv(feAdd(a.y, a.y)))
	} else {
		l = feMul(feSub(b.y, a.y), feInv(feSub(b.x, a.x)))
	}
	x := feSub(feSub(feMul(l, l), a.x), b.x)
	y := feSub(feMul(l, feSub(a.x, x)), a.y)
	return Aff{x: x, y: y}
}

// mulGW returns k*G using the w=4 fixed-window table (64 windows x 15 multiples).
func mulGW(k fe) Aff {
	r := Aff{inf: true}
	for j := 0; j < 64; j++ {
		d := int((k[j/16] >> (4 * (uint(j) % 16))) & 15)
		if d != 0 {
			r = affAdd(r, Aff{x: wtab[15*j+d-1][0], y: wtab[15*j+d-1][1]})
		}
	}
	return r
}

// mulPoint returns k*q for an arbitrary point q: 4-bit windows, 14 adds for the
// table of 1..15 multiples, then 4 doublings + at most 1 add per window.
func mulPoint(k fe, q Aff) Aff {
	if q.inf || feIsZero(k) {
		return Aff{inf: true}
	}
	var tab [16]Aff
	tab[1] = q
	tab[2] = affAdd(q, q)
	for d := 3; d < 16; d++ {
		tab[d] = affAdd(tab[d-1], q)
	}
	r := Aff{inf: true}
	for j := 63; j >= 0; j-- {
		if !r.inf {
			r = affAdd(r, r)
			r = affAdd(r, r)
			r = affAdd(r, r)
			r = affAdd(r, r)
		}
		d := int((k[j/16] >> (4 * (uint(j) % 16))) & 15)
		if d != 0 {
			r = affAdd(r, tab[d])
		}
	}
	return r
}

// decompress parses a 33-byte SEC1 compressed point; ok=false if not a curve point.
func decompress(b []byte) (Aff, bool) {
	if len(b) != 33 || (b[0] != 2 && b[0] != 3) {
		return Aff{}, false
	}
	x := feFromBytes(b[1:])
	if !feLess(x, fp) {
		return Aff{}, false
	}
	rhs := feAdd(feMul(feMul(x, x), x), fe{7})
	y := feFromBytes(modexp.ModExp(feBytes(rhs), sqrtExp, pBytes))
	if feMul(y, y) != rhs {
		return Aff{}, false
	}
	if byte(y[0]&1) != b[0]&1 {
		y = feSub(fe{}, y)
	}
	return Aff{x: x, y: y}, true
}

// compressPt serializes to 33-byte SEC1.
func compressPt(p Aff) []byte {
	out := make([]byte, 33)
	out[0] = 2 + byte(p.y[0]&1)
	copy(out[1:], feBytes(p.x))
	return out
}
