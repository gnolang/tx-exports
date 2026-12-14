// Package svg builds small SVG documents and turns them into markdown images
// that gnoweb renders inline.
//
// gnoweb accepts data:image/svg+xml image sources and nothing else as a data
// URI, so every chart, badge and identicon in Bob is drawn here and embedded
// as base64. An SVG inside an <img> cannot read the page's CSS, so it cannot
// follow gnoweb's light/dark toggle: every color in this package is chosen to
// stay readable on both the light (#FFFFFF) and the dark (#151515) page.
package svg

import (
	"encoding/base64"
	"html"
	"strconv"
	"strings"
)

// Doc is an SVG document under construction.
type Doc struct {
	w, h  float64
	title string
	body  strings.Builder
}

// New starts a document of the given size in pixels.
func New(w, h float64) *Doc {
	if w < 1 {
		w = 1
	}
	if h < 1 {
		h = 1
	}
	return &Doc{w: w, h: h}
}

// Width returns the document width.
func (d *Doc) Width() float64 { return d.w }

// Height returns the document height.
func (d *Doc) Height() float64 { return d.h }

// Title sets the document's <title>, which browsers show as a tooltip.
func (d *Doc) Title(s string) *Doc {
	d.title = s
	return d
}

// Raw appends markup as is. Callers must escape any text they put in it.
func (d *Doc) Raw(s string) *Doc {
	d.body.WriteString(s)
	return d
}

// Rect draws a rectangle with corner radius rx.
func (d *Doc) Rect(x, y, w, h, rx float64, fill string, attrs ...string) *Doc {
	if w <= 0 || h <= 0 {
		return d
	}
	d.body.WriteString(`<rect x="` + N(x) + `" y="` + N(y) + `" width="` + N(w) + `" height="` + N(h) + `"`)
	if rx > 0 {
		d.body.WriteString(` rx="` + N(rx) + `"`)
	}
	d.body.WriteString(` fill="` + Attr(fill) + `"`)
	writeAttrs(&d.body, attrs)
	d.body.WriteString("/>")
	return d
}

// Circle draws a circle.
func (d *Doc) Circle(cx, cy, r float64, fill string, attrs ...string) *Doc {
	if r <= 0 {
		return d
	}
	d.body.WriteString(`<circle cx="` + N(cx) + `" cy="` + N(cy) + `" r="` + N(r) + `" fill="` + Attr(fill) + `"`)
	writeAttrs(&d.body, attrs)
	d.body.WriteString("/>")
	return d
}

// Line draws a straight line.
func (d *Doc) Line(x1, y1, x2, y2 float64, stroke string, width float64, attrs ...string) *Doc {
	d.body.WriteString(`<line x1="` + N(x1) + `" y1="` + N(y1) + `" x2="` + N(x2) + `" y2="` + N(y2) + `" stroke="` + Attr(stroke) + `" stroke-width="` + N(width) + `"`)
	writeAttrs(&d.body, attrs)
	d.body.WriteString("/>")
	return d
}

// Path draws a path from its d attribute.
func (d *Doc) Path(path, fill string, attrs ...string) *Doc {
	if path == "" {
		return d
	}
	d.body.WriteString(`<path d="` + Attr(path) + `" fill="` + Attr(fill) + `"`)
	writeAttrs(&d.body, attrs)
	d.body.WriteString("/>")
	return d
}

// Polyline draws an open line through the points.
func (d *Doc) Polyline(xs, ys []float64, stroke string, width float64, attrs ...string) *Doc {
	n := len(xs)
	if len(ys) < n {
		n = len(ys)
	}
	if n == 0 {
		return d
	}
	var pts strings.Builder
	for i := 0; i < n; i++ {
		if i > 0 {
			pts.WriteByte(' ')
		}
		pts.WriteString(N(xs[i]) + "," + N(ys[i]))
	}
	d.body.WriteString(`<polyline points="` + pts.String() + `" fill="none" stroke="` + Attr(stroke) + `" stroke-width="` + N(width) + `" stroke-linejoin="round" stroke-linecap="round"`)
	writeAttrs(&d.body, attrs)
	d.body.WriteString("/>")
	return d
}

// Anchor is a text-anchor value.
type Anchor string

const (
	Start  Anchor = "start"
	Middle Anchor = "middle"
	End    Anchor = "end"
)

// Text draws escaped text. weight is a CSS font weight (400, 600, 700).
func (d *Doc) Text(x, y float64, s string, size float64, anchor Anchor, fill string, weight int, attrs ...string) *Doc {
	if s == "" {
		return d
	}
	switch anchor {
	case Start, Middle, End:
	default:
		// Anchor is a string type, so refuse anything but the three values
		// rather than write it into the attribute.
		anchor = Start
	}
	d.body.WriteString(`<text x="` + N(x) + `" y="` + N(y) + `" font-size="` + N(size) + `" text-anchor="` + string(anchor) + `" fill="` + Attr(fill) + `"`)
	if weight > 0 && weight != 400 {
		d.body.WriteString(` font-weight="` + strconv.Itoa(weight) + `"`)
	}
	writeAttrs(&d.body, attrs)
	d.body.WriteString(">" + Esc(s) + "</text>")
	return d
}

// String returns the complete SVG document.
func (d *Doc) String() string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + N(d.w) + `" height="` + N(d.h) + `" viewBox="0 0 ` + N(d.w) + ` ` + N(d.h) + `"`)
	b.WriteString(` font-family="` + FontFamily + `">`)
	if d.title != "" {
		b.WriteString("<title>" + Esc(d.title) + "</title>")
	}
	b.WriteString(d.body.String())
	b.WriteString("</svg>")
	return b.String()
}

// DataURI returns the document as a base64 data URI.
func (d *Doc) DataURI() string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(d.String()))
}

// Image returns the document as a markdown image with the given alt text.
// The alt text is what screen readers announce and what shows if the image
// does not load, so it should say what the picture says.
func (d *Doc) Image(alt string) string {
	return "![" + AltText(alt) + "](" + d.DataURI() + ")"
}

// FontFamily is the font stack used for all text. An SVG in an <img> cannot
// load gnoweb's web font, so it falls back to the system UI font.
const FontFamily = "Inter, ui-sans-serif, system-ui, -apple-system, Segoe UI, Roboto, Helvetica, Arial, sans-serif"

// N formats a coordinate with at most two decimals and no trailing zeros.
func N(f float64) string {
	neg := f < 0
	if neg {
		f = -f
	}
	// Round half up to two decimals in integer space, so the output is the
	// same on every node.
	v := int64(f*100 + 0.5)
	s := strconv.FormatInt(v/100, 10)
	if frac := v % 100; frac != 0 {
		fs := strconv.FormatInt(frac, 10)
		if frac < 10 {
			fs = "0" + fs
		}
		fs = strings.TrimRight(fs, "0")
		s += "." + fs
	}
	if neg && v != 0 {
		s = "-" + s
	}
	return s
}

// Esc escapes text for SVG content and drops control characters, which are
// not allowed in XML and would make the browser reject the whole image.
func Esc(s string) string {
	return html.EscapeString(stripControl(s))
}

// Attr escapes an attribute value.
func Attr(s string) string {
	return html.EscapeString(stripControl(s))
}

// AltText makes a string safe as markdown image alt text: one line, with the
// characters that would end or nest the label escaped.
func AltText(s string) string {
	s = stripControl(s)
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '[', ']', '`', '*', '_', '<', '>', '!', '&':
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func stripControl(s string) string {
	clean := true
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) || r == 0x2028 || r == 0x2029 {
			clean = false
			break
		}
	}
	if clean {
		return s
	}
	var b strings.Builder
	for _, r := range s {
		switch {
		case r == '\n' || r == '\t' || r == 0x2028 || r == 0x2029:
			b.WriteByte(' ')
		case r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0):
			// dropped
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func writeAttrs(b *strings.Builder, attrs []string) {
	for i := 0; i+1 < len(attrs); i += 2 {
		name := attrs[i]
		if !validAttrName(name) {
			continue
		}
		b.WriteString(" " + name + `="` + Attr(attrs[i+1]) + `"`)
	}
}

// validAttrName allows lowercase SVG attribute names such as opacity,
// stroke-dasharray and fill-opacity, and nothing that could break out of the
// tag or add an event handler.
func validAttrName(s string) bool {
	if s == "" || len(s) > 32 || strings.HasPrefix(s, "on") {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z') && r != '-' {
			return false
		}
	}
	return true
}
