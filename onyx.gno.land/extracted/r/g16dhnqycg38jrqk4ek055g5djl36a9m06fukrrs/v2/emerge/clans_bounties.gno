package emerge

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v2/emerge_elo"
	"gno.land/p/nt/avl/v0"
)

var (
	ErrClanTaken    = errors.New("emerge: clan tag is already registered")
	ErrClanNotFound = errors.New("emerge: clan tag not found")
)

type Clan struct {
	Tag           string
	Name          string
	Leader        address
	CreatedHeight int64
	Members       []address
}

var (
	clansByTag avl.Tree // uppercase tag -> *Clan
	allClans   []*Clan
)

// CreateClan registers a new on-chain squad [TAG] (2-5 uppercase chars) and assigns the caller to it.
func CreateClan(cur realm, tag, name string) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	normTag := strings.ToUpper(strings.TrimSpace(tag))
	cleanName := strings.TrimSpace(name)
	if err := emerge_elo.ValidateClanTag(normTag); err != nil {
		panic(err)
	}
	if err := emerge_elo.ValidateClanName(cleanName); err != nil {
		panic(err)
	}
	if clansByTag.Has(normTag) {
		panic(ErrClanTaken)
	}

	caller := cur.Previous().Address()
	p := getOrCreatePlayer(caller)
	removeFromCurrentClan(p)

	c := &Clan{
		Tag:           normTag,
		Name:          cleanName,
		Leader:        caller,
		CreatedHeight: runtime.ChainHeight(),
		Members:       []address{caller},
	}
	clansByTag.Set(normTag, c)
	allClans = append(allClans, c)
	p.ClanTag = normTag

	chain.Emit(
		"ClanCreated",
		"tag", normTag,
		"name", cleanName,
		"leader", caller.String(),
	)
}

// JoinClan adds the caller to an existing clan [TAG] (leaving any previous clan).
func JoinClan(cur realm, tag string) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	normTag := strings.ToUpper(strings.TrimSpace(tag))
	v := clansByTag.Get(normTag)
	if v == nil {
		panic(ErrClanNotFound)
	}
	c := v.(*Clan)
	caller := cur.Previous().Address()
	p := getOrCreatePlayer(caller)
	if p.ClanTag == normTag {
		return
	}
	removeFromCurrentClan(p)
	c.Members = append(c.Members, caller)
	p.ClanTag = normTag

	chain.Emit(
		"ClanJoined",
		"tag", normTag,
		"player", caller.String(),
	)
}

// LeaveClan removes the caller from their current clan.
func LeaveClan(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	caller := cur.Previous().Address()
	p := getOrCreatePlayer(caller)
	old := p.ClanTag
	if old == "" {
		return
	}
	removeFromCurrentClan(p)
	chain.Emit("ClanLeft", "tag", old, "player", caller.String())
}

func removeFromCurrentClan(p *PlayerProfile) {
	if p.ClanTag == "" {
		return
	}
	v := clansByTag.Get(p.ClanTag)
	p.ClanTag = ""
	if v == nil {
		return
	}
	c := v.(*Clan)
	next := make([]address, 0, len(c.Members))
	for _, m := range c.Members {
		if m != p.Addr {
			next = append(next, m)
		}
	}
	c.Members = next
	if len(c.Members) > 0 && c.Leader == p.Addr {
		c.Leader = c.Members[0]
	}
}

func ClanCount() int {
	count := 0
	for _, c := range allClans {
		if len(c.Members) > 0 {
			count++
		}
	}
	return count
}

type clanStats struct {
	clan       *Clan
	totalELO   int
	avgELO     int
	totalWins  int
	totalKills int
}

func topClans(limit int) []clanStats {
	list := make([]clanStats, 0, len(allClans))
	for _, c := range allClans {
		if len(c.Members) == 0 {
			continue
		}
		sum := 0
		wins := 0
		kills := 0
		for _, addr := range c.Members {
			if pv := players.Get(addr.String()); pv != nil {
				mp := pv.(*PlayerProfile)
				sum += mp.Rating
				wins += mp.Wins
				kills += mp.Kills
			} else {
				sum += emerge_elo.InitialRating
			}
		}
		list = append(list, clanStats{
			clan:       c,
			totalELO:   sum,
			avgELO:     sum / len(c.Members),
			totalWins:  wins,
			totalKills: kills,
		})
	}
	// Selection sort descending by totalELO, then totalWins
	for i := 0; i < len(list); i++ {
		best := i
		for j := i + 1; j < len(list); j++ {
			if list[j].totalELO > list[best].totalELO ||
				(list[j].totalELO == list[best].totalELO && list[j].totalWins > list[best].totalWins) {
				best = j
			}
		}
		list[i], list[best] = list[best], list[i]
	}
	if len(list) > limit {
		list = list[:limit]
	}
	return list
}

func GetClansJSON() string {
	top := topClans(20)
	var b strings.Builder
	b.WriteByte('[')
	for i, cs := range top {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"rank":`)
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(`,"tag":`)
		b.WriteString(jsonQuote(cs.clan.Tag))
		b.WriteString(`,"name":`)
		b.WriteString(jsonQuote(cs.clan.Name))
		b.WriteString(`,"leader":`)
		b.WriteString(jsonQuote(cs.clan.Leader.String()))
		b.WriteString(`,"members":`)
		b.WriteString(strconv.Itoa(len(cs.clan.Members)))
		b.WriteString(`,"total_elo":`)
		b.WriteString(strconv.Itoa(cs.totalELO))
		b.WriteString(`,"avg_elo":`)
		b.WriteString(strconv.Itoa(cs.avgELO))
		b.WriteString(`,"wins":`)
		b.WriteString(strconv.Itoa(cs.totalWins))
		b.WriteString(`,"kills":`)
		b.WriteString(strconv.Itoa(cs.totalKills))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

// ------------------------------------------------------------------ Deterministic Daily Arena Bounties

type DailyBountySpec struct {
	Key      string
	Title    string
	Desc     string
	BonusELO int
}

var dailyBounties = [7]DailyBountySpec{
	{Key: "takeover_win", Title: "Takeover Control", Desc: "Win a match in Takeover (zones) or any team objective mode", BonusELO: 18},
	{Key: "garden_hunter", Title: "Garden Raider", Desc: "Score 5+ kills in a single match on Garden or Maple Court", BonusELO: 15},
	{Key: "streak_runner", Title: "Momentum Runner", Desc: "Reach a 3+ kill streak in any arena match", BonusELO: 16},
	{Key: "desk_duelist", Title: "Toybox Skirmisher", Desc: "Complete a match with 6+ kills on Desk, Drill Hall, or any arena", BonusELO: 15},
	{Key: "arena_closer", Title: "Clean Victory", Desc: "Win a match in any mode with more kills than deaths", BonusELO: 18},
	{Key: "ffa_slayer", Title: "Free-For-All Slayer", Desc: "Score 8+ kills in Free For All or Team Deathmatch", BonusELO: 16},
	{Key: "squad_rep", Title: "Clan & Online Rep", Desc: "Finish a match while representing a Clan [TAG] or in an Online Room", BonusELO: 16},
}

func currentDayEpoch() int {
	ts := time.Now().Unix()
	if ts > 86400 {
		return int(ts / 86400)
	}
	// Deterministic fallback for local unit-test VMs where Unix timestamp is 0
	return 20000 + int(runtime.ChainHeight()/10000)
}

func activeBountyForDay(day int) DailyBountySpec {
	idx := day % len(dailyBounties)
	if idx < 0 {
		idx = -idx
	}
	return dailyBounties[idx]
}

func bountySatisfied(spec DailyBountySpec, p *PlayerProfile, mapID, mode string, kills, deaths, bestStreak int, won bool, roomCode string) bool {
	switch spec.Key {
	case "takeover_win":
		return won && (mode == "zones" || mode == "ctf" || mode == "plant")
	case "garden_hunter":
		return kills >= 5 && (mapID == "garden" || mapID == "maple")
	case "streak_runner":
		return bestStreak >= 3
	case "desk_duelist":
		return kills >= 6
	case "arena_closer":
		return won && kills > deaths
	case "ffa_slayer":
		return kills >= 8 && (mode == "ffa" || mode == "tdm")
	case "squad_rep":
		return p.ClanTag != "" || roomCode != ""
	default:
		return won
	}
}

func evaluateDailyBounty(p *PlayerProfile, mapID, mode string, kills, deaths, bestStreak int, won bool, roomCode string) (bool, int, string) {
	day := currentDayEpoch()
	if p.LastBountyDay == day {
		return false, 0, ""
	}
	spec := activeBountyForDay(day)
	if !bountySatisfied(spec, p, mapID, mode, kills, deaths, bestStreak, won, roomCode) {
		return false, 0, ""
	}
	if p.LastBountyDay == day-1 {
		p.BountyStreak++
	} else {
		p.BountyStreak = 1
	}
	p.LastBountyDay = day
	p.BountiesDone++
	p.Rating += spec.BonusELO
	if p.Rating > p.PeakRating {
		p.PeakRating = p.Rating
	}
	chain.Emit(
		"DailyBountyCompleted",
		"player", p.Addr.String(),
		"day", strconv.Itoa(day),
		"bounty", spec.Key,
		"bonus_elo", strconv.Itoa(spec.BonusELO),
		"streak", strconv.Itoa(p.BountyStreak),
	)
	return true, spec.BonusELO, spec.Title
}

func GetDailyBountyJSON(addrStr string) string {
	day := currentDayEpoch()
	spec := activeBountyForDay(day)
	completed := false
	streak := 0
	total := 0
	if addrStr != "" {
		if v := players.Get(strings.TrimSpace(addrStr)); v != nil {
			p := v.(*PlayerProfile)
			completed = p.LastBountyDay == day
			streak = p.BountyStreak
			total = p.BountiesDone
		}
	}
	var b strings.Builder
	b.WriteString(`{"day":`)
	b.WriteString(strconv.Itoa(day))
	b.WriteString(`,"key":`)
	b.WriteString(jsonQuote(spec.Key))
	b.WriteString(`,"title":`)
	b.WriteString(jsonQuote(spec.Title))
	b.WriteString(`,"desc":`)
	b.WriteString(jsonQuote(spec.Desc))
	b.WriteString(`,"bonus_elo":`)
	b.WriteString(strconv.Itoa(spec.BonusELO))
	b.WriteString(`,"completed":`)
	b.WriteString(strconv.FormatBool(completed))
	b.WriteString(`,"streak":`)
	b.WriteString(strconv.Itoa(streak))
	b.WriteString(`,"total_done":`)
	b.WriteString(strconv.Itoa(total))
	b.WriteByte('}')
	return b.String()
}

// ------------------------------------------------------------------ Cross-Realm Gamer Reputation Helpers
// Exported for other Gno realms (DAOs, tournament brackets, GRC20 faucets, NFT launchpads) to import directly.

// GetPlayerTier returns addr's competitive ELO tier ("BRONZE", "SILVER", "GOLD", "DIAMOND", "APEX").
func GetPlayerTier(addr address) string {
	return emerge_elo.RankTier(GetPlayerRating(addr))
}

// HasTrophy reports whether addr has unlocked a specific GRC721 achievement trophy key.
func HasTrophy(addr address, badgeKey string) bool {
	if v := players.Get(addr.String()); v != nil {
		return hasBadge(v.(*PlayerProfile), badgeKey)
	}
	return false
}

// GetClanOf returns addr's active 2-5 character clan tag, or "" if unaffiliated.
func GetClanOf(addr address) string {
	if v := players.Get(addr.String()); v != nil {
		return v.(*PlayerProfile).ClanTag
	}
	return ""
}

// GetBountyStreak returns addr's consecutive daily bounty completion streak.
func GetBountyStreak(addr address) int {
	if v := players.Get(addr.String()); v != nil {
		return v.(*PlayerProfile).BountyStreak
	}
	return 0
}
