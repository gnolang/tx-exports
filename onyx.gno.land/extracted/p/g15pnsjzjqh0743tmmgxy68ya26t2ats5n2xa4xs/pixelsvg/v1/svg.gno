package pixelsvg

import (
	"strconv"
	"strings"
)

// SVG renders the buffer as a compact SVG string. It emits one <rect> per
// horizontal run of equal, non-blank pixels, on top of a single full-canvas
// background rect painted in palette color 0 (Blank). Skipping blank runs this
// way keeps the output small for mostly-empty images like a fresh wall.
//
// scale is the size of one pixel in SVG user units (clamped to >= 1). Colors
// come from pal; a pixel whose palette color is "" (out of range) is skipped.
// Attributes use single quotes so the result needs no quote-escaping in a
// data: URI.
func SVG(buf *Buffer, pal Palette, scale int) string {
	if scale < 1 {
		scale = 1
	}
	w := buf.Width() * scale
	h := buf.Height() * scale

	var b strings.Builder
	b.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='")
	b.WriteString(strconv.Itoa(w))
	b.WriteString("' height='")
	b.WriteString(strconv.Itoa(h))
	b.WriteString("' viewBox='0 0 ")
	b.WriteString(strconv.Itoa(w))
	b.WriteByte(' ')
	b.WriteString(strconv.Itoa(h))
	b.WriteString("' shape-rendering='crispEdges'>")

	// Background: one rect for all blank pixels.
	if bg := pal.Color(Blank); bg != "" {
		b.WriteString("<rect width='")
		b.WriteString(strconv.Itoa(w))
		b.WriteString("' height='")
		b.WriteString(strconv.Itoa(h))
		b.WriteString("' fill='")
		b.WriteString(bg)
		b.WriteString("'/>")
	}

	// Foreground: run-length rects per row, skipping blank runs.
	for y := 0; y < buf.Height(); y++ {
		x := 0
		for x < buf.Width() {
			c := buf.Get(x, y)
			runStart := x
			for x < buf.Width() && buf.Get(x, y) == c {
				x++
			}
			if c == Blank {
				continue
			}
			col := pal.Color(c)
			if col == "" {
				continue
			}
			runLen := x - runStart
			b.WriteString("<rect x='")
			b.WriteString(strconv.Itoa(runStart * scale))
			b.WriteString("' y='")
			b.WriteString(strconv.Itoa(y * scale))
			b.WriteString("' width='")
			b.WriteString(strconv.Itoa(runLen * scale))
			b.WriteString("' height='")
			b.WriteString(strconv.Itoa(scale))
			b.WriteString("' fill='")
			b.WriteString(col)
			b.WriteString("'/>")
		}
	}

	b.WriteString("</svg>")
	return b.String()
}

// shouldEncode reports whether byte c must be percent-encoded for a
// data:image/svg+xml URI. We keep the markup bytes ('<', '>', '/', quotes,
// '=', '.', ',', ':', letters, digits) raw for compactness, and encode the
// handful that actually break a URI: '%', '#', '&', '?', whitespace, and any
// non-printable or non-ASCII byte. This matches the proven "mini svg data uri"
// approach while satisfying the hard requirement that '#' becomes %23.
func shouldEncode(c byte) bool {
	switch c {
	case '%', '#', '&', '?':
		return true
	}
	if c <= 0x20 || c >= 0x7f { // controls, space, and high bytes
		return true
	}
	return false
}

const upperHex = "0123456789ABCDEF"

// DataURI wraps an SVG string in a "data:image/svg+xml,<percent-encoded>" URI
// suitable for an <img src> or a markdown image. '#' becomes %23 as required.
func DataURI(svg string) string {
	var b strings.Builder
	// Most bytes pass through unescaped, so copy them in bulk runs with one
	// WriteString each and only emit %XX for the rare byte that must be encoded.
	// Writing byte-by-byte here instead cost ~6x the gas of the whole SVG build,
	// because each Builder call carries fixed VM overhead (see measurements.md).
	b.Grow(len(svg) + len(svg)/4 + 24)
	b.WriteString("data:image/svg+xml,")
	start := 0
	for i := 0; i < len(svg); i++ {
		c := svg[i]
		if !shouldEncode(c) {
			continue
		}
		if start < i {
			b.WriteString(svg[start:i])
		}
		b.WriteByte('%')
		b.WriteByte(upperHex[c>>4])
		b.WriteByte(upperHex[c&0x0f])
		start = i + 1
	}
	if start < len(svg) {
		b.WriteString(svg[start:])
	}
	return b.String()
}

// Image returns a ready-to-embed data URI for the buffer: SVG(buf, pal, scale)
// passed through DataURI. A convenience for the common case.
func Image(buf *Buffer, pal Palette, scale int) string {
	return DataURI(SVG(buf, pal, scale))
}
