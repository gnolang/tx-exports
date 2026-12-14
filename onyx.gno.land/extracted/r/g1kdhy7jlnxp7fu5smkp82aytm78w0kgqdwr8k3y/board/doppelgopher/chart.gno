package doppelgopher

import (
	"encoding/base64"
	"strconv"
	"strings"
)

const (
	chartMax    = 12
	chartW      = 480
	chartH      = 260
	chartLeft   = 44
	chartRight  = 20
	chartTop    = 64
	chartBottom = 40
	chartInset  = 36 // keeps the end points and their labels clear of the axis and the edge
	labelGap    = 52 // least space per release label
	labelMax    = 9
)

// chartImage is one line series of cases per release as a base64 SVG image.
// The panel paints its own background, so the light and dark palettes follow
// the viewer's colour scheme and stay readable on any page theme.
func chartImage(id string, labels []string, counts []int) string {
	svg := chartSVG(id, labels, counts)
	return "![Cases per release for " + id + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func chartSVG(id string, labels []string, counts []int) string {
	top := 1
	for _, c := range counts {
		if c > top {
			top = c
		}
	}
	plotW, plotH := chartW-chartLeft-chartRight, chartH-chartTop-chartBottom
	spanW := plotW - 2*chartInset
	xAt := func(i int) int {
		if len(counts) == 1 {
			return chartLeft + plotW/2
		}
		return chartLeft + chartInset + spanW*i/(len(counts)-1)
	}
	step := 1
	if len(counts) > 1 {
		step = (labelGap*(len(counts)-1) + spanW - 1) / spanW
	}
	yAt := func(v int) int { return chartTop + plotH - plotH*v/top }

	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 " + strconv.Itoa(chartW) + " " + strconv.Itoa(chartH) +
		"\" width=\"" + strconv.Itoa(chartW) + "\" height=\"" + strconv.Itoa(chartH) + "\" role=\"img\">")
	b.WriteString("<title>Cases per release for " + id + "</title>")
	b.WriteString("<style>.bg{fill:#fff}.tx{fill:#1f2328;font:13px sans-serif}.hd{font-size:15px;font-weight:bold}" +
		".gr{stroke:#d0d7de}.ln{stroke:#0550ae;fill:none;stroke-width:2}.pt{fill:#0550ae}" +
		"@media (prefers-color-scheme:dark){.bg{fill:#0d1117}.tx{fill:#e6edf3}.gr{stroke:#30363d}.ln{stroke:#79c0ff}.pt{fill:#79c0ff}}</style>")
	b.WriteString("<rect class=\"bg\" width=\"100%\" height=\"100%\" rx=\"6\"/>")
	b.WriteString("<text class=\"tx hd\" x=\"" + strconv.Itoa(chartLeft) + "\" y=\"26\">Cases per release: " + id + "</text>")

	ticks := []int{0, top}
	if top > 1 {
		ticks = []int{0, top / 2, top}
	}
	for _, t := range ticks {
		y := strconv.Itoa(yAt(t))
		b.WriteString("<line class=\"gr\" x1=\"" + strconv.Itoa(chartLeft) + "\" x2=\"" + strconv.Itoa(chartW-chartRight) + "\" y1=\"" + y + "\" y2=\"" + y + "\"/>")
		b.WriteString("<text class=\"tx\" x=\"" + strconv.Itoa(chartLeft-6) + "\" y=\"" + strconv.Itoa(yAt(t)+4) + "\" text-anchor=\"end\">" + strconv.Itoa(t) + "</text>")
	}

	points := make([]string, len(counts))
	for i, c := range counts {
		points[i] = strconv.Itoa(xAt(i)) + "," + strconv.Itoa(yAt(c))
	}
	b.WriteString("<polyline class=\"ln\" points=\"" + strings.Join(points, " ") + "\"/>")
	for i, c := range counts {
		x := strconv.Itoa(xAt(i))
		b.WriteString("<circle class=\"pt\" cx=\"" + x + "\" cy=\"" + strconv.Itoa(yAt(c)) + "\" r=\"4\"/>")
		b.WriteString("<text class=\"tx\" x=\"" + x + "\" y=\"" + strconv.Itoa(yAt(c)-10) + "\" text-anchor=\"middle\">" + strconv.Itoa(c) + "</text>")
		label := labels[i]
		if len(label) > labelMax {
			label = label[:labelMax-1] + "~"
		}
		if i%step != 0 && i != len(counts)-1 {
			continue
		}
		b.WriteString("<text class=\"tx\" x=\"" + x + "\" y=\"" + strconv.Itoa(chartH-chartBottom+20) + "\" text-anchor=\"middle\">" + label + "</text>")
	}
	b.WriteString("</svg>")
	return b.String()
}
