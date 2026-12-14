// Package window turns the picture of a Warren room into an image that any realm's Render can show on gnoweb.
package window

// A realm passes in what the world draws, world.SceneSVG("commons") (the
// room as it is in this block: its scene, what players have changed in it,
// its exits and who stands there) or world.MapSVG(), and gets back
// Markdown with the picture as a data: URI. A package cannot import a
// realm, so the caller asks the world and this package only encodes:
//
//	svg := world.SceneSVG("commons")
//	return window.Link("The Commons, live", svg, "/r/nym-warren001/world/v1:ghost/commons")
//
// gnoweb shows a data: image only for "data:image/svg+xml" (its image
// validator refuses every other data: URI). The encoder is a copy of the
// world's own svgURI (world/v1 render.gno), which does not export it.

import (
	"chain/markdown"
	"strings"
)

// Byte classes for markdown.MatchCharsetN, a native matcher: lo bit i
// stands for byte i (0-63), hi bit i for byte 64+i.
const (
	printLo uint64 = 0xffffffff00000000 // ' ' .. '?'
	printHi uint64 = 0x7fffffffffffffff // '@' .. '~'
)

// URI returns svg as a data: URI that gnoweb shows as an image:
// "data:image/svg+xml;charset=utf-8," and the percent-encoded SVG.
//
// Base64 would be an interpreted loop on this VM, some 3k gas a byte.
// markdown.PercentEncodeURL is native, but it leaves '#' and '%' as they
// are, and a data: URI must not hold them ('#' would end it). So URI finds
// those two bytes with markdown.MatchCharsetN, also native, galloping over
// clean stretches and bisecting the dirty one, and writes them as %23 and
// %25. Bytes outside printable ASCII stop the probe too; their run is
// copied as it is and PercentEncodeURL encodes it.
func URI(svg string) string {
	// Printable ASCII but for '#' and '%'.
	const uriLo uint64 = printLo &^ (1<<'#' | 1<<'%')
	n := len(svg)
	out, chunk := "", ""
	i, start, step := 0, 0, 64
	for i < n {
		hi := i + step
		if hi > n {
			hi = n
		}
		if markdown.MatchCharsetN(svg[i:hi], uriLo, printHi, uriLo, printHi, 0, hi-i) {
			i = hi
			step += step
			continue
		}
		for hi-i > 1 {
			m := (i + hi) / 2
			if markdown.MatchCharsetN(svg[i:m], uriLo, printHi, uriLo, printHi, 0, m-i) {
				i = m
			} else {
				hi = m
			}
		}
		switch svg[i] {
		case '#':
			chunk += svg[start:i] + "%23"
			i++
		case '%':
			chunk += svg[start:i] + "%25"
			i++
		default:
			j := i + 1
			for j < n && svg[j] >= 0x80 {
				j++
			}
			chunk += svg[start:j]
			i = j
		}
		start, step = i, 64
		// Concatenation copies; flushing in chunks keeps it linear.
		if len(chunk) > 2048 {
			out += chunk
			chunk = ""
		}
	}
	return "data:image/svg+xml;charset=utf-8," + markdown.PercentEncodeURL(out+chunk+svg[start:])
}

// Image returns a Markdown image of svg, described by alt, or "" when svg
// is empty (world.SceneSVG returns "" for a room that does not exist).
func Image(alt, svg string) string {
	if svg == "" {
		return ""
	}
	return "![" + altText(alt) + "](" + URI(svg) + ")"
}

// Link returns Image(alt, svg) as a link to href: a path on the same site
// ("/r/nym-warren001/world/v1:ghost/commons") or an https URL. Any other
// href gives the image alone.
func Link(alt, svg, href string) string {
	img := Image(alt, svg)
	if img == "" {
		return ""
	}
	if !(strings.HasPrefix(href, "/") && !strings.HasPrefix(href, "//") || strings.HasPrefix(href, "https://")) {
		return img
	}
	return "[" + img + "](" + markdown.PercentEncodeURL(href) + ")"
}

// altText makes s safe as an image's description: control characters
// (line breaks among them) become spaces, bidi and zero-width controls
// are dropped, and the characters that could end the description or
// reach past it, \ [ ] and the backtick of a code span, are escaped. Of
// the natives in chain/markdown it uses only the two the world itself
// uses, so it runs wherever the world does.
func altText(s string) string {
	// Printable ASCII but for \ [ ] and ` (all in the high half: '[' is 64+27).
	const altHi uint64 = printHi &^ (1<<('['-64) | 1<<('\\'-64) | 1<<(']'-64) | 1<<('`'-64))
	if markdown.MatchCharsetN(s, printLo, altHi, printLo, altHi, 0, len(s)) {
		return s // printable ASCII with nothing to escape: nearly every alt
	}
	var b strings.Builder
	for _, r := range s {
		switch {
		case r < 0x20 || r == 0x7f || r >= 0x80 && r < 0xa0:
			b.WriteByte(' ')
		case r >= 0x200b && r <= 0x200f || r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069 || r == 0xfeff:
		case r == '\\' || r == '[' || r == ']' || r == '`':
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
