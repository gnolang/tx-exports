// Package demos holds small libraries for the BreakIt demo bounties.
// Three of them have real, honest bugs; one is correct on purpose.
// Each library has a matching pure check function in checks.gno.
package demos

import (
	"encoding/base64"
	"strconv"
)

// ParseU64 turns decimal digits into a uint64.
// BUG (real): it never checks for overflow, so values past 2^64-1 wrap.
func ParseU64(s string) uint64 {
	var n uint64
	for i := 0; i < len(s); i++ {
		n = n*10 + uint64(s[i]-'0')
	}
	return n
}

// FormatU64 writes n as decimal digits.
func FormatU64(n uint64) string { return strconv.FormatUint(n, 10) }

// AddI64 adds two int64 values and reports whether the sum fit.
// BUG (real): it only checks the positive edge, so a negative overflow
// is reported as fine.
func AddI64(a, b int64) (int64, bool) {
	s := a + b
	if a > 0 && b > 0 && s < 0 {
		return s, false
	}
	return s, true
}

// DecodeHex turns hex text into bytes.
// BUG (real): it assumes an even length and writes past the end of its
// buffer on odd input, which crashes.
func DecodeHex(s string) []byte {
	out := make([]byte, len(s)/2)
	for i := 0; i < len(s); i++ {
		v := hexVal(s[i])
		if i%2 == 0 {
			out[i/2] = v << 4
		} else {
			out[i/2] |= v
		}
	}
	return out
}

func hexVal(c byte) byte {
	switch {
	case c >= '0' && c <= '9':
		return c - '0'
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10
	}
	return 0
}

// B64RoundTrip encodes then decodes with the standard library. Correct.
func B64RoundTrip(s string) (string, error) {
	d, err := base64.StdEncoding.DecodeString(base64.StdEncoding.EncodeToString([]byte(s)))
	return string(d), err
}
