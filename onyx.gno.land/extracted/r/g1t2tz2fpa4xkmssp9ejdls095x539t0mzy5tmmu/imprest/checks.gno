package imprest

import (
	"strconv"
	"strings"
)

func checkName(s string) string {
	s = strings.TrimSpace(s)
	if len(s) == 0 || len(s) > 48 || hasControl(s) {
		panic(ErrBadName)
	}
	return s
}

func checkPurpose(s string) string {
	s = strings.TrimSpace(s)
	if len(s) < 3 || len(s) > 80 || hasControl(s) {
		panic(ErrNoPurpose)
	}
	return s
}

// checkReceipt accepts an empty string (no photo) or a 64-character
// lowercase or uppercase hex SHA-256 fingerprint.
func checkReceipt(s string) string {
	if s == "" {
		return ""
	}
	if len(s) != 64 {
		panic(ErrBadReceipt)
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok {
			panic(ErrBadReceipt)
		}
	}
	return strings.ToLower(s)
}

func checkAddr(a address) {
	if !a.IsValid() {
		panic(ErrBadAddress)
	}
}

func hasControl(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return true
		}
	}
	return false
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func itoa(n int) string     { return strconv.Itoa(n) }
func i64toa(n int64) string { return strconv.FormatInt(n, 10) }
