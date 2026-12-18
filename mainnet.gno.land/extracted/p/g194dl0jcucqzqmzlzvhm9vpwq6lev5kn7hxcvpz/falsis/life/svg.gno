package life

// SVG rendering for gnoweb. Live cells are drawn as one <path> so a full
// board stays small; the result is returned as a markdown image with a
// base64 data: URI, which gnoweb renders inline with no frontend.

// Palette used by the renderers.
const (
	ColorBg    = "#14110f"
	ColorGrid  = "#221c18"
	ColorAlive = "#f2b544" // amber "yeast"
	ColorBad   = "#ff4d4d" // claimed by the proposer, wrong
	ColorGood  = "#3ddc97" // computed on-chain, missing from the claim
)

// cellPath draws each horizontal run of live cells as one rectangle, which
// keeps both the loop work (Render runs under a query gas limit) and the
// SVG size small.
func cellPath(b Board) string {
	out := make([]byte, 0, 1024)
	for r := 0; r < Size; r++ {
		row := b[r]
		if row == 0 {
			continue
		}
		rs := itoa(r)
		c := 0
		for c < Size {
			if row&(uint64(1)<<uint(c)) == 0 {
				c++
				continue
			}
			start := c
			for c < Size && row&(uint64(1)<<uint(c)) != 0 {
				c++
			}
			w := itoa(c - start)
			out = append(out, 'M')
			out = append(out, itoa(start)...)
			out = append(out, ' ')
			out = append(out, rs...)
			out = append(out, 'h')
			out = append(out, w...)
			out = append(out, "v1h-"...)
			out = append(out, w...)
			out = append(out, 'z')
		}
	}
	return string(out)
}

func svgOpen(px int) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="` + itoa(px) +
		`" height="` + itoa(px) + `" shape-rendering="crispEdges"><rect width="64" height="64" fill="` + ColorBg + `" stroke="` + ColorGrid + `" stroke-width="0.5"/>`
}

// SVG draws one board.
func SVG(b Board, px int) string {
	return svgOpen(px) + `<path fill="` + ColorAlive + `" d="` + cellPath(b) + `"/></svg>`
}

// DiffSVG draws the board the chain computed and marks every disagreement
// with the claimed board: red cells were claimed alive but are dead, green
// cells are alive but were claimed dead.
func DiffSVG(computed, claimed Board, px int) string {
	var both, onlyClaimed, onlyComputed Board
	for r := 0; r < Size; r++ {
		both[r] = computed[r] & claimed[r]
		onlyClaimed[r] = claimed[r] &^ computed[r]
		onlyComputed[r] = computed[r] &^ claimed[r]
	}
	return svgOpen(px) +
		`<path fill="` + ColorAlive + `" fill-opacity="0.55" d="` + cellPath(both) + `"/>` +
		`<path fill="` + ColorBad + `" d="` + cellPath(onlyClaimed) + `"/>` +
		`<path fill="` + ColorGood + `" d="` + cellPath(onlyComputed) + `"/>` +
		rings(computed.Diff(claimed), 32) + `</svg>`
}

// rings circles up to max disagreeing cells so a single wrong cell is
// impossible to miss at a glance.
func rings(d Board, max int) string {
	out := ""
	n := 0
	for r := 0; r < Size && n < max; r++ {
		if d[r] == 0 {
			continue
		}
		for c := 0; c < Size && n < max; c++ {
			if d[r]&(uint64(1)<<uint(c)) != 0 {
				out += `<circle cx="` + itoa(c) + `.5" cy="` + itoa(r) + `.5" r="3.2" fill="none" stroke="` +
					ColorBad + `" stroke-width="0.5"/>`
				n++
			}
		}
	}
	return out
}

// Image wraps an SVG document as a markdown image with a data: URI.
func Image(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + EncodeBase64([]byte(svg)) + ")"
}
