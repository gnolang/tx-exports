// Package world is the Hexhold season world: one hex map shared by everyone,
// played in epochs with hidden orders.
//
// Orders for turn k are committed as a hash during epoch k and revealed during
// epoch k+1. One Play call does both: it reveals the last turn and commits the
// next. Once epoch k+1 is over, anyone can call Crank to resolve turn k, a few
// units of work at a time if the turn is large.
//
// A player who commits and does not reveal loses part of their gold. A player
// who sends nothing just sits the turn out.
//
// Only pending orders are hidden. Everything else this realm stores, the map
// included, is public; any fog of war is up to the client.
package world

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/commit/v1"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

const (
	pkgPath = "gno.land/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v1"
	admin   = address("g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj")

	maxStep         = 128 // units of work in one Crank call
	checkpointEvery = 8   // log entries between stored copies of the world

	defaultEpoch = 900 // seconds
	defaultTurns = 96  // a 24-hour season
)

// mapConfig holds the settings of every season's map, chosen with the season
// simulator (scripts/simulate.sh).
var mapConfig = engine.Config{Radius: 8, MaxPlayers: 32, FreeHexes: 12, Upkeep: 32, Shield: 6}

var (
	rules   = engine.NewRuleset()
	loadout = [engine.NumClasses]int{0, 1, 2} // the basic spearman, rider and archer

	current *season
	past    []result
)

func init() {
	current = newSeason(1, time.Now().Unix(), defaultEpoch, defaultTurns, []byte(pkgPath))
}

// Join gives the caller a seat and a keep, and returns their player number. A
// player who has lost all their land calls it again to start over.
func Join(cur realm) int {
	s := current
	caller := cur.Previous().Address()
	if s.epoch() > s.turns {
		panic("the season takes no more orders; wait for the next one")
	}
	if s.world.Resolving() {
		panic("turn " + strconv.Itoa(s.resolved+1) + " is being resolved; try again in a few seconds")
	}
	if p := s.seat(caller); p > 0 {
		if err := s.world.Respawn(p); err != nil {
			panic(err.Error())
		}
		s.log = append(s.log, entry{kind: respawned, player: p})
		chain.Emit("Respawned", "player", strconv.Itoa(p))
		return p
	}
	p, err := s.world.AddPlayer(loadout)
	if err != nil {
		panic(err.Error())
	}
	s.seats = append(s.seats, caller)
	s.log = append(s.log, entry{kind: joined, player: p})
	chain.Emit("Joined", "player", strconv.Itoa(p), "address", caller.String())
	return p
}

// Play is a player's one call per epoch. turn must be the turn that is open
// for orders now. If salt is given, orders and salt reveal what the caller
// committed for the turn before. If commitment is given, it is the caller's
// hidden orders for this turn: see Commitment. Either part can be left empty.
func Play(cur realm, turn int, commitment, orders, salt string) {
	s := current
	p := s.seat(cur.Previous().Address())
	if p == 0 {
		panic("join the world first")
	}
	if open := s.epoch(); turn != open {
		panic("turn " + strconv.Itoa(open) + " is open now, not turn " + strconv.Itoa(turn))
	}
	if salt != "" {
		r := s.round(turn - 1)
		if r == nil {
			panic("nothing to reveal for turn " + strconv.Itoa(turn-1))
		}
		if err := r.Reveal(p, orders, salt); err != nil {
			panic(err.Error())
		}
	}
	if commitment != "" {
		if turn > s.turns {
			panic("the season ends with turn " + strconv.Itoa(s.turns))
		}
		if err := s.openRound(turn).Commit(p, commitment); err != nil {
			panic(err.Error())
		}
	}
}

// Commitment is the hash a player commits to for a turn. It runs as a free
// query, but orders sent to a query are seen by the node that answers it:
// clients should compute the same hash themselves (see the commit package).
func Commitment(turn, player int, orders, salt string) string {
	return commit.Hash(current.scope, turn, player, orders, salt)
}

// Crank resolves the next turn that is due, doing at most limit units of work.
// Anyone can call it. It returns what it did; call again while it says there
// is more to do.
func Crank(cur realm, limit int) string {
	if limit < 1 || limit > maxStep {
		panic("limit must be 1 to " + strconv.Itoa(maxStep))
	}
	s := current
	if s.pending == nil {
		if s.over() {
			current = s.next()
			return "season " + strconv.Itoa(s.number) + " is over; season " + strconv.Itoa(current.number) + " has begun"
		}
		t := s.resolved + 1
		if !s.due(t) {
			return "nothing to do"
		}
		s.begin(t)
	}
	t := s.resolved + 1
	s.count(s.world.Step(s.pending, limit))
	if !s.pending.Done() {
		return "turn " + strconv.Itoa(t) + ": more to do"
	}
	s.finish()
	return "turn " + strconv.Itoa(t) + " resolved"
}

// NewSeason ends the current season at once and starts the next one with the
// given epoch length and number of turns. Only the admin can call it.
func NewSeason(cur realm, epochSeconds, turns int) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if epochSeconds < 10 || turns < 1 || turns > 10000 {
		panic("bad season settings")
	}
	s := current
	current = s.next()
	current.length = int64(epochSeconds)
	current.turns = turns
}

// result is what is kept of a finished season.
type result struct {
	number  int
	turns   int // resolved
	players int
	winner  address
	score   int
	hash    string // of the final world, which seeds the next map
}

// next closes the season and returns the one after it, whose map is drawn from
// the hash of this one's final state.
func (s *season) next() *season {
	r := result{number: s.number, turns: s.resolved, players: len(s.seats), hash: s.world.Hash()}
	if p := s.world.Leader(); p > 0 {
		r.winner, r.score = s.seats[p-1], s.world.Player(p).Score
	}
	past = append(past, r)
	chain.Emit("SeasonEnded", "season", strconv.Itoa(s.number), "winner", r.winner.String(), "hash", r.hash)
	sum := sha256.Sum256(s.world.Bytes())
	return newSeason(s.number+1, time.Now().Unix(), s.length, s.turns, sum[:])
}
