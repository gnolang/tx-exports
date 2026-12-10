package auditcheck

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// SafeText escapes untrusted text for inline gnoweb Markdown.
func SafeText(s string) string {
	return sanitize.InlineText(s)
}

// SafeCell escapes untrusted text for a Markdown table cell.
func SafeCell(s string) string {
	return sanitize.TableCell(s)
}

// EscapeMarkdownTableRow builds a single escaped Markdown table row.
func EscapeMarkdownTableRow(cells ...string) string {
	var b strings.Builder
	b.WriteByte('|')
	for _, c := range cells {
		b.WriteByte(' ')
		b.WriteString(sanitize.TableCell(c))
		b.WriteString(" |")
	}
	b.WriteByte('\n')
	return b.String()
}

// ShortAddr compresses a g1 address to "g1abcdef...wxyz".
func ShortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// ShortHash abbreviates a 64-char SHA-256 digest to 12 hex chars.
func ShortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}

// GradeBadge formats a grade letter for Markdown display.
func GradeBadge(grade string) string {
	switch grade {
	case "A":
		return "**Grade A** (clean)"
	case "B":
		return "**Grade B** (medium findings)"
	case "C":
		return "**Grade C** (1 high finding)"
	case "D":
		return "**Grade D** (multiple high)"
	default:
		return "**Grade F** (critical findings)"
	}
}

// FormatGNOT formats ugnot as a decimal GNOT string using integer math.
func FormatGNOT(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	return sign + s + " GNOT"
}
