// Package tavernbounties is a micro-bounty board with GNOT escrow.
//
// Anyone can post a bounty by sending ugnot with the call. A builder
// claims it, submits proof (a link), and the poster approves (payout to
// the builder) or rejects (refund to the poster). If the poster does not
// respond before the deadline, the builder can claim the escrow via
// timeout. If nobody claims before the deadline, or a claimed bounty
// expires unsubmitted, the poster can cancel for a refund.
//
// Only ugnot is accepted. Each bounty locks exactly the coins sent with
// its CreateBounty call, and those coins can leave the realm only once:
// to the builder on Approve or ClaimTimeout, or back to the poster on
// Reject or Cancel.
package tavernbounties

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// BountyStatus is the lifecycle state of a bounty.
type BountyStatus int

const (
	StatusOpen BountyStatus = iota
	StatusClaimed
	StatusSubmitted
	StatusDone
	StatusCancelled
)

func (s BountyStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Bounty is one escrowed micro-bounty. The reward is the ugnot amount
// locked at creation; it is paid out at most once.
type Bounty struct {
	id          int
	poster      address
	builder     address
	title       string
	description string
	proof       string
	reward      int64 // escrowed ugnot
	deadline    time.Time
	status      BountyStatus
}

// String renders one bounty for display. User-supplied text is sanitized
// so it cannot inject markdown.
func (b Bounty) String() string {
	return ufmt.Sprintf(
		"- id: %d\n- title: %s\n- description: %s\n- reward: %dugnot\n- poster: %s\n- builder: %s\n- proof: %s\n- status: %s\n- deadline: %s",
		b.id, sanitize.InlineText(b.title), sanitize.InlineText(b.description),
		b.reward, b.poster, b.builder, sanitize.InlineText(b.proof),
		b.status, b.deadline.Format(time.RFC3339),
	)
}

var (
	bounties avl.Tree // id (string) -> *Bounty
	nextID   int
)

// CreateBounty posts a new bounty and locks the sent ugnot as escrow.
// The caller must send exactly one coin type (ugnot) with a positive
// amount. durationDays sets the deadline (now + durationDays*24h) and
// must be between 1 and 365. Returns the new bounty ID.
func CreateBounty(cur realm, title, description string, durationDays int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	require(title != "", "title must not be empty")
	require(durationDays >= 1 && durationDays <= 365, "duration must be 1..365 days")
	sent := unsafe.OriginSend()
	require(len(sent) == 1, "send exactly one coin type")
	require(sent[0].Denom == "ugnot", "only ugnot accepted")
	require(sent[0].Amount > 0, "reward must be positive")

	nextID++
	id := nextID
	b := &Bounty{
		id:          id,
		poster:      cur.Previous().Address(),
		title:       title,
		description: description,
		reward:      sent[0].Amount,
		deadline:    time.Now().Add(time.Duration(durationDays) * 24 * time.Hour),
		status:      StatusOpen,
	}
	bounties.Set(strconv.Itoa(id), b)
	return id
}

// Claim lets a builder (anyone except the poster) take an open bounty
// before its deadline.
func Claim(cur realm, id int) {
	b := mustGet(id)
	require(b.status == StatusOpen, "bounty is not open")
	require(time.Now().Before(b.deadline), "bounty expired")
	caller := cur.Previous().Address()
	require(caller != b.poster, "poster cannot claim own bounty")
	b.builder = caller
	b.status = StatusClaimed
}

// SubmitProof lets the builder attach proof (a link) to a claimed bounty
// before its deadline.
func SubmitProof(cur realm, id int, proof string) {
	b := mustGet(id)
	require(b.status == StatusClaimed, "bounty is not claimed")
	require(time.Now().Before(b.deadline), "bounty expired")
	require(cur.Previous().Address() == b.builder, "only the builder can submit proof")
	require(proof != "", "proof must not be empty")
	b.proof = proof
	b.status = StatusSubmitted
}

// Approve lets the poster accept the submitted proof. The escrowed reward
// is paid to the builder exactly once.
func Approve(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.poster, "only the poster can approve")
	require(b.status == StatusSubmitted, "bounty is not submitted")
	b.status = StatusDone
	pay(cur, b.builder, b.reward)
}

// Reject lets the poster refuse the submitted proof. The escrowed reward
// is refunded to the poster.
func Reject(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.poster, "only the poster can reject")
	require(b.status == StatusSubmitted, "bounty is not submitted")
	b.status = StatusCancelled
	pay(cur, b.poster, b.reward)
}

// Cancel lets the poster take the escrow back when the bounty is still
// open, or when a claimed bounty expired without submitted proof.
func Cancel(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.poster, "only the poster can cancel")
	if b.status == StatusOpen {
		// ok: nobody claimed yet
	} else if b.status == StatusClaimed && time.Now().After(b.deadline) {
		// ok: builder claimed but never submitted before the deadline
	} else {
		panic("bounty cannot be cancelled in its current state")
	}
	b.status = StatusCancelled
	pay(cur, b.poster, b.reward)
}

// ClaimTimeout lets the builder take the escrow when the poster did not
// approve or reject the submitted proof before the deadline.
func ClaimTimeout(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.builder, "only the builder can claim timeout")
	require(b.status == StatusSubmitted, "bounty is not submitted")
	require(time.Now().After(b.deadline), "review deadline has not passed")
	b.status = StatusDone
	pay(cur, b.builder, b.reward)
}

// ListBounties returns all bounties, newest last.
func ListBounties() string {
	output := ""
	size := bounties.Size()
	bounties.IterateByOffset(0, size, func(key string, value any) bool {
		b := value.(*Bounty)
		output += ufmt.Sprintf("- #%s: %s - %dugnot - %s\n",
			key, sanitize.InlineText(b.title), b.reward, b.status)
		return false
	})
	if output == "" {
		return "No bounties yet."
	}
	return output
}

// GetBounty returns the details of one bounty, or "404" when unknown.
func GetBounty(id int) string {
	b := bounties.Get(strconv.Itoa(id))
	if b == nil {
		return "404"
	}
	return b.(*Bounty).String()
}

// Render shows the bounty list on the home path and one bounty detail
// when the path is a bounty ID.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return ListBounties()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "404"
	}
	return GetBounty(id)
}

// pay sends ugnot from the realm balance to an address.
func pay(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// mustGet loads a bounty by ID or panics.
func mustGet(id int) *Bounty {
	b := bounties.Get(strconv.Itoa(id))
	if b == nil {
		panic("unknown bounty ID")
	}
	return b.(*Bounty)
}

// require panics with msg when check is false.
func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
