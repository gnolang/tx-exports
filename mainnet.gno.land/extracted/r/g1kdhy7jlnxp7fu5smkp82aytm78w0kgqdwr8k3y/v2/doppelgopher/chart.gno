package doppelgopher

import (
	"encoding/base64"
	"strconv"
	"strings"
)

const (
	chartMax    = 12
	chartW      = 480
	chartH      = 186
	chartLeft   = 44
	chartRight  = 20
	chartTop    = 52
	chartBottom = 64 // room for the release names, which are tilted so every one fits
	chartInset  = 36 // keeps the end points clear of the axis and the edge
	labelMax    = 9
)

// chartImage is a row of whether the bucket was present per release, as a base64 SVG image: a filled dot for yes,
// a ring for no, every release named. A case count would only show how often 1000 random cases hit the cause, so it is not plotted.
// The panel paints its own background, so the light and dark palettes follow
// the viewer's colour scheme and stay readable on any page theme.
func chartImage(id string, labels []string, counts []int) string {
	svg := chartSVG(id, labels, counts)
	return "![Present per release for " + id + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func chartSVG(id string, labels []string, counts []int) string {
	present := 0
	for i, c := range counts {
		if c > 0 {
			counts[i] = 1
			present++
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
	yAt := func(v int) int { return chartTop + plotH - plotH*v }

	var b strings.Builder
	b.WriteString("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 " + strconv.Itoa(chartW) + " " + strconv.Itoa(chartH) +
		"\" width=\"" + strconv.Itoa(chartW) + "\" height=\"" + strconv.Itoa(chartH) + "\" role=\"img\">")
	b.WriteString("<title>Present per release for " + id + "</title>")
	b.WriteString("<style>.bg{fill:#fff}.tx{fill:#1f2328;font:13px sans-serif}.hd{font-size:15px;font-weight:bold}" +
		".gr{stroke:#d0d7de}.pt{fill:#0550ae;stroke:#0550ae;stroke-width:2}.pn{fill:none}" +
		"@media (prefers-color-scheme:dark){.bg{fill:#0d1117}.tx{fill:#e6edf3}.gr{stroke:#30363d}.pt{fill:#79c0ff;stroke:#79c0ff}}</style>")
	b.WriteString("<rect class=\"bg\" width=\"100%\" height=\"100%\" rx=\"6\"/>")
	b.WriteString("<text class=\"tx hd\" x=\"" + strconv.Itoa(chartLeft) + "\" y=\"26\">Present in " + strconv.Itoa(present) + " of " + strconv.Itoa(len(counts)) + " releases</text>")

	for _, t := range []int{0, 1} {
		y := strconv.Itoa(yAt(t))
		b.WriteString("<line class=\"gr\" x1=\"" + strconv.Itoa(chartLeft) + "\" x2=\"" + strconv.Itoa(chartW-chartRight) + "\" y1=\"" + y + "\" y2=\"" + y + "\"/>")
		b.WriteString("<text class=\"tx\" x=\"" + strconv.Itoa(chartLeft-6) + "\" y=\"" + strconv.Itoa(yAt(t)+4) + "\" text-anchor=\"end\">" + yesNo(t) + "</text>")
	}

	labelY := strconv.Itoa(yAt(0) + 22)
	for i, c := range counts {
		x := strconv.Itoa(xAt(i))
		class := "pt"
		if c == 0 {
			class = "pt pn"
		}
		b.WriteString("<circle class=\"" + class + "\" cx=\"" + x + "\" cy=\"" + strconv.Itoa(yAt(c)) + "\" r=\"4\"/>")
		label := labels[i]
		if len(label) > labelMax {
			label = label[:labelMax-1] + "~"
		}
		b.WriteString("<text class=\"tx\" x=\"" + x + "\" y=\"" + labelY + "\" text-anchor=\"end\" transform=\"rotate(-35 " + x + " " + labelY + ")\">" + label + "</text>")
	}
	b.WriteString("</svg>")
	return b.String()
}

func yesNo(n int) string {
	if n > 0 {
		return "yes"
	}
	return "no"
}
