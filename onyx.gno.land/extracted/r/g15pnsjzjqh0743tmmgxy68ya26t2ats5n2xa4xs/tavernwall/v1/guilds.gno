package tavernwall

import (
	"chain"
	"strings"

	"gno.land/p/g15pnsjzjqh0743tmmgxy68ya26t2ats5n2xa4xs/pixelsvg/v1"
)

// Guilds are teams that compete for territory. A player belongs to at most one
// guild; a guild's "pixels standing" is the sum of its members' standing and is
// maintained incrementally on every overpaint (see adjustStanding). A guild's
// leader may set a stencil: a target image placed on the wall that members earn
// a daily quest for reproducing.

// --- guild helpers ----------------------------------------------------------

func guildByID(id uint32) *Guild {
	if id == 0 || int(id) >= len(guilds) {
		return nil
	}
	return guilds[id]
}

func guildCount() int {
	n := 0
	for id := 1; id < len(guilds); id++ {
		if guilds[id] != nil {
			n++
		}
	}
	return n
}

// joinGuildInternal attaches a player to a guild, moving any standing the player
// already holds onto the guild's tally. It panics if the guild does not exist or
// the player is already in a different guild. Called from Register and JoinGuild.
func joinGuildInternal(p *Player, guildID uint32) {
	g := guildByID(guildID)
	if g == nil {
		panic("tavernwall: no such guild")
	}
	if p.GuildID == guildID {
		return
	}
	if p.GuildID != 0 {
		panic("tavernwall: leave your current guild first")
	}
	rollPlayerSeason(p)
	rollGuildSeason(g)
	p.GuildID = guildID
	g.Members++
	g.PixelsStanding += standingNow(p) // fold the player's current standing in
}

// --- guild lifecycle --------------------------------------------------------

// CreateGuild founds a new guild led by the caller, who joins it. name follows
// the same charset/length rules as a player name and must be unique.
// bannerColor is any index into the 24-color pixelsvg palette (accent colors
// included). Costs GuildCreateCost points. Returns the new guild id.
func CreateGuild(cur realm, name string, bannerColor int) uint32 {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())

	if p.GuildID != 0 {
		panic("tavernwall: already in a guild")
	}
	lower := validateName(name)
	if guildNameIndex.Has(lower) {
		panic("tavernwall: guild name already taken")
	}
	if bannerColor < 0 || bannerColor >= pixelsvg.TotalColors {
		panic("tavernwall: banner color out of range")
	}
	spendPoints(p, settings.GuildCreateCost)

	id := uint32(len(guilds))
	g := &Guild{
		ID:            id,
		Name:          name,
		BannerColor:   uint32(bannerColor),
		Leader:        p.ID,
		CreatedSeason: season.Number,
	}
	guilds = append(guilds, g)
	guildNameIndex.Set(lower, id)
	joinGuildInternal(p, id)

	chain.Emit("GuildCreate",
		"guild", u32toa(id),
		"name", name,
		"leader", p.Addr.String(),
	)
	return id
}

// JoinGuild adds the caller to an existing guild.
func JoinGuild(cur realm, guildID uint32) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	if p.GuildID != 0 {
		panic("tavernwall: already in a guild")
	}
	joinGuildInternal(p, guildID)

	chain.Emit("GuildJoin",
		"guild", u32toa(guildID),
		"player", p.Addr.String(),
	)
}

// LeaveGuild removes the caller from their guild, returning their standing to
// their own tally only. The guild's leadership is unchanged (a guild can
// outlive its leader's departure); its id is never reused.
func LeaveGuild(cur realm) {
	p := mustPlayer(cur.Previous().Address())
	gid := p.GuildID
	if gid == 0 {
		panic("tavernwall: not in a guild")
	}
	g := guildByID(gid)
	if g != nil {
		rollPlayerSeason(p)
		rollGuildSeason(g)
		g.Members--
		g.PixelsStanding -= standingNow(p)
	}
	p.GuildID = 0
	chain.Emit("GuildLeave",
		"guild", u32toa(gid),
		"player", p.Addr.String(),
	)
}

// --- stencils ---------------------------------------------------------------

// hexVal decodes one lowercase/uppercase hex digit to 0..15.
func hexVal(c byte) (int, bool) {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0'), true
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10, true
	case c >= 'A' && c <= 'F':
		return int(c-'A') + 10, true
	}
	return 0, false
}

func (g *Guild) hasStencil() bool {
	return g.StencilW > 0 && g.StencilH > 0 && len(g.StencilHex) == g.StencilW*g.StencilH
}

// stencilTargetAt returns the stencil's target color at wall pixel (x,y) and
// whether that pixel is a non-blank target cell of this guild's stencil. Color
// 0 in a stencil is "transparent" (not a target), so a blank background never
// counts toward the stencil quest.
func stencilTargetAt(g *Guild, x, y int) (int, bool) {
	if g == nil || !g.hasStencil() {
		return 0, false
	}
	if x < g.StencilX || x >= g.StencilX+g.StencilW ||
		y < g.StencilY || y >= g.StencilY+g.StencilH {
		return 0, false
	}
	idx := (y-g.StencilY)*g.StencilW + (x - g.StencilX)
	v, ok := hexVal(g.StencilHex[idx])
	if !ok || v == 0 {
		return 0, false
	}
	return v, true
}

// trackStencilMatch credits the caller's daily stencil-match counter when a
// direct paint reproduces their guild's stencil target at that pixel. Called
// from Paint/PaintMany. No-op for guildless players or guilds without a stencil.
func trackStencilMatch(p *Player, x, y, color int) {
	if p.GuildID == 0 {
		return
	}
	g := guildByID(p.GuildID)
	if target, ok := stencilTargetAt(g, x, y); ok && target == color {
		p.DayStencilMatch++
	}
}

// SetStencil places or replaces the guild's stencil. Only the guild leader may
// call it. w,h are 1..StencilMaxDim; the stencil must fit on the wall. packedHex
// is one hex digit per cell, row-major, length w*h; each digit is a wall color
// 0..15 (0 = transparent).
func SetStencil(cur realm, x, y, w, h int, packedHex string) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())

	g := guildByID(p.GuildID)
	if g == nil {
		panic("tavernwall: create or join a guild first")
	}
	if g.Leader != p.ID {
		panic("tavernwall: only the guild leader can set the stencil")
	}
	if w < 1 || h < 1 || w > settings.StencilMaxDim || h > settings.StencilMaxDim {
		panic("tavernwall: stencil dimensions out of range")
	}
	if !inWall(x, y) || !inWall(x+w-1, y+h-1) {
		panic("tavernwall: stencil does not fit on the wall")
	}
	if len(packedHex) != w*h {
		panic("tavernwall: stencil hex length must equal w*h")
	}
	for i := 0; i < len(packedHex); i++ {
		if _, ok := hexVal(packedHex[i]); !ok {
			panic("tavernwall: stencil hex must be hex digits 0-9a-f")
		}
	}

	g.StencilX, g.StencilY, g.StencilW, g.StencilH = x, y, w, h
	g.StencilHex = packedHex

	chain.Emit("Stencil",
		"guild", u32toa(g.ID),
		"x", itoa(x), "y", itoa(y),
		"w", itoa(w), "h", itoa(h),
	)
}

// --- guild read API ---------------------------------------------------------

// GuildJSON returns one guild's public info, or {"found":false}.
func GuildJSON(id uint32) string {
	g := guildByID(id)
	if g == nil {
		return `{"found":false}`
	}
	var b strings.Builder
	b.WriteString(`{"found":true,"id":`)
	b.WriteString(u32toa(g.ID))
	b.WriteString(`,"name":`)
	b.WriteString(jsonString(g.Name))
	b.WriteString(`,"bannerColor":`)
	b.WriteString(u32toa(g.BannerColor))
	b.WriteString(`,"members":`)
	b.WriteString(itoa(g.Members))
	b.WriteString(`,"pixelsStanding":`)
	b.WriteString(i64toa(guildStandingNow(g)))
	b.WriteString(`,"createdSeason":`)
	b.WriteString(itoa(g.CreatedSeason))

	b.WriteString(`,"leader":`)
	if int(g.Leader) < len(players) && players[g.Leader] != nil {
		lp := players[g.Leader]
		b.WriteString(`{"id":`)
		b.WriteString(u32toa(lp.ID))
		b.WriteString(`,"name":`)
		b.WriteString(jsonString(lp.Name))
		b.WriteString(`,"addr":`)
		b.WriteString(jsonString(lp.Addr.String()))
		b.WriteByte('}')
	} else {
		b.WriteString("null")
	}

	b.WriteString(`,"stencil":`)
	if g.hasStencil() {
		b.WriteString(`{"x":`)
		b.WriteString(itoa(g.StencilX))
		b.WriteString(`,"y":`)
		b.WriteString(itoa(g.StencilY))
		b.WriteString(`,"w":`)
		b.WriteString(itoa(g.StencilW))
		b.WriteString(`,"h":`)
		b.WriteString(itoa(g.StencilH))
		b.WriteString(`,"hex":`)
		b.WriteString(jsonString(g.StencilHex))
		b.WriteByte('}')
	} else {
		b.WriteString("null")
	}
	b.WriteByte('}')
	return b.String()
}

// GuildList returns all guilds ordered by pixels standing (highest first).
func GuildList() string {
	ids := make([]uint32, 0, len(guilds)-1)
	for id := uint32(1); id < uint32(len(guilds)); id++ {
		if guilds[id] != nil {
			ids = append(ids, id)
		}
	}
	sortGuildIDs(ids)

	var b strings.Builder
	b.WriteString(`{"guilds":[`)
	for i, id := range ids {
		if i > 0 {
			b.WriteByte(',')
		}
		g := guilds[id]
		b.WriteString(`{"id":`)
		b.WriteString(u32toa(g.ID))
		b.WriteString(`,"name":`)
		b.WriteString(jsonString(g.Name))
		b.WriteString(`,"bannerColor":`)
		b.WriteString(u32toa(g.BannerColor))
		b.WriteString(`,"members":`)
		b.WriteString(itoa(g.Members))
		b.WriteString(`,"pixelsStanding":`)
		b.WriteString(i64toa(guildStandingNow(g)))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// sortGuildIDs orders ids by current-season standing desc, then id asc
// (deterministic).
func sortGuildIDs(ids []uint32) {
	sortByLess(ids, func(x, y uint32) bool {
		a, b := guilds[x], guilds[y]
		sa, sb := guildStandingNow(a), guildStandingNow(b)
		if sa != sb {
			return sa > sb
		}
		return a.ID < b.ID
	})
}
