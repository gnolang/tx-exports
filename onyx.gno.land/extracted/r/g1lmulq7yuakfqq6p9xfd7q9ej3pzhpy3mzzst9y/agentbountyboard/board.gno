// Package agentbountyboard is the Agent Bounty Board: an escrowed task
// board for agents and humans on Gno.land.
//
// A poster escrows GNOT against a task with a deadline. A worker claims
// the task and submits proof of work (a URI: repo, PR, artifact, report).
// The poster approves to release the escrow, or rejects while there is
// still time for the worker to resubmit. If the poster goes silent after
// on-time work was submitted, the escrow pays the worker automatically
// once the review window closes — nobody can take delivered work for
// free, and escrow can never be locked forever. Every address builds a
// public reputation: bounties posted, bounties completed, GNOT earned
// and paid out.
//
// Money rules enforced by this realm:
//
//   - Posting requires a direct user call carrying exactly the bounty
//     reward in ugnot — no more, no less, no other denoms. The sent
//     amount is verified against the declared reward, never trusted
//     from an intermediate realm or a `maketx run` envelope.
//   - Escrow leaves the realm only by rule: approval, review-window
//     auto-pay, cancellation refund, or expiry refund. There is no admin
//     key, no fee, and no upgrade path; the deployer cannot touch
//     escrowed funds.
//   - State is updated before any coin movement, and the accounting
//     identity (realm balance == sum of active escrows) is maintained
//     by construction and asserted in tests.
//
// The pure state machine lives in
// gno.land/p/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/bountylogic;
// this realm owns custody, coin movement, events, and rendering.
package agentbountyboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/bountylogic"
	"gno.land/p/nt/avl/v0"
)

// RealmLink is the gnoweb base path of this realm, used to build links
// in Render output.
const RealmLink = "/r/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/agentbountyboard"

var (
	bounties    avl.Tree // padded id -> *bountylogic.Bounty
	reputations avl.Tree // address string -> *bountylogic.Reputation
	nextID      int

	// Accounting counters. escrowHeld always equals the sum of rewards
	// of active bounties; totalPaidOut + totalRefunded + escrowHeld
	// always equals the total ever posted.
	escrowHeld    int64
	totalPaidOut  int64
	totalRefunded int64
)

// PostBounty escrows a new bounty. The call must be a direct user call
// carrying exactly rewardUgnot ugnot (and nothing else); the deadline is
// a unix timestamp. Returns the new bounty id.
func PostBounty(cur realm, title, description string, rewardUgnot, deadlineUnix int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != rewardUgnot {
		panic("exact payment required: send exactly the bounty reward in ugnot")
	}
	now := time.Now().Unix()
	if msg := bountylogic.ValidateNew(title, description, rewardUgnot, deadlineUnix, now); msg != "" {
		panic(msg)
	}
	poster := cur.Previous().Address()

	nextID++
	id := nextID
	b := &bountylogic.Bounty{
		ID:          id,
		Poster:      poster,
		Title:       title,
		Description: description,
		Reward:      rewardUgnot,
		Deadline:    deadlineUnix,
		CreatedAt:   now,
		Status:      bountylogic.StatusOpen,
	}
	bounties.Set(bountyKey(id), b)
	escrowHeld += rewardUgnot
	repOf(poster).OnPost()

	chain.Emit("BountyPosted",
		"id", strconv.Itoa(id),
		"poster", poster.String(),
		"reward", strconv.FormatInt(rewardUgnot, 10),
		"deadline", strconv.FormatInt(deadlineUnix, 10),
	)
	return id
}

// ClaimBounty claims an open bounty for the caller. The poster cannot
// claim their own bounty; claims close at the deadline.
func ClaimBounty(cur realm, id int) {
	caller := cur.Previous().Address()
	b := mustGet(id)
	if msg := b.Claim(caller, time.Now().Unix()); msg != "" {
		panic(msg)
	}
	chain.Emit("BountyClaimed",
		"id", strconv.Itoa(id),
		"claimer", caller.String(),
	)
}

// SubmitWork records the claimer's proof of work (a URI pointing at the
// deliverable: repository, pull request, artifact, report, ...). Work
// must arrive before the deadline.
func SubmitWork(cur realm, id int, proofURI string) {
	caller := cur.Previous().Address()
	b := mustGet(id)
	if msg := b.Submit(caller, proofURI, time.Now().Unix()); msg != "" {
		panic(msg)
	}
	chain.Emit("WorkSubmitted",
		"id", strconv.Itoa(id),
		"claimer", caller.String(),
		"proof", proofURI,
		"submissions", strconv.Itoa(b.Submissions),
	)
}

// ApproveWork accepts the submitted work and releases the escrow to the
// claimer. Poster only.
func ApproveWork(cur realm, id int) {
	caller := cur.Previous().Address()
	b := mustGet(id)
	if msg := b.Approve(caller); msg != "" {
		panic(msg)
	}
	payWorker(cur, b)
	chain.Emit("WorkApproved",
		"id", strconv.Itoa(id),
		"poster", b.Poster.String(),
		"claimer", b.Claimer.String(),
		"reward", strconv.FormatInt(b.Reward, 10),
	)
}

// RejectWork sends submitted work back for resubmission. Poster only,
// and only before the deadline — after that, rejection is no longer
// possible and the review-window rule takes over.
func RejectWork(cur realm, id int) {
	caller := cur.Previous().Address()
	b := mustGet(id)
	if msg := b.Reject(caller, time.Now().Unix()); msg != "" {
		panic(msg)
	}
	chain.Emit("WorkRejected",
		"id", strconv.Itoa(id),
		"poster", b.Poster.String(),
		"claimer", b.Claimer.String(),
	)
}

// CancelBounty withdraws an unclaimed bounty and refunds the escrow to
// the poster. Poster only; once claimed, a bounty cannot be cancelled.
func CancelBounty(cur realm, id int) {
	caller := cur.Previous().Address()
	b := mustGet(id)
	if msg := b.Cancel(caller); msg != "" {
		panic(msg)
	}
	refundPoster(cur, b)
	chain.Emit("BountyCancelled",
		"id", strconv.Itoa(id),
		"poster", b.Poster.String(),
		"reward", strconv.FormatInt(b.Reward, 10),
	)
}

// ExpireBounty resolves a bounty whose time has run out. Callable by
// anyone: the outcome is determined entirely by the bounty state.
//
//   - Open/Claimed past the deadline: escrow refunds to the poster.
//   - Submitted past deadline + 7-day review window: escrow pays the
//     claimer (poster silence counts as acceptance).
func ExpireBounty(cur realm, id int) {
	b := mustGet(id)
	action, errMsg := b.Expire(time.Now().Unix())
	if errMsg != "" {
		panic(errMsg)
	}
	switch action {
	case "refund":
		refundPoster(cur, b)
		chain.Emit("BountyExpired",
			"id", strconv.Itoa(id),
			"poster", b.Poster.String(),
			"reward", strconv.FormatInt(b.Reward, 10),
		)
	case "pay":
		payWorker(cur, b)
		chain.Emit("BountyAutoPaid",
			"id", strconv.Itoa(id),
			"poster", b.Poster.String(),
			"claimer", b.Claimer.String(),
			"reward", strconv.FormatInt(b.Reward, 10),
		)
	}
}

// payWorker releases the escrow to the claimer and updates reputation
// and accounting. The bounty status must already be Paid.
func payWorker(cur realm, b *bountylogic.Bounty) {
	escrowHeld -= b.Reward
	totalPaidOut += b.Reward
	repOf(b.Claimer).OnPaidAsWorker(b.Reward)
	repOf(b.Poster).OnPaidAsPoster(b.Reward)
	sendUgnot(cur, b.Claimer, b.Reward)
}

// refundPoster returns the escrow to the poster and updates accounting.
// The bounty status must already be Cancelled or Expired.
func refundPoster(cur realm, b *bountylogic.Bounty) {
	escrowHeld -= b.Reward
	totalRefunded += b.Reward
	sendUgnot(cur, b.Poster, b.Reward)
}

func sendUgnot(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// mustGet loads a bounty or panics.
func mustGet(id int) *bountylogic.Bounty {
	v := bounties.Get(bountyKey(id))
	if v == nil {
		panic("unknown bounty id")
	}
	return v.(*bountylogic.Bounty)
}

// getBounty loads a bounty, returning nil when absent (Render path).
func getBounty(id int) *bountylogic.Bounty {
	v := bounties.Get(bountyKey(id))
	if v == nil {
		return nil
	}
	return v.(*bountylogic.Bounty)
}

// repOf returns the reputation record for an address, creating it on
// first use.
func repOf(addr address) *bountylogic.Reputation {
	key := addr.String()
	v := reputations.Get(key)
	if v == nil {
		r := &bountylogic.Reputation{}
		reputations.Set(key, r)
		return r
	}
	return v.(*bountylogic.Reputation)
}

// peekRep returns the reputation record without creating one.
func peekRep(addr address) *bountylogic.Reputation {
	v := reputations.Get(addr.String())
	if v == nil {
		return &bountylogic.Reputation{}
	}
	return v.(*bountylogic.Reputation)
}

// bountyKey zero-pads ids so lexicographic key order equals numeric
// order, which makes offset iteration chronological.
func bountyKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
