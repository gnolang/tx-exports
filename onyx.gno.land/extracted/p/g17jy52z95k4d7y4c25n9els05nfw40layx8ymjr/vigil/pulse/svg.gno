package pulse

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// RenderRingDataURI generates a compact, deterministic on-chain SVG status ring
// encoded as a base64 data URI suitable for native gnoweb Markdown images.
func RenderRingDataURI(status Status, pct int, subtitle string) string {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}

	accent := "#10B981" // ACTIVE emerald
	bgTint := "#0D241D"
	switch status {
	case StatusSilent:
		accent = "#F59E0B"
		bgTint = "#261B0A"
	case StatusGrace:
		accent = "#EF4444"
		bgTint = "#291013"
	case StatusExecutable:
		accent = "#A855F7"
		bgTint = "#21122E"
	case StatusSettled:
		accent = "#38BDF8"
		bgTint = "#0E212C"
	case StatusCanceled:
		accent = "#64748B"
		bgTint = "#171C24"
	}

	// Circle radius = 36 => circumference ~ 226.
	const circ = 226
	dash := (circ * pct) / 100
	gap := circ - dash

	safeSub := sanitizeSVGText(subtitle)
	if len(safeSub) > 22 {
		safeSub = safeSub[:22]
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="320" height="104" viewBox="0 0 320 104">`)
	b.WriteString(`<rect width="320" height="104" rx="12" fill="#0B0E14" stroke="#1F2937"/>`)
	b.WriteString(`<circle cx="54" cy="52" r="36" fill="`)
	b.WriteString(bgTint)
	b.WriteString(`" stroke="#1F2937" stroke-width="7"/>`)
	b.WriteString(`<circle cx="54" cy="52" r="36" fill="none" stroke="`)
	b.WriteString(accent)
	b.WriteString(`" stroke-width="7" stroke-linecap="round" stroke-dasharray="`)
	b.WriteString(strconv.Itoa(dash))
	b.WriteString(` `)
	b.WriteString(strconv.Itoa(gap))
	b.WriteString(`" transform="rotate(-90 54 52)"/>`)
	b.WriteString(`<text x="54" y="57" text-anchor="middle" fill="#F8FAFC" font-family="monospace" font-size="14" font-weight="bold">`)
	b.WriteString(strconv.Itoa(pct))
	b.WriteString(`%</text>`)
	b.WriteString(`<text x="112" y="42" fill="`)
	b.WriteString(accent)
	b.WriteString(`" font-family="monospace" font-size="15" font-weight="bold">`)
	b.WriteString(status.String())
	b.WriteString(`</text>`)
	b.WriteString(`<text x="112" y="66" fill="#CBD5E1" font-family="monospace" font-size="12">`)
	b.WriteString(safeSub)
	b.WriteString(`</text>`)
	b.WriteString(`<text x="112" y="86" fill="#64748B" font-family="monospace" font-size="10">VIGIL ON-CHAIN HEARTBEAT</text>`)
	b.WriteString(`</svg>`)

	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String()))
}

// FormatDuration renders a human-readable compact duration string from seconds.
func FormatDuration(sec int64) string {
	if sec <= 0 {
		return "0s"
	}
	days := sec / 86400
	rem := sec % 86400
	hours := rem / 3600
	rem = rem % 3600
	mins := rem / 60
	secs := rem % 60

	if days > 0 {
		if hours > 0 {
			return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h"
		}
		return strconv.FormatInt(days, 10) + "d"
	}
	if hours > 0 {
		if mins > 0 {
			return strconv.FormatInt(hours, 10) + "h " + strconv.FormatInt(mins, 10) + "m"
		}
		return strconv.FormatInt(hours, 10) + "h"
	}
	if mins > 0 {
		return strconv.FormatInt(mins, 10) + "m " + strconv.FormatInt(secs, 10) + "s"
	}
	return strconv.FormatInt(secs, 10) + "s"
}

func sanitizeSVGText(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '<', '>', '&', '"', '\'':
			continue
		default:
			if r >= 0x20 && r <= 0x7e {
				b.WriteRune(r)
			}
		}
	}
	return b.String()
}
