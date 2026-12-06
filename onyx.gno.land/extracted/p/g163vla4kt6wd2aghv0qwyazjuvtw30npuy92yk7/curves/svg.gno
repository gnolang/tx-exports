package curves

import (
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// RenderCurveSVG renders a dark-themed interactive-style vesting curve chart
// as a gnoweb-safe Markdown Data URI image using gno.land/p/nt/svg/v0.
//
// If canceledAt > 0, the curve freezes at canceledAt and highlights the
// locked vested settlement vs refunded unvested portion.
func RenderCurveSVG(s Schedule, now int64, withdrawn int64, canceledAt int64, title string) string {
	canvas := BuildCurveCanvas(s, now, withdrawn, canceledAt, title)
	return canvas.Render("Hourglass Vesting Curve")
}

// BuildCurveCanvas constructs the underlying *svg.Canvas so callers can inspect
// raw SVG or embed it into larger compositions.
func BuildCurveCanvas(s Schedule, now int64, withdrawn int64, canceledAt int64, title string) *svg.Canvas {
	const (
		W     = 640
		H     = 264
		padL  = 56
		padR  = 24
		padT  = 52
		padB  = 40
		plotW = W - padL - padR // 560
		plotH = H - padT - padB // 172
	)

	c := svg.NewCanvas(W, H).WithViewBox(0, 0, W, H)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,monospace")

	// Card background + border
	bg := svg.NewRectangle(0, 0, W, H, "#0B1120")
	bg.RX, bg.RY = 14, 14
	bg.Attr.Stroke = "#1E293B"
	bg.Attr.StrokeWidth = "1.5"
	c.Append(bg)

	// Plot surface
	plotBg := svg.NewRectangle(padL, padT, plotW, plotH, "#0F172A")
	plotBg.RX, plotBg.RY = 8, 8
	plotBg.Attr.Stroke = "#1E293B"
	plotBg.Attr.StrokeWidth = "1"
	c.Append(plotBg)

	// Horizontal gridlines (0%, 25%, 50%, 75%, 100%)
	for i := 0; i <= 4; i++ {
		y := padT + plotH - (plotH*i)/4
		grid := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", padL, y, padL+plotW, y), "none")
		grid.Attr.Stroke = "#1E293B"
		grid.Attr.StrokeWidth = "1"
		c.Append(grid)

		lbl := svg.NewText(padL-8, y+4, ufmt.Sprintf("%d%%", i*25), "#64748B")
		lbl.Attr.Style = "font-size:10px;text-anchor:end"
		c.Append(lbl)
	}

	// Guard against invalid schedule
	if err := s.Validate(); err != nil {
		msg := svg.NewText(W/2, H/2, "Invalid schedule", "#F87171")
		msg.Attr.Style = "font-size:13px;text-anchor:middle"
		c.Append(msg)
		return c
	}

	duration := s.End - s.Start
	effectiveNow := now
	isCanceled := canceledAt > 0
	if isCanceled {
		effectiveNow = canceledAt
	}
	if effectiveNow < s.Start {
		effectiveNow = s.Start
	}
	if effectiveNow > s.End {
		effectiveNow = s.End
	}

	// Color palette by status
	accent := "#10B981" // emerald (active)
	areaFill := "#10B981"
	statusLabel := "STREAMING"
	if isCanceled {
		accent = "#F59E0B"
		areaFill = "#F59E0B"
		statusLabel = "CANCELED"
	} else if now < s.Start {
		accent = "#38BDF8"
		areaFill = "#38BDF8"
		statusLabel = "SCHEDULED"
	} else if now >= s.End {
		accent = "#38BDF8"
		areaFill = "#38BDF8"
		statusLabel = "COMPLETED"
	} else if s.NormalizedCliff() > s.Start && now < s.NormalizedCliff() {
		accent = "#F59E0B"
		areaFill = "#F59E0B"
		statusLabel = "CLIFF LOCK"
	}

	// Coordinate mappers
	xForTime := func(t int64) int {
		if t <= s.Start {
			return padL
		}
		if t >= s.End {
			return padL + plotW
		}
		return padL + int(mulDiv64(uint64(plotW), uint64(t-s.Start), uint64(duration)))
	}
	yForAmt := func(amt int64) int {
		if amt <= 0 {
			return padT + plotH
		}
		if amt >= s.Total {
			return padT
		}
		return padT + plotH - int(mulDiv64(uint64(plotH), uint64(amt), uint64(s.Total)))
	}

	// Sample full planned schedule curve
	samples := sampleScheduleTimes(s)
	var fullPts []string
	for _, pt := range samples {
		fullPts = append(fullPts, ufmt.Sprintf("%d,%d", xForTime(pt.t), yForAmt(pt.v)))
	}
	fullLine := svg.NewPolyline(strings.Join(fullPts, " "), "none")
	fullLine.Attr.Stroke = "#334155"
	fullLine.Attr.StrokeWidth = "2"
	fullLine.Attr.Style = "stroke-dasharray:5 4"
	c.Append(fullLine)

	// Vested area + active stroke up to effectiveNow
	vestedNow := s.VestedAt(effectiveNow)
	nowX := xForTime(effectiveNow)
	nowY := yForAmt(vestedNow)

	if effectiveNow > s.Start {
		var vestedPts []string
		for _, pt := range samples {
			if pt.t < effectiveNow {
				vestedPts = append(vestedPts, ufmt.Sprintf("%d,%d", xForTime(pt.t), yForAmt(pt.v)))
			}
		}
		// Add exact current point
		vestedPts = append(vestedPts, ufmt.Sprintf("%d,%d", nowX, nowY))

		// Shaded area polygon
		areaPts := make([]string, 0, len(vestedPts)+2)
		areaPts = append(areaPts, ufmt.Sprintf("%d,%d", padL, padT+plotH))
		areaPts = append(areaPts, vestedPts...)
		areaPts = append(areaPts, ufmt.Sprintf("%d,%d", nowX, padT+plotH))
		area := svg.NewPolygon(strings.Join(areaPts, " "), areaFill)
		area.Attr.Opacity = "0.18"
		c.Append(area)

		// Active curve polyline
		activeLine := svg.NewPolyline(strings.Join(vestedPts, " "), "none")
		activeLine.Attr.Stroke = accent
		activeLine.Attr.StrokeWidth = "2.5"
		c.Append(activeLine)
	}

	// Withdrawn horizontal reference line
	if withdrawn > 0 {
		wy := yForAmt(withdrawn)
		wLine := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", padL, wy, nowX, wy), "none")
		wLine.Attr.Stroke = "#A78BFA"
		wLine.Attr.StrokeWidth = "1.5"
		wLine.Attr.Style = "stroke-dasharray:3 3"
		c.Append(wLine)

		wTag := svg.NewText(padL+6, wy-5, "WITHDRAWN", "#C4B5FD")
		wTag.Attr.Style = "font-size:9px;font-weight:bold"
		c.Append(wTag)
	}

	// Cliff vertical dashed marker
	cliff := s.NormalizedCliff()
	if cliff > s.Start && cliff < s.End {
		cx := xForTime(cliff)
		cLine := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", cx, padT, cx, padT+plotH), "none")
		cLine.Attr.Stroke = "#F59E0B"
		cLine.Attr.StrokeWidth = "1.5"
		cLine.Attr.Style = "stroke-dasharray:4 3"
		c.Append(cLine)

		cTag := svg.NewText(cx+4, padT+13, "CLIFF", "#FBBF24")
		cTag.Attr.Style = "font-size:9px;font-weight:bold"
		c.Append(cTag)
	}

	// Current position cursor + halo
	halo := svg.NewCircle(nowX, nowY, 8, accent)
	halo.Attr.Opacity = "0.28"
	c.Append(halo)

	dot := svg.NewCircle(nowX, nowY, 4, accent)
	dot.Attr.Stroke = "#0B1120"
	dot.Attr.StrokeWidth = "1.5"
	c.Append(dot)

	// Header title & curve badge (truncate by runes before XML-escaping)
	cleanTitle := truncateRunes(strings.TrimSpace(title), 34)
	if cleanTitle == "" {
		cleanTitle = "HOURGLASS CURVE"
	}
	safeTitle := xmlEscape(cleanTitle)
	titleEl := svg.NewText(20, 26, safeTitle, "#F8FAFC")
	titleEl.Attr.Style = "font-size:13px;font-weight:bold"
	c.Append(titleEl)

	sub := ufmt.Sprintf("%s  |  %s", strings.ToUpper(ShapeLabel(s.Shape, s.Steps)), statusLabel)
	subEl := svg.NewText(20, 42, xmlEscape(sub), "#94A3B8")
	subEl.Attr.Style = "font-size:10px"
	c.Append(subEl)

	// Right-side vested % summary
	bps := s.ProgressBps(effectiveNow)
	pctStr := FormatBps(bps) + " VESTED"
	pctEl := svg.NewText(W-20, 28, pctStr, accent)
	pctEl.Attr.Style = "font-size:13px;font-weight:bold;text-anchor:end"
	c.Append(pctEl)

	amtStr := ufmt.Sprintf("%s / %s GNOT", FormatGNOT(vestedNow), FormatGNOT(s.Total))
	amtEl := svg.NewText(W-20, 42, amtStr, "#CBD5E1")
	amtEl.Attr.Style = "font-size:10px;text-anchor:end"
	c.Append(amtEl)

	// X-axis footer labels
	startLbl := svg.NewText(padL, H-16, "START", "#64748B")
	startLbl.Attr.Style = "font-size:10px"
	c.Append(startLbl)

	midLbl := svg.NewText(padL+plotW/2, H-16, "DURATION: "+FormatDuration(duration), "#64748B")
	midLbl.Attr.Style = "font-size:10px;text-anchor:middle"
	c.Append(midLbl)

	endLbl := svg.NewText(padL+plotW, H-16, "END (100%)", "#64748B")
	endLbl.Attr.Style = "font-size:10px;text-anchor:end"
	c.Append(endLbl)

	return c
}

type samplePoint struct {
	t int64
	v int64
}

func sampleScheduleTimes(s Schedule) []samplePoint {
	duration := s.End - s.Start
	cliff := s.NormalizedCliff()

	// For stepped curves, emit crisp staircase corners (before & at each step)
	if s.Shape == ShapeStepped {
		steps := s.Steps
		if steps < MinSteps {
			steps = MinSteps
		}
		pts := make([]samplePoint, 0, int(steps*2+4))
		pts = append(pts, samplePoint{t: s.Start, v: 0})
		for k := int64(1); k <= steps; k++ {
			tStep := s.Start + int64(mulDiv64(uint64(duration), uint64(k), uint64(steps)))
			if cliff > s.Start && tStep < cliff {
				continue
			}
			prevV := s.VestedAt(tStep - 1)
			currV := s.VestedAt(tStep)
			if tStep > s.Start {
				pts = append(pts, samplePoint{t: tStep, v: prevV})
			}
			pts = append(pts, samplePoint{t: tStep, v: currV})
		}
		return pts
	}

	const N = 48
	pts := make([]samplePoint, 0, N+4)
	cliffInserted := cliff <= s.Start || cliff >= s.End

	for i := 0; i <= N; i++ {
		t := s.Start + int64(mulDiv64(uint64(duration), uint64(i), uint64(N)))
		if !cliffInserted && t >= cliff {
			// Insert vertical cliff jump
			pts = append(pts, samplePoint{t: cliff, v: 0})
			pts = append(pts, samplePoint{t: cliff, v: s.VestedAt(cliff)})
			cliffInserted = true
			if t == cliff {
				continue
			}
		}
		pts = append(pts, samplePoint{t: t, v: s.VestedAt(t)})
	}
	return pts
}

// FormatBps formats basis points [0, 10000] as "XX.YY%".
func FormatBps(bps int64) string {
	if bps < 0 {
		bps = 0
	}
	whole := bps / 100
	frac := bps % 100
	return ufmt.Sprintf("%d.%s%%", whole, padZero(frac, 2))
}

// FormatGNOT formats a ugnot int64 value as human-readable GNOT with 6 decimals.
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	prefix := ""
	if neg {
		prefix = "-"
	}
	return ufmt.Sprintf("%s%d.%s", prefix, whole, padZero(frac, 6))
}

func padZero(v int64, width int) string {
	s := itoa64(v)
	if len(s) >= width {
		return s
	}
	return strings.Repeat("0", width-len(s)) + s
}

// FormatDuration formats a second count into a concise human string.
func FormatDuration(sec int64) string {
	if sec <= 0 {
		return "0s"
	}
	if sec%86400 == 0 {
		return ufmt.Sprintf("%dd", sec/86400)
	}
	if sec >= 86400 {
		return ufmt.Sprintf("%dd %dh", sec/86400, (sec%86400)/3600)
	}
	if sec%3600 == 0 {
		return ufmt.Sprintf("%dh", sec/3600)
	}
	if sec >= 3600 {
		return ufmt.Sprintf("%dh %dm", sec/3600, (sec%3600)/60)
	}
	if sec%60 == 0 {
		return ufmt.Sprintf("%dm", sec/60)
	}
	if sec >= 60 {
		return ufmt.Sprintf("%dm %ds", sec/60, sec%60)
	}
	return ufmt.Sprintf("%ds", sec)
}

func truncateRunes(s string, max int) string {
	var b strings.Builder
	count := 0
	for _, r := range s {
		// Drop ASCII control chars and Unicode bidi/zero-width formatting chars
		if r < 0x20 || r == 0x7f || (r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
			continue
		}
		if count >= max-3 && len(s) > max {
			// Check if there are more valid runes remaining
			if count >= max {
				return b.String()
			}
		}
		b.WriteRune(r)
		count++
	}
	runes := []rune(b.String())
	if len(runes) > max {
		return string(runes[:max-3]) + "..."
	}
	return string(runes)
}

func xmlEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	return s
}
