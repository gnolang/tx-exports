// Package arcade is the on-chain side of Skimlark, a 3D space-dodge game.
//
// The game runs in the browser. When a run ends, the Skimlark server (the
// "referee") checks that the run was possible and signs a ticket with its
// ed25519 key. The player then submits that ticket from their own wallet.
// This realm verifies the signature, makes sure the ticket belongs to the
// caller, rejects replays, recomputes the points itself and keeps the Ranks,
// personal bests, daily streaks and badges.
package arcade

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	NearMissPoints = 50       // points per near miss, same as the game
	MaxMeters      = 10000000 // sanity ceiling for one run
	BoardSize      = 50       // rows shown on the Ranks
	ticketPrefix   = "skimlark:v2"
)

// Pilot is one player's on-chain record.
type Pilot struct {
	Addr       address
	Name       string
	Best       int // best points in one run
	BestMeters int
	Runs       int
	Meters     int // total metres flown
	NearMisses int
	Streak     int // days in a row with at least one run
	BestStreak int
	LastDay    int64 // UTC day number of the last run
	LastPilot  string

	// Season quests and badges
	Quests   *avl.Tree // quest id -> badge family, each counted once
	Days     *avl.Tree // UTC day number -> true, days flown
	Values   *avl.Tree // badge id -> the value its tier is worked out from
	BestRank int       // best position ever reached on these Ranks (1 is top), 0 if never ranked
}

// InitialAdmin can set the referee key and pause submissions.
// The admin can rotate the referee key, pause submissions and hand the role over.
const InitialAdmin address = "g1exp9dk6dlmsjchf2ppyet6h8w2derp6p45292d" // the Skimlark owner's Adena wallet

var (
	admin   address // the deployer; can rotate the referee key
	referee []byte  // ed25519 public key of the Skimlark server

	pilots = avl.NewTree() // address -> *Pilot
	names  = avl.NewTree() // lowercase name -> address
	board  = avl.NewTree() // boardKey(points, addr) -> address, ascending
	used   = avl.NewTree() // run id -> true, to stop replays
	total  = struct{ Runs, Meters, Quests int }{}
	paused bool
)

// InitialReferee is the Skimlark server's ed25519 public key (from REFEREE_SEED), so runs can be saved
// as soon as the realm is deployed. The admin can still rotate it with SetReferee.
const InitialReferee = "27fd4ce0f67d36bd54b933caec116d303fd11e40c4311770592732f25731e19a"

func init() {
	admin = InitialAdmin
	if k, err := hex.DecodeString(InitialReferee); err == nil && len(k) == 32 {
		referee = k
	}
}

// ---------------------------------------------------------------- admin

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the admin can do this")
	}
}

// SetReferee sets the server's ed25519 public key (64 hex characters).
func SetReferee(cur realm, pubKeyHex string) {
	assertAdmin(cur)
	key, err := hex.DecodeString(pubKeyHex)
	if err != nil || len(key) != 32 {
		panic("referee key must be 32 bytes of hex")
	}
	referee = key
	chain.Emit("RefereeSet", "key", pubKeyHex)
}

// SetPaused stops or restarts score submissions (for emergencies).
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
}

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, to address) {
	assertAdmin(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
}

// ---------------------------------------------------------------- players

// SetName gives the caller a pilot name: 3 to 16 letters, digits or _, starting with a letter, unique.
func SetName(cur realm, name string) {
	caller := cur.Previous().Address()
	if !validName(name) {
		panic("name must be 3-16 letters, digits or _, starting with a letter")
	}
	key := strings.ToLower(name)
	if v, ok := names.Get(key).(address); ok && v != caller {
		panic("name is taken")
	}
	p := getOrNew(caller)
	if p.Name != "" {
		names.Remove(strings.ToLower(p.Name))
	}
	p.Name = name
	names.Set(key, caller)
	chain.Emit("NameSet", "pilot", caller.String(), "name", name)
}

// SubmitRun records a run. ticket is the text the referee signed and sigHex
// its ed25519 signature. Returns the points the run is worth.
func SubmitRun(cur realm, ticket, sigHex string) int {
	if paused {
		panic("submissions are paused")
	}
	if len(referee) != 32 {
		panic("referee key not set")
	}
	caller := cur.Previous().Address()

	sig, err := hex.DecodeString(sigHex)
	if err != nil || len(sig) != 64 {
		panic("bad signature encoding")
	}
	if !ed25519.Verify(referee, []byte(ticket), sig) {
		panic("signature does not match the referee key")
	}

	t := parseTicket(ticket)
	if t.chainID != runtime.ChainID() {
		panic("ticket is for another chain")
	}
	if t.player != caller {
		panic("ticket belongs to another player")
	}
	if used.Has(t.runID) {
		panic("run already submitted")
	}
	if t.nearMisses > MaxNearMisses(t.meters) {
		panic("too many near misses for that distance")
	}
	used.Set(t.runID, true)

	points := Points(t.meters, t.nearMisses)
	p := getOrNew(caller)
	p.Runs++
	p.Meters += t.meters
	p.NearMisses += t.nearMisses
	p.LastPilot = t.pilot
	updateStreak(p, time.Now().Unix()/86400)
	if points > p.Best {
		if p.Best > 0 {
			board.Remove(boardKey(p.Best, caller))
		}
		p.Best = points
		p.BestMeters = t.meters
		board.Set(boardKey(points, caller), caller)
	}
	total.Runs++
	total.Meters += t.meters

	// Season quests and badges
	p.recordDays(append(t.days, t.day))
	newQuests := p.recordQuests(t.quests)
	p.raise("streak", t.questStreak)
	p.recordFeats(t.meters, t.nearMisses, t.livesUsed, t.zone)
	if r := RankOf(caller); r > 0 && (p.BestRank == 0 || r < p.BestRank) {
		p.BestRank = r
	}
	total.Quests += newQuests

	chain.Emit("Run",
		"pilot", caller.String(),
		"run", t.runID,
		"meters", strconv.Itoa(t.meters),
		"nearMisses", strconv.Itoa(t.nearMisses),
		"points", strconv.Itoa(points),
		"quests", strconv.Itoa(newQuests),
	)
	return points
}

// ---------------------------------------------------------------- reads

// Points is the game's scoring rule: 1 per metre plus 50 per near miss.
func Points(meters, nearMisses int) int { return meters + NearMissPoints*nearMisses }

// MaxNearMisses is the most near misses a run of this length can have (same rule as the server).
func MaxNearMisses(meters int) int { return meters/5 + 3 }

// BestOf returns a player's best points (0 if they never flew).
func BestOf(addr address) int {
	if p := get(addr); p != nil {
		return p.Best
	}
	return 0
}

// RankOf returns a player's position on the Ranks (1 is top), or 0 if unranked.
func RankOf(addr address) int {
	p := get(addr)
	if p == nil || p.Best == 0 {
		return 0
	}
	// board is ascending by key, and keys sort best-first
	idx := 0
	board.Iterate("", boardKey(p.Best, addr), func(string, any) bool { idx++; return false })
	return idx + 1
}

// StreakOf returns a player's current streak in days.
func StreakOf(addr address) int {
	if p := get(addr); p != nil {
		return p.Streak
	}
	return 0
}

// PilotCount is how many addresses have flown or named a pilot.
func PilotCount() int { return pilots.Size() }

// Referee returns the current referee key as hex.
func Referee() string { return hex.EncodeToString(referee) }

// Admin returns the admin address.
func Admin() address { return admin }

// ---------------------------------------------------------------- helpers

type questDone struct{ id, family string }

type ticketData struct {
	chainID     string
	player      address
	runID       string
	meters      int
	nearMisses  int
	pilot       string
	livesUsed   int
	zone        int
	day         int
	questStreak int
	days        []int
	quests      []questDone
}

// Ticket format (v2), signed by the referee:
//
//	skimlark:v2:<chainID>:<player>:<runID>:<meters>:<nearMisses>:<pilot>:<livesUsed>:<zone>:<day>:<questStreak>:<days>:<quests>
//
// days: comma-separated UTC day numbers flown in the last week ("-" for none).
// quests: comma-separated <questID>.<family> completed in the last week ("-" for none).
func parseTicket(s string) ticketData {
	parts := strings.Split(s, ":")
	if len(parts) != 14 || parts[0]+":"+parts[1] != ticketPrefix {
		panic("malformed ticket")
	}
	runID := parts[4]
	if len(runID) < 8 || len(runID) > 64 || !isWord(runID) {
		panic("bad run id")
	}
	pilot := parts[7]
	if len(pilot) == 0 || len(pilot) > 16 || !isWord(pilot) {
		panic("bad pilot")
	}
	t := ticketData{
		chainID:     parts[2],
		player:      address(parts[3]),
		runID:       runID,
		meters:      atoiRange(parts[5], 0, MaxMeters, "meters"),
		nearMisses:  atoiRange(parts[6], 0, MaxMeters, "near misses"),
		pilot:       pilot,
		livesUsed:   atoiRange(parts[8], 0, 99, "lives"),
		zone:        atoiRange(parts[9], 1, 1000, "zone"),
		day:         atoiRange(parts[10], 0, 1000000, "day"),
		questStreak: atoiRange(parts[11], 0, 100000, "streak"),
	}
	if parts[12] != "-" {
		for _, d := range strings.Split(parts[12], ",") {
			n := atoiRange(d, 0, 1000000, "days")
			if n > t.day || n <= t.day-7 {
				panic("bad days")
			}
			t.days = append(t.days, n)
		}
		if len(t.days) > 7 {
			panic("bad days")
		}
	}
	if parts[13] != "-" {
		list := strings.Split(parts[13], ",")
		if len(list) > 40 {
			panic("too many quests")
		}
		for _, q := range list {
			dot := strings.LastIndex(q, ".")
			if dot < 3 || dot > 40 || !isWord(q[:dot]) || !isWord(q[dot+1:]) {
				panic("bad quest")
			}
			t.quests = append(t.quests, questDone{q[:dot], q[dot+1:]})
		}
	}
	return t
}

func atoiRange(s string, lo, hi int, what string) int {
	n, err := strconv.Atoi(s)
	if err != nil || n < lo || n > hi || strconv.Itoa(n) != s {
		panic("bad " + what)
	}
	return n
}

func isWord(s string) bool {
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

func validName(s string) bool {
	if len(s) < 3 || len(s) > 16 {
		return false
	}
	c := s[0]
	if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
		return false
	}
	return isWord(s) && !strings.Contains(s, "-")
}

func updateStreak(p *Pilot, day int64) {
	switch {
	case p.Streak > 0 && day == p.LastDay:
		// already counted today
	case p.Streak > 0 && day == p.LastDay+1:
		p.Streak++
	default:
		p.Streak = 1
	}
	p.LastDay = day
	if p.Streak > p.BestStreak {
		p.BestStreak = p.Streak
	}
}

// boardKey sorts best-first in ascending order: inverted, zero-padded points, then address.
func boardKey(points int, addr address) string {
	inv := strconv.Itoa(MaxMeters*1000 - points)
	return strings.Repeat("0", 12-len(inv)) + inv + ":" + addr.String()
}

func get(addr address) *Pilot {
	if v, ok := pilots.Get(addr.String()).(*Pilot); ok {
		return v
	}
	return nil
}

func getOrNew(addr address) *Pilot {
	if p := get(addr); p != nil {
		return p
	}
	p := &Pilot{Addr: addr}
	pilots.Set(addr.String(), p)
	return p
}

// RunsOf returns how many runs a player has submitted.
func RunsOf(addr address) int {
	if p := get(addr); p != nil {
		return p.Runs
	}
	return 0
}

// MetersOf returns a player's total distance flown.
func MetersOf(addr address) int {
	if p := get(addr); p != nil {
		return p.Meters
	}
	return 0
}

// Top returns the best n pilots for apps, one per line: rank|address|name|pilot|points|metres.
// Names and pilot ids are plain words, so "|" never appears inside a field.
func Top(n int) string {
	if n < 1 || n > 100 {
		n = 100
	}
	var sb strings.Builder
	rank := 0
	board.Iterate("", "", func(_ string, v any) bool {
		p := get(v.(address))
		rank++
		sb.WriteString(strconv.Itoa(rank) + "|" + p.Addr.String() + "|" + p.Name + "|" + p.LastPilot + "|" +
			strconv.Itoa(p.Best) + "|" + strconv.Itoa(p.BestMeters) + "\n")
		return rank >= n
	})
	return sb.String()
}
