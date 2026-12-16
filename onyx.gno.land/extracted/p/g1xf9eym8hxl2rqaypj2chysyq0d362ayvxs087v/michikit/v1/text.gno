package michikit

import "strings"

// CleanText tells whether s has between min and max characters, no spaces at
// the ends, no control characters, which could break out of its line, and none
// of the marks that reverse its direction, which can disguise what it says.
func CleanText(s string, min, max int) bool {
	n := 0
	for _, r := range s {
		if r < 0x20 || (r >= 0x7f && r < 0xa0) || r == 0xfffd ||
			(r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
			return false
		}
		n++
	}
	return n >= min && n <= max && strings.TrimSpace(s) == s
}

// IsVideo tells whether id can be a YouTube video.
func IsVideo(id string) bool { return len(id) == 11 && only(id, "-_") }

// IsRepo tells whether repo is written like a GitHub repository: owner/name.
func IsRepo(repo string) bool {
	owner, name, ok := strings.Cut(repo, "/")
	return ok && owner != "" && len(owner) <= 39 && only(owner, "-") &&
		name != "" && len(name) <= 100 && only(name, "-_.") && name != "." && name != ".."
}

// only tells whether s has nothing but ASCII letters, digits and the extras.
func only(s, extras string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') && strings.IndexByte(extras, c) < 0 {
			return false
		}
	}
	return true
}

// hexPairs holds 00 to ff one after another. Looking two digits up at a time is
// several times cheaper than working out each one.
var hexPairs = func() string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	for i := 0; i < 256; i++ {
		b.WriteByte(hex[i>>4])
		b.WriteByte(hex[i&15])
	}
	return b.String()
}()

// Quote writes a JSON string in plain ASCII. Query results travel inside a Go
// string literal, whose escapes for unusual characters aren't valid JSON, so
// one odd title could otherwise stop every reader. It expects CleanText.
func Quote(s string) string {
	plain := true
	for i := 0; i < len(s); i++ {
		if s[i] >= 0x80 || s[i] == '"' || s[i] == '\\' {
			plain = false
			break
		}
	}
	if plain {
		return `"` + s + `"`
	}
	var b strings.Builder
	unit := func(n int) {
		b.WriteString(`\u`)
		b.WriteString(hexPairs[(n>>8)*2 : (n>>8)*2+2])
		b.WriteString(hexPairs[(n&255)*2 : (n&255)*2+2])
	}
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			b.WriteByte('\\')
			b.WriteByte(byte(r))
		case r < 0x80:
			b.WriteByte(byte(r))
		case r < 0x10000:
			unit(int(r))
		default: // a surrogate pair
			r -= 0x10000
			unit(0xd800 + int(r>>10))
			unit(0xdc00 + int(r&0x3ff))
		}
	}
	b.WriteByte('"')
	return b.String()
}
