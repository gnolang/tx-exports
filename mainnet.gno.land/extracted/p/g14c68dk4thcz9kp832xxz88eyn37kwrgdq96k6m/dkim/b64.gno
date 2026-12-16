package dkim

import "errors"

var ErrBase64 = errors.New("dkim: invalid base64")

// b64Table maps a byte to its base64 value, 0xfe for whitespace (skipped),
// 0xfd for '=' and 0xff for anything else.
var b64Table = func() [256]byte {
	var t [256]byte
	for i := 0; i < 256; i++ {
		t[i] = 0xff
	}
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i := 0; i < len(alphabet); i++ {
		t[alphabet[i]] = byte(i)
	}
	t[' '], t['\t'], t['\r'], t['\n'] = 0xfe, 0xfe, 0xfe, 0xfe
	t['='] = 0xfd
	return t
}()

// decodeBase64 decodes standard padded base64, skipping whitespace (DKIM
// values may be folded). It is a single pass with no per-byte append, which
// is several times cheaper in GnoVM than encoding/base64.
func decodeBase64(s string) ([]byte, error) {
	tbl := b64Table
	b := []byte(s)
	out := make([]byte, len(b)*3/4+3)
	var acc uint32
	bits := uint(0)
	j := 0
	chars := 0
	pad := 0
	for _, c := range b {
		v := tbl[c]
		if v < 64 {
			if pad > 0 {
				return nil, ErrBase64
			}
			acc = acc<<6 | uint32(v)
			bits += 6
			chars++
			if bits >= 8 {
				bits -= 8
				out[j] = byte(acc >> bits)
				j++
			}
			continue
		}
		switch v {
		case 0xfe:
			continue
		case 0xfd:
			pad++
			chars++
			if pad > 2 {
				return nil, ErrBase64
			}
			continue
		}
		return nil, ErrBase64
	}
	if chars%4 != 0 {
		return nil, ErrBase64
	}
	return out[:j], nil
}
