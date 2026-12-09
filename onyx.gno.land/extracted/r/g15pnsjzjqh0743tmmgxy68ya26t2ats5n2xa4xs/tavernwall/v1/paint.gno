package tavernwall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
)

// --- registration -----------------------------------------------------------

// Register creates a player for the calling address. name must be 3-20 chars of
// a-z, 0-9, '_' or '-', and unique. guildID is 0 for no guild, or an existing
// guild id to join on registration. inviter is optional: the bech32 address of
// an existing player who invited you (recorded for the invite bonus).
func Register(cur realm, name string, guildID uint32, inviter string) {
	now := nowUnix()
	ensureSeason(now)

	caller := cur.Previous()
	addr := caller.Address()
	if _, ok := playerByAddr(addr); ok {
		panic("tavernwall: already registered")
	}
	lower := validateName(name)
	if nameTaken(lower) {
		panic("tavernwall: name already taken")
	}

	isBrush := caller.PkgPath() != ""
	p := newPlayer(addr, name, lower, isBrush, now)

	if guildID != 0 {
		joinGuildInternal(p, guildID)
	}

	if inviter != "" {
		ia := address(inviter)
		if ip, ok := playerByAddr(ia); ok && ip.ID != p.ID {
			p.InvitedBy = ip.ID
		}
	}

	chain.Emit("Register",
		"player", addr.String(),
		"name", name,
		"brush", boolStr(isBrush),
		"season", itoa(season.Number),
	)
}

// validateName checks the charset and length rules and returns the (already
// lowercase) key form. It panics on any violation.
func validateName(name string) string {
	n := len(name)
	if n < 3 || n > 20 {
		panic("tavernwall: name must be 3-20 characters")
	}
	for i := 0; i < n; i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			panic("tavernwall: name may only contain a-z, 0-9, '_' or '-'")
		}
	}
	return name
}

// --- painting ---------------------------------------------------------------

// Paint sets wall pixel (x,y) to color. It costs one charge and earns points
// (subject to the daily cap). Overpainting anyone's pixel is allowed; newest
// paint wins. color must be 0..15; all 16 wall colors are free to everyone.
func Paint(cur realm, x, y, color int) {
	now := nowUnix()
	ensureSeason(now)

	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)
	validateColor(color)
	if !inWall(x, y) {
		panic("tavernwall: coordinate off the wall")
	}
	if owner, ok := shieldOwnerAt(x, y, now); ok && owner != p.ID {
		panic("tavernwall: pixel is shielded")
	}

	spendCharges(p, 1, now)
	seq := paintPixel(p.ID, x, y, color)
	p.LastColor = uint32(color)
	p.PixelsPainted++
	p.DayPixels++
	trackDirectPaint(p, now)
	trackStencilMatch(p, x, y, color)
	awardPoints(p, settings.PointsPerPaint, now)

	emitPaint(p.Addr, x, y, color, seq, now)
}

// PaintMany paints up to 8 pixels in one transaction, each costing a charge.
// The batch is atomic: if any pixel is invalid, or there aren't enough charges
// for the whole batch, nothing is painted. packed is "x,y,color" triples joined
// by ';', e.g. "10,10,5;10,11,5;11,10,6". Useful for brushes and session keys.
func PaintMany(cur realm, packed string) {
	now := nowUnix()
	ensureSeason(now)

	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	xs, ys, cs := parsePacked(packed)
	n := len(xs)
	if n == 0 {
		panic("tavernwall: no pixels to paint")
	}
	if n > 8 {
		panic("tavernwall: PaintMany accepts at most 8 pixels")
	}
	// validate everything up front so the batch is all-or-nothing
	for i := 0; i < n; i++ {
		validateColor(cs[i])
		if !inWall(xs[i], ys[i]) {
			panic("tavernwall: coordinate off the wall")
		}
		if owner, ok := shieldOwnerAt(xs[i], ys[i], now); ok && owner != p.ID {
			panic("tavernwall: pixel is shielded")
		}
	}
	spendCharges(p, n, now)

	for i := 0; i < n; i++ {
		seq := paintPixel(p.ID, xs[i], ys[i], cs[i])
		p.LastColor = uint32(cs[i])
		p.PixelsPainted++
		p.DayPixels++
		trackDirectPaint(p, now)
		trackStencilMatch(p, xs[i], ys[i], cs[i])
		awardPoints(p, settings.PointsPerPaint, now)
		emitPaint(p.Addr, xs[i], ys[i], cs[i], seq, now)
	}
}

// validateColor enforces the wall color range. All 16 wall colors are available
// to every player; the "accent colors" perk is a profile cosmetic, not a wall
// gate.
func validateColor(color int) {
	if color < 0 || color >= settings.WallColorMax {
		panic("tavernwall: color must be 0..15")
	}
}

// paintPixel writes one pixel, bumps the global sequence, and maintains the
// standing counters. Returns the new paint sequence.
func paintPixel(actorID uint32, x, y, color int) uint32 {
	ch := liveChunk(x, y)
	lx, ly := localOf(x, y)
	li := ly*settings.ChunkSize + lx
	old := ch.ownerAt(li)

	seqCounter++
	s := seqCounter
	ch.setColor(lx, ly, color)
	ch.setOwner(li, actorID)
	ch.setSeq(li, s)

	if old != actorID {
		adjustStanding(actorID, +1)
		if old != 0 {
			adjustStanding(old, -1)
		}
	}
	return s
}

// emitPaint records the paint in the live feed and emits the Paint event,
// including the optional via_session flag read from the chain's session info so
// a later UI can show which paints used paint mode.
func emitPaint(addr address, x, y, color int, seq uint32, now int64) {
	feed.push(feedEntry{Kind: "paint", X: x, Y: y, Color: color, Player: lookupID(addr), Seq: seq, Time: now})

	_, _, _, isSession := runtime.GetSessionInfo()
	chain.Emit("Paint",
		"x", itoa(x),
		"y", itoa(y),
		"color", itoa(color),
		"player", addr.String(),
		"seq", u32toa(seq),
		"via_session", boolStr(isSession),
	)
}

func lookupID(addr address) uint32 {
	v := addrIndex.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(uint32)
}

// parsePacked parses "x,y,color;..." into parallel slices. It panics on any
// malformed triple.
func parsePacked(packed string) (xs, ys, cs []int) {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil, nil, nil
	}
	groups := strings.Split(packed, ";")
	for _, g := range groups {
		g = strings.TrimSpace(g)
		if g == "" {
			continue
		}
		parts := strings.Split(g, ",")
		if len(parts) != 3 {
			panic("tavernwall: each pixel must be 'x,y,color'")
		}
		x, err1 := strconv.Atoi(strings.TrimSpace(parts[0]))
		y, err2 := strconv.Atoi(strings.TrimSpace(parts[1]))
		c, err3 := strconv.Atoi(strings.TrimSpace(parts[2]))
		if err1 != nil || err2 != nil || err3 != nil {
			panic("tavernwall: pixel values must be integers")
		}
		xs = append(xs, x)
		ys = append(ys, y)
		cs = append(cs, c)
	}
	return xs, ys, cs
}
