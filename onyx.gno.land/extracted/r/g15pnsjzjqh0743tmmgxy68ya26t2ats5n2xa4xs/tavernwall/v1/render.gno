package tavernwall

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g15pnsjzjqh0743tmmgxy68ya26t2ats5n2xa4xs/pixelsvg/v1"
)

// Render is the gnoweb entry point. gnoweb works with no frontend: the landing
// view shows the wall as an SVG image with live stats and links; section pages
// let you paint pixel-by-pixel with transaction links; player, guild, season and
// rules pages round it out.
//
// Every page is kept well under the vm/qrender gas and 1 MiB response limits
// (see docs/measurements.md). User strings are escaped with mdEscape before they
// reach markdown.
//
// Routes (path after the realm's ':'):
//
//	""                      landing / wall overview
//	section/{cx}/{cy}       one 16x16 chunk, paintable (?color=N selects color)
//	player/{addr}           a player's profile
//	guild/{id}              a guild's page
//	season/{n}              an archived season
//	rules                   the rule book (current settings)
func Render(path string) string {
	raw, query := splitQuery(strings.TrimSpace(path))
	raw = strings.Trim(raw, "/")
	if raw == "" {
		return renderLanding()
	}
	parts := strings.Split(raw, "/")
	switch parts[0] {
	case "section":
		if len(parts) != 3 {
			return renderNotFound(path)
		}
		cx, e1 := strconv.Atoi(parts[1])
		cy, e2 := strconv.Atoi(parts[2])
		if e1 != nil || e2 != nil {
			return renderNotFound(path)
		}
		return renderSection(cx, cy, queryColor(query))
	case "player":
		if len(parts) != 2 {
			return renderNotFound(path)
		}
		return renderPlayer(parts[1])
	case "guild":
		if len(parts) != 2 {
			return renderNotFound(path)
		}
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 0 {
			return renderNotFound(path)
		}
		return renderGuildPage(uint32(id))
	case "season":
		if len(parts) != 2 {
			return renderNotFound(path)
		}
		n, err := strconv.Atoi(parts[1])
		if err != nil {
			return renderNotFound(path)
		}
		return renderSeasonPage(n)
	case "rules":
		return renderRules()
	default:
		return renderNotFound(path)
	}
}

// renderBase is the gnoweb render-path prefix for this realm; internal page
// links are built from it. txlink handles transaction links separately.
const renderBase = "/r/tavern/tavernwall/v1:"

// webAppURL is the public web frontend — the full, zoomable, live-painting wall.
// It is a deploy-time config value: update it to the deployed Vercel URL. Shown
// as the "Open the full wall" link on the landing and season pages.
const webAppURL = "https://tavern-wall.vercel.app"

func splitQuery(s string) (path, query string) {
	if i := strings.IndexByte(s, '?'); i >= 0 {
		return s[:i], s[i+1:]
	}
	return s, ""
}

// queryColor reads a 0..15 "color" value from the query string, defaulting to 1
// (ink) and clamping into range.
func queryColor(query string) int {
	c := 1
	for _, kv := range strings.Split(query, "&") {
		if strings.HasPrefix(kv, "color=") {
			if v, err := strconv.Atoi(kv[len("color="):]); err == nil {
				c = v
			}
		}
	}
	if c < 0 || c >= settings.WallColorMax {
		c = 1
	}
	return c
}

// --- landing ----------------------------------------------------------------

func renderLanding() string {
	now := nowUnix()
	remaining := season.EndTime - now
	if remaining < 0 {
		remaining = 0
	}

	var b strings.Builder
	b.WriteString("# 🍺 Tavern Wall\n\n")
	b.WriteString("A shared **128×128** pixel wall that lives entirely on the chain. ")
	b.WriteString("Paint pixels, earn ale points, spend them on tools and upgrades, ")
	b.WriteString("and hold your ground through the season.\n\n")

	// Wall overview: a coarse 8×8 chunk thumbnail (one sampled color per chunk)
	// as an SVG data-URI. A full 128×128 SVG would cost roughly 1000× the
	// vm/qrender gas limit (see docs/measurements.md), so the landing shows this
	// cheap overview; the frontend fetches the real pixels via WallHex.
	b.WriteString("![Tavern Wall](")
	b.WriteString(pixelsvg.Image(wallOverviewBuffer(), pixelsvg.DefaultPalette(), 8))
	b.WriteString(")\n\n")
	b.WriteString("**[🔍 Open the full wall →](" + webAppURL + ")** — zoom, pan and paint the live 128×128 wall.\n\n")

	b.WriteString(ufmt.Sprintf("## Season %d\n\n", season.Number))
	if seasonStarted {
		b.WriteString(ufmt.Sprintf("- Time left: **%s**\n", humanizeDuration(remaining)))
	} else {
		b.WriteString("- The season begins with the first paint.\n")
	}
	b.WriteString(ufmt.Sprintf("- Paints so far: **%d**\n", int64(seqCounter)))
	b.WriteString(ufmt.Sprintf("- Painters: **%d**  ·  Brush realms: **%d**  ·  Guilds: **%d**\n",
		len(players)-1, brushCount(), guildCount()))
	b.WriteString(ufmt.Sprintf("- Chunks painted: **%d / %d**\n\n", chunksAllocated(), settings.NumChunks))

	// paint entry points: links to the section pages (chunk grid)
	b.WriteString("## Paint\n\nPick a 16×16 block to paint in:\n\n")
	b.WriteString(renderChunkGrid())
	b.WriteString("\n")

	if len(players) > 1 {
		b.WriteString("## Top painters\n\n")
		b.WriteString(renderTopPlayers(5))
	}
	if guildCount() > 0 {
		b.WriteString("## Top guilds\n\n")
		b.WriteString(renderTopGuilds(5))
	}

	b.WriteString("## More\n\n")
	b.WriteString("- [Rule book](" + renderBase + "rules)\n")
	b.WriteString(ufmt.Sprintf("- [Register](%s)\n", txlink.Call("Register", "name", "your_name", "guildID", "0", "inviter", "")))
	b.WriteString("\n")
	return b.String()
}

// renderChunkGrid renders the 8×8 grid of chunks as a table of links into the
// section pages, marking which chunks have been painted this season.
func renderChunkGrid() string {
	var b strings.Builder
	b.WriteString("|   | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
	for cy := 0; cy < settings.ChunksPerSide; cy++ {
		b.WriteString("| **")
		b.WriteString(strconv.Itoa(cy))
		b.WriteString("** ")
		for cx := 0; cx < settings.ChunksPerSide; cx++ {
			ci := cy*settings.ChunksPerSide + cx
			mark := "·"
			if chunkIsCurrent(ci) {
				mark = "▦"
			}
			b.WriteString("| [")
			b.WriteString(mark)
			b.WriteString("](")
			b.WriteString(renderBase)
			b.WriteString("section/")
			b.WriteString(strconv.Itoa(cx))
			b.WriteByte('/')
			b.WriteString(strconv.Itoa(cy))
			b.WriteString(") ")
		}
		b.WriteString("|\n")
	}
	return b.String()
}

// --- section (one chunk, paintable) -----------------------------------------

func renderSection(cx, cy, color int) string {
	if cx < 0 || cx >= settings.ChunksPerSide || cy < 0 || cy >= settings.ChunksPerSide {
		return renderNotFound("section")
	}
	ci := cy*settings.ChunksPerSide + cx
	pal := pixelsvg.DefaultPalette()

	// the chunk, drawn large
	var cb *pixelsvg.Buffer
	if chunkIsCurrent(ci) {
		cb = chunks[ci].colorBuffer()
	} else {
		cb = pixelsvg.New(settings.ChunkSize, settings.ChunkSize, 4)
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Block (%d, %d)\n\n", cx, cy))
	b.WriteString("[← back to the wall](" + renderBase + ")\n\n")

	b.WriteString("![block](")
	b.WriteString(pixelsvg.Image(cb, pal, 12))
	b.WriteString(")\n\n")

	// palette row: links that switch the active color on this page
	b.WriteString(ufmt.Sprintf("**Color:** %s (%s)\n\n", strconv.Itoa(color), pal.Color(color)))
	b.WriteString("Pick a color: ")
	for i := 0; i < settings.WallColorMax; i++ {
		mark := strconv.Itoa(i)
		if i == color {
			b.WriteString(ufmt.Sprintf("**[%s]**", mark))
		} else {
			b.WriteString(ufmt.Sprintf("[%s](%ssection/%d/%d?color=%d)", mark, renderBase, cx, cy, i))
		}
		b.WriteByte(' ')
	}
	b.WriteString("\n\n")

	// the paintable grid: every pixel is a txlink to Paint(x,y,color)
	b.WriteString(ufmt.Sprintf("Click a cell to paint it color **%d**:\n\n", color))
	b.WriteString(renderPixelGrid(cx, cy, cb, color))
	return b.String()
}

// renderPixelGrid renders the 16×16 chunk as a table where each cell is a
// transaction link painting that absolute wall pixel in the chosen color.
func renderPixelGrid(cx, cy int, cb *pixelsvg.Buffer, color int) string {
	x0 := cx * settings.ChunkSize
	y0 := cy * settings.ChunkSize

	// Build the Paint tx-link prefix once. txlink.Call with no args yields
	// "<realm>$help&func=Paint"; x, y and color are plain integers that need no
	// URL-escaping, so we append them by hand. Calling txlink.Call (url.Values
	// alloc + Encode) for all 256 cells dominated this page's gas.
	paintPrefix := txlink.Call("Paint") + "&color=" + strconv.Itoa(color) + "&x="

	var b strings.Builder
	// header row of local x indices
	b.WriteString("|  ")
	for lx := 0; lx < settings.ChunkSize; lx++ {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(lx))
		b.WriteByte(' ')
	}
	b.WriteString("|\n|---")
	for lx := 0; lx < settings.ChunkSize; lx++ {
		b.WriteString("|---")
	}
	b.WriteString("|\n")

	for ly := 0; ly < settings.ChunkSize; ly++ {
		b.WriteString("| **")
		b.WriteString(strconv.Itoa(ly))
		b.WriteString("** ")
		for lx := 0; lx < settings.ChunkSize; lx++ {
			cur := cb.Get(lx, ly)
			mark := "·"
			if cur != pixelsvg.Blank {
				mark = "▓"
			}
			b.WriteString("| [")
			b.WriteString(mark)
			b.WriteString("](")
			b.WriteString(paintPrefix)
			b.WriteString(strconv.Itoa(x0 + lx))
			b.WriteString("&y=")
			b.WriteString(strconv.Itoa(y0 + ly))
			b.WriteString(") ")
		}
		b.WriteString("|\n")
	}
	return b.String()
}

// --- player ------------------------------------------------------------------

func renderPlayer(addrStr string) string {
	p, ok := playerByAddr(address(addrStr))
	if !ok {
		return "# Player\n\nNo player is registered at that address.\n\n[← back](" + renderBase + ")\n"
	}
	now := nowUnix()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", mdEscape(p.Name)))
	if p.Title != "" {
		b.WriteString(ufmt.Sprintf("_%s_\n\n", mdEscape(p.Title)))
	}
	b.WriteString("[← back to the wall](" + renderBase + ")\n\n")
	if p.IsBrush {
		b.WriteString("🖌 **Brush realm**\n\n")
	}
	b.WriteString(ufmt.Sprintf("- Address: `%s`\n", p.Addr.String()))
	if p.GuildID != 0 {
		g := guildByID(p.GuildID)
		if g != nil {
			b.WriteString(ufmt.Sprintf("- Guild: [%s](%sguild/%d)\n", mdEscape(g.Name), renderBase, g.ID))
		}
	}
	b.WriteString(ufmt.Sprintf("- Ale points: **%d**\n", p.Points))
	b.WriteString(ufmt.Sprintf("- Pixels standing: **%d**  ·  lifetime painted: **%d**\n",
		standingNow(p), p.PixelsPainted))
	b.WriteString(ufmt.Sprintf("- Charges: **%d / %d**  (one every %ds)\n",
		displayCharges(p, now), p.MaxCharges, p.RefillSeconds))
	b.WriteString(ufmt.Sprintf("- Joined in season **%d**\n", p.JoinedSeason))
	if p.ClaimableStanding > 0 {
		b.WriteString(ufmt.Sprintf("- Unclaimed survival: **%d** pixels from season %d — [claim](%s)\n",
			p.ClaimableStanding, p.ClaimableSeason,
			txlink.Call("ClaimSeasonRewards", "seasonNum", strconv.Itoa(p.ClaimableSeason))))
	}
	b.WriteString("\n")
	return b.String()
}

// --- guild -------------------------------------------------------------------

func renderGuildPage(id uint32) string {
	g := guildByID(id)
	if g == nil {
		return "# Guild\n\nNo such guild.\n\n[← back](" + renderBase + ")\n"
	}
	pal := pixelsvg.DefaultPalette()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Guild: %s\n\n", mdEscape(g.Name)))
	b.WriteString("[← back to the wall](" + renderBase + ")\n\n")
	b.WriteString(ufmt.Sprintf("- Banner color: **%d** (%s)\n", g.BannerColor, pal.Color(int(g.BannerColor))))
	b.WriteString(ufmt.Sprintf("- Members: **%d**\n", g.Members))
	b.WriteString(ufmt.Sprintf("- Pixels standing: **%d**\n", guildStandingNow(g)))
	b.WriteString(ufmt.Sprintf("- Founded in season **%d**\n", g.CreatedSeason))
	if lp := players[g.Leader]; int(g.Leader) < len(players) && lp != nil {
		b.WriteString(ufmt.Sprintf("- Leader: [%s](%splayer/%s)\n", mdEscape(lp.Name), renderBase, lp.Addr.String()))
	}
	if g.hasStencil() {
		b.WriteString(ufmt.Sprintf("\n## Stencil\n\nTarget at (%d, %d), %d×%d:\n\n",
			g.StencilX, g.StencilY, g.StencilW, g.StencilH))
		b.WriteString("![stencil](")
		b.WriteString(pixelsvg.Image(stencilBuffer(g), pal, 10))
		b.WriteString(")\n")
	}
	b.WriteString(ufmt.Sprintf("\n[Join this guild](%s)\n", txlink.Call("JoinGuild", "guildID", strconv.Itoa(int(g.ID)))))
	return b.String()
}

// stencilBuffer decodes a guild stencil into a fresh buffer for rendering.
func stencilBuffer(g *Guild) *pixelsvg.Buffer {
	buf := pixelsvg.New(g.StencilW, g.StencilH, 4)
	for i := 0; i < len(g.StencilHex); i++ {
		v, ok := hexVal(g.StencilHex[i])
		if !ok || v == 0 {
			continue
		}
		_ = buf.Set(i%g.StencilW, i/g.StencilW, v)
	}
	return buf
}

// --- season archive ----------------------------------------------------------

func renderSeasonPage(n int) string {
	for i := range archives {
		if archives[i].Number != n {
			continue
		}
		a := archives[i]
		pal := pixelsvg.DefaultPalette()

		var b strings.Builder
		b.WriteString(ufmt.Sprintf("# Season %d — archived\n\n", a.Number))
		b.WriteString("[← back to the wall](" + renderBase + ")\n\n")
		// Coarse 8×8 chunk thumbnail sampled straight from the archived hex; a
		// full 128×128 SVG would blow past the vm/qrender gas limit.
		b.WriteString("![final wall](")
		b.WriteString(pixelsvg.Image(archiveOverviewBuffer(a.WallHex), pal, 8))
		b.WriteString(")\n\n")
		b.WriteString("[🔍 Open the full wall →](" + webAppURL + ")\n\n")
		b.WriteString(ufmt.Sprintf("- Ran %s\n\n", humanizeSpan(a.StartTime, a.EndTime)))
		b.WriteString("## Top painters\n\n")
		b.WriteString(renderArchiveRows(a.TopPlayers, "Painter", "points"))
		b.WriteString("\n## Top guilds\n\n")
		b.WriteString(renderArchiveRows(a.TopGuilds, "Guild", "standing"))
		return b.String()
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Season %d\n\n", n))
	if n == season.Number {
		b.WriteString("This season is still in progress. [See the live wall](" + renderBase + ").\n")
	} else {
		b.WriteString("No archive for that season.\n")
	}
	return b.String()
}

func renderArchiveRows(rows []archiveRow, who, metric string) string {
	if len(rows) == 0 {
		return "_none_\n"
	}
	var b strings.Builder
	b.WriteString("| # | ")
	b.WriteString(who)
	b.WriteString(" | ")
	b.WriteString(metric)
	b.WriteString(" |\n| --- | --- | --- |\n")
	for i, r := range rows {
		b.WriteString(ufmt.Sprintf("| %d | %s | %d |\n", i+1, mdEscape(r.Name), r.Score))
	}
	return b.String()
}

// --- rules -------------------------------------------------------------------

func renderRules() string {
	s := settings
	var b strings.Builder
	b.WriteString("# Rule book\n\n")
	b.WriteString("[← back to the wall](" + renderBase + ")\n\n")
	b.WriteString("## The wall\n\n")
	b.WriteString(ufmt.Sprintf("- **%d×%d** pixels in **%d** chunks of **%d×%d**.\n",
		s.WallSize, s.WallSize, s.NumChunks, s.ChunkSize, s.ChunkSize))
	b.WriteString(ufmt.Sprintf("- **%d** colors, all free to everyone. Newest paint wins unless shielded.\n", s.WallColorMax))
	b.WriteString("\n## Charges & points\n\n")
	b.WriteString(ufmt.Sprintf("- Start with **%d** charges; one back every **%ds**.\n", s.StartMaxCharges, s.RefillSeconds))
	b.WriteString(ufmt.Sprintf("- **%d** point per paint, up to **%d**/day.\n", s.PointsPerPaint, s.DailyPointCap))
	b.WriteString(ufmt.Sprintf("- Season lasts **%d days**; survival pays **%d** point per pixel still held.\n",
		s.SeasonSeconds/86400, s.SurvivalPerPixel))
	b.WriteString("\n## Tools (spend ale points)\n\n")
	b.WriteString(ufmt.Sprintf("- **Recharge** %d — refill all charges (every %ds).\n", s.RechargeCost, s.RechargeCooldownSeconds))
	b.WriteString(ufmt.Sprintf("- **Bomb** %d — paint a 3×3 in your last color (area cools %ds).\n", s.BombCost, s.BombCooldownSeconds))
	b.WriteString(ufmt.Sprintf("- **Shield** %d — protect a %d×%d cell for %ds.\n", s.ShieldCost, s.ShieldCellSize, s.ShieldCellSize, s.ShieldSeconds))
	b.WriteString(ufmt.Sprintf("- **Snap** %d — reset the oldest %d pixels of an %d×%d block (once/day).\n",
		s.SnapCost, (s.SnapBlockSize*s.SnapBlockSize)/2, s.SnapBlockSize, s.SnapBlockSize))
	b.WriteString("\n## Upgrades, guilds & quests\n\n")
	b.WriteString(ufmt.Sprintf("- Bag/Refill upgrades: %d levels, priced %d/%d/%d.\n",
		s.BagMaxLevel, s.UpgradePrice[0], s.UpgradePrice[1], s.UpgradePrice[2]))
	b.WriteString(ufmt.Sprintf("- Found a guild for **%d** points; set a stencil up to %d×%d.\n", s.GuildCreateCost, s.StencilMaxDim, s.StencilMaxDim))
	b.WriteString(ufmt.Sprintf("- Daily quests pay **%d** each; invites pay **%d** (max %d/season).\n",
		s.QuestReward, s.InviteBonus, s.MaxInvitesPerSeason))
	b.WriteString("\n_The season ends on its own clock; once past, anyone may call `EndSeason`._\n")
	return b.String()
}

// --- shared helpers ----------------------------------------------------------

func renderNotFound(path string) string {
	return "# Not found\n\n`" + mdEscape(path) + "` is not a page.\n\n[← back to the wall](" + renderBase + ")\n"
}

// overviewSide is the resolution of the wall thumbnail embedded on the landing
// and archived-season pages. At 16 it is 2×2 samples per 16×16 chunk, twice the
// detail of the chunk grid, while staying far under the vm/qrender gas limit
// (rendering the real 128×128 wall as an SVG costs ~1000× the limit; see
// docs/measurements.md). The exact wall is fetched by the frontend via WallHex.
const overviewSide = 16

// sampleCells returns the fixed probe offsets within one thumbnail cell of the
// given size: center first, then the four quadrant-ish corners. Probing a few
// points keeps the overview O(1) per cell instead of scanning every pixel.
func sampleCells(size int) (xs, ys [5]int) {
	h := size / 2
	q := size / 4
	xs = [5]int{h, q, h + q, q, h + q}
	ys = [5]int{h, q, q, h + q, h + q}
	return xs, ys
}

// wallOverviewBuffer builds the live-wall thumbnail: an overviewSide×overviewSide
// buffer where each cell samples one color from its slice of the wall. Stale or
// blank chunks stay blank, so the lazy season reset shows through.
func wallOverviewBuffer() *pixelsvg.Buffer {
	buf := pixelsvg.New(overviewSide, overviewSide, 4)
	sub := overviewSide / settings.ChunksPerSide // thumbnail cells per chunk side
	cell := settings.ChunkSize / sub             // wall pixels per thumbnail cell
	xs, ys := sampleCells(cell)
	for gy := 0; gy < overviewSide; gy++ {
		for gx := 0; gx < overviewSide; gx++ {
			ci := (gy/sub)*settings.ChunksPerSide + (gx / sub)
			if !chunkIsCurrent(ci) {
				continue
			}
			ch := chunks[ci]
			ox, oy := (gx%sub)*cell, (gy%sub)*cell
			for i := 0; i < 5; i++ {
				if c := ch.colorAt(ox+xs[i], oy+ys[i]); c != pixelsvg.Blank {
					_ = buf.Set(gx, gy, c)
					break
				}
			}
		}
	}
	return buf
}

// archiveOverviewBuffer builds the same thumbnail from an archived WallHex string
// (64 chunks of 256 hex chars each, chunk-index order, each chunk row-major). It
// indexes the hex directly, so an archive page never decodes the whole wall.
func archiveOverviewBuffer(wallHex string) *pixelsvg.Buffer {
	buf := pixelsvg.New(overviewSide, overviewSide, 4)
	sub := overviewSide / settings.ChunksPerSide
	cell := settings.ChunkSize / sub
	xs, ys := sampleCells(cell)
	for gy := 0; gy < overviewSide; gy++ {
		for gx := 0; gx < overviewSide; gx++ {
			ci := (gy/sub)*settings.ChunksPerSide + (gx / sub)
			base := ci * 256
			if base+256 > len(wallHex) {
				continue
			}
			ox, oy := (gx%sub)*cell, (gy%sub)*cell
			for i := 0; i < 5; i++ {
				local := (oy+ys[i])*settings.ChunkSize + (ox + xs[i])
				if v, ok := hexVal(wallHex[base+local]); ok && v != 0 {
					_ = buf.Set(gx, gy, v)
					break
				}
			}
		}
	}
	return buf
}

func renderTopPlayers(n int) string {
	ids := make([]uint32, 0, len(players)-1)
	for id := uint32(1); id < uint32(len(players)); id++ {
		ids = append(ids, id)
	}
	sortByLess(ids, func(x, y uint32) bool {
		a, b := players[x], players[y]
		if a.Points != b.Points {
			return a.Points > b.Points
		}
		return a.ID < b.ID
	})
	if n > len(ids) {
		n = len(ids)
	}
	var b strings.Builder
	b.WriteString("| # | Painter | Points | Standing |\n| --- | --- | --- | --- |\n")
	for i := 0; i < n; i++ {
		p := players[ids[i]]
		b.WriteString(ufmt.Sprintf("| %d | [%s](%splayer/%s) | %d | %d |\n",
			i+1, mdEscape(p.Name), renderBase, p.Addr.String(), p.Points, standingNow(p)))
	}
	b.WriteString("\n")
	return b.String()
}

func renderTopGuilds(n int) string {
	ids := make([]uint32, 0, len(guilds)-1)
	for id := uint32(1); id < uint32(len(guilds)); id++ {
		if guilds[id] != nil {
			ids = append(ids, id)
		}
	}
	sortGuildIDs(ids)
	if n > len(ids) {
		n = len(ids)
	}
	var b strings.Builder
	b.WriteString("| # | Guild | Members | Standing |\n| --- | --- | --- | --- |\n")
	for i := 0; i < n; i++ {
		g := guilds[ids[i]]
		b.WriteString(ufmt.Sprintf("| %d | [%s](%sguild/%d) | %d | %d |\n",
			i+1, mdEscape(g.Name), renderBase, g.ID, g.Members, guildStandingNow(g)))
	}
	b.WriteString("\n")
	return b.String()
}

func humanizeDuration(sec int64) string {
	if sec <= 0 {
		return "0s"
	}
	d := sec / 86400
	h := (sec % 86400) / 3600
	m := (sec % 3600) / 60
	switch {
	case d > 0:
		return ufmt.Sprintf("%dd %dh", d, h)
	case h > 0:
		return ufmt.Sprintf("%dh %dm", h, m)
	default:
		return ufmt.Sprintf("%dm", m)
	}
}

func humanizeSpan(start, end int64) string {
	return ufmt.Sprintf("%d days (ended at unix %d)", (end-start)/86400, end)
}

// mdEscape neutralises markdown-significant characters in user strings before
// they go into a Render page. Names are already restricted to [a-z0-9_-], but
// this is defensive for any string reaching markdown.
func mdEscape(s string) string {
	repl := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"<", "&lt;",
		">", "&gt;",
		"|", "\\|",
		"\n", " ",
		"\r", " ",
	)
	return repl.Replace(s)
}
