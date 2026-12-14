package flick

import (
	"encoding/hex"
	"strings"
	"unicode/utf8"
)

// mustPubKey accepts only canonical lowercase hex of a 32-byte ed25519 key,
// so one key has exactly one spelling.
func mustPubKey(s string) string {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 32 || hex.EncodeToString(b) != s {
		panic("bad link public key: want 64 lowercase hex characters")
	}
	return s
}

// mustHandle accepts "<platform>:<numeric user id>", e.g. "discord:123456789".
// Numeric ids never change, unlike usernames.
func mustHandle(s string) string {
	i := strings.Index(s, ":")
	if i < 0 {
		panic("bad handle: want platform:userid")
	}
	platform, id := s[:i], s[i+1:]
	switch platform {
	case "discord", "telegram", "x": // "x" is reserved for a future X adapter (not built yet)
	default:
		panic("bad handle: unknown platform " + platform)
	}
	if len(id) == 0 || len(id) > 32 {
		panic("bad handle: user id length")
	}
	for i := 0; i < len(id); i++ {
		if id[i] < '0' || id[i] > '9' {
			panic("bad handle: user id must be numeric")
		}
	}
	if id[0] == '0' {
		panic("bad handle: user id has a leading zero")
	}
	return s
}

func mustMemo(s string) string {
	if len(s) > maxMemoLen {
		panic("memo too long")
	}
	if !utf8.ValidString(s) {
		panic("memo is not valid UTF-8")
	}
	for _, r := range s {
		if r < 0x20 || (r >= 0x7f && r <= 0x9f) {
			panic("memo contains control characters")
		}
		// Invisible and direction-changing characters can disguise text.
		// U+200D (zero-width joiner) is allowed: emoji such as 👩‍💻 need it.
		if (r >= 0x200b && r <= 0x200c) || (r >= 0x200e && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
			panic("memo contains invisible or bidirectional control characters")
		}
	}
	return s
}

func mustIntentID(s string) string {
	if len(s) != intentIDLen {
		panic("bad intent id: want 32 lowercase hex characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("bad intent id: want 32 lowercase hex characters")
		}
	}
	return s
}

func mustRef(s string) string {
	if len(s) == 0 || len(s) > maxRefLen {
		panic("bad payment reference length")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '_'
		if !ok {
			panic("bad payment reference: use letters, digits, - and _")
		}
	}
	return s
}

// jsonStr quotes s as a JSON string.
func jsonStr(s string) string {
	const hexdigits = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20 || r == 0x7f || r == 0x2028 || r == 0x2029:
			b.WriteString(`\u`)
			b.WriteByte(hexdigits[(r>>12)&0xf])
			b.WriteByte(hexdigits[(r>>8)&0xf])
			b.WriteByte(hexdigits[(r>>4)&0xf])
			b.WriteByte(hexdigits[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
