// Package ringsvg generates CSP-compliant, XML-escaped, base64-encoded inline
// SVG directed clearing-network topology graphs, liquidity-saved gauges, and
// conservation audit strips for gnoweb v1.6+ Render() consoles.
//
// Zero mutable state, zero floats (pure integer trigonometry + integer sqrt),
// zero external URLs, strict XML escaping on every untrusted text field.
package ringsvg

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// High-contrast dark-slate palette optimized for gnoweb light and dark themes.
const (
	ColorCanvas     = "#0D1117"
	ColorSurface    = "#161B22"
	ColorSurfaceAlt = "#1C2128"
	ColorBorder     = "#30363D"
	ColorText       = "#F0F6FC"
	ColorMuted      = "#8B949E"
	ColorSubtle     = "#6E7681"

	ColorEmerald   = "#10B981"
	ColorEmeraldBg = "#064E3B"
	ColorSky       = "#38BDF8"
	ColorSkyBg     = "#0C4A6E"
	ColorAmber     = "#F59E0B"
	ColorAmberBg   = "#78350F"
	ColorViolet    = "#A78BFA"
	ColorVioletBg  = "#3B0764"
	ColorRed       = "#EF4444"
	ColorRedBg     = "#7F1D1D"
)

// Quarter-wave integer sine lookup table: sinQ1[d] = round(1000 * sin(d * pi / 180)) for d in [0..90].
var sinQ1 = [91]int64{
	0, 17, 35, 52, 70, 87, 105, 122, 139, 156,
	174, 191, 208, 225, 242, 259, 276, 292, 309, 326,
	342, 358, 375, 391, 407, 423, 438, 454, 469, 485,
	500, 515, 530, 545, 559, 574, 588, 602, 616, 629,
	643, 656, 669, 682, 695, 707, 719, 731, 743, 755,
	766, 777, 788, 799, 809, 819, 829, 839, 848, 857,
	866, 875, 883, 891, 899, 906, 914, 921, 927, 934,
	940, 946, 951, 956, 961, 966, 970, 974, 978, 982,
	985, 988, 990, 993, 995, 996, 998, 999, 999, 1000,
	1000,
}

// Sin1000 returns round(1000 * sin(deg)) for any integer degree using pure integer lookup.
func Sin1000(deg int) int64 {
	d := deg % 360
	if d < 0 {
		d += 360
	}
	switch {
	case d <= 90:
		return sinQ1[d]
	case d <= 180:
		return sinQ1[180-d]
	case d <= 270:
		return -sinQ1[d-180]
	default:
		return -sinQ1[360-d]
	}
}

// Cos1000 returns round(1000 * cos(deg)) for any integer degree using pure integer lookup.
func Cos1000(deg int) int64 {
	return Sin1000(deg + 90)
}

// ISqrt returns floor(sqrt(n)) for non-negative int64 using integer Newton's method.
func ISqrt(n int64) int64 {
	if n <= 0 {
		return 0
	}
	if n == 1 {
		return 1
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}

// XMLEscape escapes XML special characters and strips ASCII control bytes so
// untrusted labels or titles can never break SVG markup or inject elements.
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

// ShortAddr formats a bech32 address concisely (e.g. g1abc123...xyz9).
func ShortAddr(addr string) string {
	if len(addr) <= 14 {
		return addr
	}
	return addr[:8] + "..." + addr[len(addr)-4:]
}

// FormatUGNOT formats a ugnot amount cleanly using pure integer arithmetic.
// Amounts with |v| >= 1,000,000 ugnot render in GNOT with 2 decimal places;
// smaller amounts render in ugnot with comma grouping.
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

// FormatSignedUGNOT prefixes positive values with "+" and renders 0 as "0".
func FormatSignedUGNOT(ugnot int64) string {
	if ugnot == 0 {
		return "0"
	}
	if ugnot > 0 {
		return "+" + FormatUGNOT(ugnot)
	}
	return FormatUGNOT(ugnot)
}

// FormatCompactUGNOT renders compact values tailored for graph edge/node pills.
func FormatCompactUGNOT(ugnot int64) string {
	neg := false
	v := ugnot
	if v < 0 {
		neg = true
		if v == -9223372036854775808 {
			return "-MAX"
		}
		v = -v
	}
	var out string
	if v >= 1_000_000 {
		whole := v / 1_000_000
		tenths := (v % 1_000_000) / 100_000
		hundredths := (v % 100_000) / 10_000
		if hundredths == 0 {
			if tenths == 0 {
				out = formatIntCommas(whole) + " GNOT"
			} else {
				out = formatIntCommas(whole) + "." + strconv.FormatInt(tenths, 10) + " GNOT"
			}
		} else {
			out = formatIntCommas(whole) + "." + strconv.FormatInt(tenths, 10) + strconv.FormatInt(hundredths, 10) + " GNOT"
		}
	} else if v >= 1_000 {
		k := v / 1_000
		rem := (v % 1_000) / 100
		if rem == 0 {
			out = strconv.FormatInt(k, 10) + "k u"
		} else {
			out = strconv.FormatInt(k, 10) + "." + strconv.FormatInt(rem, 10) + "k u"
		}
	} else {
		out = strconv.FormatInt(v, 10) + " u"
	}
	if neg {
		return "-" + out
	}
	return out
}

// FormatBpsPct formats basis points (0..10000) as a percentage string with 1 decimal (e.g. 7741 -> "77.4%").
func FormatBpsPct(bps int64) string {
	if bps <= 0 {
		return "0.0%"
	}
	if bps >= 10000 {
		return "100.0%"
	}
	whole := bps / 100
	tenth := (bps % 100) / 10
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(tenth, 10) + "%"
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

// MarkdownImage wraps an SVG document as a gnoweb-safe inline markdown image.
// Escapes XML/HTML characters and strips markdown brackets so untrusted alt text
// can never inject raw HTML tags or break image syntax.
func MarkdownImage(alt, svg string) string {
	cleanAlt := XMLEscape(alt)
	cleanAlt = strings.ReplaceAll(cleanAlt, "]", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "[", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "$", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "\n", " ")
	cleanAlt = strings.ReplaceAll(cleanAlt, "\r", " ")
	return "![" + cleanAlt + "](" + DataURI(svg) + ")"
}

func safeBps(num, den int64) int64 {
	if den <= 0 || num <= 0 {
		return 0
	}
	if num >= den {
		return 10000
	}
	const maxI64 = int64(9223372036854775807)
	if num <= maxI64/10000 {
		return (num * 10000) / den
	}
	sNum := num / 10000
	sDen := den / 10000
	if sDen <= 0 {
		return 10000
	}
	r := (sNum * 10000) / sDen
	if r > 10000 {
		return 10000
	}
	return r
}
