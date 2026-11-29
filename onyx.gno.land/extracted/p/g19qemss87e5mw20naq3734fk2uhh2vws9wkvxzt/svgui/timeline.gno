package svgui

import (
	"strconv"
	"strings"
)

// AuditBar represents one forensic execution or governance event on the Ward
// firewall timeline strip.
type AuditBar struct {
	ID        uint64
	Outcome   string // ALLOWED, BLOCKED_RATE_LIMIT, BLOCKED_PER_TX, BLOCKED_SCOPE, BLOCKED_REVOKED, REVOKED, FROZEN, ...
	Action    string
	Amount    int64
	Timestamp int64
}

// RenderAuditStrip builds a compact forensic SVG strip summarizing Allowed vs
// Blocked-Limit vs Blocked-Scope vs Revoked/Frozen activity over the latest
// bounded window of audit events (up to 24 bars).
func RenderAuditStrip(events []AuditBar) string {
	const (
		width  = 640
		height = 128
	)

	var (
		nAllowed      int
		nBlockedLimit int
		nBlockedScope int
		nAdmin        int
	)

	window := events
	if len(window) > 24 {
		window = window[len(window)-24:]
	}

	var maxAmt int64 = 1
	for _, ev := range window {
		if ev.Amount > maxAmt {
			maxAmt = ev.Amount
		}
		switch classifyOutcome(ev.Outcome) {
		case "ALLOWED":
			nAllowed++
		case "LIMIT":
			nBlockedLimit++
		case "SCOPE":
			nBlockedScope++
		default:
			nAdmin++
		}
	}

	var b strings.Builder
	b.Grow(2200)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="640" height="128" viewBox="0 0 640 128" role="img" aria-label="Firewall forensic audit timeline">`)
	b.WriteString(`<rect x="1" y="1" width="638" height="126" rx="12" fill="` + ColorCanvas + `" stroke="` + ColorBorder + `" stroke-width="1.5"/>`)

	// Header + telemetry counters
	b.WriteString(`<text x="16" y="24" font-family="system-ui,-apple-system,sans-serif" font-size="12" font-weight="700" fill="` + ColorText + `">FIREWALL FORENSIC STRIP (LATEST ` + strconv.Itoa(len(window)) + ` EVENTS)</text>`)

	// Counter pills
	writePill(&b, 16, 34, 114, "ALLOWED: "+strconv.Itoa(nAllowed), ColorEmerald, ColorEmeraldBg)
	writePill(&b, 138, 34, 148, "BLK LIMIT: "+strconv.Itoa(nBlockedLimit), ColorAmber, ColorAmberBg)
	writePill(&b, 294, 34, 152, "BLK SCOPE: "+strconv.Itoa(nBlockedScope), ColorRed, ColorRedBg)
	writePill(&b, 454, 34, 168, "GOV / REVOKE: "+strconv.Itoa(nAdmin), ColorCyan, ColorCyanBg)

	// Bar chart area
	b.WriteString(`<rect x="16" y="62" width="608" height="46" rx="6" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)

	if len(window) == 0 {
		b.WriteString(`<text x="320" y="90" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorMuted + `">No forensic events recorded yet.</text>`)
	} else {
		const (
			plotX = 24
			plotW = 592
			plotB = 103
			maxH  = 34
			minH  = 8
		)
		slotW := plotW / len(window)
		if slotW > 26 {
			slotW = 26
		}
		barW := slotW - 4
		if barW < 4 {
			barW = 4
		}

		for i, ev := range window {
			x := plotX + i*slotW
			h := minH
			if ev.Amount > 0 && maxAmt > 0 {
				pct := clampPct(ev.Amount, maxAmt)
				h = minH + int((pct*int64(maxH-minH))/100)
			}
			y := plotB - h
			fill := ColorCyan
			switch classifyOutcome(ev.Outcome) {
			case "ALLOWED":
				fill = ColorEmerald
			case "LIMIT":
				fill = ColorAmber
			case "SCOPE":
				fill = ColorRed
			}
			b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="` + strconv.Itoa(barW) + `" height="` + strconv.Itoa(h) + `" rx="2" fill="` + fill + `"/>`)
		}
	}

	b.WriteString(`<text x="16" y="120" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorSubtle + `">OLDER &lt;--- BAR HEIGHT PROPORTIONAL TO ATTEMPTED UGNOT AMOUNT ---&gt; NEWER</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

func writePill(b *strings.Builder, x, y, w int, label, fg, bg string) {
	b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="` + strconv.Itoa(w) + `" height="20" rx="10" fill="` + bg + `" stroke="` + fg + `" stroke-width="1"/>`)
	b.WriteString(`<text x="` + strconv.Itoa(x+w/2) + `" y="` + strconv.Itoa(y+13) + `" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" font-weight="700" fill="` + fg + `">` + XMLEscape(label) + `</text>`)
}

func classifyOutcome(outcome string) string {
	u := strings.ToUpper(outcome)
	if u == "ALLOWED" {
		return "ALLOWED"
	}
	if u == "BLOCKED_PER_TX" || u == "BLOCKED_RATE_LIMIT" || u == "BLOCKED_ALLOWANCE" || u == "BLOCKED_BALANCE" {
		return "LIMIT"
	}
	if strings.HasPrefix(u, "BLOCKED_") {
		return "SCOPE"
	}
	return "ADMIN"
}
