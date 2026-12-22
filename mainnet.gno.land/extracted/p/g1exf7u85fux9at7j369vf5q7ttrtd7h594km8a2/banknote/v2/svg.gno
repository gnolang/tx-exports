package banknote

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// escapeXML escapes XML-sensitive characters before inserting text into SVG nodes.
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

// FormatInt formats an integer with comma separators (e.g. 1000000 -> "1,000,000").
func FormatInt(n int64) string {
	neg := n < 0
	s := strconv.FormatInt(n, 10)
	if neg {
		s = s[1:]
	}
	if len(s) <= 3 {
		if neg {
			return "-" + s
		}
		return s
	}
	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	rem := len(s) % 3
	if rem > 0 {
		b.WriteString(s[:rem])
		if len(s) > rem {
			b.WriteByte(',')
		}
	}
	for i := rem; i < len(s); i += 3 {
		if i > rem {
			b.WriteByte(',')
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

// FormatBps formats basis points as a percentage string with one decimal (e.g. 8750 -> "87.5%").
func FormatBps(bps int64) string {
	whole := bps / 100
	tenth := (bps % 100) / 10
	if tenth < 0 {
		tenth = -tenth
	}
	return ufmt.Sprintf("%d.%d%%", whole, tenth)
}

type notePalette struct {
	bg        string
	panel     string
	accent    string
	accentDim string
	ink       string
	muted     string
}

func paletteForMode(m Mode) notePalette {
	switch m {
	case ModeDemurrage:
		return notePalette{
			bg:        "#0c221b",
			panel:     "#123228",
			accent:    "#e4a348",
			accentDim: "#2d6a56",
			ink:       "#f5f2e8",
			muted:     "#a5c4b8",
		}
	case ModeCoFunded:
		return notePalette{
			bg:        "#25111b",
			panel:     "#351927",
			accent:    "#dfb25c",
			accentDim: "#6f344d",
			ink:       "#faf3e8",
			muted:     "#cfa7b7",
		}
	default:
		return notePalette{
			bg:        "#101c2e",
			panel:     "#172942",
			accent:    "#d8ae54",
			accentDim: "#2f4e77",
			ink:       "#f4f6fa",
			muted:     "#9fb5d1",
		}
	}
}

// BuildNoteCanvas constructs the 760x320 Guilloche engraved banknote SVG canvas.
func BuildNoteCanvas(spec Spec, fullDenom string, vaultUgnot, liveSupply, height int64) *svg.Canvas {
	p := paletteForMode(spec.Mode)
	c := svg.NewCanvas(760, 320).WithViewBox(0, 0, 760, 320)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace")

	// Outer banknote sheet and double engraving frame.
	outer := svg.NewRectangle(0, 0, 760, 320, p.bg)
	outer.RX, outer.RY = 14, 14
	c.Append(outer)

	frame1 := svg.NewRectangle(12, 12, 736, 296, "none")
	frame1.RX, frame1.RY = 10, 10
	frame1.Attr.Stroke = p.accent
	frame1.Attr.StrokeWidth = "2"
	c.Append(frame1)

	frame2 := svg.NewRectangle(20, 20, 720, 280, p.panel)
	frame2.RX, frame2.RY = 6, 6
	frame2.Attr.Stroke = p.accentDim
	frame2.Attr.StrokeWidth = "1"
	c.Append(frame2)

	// Subtle Guilloche wave engraving across the central band.
	w1 := svg.NewPath("M28 165 Q120 120 212 165 T396 165 T580 165 T732 165", "none")
	w1.Attr.Stroke = p.accentDim
	w1.Attr.StrokeWidth = "1.2"
	w1.Attr.Opacity = "0.65"
	w2 := svg.NewPath("M28 180 Q120 225 212 180 T396 180 T580 180 T732 180", "none")
	w2.Attr.Stroke = p.accent
	w2.Attr.StrokeWidth = "0.9"
	w2.Attr.Opacity = "0.35"
	w3 := svg.NewPath("M28 195 Q120 150 212 195 T396 195 T580 195 T732 195", "none")
	w3.Attr.Stroke = p.accentDim
	w3.Attr.StrokeWidth = "1"
	w3.Attr.Opacity = "0.5"
	c.Append(w1, w2, w3)

	// Engraved corner medallions (rosettes).
	corners := [][2]int{{38, 38}, {722, 38}, {38, 282}, {722, 282}}
	for _, pt := range corners {
		r1 := svg.NewCircle(pt[0], pt[1], 10, "none")
		r1.Attr.Stroke = p.accent
		r1.Attr.StrokeWidth = "1.2"
		r2 := svg.NewCircle(pt[0], pt[1], 4, p.accent)
		r2.Attr.Opacity = "0.7"
		c.Append(r1, r2)
	}

	// Header row: series issuer mark and mode badge.
	hdr := svg.NewText(58, 54, "MINTMARK NATIVE BANKNOTE", p.accent)
	hdr.Attr.Style = "font-size:12px;font-weight:700;letter-spacing:2px"
	c.Append(hdr)

	modePill := svg.NewRectangle(510, 34, 192, 26, p.bg)
	modePill.RX, modePill.RY = 13, 13
	modePill.Attr.Stroke = p.accent
	modePill.Attr.StrokeWidth = "1"
	c.Append(modePill)

	modeTxt := svg.NewText(526, 51, strings.ToUpper(escapeXML(spec.Mode.Label())), p.ink)
	modeTxt.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(modeTxt)

	// Main title & symbol watermark.
	titleTxt := svg.NewText(58, 96, escapeXML(spec.Title), p.ink)
	titleTxt.Attr.Style = "font-size:26px;font-weight:700"
	c.Append(titleTxt)

	symWatermark := svg.NewText(525, 118, strings.ToUpper(escapeXML(spec.Symbol)), p.accent)
	symWatermark.Attr.Style = "font-size:32px;font-weight:700;letter-spacing:3px"
	symWatermark.Attr.Opacity = "0.28"
	c.Append(symWatermark)

	// Denomination & current quote rate.
	q, err := Quote(spec, 1, height)
	rateLabel := "100.0%"
	statusLabel := "SOLVENT 100%+"
	statusFill := "#1f7a4d"
	if err == nil {
		if q.Expired {
			rateLabel = "EXPIRED"
			statusLabel = "EXPIRED"
			statusFill = "#9a3412"
		} else {
			rateLabel = FormatBps(q.RateBps)
		}
	}
	if err == nil && spec.Mode == ModeDemurrage && spec.IsExpired(height) {
		statusLabel = "FLOOR " + FormatBps(q.RateBps) + " FOREVER"
	}
	required, rerr := RequiredBacking(spec, liveSupply, height)
	if rerr == nil && !spec.IsClosed(height) && vaultUgnot < required {
		statusLabel = "UNDERCOLLATERALIZED"
		statusFill = "#991b1b"
	}

	faceTxt := svg.NewText(58, 138, ufmt.Sprintf("1 %s = %s ugnot backing (live rate %s)", escapeXML(spec.Symbol), FormatInt(spec.BackingPerUnit), rateLabel), p.muted)
	faceTxt.Attr.Style = "font-size:14px"
	c.Append(faceTxt)

	// Right-side solvency badge & optional merchant-only stamp.
	badge := svg.NewRectangle(510, 128, 192, 28, statusFill)
	badge.RX, badge.RY = 6, 6
	c.Append(badge)
	badgeTxt := svg.NewText(526, 146, statusLabel, "#ffffff")
	badgeTxt.Attr.Style = "font-size:12px;font-weight:700"
	c.Append(badgeTxt)

	if spec.MerchantOnly {
		stamp := svg.NewText(514, 174, "MERCHANT-ONLY SETTLEMENT", p.accent)
		stamp.Attr.Style = "font-size:11px;font-weight:700"
		c.Append(stamp)
	}

	// Telemetry strip (3 boxes): Vault, Supply, Expiry/Rule.
	boxes := [][2]string{
		{"ISOLATED VAULT", FormatInt(vaultUgnot) + " ugnot"},
		{"NATIVE SUPPLY", FormatInt(liveSupply) + " / " + FormatInt(spec.MaxSupply)},
		{ruleStatLabel(spec, height), ruleStatValue(spec, height)},
	}
	for i, bx := range boxes {
		x := 58 + i*218
		r := svg.NewRectangle(x, 194, 206, 56, p.bg)
		r.RX, r.RY = 6, 6
		r.Attr.Stroke = p.accentDim
		r.Attr.StrokeWidth = "1"
		c.Append(r)

		lbl := svg.NewText(x+12, 214, bx[0], p.muted)
		lbl.Attr.Style = "font-size:10px;letter-spacing:1px"
		val := svg.NewText(x+12, 236, escapeXML(bx[1]), p.ink)
		val.Attr.Style = "font-size:13px;font-weight:700"
		c.Append(lbl, val)
	}

	// Expiry progress bar (when ExpiryHeight > 0).
	if spec.ExpiryHeight > spec.StartHeight {
		barBg := svg.NewRectangle(58, 260, 644, 8, p.bg)
		barBg.RX, barBg.RY = 4, 4
		c.Append(barBg)

		elapsed := height - spec.StartHeight
		if elapsed < 0 {
			elapsed = 0
		}
		dur := spec.ExpiryHeight - spec.StartHeight
		if elapsed > dur {
			elapsed = dur
		}
		fillW := int(mulDivInt64(644, elapsed, dur))
		if fillW > 0 {
			barFill := svg.NewRectangle(58, 260, fillW, 8, p.accent)
			barFill.RX, barFill.RY = 4, 4
			c.Append(barFill)
		}
	}

	// Native consensus denom footer.
	denomStr := fullDenom
	if len(denomStr) > 74 {
		denomStr = denomStr[:71] + "..."
	}
	foot := svg.NewText(58, 288, "DENOM: "+escapeXML(denomStr), p.muted)
	foot.Attr.Style = "font-size:11px"
	c.Append(foot)

	return c
}

func ruleStatLabel(spec Spec, height int64) string {
	switch spec.Mode {
	case ModeDemurrage:
		return "FLOOR / EXPIRY"
	case ModeCoFunded:
		return "SPONSOR MATCH"
	default:
		if spec.IsExpired(height) {
			return "STATUS"
		}
		return "BLOCKS LEFT"
	}
}

func ruleStatValue(spec Spec, height int64) string {
	switch spec.Mode {
	case ModeDemurrage:
		rem := spec.ExpiryHeight - height
		if rem < 0 {
			rem = 0
		}
		return FormatBps(spec.FloorBps) + " / " + FormatInt(rem) + " blk"
	case ModeCoFunded:
		return FormatBps(spec.MatchBps) + " matched"
	default:
		if spec.IsExpired(height) {
			return "RECLAIMABLE"
		}
		return FormatInt(spec.ExpiryHeight-height) + " blk"
	}
}

// BuildNoteSVG returns the raw SVG markup for a banknote.
func BuildNoteSVG(spec Spec, fullDenom string, vaultUgnot, liveSupply, height int64) string {
	return BuildNoteCanvas(spec, fullDenom, vaultUgnot, liveSupply, height).String()
}

// sanitizeAlt removes Markdown link/image delimiters and line breaks from SVG alt text.
func sanitizeAlt(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '[', ']', '(', ')', '`', '\r', '\n', '<', '>':
			// drop delimiter characters to prevent Markdown breakout
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

// RenderNoteSVG returns a gnoweb-ready markdown image embedding the base64 SVG banknote.
func RenderNoteSVG(spec Spec, fullDenom string, vaultUgnot, liveSupply, height int64) string {
	alt := sanitizeAlt(spec.Symbol) + " banknote"
	return BuildNoteCanvas(spec, fullDenom, vaultUgnot, liveSupply, height).Render(alt)
}

// BuildDecayCurveCanvas renders the holder payout vs. commons accrual curve across blocks.
func BuildDecayCurveCanvas(spec Spec, currentHeight int64) *svg.Canvas {
	c := svg.NewCanvas(720, 240).WithViewBox(0, 0, 720, 240)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace")

	bg := svg.NewRectangle(0, 0, 720, 240, "#0f172a")
	bg.RX, bg.RY = 10, 10
	c.Append(bg)

	title := svg.NewText(24, 30, ufmt.Sprintf("DEMURRAGE CURVE: %s (100%% -> %s FLOOR)", strings.ToUpper(escapeXML(spec.Symbol)), FormatBps(spec.FloorBps)), "#f8fafc")
	title.Attr.Style = "font-size:13px;font-weight:700"
	c.Append(title)

	// Chart plot box: x=[64..684] (width 620), y=[48..188] (height 140).
	const (
		x0, y0 = 64, 48
		w, h   = 620, 140
	)
	plot := svg.NewRectangle(x0, y0, w, h, "#1e293b")
	plot.Attr.Stroke = "#334155"
	plot.Attr.StrokeWidth = "1"
	c.Append(plot)

	// Floor height in y-coordinates (y0 = 100%, y0+h = 0%).
	floorY := y0 + h - int(mulDivInt64(h, spec.FloorBps, BpsScale))

	// Commons Vault area polygon (amber shaded region above holder line).
	commonsPoly := svg.NewPolygon(
		ufmt.Sprintf("%d,%d %d,%d %d,%d", x0, y0, x0+w, y0, x0+w, floorY),
		"#d97706",
	)
	commonsPoly.Attr.Opacity = "0.28"
	c.Append(commonsPoly)

	// Holder payout area polygon (emerald shaded region below holder line).
	holderPoly := svg.NewPolygon(
		ufmt.Sprintf("%d,%d %d,%d %d,%d %d,%d", x0, y0, x0+w, floorY, x0+w, y0+h, x0, y0+h),
		"#10b981",
	)
	holderPoly.Attr.Opacity = "0.22"
	c.Append(holderPoly)

	// Holder redemption value curve line.
	curve := svg.NewPolyline(ufmt.Sprintf("%d,%d %d,%d", x0, y0, x0+w, floorY), "none")
	curve.Attr.Stroke = "#34d399"
	curve.Attr.StrokeWidth = "3"
	c.Append(curve)

	// Current height marker.
	dur := spec.ExpiryHeight - spec.StartHeight
	if dur <= 0 {
		dur = 1
	}
	el := currentHeight - spec.StartHeight
	if el < 0 {
		el = 0
	}
	if el > dur {
		el = dur
	}
	curX := x0 + int(mulDivInt64(w, el, dur))
	q, _ := Quote(spec, 1, currentHeight)
	curRate := q.RateBps
	curY := y0 + h - int(mulDivInt64(h, curRate, BpsScale))

	marker := svg.NewPolyline(ufmt.Sprintf("%d,%d %d,%d", curX, y0, curX, y0+h), "none")
	marker.Attr.Stroke = "#f8fafc"
	marker.Attr.StrokeWidth = "1.5"
	dot := svg.NewCircle(curX, curY, 5, "#fbbf24")
	dot.Attr.Stroke = "#0f172a"
	dot.Attr.StrokeWidth = "1.5"
	c.Append(marker, dot)

	// Axis & legend labels.
	yTop := svg.NewText(14, y0+10, "100%", "#94a3b8")
	yTop.Attr.Style = "font-size:11px"
	yFloor := svg.NewText(14, floorY+4, FormatBps(spec.FloorBps), "#34d399")
	yFloor.Attr.Style = "font-size:11px"
	yBot := svg.NewText(26, y0+h, "0%", "#94a3b8")
	yBot.Attr.Style = "font-size:11px"

	xStart := svg.NewText(x0, 210, "Start #"+FormatInt(spec.StartHeight), "#94a3b8")
	xStart.Attr.Style = "font-size:11px"
	xEnd := svg.NewText(540, 210, "Expiry #"+FormatInt(spec.ExpiryHeight), "#94a3b8")
	xEnd.Attr.Style = "font-size:11px"

	nowLabel := ufmt.Sprintf("Now #%s: Holder %s | Commons %s", FormatInt(currentHeight), FormatBps(curRate), FormatBps(BpsScale-curRate))
	if q.Expired {
		nowLabel = ufmt.Sprintf("Now #%s: EXPIRED (reclaim splits floor/commons)", FormatInt(currentHeight))
	}
	legend := svg.NewText(24, 228, nowLabel, "#fbbf24")
	legend.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(yTop, yFloor, yBot, xStart, xEnd, legend)

	return c
}

// BuildDecayCurveSVG returns the raw SVG markup for the demurrage decay curve.
func BuildDecayCurveSVG(spec Spec, currentHeight int64) string {
	return BuildDecayCurveCanvas(spec, currentHeight).String()
}

// RenderDecayCurveSVG returns a markdown data-URI image of the demurrage curve.
func RenderDecayCurveSVG(spec Spec, currentHeight int64) string {
	return BuildDecayCurveCanvas(spec, currentHeight).Render("Demurrage curve for " + sanitizeAlt(spec.Symbol))
}

// BuildSolvencyBarCanvas renders a consensus reserve bar comparing sub-realm vault
// ugnot (banker GetCoin) against total liabilities (supply backing + commons + match pool).
func BuildSolvencyBarCanvas(symbol string, vaultUgnot, liabilityUgnot, pendingCommons, matchPoolUgnot int64) *svg.Canvas {
	c := svg.NewCanvas(720, 148).WithViewBox(0, 0, 720, 148)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace")

	bg := svg.NewRectangle(0, 0, 720, 148, "#0f172a")
	bg.RX, bg.RY = 10, 10
	c.Append(bg)

	required := liabilityUgnot + pendingCommons + matchPoolUgnot
	status := "SOLVENT (100%+)"
	statusColor := "#10b981"
	if vaultUgnot < required {
		status = "SHORTFALL"
		statusColor = "#ef4444"
	} else if vaultUgnot > required {
		status = ufmt.Sprintf("OVERCOLLATERALIZED (+%s ugnot)", FormatInt(vaultUgnot-required))
	}

	hdr := svg.NewText(24, 30, "CONSENSUS PROOF OF RESERVES: "+strings.ToUpper(escapeXML(symbol)), "#f8fafc")
	hdr.Attr.Style = "font-size:13px;font-weight:700"
	st := svg.NewText(430, 30, status, statusColor)
	st.Attr.Style = "font-size:12px;font-weight:700"
	c.Append(hdr, st)

	maxVal := vaultUgnot
	if required > maxVal {
		maxVal = required
	}
	if maxVal <= 0 {
		maxVal = 1
	}

	const (
		bx = 160
		bw = 532
	)
	// Row 1: Actual Vault balance from ReadonlyBanker.GetCoin(subAddr, "ugnot").
	l1 := svg.NewText(24, 68, "Bank Vault", "#cbd5e1")
	l1.Attr.Style = "font-size:12px"
	bg1 := svg.NewRectangle(bx, 52, bw, 22, "#1e293b")
	bg1.RX, bg1.RY = 4, 4
	wVault := int(mulDivInt64(bw, vaultUgnot, maxVal))
	if vaultUgnot > 0 && wVault < 4 {
		wVault = 4
	}
	bar1 := svg.NewRectangle(bx, 52, wVault, 22, "#10b981")
	bar1.RX, bar1.RY = 4, 4
	t1 := svg.NewText(bx+10, 67, FormatInt(vaultUgnot)+" ugnot", "#ffffff")
	t1.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(l1, bg1, bar1, t1)

	// Row 2: Stacked liabilities (Note Backing + Pending Commons + Match Pool).
	l2 := svg.NewText(24, 104, "Liabilities", "#cbd5e1")
	l2.Attr.Style = "font-size:12px"
	bg2 := svg.NewRectangle(bx, 88, bw, 22, "#1e293b")
	bg2.RX, bg2.RY = 4, 4
	c.Append(l2, bg2)

	curX := bx
	segs := []struct {
		amt   int64
		color string
	}{
		{liabilityUgnot, "#3b82f6"},
		{pendingCommons, "#f59e0b"},
		{matchPoolUgnot, "#a855f7"},
	}
	for _, seg := range segs {
		if seg.amt <= 0 {
			continue
		}
		sw := int(mulDivInt64(bw, seg.amt, maxVal))
		if sw < 3 {
			sw = 3
		}
		if curX+sw > bx+bw {
			sw = bx + bw - curX
		}
		if sw > 0 {
			r := svg.NewRectangle(curX, 88, sw, 22, seg.color)
			c.Append(r)
			curX += sw
		}
	}
	t2 := svg.NewText(bx+10, 103, FormatInt(required)+" ugnot required", "#ffffff")
	t2.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(t2)

	// Legend footer.
	leg := svg.NewText(24, 134, ufmt.Sprintf("Blue: Notes %s | Amber: Commons %s | Purple: Match Pool %s",
		FormatInt(liabilityUgnot), FormatInt(pendingCommons), FormatInt(matchPoolUgnot)), "#94a3b8")
	leg.Attr.Style = "font-size:11px"
	c.Append(leg)

	return c
}

// BuildSolvencyBarSVG returns the raw SVG markup for the consensus solvency bar.
func BuildSolvencyBarSVG(symbol string, vaultUgnot, liabilityUgnot, pendingCommons, matchPoolUgnot int64) string {
	return BuildSolvencyBarCanvas(symbol, vaultUgnot, liabilityUgnot, pendingCommons, matchPoolUgnot).String()
}

// RenderSolvencyBarSVG returns a markdown data-URI image of the consensus solvency bar.
func RenderSolvencyBarSVG(symbol string, vaultUgnot, liabilityUgnot, pendingCommons, matchPoolUgnot int64) string {
	return BuildSolvencyBarCanvas(symbol, vaultUgnot, liabilityUgnot, pendingCommons, matchPoolUgnot).Render("Consensus reserve proof for " + sanitizeAlt(symbol))
}
