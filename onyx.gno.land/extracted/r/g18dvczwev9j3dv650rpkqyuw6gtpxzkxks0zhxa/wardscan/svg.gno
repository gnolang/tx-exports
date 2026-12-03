package wardscan

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa/wardguard"
)

func gradeColor(grade string) string {
	switch grade {
	case "A+":
		return "#10b981"
	case "A":
		return "#22c55e"
	case "B":
		return "#eab308"
	case "C":
		return "#f97316"
	default:
		return "#ef4444"
	}
}

func encodeSVGDataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

func buildGradeBadgeURI(grade string, score int) string {
	safeGrade := wardguard.EscapeSVGText(grade)
	rightText := safeGrade + " (" + strconv.Itoa(score) + "/100)"
	color := gradeColor(grade)

	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="188" height="24" role="img" aria-label="WardScan ` + rightText + `">` +
		`<rect width="84" height="24" rx="4" fill="#1e293b"/>` +
		`<rect x="80" width="108" height="24" rx="4" fill="` + color + `"/>` +
		`<rect x="80" width="6" height="24" fill="` + color + `"/>` +
		`<text x="42" y="16" fill="#f8fafc" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" font-weight="700" text-anchor="middle">WardScan</text>` +
		`<text x="134" y="16" fill="#0f172a" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" font-weight="700" text-anchor="middle">` + rightText + `</text>` +
		`</svg>`
	return encodeSVGDataURI(svg)
}

func buildHeaderBadgeURI(totalPkgs, verified int) string {
	label := strconv.Itoa(verified) + "/" + strconv.Itoa(totalPkgs) + " Verified"
	safeLabel := wardguard.EscapeSVGText(label)
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="236" height="28" role="img" aria-label="WardScan Registry">` +
		`<rect width="122" height="28" rx="5" fill="#0f172a"/>` +
		`<rect x="118" width="118" height="28" rx="5" fill="#0284c7"/>` +
		`<rect x="118" width="6" height="28" fill="#0284c7"/>` +
		`<text x="61" y="18" fill="#f8fafc" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" text-anchor="middle">WardScan v1</text>` +
		`<text x="177" y="18" fill="#f8fafc" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" text-anchor="middle">` + safeLabel + `</text>` +
		`</svg>`
	return encodeSVGDataURI(svg)
}

func buildRiskChartURI(critical, high, medium, low int) string {
	maxVal := critical
	if high > maxVal {
		maxVal = high
	}
	if medium > maxVal {
		maxVal = medium
	}
	if low > maxVal {
		maxVal = low
	}
	if maxVal == 0 {
		maxVal = 1
	}

	barWidth := func(v int) int {
		if v <= 0 {
			return 4
		}
		w := (v * 220) / maxVal
		if w < 12 {
			w = 12
		}
		return w
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="380" height="128" role="img" aria-label="Risk Distribution">`)
	b.WriteString(`<rect width="380" height="128" rx="8" fill="#0f172a"/>`)
	b.WriteString(`<text x="16" y="22" fill="#e2e8f0" font-family="ui-monospace,Menlo,monospace" font-size="12" font-weight="700">Finding Severity Breakdown</text>`)

	rows := []struct {
		label string
		count int
		color string
		y     int
	}{
		{"CRITICAL", critical, "#ef4444", 38},
		{"HIGH", high, "#f97316", 60},
		{"MEDIUM", medium, "#eab308", 82},
		{"LOW", low, "#38bdf8", 104},
	}
	for _, r := range rows {
		w := barWidth(r.count)
		b.WriteString(`<text x="16" y="`)
		b.WriteString(strconv.Itoa(r.y + 11))
		b.WriteString(`" fill="#cbd5e1" font-family="ui-monospace,Menlo,monospace" font-size="10" font-weight="700">`)
		b.WriteString(r.label)
		b.WriteString(`</text>`)
		b.WriteString(`<rect x="92" y="`)
		b.WriteString(strconv.Itoa(r.y))
		b.WriteString(`" width="220" height="14" rx="3" fill="#1e293b"/>`)
		b.WriteString(`<rect x="92" y="`)
		b.WriteString(strconv.Itoa(r.y))
		b.WriteString(`" width="`)
		b.WriteString(strconv.Itoa(w))
		b.WriteString(`" height="14" rx="3" fill="`)
		b.WriteString(r.color)
		b.WriteString(`"/>`)
		b.WriteString(`<text x="324" y="`)
		b.WriteString(strconv.Itoa(r.y + 11))
		b.WriteString(`" fill="#f8fafc" font-family="ui-monospace,Menlo,monospace" font-size="11" font-weight="700">`)
		b.WriteString(strconv.Itoa(r.count))
		b.WriteString(`</text>`)
	}
	b.WriteString(`</svg>`)
	return encodeSVGDataURI(b.String())
}
