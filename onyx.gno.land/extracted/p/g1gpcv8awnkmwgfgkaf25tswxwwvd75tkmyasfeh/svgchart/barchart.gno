package svgchart

import (
	"strconv"
	"strings"
)

// BarItem represents one project row in a stacked Direct vs. Matched SVG bar chart.
type BarItem struct {
	Label      string
	DirectVal  int64
	MatchedVal int64
}

// BarChart renders a crisp SVG stacked horizontal bar chart (Direct + Matched GNOT).
func BarChart(title string, items []BarItem, width int, accentHex string) string {
	if width < 420 {
		width = 680
	}
	accent := safeHexColor(accentHex, "#09090B")
	titleEsc := EscapeXML(truncateText(title, 64))

	if len(items) == 0 {
		return `<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) +
			`" height="110" viewBox="0 0 ` + strconv.Itoa(width) + ` 110">` +
			`<rect width="100%" height="100%" rx="12" fill="#FFFFFF" stroke="#E4E4E7"/>` +
			`<text x="24" y="40" font-family="ui-sans-serif, system-ui, sans-serif" font-size="16" font-weight="700" fill="#09090B">` +
			titleEsc + `</text>` +
			`<text x="24" y="72" font-family="ui-sans-serif, system-ui, sans-serif" font-size="13" fill="#71717A">No projects registered in this round yet.</text>` +
			`</svg>`
	}

	var maxTotal int64
	for _, it := range items {
		d, m := clampZero(it.DirectVal), clampZero(it.MatchedVal)
		if d+m > maxTotal {
			maxTotal = d + m
		}
	}

	rowH := 48
	headerH := 64
	footerH := 28
	height := headerH + len(items)*rowH + footerH
	labelW := 165
	valueW := 190
	barAreaW := width - labelW - valueW - 48
	if barAreaW < 120 {
		barAreaW = 120
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) + `" height="` + strconv.Itoa(height) + `" viewBox="0 0 ` + strconv.Itoa(width) + ` ` + strconv.Itoa(height) + `">`)
	b.WriteString(`<rect width="100%" height="100%" rx="12" fill="#FFFFFF" stroke="#E4E4E7"/>`)
	b.WriteString(`<text x="24" y="34" font-family="ui-sans-serif, system-ui, sans-serif" font-size="16" font-weight="700" fill="#09090B">` + titleEsc + `</text>`)
	b.WriteString(`<rect x="24" y="45" width="10" height="10" rx="2" fill="#A1A1AA"/><text x="39" y="54" font-family="ui-sans-serif, system-ui, sans-serif" font-size="11" fill="#52525B">Direct</text>`)
	b.WriteString(`<rect x="92" y="45" width="10" height="10" rx="2" fill="` + accent + `"/><text x="107" y="54" font-family="ui-sans-serif, system-ui, sans-serif" font-size="11" fill="#52525B">Pairwise Matched</text>`)

	for i, it := range items {
		y := headerH + i*rowH
		d := clampZero(it.DirectVal)
		m := clampZero(it.MatchedVal)
		total := d + m

		var dPx, mPx int
		if maxTotal > 0 && total > 0 {
			dPx = int((d * int64(barAreaW)) / maxTotal)
			mPx = int((m * int64(barAreaW)) / maxTotal)
			if d > 0 && dPx < 3 {
				dPx = 3
			}
			if m > 0 && mPx < 3 {
				mPx = 3
			}
		}

		label := EscapeXML(truncateText(it.Label, 20))
		valText := EscapeXML(formatUgnot(d) + " + " + formatUgnot(m))

		b.WriteString(`<text x="24" y="` + strconv.Itoa(y+22) + `" font-family="ui-sans-serif, system-ui, sans-serif" font-size="13" font-weight="600" fill="#09090B">` + label + `</text>`)
		b.WriteString(`<rect x="` + strconv.Itoa(labelW+16) + `" y="` + strconv.Itoa(y+8) + `" width="` + strconv.Itoa(barAreaW) + `" height="20" rx="4" fill="#F4F4F5"/>`)
		if dPx > 0 {
			b.WriteString(`<rect x="` + strconv.Itoa(labelW+16) + `" y="` + strconv.Itoa(y+8) + `" width="` + strconv.Itoa(dPx) + `" height="20" rx="4" fill="#A1A1AA"/>`)
		}
		if mPx > 0 {
			b.WriteString(`<rect x="` + strconv.Itoa(labelW+16+dPx) + `" y="` + strconv.Itoa(y+8) + `" width="` + strconv.Itoa(mPx) + `" height="20" rx="4" fill="` + accent + `"/>`)
		}
		b.WriteString(`<text x="` + strconv.Itoa(labelW+barAreaW+28) + `" y="` + strconv.Itoa(y+22) + `" font-family="ui-monospace, monospace" font-size="11" fill="#3F3F46">` + valText + `</text>`)
	}

	b.WriteString(`<text x="24" y="` + strconv.Itoa(height-10) + `" font-family="ui-sans-serif, system-ui, sans-serif" font-size="10" fill="#71717A">Rendered on-chain by SeedSquare svgchart</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

func clampZero(v int64) int64 {
	if v < 0 {
		return 0
	}
	return v
}
