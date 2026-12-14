package rsa

import (
	"bytes"
	"encoding/base64"
	"errors"
)

// ASN.1 DER rsaEncryption AlgorithmIdentifier:
// SEQUENCE { OID 1.2.840.113549.1.1.1 (rsaEncryption), NULL }
var rsaEncryptionAlgID = []byte{
	0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86,
	0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00,
}

// ParseSPKIPublicKeyBase64 parses a base64-encoded SubjectPublicKeyInfo (as found in
// DNS DKIM `p=` TXT records) into canonical big-endian (N, E).
func ParseSPKIPublicKeyBase64(b64 string) (PublicKey, error) {
	der, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		return PublicKey{}, errors.New("rsa: invalid base64 SPKI public key")
	}
	return ParseSPKIPublicKey(der)
}

// ParseSPKIPublicKey parses a DER-encoded X.509 SubjectPublicKeyInfo (or raw PKCS#1
// RSAPublicKey) into canonical big-endian (N, E).
func ParseSPKIPublicKey(der []byte) (PublicKey, error) {
	seq, rem, err := readDERElement(der, 0x30)
	if err != nil || len(rem) != 0 {
		return PublicKey{}, errors.New("rsa: invalid outer DER SEQUENCE")
	}

	// Check if SPKI (starts with rsaEncryption AlgorithmIdentifier) vs raw PKCS#1 RSAPublicKey
	if bytes.HasPrefix(seq, rsaEncryptionAlgID) {
		rest := seq[len(rsaEncryptionAlgID):]
		bitStr, rem2, err := readDERElement(rest, 0x03)
		if err != nil || len(rem2) != 0 || len(bitStr) < 2 || bitStr[0] != 0x00 {
			return PublicKey{}, errors.New("rsa: invalid SPKI BIT STRING")
		}
		innerSeq, rem3, err := readDERElement(bitStr[1:], 0x30)
		if err != nil || len(rem3) != 0 {
			return PublicKey{}, errors.New("rsa: invalid inner RSAPublicKey SEQUENCE")
		}
		seq = innerSeq
	}

	nRaw, rest, err := readDERElement(seq, 0x02)
	if err != nil {
		return PublicKey{}, errors.New("rsa: invalid modulus INTEGER")
	}
	eRaw, rem4, err := readDERElement(rest, 0x02)
	if err != nil || len(rem4) != 0 {
		return PublicKey{}, errors.New("rsa: invalid exponent INTEGER")
	}

	n, err := stripPositiveDERInt(nRaw)
	if err != nil {
		return PublicKey{}, err
	}
	e, err := stripPositiveDERInt(eRaw)
	if err != nil {
		return PublicKey{}, err
	}
	if len(n) < MinModulusBytes || len(n) > MaxModulusBytes || n[len(n)-1]&1 == 0 {
		return PublicKey{}, errors.New("rsa: invalid modulus size or parity")
	}
	if err := validateExponent(e); err != nil {
		return PublicKey{}, err
	}
	return PublicKey{N: n, E: e}, nil
}

func stripPositiveDERInt(b []byte) ([]byte, error) {
	if len(b) == 0 || b[0]&0x80 != 0 {
		return nil, errors.New("rsa: empty or negative DER INTEGER")
	}
	if b[0] == 0x00 {
		if len(b) == 1 || b[1]&0x80 == 0 {
			return nil, errors.New("rsa: non-minimal leading zero in DER INTEGER")
		}
		b = b[1:]
	}
	out := make([]byte, len(b))
	copy(out, b)
	return out, nil
}

func readDERElement(data []byte, expectedTag byte) (content, rest []byte, err error) {
	if len(data) < 2 || data[0] != expectedTag {
		return nil, nil, errors.New("rsa: unexpected DER tag")
	}
	l := int(data[1])
	pos := 2
	if l >= 0x80 {
		numBytes := l & 0x7f
		if numBytes == 0 || numBytes > 2 || pos+numBytes > len(data) {
			return nil, nil, errors.New("rsa: unsupported DER length")
		}
		l = 0
		for i := 0; i < numBytes; i++ {
			l = (l << 8) | int(data[pos+i])
		}
		pos += numBytes
		if l < 0x80 {
			return nil, nil, errors.New("rsa: non-minimal DER length encoding")
		}
	}
	if pos+l > len(data) {
		return nil, nil, errors.New("rsa: truncated DER element")
	}
	return data[pos : pos+l], data[pos+l:], nil
}
