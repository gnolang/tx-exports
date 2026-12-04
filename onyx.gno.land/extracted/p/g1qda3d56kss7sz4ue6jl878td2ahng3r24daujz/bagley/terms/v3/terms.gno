// Package terms is Bagley's stateless, reusable agreement encoding library.
package terms

import (
	"crypto/bech32"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const MaxAmount int64 = 1000000000000
const MaxLifetime int64 = 30 * 86400000

func Address(s string) bool {
	if len(s) != 40 {
		return false
	}
	hrp, data, err := bech32.DecodeToBase256(s)
	return err == nil && hrp == "g" && len(data) == 20
}
func Project(s string) bool {
	if len(s) < 3 || len(s) > 40 || s[0] < 'a' || s[0] > 'z' {
		return false
	}
	for _, c := range s {
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}
func Role(s string) bool { return s == "maintainer" || s == "reviewer" || s == "member" }
func Require(ok bool, message string) {
	if !ok {
		panic(message)
	}
}
func Number(n int64) string { return strconv.FormatInt(n, 10) }

// Digest uses UTF-8 byte length prefixes; field boundaries are unambiguous.
// Caller supplies domain, chain, realm, version, and all effect parameters.
func Digest(fields []string) string {
	var b strings.Builder
	for _, field := range fields {
		b.WriteString(strconv.Itoa(len(field)))
		b.WriteString(":")
		b.WriteString(field)
	}
	h := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(h[:])
}

// Quote emits a JSON string without Go-only \x escapes or unsafe interpolation.
func Quote(s string) string {
	const digits = "0123456789abcdef"
	var b strings.Builder
	b.WriteString("\"")
	for _, c := range []byte(s) {
		if c == '"' || c == '\\' {
			b.WriteByte('\\')
			b.WriteByte(c)
		} else if c < 32 {
			b.WriteString("\\u00")
			b.WriteByte(digits[c>>4])
			b.WriteByte(digits[c&15])
		} else {
			b.WriteByte(c)
		}
	}
	b.WriteString("\"")
	return b.String()
}
func Bool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
