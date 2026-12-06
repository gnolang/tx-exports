package vaults

import (
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
)

const realmWebPrefix = "/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaults"

// Render implements the gnoweb Markdown UI for Anthesis Copy-Trading Vaults.
//
// Routes:
//   - ""            -> Protocol overview, TVL summary, and vault leaderboard
//   - "vault/<id>"  -> Vault risk guardrails, asset breakdown, equity SVG, and trade log
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 {
			return md.H1("404 — Invalid Vault ID") + md.Link("Back to Anthesis Leaderboard", realmWebPrefix)
		}
		if !vaultsTree.Has(padVaultKey(id)) {
			return md.H1("404 — Vault Not Found") + md.Link("Back to Anthesis Leaderboard", realmWebPrefix)
		}
		return renderVaultDetail(mustGetVault(id))
	}
	return md.H1("404 — Page Not Found") + md.Link("Back to Anthesis Leaderboard", realmWebPrefix)
}

// RenderEquitySVG builds the raw <svg> equity curve for vaultID.
func RenderEquitySVG(vaultID uint64) string {
	return buildEquityCanvas(mustGetVault(vaultID)).String()
}

func renderHome() string {
	var totalTVL int64
	var activeCount uint64
	var vaultCount uint64

	rows := make([]string, 0)
	vaultsTree.Iterate("", "", func(_ string, val any) bool {
		v := val.(*Vault)
		vaultCount++
		totalNAV, _, _, _ := vaultValuation(v)
		totalTVL += totalNAV
		if v.Status == StatusActive {
			activeCount++
		}
		currentPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
		roiBps := vaultmath.ROIBps(v.InitialNAVPerShare, currentPerShare)
		ddBps := vaultmath.DrawdownBps(v.PeakNAVPerShare, currentPerShare)

		link := md.Link(v.Name, ufmt.Sprintf("%s:vault/%d", realmWebPrefix, v.ID))
		row := ufmt.Sprintf(
			"| #%d %s | `%s` (%s) | %s GNOT | %s | %s / %s | %s | %s |",
			v.ID,
			link,
			shortAddr(v.Leader.String()),
			v.Operator.Kind,
			formatFixed6(totalNAV),
			formatSignedBps(roiBps),
			formatBps(ddBps),
			formatBps(v.Risk.MaxDrawdownBps),
			formatBps(v.Risk.PerfFeeBps),
			v.Status,
		)
		rows = append(rows, row)
		return false
	})

	var b strings.Builder
	b.WriteString(md.H1("Anthesis — Non-Custodial Copy-Trading Vaults"))
	b.WriteString(md.Paragraph("Pooled, single-tx atomic copy-trading vaults on Gno.land (`onyx-1`) with per-vault `cur.Sub` treasury isolation, virtual-offset ERC-4626 share protection, High-Water-Mark fees, permissionless on-chain drawdown stop-loss, and Phase 2 Grid-Bot operator readiness."))
	b.WriteString("\n")
	b.WriteString(md.H2("Protocol Overview"))
	b.WriteString("| Metric | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Total Value Locked (TVL)** | **%s GNOT** |\n", formatFixed6(totalTVL)))
	b.WriteString(ufmt.Sprintf("| **Active / Total Vaults** | %d / %d |\n", activeCount, vaultCount))
	b.WriteString(ufmt.Sprintf("| **Executed GnoSwap Trades** | %d |\n", totalTrades))
	b.WriteString(ufmt.Sprintf("| **Realized Performance Fees** | %s GNOT |\n", formatFixed6(totalFees)))
	b.WriteString(ufmt.Sprintf("| **Vault Spender Realm Address** | `%s` |\n\n", realmAddr.String()))

	b.WriteString(md.H2("Vault Leaderboard"))
	if len(rows) == 0 {
		b.WriteString(md.Paragraph("No vaults deployed yet. Leaders can initialize a vault via `CreateVault`."))
	} else {
		b.WriteString("| Vault | Leader (Operator) | TVL | ROI | Drawdown / Max | Perf Fee | Status |\n")
		b.WriteString("| :--- | :--- | ---: | ---: | ---: | ---: | :--- |\n")
		for _, r := range rows {
			b.WriteString(r + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(md.H2("Architecture Highlights"))
	b.WriteString("- **Atomic Execution:** Leaders trade directly through `gnoswap_adapter` → `gno.land/r/gnoswap/router`, giving Leader and Followers identical fill price with zero copy lag.\n")
	b.WriteString("- **Per-Vault Sub-Realm Isolation:** Every vault holds funds inside its dedicated `cur.Sub(\"vault/<id>\")` address.\n")
	b.WriteString("- **Phase 2 Bot Ready:** `SetOperator` lets a Leader delegate trading execution to an autonomous Grid Trading Bot realm without touching custody or share math.\n")
	return b.String()
}

func renderVaultDetail(v *Vault) string {
	totalNAV, baseBal, nativeBal, quoteBal := vaultValuation(v)
	quoteValue := totalNAV - baseBal - nativeBal
	currentPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
	ddBps := vaultmath.DrawdownBps(v.PeakNAVPerShare, currentPerShare)
	roiBps := vaultmath.ROIBps(v.InitialNAVPerShare, currentPerShare)

	var b strings.Builder
	b.WriteString(md.H1(ufmt.Sprintf("Vault #%d — %s [%s]", v.ID, sanitize.InlineText(v.Name), v.Status)))
	b.WriteString(md.Link("← Back to Leaderboard", realmWebPrefix) + "\n\n")

	// Inline SVG equity chart encoded as gnoweb-permitted data:image/svg+xml;base64.
	b.WriteString(md.H2("Equity Curve (NAV per Share)"))
	b.WriteString(buildEquityCanvas(v).Render(ufmt.Sprintf("Vault #%d Equity Curve", v.ID)) + "\n\n")

	b.WriteString(md.H2("Valuation & Holdings"))
	b.WriteString("| Metric | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Total Vault NAV** | **%s GNOT** |\n", formatFixed6(totalNAV)))
	b.WriteString(ufmt.Sprintf("| **NAV / Share** | %s (Peak: %s) |\n", formatFixed6(currentPerShare), formatFixed6(v.PeakNAVPerShare)))
	b.WriteString(ufmt.Sprintf("| **Cumulative ROI** | %s |\n", formatSignedBps(roiBps)))
	b.WriteString(ufmt.Sprintf("| **Current Drawdown** | %s / %s limit |\n", formatBps(ddBps), formatBps(v.Risk.MaxDrawdownBps)))
	b.WriteString(ufmt.Sprintf("| **wugnot Balance** | %s GNOT |\n", formatFixed6(baseBal)))
	b.WriteString(ufmt.Sprintf("| **Native ugnot Reserve** | %s GNOT |\n", formatFixed6(nativeBal)))
	b.WriteString(ufmt.Sprintf("| **GNS Holdings (Live Quote)** | %s GNS (%s GNOT) |\n", formatFixed6(quoteBal), formatFixed6(quoteValue)))
	b.WriteString(ufmt.Sprintf("| **Total Shares / Holders** | %d / %d |\n\n", v.TotalShares, v.Followers.Size()))

	b.WriteString(md.H2("Guardrails & Custody"))
	b.WriteString("| Parameter | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Isolated Treasury (`cur.Sub`)** | `%s` (`%s`) |\n", v.Treasury.String(), v.Subpath))
	b.WriteString(ufmt.Sprintf("| **Leader** | `%s` |\n", v.Leader.String()))
	b.WriteString(ufmt.Sprintf("| **Operator (%s)** | `%s` |\n", v.Operator.Kind, v.Operator.Addr.String()))
	if v.Operator.PkgPath != "" {
		b.WriteString(ufmt.Sprintf("| **Operator Realm** | `%s` |\n", sanitize.InlineText(v.Operator.PkgPath)))
	}
	b.WriteString(ufmt.Sprintf("| **Max Trade Size** | %s of NAV |\n", formatBps(v.Risk.MaxTradeBps)))
	b.WriteString(ufmt.Sprintf("| **Max Slippage** | %s |\n", formatBps(v.Risk.MaxSlippageBps)))
	b.WriteString(ufmt.Sprintf("| **Stop-Loss Drawdown** | %s |\n", formatBps(v.Risk.MaxDrawdownBps)))
	b.WriteString(ufmt.Sprintf("| **HWM Performance Fee** | %s |\n", formatBps(v.Risk.PerfFeeBps)))
	b.WriteString(ufmt.Sprintf("| **Min Leader Skin-in-Game** | %s GNOT |\n\n", formatFixed6(v.Risk.MinLeaderDeposit)))

	b.WriteString(md.H2(ufmt.Sprintf("Executed Trades (%d)", v.TotalTrades)))
	if len(v.Trades) == 0 {
		b.WriteString(md.Paragraph("No swaps executed yet."))
	} else {
		b.WriteString("| # | Height | Direction | Amount In | Amount Out | Min Out | NAV After |\n")
		b.WriteString("| ---: | ---: | :--- | ---: | ---: | ---: | ---: |\n")
		for i := len(v.Trades) - 1; i >= 0; i-- {
			tr := v.Trades[i]
			dir := tokenShortName(tr.TokenIn) + " -> " + tokenShortName(tr.TokenOut)
			b.WriteString(ufmt.Sprintf(
				"| %d | %d | %s | %s | %s | %s | %s GNOT |\n",
				tr.ID, tr.BlockHeight, dir,
				formatFixed6(tr.AmountIn), formatFixed6(tr.AmountOut), formatFixed6(tr.MinOut), formatFixed6(tr.NAVAfter),
			))
		}
		b.WriteString("\n")
	}

	return b.String()
}

func buildEquityCanvas(v *Vault) *svg.Canvas {
	const (
		width  = 640
		height = 240
		padL   = 56
		padR   = 24
		padT   = 32
		padB   = 38
	)
	plotW := width - padL - padR
	plotH := height - padT - padB

	c := svg.NewCanvas(width, height).WithViewBox(0, 0, width, height)
	c.AddStyle(".lbl", "font-family:monospace;font-size:11px")
	c.AddStyle(".title", "font-family:sans-serif;font-size:13px;font-weight:bold")

	// Dark terminal backdrop
	bg := svg.NewRectangle(0, 0, width, height, "#0b1220")
	bg.RX = 10
	bg.RY = 10
	c.Append(bg)

	// Horizontal reference gridlines
	for i := 0; i <= 4; i++ {
		gy := padT + (plotH*i)/4
		grid := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", padL, gy, width-padR, gy), "none")
		grid.Attr.Stroke = "#1e293b"
		grid.Attr.StrokeWidth = "1"
		c.Append(grid)
	}

	pts := v.NAVHistory
	if len(pts) == 0 {
		pts = []*NAVPoint{{NAVPerShare: v.LastNAVPerShare}}
	}

	minVal := pts[0].NAVPerShare
	maxVal := pts[0].NAVPerShare
	for _, p := range pts {
		if p.NAVPerShare < minVal {
			minVal = p.NAVPerShare
		}
		if p.NAVPerShare > maxVal {
			maxVal = p.NAVPerShare
		}
	}
	// Ensure non-degenerate vertical span
	if maxVal == minVal {
		pad := minVal / 10
		if pad < 50_000 {
			pad = 50_000
		}
		minVal -= pad
		maxVal += pad
	} else {
		span := maxVal - minVal
		margin := span / 8
		if margin < 10_000 {
			margin = 10_000
		}
		minVal -= margin
		maxVal += margin
	}
	if minVal < 0 {
		minVal = 0
	}
	span := maxVal - minVal
	if span <= 0 {
		span = 1
	}

	last := pts[len(pts)-1].NAVPerShare
	strokeColor := "#10b981"
	areaColor := "#10b981"
	if v.Status == StatusStoppedDrawdown || last < v.InitialNAVPerShare {
		strokeColor = "#ef4444"
		areaColor = "#ef4444"
	}

	var polyPts strings.Builder
	var areaPts strings.Builder
	n := len(pts)
	xs := make([]int, n)
	ys := make([]int, n)

	for i, p := range pts {
		var x int
		if n == 1 {
			x = padL + plotW/2
		} else {
			x = padL + (plotW*i)/(n-1)
		}
		yOffset := int(vaultmath.MulDivDown(p.NAVPerShare-minVal, int64(plotH), span))
		y := padT + plotH - yOffset
		xs[i] = x
		ys[i] = y
		if i > 0 {
			polyPts.WriteByte(' ')
			areaPts.WriteByte(' ')
		}
		coord := ufmt.Sprintf("%d,%d", x, y)
		polyPts.WriteString(coord)
		areaPts.WriteString(coord)
	}

	if n == 1 {
		// Draw horizontal baseline across chart when only genesis point exists
		x0, x1 := padL, width-padR
		y0 := ys[0]
		polyPts.Reset()
		polyPts.WriteString(ufmt.Sprintf("%d,%d %d,%d", x0, y0, x1, y0))
		areaPts.Reset()
		areaPts.WriteString(ufmt.Sprintf("%d,%d %d,%d %d,%d %d,%d", x0, padT+plotH, x0, y0, x1, y0, x1, padT+plotH))
	} else {
		areaPtsStr := ufmt.Sprintf("%d,%d %s %d,%d", xs[0], padT+plotH, areaPts.String(), xs[n-1], padT+plotH)
		areaPts.Reset()
		areaPts.WriteString(areaPtsStr)
	}

	area := svg.NewPolygon(areaPts.String(), areaColor)
	area.Attr.Opacity = "0.18"
	c.Append(area)

	line := svg.NewPolyline(polyPts.String(), "none")
	line.Attr.Stroke = strokeColor
	line.Attr.StrokeWidth = "3"
	c.Append(line)

	for i := 0; i < n; i++ {
		dot := svg.NewCircle(xs[i], ys[i], 4, strokeColor)
		c.Append(dot)
	}

	title := svg.NewText(padL, 20, ufmt.Sprintf("Vault #%d NAV/Share (%s)", v.ID, v.Status), "#e2e8f0").WithClass("title")
	maxLbl := svg.NewText(6, padT+4, formatFixed3(maxVal), "#94a3b8").WithClass("lbl")
	minLbl := svg.NewText(6, padT+plotH+4, formatFixed3(minVal), "#94a3b8").WithClass("lbl")
	curLbl := svg.NewText(padL, height-12, ufmt.Sprintf("Latest: %s  |  Peak: %s  |  Trades: %d", formatFixed6(last), formatFixed6(v.PeakNAVPerShare), v.TotalTrades), "#cbd5e1").WithClass("lbl")
	c.Append(title, maxLbl, minLbl, curLbl)

	return c
}

func formatFixed6(v int64) string {
	sign := ""
	if v < 0 {
		sign = "-"
		v = -v
	}
	whole := v / 1_000_000
	frac := v % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 6 {
		fracStr = strings.Repeat("0", 6-len(fracStr)) + fracStr
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fracStr
}

func formatFixed3(v int64) string {
	whole := v / 1_000_000
	frac := (v % 1_000_000) / 1_000
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 3 {
		fracStr = strings.Repeat("0", 3-len(fracStr)) + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

func formatBps(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 2 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + "%"
}

func formatSignedBps(bps int64) string {
	if bps > 0 {
		return "+" + formatBps(bps)
	}
	if bps < 0 {
		return "-" + formatBps(-bps)
	}
	return "0.00%"
}

func shortAddr(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func tokenShortName(tokenKey string) string {
	parts := strings.Split(tokenKey, ".")
	if len(parts) > 1 {
		return parts[len(parts)-1]
	}
	return tokenKey
}
