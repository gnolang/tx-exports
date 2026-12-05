// Package grants is a small community-grants realm that CONSUMES the Versura quadratic-funding
// engine instead of copying it. It has its own rounds, projects, backers and funds, and imports only
// gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf for the matching math.
//
// It is deliberately minimal (no name gate, one-transaction settlement, at most 20 projects per round)
// and exists to show that the engine is reusable. Only ugnot is accepted, and only direct user calls.
package grants

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

const (
	MaxProjects  = 20
	MaxTitleLen  = 80
	MinBack      = uint64(100_000)   // 0.1 GNOT
	MaxBackTotal = uint64(5_000_000) // 5 GNOT per backer per project
)

type Status int

const (
	Open Status = iota
	Settled
)

func (s Status) String() string {
	if s == Open {
		return "Open"
	}
	return "Settled"
}

type Project struct {
	ID        int
	Title     string
	Payout    address
	Backers   *avl.Tree // address string -> uint64 total
	Donations uint64
	Score     uint64
	Match     uint64
}

type Round struct {
	ID        int
	Title     string
	Sponsor   address
	EndHeight int64
	Pool      uint64
	Status    Status
	Refund    uint64
	Projects  *avl.Tree // key(id) -> *Project
}

var (
	rounds    = avl.NewTree() // key(id) -> *Round
	nextRound = 1
)

func key(i int) string {
	s := strconv.Itoa(i)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getRound(id int) *Round {
	v := rounds.Get(key(id))
	if v == nil {
		panic("grants: no such round")
	}
	return v.(*Round)
}

func (r *Round) project(pid int) *Project {
	v := r.Projects.Get(key(pid))
	if v == nil {
		panic("grants: no such project")
	}
	return v.(*Project)
}

func (r *Round) projectList() []*Project {
	out := make([]*Project, 0, r.Projects.Size())
	r.Projects.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Project))
		return false
	})
	return out
}

func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("grants: only user calls (maketx call) are accepted")
	}
	return prev.Address()
}

func sentUgnot() uint64 {
	coins := unsafe.OriginSend()
	if len(coins) == 0 {
		return 0
	}
	if len(coins) != 1 || coins[0].Denom != denom {
		panic("grants: only ugnot is accepted")
	}
	if coins[0].Amount < 0 {
		panic("grants: negative amount")
	}
	return uint64(coins[0].Amount)
}

func pay(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, int64(amount))})
}

// OpenRound starts a grants round. The ugnot sent with the call is the matching pool.
func OpenRound(cur realm, title string, endHeight int64) int {
	sponsor := requireUser(cur)
	pool := sentUgnot()
	if title == "" || len(title) > MaxTitleLen {
		panic("grants: title must be 1 to " + strconv.Itoa(MaxTitleLen) + " characters")
	}
	if pool == 0 {
		panic("grants: send a matching pool in ugnot")
	}
	if endHeight <= runtime.ChainHeight() {
		panic("grants: endHeight must be in the future")
	}
	id := nextRound
	nextRound++
	rounds.Set(key(id), &Round{ID: id, Title: title, Sponsor: sponsor, EndHeight: endHeight, Pool: pool, Projects: avl.NewTree()})
	chain.Emit("RoundOpened", "round", strconv.Itoa(id), "pool", strconv.FormatUint(pool, 10))
	return id
}

// Propose lists a project that will be paid at `payout`. Anyone may propose while the round is open.
func Propose(cur realm, roundID int, title string, payout address) int {
	requireUser(cur)
	r := getRound(roundID)
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("grants: round is closed")
	}
	if sentUgnot() != 0 {
		panic("grants: do not send funds when proposing")
	}
	if title == "" || len(title) > MaxTitleLen {
		panic("grants: title must be 1 to " + strconv.Itoa(MaxTitleLen) + " characters")
	}
	if !payout.IsValid() {
		panic("grants: invalid payout address")
	}
	if r.Projects.Size() >= MaxProjects {
		panic("grants: too many projects")
	}
	pid := r.Projects.Size() + 1
	r.Projects.Set(key(pid), &Project{ID: pid, Title: title, Payout: payout, Backers: avl.NewTree()})
	return pid
}

// Back adds the attached ugnot to the caller's total for a project.
func Back(cur realm, roundID, projectID int) {
	caller := requireUser(cur)
	r := getRound(roundID)
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("grants: round is closed")
	}
	p := r.project(projectID)
	amount := sentUgnot()
	if amount < MinBack {
		panic("grants: below minimum of " + strconv.FormatUint(MinBack, 10) + " ugnot")
	}
	if caller == p.Payout {
		panic("grants: a project's payout address cannot back it")
	}
	var before uint64
	if v := p.Backers.Get(caller.String()); v != nil {
		before = v.(uint64)
	}
	after := before + amount
	if after < before || after > MaxBackTotal {
		panic("grants: over the per-backer limit of " + strconv.FormatUint(MaxBackTotal, 10) + " ugnot for one project")
	}
	delta := qf.ScoreDelta(before, after) // the engine's math, not a copy

	p.Backers.Set(caller.String(), after)
	p.Donations += amount
	p.Score += delta
}

func (r *Round) excesses() []uint64 {
	ps := r.projectList()
	out := make([]uint64, len(ps))
	for i, p := range ps {
		out[i] = qf.Excess(p.Score, p.Donations)
	}
	return out
}

// Settle ends a round: it splits the pool with the Versura engine, then pays every project its backers'
// gifts plus its match and returns the unallocated remainder to the sponsor. Anyone may call it once
// the round has ended. All state is final before any coin moves.
func Settle(cur realm, roundID int) {
	r := getRound(roundID)
	if r.Status != Open {
		panic("grants: round already settled")
	}
	if runtime.ChainHeight() < r.EndHeight {
		panic("grants: round has not ended")
	}
	matches, refund := qf.Allocate(r.Pool, r.excesses(), 0)
	ps := r.projectList()
	for i, p := range ps {
		p.Match = matches[i]
	}
	r.Refund = refund
	r.Status = Settled // effects first

	for _, p := range ps {
		pay(cur, p.Payout, p.Donations+p.Match)
	}
	pay(cur, r.Sponsor, refund)
	chain.Emit("Settled", "round", strconv.Itoa(roundID), "refund", strconv.FormatUint(refund, 10))
}

// RoundInfo returns a round's status, pool, total backed and project count.
func RoundInfo(roundID int) (status string, pool, backed uint64, projects int) {
	r := getRound(roundID)
	var d uint64
	for _, p := range r.projectList() {
		d += p.Donations
	}
	return r.Status.String(), r.Pool, d, r.Projects.Size()
}

// ProjectInfo returns a project's backer count, donations, score and match (an estimate until settled).
func ProjectInfo(roundID, projectID int) (backers int, donations, score, match uint64) {
	r := getRound(roundID)
	p := r.project(projectID)
	match = p.Match
	if r.Status == Open {
		ps := r.projectList()
		m, _ := qf.Allocate(r.Pool, r.excesses(), 0)
		match = m[projectID-1]
		_ = ps
	}
	return p.Backers.Size(), p.Donations, p.Score, match
}

// RoundCount returns the number of rounds.
func RoundCount() int { return nextRound - 1 }
