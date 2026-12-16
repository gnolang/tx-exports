package pixel

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	tiny = Sprite{
		"rr.",
		"rkr",
	}
	tinyPal = Palette{'r': "#f00", 'k': "#000"}
)

// AC-PIX-1: deterministic SVG, crispEdges, run-length merges same-colored pixels.
func TestSVGGolden(t *testing.T) {
	want := `<svg xmlns="http://www.w3.org/2000/svg" width="6" height="4" viewBox="0 0 3 2" shape-rendering="crispEdges">` +
		`<rect x="0" y="0" width="2" height="1" fill="#f00"/>` + // "rr" merged
		`<rect x="0" y="1" width="1" height="1" fill="#f00"/>` +
		`<rect x="1" y="1" width="1" height="1" fill="#000"/>` +
		`<rect x="2" y="1" width="1" height="1" fill="#f00"/>` +
		`</svg>`
	uassert.Equal(t, want, SVG(tiny, tinyPal, 2))
}

// AC-PIX-2: characters outside the palette are transparent (no rect).
func TestTransparent(t *testing.T) {
	out := SVG(Sprite{"..", ".."}, tinyPal, 1)
	uassert.False(t, strings.Contains(out, "<rect"))
}

// AC-PIX-3: rows of different lengths panic.
func TestRagged(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "ragged sprite", func() {
		SVG(Sprite{"rrr", "rr"}, tinyPal, 1)
	})
	uassert.PanicsWithMessage(t, cur, "empty sprite", func() {
		SVG(Sprite{}, tinyPal, 1)
	})
	uassert.PanicsWithMessage(t, cur, "scale must be >= 1", func() {
		SVG(tiny, tinyPal, 0)
	})
}

// AC-PIX-4: the data URI decodes back to the original SVG.
func TestDataURIRoundTrip(t *testing.T) {
	svg := SVG(tiny, tinyPal, 4)
	uri := DataURI(svg)
	uassert.True(t, strings.HasPrefix(uri, "data:image/svg+xml;base64,"))
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(uri, "data:image/svg+xml;base64,"))
	uassert.NoError(t, err)
	uassert.Equal(t, svg, string(raw))
}

func TestImageMarkdown(t *testing.T) {
	md := Image("hero", tiny, tinyPal, 4)
	uassert.True(t, strings.HasPrefix(md, "![hero](data:image/svg+xml;base64,"))
	uassert.True(t, strings.HasSuffix(md, ")"))
}
