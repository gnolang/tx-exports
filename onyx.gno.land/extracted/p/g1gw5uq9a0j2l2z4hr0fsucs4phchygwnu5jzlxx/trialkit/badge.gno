package trialkit

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// rankColor returns the badge accent for a rank.
func rankColor(rank string) string {
	switch rank {
	case "Master":
		return "#d4a017"
	case "Artisan":
		return "#8e5bd8"
	case "Journeyman":
		return "#2f8f5b"
	case "Apprentice":
		return "#3a78c2"
	}
	return "#888888"
}

// BadgeSVG draws a guild seal: one pip per trial, filled when solved.
func BadgeSVG(handle, rank string, solved []bool) string {
	c := rankColor(rank)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="360" height="140" viewBox="0 0 360 140">`)
	b.WriteString(`<rect x="1" y="1" width="358" height="138" rx="14" fill="#1d1a16" stroke="` + c + `" stroke-width="2"/>`)
	b.WriteString(`<circle cx="70" cy="70" r="46" fill="none" stroke="` + c + `" stroke-width="4"/>`)
	b.WriteString(`<text x="70" y="80" font-family="monospace" font-size="30" fill="` + c + `" text-anchor="middle">⚒</text>`)
	b.WriteString(`<text x="135" y="48" font-family="monospace" font-size="22" fill="#f3e9d2">` + escape(rank) + `</text>`)
	b.WriteString(`<text x="135" y="72" font-family="monospace" font-size="12" fill="#bba98a">` + escape(handle) + `</text>`)
	n := 0
	for i, ok := range solved {
		x := 135 + i*28
		fill := "none"
		if ok {
			fill = c
			n++
		}
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="88" width="20" height="20" rx="4" fill="` + fill + `" stroke="` + c + `" stroke-width="2"/>`)
	}
	b.WriteString(`<text x="135" y="128" font-family="monospace" font-size="11" fill="#bba98a">` + strconv.Itoa(n) + `/` + strconv.Itoa(len(solved)) + ` trials · graded on-chain</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

// BadgeImage returns a markdown image for the badge (data URI).
func BadgeImage(handle, rank string, solved []bool) string {
	svg := BadgeSVG(handle, rank, solved)
	return "![" + rank + " badge](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func escape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return s
}
