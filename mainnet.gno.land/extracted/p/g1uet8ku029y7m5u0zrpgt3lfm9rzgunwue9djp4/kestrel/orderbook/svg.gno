package orderbook

import (
	"strconv"
	"strings"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/svg/v0"
)

// RenderDepthSVG builds a 100% on-chain dark-mode cumulative orderbook depth chart
// encoded as a gnoweb-ready Markdown SVG data URI.
func RenderDepthSVG(marketName string, bids, asks []Level, midPrice, spreadBps int64) string {
	const (
		width    = 640
		height   = 230
		padLeft  = 44
		padRight = 44
		padTop   = 44
		padBot   = 32
	)
	plotW := width - padLeft - padRight
	plotH := height - padTop - padBot
	centerX := padLeft + plotW/2
	baseY := padTop + plotH

	c := svg.NewCanvas(width, height).WithViewBox(0, 0, width, height)

	// Background card
	bg := svg.NewRectangle(0, 0, width, height, "#0b111e")
	bg.RX = 10
	bg.RY = 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1.5"
	c.Append(bg)

	// Subtle horizontal grid lines
	for i := 0; i <= 3; i++ {
		gy := padTop + (plotH*i)/3
		line := svg.NewPath("M"+strconv.Itoa(padLeft)+" "+strconv.Itoa(gy)+" L"+strconv.Itoa(width-padRight)+" "+strconv.Itoa(gy), "none")
		line.Attr.Stroke = "#1e293b"
		line.Attr.StrokeWidth = "1"
		c.Append(line)
	}

	// Center mid-price axis line
	midLine := svg.NewPath("M"+strconv.Itoa(centerX)+" "+strconv.Itoa(padTop)+" L"+strconv.Itoa(centerX)+" "+strconv.Itoa(baseY), "none")
	midLine.Attr.Stroke = "#334155"
	midLine.Attr.StrokeWidth = "1"
	c.Append(midLine)

	// Header title & telemetry badges
	title := svg.NewText(18, 26, "KESTREL CLOB // "+marketName, "#f8fafc")
	title.Attr.Style = "font-family:monospace;font-size:13px;font-weight:700"
	c.Append(title)

	midStr := "MID " + tickmath.FormatFixed(midPrice, tickmath.PriceScale, 4)
	spreadStr := "SPREAD " + strconv.FormatInt(spreadBps, 10) + " bps"
	meta := svg.NewText(width-230, 26, midStr+"  |  "+spreadStr, "#94a3b8")
	meta.Attr.Style = "font-family:monospace;font-size:11px"
	c.Append(meta)

	// Compute cumulative volumes for bids and asks
	bidCum := make([]int64, len(bids))
	var maxCum int64
	var running int64
	for i, lvl := range bids {
		running += lvl.TotalQty
		bidCum[i] = running
	}
	if running > maxCum {
		maxCum = running
	}

	askCum := make([]int64, len(asks))
	running = 0
	for i, lvl := range asks {
		running += lvl.TotalQty
		askCum[i] = running
	}
	if running > maxCum {
		maxCum = running
	}

	if maxCum == 0 {
		empty := svg.NewText(centerX-88, padTop+plotH/2, "NO RESTING LIQUIDITY", "#64748b")
		empty.Attr.Style = "font-family:monospace;font-size:12px"
		c.Append(empty)
		return c.Render(marketName + " Orderbook Depth")
	}

	halfW := plotW/2 - 6

	// Render Bids (left half, moving outward from centerX -> padLeft)
	if len(bids) > 0 {
		var pts []string
		pts = append(pts, strconv.Itoa(centerX-4)+","+strconv.Itoa(baseY))
		stepX := halfW / len(bids)
		if stepX < 8 {
			stepX = 8
		}
		for i := 0; i < len(bids); i++ {
			x0 := centerX - 4 - i*stepX
			x1 := x0 - stepX
			if x1 < padLeft {
				x1 = padLeft
			}
			barH := int((bidCum[i] * int64(plotH-8)) / maxCum)
			if barH < 2 {
				barH = 2
			}
			y := baseY - barH
			pts = append(pts, strconv.Itoa(x0)+","+strconv.Itoa(y))
			pts = append(pts, strconv.Itoa(x1)+","+strconv.Itoa(y))
		}
		lastX := centerX - 4 - len(bids)*stepX
		if lastX < padLeft {
			lastX = padLeft
		}
		pts = append(pts, strconv.Itoa(lastX)+","+strconv.Itoa(baseY))

		poly := svg.NewPolygon(strings.Join(pts, " "), "#10b981")
		poly.Attr.Opacity = "0.24"
		c.Append(poly)

		// Top stepped stroke
		stroke := svg.NewPolyline(strings.Join(pts[1:len(pts)-1], " "), "none")
		stroke.Attr.Stroke = "#10b981"
		stroke.Attr.StrokeWidth = "2"
		c.Append(stroke)

		// Best bid label
		bbLbl := svg.NewText(padLeft, height-10, "BEST BID "+tickmath.FormatFixed(bids[0].Price, tickmath.PriceScale, 4), "#10b981")
		bbLbl.Attr.Style = "font-family:monospace;font-size:11px"
		c.Append(bbLbl)
	}

	// Render Asks (right half, moving outward from centerX -> width-padRight)
	if len(asks) > 0 {
		var pts []string
		pts = append(pts, strconv.Itoa(centerX+4)+","+strconv.Itoa(baseY))
		stepX := halfW / len(asks)
		if stepX < 8 {
			stepX = 8
		}
		for i := 0; i < len(asks); i++ {
			x0 := centerX + 4 + i*stepX
			x1 := x0 + stepX
			if x1 > width-padRight {
				x1 = width - padRight
			}
			barH := int((askCum[i] * int64(plotH-8)) / maxCum)
			if barH < 2 {
				barH = 2
			}
			y := baseY - barH
			pts = append(pts, strconv.Itoa(x0)+","+strconv.Itoa(y))
			pts = append(pts, strconv.Itoa(x1)+","+strconv.Itoa(y))
		}
		lastX := centerX + 4 + len(asks)*stepX
		if lastX > width-padRight {
			lastX = width - padRight
		}
		pts = append(pts, strconv.Itoa(lastX)+","+strconv.Itoa(baseY))

		poly := svg.NewPolygon(strings.Join(pts, " "), "#f43f5e")
		poly.Attr.Opacity = "0.24"
		c.Append(poly)

		stroke := svg.NewPolyline(strings.Join(pts[1:len(pts)-1], " "), "none")
		stroke.Attr.Stroke = "#f43f5e"
		stroke.Attr.StrokeWidth = "2"
		c.Append(stroke)

		// Best ask label
		baLbl := svg.NewText(width-padRight-135, height-10, "BEST ASK "+tickmath.FormatFixed(asks[0].Price, tickmath.PriceScale, 4), "#f43f5e")
		baLbl.Attr.Style = "font-family:monospace;font-size:11px"
		c.Append(baLbl)
	}

	return c.Render(marketName + " Orderbook Depth")
}
