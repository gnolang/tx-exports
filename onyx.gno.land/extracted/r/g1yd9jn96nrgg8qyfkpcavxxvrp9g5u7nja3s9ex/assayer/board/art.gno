package board

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Hallmarks drawn as SVG images. gnoweb renders a realm's markdown with its
// own stylesheet and accepts images only as base64 SVG data URIs, so the
// board's visual identity (a row of punched marks) travels as pictures.

const (
	inkColor    = "#23272b"
	steelColor  = "#545c63"
	plateColor  = "#eef0ed"
	sheetColor  = "#f7f8f6"
	ruleColor   = "#d3d7d3"
	passColor   = "#2c6e49"
	warnColor   = "#8f6200"
	failColor   = "#a3201b"
	stampColor  = "#5a2d82"
	displayFont = "Impact,Haettenschweiler,'Arial Narrow Bold','Arial Narrow',sans-serif"
	textFont    = "Arial,Helvetica,sans-serif"

	lozengePath = "M34 3H86L117 34V86L86 117H34L3 86V34Z"
	lozengeIn   = "M37 9H83L111 37V83L83 111H37L9 83V37Z"
	shieldPath  = "M4 4H68V48C68 66 52 78 36 82C20 78 4 66 4 48Z"
	shieldIn    = "M9 9H63V47C63 62 50 72 36 76C22 72 9 62 9 47Z"
)

func bandColor(score int) string {
	switch {
	case score < 50:
		return failColor
	case score < 80:
		return warnColor
	}
	return passColor
}

func sevColor(sev string) string {
	switch sev {
	case "critical":
		return "#a3201b"
	case "high":
		return "#b94a14"
	case "medium":
		return "#8f6200"
	case "low":
		return "#2f5d8c"
	}
	return "#6b737a"
}

func dataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

func itoa(n int) string { return strconv.Itoa(n) }

// hallmarkStrip draws the five marks of a report: the overall score in a
// lozenge, then Security, State, Cost and Quality in shields.
func hallmarkStrip(r *Report) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="400" height="136" viewBox="0 0 400 136">`)
	b.WriteString(`<rect x="0.5" y="0.5" width="399" height="135" rx="10" fill="` + sheetColor + `" stroke="` + ruleColor + `"/>`)
	// overall
	b.WriteString(`<g transform="translate(14 12) scale(0.8)">`)
	b.WriteString(`<path d="` + lozengePath + `" fill="` + plateColor + `" stroke="` + inkColor + `" stroke-width="3"/>`)
	b.WriteString(`<path d="` + lozengeIn + `" fill="none" stroke="` + inkColor + `" stroke-width="1.2" opacity=".45"/>`)
	b.WriteString(`<text x="60" y="78" text-anchor="middle" font-family="` + displayFont + `" font-size="54" fill="` + bandColor(r.Overall) + `">` + itoa(r.Overall) + `</text>`)
	b.WriteString(`<text x="60" y="99" text-anchor="middle" font-family="` + textFont + `" font-size="13" font-weight="700" fill="` + steelColor + `">of 100</text></g>`)
	b.WriteString(`<text x="62" y="126" text-anchor="middle" font-family="` + textFont + `" font-size="12" font-weight="700" fill="` + steelColor + `">Overall</text>`)
	// categories
	scores := []int{r.Security, r.State, r.Cost, r.Quality}
	letters := []string{"S", "T", "C", "Q"}
	names := []string{"Security", "State", "Cost", "Quality"}
	for i := 0; i < 4; i++ {
		x := 126 + i*66
		b.WriteString(`<g transform="translate(` + itoa(x) + ` 22) scale(0.78)">`)
		b.WriteString(`<path d="` + shieldPath + `" fill="` + plateColor + `" stroke="` + inkColor + `" stroke-width="3"/>`)
		b.WriteString(`<path d="` + shieldIn + `" fill="none" stroke="` + inkColor + `" stroke-width="1.2" opacity=".45"/>`)
		b.WriteString(`<text x="36" y="29" text-anchor="middle" font-family="` + displayFont + `" font-size="17" fill="` + steelColor + `">` + letters[i] + `</text>`)
		b.WriteString(`<text x="36" y="64" text-anchor="middle" font-family="` + displayFont + `" font-size="34" fill="` + bandColor(scores[i]) + `">` + itoa(scores[i]) + `</text></g>`)
		b.WriteString(`<text x="` + itoa(x+28) + `" y="126" text-anchor="middle" font-family="` + textFont + `" font-size="12" font-weight="700" fill="` + steelColor + `">` + names[i] + `</text>`)
	}
	b.WriteString(`</svg>`)
	return dataURI(b.String())
}

// cardMark is a compact stamp for cards: the overall lozenge, then the
// four category scores in small shields, two by two.
func cardMark(r *Report) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="214" height="100" viewBox="0 0 214 100">`)
	b.WriteString(`<rect x="0.5" y="0.5" width="213" height="99" rx="8" fill="` + sheetColor + `" stroke="` + ruleColor + `"/>`)
	b.WriteString(`<g transform="translate(9 9) scale(0.68)">`)
	b.WriteString(`<path d="` + lozengePath + `" fill="` + plateColor + `" stroke="` + inkColor + `" stroke-width="3.5"/>`)
	b.WriteString(`<path d="` + lozengeIn + `" fill="none" stroke="` + inkColor + `" stroke-width="1.4" opacity=".45"/>`)
	b.WriteString(`<text x="60" y="80" text-anchor="middle" font-family="` + displayFont + `" font-size="58" fill="` + bandColor(r.Overall) + `">` + itoa(r.Overall) + `</text></g>`)
	scores := []int{r.Security, r.State, r.Cost, r.Quality}
	letters := []string{"S", "T", "C", "Q"}
	for i := 0; i < 4; i++ {
		col, row := i%2, i/2
		lx := 104 + col*56
		y := 7 + row*46
		b.WriteString(`<text x="` + itoa(lx) + `" y="` + itoa(y+26) + `" font-family="` + textFont + `" font-size="11" font-weight="700" fill="` + steelColor + `">` + letters[i] + `</text>`)
		b.WriteString(`<g transform="translate(` + itoa(lx+10) + ` ` + itoa(y) + `) scale(0.48)">`)
		b.WriteString(`<path d="` + shieldPath + `" fill="` + plateColor + `" stroke="` + inkColor + `" stroke-width="4"/>`)
		b.WriteString(`<text x="36" y="58" text-anchor="middle" font-family="` + displayFont + `" font-size="40" fill="` + bandColor(scores[i]) + `">` + itoa(scores[i]) + `</text></g>`)
	}
	b.WriteString(`</svg>`)
	return dataURI(b.String())
}

// miniMark is the overall score in a small lozenge, for tables.
func miniMark(score int) string {
	return dataURI(`<svg xmlns="http://www.w3.org/2000/svg" width="34" height="34" viewBox="0 0 120 120">` +
		`<path d="` + lozengePath + `" fill="` + plateColor + `" stroke="` + inkColor + `" stroke-width="7"/>` +
		`<text x="60" y="80" text-anchor="middle" font-family="` + displayFont + `" font-size="56" fill="` + bandColor(score) + `">` + itoa(score) + `</text></svg>`)
}

// sevMark is a small filled shield with the severity initial.
func sevMark(sev string) string {
	letter := "i"
	if len(sev) > 0 {
		letter = strings.ToUpper(sev[:1])
	}
	return dataURI(`<svg xmlns="http://www.w3.org/2000/svg" width="18" height="22" viewBox="0 0 72 86">` +
		`<path d="` + shieldPath + `" fill="` + sevColor(sev) + `"/>` +
		`<text x="36" y="58" text-anchor="middle" font-family="` + displayFont + `" font-size="42" fill="#ffffff">` + letter + `</text></svg>`)
}

// trend draws the overall score of each version, oldest first, labelled
// with the version number below and the score above each point.
func trend(scores []int, firstVersion int) string {
	const w, h, padX, top, bottom = 560, 120, 28, 26, 24
	n := len(scores)
	x := func(i int) int {
		if n == 1 {
			return w / 2
		}
		return padX + i*(w-2*padX)/(n-1)
	}
	y := func(s int) int { return h - bottom - s*(h-top-bottom)/100 }
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) + `" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `">`)
	b.WriteString(`<rect x="0.5" y="0.5" width="` + itoa(w-1) + `" height="` + itoa(h-1) + `" rx="8" fill="` + sheetColor + `" stroke="` + ruleColor + `"/>`)
	for _, g := range []int{50, 80} {
		b.WriteString(`<line x1="` + itoa(padX) + `" x2="` + itoa(w-padX) + `" y1="` + itoa(y(g)) + `" y2="` + itoa(y(g)) + `" stroke="` + ruleColor + `" stroke-dasharray="3 5"/>`)
	}
	b.WriteString(`<polyline points="`)
	for i, s := range scores {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(itoa(x(i)) + "," + itoa(y(s)))
	}
	b.WriteString(`" fill="none" stroke="` + stampColor + `" stroke-width="2.5"/>`)
	for i, s := range scores {
		b.WriteString(`<circle cx="` + itoa(x(i)) + `" cy="` + itoa(y(s)) + `" r="5" fill="` + sheetColor + `" stroke="` + bandColor(s) + `" stroke-width="2.5"/>`)
		b.WriteString(`<text x="` + itoa(x(i)) + `" y="` + itoa(y(s)-10) + `" text-anchor="middle" font-family="` + displayFont + `" font-size="16" fill="` + bandColor(s) + `">` + itoa(s) + `</text>`)
		b.WriteString(`<text x="` + itoa(x(i)) + `" y="` + itoa(h-7) + `" text-anchor="middle" font-family="` + textFont + `" font-size="11" font-weight="700" fill="` + steelColor + `">v` + itoa(firstVersion+i) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return dataURI(b.String())
}
