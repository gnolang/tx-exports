package rubrictest

import (
	"encoding/base64"
	"strconv"
	"strings"

	jury "gno.land/p/nym-rubric001/jurytest/v2"
)

// logoShapes is the Rubric mark (seven seats and a verdict tick) on a 32x32
// grid, the same drawing as web/public/logo.svg.
const logoShapes = `<rect width="32" height="32" rx="8" fill="#4338CA"/>` +
	`<g fill="#FFFFFF"><circle cx="5.6" cy="19" r="1.9"/><circle cx="6.9" cy="13.7" r="1.9"/>` +
	`<circle cx="10.6" cy="9.9" r="1.9"/><circle cx="16" cy="8.4" r="2.6"/><circle cx="21.4" cy="9.9" r="1.9"/>` +
	`<circle cx="25.1" cy="13.7" r="1.9"/><circle cx="26.4" cy="19" r="1.9"/></g>` +
	`<path d="M12.6 19.4l2.4 2.4 4.6-4.9" fill="none" stroke="#FFFFFF" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>`

const (
	cardFont = "Inter, Arial, sans-serif"
	headFont = "Space Grotesk, Inter, Arial, sans-serif"
	monoFont = "JetBrains Mono, Consolas, monospace"
)

// Card returns a rater's shareable card as a light-theme SVG document: name,
// type, settled cases, agreement and top category. It returns "" for an
// address that is not a rater.
func Card(a address) string {
	r, ok := Rater(a)
	if !ok {
		return ""
	}
	name := r.Name
	if name == "" {
		name = shortAddr(a)
	}
	kind := "Human evaluator"
	if r.AI {
		kind = "AI judge"
		if r.Model != "" {
			kind += " · " + r.Model
		}
	}
	top, topAgreement := topCategory(r.Categories)
	topSize := 18
	if len(top) > 16 {
		topSize = 13
	}
	topNote := ""
	if topAgreement >= 0 {
		topNote = pct(topAgreement) + " agreement"
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="440" height="230" viewBox="0 0 440 230">`)
	b.WriteString(`<rect x="0.5" y="0.5" width="439" height="229" rx="14" fill="#FFFFFF" stroke="#E4E7EC"/>`)
	b.WriteString(`<g transform="translate(24 20)">` + logoShapes + `</g>`)
	svgText(&b, 66, 43, headFont, 20, "700", "#101828", "", "Rubric")
	svgText(&b, 416, 41, cardFont, 12, "400", "#475467", "end", "Onyx testnet")
	svgText(&b, 24, 94, headFont, 24, "700", "#101828", "", name)
	svgText(&b, 24, 116, cardFont, 13, "400", "#475467", "", kind)
	svgText(&b, 416, 116, monoFont, 12, "400", "#475467", "end", shortAddr(a))
	b.WriteString(`<path d="M24 132H416" stroke="#E4E7EC"/>`)
	svgText(&b, 24, 154, cardFont, 11, "600", "#475467", "", "CASES")
	svgText(&b, 24, 182, monoFont, 24, "700", "#101828", "", strconv.Itoa(settledSeats(r.Juror.Stats)))
	svgText(&b, 112, 154, cardFont, 11, "600", "#475467", "", "AGREEMENT")
	svgText(&b, 112, 182, monoFont, 24, "700", "#4338CA", "", pct(r.Agreement))
	svgText(&b, 224, 154, cardFont, 11, "600", "#475467", "", "TOP CATEGORY")
	svgText(&b, 224, 180, cardFont, topSize, "600", "#101828", "", top)
	svgText(&b, 224, 197, cardFont, 11, "400", "#475467", "", topNote)
	svgText(&b, 24, 214, cardFont, 10, "400", "#475467", "", "Agreement: votes matching the final jury")
	b.WriteString(`</svg>`)
	return b.String()
}

func svgText(b *strings.Builder, x, y int, font string, size int, weight, color, anchor, text string) {
	b.WriteString(`<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" font-family="` + font +
		`" font-size="` + strconv.Itoa(size) + `" font-weight="` + weight + `" fill="` + color + `"`)
	if anchor != "" {
		b.WriteString(` text-anchor="` + anchor + `"`)
	}
	b.WriteString(`>` + xmlEscape(text) + `</text>`)
}

// xmlEscape makes text safe inside an SVG element. Control characters, which
// XML does not allow, are dropped.
func xmlEscape(s string) string {
	var b strings.Builder
	for _, c := range s {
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
			if c >= ' ' {
				b.WriteRune(c)
			}
		}
	}
	return b.String()
}

// topCategory picks the category with the most counted votes, then the best
// agreement, and returns its agreement (-1 if nothing was counted).
func topCategory(cats []CategoryStats) (string, int) {
	best, bestN, bestAg := "—", -1, -1
	for _, c := range cats {
		n := c.Coherent + c.Incoherent + c.Missed
		ag := Agreement(jury.Stats{Coherent: c.Coherent, Incoherent: c.Incoherent, Missed: c.Missed})
		if n > bestN || (n == bestN && ag > bestAg) {
			best, bestN, bestAg = c.Category, n, ag
		}
	}
	return best, bestAg
}

// renderCard shows the card alone, as an image gnoweb can display.
func renderCard(s string) string {
	a := address(s)
	if !a.IsValid() {
		return notFound()
	}
	svg := Card(a)
	if svg == "" {
		return notFound()
	}
	return "![Rubric evaluator card](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n" +
		"[Full record](" + realmLink + ":evaluator/" + a.String() + ")\n"
}
