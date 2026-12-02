package pixelgrid

import (
	"strconv"
	"strings"
)

// SVGOptions controls SVG rendering. The zero value renders the whole grid
// at DefaultScale with no decorations.
type SVGOptions struct {
	// Scale is the size of one pixel in CSS pixels (default DefaultScale).
	Scale int

	// Region to render, in grid pixels. A zero W or H means the whole grid.
	X, Y, W, H int

	// Gridlines draws a faint pixel grid (useful for zoomed-in tiles).
	Gridlines bool

	// Highlight draws a gold frame around a region (in grid pixels),
	// e.g. to show which tile a zoomed view corresponds to.
	HighlightX, HighlightY, HighlightW, HighlightH int

	// Title is embedded as the SVG <title> (accessibility).
	Title string
}

// DefaultScale is the default size of one pixel in CSS pixels.
const DefaultScale = 8

// svgSyntax holds the handful of characters that differ between a raw SVG
// document and one embedded in a data: URI. Writing the URI form directly
// avoids a second encoding pass (base64 or percent-encoding) over the
// output, which is by far the most expensive step in an interpreted VM.
type svgSyntax struct {
	lt, gt, sp, q, hash string
}

var (
	rawSyntax = svgSyntax{lt: "<", gt: ">", sp: " ", q: `"`, hash: "#"}
	uriSyntax = svgSyntax{lt: "%3C", gt: "%3E", sp: "%20", q: "'", hash: "%23"}
)

// smallInts caches decimal strings for the coordinates and run lengths that
// appear in every rendering (0..MaxSide).
var smallInts = func() []string {
	s := make([]string, MaxSide+1)
	for i := range s {
		s[i] = strconv.Itoa(i)
	}
	return s
}()

// Pre-joined path fragments: a run at column x of length n on row y is
// written as moveTo[x] + y + hrun[n] + closeAt[x], i.e. "Mx,y" "hnv1H" "xz".
// Four writes per run instead of nine keeps worst-case renders cheap.
var (
	moveTo  = joinInts("M", ",")
	hrun    = joinInts("h", "v1H")
	closeAt = joinInts("", "z")
)

func joinInts(prefix, suffix string) []string {
	s := make([]string, MaxSide+1)
	for i := range s {
		s[i] = prefix + smallInts[i] + suffix
	}
	return s
}

func itoa(n int) string {
	if n >= 0 && n <= MaxSide {
		return smallInts[n]
	}
	return strconv.Itoa(n)
}

// SVG renders the grid (or a region of it) as an SVG document.
//
// Each color becomes a single <path>; horizontal runs of the same color are
// merged into one "M x,y h run v1 H x z" sub-path, so typical artwork
// produces a compact document.
func (g *Grid) SVG(pal Palette, o SVGOptions) string {
	return g.render(pal, o, rawSyntax)
}

// DataURI renders the grid as an SVG data URI, ready to be used as a
// markdown image source: ![alt](uri). gnoweb allows data:image/svg+xml
// images. The URI contains no spaces, parentheses or double quotes, so it
// is safe inside a markdown link destination.
func (g *Grid) DataURI(pal Palette, o SVGOptions) string {
	return "data:image/svg+xml;utf8," + g.render(pal, o, uriSyntax)
}

func (g *Grid) render(pal Palette, o SVGOptions, sx svgSyntax) string {
	if o.Scale <= 0 {
		o.Scale = DefaultScale
	}
	if o.W <= 0 || o.H <= 0 {
		o.X, o.Y, o.W, o.H = 0, 0, g.width, g.height
	}
	if o.X < 0 || o.Y < 0 || o.X+o.W > g.width || o.Y+o.H > g.height {
		panic("pixelgrid: SVG region out of bounds")
	}

	// One path builder per palette color.
	paths := make([]strings.Builder, pal.Len())
	used := make([]bool, pal.Len())
	row := make([]byte, o.W)
	for y := 0; y < o.H; y++ {
		g.readRow(row, o.X, o.Y+y)
		ys := itoa(y)
		x := 0
		for x < o.W {
			c := row[x]
			end := x + 1
			for end < o.W && row[end] == c {
				end++
			}
			if c != 0 && int(c) < len(paths) {
				used[c] = true
				b := &paths[c]
				b.WriteString(moveTo[x])
				b.WriteString(ys)
				b.WriteString(hrun[end-x])
				b.WriteString(closeAt[x])
			}
			x = end
		}
	}

	var out strings.Builder
	ws, hs := itoa(o.W), itoa(o.H)
	q, sp := sx.q, sx.sp
	out.WriteString(sx.lt + "svg" + sp + "xmlns=" + q + "http://www.w3.org/2000/svg" + q +
		sp + "width=" + q + strconv.Itoa(o.W*o.Scale) + q +
		sp + "height=" + q + strconv.Itoa(o.H*o.Scale) + q +
		sp + "viewBox=" + q + "0" + sp + "0" + sp + ws + sp + hs + q +
		sp + "shape-rendering=" + q + "crispEdges" + q + sx.gt)
	if o.Title != "" {
		out.WriteString(sx.lt + "title" + sx.gt + escapeText(o.Title, sx) + sx.lt + "/title" + sx.gt)
	}
	out.WriteString(sx.lt + "rect" + sp + "width=" + q + ws + q + sp + "height=" + q + hs + q +
		sp + "fill=" + q + hexColor(pal[0].Hex, sx) + q + "/" + sx.gt)
	for c := 1; c < pal.Len(); c++ {
		if !used[c] {
			continue
		}
		out.WriteString(sx.lt + "path" + sp + "fill=" + q + hexColor(pal[c].Hex, sx) + q + sp + "d=" + q)
		out.WriteString(paths[c].String())
		out.WriteString(q + "/" + sx.gt)
	}
	if o.Gridlines {
		out.WriteString(sx.lt + "defs" + sx.gt + sx.lt + "pattern" + sp + "id=" + q + "px" + q + sp + "width=" + q + "1" + q +
			sp + "height=" + q + "1" + q + sp + "patternUnits=" + q + "userSpaceOnUse" + q + sx.gt +
			sx.lt + "path" + sp + "d=" + q + "M1,0H0V1" + q + sp + "fill=" + q + "none" + q + sp + "stroke=" + q + hexColor("#ffffff", sx) + q +
			sp + "stroke-opacity=" + q + "0.12" + q + sp + "stroke-width=" + q + "0.06" + q + "/" + sx.gt +
			sx.lt + "/pattern" + sx.gt + sx.lt + "/defs" + sx.gt +
			sx.lt + "rect" + sp + "width=" + q + ws + q + sp + "height=" + q + hs + q + sp + "fill=" + q + "url(" + hexColor("#px", sx) + ")" + q + "/" + sx.gt)
	}
	if o.HighlightW > 0 && o.HighlightH > 0 {
		out.WriteString(sx.lt + "rect" + sp + "x=" + q + itoa(o.HighlightX-o.X) + q + sp + "y=" + q + itoa(o.HighlightY-o.Y) + q +
			sp + "width=" + q + itoa(o.HighlightW) + q + sp + "height=" + q + itoa(o.HighlightH) + q +
			sp + "fill=" + q + "none" + q + sp + "stroke=" + q + hexColor("#f6c945", sx) + q + sp + "stroke-width=" + q + "0.6" + q + "/" + sx.gt)
	}
	out.WriteString(sx.lt + "/svg" + sx.gt)
	return out.String()
}

// readRow copies w pixels of row y, starting at x0, into dst (len(dst) == w).
func (g *Grid) readRow(dst []byte, x0, y int) {
	ts := g.tileSize
	ty := y / ts
	off := (y % ts) * ts
	x := x0
	end := x0 + len(dst)
	for x < end {
		tx := x / ts
		inTile := x % ts
		n := ts - inTile
		if x+n > end {
			n = end - x
		}
		t := g.tiles[ty*g.tilesX+tx]
		copy(dst[x-x0:x-x0+n], t.px[off+inTile:off+inTile+n])
		x += n
	}
}

func hexColor(hex string, sx svgSyntax) string {
	if strings.HasPrefix(hex, "#") {
		return sx.hash + hex[1:]
	}
	return hex
}

// escapeText escapes XML text; in URI mode it also percent-encodes the
// characters that would break a data URI or a markdown link destination.
func escapeText(s string, sx svgSyntax) string {
	var r *strings.Replacer
	if sx.sp == " " {
		r = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;")
	} else {
		r = strings.NewReplacer("&", "%26amp;", "<", "%26lt;", ">", "%26gt;", `"`, "%26quot;", "'", "%26apos;",
			"%", "%25", "#", "%23", " ", "%20", "(", "%28", ")", "%29", "\n", "%20", "\\", "%5C", "[", "%5B", "]", "%5D")
	}
	return r.Replace(s)
}
