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
// House bots hold a few seats from the start of each season, so the map is
// never empty. A bot plays in the open: its orders are computed in the crank
// and stored with the turn. When the world is full, a newcomer takes the seat
// of the weakest bot, or of the person who has been away longest.
//
// Only pending orders are hidden. Everything else this realm stores, the map
// included, is public; any fog of war is up to the client.
package world

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/commit/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
)

const (
	pkgPath = "gno.land/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v4"
	admin   = address("g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj")

	maxStep         = 128      // units of work in one Crank call
	checkpointEvery = 8        // log entries between stored copies of the world
	idleSeconds     = 4 * 3600 // a person away this long can lose their seat to a newcomer
	maxHouseBots    = 16

	defaultEpoch = 900 // seconds
	defaultTurns = 96  // a 24-hour season
	defaultBots  = 8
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

// The first season starts with the first Crank, not at deployment: building
// a season costs more gas than the testnet lets a package approval use, and
// the approval runs init.

// live returns the current season, or panics before the first one.
func live() *season {
	if current == nil {
		panic("the first season has not started yet: it starts with the first Crank")
	}
	return current
}

// Join gives the caller a seat and a keep, and returns their player number. A
// player who has lost all their land calls it again to start over.
//
// When every seat is taken, the caller gets the seat of the weakest house bot,
// or of the person who has not played for the longest time (at least
// four hours). That seat's land turns neutral and the newcomer starts fresh.
func Join(cur realm) int {
	return live().join(cur.Previous().Address(), loadout)
}

// JoinWith is Join with an army of the caller's choice: one unit type id for
// each class, spear, rider and archer, from the types plugins have added (see
// the plugins page). A returning player keeps the army they first chose.
func JoinWith(cur realm, spear, rider, archer int) int {
	army := [engine.NumClasses]int{spear, rider, archer}
	for c, id := range army {
		if u, ok := rules.Unit(id); !ok || u.Class != c {
			panic("unit type " + strconv.Itoa(id) + " is not a " + pages.ClassWord(c) + " type")
		}
	}
	return live().join(cur.Previous().Address(), army)
}

func (s *season) join(caller address, army [engine.NumClasses]int) int {
	open := s.epoch()
	if open > s.turns {
		panic("the season takes no more orders; wait for the next one")
	}
	if s.world.Resolving() {
		panic("turn " + strconv.Itoa(s.resolved+1) + " is being resolved; try again in a few seconds")
	}
	if p := s.seat(caller); p > 0 {
		if err := s.world.Respawn(p); err != nil {
			panic(err.Error())
		}
		s.seats[p-1].seen = time.Now().Unix()
		s.log = append(s.log, entry{kind: respawned, player: p})
		chain.Emit("Respawned", "player", strconv.Itoa(p))
		return p
	}
	units := armyText(army)
	if p, err := s.world.AddPlayer(army); err == nil {
		s.seats = append(s.seats, seat{owner: caller, seen: time.Now().Unix()})
		s.log = append(s.log, entry{kind: joined, player: p, units: units})
		chain.Emit("Joined", "player", strconv.Itoa(p), "address", caller.String())
		return p
	}
	p := s.vacant()
	if p == 0 {
		panic("every seat is taken by an active player; try again later")
	}
	if err := s.world.Replace(p, army); err != nil {
		panic(err.Error())
	}
	for _, r := range s.rounds {
		r.Drop(p)
	}
	s.forget(p)
	s.seats[p-1] = seat{owner: caller, seen: time.Now().Unix()}
	s.log = append(s.log, entry{kind: replaced, player: p, units: units})
	chain.Emit("Joined", "player", strconv.Itoa(p), "address", caller.String(), "replaced", "true")
	return p
}

// Play is a player's one call per epoch. turn must be the turn that is open
// for orders now. If salt is given, orders and salt reveal what the caller
// committed for the turn before. If commitment is given, it is the caller's
// hidden orders for this turn: see Commitment. Either part can be left empty.
func Play(cur realm, turn int, commitment, orders, salt string) {
	s := live()
	p := s.seat(cur.Previous().Address())
	if p == 0 {
		panic("join the world first")
	}
	if open := s.epoch(); turn != open {
		panic("turn " + strconv.Itoa(open) + " is open now, not turn " + strconv.Itoa(turn))
	}
	s.seats[p-1].seen = time.Now().Unix()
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
	return commit.Hash(live().scope, turn, player, orders, salt)
}

// Crank resolves the next turn that is due, doing at most limit units of work.
// Anyone can call it. It returns what it did; call again while it says there
// is more to do. The first call starts the first season.
func Crank(cur realm, limit int) string {
	if limit < 1 || limit > maxStep {
		panic("limit must be 1 to " + strconv.Itoa(maxStep))
	}
	if current == nil {
		current = newSeason(1, time.Now().Unix(), defaultEpoch, defaultTurns, defaultBots, []byte(pkgPath))
		return "season 1 has begun"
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
// given epoch length, number of turns and house bots. Only the admin can call
// it.
func NewSeason(cur realm, epochSeconds, turns, houseBots int) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if epochSeconds < 10 || turns < 1 || turns > 10000 || houseBots < 0 || houseBots > maxHouseBots {
		panic("bad season settings")
	}
	if current == nil {
		current = newSeason(1, time.Now().Unix(), int64(epochSeconds), turns, houseBots, []byte(pkgPath))
		return
	}
	s := current
	s.length, s.turns, s.houseBots = int64(epochSeconds), turns, houseBots
	current = s.next()
}

// result is what is kept of a finished season.
type result struct {
	number  int
	turns   int // resolved
	players int // people, not house bots
	winner  address
	leader  string // the winner's name; a house bot can win too
	score   int
	hash    string // of the final world, which seeds the next map
	final   string // the final world's bytes
	owners  string // who held each seat; see season.owners
}

// next closes the season and returns the one after it, with the same
// settings and a map drawn from the hash of this one's final state. A season
// in which no turn was resolved is not kept.
func (s *season) next() *season {
	r := result{number: s.number, turns: s.resolved, hash: s.world.Hash(), final: string(s.world.Bytes()), owners: s.owners()}
	for _, st := range s.seats {
		if !st.bot() {
			r.players++
		}
	}
	if p := s.world.Leader(); p > 0 {
		r.winner, r.leader, r.score = s.seats[p-1].owner, s.name(p), s.world.Player(p).Score
	}
	if r.turns > 0 {
		past = append(past, r)
		s.award()
	}
	chain.Emit("SeasonEnded", "season", strconv.Itoa(s.number), "turns", strconv.Itoa(r.turns),
		"winner", r.winner.String(), "hash", r.hash)
	sum := sha256.Sum256(s.world.Bytes())
	return newSeason(s.number+1, time.Now().Unix(), s.length, s.turns, s.houseBots, sum[:])
}
