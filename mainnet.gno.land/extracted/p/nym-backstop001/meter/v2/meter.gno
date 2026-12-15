// Package meter renders Backstop's solvency meter and number formatting for
// gnoweb markdown (SPEC §13). Pure: no state, no chain access.
//
// The meter is an inline SVG data image (gnoweb allows data:image/svg+xml).
// Colour is never the only signal: every image carries a text description
// as its alt text, and Describe returns the same sentence for the page body.
package meter

import (
	"encoding/base64"
	"strconv"
	"strings"
)

const (
	ColorHealthy = "#0e9f8e" // blue-green: Holds >= Owes
	ColorAtRisk  = "#e09b12" // amber: between the payout line and 100%
	ColorBelow   = "#e0512b" // orange-red: below the payout line
	// Track, tick and labels must read on gnoweb's light AND dark themes.
	ColorTrack = "#8b96a3" // drawn at low opacity with an outline
	ColorInk   = "#8b96a3"
	ColorMuted = "#8b96a3"

	full = 10000 // bps
)

// Status names the meter state for a backing (bps) and payout line (bps).
func Status(bps, threshold int64) string {
	switch {
	case bps >= full:
		return "fully backed"
	case bps >= threshold:
		return "at risk"
	default:
		return "below the payout line"
	}
}

// Color is the fill colour for a backing and payout line.
func Color(bps, threshold int64) string {
	switch {
	case bps >= full:
		return ColorHealthy
	case bps >= threshold:
		return ColorAtRisk
	default:
		return ColorBelow
	}
}

// Describe is the text alternative of the meter, e.g.
// "62% backed, above the 50% payout line".
func Describe(bps, threshold int64) string {
	line := Pct(threshold) + " payout line"
	switch {
	case bps >= full:
		return Pct(bps) + " backed, fully backed"
	case bps >= threshold:
		return Pct(bps) + " backed, above the " + line
	default:
		return Pct(bps) + " backed, below the " + line
	}
}

// Small is a compact meter for tables and badges.
func Small(bps, threshold int64) string {
	return image(Describe(bps, threshold), smallSVG(bps, threshold))
}

// Large is the headline meter for a vault page, with scale labels.
func Large(bps, threshold int64) string {
	return image(Describe(bps, threshold), largeSVG(bps, threshold))
}

// Bar is a Unicode fallback meter, e.g. "▕██████░░░░▏".
func Bar(bps, threshold int64, cells int) string {
	if cells <= 0 {
		cells = 10
	}
	n := int(clamp(bps) * int64(cells) / full)
	return "▕" + strings.Repeat("█", n) + strings.Repeat("░", cells-n) + "▏"
}

func image(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func clamp(bps int64) int64 {
	if bps < 0 {
		return 0
	}
	if bps > full {
		return full
	}
	return bps
}

// track is the empty-bar style. Below the payout line the whole track turns
// red, so a drained contract (0% fill) still reads as an alarm, not as "empty".
func track(bps, threshold int64) string {
	if bps < threshold {
		return `fill="` + ColorBelow + `" fill-opacity="0.22" stroke="` + ColorBelow + `" stroke-opacity="0.9" stroke-width="1.5"`
	}
	return `fill="` + ColorTrack + `" fill-opacity="0.18" stroke="` + ColorTrack + `" stroke-opacity="0.6"`
}

// Label is the short status tag drawn on the large meter.
func Label(bps, threshold int64) string {
	switch {
	case bps >= full:
		return "FULLY BACKED"
	case bps >= threshold:
		return "AT RISK"
	default:
		return "BELOW PAYOUT LINE"
	}
}

func scale(bps int64, w int) int { return int(clamp(bps) * int64(w) / full) }

func itoa(n int) string { return strconv.Itoa(n) }

func smallSVG(bps, threshold int64) string {
	const w, h = 160, 14
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="160" height="14" viewBox="0 0 160 14">`)
	b.WriteString(`<rect x="1" y="2" width="` + itoa(w-2) + `" height="10" rx="5" ` + track(bps, threshold) + `/>`)
	if fw := scale(bps, w); fw > 0 {
		b.WriteString(`<rect x="0" y="2" width="` + itoa(fw) + `" height="10" rx="5" fill="` + Color(bps, threshold) + `"/>`)
	}
	tx := scale(threshold, w)
	b.WriteString(`<rect x="` + itoa(tx-1) + `" y="0" width="2" height="` + itoa(h) + `" fill="` + ColorInk + `"/>`)
	b.WriteString(`</svg>`)
	return b.String()
}

func largeSVG(bps, threshold int64) string {
	const w, pad = 560, 4
	inner := w - 2*pad
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="560" height="78" viewBox="0 0 560 78" font-family="system-ui,-apple-system,Segoe UI,sans-serif">`)
	b.WriteString(`<rect x="` + itoa(pad) + `" y="24" width="` + itoa(inner) + `" height="26" rx="13" ` + track(bps, threshold) + `/>`)
	if fw := scale(bps, inner); fw > 0 {
		if fw < 26 {
			fw = 26 // keep the rounded cap visible for tiny non-zero values
		}
		b.WriteString(`<rect x="` + itoa(pad) + `" y="24" width="` + itoa(fw) + `" height="26" rx="13" fill="` + Color(bps, threshold) + `"/>`)
	}
	tx := pad + scale(threshold, inner)
	b.WriteString(`<rect x="` + itoa(tx-1) + `" y="18" width="2" height="38" fill="` + ColorInk + `"/>`)
	anchor := "middle"
	b.WriteString(`<text x="` + itoa(tx) + `" y="13" font-size="12" text-anchor="` + anchor + `" fill="` + ColorInk + `">payout line ` + Pct(threshold) + `</text>`)
	// Status tag on the side away from the payout-line label.
	sx, sa := itoa(w-pad), "end"
	if threshold > 6000 {
		sx, sa = itoa(pad), "start"
	}
	b.WriteString(`<text x="` + sx + `" y="13" font-size="12" font-weight="700" text-anchor="` + sa + `" fill="` + Color(bps, threshold) + `">` + Label(bps, threshold) + `</text>`)
	b.WriteString(`<text x="` + itoa(pad) + `" y="70" font-size="11" fill="` + ColorMuted + `">0%</text>`)
	b.WriteString(`<text x="` + itoa(w-pad) + `" y="70" font-size="11" text-anchor="end" fill="` + ColorMuted + `">100%</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

// Pct formats basis points as a whole percentage ("104%"), with one decimal
// below 10% so small non-zero values don't read as 0 ("0.4%").
func Pct(bps int64) string {
	if bps > 0 && bps < 1000 {
		s := strconv.FormatInt(bps/100, 10)
		if d := (bps % 100) / 10; d > 0 {
			s += "." + strconv.FormatInt(d, 10)
		}
		return s + "%"
	}
	return strconv.FormatInt(bps/100, 10) + "%"
}

// PctFine formats basis points with two decimals, trimmed ("61.54%").
func PctFine(bps int64) string {
	s := strconv.FormatInt(bps/100, 10)
	if r := bps % 100; r != 0 {
		c := strconv.FormatInt(r, 10)
		if len(c) == 1 {
			c = "0" + c
		}
		s += "." + strings.TrimRight(c, "0")
	}
	return s + "%"
}

// Gnot formats ugnot as GNOT with up to 2 decimals ("1,240 GNOT", "0.41 GNOT").
func Gnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	cents := (ugnot % 1_000_000) / 10_000
	s := GroupThousands(strconv.FormatInt(whole, 10))
	if cents > 0 {
		c := strconv.FormatInt(cents, 10)
		if len(c) == 1 {
			c = "0" + c
		}
		s += "." + strings.TrimRight(c, "0")
	} else if whole == 0 && ugnot > 0 {
		s = "<0.01"
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// GroupThousands inserts commas into a decimal digit string.
func GroupThousands(s string) string {
	if len(s) <= 3 {
		return s
	}
	var out []string
	for len(s) > 3 {
		out = append([]string{s[len(s)-3:]}, out...)
		s = s[:len(s)-3]
	}
	return s + "," + strings.Join(out, ",")
}
