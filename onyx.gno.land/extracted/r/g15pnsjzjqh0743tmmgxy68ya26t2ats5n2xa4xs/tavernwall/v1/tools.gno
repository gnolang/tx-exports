package tavernwall

import (
	"chain"
	"sort"
)

// Tools spend ale points (not charges) and are gated by block-time cooldowns.
// Tool-painted pixels update the wall, ownership and standing counters and emit
// events, but do NOT award paint points or count toward the daily "paint"
// quest, so tools can't be used to farm points.

// UseRecharge refills all paint charges. Costs RechargeCost points, usable once
// per RechargeCooldownSeconds.
func UseRecharge(cur realm) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	if p.LastRecharge != 0 && now < p.LastRecharge+settings.RechargeCooldownSeconds {
		panic("tavernwall: recharge is cooling down")
	}
	spendPoints(p, settings.RechargeCost)
	p.Charges = p.MaxCharges
	p.LastRefill = now
	p.LastRecharge = now
	p.DayToolUsed = true

	chain.Emit("Recharge", "player", p.Addr.String())
}

// UseBomb paints a 3x3 block centered on (x,y) in the player's last-used color.
// Costs BombCost points. Cooldowns are per aligned 4x4 cell: after a bomb
// centered in a cell, no bomb may be centered in that same cell for
// BombCooldownSeconds. Off-wall and actively-shielded pixels are skipped.
func UseBomb(cur realm, x, y int) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	if !inWall(x, y) {
		panic("tavernwall: coordinate off the wall")
	}
	cx, cy := shieldCellOf(x, y)
	if c, ok := getCell(cx, cy); ok && now < c.BombUntil {
		panic("tavernwall: this area is cooling down from a recent bomb")
	}
	spendPoints(p, settings.BombCost)

	color := int(p.LastColor)
	r := settings.BombReach
	painted := 0
	for dy := -r; dy <= r; dy++ {
		for dx := -r; dx <= r; dx++ {
			px, py := x+dx, y+dy
			if !inWall(px, py) {
				continue
			}
			if _, shielded := shieldOwnerAt(px, py, now); shielded {
				continue // shielded pixels are skipped
			}
			seq := paintPixel(p.ID, px, py, color)
			p.PixelsPainted++
			feed.push(feedEntry{Kind: "bomb", X: px, Y: py, Color: color, Player: p.ID, Seq: seq, Time: now})
			painted++
		}
	}
	c, _ := getCell(cx, cy)
	c.BombUntil = now + settings.BombCooldownSeconds
	putCell(cx, cy, c) // overwrites the cell's fixed bytes: repeats add ~0 bytes
	p.DayToolUsed = true

	chain.Emit("Bomb",
		"player", p.Addr.String(),
		"x", itoa(x), "y", itoa(y),
		"color", itoa(color),
		"painted", itoa(painted),
	)
}

// UseShield protects one aligned 4x4 cell (cellX, cellY) for ShieldSeconds.
// Costs ShieldCost points. The cell can't be re-shielded until
// ShieldRecooldownSeconds after the previous shield ends.
func UseShield(cur realm, cellX, cellY int) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	cellsPerSide := settings.WallSize / settings.ShieldCellSize
	if cellX < 0 || cellX >= cellsPerSide || cellY < 0 || cellY >= cellsPerSide {
		panic("tavernwall: shield cell out of range")
	}
	if c, ok := getCell(cellX, cellY); ok {
		if now < c.ExpiresAt {
			panic("tavernwall: cell is already shielded")
		}
		if now < c.ReshieldAt {
			panic("tavernwall: cell is cooling down and can't be re-shielded yet")
		}
	}
	spendPoints(p, settings.ShieldCost)

	expires := now + settings.ShieldSeconds
	c, _ := getCell(cellX, cellY)
	c.ExpiresAt = expires
	c.ReshieldAt = expires + settings.ShieldRecooldownSeconds
	c.Owner = p.ID
	putCell(cellX, cellY, c) // overwrites the cell's fixed bytes: repeats add ~0 bytes
	p.DayToolUsed = true
	bumpVersion()

	chain.Emit("Shield",
		"player", p.Addr.String(),
		"cellX", itoa(cellX), "cellY", itoa(cellY),
		"expiresAt", i64toa(expires),
	)
}

// snapItem pairs a within-chunk pixel location with its paint sequence, for
// deterministic oldest-first ordering.
type snapItem struct {
	ch   Chunk
	li   int
	x, y int
	seq  uint32
}

type snapSorter []snapItem

func (s snapSorter) Len() int      { return len(s) }
func (s snapSorter) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s snapSorter) Less(i, j int) bool {
	// strictly by paint sequence; seq is a unique global counter, so this is a
	// total order and the result is fully deterministic.
	return s[i].seq < s[j].seq
}

// UseSnap resets the oldest-painted half (SnapBlockSize*SnapBlockSize/2 = 32
// pixels) of one aligned 8x8 block to blank, by paint sequence. Costs SnapCost
// points, once per player per day. Actively-shielded pixels are skipped (never
// reset and not counted among the candidates). Fully deterministic.
func UseSnap(cur realm, blockX, blockY int) {
	now := nowUnix()
	ensureSeason(now)
	p := mustPlayer(cur.Previous().Address())
	rollDay(p, now)

	blocksPerSide := settings.WallSize / settings.SnapBlockSize
	if blockX < 0 || blockX >= blocksPerSide || blockY < 0 || blockY >= blocksPerSide {
		panic("tavernwall: snap block out of range")
	}
	if p.LastSnapDay == dayOf(now) {
		panic("tavernwall: snap already used today")
	}

	// collect painted, non-shielded candidate pixels in the block
	bs := settings.SnapBlockSize
	x0, y0 := blockX*bs, blockY*bs
	cands := make([]snapItem, 0, bs*bs)
	for dy := 0; dy < bs; dy++ {
		for dx := 0; dx < bs; dx++ {
			px, py := x0+dx, y0+dy
			ci := chunkIndexOf(px, py)
			if !chunkIsCurrent(ci) {
				continue // never painted, or stale from a past season (blank)
			}
			ch := chunks[ci]
			lx, ly := localOf(px, py)
			li := ly*settings.ChunkSize + lx
			s := ch.seqAt(li)
			if s == 0 {
				continue // never painted
			}
			if _, shielded := shieldOwnerAt(px, py, now); shielded {
				continue // shielded pixels are skipped
			}
			cands = append(cands, snapItem{ch: ch, li: li, x: px, y: py, seq: s})
		}
	}

	spendPoints(p, settings.SnapCost)
	p.LastSnapDay = dayOf(now)
	p.DayToolUsed = true

	// oldest half, by sequence
	sort.Sort(snapSorter(cands))
	half := (bs * bs) / 2 // 32
	if half > len(cands) {
		half = len(cands)
	}
	for i := 0; i < half; i++ {
		resetPixel(cands[i].ch, cands[i].li)
	}
	if half > 0 {
		bumpVersion()
	}

	chain.Emit("Snap",
		"player", p.Addr.String(),
		"blockX", itoa(blockX), "blockY", itoa(blockY),
		"reset", itoa(half),
	)
}

// resetPixel clears a pixel back to blank (color 0, unowned, seq 0) and updates
// the displaced owner's standing counter. It overwrites existing bytes only, so
// no chunk storage is freed (keeping the storage-deposit refund rule).
func resetPixel(ch Chunk, li int) {
	old := ch.ownerAt(li)
	lx := li % settings.ChunkSize
	ly := li / settings.ChunkSize
	ch.setColor(lx, ly, 0)
	ch.setOwner(li, 0)
	ch.setSeq(li, 0)
	if old != 0 {
		adjustStanding(old, -1)
	}
}
