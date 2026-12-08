package seasoncodec

func EncodeHex(b []byte) string {
	const hextable = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[i*2] = hextable[v>>4]
		out[i*2+1] = hextable[v&0x0f]
	}
	return string(out)
}

func DecodeHex(s string) ([]byte, error) {
	if len(s)%2 != 0 {
		return nil, errf("hex length must be even")
	}
	out := make([]byte, len(s)/2)
	for i := 0; i < len(out); i++ {
		hi, ok := fromHexChar(s[i*2])
		if !ok {
			return nil, errf("invalid hex character")
		}
		lo, ok := fromHexChar(s[i*2+1])
		if !ok {
			return nil, errf("invalid hex character")
		}
		out[i] = (hi << 4) | lo
	}
	return out, nil
}

func DecodeHexMax(s string, maxBytes int, name string) ([]byte, error) {
	if len(s) > maxBytes*2 {
		return nil, errf(name + " too large")
	}
	b, err := DecodeHex(s)
	if err != nil {
		return nil, err
	}
	if len(b) > maxBytes {
		return nil, errf(name + " too large")
	}
	return b, nil
}

func fromHexChar(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	default:
		// uppercase and any other char rejected
		return 0, false
	}
}
