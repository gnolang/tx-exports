// Package cup implements on-chain Go tournaments (Round-Robin and Swiss)
// built on top of Tengen matches and Goban rules, with on-chain pairings,
// standings, and SOS tiebreaks rendered in gnoweb.
package cup

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
)

const (
	realmPkgPath = "gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/cup"
	gRealmPath   = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/cup"
	gTengenPath  = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	gDailyPath   = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/daily"

	FormatRoundRobin = "round-robin"
	FormatSwiss      = "swiss"

	StatusRegistration = "Registration"
	StatusInProgress   = "InProgress"
	StatusCompleted    = "Completed"
)

var (
	RealmLink = txlink.Realm(realmPkgPath)

	nextCupID seqid.ID
	cups      *avl.Tree // seqid.ID.String() -> *Tournament
	router    *mux.Router
)

func init() {
	cups = avl.NewTree()
	initRouter()
}

// Standing tracks a participant's score, record, and opponents inside a cup.
type Standing struct {
	Player    address
	PointsX2  int // 2 per win/bye, 1 per draw, 0 per loss
	Wins      int
	Losses    int
	Draws     int
	Byes      int
	BlackCnt  int
	WhiteCnt  int
	Opponents []address
}

// Match represents one scheduled pairing in a round.
type Match struct {
	Round    int
	Index    int
	Black    address
	White    address
	IsBye    bool
	GameID   uint64
	Finished bool
	Result   string
	Winner   address
}

// Tournament holds all state for a single cup competition.
type Tournament struct {
	ID           seqid.ID
	Name         string
	Creator      address
	Format       string
	Size         int
	KomiTenths   int
	MaxPlayers   int
	DaysPerMove  int64
	Status       string
	Players      []address
	Standings    map[string]*Standing
	TotalRounds  int
	CurrentRound int // 1-based while running
	Rounds       [][]*Match
	Champion     address
	StartedBlock int64           // games created before the start cannot count
	LinkedGames  map[uint64]bool // each Tengen game counts for one pairing only
}

// CupView is a read-only summary snapshot of a tournament.
type CupView struct {
	ID           uint64
	Name         string
	Creator      address
	Format       string
	Size         int
	KomiTenths   int
	MaxPlayers   int
	DaysPerMove  int64
	Status       string
	PlayerCount  int
	CurrentRound int
	TotalRounds  int
	Champion     address
}

// CreateCup opens registration for a new free-entry on-chain Go tournament.
func CreateCup(cur realm, name string, format string, size int, komiTenths int, maxPlayers int, daysPerMove int64) uint64 {
	caller := cur.Previous().Address()

	cleanName := strings.TrimSpace(name)
	if len(cleanName) < 3 || len(cleanName) > 64 {
		panic("cup: name must be between 3 and 64 characters")
	}

	fmtMode := strings.ToLower(strings.TrimSpace(format))
	if fmtMode == "" {
		fmtMode = FormatRoundRobin
	}
	if fmtMode != FormatRoundRobin && fmtMode != FormatSwiss {
		panic("cup: format must be round-robin or swiss")
	}

	if !goban.IsSupportedSize(size) {
		panic("cup: board size must be 9, 13, or 19")
	}
	if komiTenths < -500 || komiTenths > 500 {
		panic("cup: komiTenths must be between -500 and 500")
	}
	if maxPlayers < 3 || maxPlayers > 16 {
		panic("cup: maxPlayers must be between 3 and 16")
	}
	if daysPerMove <= 0 {
		daysPerMove = tengen.DefaultDaysPerMove
	}
	if daysPerMove > 30 {
		panic("cup: daysPerMove must be between 1 and 30")
	}

	id := nextCupID.Next()
	t := &Tournament{
		ID:          id,
		Name:        cleanName,
		Creator:     caller,
		Format:      fmtMode,
		Size:        size,
		KomiTenths:  komiTenths,
		MaxPlayers:  maxPlayers,
		DaysPerMove: daysPerMove,
		Status:      StatusRegistration,
		Players:     []address{caller},
		Standings:   make(map[string]*Standing),
	}
	t.Standings[caller.String()] = &Standing{Player: caller}
	cups.Set(id.String(), t)

	chain.Emit(
		"CupCreated",
		"cupID", strconv.FormatUint(uint64(id), 10),
		"name", cleanName,
		"format", fmtMode,
		"creator", caller.String(),
	)
	return uint64(id)
}

// JoinCup registers the caller into an open tournament.
func JoinCup(cur realm, cupID uint64) {
	caller := cur.Previous().Address()
	t := mustGetCup(cupID)
	if t.Status != StatusRegistration {
		panic("cup: tournament registration is closed")
	}
	if _, exists := t.Standings[caller.String()]; exists {
		panic("cup: player already registered")
	}
	if len(t.Players) >= t.MaxPlayers {
		panic("cup: tournament is full")
	}

	t.Players = append(t.Players, caller)
	t.Standings[caller.String()] = &Standing{Player: caller}

	chain.Emit(
		"CupJoined",
		"cupID", strconv.FormatUint(cupID, 10),
		"player", caller.String(),
	)
}

// StartCup closes registration and generates on-chain pairings.
// Round-robin schedules all rounds upfront; Swiss pairs Round 1 and advances round by round.
func StartCup(cur realm, cupID uint64) {
	caller := cur.Previous().Address()
	t := mustGetCup(cupID)
	if t.Status != StatusRegistration {
		panic("cup: tournament already started")
	}
	if caller != t.Creator && len(t.Players) < t.MaxPlayers {
		panic("cup: only creator can start before tournament is full")
	}
	if len(t.Players) < 3 {
		panic("cup: need at least 3 players to start")
	}

	t.Status = StatusInProgress
	t.StartedBlock = runtime.ChainHeight()
	t.LinkedGames = make(map[uint64]bool)
	if t.Format == FormatRoundRobin {
		t.Rounds = generateRoundRobinRounds(t)
		t.TotalRounds = len(t.Rounds)
		t.CurrentRound = 1
		// Grant round 1 bye point immediately if odd player count.
		applyRoundByes(t, 1)
	} else {
		t.TotalRounds = swissRoundCount(len(t.Players))
		t.CurrentRound = 1
		r1 := pairNextSwissRound(t, 1)
		t.Rounds = [][]*Match{r1}
		applyRoundByes(t, 1)
	}

	chain.Emit(
		"CupStarted",
		"cupID", strconv.FormatUint(cupID, 10),
		"players", strconv.Itoa(len(t.Players)),
		"rounds", strconv.Itoa(t.TotalRounds),
	)
}

// LinkMatch attaches a Tengen match ID to a tournament pairing after verifying
// that both seats and board parameters match the scheduled pairing.
func LinkMatch(cur realm, cupID uint64, round int, matchIdx int, gameID uint64) {
	caller := cur.Previous().Address()
	t := mustGetCup(cupID)
	if t.Status != StatusInProgress {
		panic("cup: tournament is not in progress")
	}
	m := mustGetMatch(t, round, matchIdx)
	if m.IsBye {
		panic("cup: bye pairing does not take a game")
	}
	if m.Finished {
		panic("cup: match already finished")
	}
	if m.GameID != 0 {
		panic("cup: match already has a linked game")
	}
	if t.LinkedGames[gameID] {
		panic("cup: game is already linked to another pairing")
	}
	if caller != m.Black && caller != m.White && caller != t.Creator {
		panic("cup: only match players or organizer may link game")
	}

	gv := tengen.GetGame(gameID)
	if gv.Size != t.Size {
		panic("cup: game board size does not match tournament")
	}
	if gv.KomiTenths != t.KomiTenths {
		panic("cup: game komi does not match tournament")
	}
	if gv.Status == "Open" {
		panic("cup: game must be accepted before linking")
	}
	if gv.Black != m.Black || gv.White != m.White {
		panic("cup: game players/colors do not match tournament pairing")
	}
	if gv.CreatedBlock < t.StartedBlock {
		panic("cup: game was created before the tournament started")
	}
	if gv.TimeMode != tengen.TimeModeDays || gv.TimeoutSeconds != t.DaysPerMove*tengen.SecondsPerDay {
		panic("cup: game time control does not match tournament")
	}

	m.GameID = gameID
	t.LinkedGames[gameID] = true
	chain.Emit(
		"CupMatchLinked",
		"cupID", strconv.FormatUint(cupID, 10),
		"round", strconv.Itoa(round),
		"match", strconv.Itoa(matchIdx),
		"gameID", strconv.FormatUint(gameID, 10),
	)
}

// RecordMatchResult imports the completed game result from Tengen, updates standings
// on-chain, and advances Swiss rounds or crowns the champion when complete.
func RecordMatchResult(cur realm, cupID uint64, round int, matchIdx int) {
	_ = cur
	t := mustGetCup(cupID)
	if t.Status != StatusInProgress {
		panic("cup: tournament is not in progress")
	}
	m := mustGetMatch(t, round, matchIdx)
	if m.IsBye {
		panic("cup: bye is scored automatically")
	}
	if m.Finished {
		panic("cup: match result already recorded")
	}
	if m.GameID == 0 {
		panic("cup: link the Tengen game before recording result")
	}

	gv := tengen.GetGame(m.GameID)
	if gv.Status != "Finished" {
		panic("cup: linked Tengen game is not finished yet")
	}
	if gv.Result == "Cancelled" {
		panic("cup: cancelled games cannot count toward tournament")
	}

	m.Finished = true
	m.Result = gv.Result
	m.Winner = gv.Winner

	sb := t.Standings[m.Black.String()]
	sw := t.Standings[m.White.String()]
	sb.BlackCnt++
	sw.WhiteCnt++
	sb.Opponents = append(sb.Opponents, m.White)
	sw.Opponents = append(sw.Opponents, m.Black)

	if gv.Winner == m.Black {
		sb.PointsX2 += 2
		sb.Wins++
		sw.Losses++
	} else if gv.Winner == m.White {
		sw.PointsX2 += 2
		sw.Wins++
		sb.Losses++
	} else {
		sb.PointsX2++
		sw.PointsX2++
		sb.Draws++
		sw.Draws++
	}

	chain.Emit(
		"CupMatchRecorded",
		"cupID", strconv.FormatUint(cupID, 10),
		"round", strconv.Itoa(round),
		"match", strconv.Itoa(matchIdx),
		"result", m.Result,
	)

	maybeAdvanceTournament(t)
}

func maybeAdvanceTournament(t *Tournament) {
	if roundFinished(t, t.CurrentRound) {
		if t.CurrentRound >= t.TotalRounds {
			finalizeTournament(t)
			return
		}
		t.CurrentRound++
		if t.Format == FormatRoundRobin {
			applyRoundByes(t, t.CurrentRound)
		} else {
			nextRound := pairNextSwissRound(t, t.CurrentRound)
			t.Rounds = append(t.Rounds, nextRound)
			applyRoundByes(t, t.CurrentRound)
		}
	}
}

func roundFinished(t *Tournament, round int) bool {
	if round < 1 || round > len(t.Rounds) {
		return false
	}
	for _, m := range t.Rounds[round-1] {
		if !m.Finished {
			return false
		}
	}
	return true
}

func applyRoundByes(t *Tournament, round int) {
	if round < 1 || round > len(t.Rounds) {
		return
	}
	for _, m := range t.Rounds[round-1] {
		if m.IsBye && !m.Finished {
			m.Finished = true
			m.Result = "BYE"
			m.Winner = m.Black
			st := t.Standings[m.Black.String()]
			st.PointsX2 += 2
			st.Wins++
			st.Byes++
		}
	}
}

func finalizeTournament(t *Tournament) {
	// Ensure all rounds finished cleanly.
	for r := 1; r <= len(t.Rounds); r++ {
		if !roundFinished(t, r) {
			return
		}
	}
	t.Status = StatusCompleted
	ranked := sortedStandings(t)
	if len(ranked) > 0 {
		t.Champion = ranked[0].Standing.Player
	}
	chain.Emit(
		"CupCompleted",
		"cupID", strconv.FormatUint(uint64(t.ID), 10),
		"champion", t.Champion.String(),
	)
}

func generateRoundRobinRounds(t *Tournament) [][]*Match {
	list := make([]address, len(t.Players))
	copy(list, t.Players)
	if len(list)%2 == 1 {
		list = append(list, "") // empty address sentinel for BYE
	}

	total := len(list)
	numRounds := total - 1
	half := total / 2
	rounds := make([][]*Match, numRounds)

	for r := 0; r < numRounds; r++ {
		var matches []*Match
		for i := 0; i < half; i++ {
			p1 := list[i]
			p2 := list[total-1-i]
			if p1 == "" || p2 == "" {
				realPlayer := p1
				if realPlayer == "" {
					realPlayer = p2
				}
				matches = append(matches, &Match{
					Round: r + 1,
					Index: len(matches),
					Black: realPlayer,
					IsBye: true,
				})
				continue
			}
			black, white := p1, p2
			if (r+i)%2 == 1 {
				black, white = p2, p1
			}
			matches = append(matches, &Match{
				Round: r + 1,
				Index: len(matches),
				Black: black,
				White: white,
			})
		}
		rounds[r] = matches

		// Rotate list[1:] clockwise (circle method).
		last := list[total-1]
		for k := total - 1; k > 1; k-- {
			list[k] = list[k-1]
		}
		list[1] = last
	}
	return rounds
}

func swissRoundCount(n int) int {
	if n <= 8 {
		return 3
	}
	return 4
}

func havePlayed(a, b *Standing) bool {
	for _, opp := range a.Opponents {
		if opp == b.Player {
			return true
		}
	}
	return false
}

func pairNextSwissRound(t *Tournament, round int) []*Match {
	ranked := sortedStandings(t)
	used := make([]bool, len(ranked))
	var matches []*Match

	// If odd count, lowest-ranked player who hasn't had a bye gets the bye.
	if len(ranked)%2 == 1 {
		byeIdx := -1
		for i := len(ranked) - 1; i >= 0; i-- {
			if ranked[i].Standing.Byes == 0 {
				byeIdx = i
				break
			}
		}
		if byeIdx == -1 {
			byeIdx = len(ranked) - 1
		}
		used[byeIdx] = true
		matches = append(matches, &Match{
			Round: round,
			Index: 0,
			Black: ranked[byeIdx].Standing.Player,
			IsBye: true,
		})
	}

	// Greedy Swiss pairing avoiding repeat opponents when possible.
	for i := 0; i < len(ranked); i++ {
		if used[i] {
			continue
		}
		oppIdx := -1
		for j := i + 1; j < len(ranked); j++ {
			if !used[j] && !havePlayed(ranked[i].Standing, ranked[j].Standing) {
				oppIdx = j
				break
			}
		}
		if oppIdx == -1 {
			for j := i + 1; j < len(ranked); j++ {
				if !used[j] {
					oppIdx = j
					break
				}
			}
		}
		if oppIdx == -1 {
			continue
		}
		used[i] = true
		used[oppIdx] = true

		s1 := ranked[i].Standing
		s2 := ranked[oppIdx].Standing
		black, white := s1.Player, s2.Player
		if s1.BlackCnt > s2.BlackCnt || (s1.BlackCnt == s2.BlackCnt && round%2 == 0) {
			black, white = s2.Player, s1.Player
		}
		matches = append(matches, &Match{
			Round: round,
			Index: len(matches),
			Black: black,
			White: white,
		})
	}
	return matches
}

type rankedEntry struct {
	Standing *Standing
	SOS      int
}

type byStanding []rankedEntry

func (a byStanding) Len() int { return len(a) }
func (a byStanding) Swap(i, j int) {
	a[i], a[j] = a[j], a[i]
}
func (a byStanding) Less(i, j int) bool {
	if a[i].Standing.PointsX2 != a[j].Standing.PointsX2 {
		return a[i].Standing.PointsX2 > a[j].Standing.PointsX2
	}
	if a[i].SOS != a[j].SOS {
		return a[i].SOS > a[j].SOS
	}
	if a[i].Standing.Wins != a[j].Standing.Wins {
		return a[i].Standing.Wins > a[j].Standing.Wins
	}
	return a[i].Standing.Player.String() < a[j].Standing.Player.String()
}

func sortedStandings(t *Tournament) []rankedEntry {
	out := make([]rankedEntry, 0, len(t.Players))
	for _, p := range t.Players {
		st := t.Standings[p.String()]
		sos := 0
		for _, opp := range st.Opponents {
			if ost, ok := t.Standings[opp.String()]; ok {
				sos += ost.PointsX2
			}
		}
		out = append(out, rankedEntry{Standing: st, SOS: sos})
	}
	sort.Sort(byStanding(out))
	return out
}

func getCup(cupID uint64) (*Tournament, bool) {
	if cupID == 0 {
		return nil, false
	}
	val := cups.Get(seqid.ID(cupID).String())
	if val == nil {
		return nil, false
	}
	return val.(*Tournament), true
}

func mustGetCup(cupID uint64) *Tournament {
	t, ok := getCup(cupID)
	if !ok {
		panic("cup: tournament not found")
	}
	return t
}

func mustGetMatch(t *Tournament, round int, idx int) *Match {
	if round < 1 || round > len(t.Rounds) {
		panic("cup: invalid round number")
	}
	rm := t.Rounds[round-1]
	if idx < 0 || idx >= len(rm) {
		panic("cup: invalid match index")
	}
	return rm[idx]
}

// CupCount returns total created tournaments.
func CupCount() uint64 {
	return uint64(nextCupID)
}

// GetCup returns a read-only summary snapshot of a tournament.
func GetCup(cupID uint64) CupView {
	t := mustGetCup(cupID)
	return CupView{
		ID:           uint64(t.ID),
		Name:         t.Name,
		Creator:      t.Creator,
		Format:       t.Format,
		Size:         t.Size,
		KomiTenths:   t.KomiTenths,
		MaxPlayers:   t.MaxPlayers,
		DaysPerMove:  t.DaysPerMove,
		Status:       t.Status,
		PlayerCount:  len(t.Players),
		CurrentRound: t.CurrentRound,
		TotalRounds:  t.TotalRounds,
		Champion:     t.Champion,
	}
}

// Render serves the gnoweb Markdown UI for Tengen Cup tournaments.
func Render(path string) string {
	return router.Render(path)
}
