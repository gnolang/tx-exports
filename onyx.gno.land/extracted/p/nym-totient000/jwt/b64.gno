package jwt

// decodeSegment decodes one JWT segment as strict, canonical base64url
// (RFC 7515 §2, RFC 4648 §5): alphabet A–Z a–z 0–9 - _ only, no padding, no
// whitespace, a length that is not 1 mod 4, and zero unused trailing bits, so
// that each byte string has exactly one accepted encoding (spec rule 2).
func decodeSegment(s string) ([]byte, error) {
	n := len(s)
	if n%4 == 1 {
		return nil, ErrBase64
	}
	full := n / 4
	rem := n % 4
	outLen := full * 3
	if rem > 0 {
		outLen += rem - 1
	}
	out := make([]byte, outLen)
	si, di := 0, 0
	for k := 0; k < full; k++ {
		a, b, c, d := decodeMap[s[si]], decodeMap[s[si+1]], decodeMap[s[si+2]], decodeMap[s[si+3]]
		if (a|b|c|d)&0xc0 != 0 {
			return nil, ErrBase64
		}
		out[di] = a<<2 | b>>4
		out[di+1] = b<<4 | c>>2
		out[di+2] = c<<6 | d
		si += 4
		di += 3
	}
	switch rem {
	case 2:
		a, b := decodeMap[s[si]], decodeMap[s[si+1]]
		// The last char's low 4 bits are unused and must be zero.
		if (a|b)&0xc0 != 0 || b&0x0f != 0 {
			return nil, ErrBase64
		}
		out[di] = a<<2 | b>>4
	case 3:
		a, b, c := decodeMap[s[si]], decodeMap[s[si+1]], decodeMap[s[si+2]]
		// The last char's low 2 bits are unused and must be zero.
		if (a|b|c)&0xc0 != 0 || c&0x03 != 0 {
			return nil, ErrBase64
		}
		out[di] = a<<2 | b>>4
		out[di+1] = b<<4 | c>>2
	}
	return out, nil
}

// decodeMap maps a byte to its base64url value (0-63), or 0xff if the byte is
// not in the alphabet. Any value with either top bit set is invalid.
var decodeMap = buildDecodeMap()

func buildDecodeMap() [256]byte {
	var m [256]byte
	for i := range m {
		m[i] = 0xff
	}
	for i := 0; i < len(b64alphabet); i++ {
		m[b64alphabet[i]] = byte(i)
	}
	return m
}

const b64alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

// encodeSegment is unpadded base64url, used to build the expected nonce.
func encodeSegment(b []byte) string {
	out := make([]byte, 0, (len(b)*4+2)/3)
	var acc uint32
	bits := 0
	for _, c := range b {
		acc = acc<<8 | uint32(c)
		bits += 8
		for bits >= 6 {
			bits -= 6
			out = append(out, b64alphabet[(acc>>uint(bits))&63])
		}
		acc &= (1 << uint(bits)) - 1
	}
	if bits > 0 {
		out = append(out, b64alphabet[(acc<<uint(6-bits))&63])
	}
	return string(out)
}
