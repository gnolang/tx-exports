package chalkwall

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/pixelgrid/v1"
)

// Render serves the whole Chalkwall UI as gno-flavored markdown.
//
// Routes:
//
//	""                    home: live wall, tile map, stats, feed, rules
//	"tile/{tx}/{ty}?c=N"  clickable 16×16 editor for one tile, brush color N
//	"pixel/{x}/{y}"       provenance of one pixel
//	"painter/{addr}"      a painter's ink and stats ("painter?addr=" works too)
//	"leaderboard"         all-time top painters
//	"gallery"             archived seasons ("gallery/{n}" for one season)
func Render(path string) string {
	route, rawQuery := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, rawQuery = path[:i], path[i+1:]
	}
	query, _ := url.ParseQuery(rawQuery)
	route = strings.Trim(route, "/")
	parts := strings.Split(route, "/")

	switch {
	case route == "":
		return renderHome()
	case parts[0] == "tile" && len(parts) == 3:
		tx, err1 := strconv.Atoi(parts[1])
		ty, err2 := strconv.Atoi(parts[2])
		if err1 != nil || err2 != nil || !wall.ValidTile(tx, ty) {
			return notFound("There is no such tile.")
		}
		brush, err := strconv.Atoi(query.Get("c"))
		if err != nil || !palette.Valid(brush) {
			brush = 2
		}
		return renderTile(tx, ty, brush)
	case parts[0] == "pixel" && len(parts) == 3:
		x, err1 := strconv.Atoi(parts[1])
		y, err2 := strconv.Atoi(parts[2])
		if err1 != nil || err2 != nil || !wall.InBounds(x, y) {
			return notFound("That pixel is off the wall.")
		}
		return renderPixel(x, y)
	case parts[0] == "painter":
		raw := query.Get("addr")
		if len(parts) == 2 {
			raw = parts[1]
		}
		addr := address(strings.TrimSpace(raw))
		if !addr.IsValid() {
			return notFound("That is not a valid gno.land address.")
		}
		return renderPainter(addr)
	case route == "leaderboard":
		return renderLeaderboard(50)
	case parts[0] == "gallery" && len(parts) == 1:
		return renderGallery()
	case parts[0] == "gallery" && len(parts) == 2:
		n, err := strconv.Atoi(parts[1])
		if err != nil || n < 1 || n > len(seasons) {
			return notFound("No archived season with that number.")
		}
		return renderSeason(seasons[n-1])
	}
	return notFound("Unknown page.")
}

// ---- pages ---------------------------------------------------------------

func renderHome() string {
	var b strings.Builder
	now := time.Now()
	painted := wall.Painted()
	total := wall.Width() * wall.Height()

	b.WriteString("# 🍺 Chalkwall\n\n")
	b.WriteString("**A shared pixel wall that lives entirely on gno.land.** Pick a tile, choose a chalk, sign a transaction: ")
	b.WriteString("your pixel is on-chain until someone paints over it. Ink refills with every block, so everybody gets a turn.\n\n")
	b.WriteString(nav())

	b.WriteString("<gno-columns>\n")
	b.WriteString("### 🎨 " + strconv.Itoa(painted) + "\npixels on the wall (" + percent(painted, total) + ")\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### 🧙 " + strconv.Itoa(painters.Size()) + "\npainters, all time\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### 🖌️ " + strconv.Itoa(totalStrokes) + "\nstrokes signed\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### 📅 Season " + strconv.Itoa(season) + "\n" + strconv.Itoa(len(seasons)) + " archived · [gallery](" + link("gallery") + ")\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("![Chalkwall, season " + strconv.Itoa(season) + "](" +
		wall.DataURI(palette, pixelgrid.SVGOptions{Scale: 8, Title: "Chalkwall season " + strconv.Itoa(season)}) + ")\n\n")

	b.WriteString("## 🧭 Pick a tile to paint\n\n")
	b.WriteString("The wall is " + strconv.Itoa(WallSize) + "×" + strconv.Itoa(WallSize) + " pixels, split into " +
		strconv.Itoa(TileSize) + "×" + strconv.Itoa(TileSize) + " tiles. Open a tile to get a clickable editor where every square is a ready-to-sign transaction.\n\n")
	b.WriteString(tileMap())

	b.WriteString("## 🖌️ Paint by coordinates\n\n")
	b.WriteString("Coordinates go from `0` to `" + strconv.Itoa(WallSize-1) + "`, origin top-left. Colors are palette indexes (see below).\n\n")
	b.WriteString("<gno-form exec=\"Paint\">\n")
	b.WriteString("<gno-input name=\"x\" type=\"number\" placeholder=\"x (0-63)\" />\n")
	b.WriteString("<gno-input name=\"y\" type=\"number\" placeholder=\"y (0-63)\" />\n")
	b.WriteString("<gno-input name=\"color\" type=\"number\" placeholder=\"color (0-8)\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Batch up to " + strconv.Itoa(MaxStroke) + " pixels in one transaction with a **Stroke**, e.g. `10,10,2;11,10,2;12,10,4`:\n\n")
	b.WriteString("<gno-form exec=\"Stroke\">\n")
	b.WriteString("<gno-input name=\"pixels\" placeholder=\"x,y,color;x,y,color;...\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("### Lines and rectangles\n\n")
	b.WriteString("Draw a straight **Line** or a filled **Rect** in one transaction (up to " + strconv.Itoa(MaxStroke) + " pixels each, one ink per pixel):\n\n")
	b.WriteString("<gno-form exec=\"Line\">\n")
	for _, n := range []string{"x0", "y0", "x1", "y1", "color"} {
		b.WriteString("<gno-input name=\"" + n + "\" type=\"number\" placeholder=\"" + n + "\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	b.WriteString("<gno-form exec=\"Rect\">\n")
	for _, n := range []string{"x0", "y0", "x1", "y1", "color"} {
		b.WriteString("<gno-input name=\"" + n + "\" type=\"number\" placeholder=\"" + n + "\" />\n")
	}
	b.WriteString("</gno-form>\n\n")

	b.WriteString("### Palette\n\n")
	b.WriteString(paletteTable())

	b.WriteString("<gno-columns>\n")
	b.WriteString("## 🏆 Top painters\n\n")
	b.WriteString(leaderboardList(5))
	b.WriteString("\n[Full leaderboard →](" + link("leaderboard") + ")\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("## 📜 Fresh chalk\n\n")
	b.WriteString(feedList(now, 6))
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## 🔍 Check your ink\n\n")
	b.WriteString("<gno-form path=\"painter\">\n")
	b.WriteString("<gno-input name=\"addr\" placeholder=\"g1... address\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString(houseRules())
	return b.String()
}

func renderTile(tx, ty, brush int) string {
	var b strings.Builder
	x0, y0 := tx*TileSize, ty*TileSize
	name := tileName(tx, ty)

	b.WriteString("# 🧱 Tile " + name + "\n\n")
	b.WriteString(nav())
	b.WriteString("Pixels x `" + strconv.Itoa(x0) + "–" + strconv.Itoa(x0+TileSize-1) + "`, y `" +
		strconv.Itoa(y0) + "–" + strconv.Itoa(y0+TileSize-1) + "` · " +
		strconv.Itoa(wall.TilePainted(tx, ty)) + "/" + strconv.Itoa(TileSize*TileSize) + " painted\n\n")

	// Neighbour navigation keeps the brush.
	var navs []string
	brushQ := "?c=" + strconv.Itoa(brush)
	if wall.ValidTile(tx, ty-1) {
		navs = append(navs, "[⬆️ "+tileName(tx, ty-1)+"]("+link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty-1)+brushQ)+")")
	}
	if wall.ValidTile(tx-1, ty) {
		navs = append(navs, "[⬅️ "+tileName(tx-1, ty)+"]("+link("tile/"+strconv.Itoa(tx-1)+"/"+strconv.Itoa(ty)+brushQ)+")")
	}
	if wall.ValidTile(tx+1, ty) {
		navs = append(navs, "[➡️ "+tileName(tx+1, ty)+"]("+link("tile/"+strconv.Itoa(tx+1)+"/"+strconv.Itoa(ty)+brushQ)+")")
	}
	if wall.ValidTile(tx, ty+1) {
		navs = append(navs, "[⬇️ "+tileName(tx, ty+1)+"]("+link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty+1)+brushQ)+")")
	}
	b.WriteString("Neighbours: " + strings.Join(navs, " · ") + "\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("### Where you are\n\n")
	b.WriteString("![Wall overview with tile " + name + " highlighted](" + wall.DataURI(palette, pixelgrid.SVGOptions{
		Scale: 3, HighlightX: x0, HighlightY: y0, HighlightW: TileSize, HighlightH: TileSize,
	}) + ")\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Brush: " + palette[brush].Emoji + " " + palette[brush].Name + "\n\n")
	b.WriteString("Switch chalk: ")
	for c := 0; c < palette.Len(); c++ {
		label := palette[c].Emoji
		if c == brush {
			label = "**[" + label + "]**"
		}
		b.WriteString("[" + label + "](" + link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty)+"?c="+strconv.Itoa(c)) + ") ")
	}
	b.WriteString("\n\nThen **click any square below**: it opens a pre-filled `Paint` transaction (1 ink) that you sign with your wallet or copy as a `gnokey` command.\n")
	b.WriteString("</gno-columns>\n\n")

	// The clickable editor: a markdown table of emoji links.
	b.WriteString("| y |")
	for x := x0; x < x0+TileSize; x++ {
		b.WriteString(" " + strconv.Itoa(x) + " |")
	}
	b.WriteString("\n|---|")
	for x := 0; x < TileSize; x++ {
		b.WriteString(":-:|")
	}
	b.WriteString("\n")
	call := realmPathPrefix + "$help&func=Paint&color=" + strconv.Itoa(brush)
	for y := y0; y < y0+TileSize; y++ {
		ys := strconv.Itoa(y)
		b.WriteString("| **" + ys + "** |")
		for x := x0; x < x0+TileSize; x++ {
			xs := strconv.Itoa(x)
			b.WriteString(" [" + palette[wall.Get(x, y)].Emoji + "](" + call + "&x=" + xs + "&y=" + ys + ") |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")

	b.WriteString("### Paint several pixels at once\n\n")
	b.WriteString("A Stroke paints up to " + strconv.Itoa(MaxStroke) + " pixels in one transaction (1 ink each), e.g. `" +
		strconv.Itoa(x0) + "," + strconv.Itoa(y0) + "," + strconv.Itoa(brush) + ";" +
		strconv.Itoa(x0+1) + "," + strconv.Itoa(y0) + "," + strconv.Itoa(brush) + "`\n\n")
	b.WriteString("<gno-form exec=\"Stroke\">\n<gno-input name=\"pixels\" placeholder=\"x,y,color;x,y,color;...\" />\n</gno-form>\n\n")
	b.WriteString("Want to know who painted a square? Open `" + link("pixel/{x}/{y}") + "`, e.g. [pixel " +
		strconv.Itoa(x0) + "," + strconv.Itoa(y0) + "](" + link("pixel/"+strconv.Itoa(x0)+"/"+strconv.Itoa(y0)) + ").\n")
	return b.String()
}

func renderPixel(x, y int) string {
	var b strings.Builder
	c := wall.Get(x, y)
	tx, ty := wall.TileOf(x, y)
	b.WriteString("# 🔎 Pixel (" + strconv.Itoa(x) + ", " + strconv.Itoa(y) + ")\n\n")
	b.WriteString(nav())
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Color | " + palette[c].Emoji + " " + palette[c].Name + " (`" + strconv.Itoa(c) + "`) |\n")
	b.WriteString("| Tile | [" + tileName(tx, ty) + "](" + link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty)) + ") |\n")
	if addr, unix, count, ok := pixelStamp(x, y); ok {
		b.WriteString("| Last painted by | " + painterLink(addr) + " |\n")
		b.WriteString("| When | " + ago(unix, time.Now()) + " |\n")
		b.WriteString("| Times painted this season | " + strconv.Itoa(count) + " |\n")
	} else {
		b.WriteString("| Last painted by | nobody yet this season |\n")
	}
	b.WriteString("\n**Repaint it:** ")
	for k := 0; k < palette.Len(); k++ {
		b.WriteString("[" + palette[k].Emoji + "](" + realmPathPrefix + "$help&func=Paint&x=" + strconv.Itoa(x) +
			"&y=" + strconv.Itoa(y) + "&color=" + strconv.Itoa(k) + ") ")
	}
	b.WriteString("\n")
	return b.String()
}

func renderPainter(addr address) string {
	var b strings.Builder
	now := time.Now()
	b.WriteString("# 🧙 Painter " + shortAddr(addr) + "\n\n")
	b.WriteString(nav())
	b.WriteString("`" + addr.String() + "`\n\n")
	pt := getPainter(addr)
	if pt == nil {
		b.WriteString("This address has not painted yet. It starts with a full well of **" + strconv.Itoa(InkCapacity) +
			" ink**. [Pick a tile →](" + realmPathPrefix + "#pick-a-tile-to-paint)\n")
		return b.String()
	}
	ink := pt.ink.Available(inkCfg, now)
	b.WriteString("<gno-columns>\n")
	b.WriteString("### 🫙 " + strconv.Itoa(ink) + "/" + strconv.Itoa(InkCapacity) + "\nink right now\n")
	b.WriteString("<gno-columns-sep />\n")
	next := "full"
	if ink < InkCapacity {
		next = humanDuration(pt.ink.NextIn(inkCfg, now))
	}
	b.WriteString("### ⏳ " + next + "\nuntil the next drop\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### 🎨 " + strconv.Itoa(pt.pixels) + "\npixels painted\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### 🏅 #" + strconv.Itoa(rankOf(addr)) + "\nall-time rank\n")
	b.WriteString("</gno-columns>\n\n")
	b.WriteString(inkBar(ink) + "\n\n")
	b.WriteString("- Strokes signed: **" + strconv.Itoa(pt.strokes) + "**\n")
	b.WriteString("- First paint: " + ago(pt.first, now) + "\n")
	b.WriteString("- Last paint: " + ago(pt.last, now) + "\n")
	return b.String()
}

func renderLeaderboard(n int) string {
	var b strings.Builder
	b.WriteString("# 🏆 Leaderboard\n\n")
	b.WriteString(nav())
	b.WriteString("All-time pixels painted, across every season.\n\n")
	if ranking.Size() == 0 {
		b.WriteString("_Nobody has painted yet. Be the first!_\n")
		return b.String()
	}
	b.WriteString("| Rank | Painter | Pixels | Strokes |\n|---:|---|---:|---:|\n")
	i := 0
	ranking.Iterate("", "", func(_ string, v any) bool {
		i++
		addr := v.(address)
		pt := getPainter(addr)
		b.WriteString("| " + medal(i) + " | " + painterLink(addr) + " | " + strconv.Itoa(pt.pixels) + " | " + strconv.Itoa(pt.strokes) + " |\n")
		return i >= n
	})
	return b.String()
}

func renderGallery() string {
	var b strings.Builder
	b.WriteString("# 🖼️ Gallery\n\n")
	b.WriteString(nav())
	b.WriteString("When a season closes, the wall is frozen here forever, a fresh one is hung up, and the season is minted as a **GRC721 NFT** (`CHALK`) to its top painter. Holders can pass it on with `TransferSeason`, and wallets can read it through `NFT()`.\n\n")
	if len(seasons) == 0 {
		b.WriteString("_No season has been archived yet. Season " + strconv.Itoa(season) + " is still being painted._\n")
		return b.String()
	}
	for i := len(seasons) - 1; i >= 0; i-- {
		s := seasons[i]
		b.WriteString("### [Season " + strconv.Itoa(s.number) + ": " + mdEscape(s.title) + "](" + link("gallery/"+strconv.Itoa(s.number)) + ")\n\n")
		b.WriteString("![Season " + strconv.Itoa(s.number) + "](" + s.art.DataURI(palette, pixelgrid.SVGOptions{Scale: 3}) + ")\n\n")
		b.WriteString(strconv.Itoa(s.art.Painted()) + " pixels · " + strconv.Itoa(s.painters) + " painters · " + strconv.Itoa(s.strokes) + " strokes · 🏅 NFT held by " + painterLink(SeasonOwner(s.number)) + "\n\n")
	}
	return b.String()
}

func renderSeason(s *Season) string {
	var b strings.Builder
	b.WriteString("# 🖼️ Season " + strconv.Itoa(s.number) + ": " + mdEscape(s.title) + "\n\n")
	b.WriteString(nav())
	b.WriteString("![Season " + strconv.Itoa(s.number) + "](" + s.art.DataURI(palette, pixelgrid.SVGOptions{Scale: 8}) + ")\n\n")
	b.WriteString("- Closed at block " + strconv.FormatInt(s.height, 10) + " (" + time.Unix(s.closedAt, 0).UTC().Format("2006-01-02 15:04 UTC") + ")\n")
	b.WriteString("- " + strconv.Itoa(s.art.Painted()) + " pixels painted by " + strconv.Itoa(s.painters) + " painters in " + strconv.Itoa(s.strokes) + " strokes\n")
	b.WriteString("- 🏅 **Season NFT** (GRC721 `CHALK` #" + strconv.Itoa(s.number) + "), minted to the top painter " +
		painterLink(s.winner) + " (" + strconv.Itoa(s.winnerPx) + " pixels). Current holder: " + painterLink(SeasonOwner(s.number)) + "\n")
	return b.String()
}

func notFound(msg string) string {
	return "# 🕳️ Not found\n\n" + msg + "\n\n[← Back to the wall](" + realmPathPrefix + ")\n"
}

// ---- fragments -----------------------------------------------------------

func link(sub string) string { return realmPathPrefix + ":" + sub }

func nav() string {
	return "[🍺 Wall](" + realmPathPrefix + ") · [🏆 Leaderboard](" + link("leaderboard") + ") · [🖼️ Gallery](" +
		link("gallery") + ") · [📖 Rules](" + realmPathPrefix + "#house-rules) · [🛠️ API](" + realmPathPrefix + "$help)\n\n"
}

func tileMap() string {
	var b strings.Builder
	b.WriteString("| |")
	for tx := 0; tx < wall.TilesX(); tx++ {
		b.WriteString(" " + string(rune('A'+tx)) + " |")
	}
	b.WriteString("\n|---|")
	for tx := 0; tx < wall.TilesX(); tx++ {
		b.WriteString(":-:|")
	}
	b.WriteString("\n")
	for ty := 0; ty < wall.TilesY(); ty++ {
		b.WriteString("| **" + strconv.Itoa(ty+1) + "** |")
		for tx := 0; tx < wall.TilesX(); tx++ {
			name := tileName(tx, ty)
			thumb := wall.DataURI(palette, pixelgrid.SVGOptions{Scale: 4, X: tx * TileSize, Y: ty * TileSize, W: TileSize, H: TileSize})
			b.WriteString(" [![" + name + "](" + thumb + ")](" + link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty)) + ")<br>[" +
				name + " · " + strconv.Itoa(wall.TilePainted(tx, ty)) + " px](" + link("tile/"+strconv.Itoa(tx)+"/"+strconv.Itoa(ty)) + ") |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")
	return b.String()
}

func paletteTable() string {
	var b strings.Builder
	b.WriteString("|")
	for c := 0; c < palette.Len(); c++ {
		b.WriteString(" " + palette[c].Emoji + " |")
	}
	b.WriteString("\n|")
	for c := 0; c < palette.Len(); c++ {
		b.WriteString(":-:|")
	}
	b.WriteString("\n|")
	for c := 0; c < palette.Len(); c++ {
		b.WriteString(" `" + strconv.Itoa(c) + "` " + palette[c].Name + " |")
	}
	b.WriteString("\n\n`0` (Slate) is the wall itself: painting with it erases.\n\n")
	return b.String()
}

func leaderboardList(n int) string {
	if ranking.Size() == 0 {
		return "_Nobody yet. The first pixel is yours._\n"
	}
	var b strings.Builder
	i := 0
	ranking.Iterate("", "", func(_ string, v any) bool {
		i++
		addr := v.(address)
		pt := getPainter(addr)
		prefix := strconv.Itoa(i) + ". "
		if i <= 3 {
			prefix += medal(i) + " "
		}
		b.WriteString(prefix + painterLink(addr) + " · **" + strconv.Itoa(pt.pixels) + "** px\n")
		return i >= n
	})
	return b.String()
}

func feedList(now time.Time, n int) string {
	if len(feed) == 0 {
		return "_The wall is quiet. Pick up some chalk!_\n"
	}
	var b strings.Builder
	count := 0
	for i := len(feed) - 1; i >= 0 && count < n; i-- {
		ev := feed[i]
		first := ev.first
		where := "[(" + strconv.Itoa(first.X) + "," + strconv.Itoa(first.Y) + ")](" +
			link("pixel/"+strconv.Itoa(first.X)+"/"+strconv.Itoa(first.Y)) + ")"
		what := palette[first.C].Emoji
		if ev.count > 1 {
			what = strconv.Itoa(ev.count) + " px starting " + what
		}
		b.WriteString("- " + painterLink(ev.painter) + " painted " + what + " at " + where + " · " + ago(ev.at, now) + "\n")
		count++
	}
	return b.String()
}

func houseRules() string {
	return "## 📖 House rules\n\n" +
		"- Everyone starts with **" + strconv.Itoa(InkCapacity) + " ink**. One drop refills every **" + humanDuration(InkRefill) +
		"** of block time, up to the cap.\n" +
		"- `Paint(x, y, color)` costs 1 ink. `Stroke(\"x,y,c;...\")` paints up to " + strconv.Itoa(MaxStroke) + " pixels at 1 ink each, all or nothing.\n" +
		"- Every pixel remembers who painted it last and when. Painting over others is part of the game.\n" +
		"- Seasons: when the wall is finished, the keeper freezes it into the [gallery](" + link("gallery") + ") and hangs a blank one. The leaderboard is all-time.\n" +
		"- Realms can paint too (they get their own ink well), and can embed the live wall with `WallImage(scale)` or read it with `PixelAt(x, y)`.\n" +
		"- Built on the reusable [`pixelgrid`](" + pixelgridPath + ") package: tiled storage, SVG rendering, token-bucket rate limiting.\n"
}

const pixelgridPath = "/p/g1y3w3f3q6suy5wuf0lsk8gv89uh60ds5qtkqu0d/pixelgrid/v1"

func painterLink(addr address) string {
	return "[" + shortAddr(addr) + "](" + link("painter/"+addr.String()) + ")"
}

func rankOf(addr address) int {
	pt := getPainter(addr)
	if pt == nil {
		return 0
	}
	i := 0
	rank := 0
	key := rankKey(pt.pixels, addr)
	ranking.Iterate("", "", func(k string, _ any) bool {
		i++
		if k == key {
			rank = i
			return true
		}
		return false
	})
	return rank
}

func medal(i int) string {
	switch i {
	case 1:
		return "🥇"
	case 2:
		return "🥈"
	case 3:
		return "🥉"
	}
	return strconv.Itoa(i)
}

func inkBar(ink int) string {
	return "`" + strings.Repeat("█", ink) + strings.Repeat("░", InkCapacity-ink) + "`"
}

func mdEscape(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "<", "&lt;", ">", "&gt;", "[", "\\[", "]", "\\]",
		"*", "\\*", "_", "\\_", "`", "\\`", "#", "\\#", "\n", " ", "|", "\\|")
	return r.Replace(s)
}
