package gnomeart

import "strings"

const hexDigits = "0123456789ABCDEF"

// DataURI turns an SVG document into a data: URI that gnoweb accepts inside
// a markdown image. Characters that would break the URI or the markdown
// link are percent-encoded; everything else is kept as is to stay small.
func DataURI(svg string) string {
	var b strings.Builder
	b.WriteString("data:image/svg+xml;utf8,")
	for i := 0; i < len(svg); i++ {
		c := svg[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
			b.WriteByte(c)
		case c == '-', c == '.', c == '_', c == '~', c == '\'', c == '=', c == ':',
			c == '/', c == ',', c == ';', c == '!', c == '*', c == '+', c == '@', c == '?', c == '&':
			b.WriteByte(c)
		default:
			b.WriteByte('%')
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&15])
		}
	}
	return b.String()
}

// Image returns a markdown image of the SVG with the given alt text.
func Image(alt, svg string) string {
	return "![" + cleanAlt(alt) + "](" + DataURI(svg) + ")"
}

func cleanAlt(s string) string {
	var b strings.Builder
	for i := 0; i < len(s) && i < 120; i++ {
		c := s[i]
		if c == '[' || c == ']' || c == '(' || c == ')' || c == '\n' || c == '\\' || c == '`' {
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}
