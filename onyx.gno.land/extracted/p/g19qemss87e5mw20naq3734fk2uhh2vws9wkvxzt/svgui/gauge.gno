package svgui

import (
	"strconv"
	"strings"
)

// RenderBucketGauge builds an SVG telemetry card visualizing a capability's
// live token-bucket remaining burst (radial arc + linear bar) alongside its
// cumulative lifetime allowance progress and active status pill.
func RenderBucketGauge(label string, remaining, capacity, spentTotal, totalAllowance int64, status string) string {
	const (
		width  = 580
		height = 156
		// Radius r=40 => circumference 2*pi*40 ~= 251.3 -> use 251 for pure integer math.
		ringCircum = 251
		barWidth   = 360
	)

	remPct := clampPct(remaining, capacity)
	spentPct := clampPct(spentTotal, totalAllowance)

	fg, bg := statusColors(status)
	ringFill := (remPct * ringCircum) / 100
	bucketBarFill := (remPct * barWidth) / 100
	allowBarFill := (spentPct * barWidth) / 100

	allowColor := ColorCyan
	if spentPct >= 90 {
		allowColor = ColorRed
	} else if spentPct >= 70 {
		allowColor = ColorAmber
	}

	safeLabel := XMLEscape(Truncate(label, 34))
	safeStatus := XMLEscape(Truncate(strings.ToUpper(status), 16))
	remLabel := XMLEscape(FormatUGNOT(remaining) + " / " + FormatUGNOT(capacity))
	spentLabel := XMLEscape(FormatUGNOT(spentTotal) + " / " + FormatUGNOT(totalAllowance))

	var b strings.Builder
	b.Grow(1800)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="580" height="156" viewBox="0 0 580 156" role="img" aria-label="Token bucket telemetry">`)
	// Outer card
	b.WriteString(`<rect x="1" y="1" width="578" height="154" rx="12" fill="` + ColorCanvas + `" stroke="` + ColorBorder + `" stroke-width="1.5"/>`)
	// Subtle left telemetry well
	b.WriteString(`<rect x="14" y="14" width="144" height="128" rx="10" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)

	// Radial track + filled progress arc (rotated -90deg around center 86,74)
	b.WriteString(`<circle cx="86" cy="70" r="40" fill="none" stroke="` + ColorBorder + `" stroke-width="9"/>`)
	b.WriteString(`<circle cx="86" cy="70" r="40" fill="none" stroke="` + fg + `" stroke-width="9" stroke-linecap="round" stroke-dasharray="` + strconv.FormatInt(ringFill, 10) + ` 251" transform="rotate(-90 86 70)"/>`)
	// Center percentage text
	b.WriteString(`<text x="86" y="75" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="20" font-weight="700" fill="` + ColorText + `">` + strconv.FormatInt(remPct, 10) + `%</text>`)
	b.WriteString(`<text x="86" y="128" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="10" font-weight="600" fill="` + ColorMuted + `">BUCKET READY</text>`)

	// Right panel: Header + Status badge
	b.WriteString(`<text x="178" y="34" font-family="system-ui,-apple-system,sans-serif" font-size="15" font-weight="700" fill="` + ColorText + `">` + safeLabel + `</text>`)
	b.WriteString(`<rect x="466" y="18" width="98" height="22" rx="11" fill="` + bg + `" stroke="` + fg + `" stroke-width="1"/>`)
	b.WriteString(`<text x="515" y="33" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" font-weight="700" fill="` + fg + `">` + safeStatus + `</text>`)

	// Bar 1: Live Token Bucket Burst
	b.WriteString(`<text x="178" y="64" font-family="system-ui,-apple-system,sans-serif" font-size="11" font-weight="600" fill="` + ColorMuted + `">Token Bucket Burst</text>`)
	b.WriteString(`<text x="538" y="64" text-anchor="end" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorText + `">` + remLabel + `</text>`)
	b.WriteString(`<rect x="178" y="72" width="360" height="10" rx="5" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	if bucketBarFill > 0 {
		b.WriteString(`<rect x="178" y="72" width="` + strconv.FormatInt(bucketBarFill, 10) + `" height="10" rx="5" fill="` + fg + `"/>`)
	}

	// Bar 2: Cumulative Lifetime Allowance
	b.WriteString(`<text x="178" y="112" font-family="system-ui,-apple-system,sans-serif" font-size="11" font-weight="600" fill="` + ColorMuted + `">Lifetime Allowance Spent (` + strconv.FormatInt(spentPct, 10) + `%)</text>`)
	b.WriteString(`<text x="538" y="112" text-anchor="end" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorText + `">` + spentLabel + `</text>`)
	b.WriteString(`<rect x="178" y="120" width="360" height="10" rx="5" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	if allowBarFill > 0 {
		b.WriteString(`<rect x="178" y="120" width="` + strconv.FormatInt(allowBarFill, 10) + `" height="10" rx="5" fill="` + allowColor + `"/>`)
	}

	b.WriteString(`</svg>`)
	return b.String()
}
