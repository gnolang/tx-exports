package emerge

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v2/emerge_elo"
)

type MatchEntry struct {
	ID         int
	Height     int64
	Player     address
	Callsign   string
	MapID      string
	Mode       string
	Kills      int
	Deaths     int
	BestStreak int
	Score      int
	Won        bool
	NewRating  int
	RatingDiff int
	RoomCode   string
}

var (
	matchLog    []*MatchEntry
	nextMatchID = 1
)

// RecordMatch records a completed Emerge match (Solo vs Bots or Online Room),
// updates the caller's ELO rating and map/mode leaderboards, and mints any newly earned GRC721 achievement skins.
func RecordMatch(cur realm, mapID, mode string, kills, deaths, bestStreak, score int, won bool, roomCode string) string {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	if err := emerge_elo.ValidateMatchStats(mapID, mode, kills, deaths, bestStreak, score); err != nil {
		panic(err)
	}

	caller := cur.Previous().Address()
	p := getOrCreatePlayer(caller)

	// Compute benchmark opponent rating from current active player average (or 1000 baseline).
	oppRating := averageArenaRating()
	newRating, delta := emerge_elo.NextRating(p.Rating, oppRating, p.Matches, won, false, kills, deaths, bestStreak)

	p.Matches++
	if won {
		p.Wins++
		p.MapWins[mapID] = p.MapWins[mapID] + 1
		p.ModeWins[mode] = p.ModeWins[mode] + 1
	}
	p.Kills += kills
	p.Deaths += deaths
	if bestStreak > p.BestStreak {
		p.BestStreak = bestStreak
	}
	p.TotalScore += score
	p.Rating = newRating
	if newRating > p.PeakRating {
		p.PeakRating = newRating
	}
	p.MapKills[mapID] = p.MapKills[mapID] + kills
	p.ModeKills[mode] = p.ModeKills[mode] + kills

	cleanRoom := sanitizeTag(roomCode, 12)
	height := runtime.ChainHeight()

	bountyDone, bountyBonus, bountyTitle := evaluateDailyBounty(p, mapID, mode, kills, deaths, bestStreak, won, cleanRoom)
	finalRating := p.Rating
	finalDelta := delta + bountyBonus

	entry := &MatchEntry{
		ID:         nextMatchID,
		Height:     height,
		Player:     caller,
		Callsign:   p.Callsign,
		MapID:      mapID,
		Mode:       mode,
		Kills:      kills,
		Deaths:     deaths,
		BestStreak: bestStreak,
		Score:      score,
		Won:        won,
		NewRating:  finalRating,
		RatingDiff: finalDelta,
		RoomCode:   cleanRoom,
	}
	nextMatchID++
	matchLog = append(matchLog, entry)

	minted := checkAndMintAchievements(p, mode, kills, bestStreak, won, height)

	chain.Emit(
		"MatchRecorded",
		"match_id", strconv.Itoa(entry.ID),
		"player", caller.String(),
		"map", mapID,
		"mode", mode,
		"kills", strconv.Itoa(kills),
		"deaths", strconv.Itoa(deaths),
		"won", strconv.FormatBool(won),
		"rating", strconv.Itoa(finalRating),
		"delta", strconv.Itoa(finalDelta),
	)

	var b strings.Builder
	b.WriteString(`{"match_id":`)
	b.WriteString(strconv.Itoa(entry.ID))
	b.WriteString(`,"rating":`)
	b.WriteString(strconv.Itoa(finalRating))
	b.WriteString(`,"delta":`)
	b.WriteString(strconv.Itoa(finalDelta))
	b.WriteString(`,"tier":`)
	b.WriteString(jsonQuote(emerge_elo.RankTier(finalRating)))
	b.WriteString(`,"bounty_completed":`)
	b.WriteString(strconv.FormatBool(bountyDone))
	b.WriteString(`,"bounty_bonus":`)
	b.WriteString(strconv.Itoa(bountyBonus))
	b.WriteString(`,"bounty_title":`)
	b.WriteString(jsonQuote(bountyTitle))
	b.WriteString(`,"minted":[`)
	for i, m := range minted {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonQuote(m))
	}
	b.WriteString(`]}`)
	return b.String()
}

func MatchCount() int {
	return len(matchLog)
}

func averageArenaRating() int {
	if len(allPlayers) == 0 {
		return emerge_elo.InitialRating
	}
	sum := 0
	count := 0
	for _, p := range allPlayers {
		if p.Matches > 0 {
			sum += p.Rating
			count++
		}
	}
	if count == 0 {
		return emerge_elo.InitialRating
	}
	return sum / count
}

func sanitizeTag(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	var out strings.Builder
	for i := 0; i < len(s) && out.Len() < maxLen; i++ {
		ch := s[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' {
			out.WriteByte(ch)
		}
	}
	return out.String()
}

// topPlayers returns up to limit players sorted by global rating, map performance, or mode performance.
func topPlayers(filter string, limit int) []*PlayerProfile {
	list := make([]*PlayerProfile, 0, len(allPlayers))
	mapKey := ""
	modeKey := ""
	if strings.HasPrefix(filter, "map:") {
		mapKey = strings.TrimPrefix(filter, "map:")
	} else if strings.HasPrefix(filter, "mode:") {
		modeKey = strings.TrimPrefix(filter, "mode:")
	}

	for _, p := range allPlayers {
		if mapKey != "" && p.MapKills[mapKey] == 0 && p.MapWins[mapKey] == 0 {
			continue
		}
		if modeKey != "" && p.ModeKills[modeKey] == 0 && p.ModeWins[modeKey] == 0 {
			continue
		}
		list = append(list, p)
	}

	// Deterministic insertion sort (descending)
	better := func(a, b *PlayerProfile) bool {
		if mapKey != "" {
			wa, wb := a.MapWins[mapKey], b.MapWins[mapKey]
			if wa != wb {
				return wa > wb
			}
			ka, kb := a.MapKills[mapKey], b.MapKills[mapKey]
			if ka != kb {
				return ka > kb
			}
		} else if modeKey != "" {
			wa, wb := a.ModeWins[modeKey], b.ModeWins[modeKey]
			if wa != wb {
				return wa > wb
			}
			ka, kb := a.ModeKills[modeKey], b.ModeKills[modeKey]
			if ka != kb {
				return ka > kb
			}
		}
		if a.Rating != b.Rating {
			return a.Rating > b.Rating
		}
		if a.TotalScore != b.TotalScore {
			return a.TotalScore > b.TotalScore
		}
		if a.Kills != b.Kills {
			return a.Kills > b.Kills
		}
		return a.Addr.String() < b.Addr.String()
	}

	for i := 1; i < len(list); i++ {
		curP := list[i]
		j := i - 1
		for j >= 0 && better(curP, list[j]) {
			list[j+1] = list[j]
			j--
		}
		list[j+1] = curP
	}

	if len(list) > limit {
		return list[:limit]
	}
	return list
}
