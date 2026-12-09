// Package rs256 verifies RSASSA-PKCS1-v1_5 signatures with SHA-256 (JWT "RS256")
// for 2048-bit keys with public exponent 65537, using the native crypto/modexp.
//
// Verification is encode-then-compare (RFC 8017 §8.2.2): the expected encoded
// message is built from the digest and compared, byte for byte, with the result
// of the RSA operation. The padding is never parsed, which closes the
// Bleichenbacher-2006 family of forgeries (garbage after the hash, short or
// BER-encoded padding, missing NULL).
//
// The rules below are numbered as in the Totient build spec:
//
//  6. The modulus is exactly 256 bytes, its top bit is set and it is odd.
//     The exponent is exactly 65537 (it is not a parameter).
//  7. The signature is exactly 256 bytes and, as an integer, less than the modulus.
//  8. m = sig^65537 mod n must come back as exactly 256 bytes.
//  9. m must equal 00 01 FF×202 00 || DigestInfo(SHA-256) || digest.
package rs256

import (
	"crypto/modexp"
	"crypto/sha256"
	"errors"
)

// ModulusLen is the only accepted modulus and signature length, in bytes.
const ModulusLen = 256

var (
	ErrModulusLength   = errors.New("rs256: modulus must be exactly 256 bytes")
	ErrModulusTopBit   = errors.New("rs256: modulus must have its top bit set")
	ErrModulusEven     = errors.New("rs256: modulus must be odd")
	ErrDigestLength    = errors.New("rs256: digest must be 32 bytes")
	ErrSignatureLength = errors.New("rs256: signature must be exactly 256 bytes")
	ErrSignatureRange  = errors.New("rs256: signature must be less than the modulus")
	ErrModExp          = errors.New("rs256: modular exponentiation failed")
	ErrBadSignature    = errors.New("rs256: signature does not match")
)

// exponent65537 is the only public exponent Verify accepts.
var exponent65537 = []byte{0x01, 0x00, 0x01}

// digestInfoSHA256 is the DER prefix of DigestInfo{sha256, NULL, OCTET STRING(32)}.
var digestInfoSHA256 = []byte{
	0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
	0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
}

// Verify reports whether sig is a valid RS256 signature of message under the
// 2048-bit public key with modulus n (big-endian) and exponent 65537.
// It returns nil on success and a named error otherwise.
func Verify(n, message, sig []byte) error {
	digest := sha256.Sum256(message)
	return VerifyDigest(n, digest[:], sig)
}

// VerifyDigest is Verify for a precomputed SHA-256 digest.
func VerifyDigest(n, digest, sig []byte) error {
	if err := CheckModulus(n); err != nil {
		return err
	}
	return verify(n, exponent65537, digest, sig)
}

// CheckModulus enforces rule 6 on a modulus.
func CheckModulus(n []byte) error {
	if len(n) != ModulusLen {
		return ErrModulusLength
	}
	if n[0]&0x80 == 0 {
		return ErrModulusTopBit
	}
	if n[ModulusLen-1]&1 == 0 {
		return ErrModulusEven
	}
	return nil
}

// verify is the RSA core with the exponent as a parameter. Only tests call it
// with another exponent (Wycheproof includes e = 3 keys); Verify always passes
// 65537. n must already have passed CheckModulus.
func verify(n, e, digest, sig []byte) error {
	if len(digest) != sha256.Size {
		return ErrDigestLength
	}
	if len(sig) != ModulusLen {
		return ErrSignatureLength
	}
	if !lessThan(sig, n) {
		return ErrSignatureRange
	}
	m := modexp.ModExp(sig, e, n)
	if len(m) != ModulusLen {
		return ErrModExp
	}
	if !equal(m, encode(digest)) {
		return ErrBadSignature
	}
	return nil
}

// encode builds the 256-byte EMSA-PKCS1-v1_5 encoding of a SHA-256 digest.
func encode(digest []byte) []byte {
	em := make([]byte, ModulusLen)
	em[0] = 0x00
	em[1] = 0x01
	psEnd := ModulusLen - len(digestInfoSHA256) - len(digest) - 1 // index of the 0x00 separator
	for i := 2; i < psEnd; i++ {
		em[i] = 0xff
	}
	em[psEnd] = 0x00
	copy(em[psEnd+1:], digestInfoSHA256)
	copy(em[psEnd+1+len(digestInfoSHA256):], digest)
	return em
}

// lessThan reports whether a < b for equal-length big-endian byte strings.
func lessThan(a, b []byte) bool {
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// equal compares two byte strings of the same length without an early exit.
func equal(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	var diff byte
	for i := 0; i < len(a); i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}
