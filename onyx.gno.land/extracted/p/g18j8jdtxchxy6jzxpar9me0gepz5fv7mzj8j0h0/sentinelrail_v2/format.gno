package sentinelrail_v2

import (
	"strconv"
	"strings"
)

// FormatGNOT formats micro-GNOT (ugnot) as a deterministic decimal GNOT string
// without using floating point arithmetic.
func FormatGNOT(ugnot int64) string {
	neg := false
	if ugnot < 0 {
		neg = true
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 2 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// RenderBar renders a compact utilization bar for gnoweb Markdown views.
func RenderBar(used, limit int64, width int) string {
	if width <= 0 {
		width = 10
	}
	if limit <= 0 {
		return "[" + strings.Repeat("-", width) + "] 0%"
	}
	if used < 0 {
		used = 0
	}
	pct := (used * 100) / limit
	if pct > 100 {
		pct = 100
	}
	filled := int((used * int64(width)) / limit)
	if filled > width {
		filled = width
	}
	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", width-filled) + "] " + strconv.FormatInt(pct, 10) + "%"
}

// RiskBadge converts a 0-100 risk score into a concise severity badge.
func RiskBadge(score int) string {
	label := "LOW"
	if score >= 70 {
		label = "HIGH"
	} else if score >= 40 {
		label = "MEDIUM"
	}
	return label + " (" + strconv.Itoa(score) + "/100)"
}

// EscapeJSON escapes control characters, quotes, and backslashes for clean JSON output.
func EscapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\':
			b.WriteString(`\\`)
		case '"':
			b.WriteString(`\"`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 || c == 0x7f {
				b.WriteByte(' ')
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

// EscapeMarkdown strictly neutralizes Markdown links/txlinks, table pipes,
// inline code fences, headings, HTML tags, and control/newline characters so
// untrusted user or prompt-injected text can never spoof gnoweb UI or txlinks.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\n', '\r', '\t':
			b.WriteByte(' ')
		case '\\', '|', '[', ']', '(', ')', '`', '*', '_', '~', '#', '!':
			b.WriteByte('\\')
			b.WriteByte(c)
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		default:
			if c < 0x20 || c == 0x7f {
				b.WriteByte(' ')
			} else {
				b.WriteByte(c)
			}
		}
	}
	return strings.TrimSpace(b.String())
}

// SanitizeInline trims whitespace, bounds length safely, and escapes Markdown/HTML.
func SanitizeInline(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	if maxLen > 0 && len(s) > maxLen {
		s = s[:maxLen]
	}
	return EscapeMarkdown(s)
}
