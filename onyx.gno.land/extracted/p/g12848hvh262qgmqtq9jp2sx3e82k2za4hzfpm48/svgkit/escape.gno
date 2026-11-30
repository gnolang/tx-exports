package svgkit

import "strings"

const hexUpper = "0123456789ABCDEF"

// EscapeXML escapes XML/SVG special characters and strips disallowed XML 1.0
// control bytes so untrusted text can be safely embedded inside SVG elements
// and attributes without XSS or markup corruption.
func EscapeXML(s string) string {
	var b strings.Builder
	b.Grow(len(s))

	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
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
			// Strip invalid XML 1.0 control characters while preserving
			// tab, LF, CR, printable ASCII, and all multi-byte UTF-8 bytes.
			if c < 0x20 && c != '\t' && c != '\n' && c != '\r' {
				continue
			}
			b.WriteByte(c)
		}
	}

	return b.String()
}

// SVGDataURI percent-encodes an SVG document into a data:image/svg+xml;utf8 URI
// safe for embedding inside gnoweb Markdown image links (![alt](...)).
func SVGDataURI(svg string) string {
	var b strings.Builder
	b.Grow(len("data:image/svg+xml;utf8,") + len(svg)*2)
	b.WriteString("data:image/svg+xml;utf8,")

	for i := 0; i < len(svg); i++ {
		c := svg[i]
		if isURIUnreserved(c) {
			b.WriteByte(c)
		} else {
			b.WriteByte('%')
			b.WriteByte(hexUpper[c>>4])
			b.WriteByte(hexUpper[c&0x0f])
		}
	}

	return b.String()
}

func isURIUnreserved(c byte) bool {
	return (c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '-' || c == '_' || c == '.' || c == '~'
}

// sanitizeColor validates a user-provided SVG color value against strict hex
// (#RGB, #RRGGBB, #RRGGBBAA) or ASCII named-color rules, falling back to a
// safe default if empty or invalid.
func sanitizeColor(color, fallback string) string {
	c := strings.TrimSpace(color)
	if c == "" {
		return fallback
	}

	if c[0] == '#' {
		n := len(c)
		if n != 4 && n != 7 && n != 9 {
			return fallback
		}
		for i := 1; i < n; i++ {
			if !isHexDigit(c[i]) {
				return fallback
			}
		}
		return c
	}

	if len(c) > 32 {
		return fallback
	}
	for i := 0; i < len(c); i++ {
		if !isASCIILetter(c[i]) {
			return fallback
		}
	}
	return c
}

func isHexDigit(c byte) bool {
	return (c >= '0' && c <= '9') ||
		(c >= 'a' && c <= 'f') ||
		(c >= 'A' && c <= 'F')
}

func isASCIILetter(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

func hexVal(c byte) int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10
	case c >= 'A' && c <= 'F':
		return int(c-'A') + 10
	default:
		return 0
	}
}

// isLightHexColor returns true when a hex color has high perceived brightness
// using pure integer ITU-R BT.601 luminance math.
func isLightHexColor(color string) bool {
	if len(color) != 4 && len(color) != 7 && len(color) != 9 {
		return false
	}
	if color[0] != '#' {
		return false
	}

	var r, g, b int
	if len(color) == 4 {
		r = hexVal(color[1]) * 17
		g = hexVal(color[2]) * 17
		b = hexVal(color[3]) * 17
	} else {
		r = hexVal(color[1])*16 + hexVal(color[2])
		g = hexVal(color[3])*16 + hexVal(color[4])
		b = hexVal(color[5])*16 + hexVal(color[6])
	}

	luma := (299*r + 587*g + 114*b) / 1000
	return luma > 160
}

func runeCount(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}
