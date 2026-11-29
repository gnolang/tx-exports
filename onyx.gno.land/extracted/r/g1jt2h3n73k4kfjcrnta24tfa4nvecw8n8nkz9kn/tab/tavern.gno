// Package tab implements "Tavern Tab" — an on-chain bounty board with GNOT escrow.
//
// Flow:
//  1. PostBounty — anyone posts a task and attaches a GNOT escrow via -send.
//  2. ClaimBounty — a worker claims an open bounty.
//  3. ConfirmCompletion — the poster confirms and the escrow releases to the worker.
//  4. RefundBounty — after the deadline, anyone can trigger a refund to the poster.
//  5. CancelBounty — the poster cancels an unclaimed bounty for a refund.
//
// The escrow pattern follows examples/gno.land/r/demo/defi/atomicswap
// (HTLC): the sent coins are captured in a sendFn closure, and the realm
// releases them with a BankerTypeRealmSend banker from its own address.
// Payment verification follows docs/resources/effective-gno.md:
// PostBounty requires a direct EOA call (cur.Previous().IsUserCall())
// paired with an unsafe.OriginSend() amount check.
package tab

import (
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

var (
	bounties avl.Tree // id (string) -> *Bounty
	counter  int
)

// Limits to keep the board usable and the realm state bounded.
const (
	maxTitleLen       = 100
	maxDescriptionLen = 1000
	maxDurationHours  = 24 * 30 // 30 days
)

// PostBounty creates a bounty and escrows the attached GNOT.
// Call with -send, e.g. `gnokey maketx call ... -send 1000000ugnot`.
// Returns the bounty id.
//
// Only a direct user call (maketx call from an EOA) is accepted:
// unsafe.OriginSend() describes a real receipt at this realm only when
// the caller is a pure EOA. An intermediate code realm or a `maketx run`
// ephemeral realm could attach -send to the tx but spend the envelope
// elsewhere, leaving OriginSend() describing a phantom payment.
func PostBounty(cur realm, title string, description string, durationHours int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	poster := cur.Previous().Address()
	sent := unsafe.OriginSend()
	require(len(sent) != 0, "at least one coin needs to be sent")
	require(sent.AmountOf("ugnot") > 0, "escrow must include ugnot")
	require(title != "", "title must not be empty")
	require(len(title) <= maxTitleLen, "title too long")
	require(len(description) <= maxDescriptionLen, "description too long")
	require(durationHours > 0, "duration must be positive")
	require(durationHours <= maxDurationHours, "duration too long (max 30 days)")

	deadline := time.Now().Add(time.Duration(durationHours) * time.Hour)

	// The escrow release closure: captures the exact coins sent, and sends
	// them from this realm's own address to the given recipient.
	sendFn := func(cur realm, to address) {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		pkgAddr := cur.Address()
		banker_.SendCoins(pkgAddr, to, sent)
	}
	amountStr := sent.String()

	bounty := newBounty(poster, title, description, deadline, amountStr, sendFn)

	counter++
	id := strconv.Itoa(counter)
	bounties.Set(id, bounty)
	return counter
}

// ClaimBounty lets a worker claim an open bounty. The poster cannot claim
// their own bounty, and an expired bounty cannot be claimed.
func ClaimBounty(cur realm, id int) {
	bounty := mustGet(id)
	bounty.Claim(0, cur)
}

// ConfirmCompletion releases the escrow to the worker. Only the poster can
// confirm, and only after the bounty was claimed.
func ConfirmCompletion(cur realm, id int) {
	bounty := mustGet(id)
	bounty.Confirm(0, cur)
}

// RefundBounty returns the escrow to the poster after the deadline passed
// without completion. Anyone may call it; the funds always go to the poster.
func RefundBounty(cur realm, id int) {
	bounty := mustGet(id)
	bounty.Refund(0, cur)
}

// CancelBounty refunds the escrow to the poster for an unclaimed bounty.
// Only the poster can cancel.
func CancelBounty(cur realm, id int) {
	bounty := mustGet(id)
	bounty.Cancel(0, cur)
}

// GetBounty returns the details of one bounty.
func GetBounty(id int) string {
	bounty := mustGet(id)
	return bounty.String()
}

// BountyCount returns how many bounties have been posted.
func BountyCount() int {
	return counter
}

// Render shows the bounty board (home) or one bounty's details (by id).
func Render(path string) string {
	if path == "" { // board
		output := "# Tavern Tab — On-chain Bounty Board\n\n"
		output += "Post a task with a GNOT escrow. Claim it, do the work, get paid.\n\n"
		size := bounties.Size()
		if size == 0 {
			return output + "No bounties yet. Be the first to post one.\n"
		}
		max := 10
		bounties.ReverseIterateByOffset(size-max, max, func(key string, value any) bool {
			bounty := value.(*Bounty)
			output += bounty.Summary(key) + "\n"
			return false
		})
		return output
	}
	// by id
	bounty := bounties.Get(path)
	if bounty == nil {
		return "404 — no bounty with that id"
	}
	return bounty.(*Bounty).String()
}

// require checks a condition and panics with a message if it is false.
func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// mustGet retrieves a bounty by id or panics.
func mustGet(id int) *Bounty {
	key := strconv.Itoa(id)
	bounty := bounties.Get(key)
	if bounty == nil {
		panic("unknown bounty ID")
	}
	return bounty.(*Bounty)
}
