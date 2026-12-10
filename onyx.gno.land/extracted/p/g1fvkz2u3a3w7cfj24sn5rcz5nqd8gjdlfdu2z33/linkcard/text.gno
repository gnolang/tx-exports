package linkcard

import "strings"

// MaxURLLen is the longest link target CheckURL accepts.
const MaxURLLen = 256

// EscapeMarkdown makes user text safe to embed in gnoweb markdown: it
// collapses line breaks to spaces and backslash-escapes every character
// markdown (or the HTML inside it) could interpret, so a name or a
// message can never become a link, an image, a heading or a tag.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			b.WriteRune(' ')
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+',
			'-', '.', '!', '|', '<', '>', '~', '&', '"', '=', ':', '$', '%':
			b.WriteRune('\\')
			b.WriteRune(r)
		default:
			if r < 0x20 || r == 0x7f {
				continue // drop other control characters
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}

// EscapeXML makes text safe inside SVG text nodes and attribute values.
func EscapeXML(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		case '\n', '\r', '\t':
			b.WriteRune(' ')
		default:
			if r < 0x20 || r == 0x7f {
				continue
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}

// Truncate shortens s to at most max runes, adding an ellipsis when cut.
func Truncate(s string, max int) string {
	if max <= 0 {
		return ""
	}
	runes := []rune(s)
	if len(runes) <= max {
		return s
	}
	if max == 1 {
		return "…"
	}
	return string(runes[:max-1]) + "…"
}

// CheckURL validates a link target and returns a reason when it is refused.
// Accepted: http(s) URLs, mailto: addresses, and paths on the current
// gno.land site ("/r/...", "/p/...", "/u/..."). Refused: anything with
// spaces, quotes, angle brackets, parentheses or control characters, which
// could break out of a markdown link, plus every other scheme
// (javascript:, data:, ...).
func CheckURL(u string) (ok bool, reason string) {
	if u == "" {
		return false, "link is empty"
	}
	if len(u) > MaxURLLen {
		return false, "link is longer than 256 characters"
	}
	for _, r := range u {
		if r <= 0x20 || r == 0x7f {
			return false, "link contains spaces or control characters"
		}
		switch r {
		case '"', '\'', '<', '>', '(', ')', '\\', '`', '[', ']', '{', '}', '|', '^':
			return false, "link contains a character that is not allowed: " + string(r)
		}
	}
	lower := strings.ToLower(u)
	switch {
	case strings.HasPrefix(lower, "https://"):
		if len(u) == len("https://") {
			return false, "link has no host"
		}
		return true, ""
	case strings.HasPrefix(lower, "http://"):
		if len(u) == len("http://") {
			return false, "link has no host"
		}
		return true, ""
	case strings.HasPrefix(lower, "mailto:"):
		if !strings.Contains(u, "@") {
			return false, "mailto link has no address"
		}
		return true, ""
	case strings.HasPrefix(u, "/r/"), strings.HasPrefix(u, "/p/"), strings.HasPrefix(u, "/u/"):
		if strings.HasPrefix(u, "//") {
			return false, "protocol-relative links are not allowed"
		}
		return true, ""
	}
	return false, "link must start with https://, http://, mailto: or a gno.land path like /r/..."
}

// ShortAddress renders a bech32 address as "g1abcd…wxyz".
func ShortAddress(addr string) string {
	if len(addr) <= 13 {
		return addr
	}
	return addr[:6] + "…" + addr[len(addr)-4:]
}

// FormatUgnot renders an ugnot amount as GNOT with up to 6 decimals,
// trimming trailing zeros: 1500000 -> "1.5", 42 -> "0.000042".
func FormatUgnot(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	whole := amount / 1000000
	frac := amount % 1000000
	out := itoa(whole)
	if frac != 0 {
		f := itoa(frac)
		for len(f) < 6 {
			f = "0" + f
		}
		f = strings.TrimRight(f, "0")
		out += "." + f
	}
	if neg {
		out = "-" + out
	}
	return out
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
