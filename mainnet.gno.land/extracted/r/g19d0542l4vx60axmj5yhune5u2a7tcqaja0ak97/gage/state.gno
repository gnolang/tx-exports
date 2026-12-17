// Package gage is the Gage claim registry.
//
// An author deploys a claim realm, which registers a guarded check here.
// The author then stakes GNOT behind it. Anyone may commit to an input,
// wait RevealDelay blocks and reveal it; the registry runs the check and,
// if it fails, pays the whole pot to the challenger in that transaction.
// If nobody breaks the claim before its expiry, Settle returns every stake
// and records the claim as Held.
//
// There is no owner, no admin function and no fee. See SECURITY.md in the
// repository for the threat model.
package gage

import (
	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Protocol parameters. They are constants: nobody can change them.
const (
	Denom = "ugnot"

	// MinStake is the smallest first stake and the smallest top-up.
	MinStake int64 = 1_000_000 // 1 GNOT

	// MinDuration and MaxDuration bound how far ahead an expiry may be.
	MinDuration int64 = 30
	MaxDuration int64 = 20_000_000

	// RevealDelay is how many blocks must pass between a commit and its
	// reveal. RevealWindow is how long the reveal stays possible after that.
	RevealDelay  int64 = 2
	RevealWindow int64 = 300

	// ExpiringWindow is only a display hint: an Open claim this close to
	// its expiry is reported as "expiring".
	ExpiringWindow int64 = 600

	// MaxBackers bounds the refunds Settle has to send in one transaction.
	MaxBackers = 64

	// MaxLiveCommits bounds one challenger's unrevealed commits per claim.
	MaxLiveCommits = 8
)

// State of a claim.
type State uint8

const (
	Pending State = iota // registered, waiting for the author's stake
	Open                 // staked and breakable
	Broken               // a challenger revealed a counterexample
	Held                 // expired unbroken; stakes returned
)

func (s State) String() string {
	switch s {
	case Pending:
		return "pending"
	case Open:
		return "open"
	case Broken:
		return "broken"
	case Held:
		return "held"
	}
	return "unknown"
}

type backer struct {
	addr   address
	amount int64
}

const (
	commitLive uint8 = iota
	commitFailed
	commitWon
)

type commit struct {
	challenger   address
	hash         string
	height       int64
	status       uint8
	revealHeight int64
}

type claimRec struct {
	id     uint64
	path   string // pkgpath of the claim realm; its source is the claim
	author address
	claim  pg.Claim // the registry's own copy
	meta   pg.Meta

	state         State
	pot           int64
	createdHeight int64
	openedHeight  int64
	openedTime    int64 // unix seconds of the block that opened it
	expiry        int64
	backers       []backer

	commits     []commit
	commitUntil int64 // last block at which a pending commit may reveal
	failedTries int

	// Standing accrual: GNOT·blocks accumulated up to accruedAt.
	accrued   int64
	accruedAt int64

	brokenBy     address
	brokenHeight int64
	brokenInput  string
	brokenReason string
	brokenPanic  bool
	payout       int64

	heldHeight int64
	standing   int64 // credited to the author when Held
}

type authorRec struct {
	claims   []uint64
	standing int64
	held     int
	broken   int
}

type breakRec struct {
	claim  uint64
	height int64
	amount int64
}

type breakerRec struct {
	breaks []breakRec
	earned int64
}

type commitRef struct {
	claim uint64
	index int
}

type activity struct {
	height int64
	time   int64
	kind   string
	claim  uint64
	actor  address
	amount int64
	note   string
}

// All state is unexported and reachable only through the functions below.
var (
	claims   []*claimRec                 // claim id = index + 1
	byPath   = map[string]uint64{}       // claim realm pkgpath -> id
	authors  = map[address]*authorRec{}  // author -> record
	authorIx []address                   // insertion order, for listings
	breakers = map[address]*breakerRec{} // challenger -> record
	breakIx  []address
	backings = map[address][]uint64{}    // backer -> claim ids
	pendings = map[address][]commitRef{} // challenger -> their commits
	feed     []activity

	totalLocked   int64 // sum of pots of Open claims
	totalPaidOut  int64 // paid to challengers
	totalReturned int64 // returned to backers
	nOpen         int
	nBroken       int
	nHeld         int

	// running is true while a claim's check executes inside Reveal.
	// Every state-changing entry point refuses to run while it is set.
	running bool
)

// selfAddr and selfPath are this realm's own address and package path.
var (
	selfAddr address
	selfPath string
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = cur.PkgPath()
}

func getClaim(id uint64) *claimRec {
	if id == 0 || id > uint64(len(claims)) {
		panic("gage: no such claim")
	}
	return claims[id-1]
}

func assertIdle() {
	if running {
		panic("gage: re-entrant call while a claim is being checked")
	}
}
