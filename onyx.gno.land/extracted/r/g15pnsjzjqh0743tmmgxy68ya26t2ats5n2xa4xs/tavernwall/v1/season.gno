package tavernwall

import (
	"chain"
	"strings"
)

// Seasons run for SeasonSeconds. Once the end time passes, ANYONE may call
// EndSeason, which:
//
//  1. snapshots the final wall plus the top players and guilds into an archive,
//  2. applies any pending settings queued via SetNextSeasonSettings, and
//  3. advances the season window.
//
// EndSeason does NO loop over players and NO wall reset, so its cost is bounded
// and independent of how many players or painted pixels there are. Instead:
//
//   - Survival rewards are CLAIM-BASED: a player's standing is frozen per season
//     (see rollPlayerSeason) and redeemed later with ClaimSeasonRewards.
//   - The wall reset is LAZY: a chunk is cleared in place the first time it is
//     painted in the new season (see liveChunk), keyed by season number.
//
// Nothing is ever freed — bytes are only overwritten — so the storage-deposit
// refund rule holds. Settings are fixed for a season's duration, so the rules in
// force are auditable and each archive records the season they governed. Shield
// and bomb-cooldown records (one per aligned 4x4 cell, at most 1,024, reused in
// place) are left as-is across the boundary: all of a 7-day season's
// shields/cooldowns have long expired by the time it ends, so stale values are
// inert (reads ignore expired ones) and need no sweep.

func isAdmin(cur realm) bool { return cur.Previous().Address() == admin }

func assertAdmin(cur realm) {
	if !isAdmin(cur) {
		panic("tavernwall: admin only")
	}
}

// EndSeason finalizes the current season and starts the next. It is permission-
// less: ANYONE may call it, but ONLY once the season's end time has passed. No
// one — not even the admin — can end a season early. (The admin keeps only
// SetNextSeasonSettings.)
func EndSeason(cur realm) {
	now := nowUnix()
	if !seasonStarted {
		panic("tavernwall: the season has not started yet")
	}
	if now < season.EndTime {
		panic("tavernwall: the season has not ended yet")
	}

	// snapshot the finished season (read-only scans; survival is claimed later).
	arch := SeasonArchive{
		Number:     season.Number,
		StartTime:  season.StartTime,
		EndTime:    now,
		WallHex:    WallHex(),
		TopPlayers: topPlayersByPoints(10),
		TopGuilds:  topGuildsByStanding(10),
	}
	archives = append(archives, arch)

	// apply any queued settings change at the boundary.
	if pendingSettings != nil {
		settings = *pendingSettings
		pendingSettings = nil
	}

	// advance the window. The wall and all standing counters now read as the
	// new (blank / zero) season lazily; nothing is looped here.
	season.Number++
	season.StartTime = now
	season.EndTime = now + settings.SeasonSeconds
	bumpVersion()

	chain.Emit("SeasonEnd",
		"number", itoa(arch.Number),
		"nextNumber", itoa(season.Number),
	)
}

// ClaimSeasonRewards pays the caller their survival reward for a finished
// season: SurvivalPerPixel points per pixel they still held when it ended. The
// standing snapshot is frozen lazily (rollPlayerSeason) the first time the
// player acts in a later season, or on this call. Only the most recently ended
// season is claimable, and only once — claim before the next season ends.
func ClaimSeasonRewards(cur realm, seasonNum int) {
	p := mustPlayer(cur.Previous().Address())
	rollPlayerSeason(p) // freeze any standing left over from an ended season

	if seasonNum <= 0 || p.ClaimableSeason != seasonNum || p.ClaimableStanding <= 0 {
		panic("tavernwall: nothing to claim for that season")
	}
	reward := p.ClaimableStanding * settings.SurvivalPerPixel
	p.Points += reward
	claimed := p.ClaimableStanding
	p.ClaimableStanding = 0
	p.ClaimableSeason = 0

	chain.Emit("SeasonReward",
		"player", p.Addr.String(),
		"season", itoa(seasonNum),
		"pixels", i64toa(claimed),
		"points", i64toa(reward),
	)
}

// topPlayersByPoints returns up to n players as archive rows, highest points
// first (id ascending breaks ties for determinism).
func topPlayersByPoints(n int) []archiveRow {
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
	return takeRows(ids, n, func(id uint32) archiveRow {
		p := players[id]
		return archiveRow{ID: p.ID, Name: p.Name, Score: p.Points}
	})
}

// topGuildsByStanding returns up to n guilds as archive rows, highest standing
// first (id ascending breaks ties).
func topGuildsByStanding(n int) []archiveRow {
	ids := make([]uint32, 0, len(guilds)-1)
	for id := uint32(1); id < uint32(len(guilds)); id++ {
		if guilds[id] != nil {
			ids = append(ids, id)
		}
	}
	sortGuildIDs(ids)
	return takeRows(ids, n, func(id uint32) archiveRow {
		g := guilds[id]
		return archiveRow{ID: g.ID, Name: g.Name, Score: guildStandingNow(g)}
	})
}

func takeRows(ids []uint32, n int, row func(uint32) archiveRow) []archiveRow {
	if n > len(ids) {
		n = len(ids)
	}
	out := make([]archiveRow, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, row(ids[i]))
	}
	return out
}

// SetNextSeasonSettings queues a settings change applied at the next EndSeason.
// Admin only. Pass a value <= 0 to leave that field unchanged. seasonDays sets
// the next season's length in days.
func SetNextSeasonSettings(cur realm, seasonDays, dailyCap, startMaxCharges, refillSeconds int) {
	assertAdmin(cur)
	ns := settings // copy
	if seasonDays > 0 {
		ns.SeasonSeconds = int64(seasonDays) * 24 * 60 * 60
	}
	if dailyCap > 0 {
		ns.DailyPointCap = dailyCap
	}
	if startMaxCharges > 0 {
		ns.StartMaxCharges = startMaxCharges
	}
	if refillSeconds > 0 {
		ns.RefillSeconds = int64(refillSeconds)
	}
	pendingSettings = &ns

	chain.Emit("NextSeasonSettings", "admin", admin.String())
}

// --- archive read API -------------------------------------------------------

// SeasonArchiveJSON returns one archived season by number, or {"found":false}.
// It includes the full packed wall hex of that season plus the top rows.
func SeasonArchiveJSON(number int) string {
	for i := range archives {
		if archives[i].Number != number {
			continue
		}
		a := archives[i]
		var b strings.Builder
		b.WriteString(`{"found":true,"number":`)
		b.WriteString(itoa(a.Number))
		b.WriteString(`,"start":`)
		b.WriteString(i64toa(a.StartTime))
		b.WriteString(`,"end":`)
		b.WriteString(i64toa(a.EndTime))
		b.WriteString(`,"wallHex":`)
		b.WriteString(jsonString(a.WallHex))
		b.WriteString(`,"topPlayers":`)
		writeArchiveRows(&b, a.TopPlayers)
		b.WriteString(`,"topGuilds":`)
		writeArchiveRows(&b, a.TopGuilds)
		b.WriteByte('}')
		return b.String()
	}
	return `{"found":false}`
}

// SeasonArchives lists the archived season numbers (ascending).
func SeasonArchives() string {
	var b strings.Builder
	b.WriteString(`{"archives":[`)
	for i := range archives {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(itoa(archives[i].Number))
	}
	b.WriteString(`]}`)
	return b.String()
}

func writeArchiveRows(b *strings.Builder, rows []archiveRow) {
	b.WriteByte('[')
	for i, r := range rows {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":`)
		b.WriteString(u32toa(r.ID))
		b.WriteString(`,"name":`)
		b.WriteString(jsonString(r.Name))
		b.WriteString(`,"score":`)
		b.WriteString(i64toa(r.Score))
		b.WriteByte('}')
	}
	b.WriteByte(']')
}
