package emerge

import (
	"strconv"
	"strings"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v3/emerge_elo"
)

func jsonQuote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		ch := s[i]
		switch ch {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if ch >= 0x20 {
				b.WriteByte(ch)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

// GetOverviewJSON returns global stats, achievement catalog, top leaderboard, recent matches, and open wagers.
func GetOverviewJSON(filter string) string {
	var b strings.Builder
	b.WriteString(`{"players":`)
	b.WriteString(strconv.Itoa(PlayerCount()))
	b.WriteString(`,"matches":`)
	b.WriteString(strconv.Itoa(MatchCount()))
	b.WriteString(`,"trophies":`)
	b.WriteString(strconv.FormatInt(TrophySupply(), 10))
	b.WriteString(`,"wagered_ugnot":`)
	b.WriteString(strconv.FormatInt(TotalWageredUgnot(), 10))
	b.WriteString(`,"clans_count":`)
	b.WriteString(strconv.Itoa(ClanCount()))
	b.WriteString(`,"daily_bounty":`)
	b.WriteString(GetDailyBountyJSON(""))
	b.WriteString(`,"clans":`)
	b.WriteString(GetClansJSON())
	b.WriteString(`,"leaderboard":`)
	b.WriteString(GetLeaderboardJSON(filter))
	b.WriteString(`,"recent_matches":`)
	b.WriteString(GetRecentMatchesJSON(12))
	b.WriteString(`,"wagers":`)
	b.WriteString(GetWagerRoomsJSON(""))
	b.WriteString(`,"catalog":`)
	b.WriteString(GetAchievementCatalogJSON())
	b.WriteString(`}`)
	return b.String()
}

// GetProfileJSON returns full JSON profile, unlocked GRC721 badges, and skin colors for addrStr.
func GetProfileJSON(addrStr string) string {
	v := players.Get(strings.TrimSpace(addrStr))
	if v == nil {
		return `{"exists":false,"rating":1000,"tier":"SILVER","clan":"","bounties_done":0,"bounty_streak":0,"badges":[],"skins":[],"daily_bounty":` + GetDailyBountyJSON("") + `}`
	}
	p := v.(*PlayerProfile)
	var b strings.Builder
	b.WriteString(`{"exists":true,"address":`)
	b.WriteString(jsonQuote(p.Addr.String()))
	b.WriteString(`,"callsign":`)
	b.WriteString(jsonQuote(p.Callsign))
	b.WriteString(`,"color":`)
	b.WriteString(jsonQuote(p.Color))
	b.WriteString(`,"primary":`)
	b.WriteString(jsonQuote(p.Primary))
	b.WriteString(`,"secondary":`)
	b.WriteString(jsonQuote(p.Secondary))
	b.WriteString(`,"verified":`)
	b.WriteString(strconv.FormatBool(p.Verified))
	b.WriteString(`,"rating":`)
	b.WriteString(strconv.Itoa(p.Rating))
	b.WriteString(`,"peak_rating":`)
	b.WriteString(strconv.Itoa(p.PeakRating))
	b.WriteString(`,"tier":`)
	b.WriteString(jsonQuote(emerge_elo.RankTier(p.Rating)))
	b.WriteString(`,"matches":`)
	b.WriteString(strconv.Itoa(p.Matches))
	b.WriteString(`,"wins":`)
	b.WriteString(strconv.Itoa(p.Wins))
	b.WriteString(`,"kills":`)
	b.WriteString(strconv.Itoa(p.Kills))
	b.WriteString(`,"deaths":`)
	b.WriteString(strconv.Itoa(p.Deaths))
	b.WriteString(`,"best_streak":`)
	b.WriteString(strconv.Itoa(p.BestStreak))
	b.WriteString(`,"total_score":`)
	b.WriteString(strconv.Itoa(p.TotalScore))
	b.WriteString(`,"clan":`)
	b.WriteString(jsonQuote(p.ClanTag))
	b.WriteString(`,"bounties_done":`)
	b.WriteString(strconv.Itoa(p.BountiesDone))
	b.WriteString(`,"bounty_streak":`)
	b.WriteString(strconv.Itoa(p.BountyStreak))
	b.WriteString(`,"daily_bounty":`)
	b.WriteString(GetDailyBountyJSON(p.Addr.String()))
	b.WriteString(`,"badges":[`)
	for i, k := range p.Badges {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonQuote(k))
	}
	b.WriteString(`],"token_ids":[`)
	for i, tid := range p.TokenIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonQuote(tid))
	}
	b.WriteString(`],"skins":[`)
	firstSkin := true
	for _, spec := range achievementCatalog {
		if hasBadge(p, spec.Key) {
			if !firstSkin {
				b.WriteByte(',')
			}
			firstSkin = false
			b.WriteString(jsonQuote(strings.ToLower(spec.SkinColor)))
		}
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetLeaderboardJSON returns top 20 ranked players as JSON ("" = global, "map:maple", "mode:plant", etc.).
func GetLeaderboardJSON(filter string) string {
	top := topPlayers(strings.TrimSpace(filter), 20)
	var b strings.Builder
	b.WriteByte('[')
	for i, p := range top {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"rank":`)
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(`,"address":`)
		b.WriteString(jsonQuote(p.Addr.String()))
		b.WriteString(`,"callsign":`)
		b.WriteString(jsonQuote(p.Callsign))
		b.WriteString(`,"clan":`)
		b.WriteString(jsonQuote(p.ClanTag))
		b.WriteString(`,"color":`)
		b.WriteString(jsonQuote(p.Color))
		b.WriteString(`,"verified":`)
		b.WriteString(strconv.FormatBool(p.Verified))
		b.WriteString(`,"rating":`)
		b.WriteString(strconv.Itoa(p.Rating))
		b.WriteString(`,"tier":`)
		b.WriteString(jsonQuote(emerge_elo.RankTier(p.Rating)))
		b.WriteString(`,"matches":`)
		b.WriteString(strconv.Itoa(p.Matches))
		b.WriteString(`,"wins":`)
		b.WriteString(strconv.Itoa(p.Wins))
		b.WriteString(`,"kills":`)
		b.WriteString(strconv.Itoa(p.Kills))
		b.WriteString(`,"deaths":`)
		b.WriteString(strconv.Itoa(p.Deaths))
		b.WriteString(`,"best_streak":`)
		b.WriteString(strconv.Itoa(p.BestStreak))
		b.WriteString(`,"badges":`)
		b.WriteString(strconv.Itoa(len(p.Badges)))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

// GetRecentMatchesJSON returns the latest recorded matches in reverse chronological order.
func GetRecentMatchesJSON(limit int) string {
	if limit <= 0 || limit > 30 {
		limit = 12
	}
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	for i := len(matchLog) - 1; i >= 0 && written < limit; i-- {
		m := matchLog[i]
		if written > 0 {
			b.WriteByte(',')
		}
		written++
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Itoa(m.ID))
		b.WriteString(`,"height":`)
		b.WriteString(strconv.FormatInt(m.Height, 10))
		b.WriteString(`,"player":`)
		b.WriteString(jsonQuote(m.Player.String()))
		b.WriteString(`,"callsign":`)
		b.WriteString(jsonQuote(m.Callsign))
		b.WriteString(`,"map":`)
		b.WriteString(jsonQuote(m.MapID))
		b.WriteString(`,"mode":`)
		b.WriteString(jsonQuote(m.Mode))
		b.WriteString(`,"kills":`)
		b.WriteString(strconv.Itoa(m.Kills))
		b.WriteString(`,"deaths":`)
		b.WriteString(strconv.Itoa(m.Deaths))
		b.WriteString(`,"streak":`)
		b.WriteString(strconv.Itoa(m.BestStreak))
		b.WriteString(`,"score":`)
		b.WriteString(strconv.Itoa(m.Score))
		b.WriteString(`,"won":`)
		b.WriteString(strconv.FormatBool(m.Won))
		b.WriteString(`,"rating":`)
		b.WriteString(strconv.Itoa(m.NewRating))
		b.WriteString(`,"delta":`)
		b.WriteString(strconv.Itoa(m.RatingDiff))
		b.WriteString(`,"room":`)
		b.WriteString(jsonQuote(m.RoomCode))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

// GetWagerRoomsJSON returns open or matching wager rooms as JSON.
func GetWagerRoomsJSON(roomCode string) string {
	code := strings.ToUpper(strings.TrimSpace(roomCode))
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	for i := len(wagerRooms) - 1; i >= 0 && written < 15; i-- {
		w := wagerRooms[i]
		if code != "" && w.RoomCode != code {
			continue
		}
		if written > 0 {
			b.WriteByte(',')
		}
		written++
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Itoa(w.ID))
		b.WriteString(`,"room":`)
		b.WriteString(jsonQuote(w.RoomCode))
		b.WriteString(`,"host":`)
		b.WriteString(jsonQuote(w.Host.String()))
		b.WriteString(`,"map":`)
		b.WriteString(jsonQuote(w.MapID))
		b.WriteString(`,"mode":`)
		b.WriteString(jsonQuote(w.Mode))
		b.WriteString(`,"stake":`)
		b.WriteString(strconv.FormatInt(w.Stake, 10))
		b.WriteString(`,"max_players":`)
		b.WriteString(strconv.Itoa(w.MaxPlayers))
		b.WriteString(`,"pool":`)
		b.WriteString(strconv.FormatInt(w.Pool, 10))
		b.WriteString(`,"status":`)
		b.WriteString(jsonQuote(w.Status))
		b.WriteString(`,"winner":`)
		b.WriteString(jsonQuote(w.Winner.String()))
		b.WriteString(`,"participants":[`)
		for j, part := range w.Participants {
			if j > 0 {
				b.WriteByte(',')
			}
			b.WriteString(jsonQuote(part.String()))
		}
		b.WriteString(`],"votes":`)
		b.WriteString(strconv.Itoa(len(w.Votes)))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

func GetAchievementCatalogJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	for i, spec := range achievementCatalog {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"key":`)
		b.WriteString(jsonQuote(spec.Key))
		b.WriteString(`,"name":`)
		b.WriteString(jsonQuote(spec.Name))
		b.WriteString(`,"desc":`)
		b.WriteString(jsonQuote(spec.Desc))
		b.WriteString(`,"skin_name":`)
		b.WriteString(jsonQuote(spec.SkinName))
		b.WriteString(`,"skin_color":`)
		b.WriteString(jsonQuote(spec.SkinColor))
		b.WriteString(`,"minted":`)
		cnt := 0
		if badgeMintCount != nil {
			cnt = badgeMintCount[spec.Key]
		}
		b.WriteString(strconv.Itoa(cnt))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}
