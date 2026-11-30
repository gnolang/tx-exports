// Package journeyman is an on-chain guild of coding trials for Gno.
//
// You learn Gno by deploying a realm of your own. That realm hands its
// functions to journeyman (SubmitGreet, SubmitFizzBuzz, ...). Journeyman
// calls them with test cases seeded by the block height, grades them
// inside the transaction and records the result: a rank, a badge, a place
// on the board and, when you fail, the exact case you got wrong.
//
// Nothing here is uploaded or trusted: only code that is deployed on chain,
// in your own namespace, can be graded.
package journeyman

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/trialkit"
)

// Solve is a passed trial.
type Solve struct {
	Realm    string // the realm whose code passed
	Height   int64  // block it passed at
	Attempts int    // attempts on this trial, including the passing one
	First    bool   // first player ever to pass this trial
}

// Player is one address's progress.
type Player struct {
	Addr      address
	Solved    map[string]*Solve
	Tries     map[string]int // attempts per trial
	Attempts  int
	Joined    int64
	LastFail  string // last failure summary, shown on the profile
	LastRealm string
}

// Attempt is one graded submission.
type Attempt struct {
	N      int
	Trial  string
	Player address
	Realm  string
	Height int64
	Passed bool
	Note   string
}

const recentMax = 30

var (
	players   = map[string]*Player{}
	order     []string          // join order of player addresses
	firsts    = map[string]string{} // trial id -> first solver address
	solvers   = map[string][]string{} // trial id -> solver addresses in order
	recent    []Attempt
	attempts  int
	passes    int
	grading   bool // re-entrancy guard
)

// gate checks that the call comes from deployed code in the signer's own
// namespace and returns the player address and the submitting realm path.
func gate(cur realm) (address, string) {
	if grading {
		panic("journeyman: already grading (no re-entrancy)")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		panic("journeyman: submit from a realm you deployed (gno.land/r/<your-address>/...), not from MsgCall or MsgRun")
	}
	path := prev.PkgPath()
	who := unsafe.OriginCaller()
	if !strings.HasPrefix(path, "gno.land/r/"+who.String()+"/") {
		panic("journeyman: the submitting realm must live under gno.land/r/" + who.String() + "/")
	}
	return who, path
}

func playerOf(who address) *Player {
	k := who.String()
	p, ok := players[k]
	if !ok {
		p = &Player{Addr: who, Solved: map[string]*Solve{}, Tries: map[string]int{}, Joined: runtime.ChainHeight()}
		players[k] = p
		order = append(order, k)
	}
	return p
}

func seedFor(trial, realmPath string) uint64 {
	return trialkit.Seed(trial, realmPath, strconv.FormatInt(runtime.ChainHeight(), 10), strconv.Itoa(attempts))
}

// record stores the outcome of a grading run and returns the verdict line.
func record(who address, realmPath string, rep trialkit.Report) string {
	p := playerOf(who)
	attempts++
	p.Attempts++
	p.Tries[rep.Trial]++
	p.LastRealm = realmPath
	h := runtime.ChainHeight()
	verdict := rep.Summary()
	ok := rep.OK()
	if ok {
		passes++
		if _, done := p.Solved[rep.Trial]; !done {
			s := &Solve{Realm: realmPath, Height: h, Attempts: p.Tries[rep.Trial]}
			if _, taken := firsts[rep.Trial]; !taken {
				firsts[rep.Trial] = who.String()
				s.First = true
				verdict += " · first in the guild to pass it"
			}
			p.Solved[rep.Trial] = s
			solvers[rep.Trial] = append(solvers[rep.Trial], who.String())
		}
		verdict += " · rank: " + trialkit.Rank(len(p.Solved))
		if p.LastFail != "" && strings.Contains(p.LastFail, " "+rep.Trial+" ") {
			p.LastFail = ""
		}
	} else {
		p.LastFail = verdict
	}
	recent = append(recent, Attempt{N: attempts, Trial: rep.Trial, Player: who, Realm: realmPath, Height: h, Passed: ok, Note: verdict})
	if len(recent) > recentMax {
		recent = recent[len(recent)-recentMax:]
	}
	chain.Emit("Graded", "trial", rep.Trial, "player", who.String(), "realm", realmPath, "passed", strconv.FormatBool(ok))
	return verdict
}

// SubmitGreet grades trial 1: fn(name) must return "Hello, <name>!".
func SubmitGreet(cur realm, fn func(string) string) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckGreet(fn, seedFor("greet", path))
	grading = false
	return record(who, path, rep)
}

// SubmitFizzBuzz grades trial 2.
func SubmitFizzBuzz(cur realm, fn func(int) string) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckFizzBuzz(fn, seedFor("fizzbuzz", path))
	grading = false
	return record(who, path, rep)
}

// SubmitReverse grades trial 3.
func SubmitReverse(cur realm, fn func(string) string) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckReverse(fn, seedFor("reverse", path))
	grading = false
	return record(who, path, rep)
}

// SubmitPrimes grades trial 4.
func SubmitPrimes(cur realm, fn func(int) []int) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckPrimes(fn, seedFor("primes", path))
	grading = false
	return record(who, path, rep)
}

// SubmitTally grades trial 5.
func SubmitTally(cur realm, fn func(string) string) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckTally(fn, seedFor("tally", path))
	grading = false
	return record(who, path, rep)
}

// SubmitCounter grades trial 6. inc and get must keep state in your realm.
func SubmitCounter(cur realm, inc func() int, get func() int) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckCounter(inc, get, seedFor("counter", path))
	grading = false
	return record(who, path, rep)
}

// SubmitLedger grades trial 7.
func SubmitLedger(cur realm, transfer func(from, to string, amount int) bool, balance func(who string) int) string {
	who, path := gate(cur)
	grading = true
	rep := trialkit.CheckLedger(transfer, balance, seedFor("ledger", path))
	grading = false
	return record(who, path, rep)
}

// ---- read API (for other realms and frontends) ----

// RankOf returns the guild rank of addr ("Visitor" if unknown).
func RankOf(addr address) string {
	p, ok := players[addr.String()]
	if !ok {
		return "Visitor"
	}
	return trialkit.Rank(len(p.Solved))
}

// SolvedCount returns how many trials addr has passed.
func SolvedCount(addr address) int {
	p, ok := players[addr.String()]
	if !ok {
		return 0
	}
	return len(p.Solved)
}

// HasSolved reports whether addr passed trial id. Other realms can use it
// to gate features ("only Journeymen may post here").
func HasSolved(addr address, id string) bool {
	p, ok := players[addr.String()]
	if !ok {
		return false
	}
	_, done := p.Solved[id]
	return done
}

// Stats returns players, attempts and passes so far.
func Stats() (int, int, int) {
	return len(order), attempts, passes
}
