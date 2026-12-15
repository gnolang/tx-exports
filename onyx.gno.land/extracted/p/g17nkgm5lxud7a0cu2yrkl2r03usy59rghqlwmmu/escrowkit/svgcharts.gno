package escrowkit

import (
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// RenderTVLBreakdownSVG renders a compact on-chain capital ledger SVG chart
// suitable for direct embedding in GnoWeb Markdown via data:image/svg+xml.
func RenderTVLBreakdownSVG(escrowed, released, refunded int64, openCnt, activeCnt, completedCnt int) string {
	c := svg.NewCanvas(680, 152).WithViewBox(0, 0, 680, 152)
	c.AddStyle("text", "font-family:ui-sans-serif,system-ui,-apple-system,sans-serif")

	// Card background
	bg := svg.NewRectangle(0, 0, 680, 152, "#FAF8F4")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#DDD5C7"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	// Header
	hdr := svg.NewText(20, 28, "HEARTHESCROW ON-CHAIN CAPITAL LEDGER", "#5B4A3A")
	hdr.Attr.Style = "font-size:11px;font-weight:700;letter-spacing:0.8px"
	c.Append(hdr)

	meta := svg.NewText(430, 28, ufmt.Sprintf("Quests: %d Open | %d Active | %d Completed", openCnt, activeCnt, completedCnt), "#6F6255")
	meta.Attr.Style = "font-size:11px;font-weight:600"
	c.Append(meta)

	total := escrowed + released + refunded
	barMaxW := 410

	type row struct {
		label string
		val   int64
		color string
		y     int
	}
	rows := []row{
		{"Escrowed TVL", escrowed, "#B45309", 48},
		{"Released Paid", released, "#15803D", 82},
		{"Refunded", refunded, "#64748B", 116},
	}

	for _, r := range rows {
		lbl := svg.NewText(20, r.y+15, r.label, "#292524")
		lbl.Attr.Style = "font-size:12px;font-weight:600"
		c.Append(lbl)

		track := svg.NewRectangle(130, r.y, barMaxW, 20, "#EFEAE1")
		track.RX, track.RY = 4, 4
		c.Append(track)

		w := 0
		if total > 0 && r.val > 0 {
			w = int((r.val * int64(barMaxW)) / total)
			if w < 6 {
				w = 6
			}
			if w > barMaxW {
				w = barMaxW
			}
		}
		if w > 0 {
			bar := svg.NewRectangle(130, r.y, w, 20, r.color)
			bar.RX, bar.RY = 4, 4
			c.Append(bar)
		}

		valTxt := svg.NewText(552, r.y+15, EscapeXML(FormatGNOT(r.val)), "#1C1917")
		valTxt.Attr.Style = "font-size:12px;font-weight:700"
		c.Append(valTxt)
	}

	return c.Render("HearthEscrow Capital Ledger")
}

// RenderMilestoneTimelineSVG renders an on-chain milestone progression graphic
// for a single quest detail view in GnoWeb.
func RenderMilestoneTimelineSVG(questTitle string, amounts []int64, statuses []string) string {
	n := len(statuses)
	if n == 0 {
		n = 1
	}
	c := svg.NewCanvas(680, 128).WithViewBox(0, 0, 680, 128)
	c.AddStyle("text", "font-family:ui-sans-serif,system-ui,-apple-system,sans-serif")

	bg := svg.NewRectangle(0, 0, 680, 128, "#FAF8F4")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#DDD5C7"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	title := CleanText(questTitle, 52)
	hdr := svg.NewText(20, 26, EscapeXML("MILESTONE ESCROW TIMELINE — "+title), "#5B4A3A")
	hdr.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(hdr)

	paidCount := 0
	for _, st := range statuses {
		if st == "Paid" || st == "Resolved" {
			paidCount++
		}
	}
	pct := (paidCount * 100) / n
	pctTxt := svg.NewText(590, 26, ufmt.Sprintf("%d%% Settled", pct), "#15803D")
	pctTxt.Attr.Style = "font-size:11px;font-weight:700"
	c.Append(pctTxt)

	// Connector line
	line := svg.NewRectangle(48, 61, 584, 4, "#E4DDD1")
	line.RX, line.RY = 2, 2
	c.Append(line)

	stepW := 584
	if len(statuses) > 1 {
		stepW = 584 / (len(statuses) - 1)
	}

	for i, st := range statuses {
		cx := 48
		if len(statuses) == 1 {
			cx = 340
		} else {
			cx = 48 + i*stepW
		}
		fill := "#A8A29E" // Pending
		switch st {
		case "Submitted":
			fill = "#D97706"
		case "Paid", "Resolved":
			fill = "#15803D"
		case "Disputed":
			fill = "#DC2626"
		case "Refunded":
			fill = "#64748B"
		}

		node := svg.NewCircle(cx, 63, 14, fill)
		node.Attr.Stroke = "#FAF8F4"
		node.Attr.StrokeWidth = "3"
		c.Append(node)

		num := svg.NewText(cx-4, 67, ufmt.Sprintf("%d", i+1), "#FFFFFF")
		num.Attr.Style = "font-size:11px;font-weight:700"
		c.Append(num)

		stLabel := svg.NewText(cx-24, 96, EscapeXML(st), "#292524")
		stLabel.Attr.Style = "font-size:10px;font-weight:600"
		c.Append(stLabel)

		if i < len(amounts) {
			amtLabel := svg.NewText(cx-28, 112, EscapeXML(FormatGNOT(amounts[i])), "#6F6255")
			amtLabel.Attr.Style = "font-size:9px"
			c.Append(amtLabel)
		}
	}

	return c.Render("Quest Milestone Timeline")
}

// RenderGuildCrestSVG renders a soulbound on-chain Builder Guild Passport card.
func RenderGuildCrestSVG(addr string, rank string, xp int64, milestones int, quests int, earnedUgnot int64) string {
	c := svg.NewCanvas(680, 120).WithViewBox(0, 0, 680, 120)
	c.AddStyle("text", "font-family:ui-sans-serif,system-ui,-apple-system,sans-serif")

	bg := svg.NewRectangle(0, 0, 680, 120, "#1C1917")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#B45309"
	bg.Attr.StrokeWidth = "1.5"
	c.Append(bg)

	// Geometric guild crest shield
	shield := svg.NewPolygon("36,24 68,24 76,58 52,92 28,58", "#B45309")
	shield.Attr.Stroke = "#FDE68A"
	shield.Attr.StrokeWidth = "1.5"
	c.Append(shield)

	inner := svg.NewPolygon("44,34 60,34 65,56 52,78 39,56", "#1C1917")
	c.Append(inner)

	rankTxt := svg.NewText(96, 40, EscapeXML("GUILD PASSPORT — "+rank), "#FDE68A")
	rankTxt.Attr.Style = "font-size:14px;font-weight:700;letter-spacing:0.6px"
	c.Append(rankTxt)

	addrTxt := svg.NewText(96, 62, EscapeXML(addr), "#D6D3D1")
	addrTxt.Attr.Style = "font-size:11px;font-family:ui-monospace,monospace"
	c.Append(addrTxt)

	stats := ufmt.Sprintf("XP: %d   |   Milestones Shipped: %d   |   Quests Completed: %d   |   Earned: %s",
		xp, milestones, quests, FormatGNOT(earnedUgnot))
	statTxt := svg.NewText(96, 92, EscapeXML(stats), "#FAF8F4")
	statTxt.Attr.Style = "font-size:11px;font-weight:600"
	c.Append(statTxt)

	return c.Render("Builder Guild Passport")
}

// RenderSolvencyBadgeSVG renders a live on-chain vault conservation verification seal.
func RenderSolvencyBadgeSVG(vaultUgnot int64, accountedEscrow int64) string {
	solvent := vaultUgnot >= accountedEscrow
	bgCol := "#F0FDF4"
	strokeCol := "#15803D"
	title := "SOLVENCY INVARIANT VERIFIED: 100% BACKED"
	if !solvent {
		bgCol = "#FEF2F2"
		strokeCol = "#DC2626"
		title = "SOLVENCY ALERT: ACCOUNTING MISMATCH"
	}

	c := svg.NewCanvas(680, 76).WithViewBox(0, 0, 680, 76)
	c.AddStyle("text", "font-family:ui-sans-serif,system-ui,-apple-system,sans-serif")

	bg := svg.NewRectangle(0, 0, 680, 76, bgCol)
	bg.RX, bg.RY = 8, 8
	bg.Attr.Stroke = strokeCol
	bg.Attr.StrokeWidth = "1.5"
	c.Append(bg)

	dot := svg.NewCircle(28, 38, 8, strokeCol)
	c.Append(dot)

	t1 := svg.NewText(48, 33, title, strokeCol)
	t1.Attr.Style = "font-size:12px;font-weight:700"
	c.Append(t1)

	detail := ufmt.Sprintf("On-Chain Vault Balance: %s  >=  Accounted Active Escrow: %s (Surplus: %s)",
		FormatGNOT(vaultUgnot), FormatGNOT(accountedEscrow), FormatGNOT(vaultUgnot-accountedEscrow))
	t2 := svg.NewText(48, 55, EscapeXML(detail), "#292524")
	t2.Attr.Style = "font-size:11px;font-weight:500"
	c.Append(t2)

	return c.Render("HearthEscrow Solvency Seal")
}
