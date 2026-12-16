// Package view draws Sway's results for gnoweb pages: a vote bar picture,
// a coloured verdict box and the key numbers side by side.
//
// It only formats. All the counting happens in gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power.
package view

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

// Bar sizes, in SVG units. The picture scales to the page width.
const (
	barW      = 720
	barH      = 52
	picH      = 80
	charW     = 8 // rough width of one character at fontSize
	fontSize  = 14
	labelSize = 13
)

// palette lists the member colours, one per place in the member list.
const palette = "#7d89ff #4fb3c8 #a58be8 #d28bb3 #8fa3bf #7fc8a9 #e3b26b #9db4e8"

// Colour returns the steady colour for the member at position i of the member list.
func Colour(i int) string {
	cols := strings.Split(palette, " ")
	if i < 0 {
		i = 0
	}
	return cols[i%len(cols)]
}

func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	return s
}

// Short shortens long names (such as addresses) so they fit in a label.
func Short(id string) string {
	if len(id) > 14 {
		return id[:6] + "…" + id[len(id)-4:]
	}
	return id
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// BarSVG draws who holds the votes, largest first, with a line where a
// proposal starts to pass. order lists the members in their steady order, so
// each member keeps its colour when the bar changes.
func BarSVG(r power.Result, th power.Threshold, order []string) string {
	pos := map[string]int{}
	for i, id := range order {
		pos[id] = i
	}
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + itoa(barW) + ` ` + itoa(picH) + `" width="` + itoa(barW) + `" height="` + itoa(picH) + `" font-family="Helvetica, Arial, sans-serif">`)
	sb.WriteString(`<defs><clipPath id="c"><rect x="0" y="0" width="` + itoa(barW) + `" height="` + itoa(barH) + `" rx="8"/></clipPath></defs>`)
	sb.WriteString(`<g clip-path="url(#c)"><rect x="0" y="0" width="` + itoa(barW) + `" height="` + itoa(barH) + `" fill="#2a3150"/>`)
	if r.Total > 0 {
		x := int64(0)
		for i, c := range r.Controllers {
			w := c.Weight * barW / r.Total
			if i == len(r.Controllers)-1 {
				w = barW - x // the last segment closes any rounding gap
			}
			col := Colour(pos[c.ID])
			sb.WriteString(`<rect x="` + itoa(x) + `" y="0" width="` + itoa(w) + `" height="` + itoa(barH) + `" fill="` + col + `"/>`)
			if i > 0 {
				sb.WriteString(`<rect x="` + itoa(x) + `" y="0" width="2" height="` + itoa(barH) + `" fill="#15192b"/>`)
			}
			label := Short(c.ID) + " " + itoa(c.Weight)
			if int64(len(label))*charW+16 > w {
				label = itoa(c.Weight)
			}
			if int64(len(label))*charW+12 <= w {
				sb.WriteString(`<text x="` + itoa(x+10) + `" y="31" font-size="` + itoa(fontSize) + `" fill="#10131f">` + esc(label) + `</text>`)
			}
			x += w
		}
	}
	sb.WriteString(`</g>`)
	if th.Den > 0 {
		lx := barW * th.Num / th.Den
		sb.WriteString(`<rect x="` + itoa(lx-2) + `" y="0" width="4" height="` + itoa(barH) + `" fill="#15192b"/>`)
		sb.WriteString(`<rect x="` + itoa(lx-1) + `" y="0" width="2" height="` + itoa(barH) + `" fill="#ffffff"/>`)
		sb.WriteString(`<path d="M` + itoa(lx-5) + ` ` + itoa(barH+9) + ` L` + itoa(lx+5) + ` ` + itoa(barH+9) + ` L` + itoa(lx) + ` ` + itoa(barH+3) + ` Z" fill="#8a93a6"/>`)
		sb.WriteString(`<text x="` + itoa(lx) + `" y="` + itoa(picH-6) + `" font-size="` + itoa(labelSize) + `" fill="#8a93a6" text-anchor="middle">more than ` + itoa(th.Num) + `/` + itoa(th.Den) + ` of all votes passes a proposal</text>`)
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

// Bar returns the vote bar as a markdown image that gnoweb can show.
func Bar(r power.Result, th power.Threshold, order []string) string {
	alt := "Vote bar:"
	for i, c := range r.Controllers {
		if i > 0 {
			alt += ","
		}
		alt += " " + c.ID + " " + itoa(c.Weight)
	}
	data := base64.StdEncoding.EncodeToString([]byte(BarSVG(r, th, order)))
	return "![" + alt + "](data:image/svg+xml;base64," + data + ")\n"
}

// alertKind maps a verdict to a gnoweb alert colour.
func alertKind(v string) string {
	switch v {
	case power.Red:
		return "CAUTION"
	case power.Amber:
		return "WARNING"
	case power.Green:
		return "SUCCESS"
	default:
		return "NOTE"
	}
}

// Dot is a coloured circle for a verdict, for short lists.
func Dot(v string) string {
	switch v {
	case power.Red:
		return "🔴"
	case power.Amber:
		return "🟠"
	case power.Green:
		return "🟢"
	default:
		return "⚪"
	}
}

// Word is the verdict as a capitalised word: Red, Amber, Green or Grey.
func Word(v string) string {
	switch v {
	case power.Red:
		return "Red"
	case power.Amber:
		return "Amber"
	case power.Green:
		return "Green"
	default:
		return "Grey"
	}
}

// Verdict returns the verdict as a coloured gnoweb box.
func Verdict(r power.Result) string {
	return "> [!" + alertKind(r.Verdict) + "] " + power.Badge(r) + "\n> " + power.VerdictLine(r) + "\n"
}

// Stats shows the key numbers side by side.
func Stats(r power.Result) string {
	if r.Verdict == power.Grey {
		return ""
	}
	cols := []string{
		"**" + strconv.Itoa(r.PassNumber) + "** to pass a proposal\n",
		"**" + strconv.Itoa(r.BlockNumber) + "** to block one\n",
		"**" + power.Percent(r.TopShareBP) + "** largest share\n",
		"**" + itoa(r.Total) + "** total votes\n",
	}
	return "<gno-columns>\n" + strings.Join(cols, "<gno-columns-sep>\n") + "</gno-columns>\n"
}

// Holders lists who holds the votes now, largest first, with the path behind each.
func Holders(r power.Result) string {
	var sb strings.Builder
	for _, c := range r.Controllers {
		sb.WriteString("- " + power.PathText(c) + ", " + power.Percent(power.Share(c.Weight, r.Total)) + "\n")
	}
	return sb.String()
}

// Button returns a gnoweb button that links to href.
func Button(label, href string) string {
	return `<gno-button href="` + href + `" label="` + label + `" variant="outline" />`
}

// Name turns a realm path into a short page title, e.g.
// "gno.land/r/x/sway/dao/guarded" becomes "guarded".
func Name(path string) string {
	i := strings.LastIndex(path, "/")
	if i < 0 {
		return path
	}
	return path[i+1:]
}
