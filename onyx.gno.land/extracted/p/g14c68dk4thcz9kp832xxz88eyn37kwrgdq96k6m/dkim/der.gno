package dkim

import "errors"

var ErrBadDER = errors.New("dkim: malformed RSA public key")

// rsaEncryptionOID is 1.2.840.113549.1.1.1 in DER.
var rsaEncryptionOID = []byte{0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01}

// derElem reads one DER element at b[0:], returning its tag, contents and the
// bytes after it. Only definite lengths of up to 3 length bytes are accepted.
func derElem(b []byte) (tag byte, content, rest []byte, err error) {
	if len(b) < 2 {
		return 0, nil, nil, ErrBadDER
	}
	tag = b[0]
	l := int(b[1])
	off := 2
	if l&0x80 != 0 {
		n := l & 0x7f
		if n == 0 || n > 3 || len(b) < 2+n {
			return 0, nil, nil, ErrBadDER
		}
		l = 0
		for i := 0; i < n; i++ {
			l = l<<8 | int(b[2+i])
		}
		if l < 128 { // DER requires the short form here
			return 0, nil, nil, ErrBadDER
		}
		off = 2 + n
	}
	if l > len(b)-off {
		return 0, nil, nil, ErrBadDER
	}
	return tag, b[off : off+l], b[off+l:], nil
}

// derInteger reads a non-negative INTEGER and returns its big-endian
// magnitude with leading zero bytes removed.
func derInteger(b []byte) (val, rest []byte, err error) {
	tag, c, rest, err := derElem(b)
	if err != nil {
		return nil, nil, err
	}
	if tag != 0x02 || len(c) == 0 || c[0]&0x80 != 0 {
		return nil, nil, ErrBadDER
	}
	for len(c) > 1 && c[0] == 0 {
		c = c[1:]
	}
	return c, rest, nil
}

// parsePKCS1 parses RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }.
func parsePKCS1(b []byte) (n, e []byte, err error) {
	tag, seq, rest, err := derElem(b)
	if err != nil {
		return nil, nil, err
	}
	if tag != 0x30 || len(rest) != 0 {
		return nil, nil, ErrBadDER
	}
	n, seq, err = derInteger(seq)
	if err != nil {
		return nil, nil, err
	}
	e, seq, err = derInteger(seq)
	if err != nil {
		return nil, nil, err
	}
	if len(seq) != 0 {
		return nil, nil, ErrBadDER
	}
	return n, e, nil
}

// ParseRSAPublicKey parses a DER RSA public key. It accepts a
// SubjectPublicKeyInfo (what DKIM records publish) and falls back to a bare
// PKCS#1 RSAPublicKey.
//
//	SubjectPublicKeyInfo ::= SEQUENCE {
//	    algorithm  SEQUENCE { OID rsaEncryption, NULL },
//	    subjectPublicKey BIT STRING (RSAPublicKey) }
func ParseRSAPublicKey(der []byte) (n, e []byte, err error) {
	n, e, err = parseSPKI(der)
	if err == nil {
		return n, e, nil
	}
	return parsePKCS1(der)
}

func parseSPKI(der []byte) (n, e []byte, err error) {
	tag, spki, rest, err := derElem(der)
	if err != nil {
		return nil, nil, err
	}
	if tag != 0x30 || len(rest) != 0 {
		return nil, nil, ErrBadDER
	}
	tag, alg, spki, err := derElem(spki)
	if err != nil || tag != 0x30 {
		return nil, nil, ErrBadDER
	}
	tag, oid, params, err := derElem(alg)
	if err != nil || tag != 0x06 || !bytesEqual(oid, rsaEncryptionOID) {
		return nil, nil, ErrBadDER
	}
	// Parameters must be absent or NULL.
	if len(params) != 0 {
		tag, nul, more, err := derElem(params)
		if err != nil || tag != 0x05 || len(nul) != 0 || len(more) != 0 {
			return nil, nil, ErrBadDER
		}
	}
	tag, bits, rest, err := derElem(spki)
	if err != nil || tag != 0x03 || len(rest) != 0 || len(bits) < 1 || bits[0] != 0 {
		return nil, nil, ErrBadDER
	}
	return parsePKCS1(bits[1:])
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
