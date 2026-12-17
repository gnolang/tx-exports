// Package pickproof runs fair allocation rounds for scarce slots: whitelists,
// grant shortlists, tickets, giveaways. The organiser fixes the rules, people
// enter, the entry list freezes, a drand beacon (verified on-chain) orders the
// entries through the fairdraw package, winners claim, unclaimed slots roll
// down an ordered waitlist, and everyone withdraws their own payout.
//
// The organiser has no power after CreateRound. Every later step is either the
// entrant's own action (Enter, Claim, Withdraw) or permissionless (Close, Draw,
// Advance, CancelStuck) and gated only by time and state.
//
// Allowed state transitions (anything else panics):
//
//	RegistrationOpen   -> AwaitingRandomness  Close, more entries than slots
//	RegistrationOpen   -> Claiming            Close, entries <= slots (no draw)
//	RegistrationOpen   -> Cancelled           Close, fewer entries than the minimum
//	AwaitingRandomness -> Claiming            Draw, once the beacon is delivered
//	AwaitingRandomness -> Cancelled           CancelStuck, beacon missing after 24h
//	Claiming           -> Completed           last slot claimed, or waitlist exhausted
package pickproof

import (
	"gno.land/p/nt/avl/v0"
)

// State is a round's lifecycle stage.
type State int

const (
	StateRegistrationOpen State = iota + 1
	StateAwaitingRandomness
	StateClaiming
	StateCompleted
	StateCancelled
)

func (s State) String() string {
	switch s {
	case StateRegistrationOpen:
		return "RegistrationOpen"
	case StateAwaitingRandomness:
		return "AwaitingRandomness"
	case StateClaiming:
		return "Claiming"
	case StateCompleted:
		return "Completed"
	case StateCancelled:
		return "Cancelled"
	}
	return "Unknown"
}

// transition moves r to next, or panics if the move is not allowed.
func transition(r *Round, next State) {
	ok := false
	switch r.State {
	case StateRegistrationOpen:
		ok = next == StateAwaitingRandomness || next == StateClaiming || next == StateCancelled
	case StateAwaitingRandomness:
		ok = next == StateClaiming || next == StateCancelled
	case StateClaiming:
		ok = next == StateCompleted
	}
	if !ok {
		panic("invalid state transition: " + r.State.String() + " -> " + next.String())
	}
	r.State = next
}

// Per-position slot states, for positions in Round.Order.
const (
	SlotWaitlist = 0 // not offered yet
	SlotOffered  = 1 // offered, may claim before the deadline
	SlotClaimed  = 2 // claimed: this entrant holds a slot
	SlotExpired  = 3 // offered but not claimed in time; deposit forfeited
)

func slotWord(s int) string {
	switch s {
	case SlotOffered:
		return "offered"
	case SlotClaimed:
		return "claimed"
	case SlotExpired:
		return "expired"
	}
	return "waitlist"
}

const (
	denom = "ugnot"

	// RandomnessDelay: the drand round used is the first one published at
	// least this many seconds after Close. Wider than drand's own 5s gap so
	// block-time drift cannot pin the request to an already public round.
	RandomnessDelay = int64(30)

	// RandomnessTimeout: if no relayer delivers the beacon this long after
	// Close, anyone can cancel the round and every deposit is refunded.
	RandomnessTimeout = int64(24 * 60 * 60)

	MaxSlots        = 500
	MaxEntries      = 500
	MaxTitleLen     = 80
	MaxDescLen      = 400
	MaxCategoryLen  = 32
	MaxEligLen      = 200
	MaxDeposit      = int64(1000000) * 1000000 // 1,000,000 GNOT
	MaxRegMinutes   = 60 * 24 * 30             // 30 days
	MaxClaimMinutes = 60 * 24 * 7              // 7 days
)

// Round is one allocation round. Exported fields are the public record.
type Round struct {
	// Rules, fixed at creation.
	ID          string
	Organiser   address
	Title       string
	Description string
	Category    string
	Eligibility string // public eligibility note (informational)
	Slots       int
	MinEntries  int   // close cancels the round below this
	Deposit     int64 // ugnot per entry, refundable
	CreatedAt   int64 // unix
	RegEnd      int64 // unix; entries accepted while now < RegEnd
	ClaimWindow int64 // seconds each offer stays open

	State        State
	CancelReason string

	// Entries, in registration order; frozen at Close.
	Entries   []address
	EnteredAt []int64
	entered   avl.Tree // address -> true

	// Draw record (verification data).
	EntriesHash string // hex, set at Close
	NeedsDraw   bool   // false when entries <= slots
	RequestID   string // drand request id
	DrandRound  uint64
	Randomness  string // hex, per-request drand value
	Seed        string // hex, fairdraw seed
	Order       []address
	ClosedAt    int64
	DrawnAt     int64

	// Claims.
	posOf      avl.Tree // address -> position in Order
	SlotState  []int    // per position in Order
	OfferBatch []int    // per position: 0 = not offered, 1 = first offers, 2+ = promotions
	offerEnd   int      // positions [0, offerEnd) have been offered
	Batch      int
	Deadline   int64 // current claim deadline (unix)
	Claimed    int

	// Settlement.
	ForfeitPot int64
	BonusShare int64 // per claimed winner
	BonusDust  int64 // remainder, paid to the first claimed winner
	refundAll  bool  // nobody claimed, or cancelled: every deposit is refunded
	FinishedAt int64
	withdrawn  avl.Tree // address -> true
}

type userIndex struct {
	RoundIDs []string
}

var (
	lastID int
	rounds avl.Tree // padded id -> *Round
	byUser avl.Tree // address -> *userIndex (rounds entered)
)
