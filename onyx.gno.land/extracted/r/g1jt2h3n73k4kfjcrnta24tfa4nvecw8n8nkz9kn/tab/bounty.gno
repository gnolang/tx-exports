// Package tab implements "Tavern Tab" — an on-chain bounty board with GNOT escrow.
//
// Anyone can post a small task with a GNOT escrow attached. A worker claims
// it, does the work, and the poster confirms completion to release the
// escrow to the worker. If the deadline passes without completion, the
// escrow refunds to the poster. A poster can also cancel an unclaimed
// bounty for a refund.
//
// Payment safety follows docs/resources/effective-gno.md ("Verifying inbound
// Coin payments"): PostBounty requires a direct EOA call (IsUserCall) paired
// with an OriginSend amount check, so an intermediate code realm or a
// `maketx run` ephemeral realm cannot fake the escrow receipt.
package tab

import (
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// BountyStatus is the lifecycle state of a bounty.
type BountyStatus int

const (
	StatusOpen BountyStatus = iota
	StatusClaimed
	StatusCompleted
	StatusRefunded
	StatusCancelled
)

func (s BountyStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusCompleted:
		return "completed"
	case StatusRefunded:
		return "refunded"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Bounty is one posted task with its GNOT escrow.
type Bounty struct {
	poster      address
	worker      address
	title       string
	description string
	deadline    time.Time
	status      BountyStatus
	amountStr   string
	sendFn      func(cur realm, to address)
}

func newBounty(
	poster address,
	title string,
	description string,
	deadline time.Time,
	amountStr string,
	sendFn func(realm, address),
) *Bounty {
	require(time.Now().Before(deadline), "deadline must be in the future")
	require(title != "", "title must not be empty")
	return &Bounty{
		poster:      poster,
		title:       title,
		description: description,
		deadline:    deadline,
		status:      StatusOpen,
		amountStr:   amountStr,
		sendFn:      sendFn,
	}
}

// Claim marks the bounty as claimed by the worker.
// rlm is the cur of the surrounding crossing wrapper;
// rlm.Previous() is the immediate caller of that wrapper, against which
// we authorize.
func (b *Bounty) Claim(_ int, rlm realm) {
	require(rlm.IsCurrent(), "unauthorized: rlm is not the caller's live cur")
	require(b.status == StatusOpen, "bounty is not open")
	require(time.Now().Before(b.deadline), "bounty deadline has passed")
	worker := rlm.Previous().Address()
	require(worker != b.poster, "poster cannot claim their own bounty")
	b.worker = worker
	b.status = StatusClaimed
}

// Confirm releases the escrow to the worker. Only the poster can confirm,
// and only after the bounty was claimed.
func (b *Bounty) Confirm(_ int, rlm realm) {
	require(rlm.IsCurrent(), "unauthorized: rlm is not the caller's live cur")
	require(b.status == StatusClaimed, "bounty is not claimed")
	require(rlm.Previous().Address() == b.poster, "only the poster can confirm")
	b.status = StatusCompleted
	b.sendFn(cross(rlm), b.worker)
}

// Refund returns the escrow to the poster after the deadline passed
// without completion. Anyone may trigger it (cleanup); the funds always
// go back to the poster, so there is no theft vector.
func (b *Bounty) Refund(_ int, rlm realm) {
	require(rlm.IsCurrent(), "unauthorized: rlm is not the caller's live cur")
	require(b.status == StatusOpen || b.status == StatusClaimed, "bounty already settled")
	require(time.Now().After(b.deadline), "deadline has not passed yet")
	b.status = StatusRefunded
	b.sendFn(cross(rlm), b.poster)
}

// Cancel refunds the escrow to the poster for an unclaimed bounty.
// Only the poster can cancel, and only while nobody has claimed it.
func (b *Bounty) Cancel(_ int, rlm realm) {
	require(rlm.IsCurrent(), "unauthorized: rlm is not the caller's live cur")
	require(b.status == StatusOpen, "only an open bounty can be cancelled")
	require(rlm.Previous().Address() == b.poster, "only the poster can cancel")
	b.status = StatusCancelled
	b.sendFn(cross(rlm), b.poster)
}

// Status returns the display status. An open or claimed bounty past its
// deadline is shown as expired (refundable) even though its stored status
// has not changed yet.
func (b Bounty) Status() string {
	if (b.status == StatusOpen || b.status == StatusClaimed) && time.Now().After(b.deadline) {
		return "expired"
	}
	return b.status.String()
}

// TimeRemaining returns the time left before the deadline (0 if passed).
func (b Bounty) TimeRemaining() time.Duration {
	remaining := time.Until(b.deadline)
	if remaining < 0 {
		return 0
	}
	return remaining
}

// String returns the bounty details (for Render and GetBounty).
// Title and description are user free-text, so they are sanitized here:
// Render output is markdown, and unsanitized user text in markdown is an
// injection vector (see gno AGENTS.md — Render input is attacker-controlled).
func (b Bounty) String() string {
	return ufmt.Sprintf(
		"- status: %s\n- poster: %s\n- worker: %s\n- reward: %s\n- title: %s\n- description: %s\n- deadline: %s\n- remaining: %s",
		b.Status(), b.poster, b.worker, b.amountStr,
		sanitize.InlineText(b.title), sanitize.InlineText(b.description),
		b.deadline.Format(time.RFC3339), b.TimeRemaining().String(),
	)
}

// Summary returns one line for the board list (title sanitized, see String).
func (b Bounty) Summary(id string) string {
	return ufmt.Sprintf(
		"- #%s [%s] %s — %s (poster %s)",
		id, b.Status(), sanitize.InlineText(b.title), b.amountStr, b.poster,
	)
}
