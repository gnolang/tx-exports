package tavernwall

import (
	"sort"
	"strings"
)

// The read API returns compact JSON strings for the frontend to fetch cheaply
// over vm/qeval. Everything user-controlled is escaped via jsonString.
//
// Note on names: the player/season/settings read functions are PlayerJSON,
// SeasonJSON and SettingsJSON because Go forbids a function and a type sharing
// a name in one package (the Player/Season/Settings types already exist). The
// frontend config maps the logical names to these.

// idSorter adapts a []uint32 to sort.Interface with a custom less function
// (gno's sort has no sort.Slice).
type idSorter struct {
	ids  []uint32
	less func(a, b uint32) bool
}

func (s idSorter) Len() int           { return len(s.ids) }
func (s idSorter) Less(i, j int) bool { return s.less(s.ids[i], s.ids[j]) }
func (s idSorter) Swap(i, j int)      { s.ids[i], s.ids[j] = s.ids[j], s.ids[i] }

// sortByLess sorts ids in place by the given less function (gno's sort has no
// sort.Slice).
func sortByLess(ids []uint32, less func(a, b uint32) bool) {
	sort.Sort(idSorter{ids, less})
}

// Version returns the global paint sequence. The frontend polls this every
// block and only refetches wall data when it changes.
func Version() int64 { return int64(seqCounter) }

// Admin returns the realm admin's bech32 address. The admin is the deployer,
// captured at package init via chain/runtime/unsafe.OriginCaller(). Exposed so
// the deployer address can be verified on-chain after a deploy.
func Admin() string { return admin.String() }

// WallHex returns the packed 4-bit colors of the whole wall as hex: the 64
// chunks concatenated in chunk-index order (chunk ci covers the 16x16 block at
// cx=ci%8, cy=ci/8), each chunk row-major. 64 * 256 = 16384 hex chars.
// Unallocated (never-painted) chunks are emitted as all-blank.
func WallHex() string {
	var b strings.Builder
	b.Grow(settings.NumChunks * 256)
	blank := strings.Repeat("0", 256)
	for ci := 0; ci < settings.NumChunks; ci++ {
		if chunkIsCurrent(ci) {
			b.WriteString(chunks[ci].hex())
		} else {
			// never painted, or stale from a past season (lazy reset): blank
			b.WriteString(blank)
		}
	}
	return b.String()
}

// ChunkInfo returns owner ids and paint sequences for one chunk, plus a small
// legend mapping the distinct owner ids present to their name/guild, so the UI
// can show "painter, guild, block" on hover without extra round-trips.
func ChunkInfo(cx, cy int) string {
	if cx < 0 || cx >= settings.ChunksPerSide || cy < 0 || cy >= settings.ChunksPerSide {
		panic("tavernwall: chunk out of range")
	}
	ci := cy*settings.ChunksPerSide + cx

	var b strings.Builder
	b.WriteString(`{"cx":`)
	b.WriteString(itoa(cx))
	b.WriteString(`,"cy":`)
	b.WriteString(itoa(cy))

	if !chunkIsCurrent(ci) {
		// never painted, or stale from a past season (lazy reset): blank
		b.WriteString(`,"colors":"","owners":[],"seqs":[],"players":{}}`)
		return b.String()
	}
	ch := chunks[ci]

	b.WriteString(`,"colors":`)
	b.WriteString(jsonString(ch.hex()))

	b.WriteString(`,"owners":[`)
	seen := map[uint32]bool{}
	distinct := []uint32{}
	for i := 0; i < 256; i++ {
		if i > 0 {
			b.WriteByte(',')
		}
		o := ch.ownerAt(i)
		b.WriteString(u32toa(o))
		if o != 0 && !seen[o] {
			seen[o] = true
			distinct = append(distinct, o)
		}
	}
	b.WriteString(`],"seqs":[`)
	for i := 0; i < 256; i++ {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(u32toa(ch.seqAt(i)))
	}
	b.WriteString(`],"players":{`)
	sort.Sort(idSorter{distinct, func(a, b uint32) bool { return a < b }})
	for k, id := range distinct {
		if k > 0 {
			b.WriteByte(',')
		}
		p := players[id]
		b.WriteByte('"')
		b.WriteString(u32toa(id))
		b.WriteString(`":{"name":`)
		b.WriteString(jsonString(p.Name))
		b.WriteString(`,"guild":`)
		b.WriteString(u32toa(p.GuildID))
		b.WriteString(`,"addr":`)
		b.WriteString(jsonString(p.Addr.String()))
		b.WriteByte('}')
	}
	b.WriteString(`}}`)
	return b.String()
}

// displayCharges computes a player's current charges for read-only display
// without mutating state (qeval is read-only, but we keep it pure anyway).
func displayCharges(p *Player, now int64) int {
	if p.Charges >= p.MaxCharges {
		return p.MaxCharges
	}
	if p.RefillSeconds <= 0 {
		return p.MaxCharges
	}
	elapsed := now - p.LastRefill
	if elapsed <= 0 {
		return p.Charges
	}
	c := p.Charges + int(elapsed/p.RefillSeconds)
	if c > p.MaxCharges {
		c = p.MaxCharges
	}
	return c
}

// nextRefillIn returns seconds until the next charge, or 0 if already full.
func nextRefillIn(p *Player, now int64) int64 {
	if displayCharges(p, now) >= p.MaxCharges || p.RefillSeconds <= 0 {
		return 0
	}
	elapsed := now - p.LastRefill
	rem := p.RefillSeconds - (elapsed % p.RefillSeconds)
	if rem < 0 {
		rem = 0
	}
	return rem
}

func writePlayerJSON(b *strings.Builder, p *Player, now int64) {
	b.WriteString(`{"id":`)
	b.WriteString(u32toa(p.ID))
	b.WriteString(`,"name":`)
	b.WriteString(jsonString(p.Name))
	b.WriteString(`,"addr":`)
	b.WriteString(jsonString(p.Addr.String()))
	b.WriteString(`,"brush":`)
	b.WriteString(boolStr(p.IsBrush))
	b.WriteString(`,"guild":`)
	b.WriteString(u32toa(p.GuildID))
	b.WriteString(`,"title":`)
	b.WriteString(jsonString(p.Title))
	b.WriteString(`,"points":`)
	b.WriteString(i64toa(p.Points))
	b.WriteString(`,"charges":`)
	b.WriteString(itoa(displayCharges(p, now)))
	b.WriteString(`,"maxCharges":`)
	b.WriteString(itoa(p.MaxCharges))
	b.WriteString(`,"refillSeconds":`)
	b.WriteString(i64toa(p.RefillSeconds))
	b.WriteString(`,"nextRefillIn":`)
	b.WriteString(i64toa(nextRefillIn(p, now)))
	b.WriteString(`,"bagLevel":`)
	b.WriteString(itoa(p.BagLevel))
	b.WriteString(`,"refillLevel":`)
	b.WriteString(itoa(p.RefillLevel))
	b.WriteString(`,"accentUnlocked":`)
	b.WriteString(boolStr(p.AccentUnlocked))
	b.WriteString(`,"accent":`)
	b.WriteString(u32toa(p.Accent))
	b.WriteString(`,"badgeSlots":`)
	b.WriteString(itoa(p.BadgeSlots))
	b.WriteString(`,"pixelsPainted":`)
	b.WriteString(i64toa(p.PixelsPainted))
	b.WriteString(`,"pixelsStanding":`)
	b.WriteString(i64toa(standingNow(p)))
	b.WriteString(`,"claimableStanding":`)
	b.WriteString(i64toa(p.ClaimableStanding))
	b.WriteString(`,"claimableSeason":`)
	b.WriteString(itoa(p.ClaimableSeason))
	b.WriteString(`,"dayPoints":`)
	b.WriteString(itoa(p.DayPoints))
	b.WriteString(`,"dayPixels":`)
	b.WriteString(itoa(p.DayPixels))
	b.WriteString(`,"dailyCap":`)
	b.WriteString(itoa(settings.DailyPointCap))
	b.WriteString(`,"joinedSeason":`)
	b.WriteString(itoa(p.JoinedSeason))
	b.WriteByte('}')
}

// PlayerJSON returns the profile JSON for an address, or {"found":false} if the
// address is not registered.
func PlayerJSON(addr string) string {
	p, ok := playerByAddr(address(addr))
	if !ok {
		return `{"found":false}`
	}
	var b strings.Builder
	writePlayerJSON(&b, p, nowUnix())
	return b.String()
}

const leaderboardPageSize = 20

// Leaderboard returns a page of players ranked by kind ("points" or
// "standing"), highest first. page is 0-based.
func Leaderboard(kind string, page int) string {
	ids := make([]uint32, 0, len(players)-1)
	for id := uint32(1); id < uint32(len(players)); id++ {
		ids = append(ids, id)
	}
	switch kind {
	case "standing":
		sort.Sort(idSorter{ids, func(x, y uint32) bool {
			a, b := players[x], players[y]
			sa, sb := standingNow(a), standingNow(b)
			if sa != sb {
				return sa > sb
			}
			return a.ID < b.ID
		}})
	default:
		kind = "points"
		sort.Sort(idSorter{ids, func(x, y uint32) bool {
			a, b := players[x], players[y]
			if a.Points != b.Points {
				return a.Points > b.Points
			}
			return a.ID < b.ID
		}})
	}

	if page < 0 {
		page = 0
	}
	start := page * leaderboardPageSize
	end := start + leaderboardPageSize
	total := len(ids)
	if start > total {
		start = total
	}
	if end > total {
		end = total
	}

	var b strings.Builder
	b.WriteString(`{"kind":`)
	b.WriteString(jsonString(kind))
	b.WriteString(`,"page":`)
	b.WriteString(itoa(page))
	b.WriteString(`,"total":`)
	b.WriteString(itoa(total))
	b.WriteString(`,"rows":[`)
	for i := start; i < end; i++ {
		if i > start {
			b.WriteByte(',')
		}
		p := players[ids[i]]
		b.WriteString(`{"rank":`)
		b.WriteString(itoa(i + 1))
		b.WriteString(`,"id":`)
		b.WriteString(u32toa(p.ID))
		b.WriteString(`,"name":`)
		b.WriteString(jsonString(p.Name))
		b.WriteString(`,"addr":`)
		b.WriteString(jsonString(p.Addr.String()))
		b.WriteString(`,"guild":`)
		b.WriteString(u32toa(p.GuildID))
		b.WriteString(`,"points":`)
		b.WriteString(i64toa(p.Points))
		b.WriteString(`,"standing":`)
		b.WriteString(i64toa(standingNow(p)))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// Feed returns up to the last 200 events, newest first.
func Feed() string {
	entries := feed.recent(200)
	var b strings.Builder
	b.WriteString(`{"feed":[`)
	for i, e := range entries {
		if i > 0 {
			b.WriteByte(',')
		}
		name := ""
		addr := ""
		if e.Player != 0 && int(e.Player) < len(players) {
			name = players[e.Player].Name
			addr = players[e.Player].Addr.String()
		}
		b.WriteString(`{"kind":`)
		b.WriteString(jsonString(e.Kind))
		b.WriteString(`,"x":`)
		b.WriteString(itoa(e.X))
		b.WriteString(`,"y":`)
		b.WriteString(itoa(e.Y))
		b.WriteString(`,"color":`)
		b.WriteString(itoa(e.Color))
		b.WriteString(`,"seq":`)
		b.WriteString(u32toa(e.Seq))
		b.WriteString(`,"time":`)
		b.WriteString(i64toa(e.Time))
		b.WriteString(`,"name":`)
		b.WriteString(jsonString(name))
		b.WriteString(`,"addr":`)
		b.WriteString(jsonString(addr))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// chunksAllocated counts how many chunks hold pixels for the current season
// (stale chunks from a past season read as blank, so they don't count).
func chunksAllocated() int {
	n := 0
	for i := 0; i < settings.NumChunks; i++ {
		if chunkIsCurrent(i) {
			n++
		}
	}
	return n
}

// brushCount counts registered brush realms.
func brushCount() int {
	n := 0
	for id := 1; id < len(players); id++ {
		if players[id].IsBrush {
			n++
		}
	}
	return n
}

// SeasonJSON returns the current season window plus top-level stats for the
// landing page.
func SeasonJSON() string {
	now := nowUnix()
	remaining := season.EndTime - now
	if remaining < 0 {
		remaining = 0
	}
	var b strings.Builder
	b.WriteString(`{"number":`)
	b.WriteString(itoa(season.Number))
	b.WriteString(`,"start":`)
	b.WriteString(i64toa(season.StartTime))
	b.WriteString(`,"end":`)
	b.WriteString(i64toa(season.EndTime))
	b.WriteString(`,"now":`)
	b.WriteString(i64toa(now))
	b.WriteString(`,"remaining":`)
	b.WriteString(i64toa(remaining))
	b.WriteString(`,"paints":`)
	b.WriteString(i64toa(int64(seqCounter)))
	b.WriteString(`,"painters":`)
	b.WriteString(itoa(len(players) - 1))
	b.WriteString(`,"brushes":`)
	b.WriteString(itoa(brushCount()))
	b.WriteString(`,"guilds":`)
	b.WriteString(itoa(guildCount()))
	b.WriteString(`,"chunksUsed":`)
	b.WriteString(itoa(chunksAllocated()))
	b.WriteByte('}')
	return b.String()
}

// Shields returns the currently-active shields as JSON (cells whose shield has
// not yet expired), for the frontend overlay.
func Shields() string {
	now := nowUnix()
	var b strings.Builder
	b.WriteString(`{"shields":[`)
	first := true
	cellsPerSide := settings.WallSize / settings.ShieldCellSize
	for cy := 0; cy < cellsPerSide; cy++ {
		for cx := 0; cx < cellsPerSide; cx++ {
			s, ok := getCell(cx, cy)
			if !ok || now >= s.ExpiresAt {
				continue // never touched, or expired
			}
			if !first {
				b.WriteByte(',')
			}
			first = false
			b.WriteString(`{"cell":`)
			b.WriteString(jsonString(coordKey(cx, cy)))
			b.WriteString(`,"owner":`)
			b.WriteString(u32toa(s.Owner))
			b.WriteString(`,"expiresAt":`)
			b.WriteString(i64toa(s.ExpiresAt))
			b.WriteByte('}')
		}
	}
	b.WriteString(`]}`)
	return b.String()
}

// SettingsJSON returns the active settings as JSON (named SettingsJSON to avoid
// clashing with the Settings type).
func SettingsJSON() string {
	s := settings
	var b strings.Builder
	b.WriteString(`{"wallSize":`)
	b.WriteString(itoa(s.WallSize))
	b.WriteString(`,"chunkSize":`)
	b.WriteString(itoa(s.ChunkSize))
	b.WriteString(`,"startMaxCharges":`)
	b.WriteString(itoa(s.StartMaxCharges))
	b.WriteString(`,"refillSeconds":`)
	b.WriteString(i64toa(s.RefillSeconds))
	b.WriteString(`,"pointsPerPaint":`)
	b.WriteString(itoa(s.PointsPerPaint))
	b.WriteString(`,"dailyPointCap":`)
	b.WriteString(itoa(s.DailyPointCap))
	b.WriteString(`,"seasonSeconds":`)
	b.WriteString(i64toa(s.SeasonSeconds))
	b.WriteString(`,"wallColorMax":`)
	b.WriteString(itoa(s.WallColorMax))
	b.WriteString(`,"rechargeCost":`)
	b.WriteString(i64toa(s.RechargeCost))
	b.WriteString(`,"bombCost":`)
	b.WriteString(i64toa(s.BombCost))
	b.WriteString(`,"shieldCost":`)
	b.WriteString(i64toa(s.ShieldCost))
	b.WriteString(`,"snapCost":`)
	b.WriteString(i64toa(s.SnapCost))
	b.WriteByte('}')
	return b.String()
}
