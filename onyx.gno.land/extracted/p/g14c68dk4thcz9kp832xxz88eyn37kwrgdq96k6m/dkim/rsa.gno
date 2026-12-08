package dkim

import "crypto/modexp"

// MinRSABits is the smallest RSA modulus accepted (RFC 8301 §3.2).
const MinRSABits = 1024

// MaxRSABits bounds the work of one verification.
const MaxRSABits = 4096

// sha256DigestInfo is the DER prefix of DigestInfo{ sha256, NULL } (RFC 8017 §9.2).
var sha256DigestInfo = []byte{
	0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
	0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
}

// bitLen returns the bit length of a big-endian magnitude.
func bitLen(b []byte) int {
	for i := 0; i < len(b); i++ {
		if b[i] != 0 {
			n := (len(b) - i - 1) * 8
			for c := b[i]; c != 0; c >>= 1 {
				n++
			}
			return n
		}
	}
	return 0
}

// trimLeadingZeros returns b without leading zero bytes.
func trimLeadingZeros(b []byte) []byte {
	for len(b) > 0 && b[0] == 0 {
		b = b[1:]
	}
	return b
}

// lessThan reports whether a < b for big-endian magnitudes of equal length.
func lessThan(a, b []byte) bool {
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// VerifyRSA checks an RSASSA-PKCS1-v1_5 signature over a SHA-256 digest
// (RFC 8017 §8.2.2) using the native crypto/modexp.
//
// n and e are the big-endian modulus and public exponent, digest is the
// 32-byte SHA-256 of the signed data, sig the raw signature.
func VerifyRSA(n, e, digest, sig []byte) bool {
	n = trimLeadingZeros(n)
	e = trimLeadingZeros(e)
	bits := bitLen(n)
	if bits < MinRSABits || bits > MaxRSABits {
		return false
	}
	// The exponent must be odd, greater than 1, and small enough that the
	// modexp stays cheap. Real DKIM keys use 65537.
	if len(e) == 0 || len(e) > 8 || e[len(e)-1]&1 == 0 || (len(e) == 1 && e[0] == 1) {
		return false
	}
	if len(digest) != 32 {
		return false
	}
	k := len(n)
	if len(sig) != k || !lessThan(sig, n) {
		return false
	}
	m := modexp.ModExp(sig, e, n)
	if len(m) != k {
		return false
	}
	// EM = 0x00 || 0x01 || PS (0xff...) || 0x00 || DigestInfo || digest
	tLen := len(sha256DigestInfo) + 32
	psLen := k - 3 - tLen
	if psLen < 8 {
		return false
	}
	ok := m[0] == 0x00 && m[1] == 0x01
	for i := 0; i < psLen; i++ {
		if m[2+i] != 0xff {
			ok = false
		}
	}
	p := 2 + psLen
	if m[p] != 0x00 {
		ok = false
	}
	p++
	for i := 0; i < len(sha256DigestInfo); i++ {
		if m[p+i] != sha256DigestInfo[i] {
			ok = false
		}
	}
	p += len(sha256DigestInfo)
	for i := 0; i < 32; i++ {
		if m[p+i] != digest[i] {
			ok = false
		}
	}
	return ok
}
