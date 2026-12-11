package svgchart

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// EscapeXML escapes characters that can break or inject markup in SVG text or attributes.
func EscapeXML(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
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
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

// FormatMarkdownEmbed encodes an SVG document as a base64 data URI Markdown image
// compatible with gnoweb's AllowSvgDataImage policy.
func FormatMarkdownEmbed(alt, svgXML string) string {
	encoded := base64.StdEncoding.EncodeToString([]byte(svgXML))
	return "![" + EscapeXML(alt) + "](data:image/svg+xml;base64," + encoded + ")"
}

func truncateText(s string, maxLen int) string {
	if maxLen <= 3 || len(s) <= maxLen {
		return s
	}
	return s[:maxLen-3] + "..."
}

func formatUgnot(ugnot int64) string {
	if ugnot <= 0 {
		return "0.0 GNOT"
	}
	whole := ugnot / 1_000_000
	tenths := (ugnot % 1_000_000) / 100_000
	return strconv.FormatInt(whole, 10) + "." + strconv.FormatInt(tenths, 10) + " GNOT"
}

func safeHexColor(hex, fallback string) string {
	if len(hex) != 7 || hex[0] != '#' {
		return fallback
	}
	for i := 1; i < 7; i++ {
		c := hex[i]
		isDigit := c >= '0' && c <= '9'
		isLower := c >= 'a' && c <= 'f'
		isUpper := c >= 'A' && c <= 'F'
		if !isDigit && !isLower && !isUpper {
			return fallback
		}
	}
	return hex
}
