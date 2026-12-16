package nauarch

import (
	"chain"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	DaysPerSeason = 7
	SeasonPodium  = 3
	SeasonBoard   = 10
	BountyGold    = 10
	BountyXP      = 25
	BountiesDaily = 3
	SwiftShots    = 45
	UnscathedHits = 6
	ComebackHits  = 15
	MarksmanPct   = 45
)

var (
	ErrSeasonOpen    = errors.New("nauarch: that season is still being fought")
	ErrNotOnPodium   = errors.New("nauarch: you did not finish in that season's top three")
	ErrSeasonClaimed = errors.New("nauarch: you already took that season's colours")
	ErrSeasonOnly    = errors.New("nauarch: this skin is only won on a season podium")
)

var PodiumSkins = [SeasonPodium]string{"season-gold", "season-silver", "season-bronze"}

type Standing struct {
	Addr      address
	XP        int
	DuelWins  int
	Bounties  int
	Battles   int
	FirstSeen int64

	PrizePoints int
	PrizeWins   int
	PrizeAt     int64
}

type Season struct {
	N         int
	Standings avl.Tree
	ByXP      []*Standing
	ByDuels   []*Standing
	Claimed   avl.Tree
	ByPrize   []*Standing
}

type DailyBounty struct {
	Kind  string
	Title string
	Note  string
}

var BountyPool = []DailyBounty{
	{"swift", "Swift hand", "Sink a fleet firing at most " + strconv.Itoa(SwiftShots) + " shots"},
	{"unscathed", "Unscathed", "Sink a fleet taking at most " + strconv.Itoa(UnscathedHits) + " hits"},
	{"nauarch", "Admiral's prize", "Sink the fleet of the Nauarch or one of his captains"},
	{"duel", "Duelist", "Sink another captain's fleet in a duel"},
	{"marksman", "Marksman", "Sink a fleet with at least " + strconv.Itoa(MarksmanPct) + "% of shots on target"},
	{"comeback", "Comeback", "Sink a fleet after taking at least " + strconv.Itoa(ComebackHits) + " hits"},
}

var (
	seasons    avl.Tree
	bountyDone avl.Tree
)

func today() int64 { return now() / BlocksPerDay }

func seasonNow() int { return int(today() / DaysPerSeason) }

var firstSeason = seasonNow()

func seasonOf(n int) *Season {
	if s, ok := seasons.Get(key(n)).(*Season); ok {
		return s
	}
	s := &Season{N: n}
	seasons.Set(key(n), s)
	return s
}

func findSeason(n int) (*Season, bool) {
	s, ok := seasons.Get(key(n)).(*Season)
	return s, ok
}

func standingOf(s *Season, addr address) *Standing {
	if st, ok := s.Standings.Get(addr.String()).(*Standing); ok {
		return st
	}
	st := &Standing{Addr: addr, FirstSeen: now()}
	s.Standings.Set(addr.String(), st)
	return st
}

func ahead(a, b *Standing, duels bool) bool {
	if duels && a.DuelWins != b.DuelWins {
		return a.DuelWins > b.DuelWins
	}
	if a.XP != b.XP {
		return a.XP > b.XP
	}
	if a.FirstSeen != b.FirstSeen {
		return a.FirstSeen < b.FirstSeen
	}
	return a.Addr.String() < b.Addr.String()
}

func rerank(list []*Standing, st *Standing, duels bool) []*Standing {
	out := make([]*Standing, 0, SeasonBoard+1)
	for _, x := range list {
		if x != st {
			out = append(out, x)
		}
	}
	if duels && st.DuelWins == 0 {
		return out
	}
	at := len(out)
	for i, x := range out {
		if ahead(st, x, duels) {
			at = i
			break
		}
	}
	out = append(out, nil)
	copy(out[at+1:], out[at:])
	out[at] = st
	if len(out) > SeasonBoard {
		out = out[:SeasonBoard]
	}
	return out
}

func seasonXP(addr address, xp int) {
	if addr == nauarch || xp <= 0 {
		return
	}
	s := seasonOf(seasonNow())
	st := standingOf(s, addr)
	st.XP += xp
	s.ByXP = rerank(s.ByXP, st, false)
	s.ByDuels = rerank(s.ByDuels, st, true)
}

func seasonBattle(b *Battle, addr address, won bool) {
	if addr == nauarch {
		return
	}
	s := seasonOf(seasonNow())
	st := standingOf(s, addr)
	st.Battles++
	if won && !b.VsNauarch {
		st.DuelWins++
		s.ByDuels = rerank(s.ByDuels, st, true)
	}
}

func dailyBoard(day int64) []DailyBounty {
	out := []DailyBounty{}
	seed := int(day%997) * 7919
	for i := 0; len(out) < BountiesDaily; i++ {
		pick := BountyPool[(seed+i*5)%len(BountyPool)]
		dup := false
		for _, o := range out {
			dup = dup || o.Kind == pick.Kind
		}
		if !dup {
			out = append(out, pick)
		}
	}
	return out
}

func meets(kind string, b *Battle, seat int) bool {
	taken := b.Sides[seat].Hits
	landed := b.Sides[1-seat].Hits
	shots := shotsBy(b, seat)
	switch kind {
	case "swift":
		return shots <= SwiftShots
	case "unscathed":
		return taken <= UnscathedHits
	case "nauarch":
		return b.VsNauarch
	case "duel":
		return !b.VsNauarch
	case "marksman":
		return shots > 0 && landed*100 >= shots*MarksmanPct
	case "comeback":
		return taken >= ComebackHits
	}
	return false
}

type BountyPaid struct {
	Battle int
	Gold   int64
}

func bountyKey(day int64, kind string, addr address) string {
	return strconv.FormatInt(day, 10) + "/" + kind + "/" + addr.String()
}

func hunt(b *Battle, c *Captain, seat int) {
	day := today()
	for _, bt := range dailyBoard(day) {
		k := bountyKey(day, bt.Kind, c.Addr)
		if bountyDone.Has(k) || !meets(bt.Kind, b, seat) {
			continue
		}
		gold := int64(0)
		if nauarch != "" && Treasury() >= BountyGold {
			gold = BountyGold
			must(treasury.Transfer(nauarch, c.Addr, gold))
		}
		bountyDone.Set(k, &BountyPaid{Battle: b.ID, Gold: gold})
		award(c.Addr, BountyXP)
		standingOf(seasonOf(seasonNow()), c.Addr).Bounties++
		chain.Emit("DailyBounty", "captain", c.Addr.String(), "bounty", bt.Kind, "battle", strconv.Itoa(b.ID), "gold", strconv.FormatInt(gold, 10))
	}
}

func ClaimSeasonSkin(cur realm, n int) string {
	if n >= seasonNow() {
		panic(ErrSeasonOpen)
	}
	s, ok := findSeason(n)
	if !ok {
		panic(ErrNotOnPodium)
	}
	addr := cur.Previous().Address()
	place := -1
	for i, st := range s.ByXP {
		if i < SeasonPodium && st.Addr == addr {
			place = i
		}
	}
	if place < 0 {
		panic(ErrNotOnPodium)
	}
	if s.Claimed.Has(addr.String()) {
		panic(ErrSeasonClaimed)
	}
	s.Claimed.Set(addr.String(), true)
	minted, _ := skinMinted.Get(PodiumSkins[place]).(int)
	skinMinted.Set(PodiumSkins[place], minted+1)
	tid := "skin/" + PodiumSkins[place] + "/" + strconv.Itoa(n)
	mint(addr, tid)
	chain.Emit("SeasonColours", "captain", addr.String(), "season", strconv.Itoa(n), "place", strconv.Itoa(place+1), "token", tid)
	return tid
}

func standingJSON(st *Standing) string {
	return `{"account":` + q(st.Addr.String()) + `,"name":` + q(name(st.Addr)) + `,"xp":` + strconv.Itoa(st.XP) + `,"duel_wins":` + strconv.Itoa(st.DuelWins) +
		`,"bounties":` + strconv.Itoa(st.Bounties) + `,"battles":` + strconv.Itoa(st.Battles) + `}`
}

func listJSON(list []*Standing) string {
	parts := make([]string, 0, len(list))
	for _, st := range list {
		parts = append(parts, standingJSON(st))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func SeasonJSON(n int) string {
	if n < 0 {
		n = seasonNow()
	}
	start := int64(n) * DaysPerSeason * BlocksPerDay
	var xp, duels string = "[]", "[]"
	claimed := []string{}
	if s, ok := findSeason(n); ok {
		xp, duels = listJSON(s.ByXP), listJSON(s.ByDuels)
		s.Claimed.Iterate("", "", func(k string, _ any) bool {
			claimed = append(claimed, q(k))
			return false
		})
	}
	return `{"season":` + strconv.Itoa(n) + `,"current":` + strconv.Itoa(seasonNow()) + `,"height":` + strconv.FormatInt(now(), 10) +
		`,"starts_at":` + strconv.FormatInt(start, 10) + `,"ends_at":` + strconv.FormatInt(start+DaysPerSeason*BlocksPerDay, 10) +
		`,"podium":["` + strings.Join(PodiumSkins[:], `","`) + `"],"by_xp":` + xp + `,"by_duels":` + duels + `,"claimed":[` + strings.Join(claimed, ",") + `]` + prizeJSON(n) + `}`
}

func BountiesJSON(addr address) string {
	day := today()
	gold := 0
	if nauarch != "" && Treasury() >= BountyGold {
		gold = BountyGold
	}
	parts := []string{}
	for _, bt := range dailyBoard(day) {
		done, paid := "null", "null"
		if p, ok := bountyDone.Get(bountyKey(day, bt.Kind, addr)).(*BountyPaid); ok {
			done, paid = strconv.Itoa(p.Battle), strconv.FormatInt(p.Gold, 10)
		}
		parts = append(parts, `{"kind":`+q(bt.Kind)+`,"title":`+q(bt.Title)+`,"note":`+q(bt.Note)+`,"gold":`+strconv.Itoa(gold)+`,"xp":`+strconv.Itoa(BountyXP)+`,"done_in":`+done+`,"paid_gold":`+paid+`}`)
	}
	return `{"day":` + strconv.FormatInt(day, 10) + `,"height":` + strconv.FormatInt(now(), 10) + `,"ends_at":` + strconv.FormatInt((day+1)*BlocksPerDay, 10) +
		`,"bounties":[` + strings.Join(parts, ",") + `]}`
}

func renderSeason(n int) string {
	var sb strings.Builder
	current := seasonNow()
	state := "in progress"
	if n < current {
		state = "closed"
	}
	sb.WriteString("# Season " + strconv.Itoa(n) + "\n\n" + state + ". A season is " + strconv.Itoa(DaysPerSeason) + " days of " + strconv.Itoa(BlocksPerDay) + " blocks. The top three by XP take the season's gold, silver and bronze colours as GRC721 skins.\n\n")
	sb.WriteString(prizeLine(n))
	s, ok := findSeason(n)
	if n < firstSeason {
		sb.WriteString("This realm went live in season " + strconv.Itoa(firstSeason) + ", so nothing was fought in this one.\n\n")
	} else if !ok || len(s.ByXP) == 0 {
		sb.WriteString("No captain has scored yet.\n\n")
	} else {
		sb.WriteString("| # | Captain | XP | Duel wins | Bounties |\n|---|---|---|---|---|\n")
		for i, st := range s.ByXP {
			sb.WriteString("| " + strconv.Itoa(i+1) + " | " + captainLink(st.Addr) + " | " + strconv.Itoa(st.XP) + " | " + strconv.Itoa(st.DuelWins) + " | " + strconv.Itoa(st.Bounties) + " |\n")
		}
		sb.WriteString("\n")
	}
	if n > firstSeason {
		sb.WriteString(link("Previous season", "season/"+strconv.Itoa(n-1)) + " · ")
	}
	sb.WriteString(backLink())
	return sb.String()
}
