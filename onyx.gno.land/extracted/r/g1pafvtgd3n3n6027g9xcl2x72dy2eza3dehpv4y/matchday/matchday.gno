// Package matchday is a free football prediction league.
//
// Fans pick the scoreline of real matches before kickoff. An exact score
// earns 3 points, the right result earns 1. Picks lock at kickoff using the
// chain's block time, the admin enters final scores, and a leaderboard
// renders in gnoweb. No coins are staked, held or paid out by this realm.
package matchday

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
)

type matchStatus int

const (
	statusScheduled matchStatus = iota
	statusFinal
	statusVoid
)

func (s matchStatus) String() string {
	switch s {
	case statusFinal:
		return "final"
	case statusVoid:
		return "void"
	}
	return "scheduled"
}

type match struct {
	id        string
	week      int
	home      string
	away      string
	kickoff   int64 // unix seconds, utc
	status    matchStatus
	homeGoals int
	awayGoals int

	// crowd counts, kept in step with picks
	picks     int
	homeWins  int
	draws     int
	awayWins  int
	scoreline *avl.Tree // "h-a" -> int count
}

type prediction struct {
	home   int
	away   int
	at     int64 // unix seconds of the last change
	points int
	scored bool
}

type player struct {
	addr    address
	name    string
	seq     int   // join order, used to break ties
	joined  int64 // unix seconds of the first pick
	points  int
	exact   int
	correct int
	settled int       // picks on matches that are final
	picks   *avl.Tree // matchID -> true
}

var (
	admin       address
	realmPath   string
	currentWeek = 1

	matches    = avl.NewTree() // matchID -> *match
	weekLabels = avl.NewTree() // padded week -> string
	weekIndex  = avl.NewTree() // padded week -> *avl.Tree (matchID -> true)
	picksByID  = avl.NewTree() // matchID -> *avl.Tree (address -> *prediction)
	players    = avl.NewTree() // address -> *player
	names      = avl.NewTree() // name -> address

	matchSeq   int
	playerSeq  int
	totalPicks int
)

func init() {
	// the deployer becomes the admin. this is only readable during init.
	admin = unsafe.PreviousRealm().Address()
	realmPath = unsafe.CurrentRealm().PkgPath()
}

// Pick saves or updates your predicted scoreline for a match.
// Picks can be changed any number of times until kickoff.
func Pick(cur realm, matchID string, home, away int) {
	caller := cur.Previous().Address()
	m := mustMatch(matchID)
	if m.status != statusScheduled {
		panic("this match is " + m.status.String() + ", picks are closed")
	}
	now := time.Now().Unix()
	if now >= m.kickoff {
		panic("picks locked at kickoff")
	}
	if !validGoals(home) || !validGoals(away) {
		panic("goals must be between 0 and " + strconv.Itoa(maxGoals))
	}

	p := getOrCreatePlayer(caller, now)
	tree := picksFor(m.id)
	key := caller.String()
	if v := tree.Get(key); v != nil {
		old := v.(*prediction)
		crowdRemove(m, old.home, old.away)
		old.home, old.away, old.at = home, away, now
	} else {
		tree.Set(key, &prediction{home: home, away: away, at: now})
		p.picks.Set(m.id, true)
		m.picks++
		totalPicks++
	}
	crowdAdd(m, home, away)
}

// SetName sets the display name shown on the leaderboard.
// Names are 3 to 20 characters: lowercase letters, numbers or underscores.
func SetName(cur realm, name string) {
	caller := cur.Previous().Address()
	if !validName(name) {
		panic("names are 3 to 20 characters: a-z, 0-9 or _")
	}
	if owner := names.Get(name); owner != nil {
		if owner.(address) == caller {
			return
		}
		panic("that name is taken")
	}
	p := getOrCreatePlayer(caller, time.Now().Unix())
	if p.name != "" {
		names.Remove(p.name)
	}
	p.name = name
	names.Set(name, caller)
}

// Admin returns the address allowed to add fixtures and enter results.
func Admin() address {
	return admin
}

// CurrentWeek returns the matchweek shown on the home page.
func CurrentWeek() int {
	return currentWeek
}

// -- helpers

func mustMatch(id string) *match {
	v := matches.Get(normalizeID(id))
	ok := v != nil
	if !ok {
		panic("unknown match " + id)
	}
	return v.(*match)
}

// normalizeID accepts "7", "07" or "0007" and returns the stored key.
func normalizeID(id string) string {
	id = strings.TrimSpace(id)
	n, err := strconv.Atoi(id)
	if err != nil || n <= 0 {
		return id
	}
	return padID(n)
}

func padID(n int) string {
	return pad(n, 4)
}

func padWeek(n int) string {
	return pad(n, 3)
}

func pad(n, width int) string {
	s := strconv.Itoa(n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func picksFor(id string) *avl.Tree {
	if v := picksByID.Get(id); v != nil {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	picksByID.Set(id, t)
	return t
}

func getPlayer(addr address) (*player, bool) {
	v := players.Get(addr.String())
	ok := v != nil
	if !ok {
		return nil, false
	}
	return v.(*player), true
}

func getOrCreatePlayer(addr address, now int64) *player {
	if p, ok := getPlayer(addr); ok {
		return p
	}
	playerSeq++
	p := &player{addr: addr, seq: playerSeq, joined: now, picks: avl.NewTree()}
	players.Set(addr.String(), p)
	return p
}

func crowdAdd(m *match, home, away int) {
	crowdShift(m, home, away, 1)
}

func crowdRemove(m *match, home, away int) {
	crowdShift(m, home, away, -1)
}

func crowdShift(m *match, home, away, delta int) {
	switch outcome(home, away) {
	case 1:
		m.homeWins += delta
	case -1:
		m.awayWins += delta
	default:
		m.draws += delta
	}
	key := strconv.Itoa(home) + "-" + strconv.Itoa(away)
	count := 0
	if v := m.scoreline.Get(key); v != nil {
		count = v.(int)
	}
	count += delta
	if count <= 0 {
		m.scoreline.Remove(key)
		return
	}
	m.scoreline.Set(key, count)
}

func validName(name string) bool {
	if len(name) < 3 || len(name) > 20 {
		return false
	}
	for _, r := range name {
		if !(r >= 'a' && r <= 'z') && !(r >= '0' && r <= '9') && r != '_' {
			return false
		}
	}
	return true
}

func validTeam(name string) bool {
	if len(name) < 2 || len(name) > 32 {
		return false
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '.' || r == '-' || r == '&' || r == '\''
		if !ok {
			return false
		}
	}
	return true
}
