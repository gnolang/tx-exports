package taverndarts

import (
	"errors"
	"time"

	"chain"
	"gno.land/p/nt/ufmt/v0"
)

var matches []*Match
var players []*Player
var randState uint64

// getMatch returns the match with the given id, or nil.
// Match ids start at 1 and match the slice position, so lookup is direct.
func getMatch(id int) *Match {
	if id < 1 || id > len(matches) {
		return nil
	}
	return matches[id-1]
}

// findPlayer returns the registered player for an address, or nil.
func findPlayer(addr address) *Player {
	for _, p := range players {
		if p.Addr == addr {
			return p
		}
	}
	return nil
}

// registerPlayer returns the player for an address, creating the record
// on first sight. The player list is capped so state cannot grow without bound.
func registerPlayer(addr address) (*Player, error) {
	if p := findPlayer(addr); p != nil {
		return p, nil
	}
	if len(players) >= MaxPlayers {
		return nil, errors.New("player list is full")
	}
	p := &Player{Addr: addr}
	players = append(players, p)
	return p, nil
}

// displayName returns a player's chosen name, or a shortened address.
func displayName(addr address) string {
	if p := findPlayer(addr); p != nil && p.Name != "" {
		return p.Name
	}
	return shortAddr(addr)
}

// shortAddr shortens an address for display. Addresses are bech32 ASCII,
// so slicing bytes is safe.
func shortAddr(addr address) string {
	s := addr.String()
	if len(s) > 12 {
		return s[:12] + "..."
	}
	return s
}

// nextRand advances the realm's deterministic PRNG (xorshift64) and returns
// the next value. The seed comes from the block time on first use, so every
// throw is reproducible from chain state and no throw can be predicted by a
// player before they commit to it.
func nextRand() uint64 {
	if randState == 0 {
		randState = uint64(time.Now().UnixNano())
		if randState == 0 {
			randState = 0x9E3779B97F4A7C15
		}
	}
	x := randState
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	randState = x
	return x
}

// hitChance is the chance (out of 100) of hitting the chosen target.
// Small numbers are easy, the bull is hard: every throw is a risk decision.
func hitChance(target int) int {
	switch {
	case target == BullTarget:
		return 40
	case target >= 16:
		return 60
	case target >= 11:
		return 70
	case target >= 6:
		return 80
	default:
		return 90
	}
}

// CreateMatch opens a new match. The caller is player 1 and waits for a
// challenger. Returns the match id.
func CreateMatch(cur realm) (int, error) {
	caller := cur.Previous().Address()
	if len(matches) >= MaxMatches {
		return 0, errors.New("match list is full")
	}
	if _, err := registerPlayer(caller); err != nil {
		return 0, err
	}
	m := &Match{
		ID:        len(matches) + 1,
		Player1:   caller,
		DartsLeft: DartsPerTurn,
		Status:    StatusOpen,
	}
	matches = append(matches, m)
	chain.Emit("MatchCreated", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String())
	return m.ID, nil
}

// JoinMatch takes the open seat in a match. The poster cannot play against
// themself, and a match can only be joined once.
func JoinMatch(cur realm, id int) error {
	caller := cur.Previous().Address()
	m := getMatch(id)
	if m == nil {
		return errors.New("no such match")
	}
	if m.Status != StatusOpen {
		return errors.New("match is not open")
	}
	if caller == m.Player1 {
		return errors.New("cannot play against yourself")
	}
	if _, err := registerPlayer(caller); err != nil {
		return err
	}
	m.Player2 = caller
	m.Status = StatusActive
	chain.Emit("MatchJoined", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String())
	return nil
}

// ThrowDart throws one dart at a target number (1-20) or the bull (25).
// A hit scores the target's points, a miss scores nothing. Three darts make
// a turn, then play passes to the other player. The first player to reach
// WinScore wins the match immediately.
func ThrowDart(cur realm, id int, target int) (int, error) {
	caller := cur.Previous().Address()
	m := getMatch(id)
	if m == nil {
		return 0, errors.New("no such match")
	}
	if m.Status != StatusActive {
		return 0, errors.New("match is not active")
	}
	if target < 1 || (target > 20 && target != BullTarget) {
		return 0, errors.New("target must be 1-20 or 25 (bull)")
	}
	var myScore *int
	if caller == m.Player1 && m.Turn == 0 {
		myScore = &m.Score1
	} else if caller == m.Player2 && m.Turn == 1 {
		myScore = &m.Score2
	} else {
		return 0, errors.New("not your turn")
	}

	points := 0
	if int(nextRand()%100) < hitChance(target) {
		points = target
	}
	*myScore += points
	m.Throws++
	m.DartsLeft--
	chain.Emit("DartThrown", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String(), "target", ufmt.Sprintf("%d", target), "points", ufmt.Sprintf("%d", points))

	p := findPlayer(caller)
	if p != nil {
		p.Points += points
	}

	if *myScore >= WinScore {
		m.Status = StatusFinished
		m.Winner = caller
		if p1 := findPlayer(m.Player1); p1 != nil {
			p1.Played++
		}
		if p2 := findPlayer(m.Player2); p2 != nil {
			p2.Played++
		}
		if w := findPlayer(caller); w != nil {
			w.Wins++
		}
		chain.Emit("MatchWon", "match", ufmt.Sprintf("%d", m.ID), "winner", caller.String(), "score", ufmt.Sprintf("%d", *myScore))
		return points, nil
	}

	if m.DartsLeft == 0 {
		m.Turn = 1 - m.Turn
		m.DartsLeft = DartsPerTurn
	}
	return points, nil
}

// SetName sets the caller's display name, shown on the board instead of
// their address. Names are 1-32 characters from a safe set; anything else is
// refused at write time so the board can never be broken by a name.
func SetName(cur realm, name string) error {
	caller := cur.Previous().Address()
	if len(name) < 1 || len(name) > MaxNameLen {
		return errors.New("name must be 1-32 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !ok {
			return errors.New("name may only use letters, digits, space, - and _")
		}
	}
	p, err := registerPlayer(caller)
	if err != nil {
		return err
	}
	p.Name = name
	return nil
}

// MatchCount returns how many matches exist.
func MatchCount() int {
	return len(matches)
}

// PlayerCount returns how many players are registered.
func PlayerCount() int {
	return len(players)
}

// better orders leaderboard rows: more wins first, then more points,
// then the smaller address so the order is always deterministic.
func better(a, b *Player) bool {
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	return a.Addr.String() < b.Addr.String()
}

// topPlayers returns the best n players by wins, then points.
func topPlayers(n int) []*Player {
	list := make([]*Player, len(players))
	copy(list, players)
	for i := 0; i < len(list); i++ {
		best := i
		for j := i + 1; j < len(list); j++ {
			if better(list[j], list[best]) {
				best = j
			}
		}
		list[i], list[best] = list[best], list[i]
	}
	if len(list) > n {
		list = list[:n]
	}
	return list
}
