// Package hearthboard is a small escrow bounty board for Gno.land.
//
// A poster locks GNOT (ugnot) inside the realm when posting a bounty. A
// worker claims it, submits a link, and the poster approves (the escrow is
// paid to the worker) or rejects with a reason (the worker may fix and
// resubmit). Safety valves keep both sides from being stuck:
//
//   - the worker can Finalize after ReviewBlocks if the poster goes silent
//   - the poster can Cancel an unclaimed bounty, or a claimed one whose
//     deadline passed without a submission
//   - an optional arbiter set at Post time can Resolve a Dispute either way
//
// Money rule: state is updated before any coin moves, every payout empties
// the bounty's escrow exactly once, and totalEscrow always equals the sum of
// the open escrows (see Invariant and the tests).
package hearthboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

const (
	// MinReward is the smallest escrow accepted, in ugnot (0.001 GNOT).
	MinReward int64 = 1000
	// MaxTags is the number of tags per bounty.
	MaxTags = 3
	// MaxRejections is how many times a poster may reject one claim.
	MaxRejections = 3
	// ReviewBlocks is how long a poster has to answer a submission before the
	// worker may Finalize and take the escrow.
	ReviewBlocks int64 = 1000
	// ResubmitBlocks is the minimum time a worker gets after a rejection.
	ResubmitBlocks int64 = 200
	// PageSize is the number of bounties on one board page.
	PageSize = 10

	maxLog = 24
)

type Status uint8

const (
	Open Status = iota
	Claimed
	Submitted
	Disputed
	Paid
	Cancelled
)

func (s Status) String() string {
	switch s {
	case Open:
		return "open"
	case Claimed:
		return "claimed"
	case Submitted:
		return "submitted"
	case Disputed:
		return "disputed"
	case Paid:
		return "paid"
	case Cancelled:
		return "cancelled"
	}
	return "unknown"
}

// Bounty is one escrowed job.
type Bounty struct {
	ID           int
	Poster       address
	Worker       address
	Arbiter      address // optional, empty means no dispute path
	Title        string
	Details      string
	Tags         []string
	Amount       int64 // original reward in ugnot, kept for display
	Reward       int64 // ugnot still held in escrow (0 once Paid or Cancelled)
	Created      int64
	Deadline     int64 // last block a claim may be submitted, then poster may cancel
	SubmittedAt  int64
	Link         string
	RejectReason string
	Rejections   int
	Status       Status
	Log          []string
}

var (
	bounties    []*Bounty
	totalEscrow int64
	linkBase    string // "/r/<ns>/hearthboard", set at init for absolute links
	selfAddr    address
)

func init(cur realm) {
	linkBase = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	selfAddr = cur.Address()
}

func get(id int) *Bounty {
	if id < 1 || id > len(bounties) {
		panic("hearthboard: unknown bounty " + strconv.Itoa(id))
	}
	return bounties[id-1]
}

func (b *Bounty) note(msg string) {
	if len(b.Log) >= maxLog {
		b.Log = b.Log[1:]
	}
	b.Log = append(b.Log, "block "+strconv.FormatInt(runtime.ChainHeight(), 10)+": "+msg)
}

// ---------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------

// Post creates a bounty. The ugnot sent with the transaction is escrowed.
// tags is a comma separated list (max 3, [a-z0-9-], up to 16 chars each).
// deadlineBlocks is how many blocks from now a claim must be delivered in.
// arbiter is optional (pass ""): a g1 address that may Resolve a dispute.
func Post(cur realm, title, details, tags string, deadlineBlocks int64, arbiter string) int {
	// Post reads OriginSend, so it must be a direct user call. A realm in
	// between could otherwise attribute the user's attached coins to itself.
	if !cur.Previous().IsUserCall() {
		panic("hearthboard: Post must be called directly by a user")
	}
	poster := cur.Previous().Address()
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 {
		panic("hearthboard: title must be 1 to 80 characters")
	}
	if len(details) > 600 {
		panic("hearthboard: details too long (max 600)")
	}
	if deadlineBlocks < 1 {
		panic("hearthboard: deadlineBlocks must be positive")
	}
	parsedTags := parseTags(tags)
	var arb address
	if arbiter != "" {
		arb = address(arbiter)
		if !arb.IsValid() {
			panic("hearthboard: arbiter is not a valid address")
		}
		if arb == poster {
			panic("hearthboard: arbiter cannot be the poster")
		}
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("hearthboard: send exactly one coin type, " + denom)
	}
	reward := sent.AmountOf(denom)
	if reward < MinReward {
		panic("hearthboard: reward below minimum of " + strconv.FormatInt(MinReward, 10) + denom)
	}
	now := runtime.ChainHeight()
	b := &Bounty{
		ID:       len(bounties) + 1,
		Poster:   poster,
		Arbiter:  arb,
		Title:    title,
		Details:  details,
		Tags:     parsedTags,
		Amount:   reward,
		Reward:   reward,
		Created:  now,
		Deadline: now + deadlineBlocks,
		Status:   Open,
	}
	bounties = append(bounties, b)
	totalEscrow += reward
	profile(poster).Posted++
	b.note("posted with " + gnot(reward) + " escrowed")
	chain.Emit("BountyPosted", "id", strconv.Itoa(b.ID), "poster", poster.String(), "reward", strconv.FormatInt(reward, 10))
	return b.ID
}

// Claim reserves an open bounty for the caller.
func Claim(cur realm, id int) {
	b := get(id)
	caller := cur.Previous().Address()
	if b.Status != Open {
		panic("hearthboard: bounty is not open")
	}
	if caller == b.Poster || caller == b.Arbiter {
		panic("hearthboard: poster and arbiter cannot claim this bounty")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("hearthboard: bounty deadline passed")
	}
	b.Worker = caller
	b.Status = Claimed
	b.note("claimed")
	chain.Emit("BountyClaimed", "id", strconv.Itoa(id), "worker", caller.String())
}

// Abandon lets the worker give a claim back so the bounty returns to Open.
func Abandon(cur realm, id int) {
	b := get(id)
	if b.Status != Claimed || cur.Previous().Address() != b.Worker {
		panic("hearthboard: only the worker of a claimed bounty can abandon it")
	}
	profile(b.Worker).Abandoned++
	b.note("abandoned by worker")
	b.Worker = ""
	b.Rejections = 0
	b.RejectReason = ""
	b.Status = Open
	chain.Emit("BountyAbandoned", "id", strconv.Itoa(id))
}

// Submit records the worker's delivery link. Allowed until the deadline, and
// again after a rejection (Reject extends the deadline).
func Submit(cur realm, id int, link string) {
	b := get(id)
	if b.Status != Claimed {
		panic("hearthboard: bounty is not claimed")
	}
	if cur.Previous().Address() != b.Worker {
		panic("hearthboard: only the worker can submit")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("hearthboard: deadline passed")
	}
	link = strings.TrimSpace(link)
	if link == "" || len(link) > 300 {
		panic("hearthboard: link must be 1 to 300 characters")
	}
	b.Link = link
	b.SubmittedAt = runtime.ChainHeight()
	b.Status = Submitted
	b.note("work submitted")
	chain.Emit("BountySubmitted", "id", strconv.Itoa(id))
}

// Approve pays the escrow to the worker. Only the poster may call it.
func Approve(cur realm, id int) {
	b := get(id)
	if cur.Previous().Address() != b.Poster {
		panic("hearthboard: only the poster can approve")
	}
	if b.Status != Submitted {
		panic("hearthboard: nothing submitted to approve")
	}
	payWorker(cur, b, "approved by poster")
}

// Reject sends a submission back with a reason. The worker may fix and
// resubmit; the deadline is extended so there is always time to do so.
func Reject(cur realm, id int, reason string) {
	b := get(id)
	if cur.Previous().Address() != b.Poster {
		panic("hearthboard: only the poster can reject")
	}
	if b.Status != Submitted {
		panic("hearthboard: nothing submitted to reject")
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > 200 {
		panic("hearthboard: reason must be 1 to 200 characters")
	}
	if b.Rejections >= MaxRejections {
		panic("hearthboard: rejection limit reached, approve or dispute")
	}
	b.Rejections++
	b.RejectReason = reason
	b.Status = Claimed
	if min := runtime.ChainHeight() + ResubmitBlocks; b.Deadline < min {
		b.Deadline = min
	}
	profile(b.Worker).Rejected++
	b.note("rejected: " + reason)
	chain.Emit("BountyRejected", "id", strconv.Itoa(id))
}

// Finalize pays the worker when the poster did not answer a submission within
// ReviewBlocks. This is what protects workers from a silent poster.
func Finalize(cur realm, id int) {
	b := get(id)
	if cur.Previous().Address() != b.Worker || b.Status != Submitted {
		panic("hearthboard: only the worker of a submitted bounty can finalize")
	}
	if runtime.ChainHeight() <= b.SubmittedAt+ReviewBlocks {
		panic("hearthboard: review window still open")
	}
	payWorker(cur, b, "finalized after the review window")
}

// Cancel refunds the poster while no work is pending. An open bounty can be
// cancelled any time. A claimed one only after its deadline passed without a
// submission. Submitted and disputed bounties cannot be cancelled.
func Cancel(cur realm, id int) {
	b := get(id)
	if cur.Previous().Address() != b.Poster {
		panic("hearthboard: only the poster can cancel")
	}
	switch b.Status {
	case Open:
	case Claimed:
		if runtime.ChainHeight() <= b.Deadline {
			panic("hearthboard: claimed bounty cannot be cancelled before its deadline")
		}
	default:
		panic("hearthboard: bounty cannot be cancelled in status " + b.Status.String())
	}
	refundPoster(cur, b, "cancelled by poster")
}

// Dispute escalates to the arbiter. Either side may call it when an arbiter
// was set: the worker after a rejection or a submission, the poster on a
// submission.
func Dispute(cur realm, id int) {
	b := get(id)
	caller := cur.Previous().Address()
	if b.Arbiter == "" {
		panic("hearthboard: this bounty has no arbiter")
	}
	if caller != b.Poster && caller != b.Worker {
		panic("hearthboard: only the poster or the worker can dispute")
	}
	if !(b.Status == Submitted || (b.Status == Claimed && b.Rejections > 0)) {
		panic("hearthboard: nothing to dispute yet")
	}
	b.Status = Disputed
	b.note("disputed by " + shortAddr(caller))
	profile(b.Poster).Disputed++
	profile(b.Worker).Disputed++
	chain.Emit("BountyDisputed", "id", strconv.Itoa(id), "by", caller.String())
}

// Resolve is the arbiter's decision on a disputed bounty.
func Resolve(cur realm, id int, payTheWorker bool) {
	b := get(id)
	if b.Arbiter == "" || cur.Previous().Address() != b.Arbiter {
		panic("hearthboard: only the arbiter can resolve")
	}
	if b.Status != Disputed {
		panic("hearthboard: bounty is not disputed")
	}
	if payTheWorker {
		payWorker(cur, b, "resolved by arbiter in favour of the worker")
	} else {
		refundPoster(cur, b, "resolved by arbiter in favour of the poster")
	}
}

// ---------------------------------------------------------------------------
// Escrow movement. State first, coins last.
// ---------------------------------------------------------------------------

func payWorker(cur realm, b *Bounty, why string) {
	amount := b.Reward
	b.Reward = 0
	b.Status = Paid
	totalEscrow -= amount
	p := profile(b.Worker)
	p.Completed++
	p.Earned += amount
	profile(b.Poster).PaidOut += amount
	b.note(why + ", " + gnot(amount) + " paid")
	send(cur, b.Worker, amount)
	chain.Emit("BountyPaid", "id", strconv.Itoa(b.ID), "worker", b.Worker.String(), "amount", strconv.FormatInt(amount, 10))
}

func refundPoster(cur realm, b *Bounty, why string) {
	amount := b.Reward
	b.Reward = 0
	b.Status = Cancelled
	totalEscrow -= amount
	b.note(why + ", " + gnot(amount) + " refunded")
	send(cur, b.Poster, amount)
	chain.Emit("BountyRefunded", "id", strconv.Itoa(b.ID), "poster", b.Poster.String(), "amount", strconv.FormatInt(amount, 10))
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

// ---------------------------------------------------------------------------
// Read-only helpers
// ---------------------------------------------------------------------------

// Escrowed returns the ugnot currently locked, summed over all bounties.
func Escrowed() int64 {
	var total int64
	for _, b := range bounties {
		total += b.Reward
	}
	return total
}

// Invariant reports whether the books balance: the running counter equals the
// sum of per-bounty escrows, and the realm's bank balance covers it.
func Invariant() bool {
	if Escrowed() != totalEscrow {
		return false
	}
	have := banker.NewReadonlyBanker().GetCoins(selfAddr).AmountOf(denom)
	return have >= totalEscrow
}

// Count returns the number of bounties ever posted.
func Count() int { return len(bounties) }

// ---------------------------------------------------------------------------
// Profiles (reputation)
// ---------------------------------------------------------------------------

// Profile is the public track record of an address.
type Profile struct {
	Posted    int
	PaidOut   int64
	Completed int
	Earned    int64
	Rejected  int
	Abandoned int
	Disputed  int
}

var profiles avl.Tree

func profile(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{}
	profiles.Set(a.String(), p)
	return p
}

func peek(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	return &Profile{}
}
