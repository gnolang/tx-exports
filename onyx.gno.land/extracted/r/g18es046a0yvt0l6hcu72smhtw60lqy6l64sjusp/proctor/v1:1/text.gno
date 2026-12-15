package proctor

import (
	"strconv"
	"strings"
)

// Error messages. Every one starts with "proctor:" so the web app can recognise it.
const (
	ErrNotAdmin        = "proctor: only the admin can do this"
	ErrNotPendingAdmin = "proctor: you are not the proposed admin"
	ErrNotCurator      = "proctor: only a curator can set a verdict"
	ErrBadAddress      = "proctor: not a valid address"
	ErrBadSlug         = "proctor: a slug is 3 to 32 characters of a-z, 0-9 and -"
	ErrSlugTaken       = "proctor: that slug is already registered"
	ErrNoApp           = "proctor: no app with that slug"
	ErrNotOwner        = "proctor: only the app's owner can do this"
	ErrBadName         = "proctor: a name is 1 to 64 characters"
	ErrBadURL          = "proctor: the URL must start with https:// and be at most 200 characters"
	ErrBadDescription  = "proctor: a description is at most 280 characters"
	ErrBadRealms       = "proctor: list 1 to 8 realm paths, each starting with gno.land/r/"
	ErrBadScope        = "proctor: list at most 8 allow-path entries: "
	ErrBadNote         = "proctor: a note is at most 64 characters"
	ErrEmptyLabel      = "proctor: give an app, a note, or both"
	ErrOtherSession    = "proctor: a session can only label itself"
	ErrNoLabel         = "proctor: that session has no label"
	ErrBadRealmPath    = "proctor: the realm path must start with gno.land/r/"
	ErrBadReason       = "proctor: a reason is 3 to 280 characters"
	ErrReportedToday   = "proctor: you already reported this realm today"
	ErrBadStatus       = "proctor: the status must be flagged or cleared"
	ErrBadScore        = "proctor: the score must be 0 to 100 and counts must not be negative"
	ErrCheckupTooSoon  = "proctor: one checkup per hour"
)

const (
	MaxListItems = 8
	MaxReasons   = 20
	DayInSeconds = int64(24 * 60 * 60)
)

// esc makes user text safe inside markdown: it flattens line breaks and backslash-escapes
// every character markdown or HTML could act on (AI review guide, check 10).
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			b.WriteRune(' ')
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '<', '>', '~', '"', '\'', '=':
			b.WriteRune('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// splitList splits a comma-separated argument: MsgCall cannot pass slices.
func splitList(s string) []string {
	out := []string{}
	for _, p := range strings.Split(s, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func validSlug(s string) bool {
	if len(s) < 3 || len(s) > 32 {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z') && !(r >= '0' && r <= '9') && r != '-' {
			return false
		}
	}
	return true
}

// validRealmPath: gno.land/r/ followed by path characters only.
func validRealmPath(p string) bool {
	if !strings.HasPrefix(p, "gno.land/r/") || len(p) <= len("gno.land/r/") || len(p) > 200 {
		return false
	}
	if strings.HasSuffix(p, "/") {
		return false
	}
	for _, r := range p {
		if !(r >= 'a' && r <= 'z') && !(r >= 'A' && r <= 'Z') && !(r >= '0' && r <= '9') &&
			r != '/' && r != '_' && r != '-' && r != '.' {
			return false
		}
	}
	return true
}

// validURL: https only, no spaces or characters that could break out of markdown.
func validURL(u string) bool {
	if !strings.HasPrefix(u, "https://") || len(u) <= len("https://") || len(u) > 200 {
		return false
	}
	for _, r := range u {
		if r <= ' ' || r == '<' || r == '>' || r == '"' || r == '`' || r == '\\' || r == 127 {
			return false
		}
	}
	return true
}

func runeLen(s string) int { return len([]rune(s)) }

const hexDigits = "0123456789abcdef"

// jsonString quotes s as a JSON string. Gno's own quoting is not JSON, and clients parse this.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r == '\n':
			b.WriteString("\\n")
		case r == '\r':
			b.WriteString("\\r")
		case r == '\t':
			b.WriteString("\\t")
		case r < 0x20:
			b.WriteString("\\u00")
			b.WriteByte(hexDigits[r>>4])
			b.WriteByte(hexDigits[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// jsonList renders a list of strings as a JSON array.
func jsonList(items []string) string {
	parts := make([]string, 0, len(items))
	for _, s := range items {
		parts = append(parts, jsonString(s))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// unescapeQuery decodes %XX and '+' in a gnoweb query value. Invalid escapes stay as is.
func unescapeQuery(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '+' {
			b.WriteByte(' ')
			continue
		}
		if c == '%' && i+2 < len(s) {
			if v, err := strconv.ParseUint(s[i+1:i+3], 16, 8); err == nil {
				b.WriteByte(byte(v))
				i += 2
				continue
			}
		}
		b.WriteByte(c)
	}
	return b.String()
}

// queryValue returns the value of key in "a=1&b=2", decoded.
func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		if strings.HasPrefix(kv, key+"=") {
			return unescapeQuery(strings.TrimPrefix(kv, key+"="))
		}
	}
	return ""
}

// splitRenderPath splits "apps?page=2" into "apps" and "page=2".
func splitRenderPath(path string) (string, string) {
	if i := strings.Index(path, "?"); i >= 0 {
		return path[:i], path[i+1:]
	}
	return path, ""
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
