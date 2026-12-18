package life

// Minimal, dependency-free codecs. encoding/hex and encoding/base64 are not
// guaranteed to exist in every Gno stdlib, so the package carries its own.

const hexDigits = "0123456789abcdef"

type codecError struct{ msg string }

func (e *codecError) Error() string { return e.msg }

func errorf(msg string) error { return &codecError{msg} }

// DecodeErr builds an error value (shared with packages importing life).
func DecodeErr(msg string) error { return &codecError{msg} }

// EncodeHex returns the lowercase hex encoding of p.
func EncodeHex(p []byte) string {
	out := make([]byte, len(p)*2)
	for i, v := range p {
		out[i*2] = hexDigits[v>>4]
		out[i*2+1] = hexDigits[v&0x0f]
	}
	return string(out)
}

func fromHexChar(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

// DecodeHex decodes a hex string (either case). The length must be even.
func DecodeHex(s string) ([]byte, error) {
	if len(s)%2 != 0 {
		return nil, errorf("hex: odd length")
	}
	out := make([]byte, len(s)/2)
	for i := 0; i < len(out); i++ {
		hi, ok1 := fromHexChar(s[i*2])
		lo, ok2 := fromHexChar(s[i*2+1])
		if !ok1 || !ok2 {
			return nil, errorf("hex: invalid character at " + itoa(i*2))
		}
		out[i] = hi<<4 | lo
	}
	return out, nil
}

const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// EncodeBase64 is standard padded base64 (used for data: SVG images).
func EncodeBase64(p []byte) string {
	out := make([]byte, 0, (len(p)+2)/3*4)
	for i := 0; i < len(p); i += 3 {
		var n uint32
		rem := len(p) - i
		n = uint32(p[i]) << 16
		if rem > 1 {
			n |= uint32(p[i+1]) << 8
		}
		if rem > 2 {
			n |= uint32(p[i+2])
		}
		out = append(out, b64[n>>18&63], b64[n>>12&63])
		if rem > 1 {
			out = append(out, b64[n>>6&63])
		} else {
			out = append(out, '=')
		}
		if rem > 2 {
			out = append(out, b64[n&63])
		} else {
			out = append(out, '=')
		}
	}
	return string(out)
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
