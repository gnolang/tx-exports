package shiplog

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	heatWeeks = 20
	heatCell  = 11
	heatGap   = 3
	heatLeft  = 26
	heatTop   = 4
	heatInk   = "#8a7a66"
)

// Amber shades, from "nothing shipped" to "shipped a lot".
// The first shade is translucent so empty days read well on light and dark themes.
var heatColors = []string{"#a8987f40", "#f7c873", "#e9a23b", "#c7741c", "#8a4a0c"}

func heatColor(n int) string {
	switch {
	case n <= 0:
		return heatColors[0]
	case n == 1:
		return heatColors[1]
	case n == 2:
		return heatColors[2]
	case n <= 4:
		return heatColors[3]
	default:
		return heatColors[4]
	}
}

// renderHeatmap draws a calendar of releases per day over the last
// heatWeeks weeks: one column per week (Monday on top), newest on the right.
// The SVG is written by hand: it is drawn on every page view, so it stays
// cheap in gas.
func renderHeatmap(days *avl.Tree, now time.Time, alt string) string {
	step := heatCell + heatGap
	width := heatLeft + heatWeeks*step
	gridHeight := heatTop + 7*step
	height := gridHeight + 18

	today := now.Unix() / 86400
	firstWeek := weekOf(today) - heatWeeks + 1
	firstDay := firstWeek*7 + 4

	// Read the window's counts in one ordered pass.
	counts := make([]int, heatWeeks*7)
	total := 0
	days.Iterate(padInt(int(firstDay)), padInt(int(today+1)), func(k string, v any) bool {
		d, _ := strconv.Atoi(k)
		n := v.(int)
		counts[d-int(firstDay)] = n
		total += n
		return false
	})

	var b strings.Builder
	// Drawn at 1.5x its coordinate size, so it reads well on wide pages.
	w, h := strconv.Itoa(width), strconv.Itoa(height)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width*3/2) + `" height="` + strconv.Itoa(height*3/2) +
		`" viewBox="0 0 ` + w + " " + h + `">`)
	b.WriteString(`<style>text{font:9px sans-serif;fill:` + heatInk + `}</style>`)
	for i, n := range counts {
		if int64(i) > today-firstDay {
			break
		}
		col, row := i/7, i%7
		rect(&b, heatLeft+col*step, heatTop+row*step, heatColor(n))
	}
	for row, label := range []string{"Mon", "", "Wed", "", "Fri", "", ""} {
		if label != "" {
			text(&b, 0, heatTop+row*step+9, label)
		}
	}

	// Legend: total on the left, "less ... more" on the right.
	ly := gridHeight + 11
	text(&b, heatLeft, ly, plural(total, "release")+" in the last "+strconv.Itoa(heatWeeks)+" weeks")
	lx := width - 5*step - 52
	text(&b, lx, ly, "less")
	for i, color := range heatColors {
		rect(&b, lx+24+i*step, ly-9, color)
	}
	text(&b, lx+24+5*step+2, ly, "more")
	b.WriteString("</svg>")

	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String())) + ")"
}

func rect(b *strings.Builder, x, y int, fill string) {
	b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) +
		`" width="11" height="11" rx="2" fill="` + fill + `"/>`)
}

func text(b *strings.Builder, x, y int, s string) {
	b.WriteString(`<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `">` + s + `</text>`)
}
