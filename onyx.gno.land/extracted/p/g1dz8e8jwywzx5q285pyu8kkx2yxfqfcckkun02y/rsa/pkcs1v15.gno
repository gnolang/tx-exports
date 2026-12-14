// Package rsa implements RFC 8017 RSASSA-PKCS1-v1_5 SHA-256 signature verification
// accelerated by Gno v1.8.1's native crypto/modexp binding, plus ASN.1 SPKI key parsing
// for DNS DKIM public keys.
package rsa

import (
	"bytes"
	"crypto/modexp"
	"errors"
)

const (
	// MinModulusBytes enforces at least 1024-bit RSA keys.
	MinModulusBytes = 128
	// MaxModulusBytes matches crypto/modexp.MaxOperandLen (8192-bit RSA).
	MaxModulusBytes = 1024
)

// ASN.1 DER DigestInfo prefix for SHA-256 (RFC 8017 §9.2):
// SEQUENCE { SEQUENCE { OID sha256, NULL }, OCTET STRING (32 bytes) }
var sha256DigestInfoPrefix = []byte{
	0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
	0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05,
	0x00, 0x04, 0x20,
}

// PublicKey holds a big-endian RSA public key (N, E).
type PublicKey struct {
	N []byte
	E []byte
}

// VerifyPKCS1v15SHA256 verifies an RSASSA-PKCS1-v1_5 SHA-256 signature over a 32-byte digest.
// Enforces:
//   - 1024 <= bitlen(N) <= 8192, canonical (no leading 0x00), odd N
//   - odd E >= 3
//   - len(sig) == len(N) and 0 < sig < N
//   - exact Bleichenbacher-proof PKCS#1 v1.5 block:
//     0x00 || 0x01 || 0xFF... (len >= 8) || 0x00 || DigestInfo(SHA-256) || msgHash
//     with zero unvalidated padding or trailing bytes.
func VerifyPKCS1v15SHA256(n, e, msgHash, sig []byte) error {
	if len(msgHash) != 32 {
		return errors.New("rsa: msgHash must be 32 bytes (SHA-256)")
	}
	k := len(n)
	if k < MinModulusBytes || k > MaxModulusBytes {
		return errors.New("rsa: modulus length must be between 128 and 1024 bytes")
	}
	if n[0] == 0x00 {
		return errors.New("rsa: non-canonical modulus with leading zero byte")
	}
	if n[k-1]&1 == 0 {
		return errors.New("rsa: modulus must be odd")
	}
	if err := validateExponent(e); err != nil {
		return err
	}
	if len(sig) != k {
		return errors.New("rsa: signature length must equal modulus length")
	}
	if bytes.Compare(sig, n) >= 0 {
		return errors.New("rsa: signature integer must be strictly less than modulus")
	}

	em := modexp.ModExp(sig, e, n)
	if len(em) != k {
		return errors.New("rsa: modexp returned unexpected output length")
	}

	// Exact PKCS#1 v1.5 block layout:
	//   em[0]          = 0x00
	//   em[1]          = 0x01
	//   em[2..2+psLen] = 0xFF (psLen = k - 3 - 19 - 32 >= 8)
	//   em[2+psLen]    = 0x00
	//   em[3+psLen..k-32] = sha256DigestInfoPrefix (19 bytes)
	//   em[k-32..k]    = msgHash (32 bytes)
	tLen := len(sha256DigestInfoPrefix) + 32
	psLen := k - tLen - 3
	if psLen < 8 {
		return errors.New("rsa: modulus too short for PKCS#1 v1.5 padding")
	}

	var diff byte
	diff |= em[0] ^ 0x00
	diff |= em[1] ^ 0x01
	for i := 2; i < 2+psLen; i++ {
		diff |= em[i] ^ 0xff
	}
	diff |= em[2+psLen] ^ 0x00

	off := 3 + psLen
	for i := 0; i < len(sha256DigestInfoPrefix); i++ {
		diff |= em[off+i] ^ sha256DigestInfoPrefix[i]
	}
	hashOff := off + len(sha256DigestInfoPrefix)
	for i := 0; i < 32; i++ {
		diff |= em[hashOff+i] ^ msgHash[i]
	}
	if diff != 0 {
		return errors.New("rsa: invalid PKCS#1 v1.5 SHA-256 signature")
	}
	return nil
}

func validateExponent(e []byte) error {
	// Trim leading zero bytes
	i := 0
	for i < len(e) && e[i] == 0 {
		i++
	}
	e = e[i:]
	if len(e) == 0 || len(e) > MaxModulusBytes {
		return errors.New("rsa: invalid public exponent length")
	}
	if e[len(e)-1]&1 == 0 {
		return errors.New("rsa: public exponent must be odd")
	}
	if len(e) == 1 && e[0] < 3 {
		return errors.New("rsa: public exponent must be >= 3")
	}
	return nil
}
