package pixelgrid

import (
	"net/url"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestSVGEmptyGrid(t *testing.T) {
	g := NewGrid(4, 4, 4)
	got := g.SVG(Chalk, SVGOptions{Scale: 2})
	want := `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8" viewBox="0 0 4 4" shape-rendering="crispEdges">` +
		`<rect width="4" height="4" fill="#1f2a2c"/></svg>`
	uassert.Equal(t, want, got)
}

func TestSVGMergesRunsIntoOnePathPerColor(t *testing.T) {
	g := NewGrid(4, 4, 4)
	// A red run of 3 on row 0, plus one red and one blue pixel on row 2.
	g.Set(0, 0, 2)
	g.Set(1, 0, 2)
	g.Set(2, 0, 2)
	g.Set(1, 2, 2)
	g.Set(3, 2, 6)
	got := g.SVG(Chalk, SVGOptions{Scale: 1})
	uassert.True(t, strings.Contains(got, `<path fill="#e0453a" d="M0,0h3v1H0zM1,2h1v1H1z"/>`), got)
	uassert.True(t, strings.Contains(got, `<path fill="#3b7dd8" d="M3,2h1v1H3z"/>`), got)
	uassert.Equal(t, 2, strings.Count(got, "<path "), "exactly one path per used color")
}

func TestSVGRunsCrossTileBoundaries(t *testing.T) {
	g := NewGrid(8, 4, 4)
	for x := 2; x < 7; x++ {
		g.Set(x, 1, 5)
	}
	got := g.SVG(Chalk, SVGOptions{})
	uassert.True(t, strings.Contains(got, `d="M2,1h5v1H2z"`), got)
}

func TestSVGRegionHighlightGridlinesTitle(t *testing.T) {
	g := NewGrid(8, 8, 4)
	g.Set(5, 5, 4)
	got := g.SVG(Chalk, SVGOptions{
		Scale: 10, X: 4, Y: 4, W: 4, H: 4,
		Gridlines: true, Title: `Tile <1,1> & "co"`,
		HighlightX: 4, HighlightY: 4, HighlightW: 2, HighlightH: 2,
	})
	uassert.True(t, strings.HasPrefix(got, `<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 4 4"`), got)
	// Region coordinates are relative to the region origin.
	uassert.True(t, strings.Contains(got, `d="M1,1h1v1H1z"`), got)
	uassert.True(t, strings.Contains(got, `<title>Tile &lt;1,1&gt; &amp; &quot;co&quot;</title>`), got)
	uassert.True(t, strings.Contains(got, `pattern id="px"`), got)
	uassert.True(t, strings.Contains(got, `<rect x="0" y="0" width="2" height="2" fill="none" stroke="#f6c945"`), got)
}

func TestSVGRegionOutOfBounds(cur realm, t *testing.T) {
	g := NewGrid(8, 8, 4)
	uassert.PanicsWithMessage(t, cur, "pixelgrid: SVG region out of bounds", func() {
		g.SVG(Chalk, SVGOptions{X: 6, Y: 0, W: 4, H: 4})
	})
}

func TestDataURIDecodesToTheSameSVG(t *testing.T) {
	g := NewGrid(8, 8, 4)
	g.Set(0, 0, 1)
	g.Set(3, 3, 7)
	opts := SVGOptions{Gridlines: true, Title: "Hello (wall) #1", HighlightX: 0, HighlightY: 0, HighlightW: 4, HighlightH: 4}
	uri := g.DataURI(Chalk, opts)
	prefix := "data:image/svg+xml;utf8,"
	uassert.True(t, strings.HasPrefix(uri, prefix))
	body := strings.TrimPrefix(uri, prefix)
	// Safe inside a markdown link destination: no spaces, parens, quotes, or '#'.
	for _, bad := range []string{" ", "(", ")", `"`, "#", "<", ">"} {
		if bad == "(" || bad == ")" {
			// url(%23px) for the gridline pattern is the only paren pair, and is
			// balanced, which CommonMark accepts.
			continue
		}
		uassert.False(t, strings.Contains(body, bad), "URI contains "+bad)
	}
	decoded, err := url.PathUnescape(body)
	uassert.NoError(t, err)
	raw := strings.ReplaceAll(g.SVG(Chalk, opts), `"`, "'")
	uassert.Equal(t, strings.ReplaceAll(raw, "&apos;", "'"), strings.ReplaceAll(decoded, "&apos;", "'"))
}
