package conviction

import (
	"strconv"
	"strings"
)

// RenderConvictionSVG produces a deterministic, zero-script, pure-Gno SVG plot
// of a proposal's exponential conviction trajectory C(h) against its 2D
// threshold T(r, kappa) and asymptotic stake ceiling S.
//
// Suitable both for gnoweb data:image/svg+xml;base64 images and direct vm/qeval
// rendering in the Colophon Web Studio.
func RenderConvictionSVG(
	title string,
	p Params,
	nowHeight int64,
	currentC int64,
	currentStake int64,
	threshold int64,
	totalShares int64,
	statusLabel string,
) string {
	const (
		width  = 720
		height = 280
		plotX  = 66
		plotY  = 52
		plotW  = 588
		plotH  = 176
	)

	// Determine horizontal lookahead horizon: 4 half-lives (minimum 12 blocks).
	horizon := p.HalfLifeBlocks * 4
	if horizon < 12 {
		horizon = 12
	}

	// Determine Y-axis ceiling so currentC, stake, and threshold all fit cleanly.
	yMax := currentStake
	if currentC > yMax {
		yMax = currentC
	}
	if threshold > yMax && threshold <= totalShares*2 {
		yMax = threshold
	}
	if yMax < totalShares/4 && totalShares > 0 {
		yMax = totalShares / 4
	}
	if yMax <= 0 {
		yMax = 100
	}
	// Add 12% headroom.
	yMax = yMax + yMax/8
	if yMax <= 0 {
		yMax = 100
	}

	// Sample 24 points along the O(log dh) curve from dh=0..horizon.
	const samples = 24
	var pathB strings.Builder
	var areaB strings.Builder
	for i := 0; i <= samples; i++ {
		dh := (horizon * int64(i)) / samples
		val := ComputeConviction(p, currentC, currentStake, dh)
		px := plotX + (plotW*i)/samples
		py := mapY(val, yMax, plotY, plotH)
		if i == 0 {
			pathB.WriteString("M ")
			areaB.WriteString("M ")
			areaB.WriteString(strconv.Itoa(px))
			areaB.WriteString(" ")
			areaB.WriteString(strconv.Itoa(plotY + plotH))
			areaB.WriteString(" L ")
		} else {
			pathB.WriteString(" L ")
			areaB.WriteString(" L ")
		}
		pt := strconv.Itoa(px) + " " + strconv.Itoa(py)
		pathB.WriteString(pt)
		areaB.WriteString(pt)
	}
	areaB.WriteString(" L ")
	areaB.WriteString(strconv.Itoa(plotX + plotW))
	areaB.WriteString(" ")
	areaB.WriteString(strconv.Itoa(plotY + plotH))
	areaB.WriteString(" Z")

	thY := mapY(threshold, yMax, plotY, plotH)
	stakeY := mapY(currentStake, yMax, plotY, plotH)
	nowY := mapY(currentC, yMax, plotY, plotH)

	etaBlocks, reachable := BlocksToThreshold(p, currentC, currentStake, threshold)
	curveColor := "#141413"
	areaFill := "#E7E4DD"
	if currentC >= threshold && threshold > 0 {
		curveColor = "#166534"
		areaFill = "#DCFCE7"
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 280" width="720" height="280">`)
	b.WriteString(`<rect x="0" y="0" width="720" height="280" rx="6" fill="#FAF8F5" stroke="#D6D3CD" stroke-width="1"/>`)

	// Header & status badge.
	b.WriteString(`<text x="24" y="28" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="13" font-weight="700" fill="#141413">`)
	b.WriteString(escapeXML(title))
	b.WriteString(`</text>`)

	badgeFill := "#F3F2EE"
	badgeText := "#141413"
	if statusLabel == "TIMELOCKED" || statusLabel == "VETOED" {
		badgeFill = "#FEE2E2"
		badgeText = "#991B1B"
	} else if statusLabel == "EXECUTED" || currentC >= threshold {
		badgeFill = "#DCFCE7"
		badgeText = "#166534"
	}
	b.WriteString(`<rect x="576" y="12" width="120" height="22" rx="3" fill="`)
	b.WriteString(badgeFill)
	b.WriteString(`"/>`)
	b.WriteString(`<text x="636" y="27" text-anchor="middle" font-family="ui-monospace, monospace" font-size="10" font-weight="700" fill="`)
	b.WriteString(badgeText)
	b.WriteString(`">`)
	b.WriteString(escapeXML(statusLabel))
	b.WriteString(`</text>`)

	// Plot gridlines.
	b.WriteString(`<rect x="66" y="52" width="588" height="176" fill="#FFFFFF" stroke="#E7E4DD" stroke-width="1"/>`)
	for g := 1; g <= 3; g++ {
		gy := plotY + (plotH*g)/4
		b.WriteString(`<line x1="66" y1="`)
		b.WriteString(strconv.Itoa(gy))
		b.WriteString(`" x2="654" y2="`)
		b.WriteString(strconv.Itoa(gy))
		b.WriteString(`" stroke="#F1EFEA" stroke-width="1"/>`)
	}

	// Area & exponential charging curve.
	b.WriteString(`<path d="`)
	b.WriteString(areaB.String())
	b.WriteString(`" fill="`)
	b.WriteString(areaFill)
	b.WriteString(`" fill-opacity="0.55"/>`)
	b.WriteString(`<path d="`)
	b.WriteString(pathB.String())
	b.WriteString(`" fill="none" stroke="`)
	b.WriteString(curveColor)
	b.WriteString(`" stroke-width="2.2"/>`)

	// Asymptote stake line (dotted slate).
	b.WriteString(`<line x1="66" y1="`)
	b.WriteString(strconv.Itoa(stakeY))
	b.WriteString(`" x2="654" y2="`)
	b.WriteString(strconv.Itoa(stakeY))
	b.WriteString(`" stroke="#78716C" stroke-width="1" stroke-dasharray="3 3"/>`)
	b.WriteString(`<text x="658" y="`)
	b.WriteString(strconv.Itoa(stakeY + 4))
	b.WriteString(`" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">S=`)
	b.WriteString(formatCompact(currentStake))
	b.WriteString(`</text>`)

	// Threshold horizontal line T(r, kappa) in vermilion colophon seal.
	if threshold <= yMax {
		b.WriteString(`<line x1="66" y1="`)
		b.WriteString(strconv.Itoa(thY))
		b.WriteString(`" x2="654" y2="`)
		b.WriteString(strconv.Itoa(thY))
		b.WriteString(`" stroke="#C83E2B" stroke-width="1.6" stroke-dasharray="6 4"/>`)
		b.WriteString(`<text x="658" y="`)
		b.WriteString(strconv.Itoa(thY + 4))
		b.WriteString(`" font-family="ui-monospace, monospace" font-size="9" font-weight="700" fill="#C83E2B">T=`)
		b.WriteString(formatCompact(threshold))
		b.WriteString(`</text>`)
	}

	// Crossing marker if reachable within lookahead horizon.
	if reachable && etaBlocks > 0 && etaBlocks <= horizon {
		cx := plotX + int((int64(plotW)*etaBlocks)/horizon)
		b.WriteString(`<circle cx="`)
		b.WriteString(strconv.Itoa(cx))
		b.WriteString(`" cy="`)
		b.WriteString(strconv.Itoa(thY))
		b.WriteString(`" r="4.5" fill="#C83E2B" stroke="#FFFFFF" stroke-width="1.5"/>`)
	}

	// Current height marker.
	b.WriteString(`<circle cx="66" cy="`)
	b.WriteString(strconv.Itoa(nowY))
	b.WriteString(`" r="4" fill="`)
	b.WriteString(curveColor)
	b.WriteString(`" stroke="#FFFFFF" stroke-width="1.5"/>`)

	// Y-axis ticks.
	b.WriteString(`<text x="60" y="56" text-anchor="end" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">`)
	b.WriteString(formatCompact(yMax))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="60" y="143" text-anchor="end" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">`)
	b.WriteString(formatCompact(yMax / 2))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="60" y="230" text-anchor="end" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">0</text>`)

	// X-axis block labels & telemetry footer.
	b.WriteString(`<text x="66" y="246" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">h=`)
	b.WriteString(strconv.FormatInt(nowHeight, 10))
	b.WriteString(`</text>`)
	b.WriteString(`<text x="360" y="246" text-anchor="middle" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">+`)
	b.WriteString(strconv.FormatInt(horizon/2, 10))
	b.WriteString(` blk (H=`)
	b.WriteString(strconv.FormatInt(p.HalfLifeBlocks, 10))
	b.WriteString(`)</text>`)
	b.WriteString(`<text x="654" y="246" text-anchor="end" font-family="ui-monospace, monospace" font-size="9" fill="#57534E">+`)
	b.WriteString(strconv.FormatInt(horizon, 10))
	b.WriteString(` blk</text>`)

	etaStr := "UNREACHABLE (stake < T)"
	if currentC >= threshold && threshold > 0 {
		etaStr = "THRESHOLD MET"
	} else if reachable {
		etaStr = "ETA +" + strconv.FormatInt(etaBlocks, 10) + " blocks"
	}
	b.WriteString(`<text x="66" y="266" font-family="ui-monospace, monospace" font-size="10" fill="#141413">C(now)=`)
	b.WriteString(formatCompact(currentC))
	b.WriteString(` | Stake=`)
	b.WriteString(formatCompact(currentStake))
	b.WriteString(` | Threshold=`)
	b.WriteString(formatCompact(threshold))
	b.WriteString(` | `)
	b.WriteString(escapeXML(etaStr))
	b.WriteString(`</text>`)

	b.WriteString(`</svg>`)
	return b.String()
}

func mapY(val, yMax int64, plotY, plotH int) int {
	if val <= 0 {
		return plotY + plotH
	}
	if val >= yMax {
		return plotY
	}
	scaled, ok := MulDiv(val, int64(plotH), yMax)
	if !ok {
		return plotY
	}
	return plotY + plotH - int(scaled)
}

func formatCompact(v int64) string {
	if v >= 1_000_000_000 {
		return strconv.FormatInt(v/1_000_000_000, 10) + "G"
	}
	if v >= 1_000_000 {
		return strconv.FormatInt(v/1_000_000, 10) + "M"
	}
	if v >= 10_000 {
		return strconv.FormatInt(v/1_000, 10) + "k"
	}
	return strconv.FormatInt(v, 10)
}

func escapeXML(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}
