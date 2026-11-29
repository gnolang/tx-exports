// Package svgui generates CSP-compliant, XML-escaped, base64-encoded inline SVG
// telemetry cards, delegation trees, token-bucket gauges, and forensic audit
// strips for gnoweb v1.6+ Render() consoles.
//
// Zero mutable state, zero floats, zero CSS variables, zero external image URLs.
package svgui

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Fixed high-contrast hex palette legible in both light and dark gnoweb themes.
const (
	ColorCanvas     = "#0F172A"
	ColorSurface    = "#1E293B"
	ColorSurfaceAlt = "#162033"
	ColorBorder     = "#334155"
	ColorText       = "#F8FAFC"
	ColorMuted      = "#94A3B8"
	ColorSubtle     = "#64748B"

	ColorEmerald   = "#10B981"
	ColorEmeraldBg = "#064E3B"
	ColorAmber     = "#F59E0B"
	ColorAmberBg   = "#78350F"
	ColorRed       = "#EF4444"
	ColorRedBg     = "#7F1D1D"
	ColorCyan      = "#38BDF8"
	ColorCyanBg    = "#0C4A6E"
	ColorSlateBg   = "#334155"
)

// XMLEscape escapes XML special characters and strips ASCII control bytes so
// untrusted text can never break SVG structure or inject elements/attributes.
func XMLEscape(s string) string {
	var b strings.Builder
	b.Grow(len(s) + 8)
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if ch < 0x20 {
			if ch == '\t' || ch == '\n' || ch == '\r' {
				b.WriteByte(' ')
			}
			continue
		}
		switch ch {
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
		default:
			b.WriteByte(ch)
		}
	}
	return b.String()
}

// Truncate clamps s to at most max bytes, appending "..." when shortened.
func Truncate(s string, max int) string {
	if max <= 0 {
		return ""
	}
	if len(s) <= max {
		return s
	}
	if max <= 3 {
		return s[:max]
	}
	return s[:max-3] + "..."
}

// ShortAddr renders a compact bech32 address snippet (e.g. g1abc...xyz9).
func ShortAddr(addr string) string {
	if len(addr) <= 14 {
		return addr
	}
	return addr[:8] + "..." + addr[len(addr)-4:]
}

// FormatUGNOT formats a ugnot amount cleanly using pure integer math.
// Amounts >= 1,000,000 ugnot display in GNOT with 2 decimal places; smaller
// amounts display in ugnot with comma separators.
func FormatUGNOT(ugnot int64) string {
	neg := false
	v := ugnot
	if v < 0 {
		neg = true
		if v == -9223372036854775808 {
			return "-9223372036854775808 ugnot"
		}
		v = -v
	}

	var out string
	if v >= 1_000_000 {
		whole := v / 1_000_000
		cents := (v % 1_000_000) / 10_000
		centStr := strconv.FormatInt(cents, 10)
		if cents < 10 {
			centStr = "0" + centStr
		}
		out = formatIntCommas(whole) + "." + centStr + " GNOT"
	} else {
		out = formatIntCommas(v) + " ugnot"
	}

	if neg {
		return "-" + out
	}
	return out
}

func formatIntCommas(v int64) string {
	s := strconv.FormatInt(v, 10)
	n := len(s)
	if n <= 3 {
		return s
	}
	var b strings.Builder
	b.Grow(n + n/3)
	rem := n % 3
	if rem > 0 {
		b.WriteString(s[:rem])
		if n > rem {
			b.WriteByte(',')
		}
	}
	for i := rem; i < n; i += 3 {
		if i > rem {
			b.WriteByte(',')
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

// DataURI encodes an SVG XML document into a gnoweb CSP-compliant base64 data URI.
func DataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

// MarkdownImage wraps an SVG string as a gnoweb-safe inline markdown image.
func MarkdownImage(alt, svg string) string {
	cleanAlt := strings.ReplaceAll(alt, "]", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "[", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "\n", " ")
	cleanAlt = strings.ReplaceAll(cleanAlt, "\r", " ")
	return "![" + cleanAlt + "](" + DataURI(svg) + ")"
}

// statusColors maps normalized capability/vault statuses to (fg, bg) fixed hex colors.
func statusColors(status string) (string, string) {
	switch strings.ToUpper(status) {
	case "ACTIVE", "ALLOWED":
		return ColorEmerald, ColorEmeraldBg
	case "THROTTLED", "BLOCKED_RATE_LIMIT", "BLOCKED_PER_TX", "BLOCKED_ALLOWANCE":
		return ColorAmber, ColorAmberBg
	case "REVOKED", "FROZEN", "BLOCKED_SCOPE", "BLOCKED_REVOKED", "BLOCKED_FROZEN", "BLOCKED_CALLER":
		return ColorRed, ColorRedBg
	case "EXPIRED", "BLOCKED_EXPIRED":
		return ColorMuted, ColorSlateBg
	default:
		return ColorCyan, ColorCyanBg
	}
}

func clampPct(num, den int64) int64 {
	if den <= 0 || num <= 0 {
		return 0
	}
	if num >= den {
		return 100
	}
	if num <= 92233720368547758 { // maxInt64 / 100
		return (num * 100) / den
	}
	return num / (den / 100)
}
