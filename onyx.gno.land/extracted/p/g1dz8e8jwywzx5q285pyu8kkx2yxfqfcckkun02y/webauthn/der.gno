package webauthn

import "errors"

// ParseSignature accepts either:
//   - a raw 64-byte IEEE P1363 (r || s) P-256 signature, or
//   - a strict ASN.1 DER SEQUENCE { INTEGER r, INTEGER s } signature (standard WebAuthn output).
//
// Returns 32-byte big-endian (r, s).
func ParseSignature(sig []byte) (r, s []byte, err error) {
	if len(sig) == 64 && sig[0] != 0x30 {
		r = make([]byte, 32)
		s = make([]byte, 32)
		copy(r, sig[0:32])
		copy(s, sig[32:64])
		return r, s, nil
	}
	return ParseDERSignature(sig)
}

// ParseDERSignature strictly decodes an ASN.1 DER ECDSA P-256 signature,
// rejecting non-minimal lengths, negative integers, redundant leading zeros,
// oversized integers (>32 bytes), and trailing garbage.
func ParseDERSignature(der []byte) (r, s []byte, err error) {
	// Minimum valid DER: 30 06 02 01 01 02 01 01 (8 bytes); max P-256 DER: 72 bytes.
	if len(der) < 8 || len(der) > 72 {
		return nil, nil, errors.New("webauthn: invalid DER signature length")
	}
	if der[0] != 0x30 {
		return nil, nil, errors.New("webauthn: DER signature must start with SEQUENCE tag 0x30")
	}
	seqLen := int(der[1])
	if seqLen >= 0x80 || 2+seqLen != len(der) {
		return nil, nil, errors.New("webauthn: non-minimal DER length or trailing bytes")
	}

	pos := 2
	r, pos, err = parseDERInt32(der, pos)
	if err != nil {
		return nil, nil, err
	}
	s, pos, err = parseDERInt32(der, pos)
	if err != nil {
		return nil, nil, err
	}
	if pos != len(der) {
		return nil, nil, errors.New("webauthn: trailing garbage inside DER SEQUENCE")
	}
	return r, s, nil
}

func parseDERInt32(der []byte, pos int) ([]byte, int, error) {
	if pos+2 > len(der) || der[pos] != 0x02 {
		return nil, pos, errors.New("webauthn: expected ASN.1 INTEGER tag 0x02")
	}
	n := int(der[pos+1])
	pos += 2
	if n == 0 || n >= 0x80 || pos+n > len(der) {
		return nil, pos, errors.New("webauthn: invalid DER INTEGER length")
	}
	val := der[pos : pos+n]
	pos += n

	// Reject negative DER integers (high bit set without leading 0x00)
	if val[0]&0x80 != 0 {
		return nil, pos, errors.New("webauthn: negative DER INTEGER")
	}
	// Reject non-minimal leading 0x00 padding (0x00 is only valid if next byte has MSB set)
	if val[0] == 0x00 {
		if n == 1 || (val[1]&0x80) == 0 {
			return nil, pos, errors.New("webauthn: non-minimal leading zero in DER INTEGER")
		}
		val = val[1:]
	}
	if len(val) > 32 {
		return nil, pos, errors.New("webauthn: DER INTEGER exceeds 32 bytes")
	}

	out := make([]byte, 32)
	copy(out[32-len(val):], val)
	return out, pos, nil
}
