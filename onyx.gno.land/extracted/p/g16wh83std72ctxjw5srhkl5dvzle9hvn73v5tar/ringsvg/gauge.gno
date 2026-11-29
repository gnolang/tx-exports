package ringsvg

import (
	"strconv"
	"strings"
)

// RenderLiquidityGauge renders a dual Liquidity-Saved radial gauge + stacked
// breakdown bar as a gnoweb-ready Markdown inline base64 SVG image.
func RenderLiquidityGauge(grossIssued, cycleCleared, cashSettled int64) string {
	return MarkdownImage("ClearRing Liquidity Saved Gauge", RenderLiquidityGaugeSVG(grossIssued, cycleCleared, cashSettled))
}

// RenderLiquidityGaugeSVG builds the raw deterministic SVG XML visualizing
// zero-cash cycle clearing efficiency alongside a stacked breakdown bar
// (Cycle-Cleared with 0 Cash vs Cash-Settled vs Open Residual).
func RenderLiquidityGaugeSVG(grossIssued, cycleCleared, cashSettled int64) string {
	const (
		// Radius r=48 => circumference 2*pi*48 ~= 301.59 -> 302 integer units.
		ringCircum = int64(302)
		barWidth   = int64(440)
	)

	if grossIssued < 0 {
		grossIssued = 0
	}
	if cycleCleared < 0 {
		cycleCleared = 0
	}
	if cashSettled < 0 {
		cashSettled = 0
	}

	settledTotal := cycleCleared + cashSettled
	denom := grossIssued
	if settledTotal > denom {
		denom = settledTotal
	}
	openResidual := denom - settledTotal
	if openResidual < 0 {
		openResidual = 0
	}

	clearedBps := safeBps(cycleCleared, denom)
	cashBps := safeBps(cashSettled, denom)
	openBps := int64(0)
	if denom > 0 {
		openBps = 10000 - clearedBps - cashBps
		if openBps < 0 {
			openBps = 0
		}
	}

	ringFill := (clearedBps * ringCircum) / 10000
	clearedW := (clearedBps * barWidth) / 10000
	cashW := (cashBps * barWidth) / 10000
	openW := barWidth - clearedW - cashW
	if denom == 0 {
		openW = 0
	} else if openResidual == 0 {
		openW = 0
	}

	ringColor := ColorEmerald
	if clearedBps == 0 {
		ringColor = ColorSky
	}

	var b strings.Builder
	b.Grow(2400)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="680" height="196" viewBox="0 0 680 196" role="img" aria-label="Liquidity saved gauge">`)
	// Outer card
	b.WriteString(`<rect x="1" y="1" width="678" height="194" rx="14" fill="` + ColorCanvas + `" stroke="` + ColorBorder + `" stroke-width="1.5"/>`)

	// Left radial gauge well
	b.WriteString(`<rect x="16" y="16" width="168" height="164" rx="10" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	b.WriteString(`<circle cx="100" cy="86" r="48" fill="none" stroke="` + ColorBorder + `" stroke-width="10"/>`)
	if ringFill > 0 {
		b.WriteString(`<circle cx="100" cy="86" r="48" fill="none" stroke="` + ringColor + `" stroke-width="10" stroke-linecap="round" stroke-dasharray="` + i64(ringFill) + ` 302" transform="rotate(-90 100 86)"/>`)
	}
	b.WriteString(`<text x="100" y="91" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="21" font-weight="700" fill="` + ColorText + `">` + XMLEscape(FormatBpsPct(clearedBps)) + `</text>`)
	b.WriteString(`<text x="100" y="152" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="10" font-weight="700" fill="` + ColorEmerald + `">LIQUIDITY SAVED</text>`)
	b.WriteString(`<text x="100" y="166" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="9" fill="` + ColorMuted + `">0 ugnot cash needed</text>`)

	// Right panel header
	b.WriteString(`<text x="206" y="38" font-family="system-ui,-apple-system,sans-serif" font-size="15" font-weight="700" fill="` + ColorText + `">Multilateral Obligation Settlement Breakdown</text>`)
	b.WriteString(`<text x="206" y="56" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="11" fill="` + ColorMuted + `">Gross Registered: ` + XMLEscape(FormatUGNOT(denom)) + `</text>`)

	// Stacked horizontal breakdown bar (x=206, y=72, width=440, height=22)
	b.WriteString(`<rect x="206" y="72" width="440" height="22" rx="6" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	curX := int64(206)
	if clearedW > 0 {
		b.WriteString(`<rect x="` + i64(curX) + `" y="73" width="` + i64(clearedW) + `" height="20" rx="4" fill="` + ColorEmerald + `"/>`)
		curX += clearedW
	}
	if cashW > 0 {
		b.WriteString(`<rect x="` + i64(curX) + `" y="73" width="` + i64(cashW) + `" height="20" rx="2" fill="` + ColorViolet + `"/>`)
		curX += cashW
	}
	if openW > 0 {
		b.WriteString(`<rect x="` + i64(curX) + `" y="73" width="` + i64(openW) + `" height="20" rx="4" fill="` + ColorAmber + `" fill-opacity="0.85"/>`)
	}

	// Three metric mini-cards below bar
	// Card 1: Cycle-Cleared (0 Cash)
	b.WriteString(`<rect x="206" y="110" width="138" height="70" rx="8" fill="` + ColorSurface + `" stroke="` + ColorEmerald + `" stroke-width="1"/>`)
	b.WriteString(`<text x="218" y="130" font-family="system-ui,-apple-system,sans-serif" font-size="10" font-weight="700" fill="` + ColorEmerald + `">CYCLE CLEARED</text>`)
	b.WriteString(`<text x="218" y="150" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" fill="` + ColorText + `">` + XMLEscape(FormatUGNOT(cycleCleared)) + `</text>`)
	b.WriteString(`<text x="218" y="168" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">` + XMLEscape(FormatBpsPct(clearedBps)) + ` · 0 cash</text>`)

	// Card 2: Cash-Settled
	b.WriteString(`<rect x="357" y="110" width="138" height="70" rx="8" fill="` + ColorSurface + `" stroke="` + ColorViolet + `" stroke-width="1"/>`)
	b.WriteString(`<text x="369" y="130" font-family="system-ui,-apple-system,sans-serif" font-size="10" font-weight="700" fill="` + ColorViolet + `">CASH SETTLED</text>`)
	b.WriteString(`<text x="369" y="150" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" fill="` + ColorText + `">` + XMLEscape(FormatUGNOT(cashSettled)) + `</text>`)
	b.WriteString(`<text x="369" y="168" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">` + XMLEscape(FormatBpsPct(cashBps)) + ` · ugnot</text>`)

	// Card 3: Open Residual
	b.WriteString(`<rect x="508" y="110" width="138" height="70" rx="8" fill="` + ColorSurface + `" stroke="` + ColorAmber + `" stroke-width="1"/>`)
	b.WriteString(`<text x="520" y="130" font-family="system-ui,-apple-system,sans-serif" font-size="10" font-weight="700" fill="` + ColorAmber + `">OPEN RESIDUAL</text>`)
	b.WriteString(`<text x="520" y="150" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" fill="` + ColorText + `">` + XMLEscape(FormatUGNOT(openResidual)) + `</text>`)
	b.WriteString(`<text x="520" y="168" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="` + ColorMuted + `">` + XMLEscape(FormatBpsPct(openBps)) + ` · open</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}

// RenderAuditStrip renders a compact forensic net-position conservation banner
// as a gnoweb-ready Markdown inline base64 SVG image.
func RenderAuditStrip(rounds int, cyclesCleared int, conserved bool, netDrift int64) string {
	return MarkdownImage("ClearRing Net Conservation Proof", RenderAuditStripSVG(rounds, cyclesCleared, conserved, netDrift))
}

// RenderAuditStripSVG builds the raw deterministic SVG XML for the conservation
// audit strip verifying net_after[v] == net_before[v] across every participant.
func RenderAuditStripSVG(rounds int, cyclesCleared int, conserved bool, netDrift int64) string {
	verified := conserved && netDrift == 0

	accent := ColorEmerald
	badgeBg := ColorEmeraldBg
	statusText := "NET CONSERVATION PROOF: VERIFIED (DRIFT = 0 ugnot)"
	iconGlyph := "✓"
	if !verified {
		accent = ColorRed
		badgeBg = ColorRedBg
		statusText = "NET CONSERVATION PROOF: VIOLATION (DRIFT = " + strconv.FormatInt(netDrift, 10) + " ugnot)"
		iconGlyph = "!"
	}

	var b strings.Builder
	b.Grow(1200)

	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="680" height="72" viewBox="0 0 680 72" role="img" aria-label="Conservation audit strip">`)
	b.WriteString(`<rect x="1" y="1" width="678" height="70" rx="12" fill="` + ColorCanvas + `" stroke="` + accent + `" stroke-width="1.5"/>`)

	// Left status emblem
	b.WriteString(`<circle cx="34" cy="36" r="16" fill="` + badgeBg + `" stroke="` + accent + `" stroke-width="1.5"/>`)
	b.WriteString(`<text x="34" y="42" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="16" font-weight="700" fill="` + accent + `">` + iconGlyph + `</text>`)

	// Proof title & invariant subtitle
	b.WriteString(`<text x="62" y="32" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="12" font-weight="700" fill="` + accent + `">` + XMLEscape(statusText) + `</text>`)
	b.WriteString(`<text x="62" y="51" font-family="system-ui,-apple-system,sans-serif" font-size="11" fill="` + ColorMuted + `">Invariant: net_after[v] == net_before[v] for every member v across all clearing rounds</text>`)

	// Right telemetry pills
	b.WriteString(`<rect x="506" y="16" width="74" height="40" rx="8" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	b.WriteString(`<text x="543" y="33" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="13" font-weight="700" fill="` + ColorText + `">` + strconv.Itoa(rounds) + `</text>`)
	b.WriteString(`<text x="543" y="48" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="9" fill="` + ColorMuted + `">ROUNDS</text>`)

	b.WriteString(`<rect x="590" y="16" width="74" height="40" rx="8" fill="` + ColorSurface + `" stroke="` + ColorBorder + `" stroke-width="1"/>`)
	b.WriteString(`<text x="627" y="33" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="13" font-weight="700" fill="` + ColorEmerald + `">` + strconv.Itoa(cyclesCleared) + `</text>`)
	b.WriteString(`<text x="627" y="48" text-anchor="middle" font-family="system-ui,-apple-system,sans-serif" font-size="9" fill="` + ColorMuted + `">CYCLES</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}
