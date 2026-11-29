package tavernbounty

import (
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

func renderTavernBannerSVG(openCount, activeCount, completedCount int, lockedUgnot, paidUgnot int64) string {
	c := svg.NewCanvas(760, 148).WithViewBox(0, 0, 760, 148)
	c.AddStyle(".title", "font:700 22px system-ui,sans-serif;letter-spacing:0.5px")
	c.AddStyle(".sub", "font:500 12px system-ui,sans-serif")
	c.AddStyle(".kpi-lbl", "font:600 10px system-ui,sans-serif;letter-spacing:0.8px")
	c.AddStyle(".kpi-val", "font:700 16px monospace")

	bg := svg.NewRectangle(0, 0, 760, 148, "#14121d")
	bg.RX, bg.RY = 14, 14
	bg.Attr.Stroke = "#d4a44a"
	bg.Attr.StrokeWidth = "2"
	c.Append(bg)

	// Left shield emblem
	shield := svg.NewPolygon("42,26 68,36 64,74 42,92 20,74 16,36", "#231d33")
	shield.Attr.Stroke = "#f2c15a"
	shield.Attr.StrokeWidth = "2.2"
	c.Append(shield)
	gem := svg.NewCircle(42, 56, 10, "#f2c15a")
	c.Append(gem)

	c.Append(svg.NewText(86, 48, "TAVERNBOUNTY", "#f6d379").WithClass("title"))
	c.Append(svg.NewText(86, 68, "On-Chain Milestone Quest Escrow & Guild Reputation on Gno.land", "#b9b4cc").WithClass("sub"))

	// 4 telemetry pills
	type pill struct {
		x   int
		lbl string
		val string
		col string
	}
	pills := []pill{
		{24, "OPEN / ACTIVE", ufmt.Sprintf("%d / %d", openCount, activeCount), "#7ee787"},
		{204, "COMPLETED", ufmt.Sprintf("%d quests", completedCount), "#79c0ff"},
		{384, "ESCROW LOCKED", formatGNOT(lockedUgnot), "#f2c15a"},
		{564, "TOTAL PAID OUT", formatGNOT(paidUgnot), "#d2a8ff"},
	}
	for _, p := range pills {
		box := svg.NewRectangle(p.x, 90, 168, 44, "#1e1a2d")
		box.RX, box.RY = 8, 8
		box.Attr.Stroke = "#352e4d"
		box.Attr.StrokeWidth = "1"
		c.Append(box)
		c.Append(svg.NewText(p.x+12, 106, p.lbl, "#8d86a8").WithClass("kpi-lbl"))
		c.Append(svg.NewText(p.x+12, 126, p.val, p.col).WithClass("kpi-val"))
	}

	return c.Render("TavernBounty Live On-Chain Telemetry Banner")
}

func renderProgressBarSVG(paidCount, totalCount int, paidUgnot, totalUgnot int64) string {
	c := svg.NewCanvas(600, 62).WithViewBox(0, 0, 600, 62)
	c.AddStyle(".lbl", "font:600 12px system-ui,sans-serif")
	c.AddStyle(".pct", "font:700 12px monospace")

	bg := svg.NewRectangle(0, 0, 600, 62, "#171422")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#332c4a"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	pct := 0
	if totalCount > 0 {
		pct = (paidCount * 100) / totalCount
	}
	barW := (568 * pct) / 100
	if barW > 0 && barW < 8 {
		barW = 8
	}

	c.Append(svg.NewText(16, 22, ufmt.Sprintf("Milestone Progress: %d / %d Approved (%s / %s)", paidCount, totalCount, formatGNOT(paidUgnot), formatGNOT(totalUgnot)), "#e6e1f4").WithClass("lbl"))
	c.Append(svg.NewText(542, 22, ufmt.Sprintf("%d%%", pct), "#f2c15a").WithClass("pct"))

	track := svg.NewRectangle(16, 34, 568, 14, "#29233d")
	track.RX, track.RY = 7, 7
	c.Append(track)

	if barW > 0 {
		fillCol := "#f2c15a"
		if pct == 100 {
			fillCol = "#56d364"
		}
		fill := svg.NewRectangle(16, 34, barW, 14, fillCol)
		fill.RX, fill.RY = 7, 7
		c.Append(fill)
	}

	return c.Render("Quest Milestone Progress Bar")
}

func renderGuildCrestSVG(addr string, rank GuildRank, xp int64, earnedUgnot int64) string {
	c := svg.NewCanvas(520, 96).WithViewBox(0, 0, 520, 96)
	c.AddStyle(".rk", "font:700 18px system-ui,sans-serif")
	c.AddStyle(".meta", "font:600 12px monospace")

	accent := "#8b949e"
	switch rank {
	case RankJourneyman:
		accent = "#58a6ff"
	case RankMaster:
		accent = "#d2a8ff"
	case RankGrandmaster:
		accent = "#f2c15a"
	}

	bg := svg.NewRectangle(0, 0, 520, 96, "#161321")
	bg.RX, bg.RY = 12, 12
	bg.Attr.Stroke = accent
	bg.Attr.StrokeWidth = "2"
	c.Append(bg)

	badge := svg.NewPolygon("44,18 68,28 64,62 44,78 24,62 20,28", "#241f36")
	badge.Attr.Stroke = accent
	badge.Attr.StrokeWidth = "2"
	c.Append(badge)
	c.Append(svg.NewCircle(44, 46, 9, accent))

	c.Append(svg.NewText(86, 36, ufmt.Sprintf("GUILD RANK: %s", string(rank)), accent).WithClass("rk"))
	c.Append(svg.NewText(86, 58, ufmt.Sprintf("Member: %s", addr), "#d6d1e8").WithClass("meta"))
	c.Append(svg.NewText(86, 78, ufmt.Sprintf("XP: %d  |  Earned: %s", xp, formatGNOT(earnedUgnot)), "#9c94b8").WithClass("meta"))

	return c.Render("On-Chain Guild Rank Crest")
}
