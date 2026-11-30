package pixelpub

import (
	"strconv"
	"strings"
)

const zoneSize = 8 // zoom views show 8x8 pixels; the canvas has 4x4 zones

// svgFill holds the palette colors, URL-encoded ("%23" is "#").
var svgFill = []string{"%23FFFFFF", "%231F1A17", "%23E5484D", "%23F76B15", "%23FFC53D", "%2330A46C", "%230090FF", "%238E4EC6", "%238D5A3B"}
var colorEmojis = []string{"⬜", "⬛", "🟥", "🟧", "🟨", "🟩", "🟦", "🟪", "🟫"}
var colorNames = []string{"white", "black", "red", "orange", "yellow", "green", "blue", "purple", "brown"}

// ColorEmoji returns the emoji used for a palette color.
func ColorEmoji(c int) string {
	if c < 0 || c >= NumColors {
		return "❔"
	}
	return colorEmojis[c]
}

// Render is the gnoweb interface of PixelPub.
//
// Pages: "" (home), "zoom/X/Y", "pixel/X/Y", "painter/ADDRESS",
// "leaderboard", "seasons", "season/N".
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "zoom":
		if len(parts) == 3 {
			qx, err1 := strconv.Atoi(parts[1])
			qy, err2 := strconv.Atoi(parts[2])
			if err1 == nil && err2 == nil && qx >= 0 && qx < Width/zoneSize && qy >= 0 && qy < Height/zoneSize {
				return renderZoom(qx, qy)
			}
		}
	case "pixel":
		if len(parts) == 3 {
			x, err1 := strconv.Atoi(parts[1])
			y, err2 := strconv.Atoi(parts[2])
			if err1 == nil && err2 == nil && validPixel(x, y, 0) == nil {
				return renderPixel(x, y)
			}
		}
	case "painter":
		if len(parts) == 2 {
			return renderPainter(parts[1])
		}
	case "leaderboard":
		return renderLeaderboard()
	case "seasons":
		return renderSeasons()
	case "season":
		if len(parts) == 2 {
			n, err := strconv.Atoi(parts[1])
			if err == nil && n >= 1 && n <= len(archive) {
				return renderSeason(n)
			}
		}
	}
	return renderNotFound(path)
}

func renderHome() string {
	out := []string{
		"# 🍺 PixelPub",
		"**A living pixel mural on Gno.land, painted one transaction at a time.** Every pixel below is stored in this realm and remembers who painted it. Grab a brush, claim your corner of the wall, and raise a toast at the bar.",
		"> **🗓️ Season " + itoa(seasonNumber) + ":** " + seasonTheme,
		"🎨 **" + itoa(seasonPaints) + "** strokes this season · 🖌️ **" + itoa(totalPaints) + "** all-time · 🧑‍🎨 **" + itoa(countPainters()) + "** painters · 🍻 **" + itoa(totalToasts) + "** toasts",
		svgImage(canvasString(), 512, "PixelPub mural, season "+itoa(seasonNumber)),
		paletteLine(),
		"## 🖌️ Paint",
		"Pick a zone to zoom in and click any pixel for a pre-filled form, or use the form below. Colors are numbered 0-8 (see the palette above).",
		paintForm("", ""),
		"Paint up to 64 pixels in one go with " + link("PaintMany", helpLink("PaintMany")) + " using `x,y,color;x,y,color` (example: `0,0,2;1,0,2;2,0,4`).",
		"## 🔍 Zoom into a zone",
		zoneTable(),
		"<gno-columns>\n## 🏆 Top painters\n" + leaderboardTable(10) + "\n\n" + link("Full leaderboard →", realmLink+":leaderboard") +
			"\n<gno-columns-sep />\n## 🍻 The bar\n" + toastList(6) + "\n\n" + toastForm() + "\n</gno-columns>",
		"## 📜 Live feed",
		feedList(10),
		"## 📚 Past seasons",
		seasonsSummary(),
		"---",
		"🏷️ " + link("Pick a nickname", helpLink("SetName")) + " · 🔌 **For builders:** any realm can import PixelPub and read `CanvasData()`, `PixelInfo(x, y)`, `LeaderData(n)`, `FeedData(n)`. " + link("All functions", realmLink+"$help"),
	}
	return strings.Join(out, "\n\n")
}

func renderZoom(qx, qy int) string {
	x0 := qx * zoneSize
	y0 := qy * zoneSize
	out := []string{
		"# 🔍 Zone " + itoa(qx) + "," + itoa(qy),
		link("← Back to the full mural", realmLink),
		"Pixels x " + itoa(x0) + "-" + itoa(x0+zoneSize-1) + ", y " + itoa(y0) + "-" + itoa(y0+zoneSize-1) + ". Click a pixel to see who painted it and paint over it.",
	}
	header := "| y \\ x |"
	sep := "|:---:|"
	for x := x0; x < x0+zoneSize; x++ {
		header += " " + itoa(x) + " |"
		sep += ":---:|"
	}
	lines := []string{header, sep}
	for y := y0; y < y0+zoneSize; y++ {
		line := "| **" + itoa(y) + "** |"
		for x := x0; x < x0+zoneSize; x++ {
			line += " " + link(colorEmojis[rows[y].Colors[x]], realmLink+":pixel/"+itoa(x)+"/"+itoa(y)) + " |"
		}
		lines = append(lines, line)
	}
	out = append(out, strings.Join(lines, "\n"))
	out = append(out, paletteLine())

	nav := []string{}
	if qx > 0 {
		nav = append(nav, link("⬅️ West", realmLink+":zoom/"+itoa(qx-1)+"/"+itoa(qy)))
	}
	if qy > 0 {
		nav = append(nav, link("⬆️ North", realmLink+":zoom/"+itoa(qx)+"/"+itoa(qy-1)))
	}
	if qy < Height/zoneSize-1 {
		nav = append(nav, link("⬇️ South", realmLink+":zoom/"+itoa(qx)+"/"+itoa(qy+1)))
	}
	if qx < Width/zoneSize-1 {
		nav = append(nav, link("➡️ East", realmLink+":zoom/"+itoa(qx+1)+"/"+itoa(qy)))
	}
	out = append(out, strings.Join(nav, " · "))
	return strings.Join(out, "\n\n")
}

func renderPixel(x, y int) string {
	row := rows[y]
	c := row.Colors[x]
	owner := "nobody yet"
	if row.Owners[x] != "" {
		owner = painterLink(row.Owners[x])
	}
	qx := x / zoneSize
	qy := y / zoneSize
	out := []string{
		"# " + colorEmojis[c] + " Pixel (" + itoa(x) + ", " + itoa(y) + ")",
		link("← Back to zone "+itoa(qx)+","+itoa(qy), realmLink+":zoom/"+itoa(qx)+"/"+itoa(qy)) + " · " + link("Full mural", realmLink),
		"- **Color:** " + colorEmojis[c] + " " + colorNames[c] + " (" + itoa(c) + ")\n- **Painted by:** " + owner + "\n- **Times painted this season:** " + itoa(row.Counts[x]),
		"## 🖌️ Paint over it",
		paletteLine(),
		paintForm(itoa(x), itoa(y)),
	}
	return strings.Join(out, "\n\n")
}

func renderPainter(addr string) string {
	p, ok := painters[addr]
	if !ok {
		return "# 🧑‍🎨 Painter\n\n`" + sanitize(addr, 60) + "` has not visited the pub yet.\n\n" + link("← Back to the mural", realmLink)
	}
	title := shortAddr(p.Addr)
	if p.Name != "" {
		title = "@" + p.Name
	}
	share := p.Owned * 1000 / (Width * Height)
	rank := "-"
	if r := rankOf(addr); r > 0 {
		rank = "#" + itoa(r)
	}
	out := []string{
		"# 🧑‍🎨 " + title,
		link("← Back to the mural", realmLink),
		"`" + p.Addr + "`",
		"| Rank | Pixels on canvas | Wall share | Strokes this season | Strokes all-time | Toasts | Crowns |\n|:---:|:---:|:---:|:---:|:---:|:---:|:---:|\n| " +
			rank + " | " + itoa(p.Owned) + " | " + itoa(share/10) + "." + itoa(share%10) + "% | " + itoa(p.SeasonPaints) + " | " + itoa(p.Total) + " | " + itoa(p.Toasts) + " | " + itoa(p.Crowns) + " |",
		"## 🏅 Badges",
	}
	lines := []string{}
	for _, b := range badgesFor(p) {
		mark := "🔒"
		if b.Earned {
			mark = "✅"
		}
		lines = append(lines, "- "+mark+" "+b.Icon+" **"+b.Name+"**: "+b.Desc)
	}
	out = append(out, strings.Join(lines, "\n"))
	return strings.Join(out, "\n\n")
}

func renderLeaderboard() string {
	return strings.Join([]string{
		"# 🏆 Leaderboard: Season " + itoa(seasonNumber),
		link("← Back to the mural", realmLink),
		"Ranked by pixels currently on the canvas, then strokes this season.",
		leaderboardTable(50),
	}, "\n\n")
}

func renderSeasons() string {
	out := []string{"# 📚 Past seasons", link("← Back to the mural", realmLink)}
	if len(archive) == 0 {
		out = append(out, "Season 1 is still being painted. When the admin closes it, the finished mural is archived here forever.")
		return strings.Join(out, "\n\n")
	}
	for i := len(archive) - 1; i >= 0; i-- {
		s := archive[i]
		out = append(out, "## "+link("Season "+itoa(s.Number)+": "+s.Theme, realmLink+":season/"+itoa(s.Number))+"\n\n"+
			svgImage(s.Canvas, 192, "Season "+itoa(s.Number))+"\n\n"+seasonLine(s))
	}
	return strings.Join(out, "\n\n")
}

func renderSeason(n int) string {
	s := archive[n-1]
	return strings.Join([]string{
		"# 📚 Season " + itoa(s.Number) + ": " + s.Theme,
		link("← All seasons", realmLink+":seasons") + " · " + link("Current mural", realmLink),
		svgImage(s.Canvas, 512, "Season "+itoa(s.Number)),
		seasonLine(s),
	}, "\n\n")
}

func renderNotFound(path string) string {
	return "# 404\n\nNo page at `" + sanitize(path, 60) + "`.\n\n" + link("← Back to the mural", realmLink)
}

// svgImage turns a canvas string into an inline SVG picture. Runs of the
// same color in a row are merged into one rectangle to keep it small. The
// SVG is URL-encoded by hand (%3C = "<", %3E = ">", %20 = " ", %23 = "#"),
// which costs far less gas than base64-encoding it in the VM.
func svgImage(canvas string, size int, alt string) string {
	parts := []string{
		"data:image/svg+xml;utf8,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='" + itoa(size) + "'%20height='" + itoa(size) +
			"'%20viewBox='0%200%20" + itoa(Width) + "%20" + itoa(Height) + "'%20shape-rendering='crispEdges'%3E",
		"%3Crect%20width='" + itoa(Width) + "'%20height='" + itoa(Height) + "'%20fill='" + svgFill[0] + "'/%3E",
	}
	for y := 0; y < Height; y++ {
		x := 0
		for x < Width {
			c := canvasColor(canvas, y*Width+x)
			start := x
			for x < Width && canvasColor(canvas, y*Width+x) == c {
				x++
			}
			if c != 0 {
				parts = append(parts, "%3Crect%20x='"+itoa(start)+"'%20y='"+itoa(y)+"'%20width='"+itoa(x-start)+"'%20height='1'%20fill='"+svgFill[c]+"'/%3E")
			}
		}
	}
	parts = append(parts, "%3C/svg%3E")
	return "![" + alt + "](" + strings.Join(parts, "") + ")"
}

func canvasColor(canvas string, i int) int {
	if i < 0 || i >= len(canvas) {
		return 0
	}
	c := int(canvas[i]) - int('0')
	if c < 0 || c >= NumColors {
		return 0
	}
	return c
}

func paletteLine() string {
	items := []string{}
	for i := 0; i < NumColors; i++ {
		items = append(items, "`"+itoa(i)+"` "+colorEmojis[i]+" "+colorNames[i])
	}
	return "**Palette:** " + strings.Join(items, " · ")
}

func paintForm(x, y string) string {
	xField := "<gno-input name=\"x\" type=\"number\" placeholder=\"x (0-31)\" />"
	yField := "<gno-input name=\"y\" type=\"number\" placeholder=\"y (0-31)\" />"
	if x != "" {
		xField = "<gno-input name=\"x\" type=\"number\" placeholder=\"x (0-31)\" value=\"" + x + "\" />"
	}
	if y != "" {
		yField = "<gno-input name=\"y\" type=\"number\" placeholder=\"y (0-31)\" value=\"" + y + "\" />"
	}
	return "<gno-form exec=\"Paint\">\n" + xField + "\n" + yField +
		"\n<gno-input name=\"color\" type=\"number\" placeholder=\"color (0-8)\" />\n</gno-form>"
}

func toastForm() string {
	return "<gno-form exec=\"Toast\">\n<gno-input name=\"message\" type=\"text\" placeholder=\"Raise a toast (max 140 characters)\" />\n</gno-form>"
}

func zoneTable() string {
	nz := Width / zoneSize
	header := "| |"
	sep := "|---|"
	for qx := 0; qx < nz; qx++ {
		header += " x " + itoa(qx*zoneSize) + "-" + itoa(qx*zoneSize+zoneSize-1) + " |"
		sep += ":---:|"
	}
	lines := []string{header, sep}
	for qy := 0; qy < Height/zoneSize; qy++ {
		line := "| **y " + itoa(qy*zoneSize) + "-" + itoa(qy*zoneSize+zoneSize-1) + "** |"
		for qx := 0; qx < nz; qx++ {
			line += " " + link(zoneIcon(qx, qy)+" zone "+itoa(qx)+","+itoa(qy), realmLink+":zoom/"+itoa(qx)+"/"+itoa(qy)) + " |"
		}
		lines = append(lines, line)
	}
	return strings.Join(lines, "\n")
}

// zoneIcon shows the most used non-white color of a zone.
func zoneIcon(qx, qy int) string {
	counts := make([]int, NumColors)
	for y := qy * zoneSize; y < (qy+1)*zoneSize; y++ {
		for x := qx * zoneSize; x < (qx+1)*zoneSize; x++ {
			counts[rows[y].Colors[x]]++
		}
	}
	best := 0
	for c := 1; c < NumColors; c++ {
		if counts[c] > counts[best] || (best == 0 && counts[c] > 0) {
			best = c
		}
	}
	return colorEmojis[best]
}

func leaderboardTable(n int) string {
	list := topPainters(n)
	if len(list) == 0 {
		return "No paint on the wall yet. Be the first!"
	}
	compact := n <= 10 // the home page column is narrow
	lines := []string{"| # | Painter | Pixels | Strokes | Badges |", "|:---:|---|:---:|:---:|---|"}
	if compact {
		lines = []string{"| # | Painter | Pixels |", "|:---:|---|:---:|"}
	}
	for i := 0; i < len(list) && i < n; i++ {
		p := list[i]
		pos := itoa(i + 1)
		if i == 0 {
			pos = "🥇"
		} else if i == 1 {
			pos = "🥈"
		} else if i == 2 {
			pos = "🥉"
		}
		if compact {
			lines = append(lines, "| "+pos+" | "+painterLink(p.Addr)+" "+badgeIcons(p)+" | "+itoa(p.Owned)+" |")
		} else {
			lines = append(lines, "| "+pos+" | "+painterLink(p.Addr)+" | "+itoa(p.Owned)+" | "+itoa(p.SeasonPaints)+" | "+badgeIcons(p)+" |")
		}
	}
	return strings.Join(lines, "\n")
}

func toastList(n int) string {
	if len(toasts) == 0 {
		return "The bar is quiet. Raise the first toast!"
	}
	lines := []string{}
	for i := len(toasts) - 1; i >= 0 && len(lines) < n; i-- {
		e := toasts[i]
		lines = append(lines, "- 🍻 "+painterLink(e.Addr)+": "+e.Text)
	}
	return strings.Join(lines, "\n")
}

func feedList(n int) string {
	if len(feed) == 0 {
		return "Nothing yet. The first stroke could be yours."
	}
	lines := []string{}
	for i := len(feed) - 1; i >= 0 && len(lines) < n; i-- {
		e := feed[i]
		icon := "🖌️"
		if e.Kind == "toast" {
			icon = "🍻"
		} else if e.Kind == "name" {
			icon = "🏷️"
		} else if e.Kind == "season" {
			icon = "🗓️"
		}
		text := e.Text
		if e.Kind == "toast" {
			text = "raised a toast: " + text
		}
		lines = append(lines, "- "+icon+" "+painterLink(e.Addr)+" "+text+" · #"+itoa(e.Seq))
	}
	return strings.Join(lines, "\n")
}

func seasonsSummary() string {
	if len(archive) == 0 {
		return "Season 1 is still being painted. Finished murals are archived here forever, and the painter holding the most pixels is crowned 👑."
	}
	last := archive[len(archive)-1]
	return "Last finished: " + link("Season "+itoa(last.Number)+": "+last.Theme, realmLink+":season/"+itoa(last.Number)) +
		" · " + link("All "+itoa(len(archive))+" seasons", realmLink+":seasons")
}

func seasonLine(s Season) string {
	champ := "no champion"
	if s.Champion != "" {
		champ = "👑 " + painterLink(s.Champion) + " with " + itoa(s.ChampOwned) + " pixels"
	}
	return "🎨 " + itoa(s.Paints) + " strokes · 🧑‍🎨 " + itoa(s.Painters) + " painters · " + champ
}

func link(text, target string) string {
	return "[" + text + "](" + target + ")"
}

func helpLink(fn string) string {
	return realmLink + "$help&func=" + fn
}

func painterLink(addr string) string {
	return link(displayName(addr), realmLink+":painter/"+addr)
}
