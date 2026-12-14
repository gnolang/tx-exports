package proofpass

import (
	"chain/markdown"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	MaxDisplayName  = 48
	MaxBio          = 160
	MaxIssuerName   = 64
	MaxWebsite      = 200
	MinKind         = 3
	MaxKind         = 64
	MaxTitle        = 64
	MaxDescription  = 300
	EvidenceHashLen = 64 // hex-encoded SHA-256

	DefaultPageSize = 20
	MaxPageSize     = 50
)

// cleanText normalizes user text: strips bidi/zero-width controls and
// surrounding whitespace. It does not change length limits.
func cleanText(s string) string {
	return strings.TrimSpace(markdown.StripBidiAndZeroWidth(s))
}

// checkText validates a single-line public text field and returns the
// cleaned value. Control characters (including newlines) are rejected so
// stored text can never break the Markdown structure of Render.
func checkText(field, s string, min, max int) string {
	s = cleanText(s)
	if !utf8.ValidString(s) {
		panic(errInvalid(field, "must be valid UTF-8"))
	}
	n := utf8.RuneCountInString(s)
	if n < min {
		if min == 1 {
			panic(errInvalid(field, "is required"))
		}
		panic(errInvalid(field, "is too short"))
	}
	if n > max {
		panic(errInvalid(field, "is too long"))
	}
	for _, r := range s {
		if unicode.IsControl(r) || r == 0x2028 || r == 0x2029 {
			panic(errInvalid(field, "contains control characters"))
		}
	}
	return s
}

// checkKind validates an ASCII credential slug such as "hackathon.builder":
// lowercase letters and digits, segments joined by single '.', '-' or '_'.
func checkKind(kind string) string {
	if len(kind) < MinKind || len(kind) > MaxKind {
		panic(errInvalid("kind", "must be 3-64 characters"))
	}
	prevSep := true // disallow a leading separator
	for i := 0; i < len(kind); i++ {
		c := kind[i]
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
			prevSep = false
		case c == '.' || c == '-' || c == '_':
			if prevSep {
				panic(errInvalid("kind", "has a misplaced separator"))
			}
			prevSep = true
		default:
			panic(errInvalid("kind", "must use only a-z, 0-9, '.', '-', '_'"))
		}
	}
	if prevSep {
		panic(errInvalid("kind", "has a misplaced separator"))
	}
	return kind
}

// checkEvidenceHash accepts "" or a 64-char hex SHA-256 digest (normalized to lowercase).
func checkEvidenceHash(h string) string {
	h = strings.TrimSpace(h)
	if h == "" {
		return ""
	}
	h = strings.TrimPrefix(strings.ToLower(h), "0x")
	if len(h) != EvidenceHashLen {
		panic(errInvalid("evidenceHash", "must be a 64-character hex SHA-256 digest"))
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic(errInvalid("evidenceHash", "must be hexadecimal"))
		}
	}
	return h
}

// checkWebsite accepts "" or an https URL restricted to a conservative
// character set, so it can be rendered as a Markdown link without escaping
// out of the link destination.
func checkWebsite(u string) string {
	u = strings.TrimSpace(u)
	if u == "" {
		return ""
	}
	if len(u) > MaxWebsite {
		panic(errInvalid("website", "is too long"))
	}
	if !strings.HasPrefix(u, "https://") || len(u) <= len("https://") {
		panic(errInvalid("website", "must start with https://"))
	}
	host := u[len("https://"):]
	if host[0] == '/' || host[0] == '.' || host[0] == '@' {
		panic(errInvalid("website", "has an invalid host"))
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			strings.IndexByte("-._~:/?#@!$&+,;=%", c) >= 0
		if !ok {
			panic(errInvalid("website", "contains a disallowed character"))
		}
	}
	return u
}

func checkAddress(field string, a address) {
	if !a.IsValid() {
		panic(errInvalid(field, "is not a valid address"))
	}
}

func clampLimit(limit int) int {
	if limit <= 0 {
		return DefaultPageSize
	}
	if limit > MaxPageSize {
		return MaxPageSize
	}
	return limit
}

func errInvalid(field, msg string) string {
	return "proofpass: " + field + " " + msg
}
