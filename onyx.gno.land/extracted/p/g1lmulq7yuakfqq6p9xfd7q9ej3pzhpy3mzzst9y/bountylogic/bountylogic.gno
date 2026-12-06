// Package bountylogic is the pure, chain-independent core of the Agent
// Bounty Board: the bounty state machine, transition guards, reputation
// accounting, input validation, and display formatting.
//
// It deliberately knows nothing about coins, bankers, or realm storage.
// Every transition takes the current time as a parameter and returns an
// error string ("" on success) instead of panicking, so the full rule set
// is unit-testable without a chain context. The realm in
// gno.land/r/<deployer>/agentbountyboard composes this package and owns
// escrow custody and coin movement.
//
// State machine:
//
//	Open ──Claim──▶ Claimed ──Submit──▶ Submitted ──Approve──▶ Paid
//	  │               ▲                    │  │
//	  │               └───Reject───────────┘  └──Expire (after review
//	  │                                          window)──▶ Paid
//	  ├──Cancel──▶ Cancelled
//	  └──Expire (after deadline)──▶ Expired (refund to poster)
//	Claimed ──Expire (after deadline)──▶ Expired (refund to poster)
//
// Anti-griefing rules baked into the transitions:
//
//   - The poster cannot claim their own bounty (no self-dealing).
//   - Claims and submissions must arrive before the deadline; work that
//     arrives late is never owed payment.
//   - Rejection is only possible before the deadline, while the worker
//     can still resubmit. After the deadline the poster's choices are
//     approve, or stay silent.
//   - Silence has a price: work submitted on time that the poster neither
//     approves nor (in time) rejects is paid automatically once the
//     review window (deadline + 7 days) closes. Escrow can therefore
//     never be locked forever by an absent poster, and a poster cannot
//     take delivered work for free by waiting out the clock.
package bountylogic

import (
	"strconv"
	"time"
)

// Status is the lifecycle state of a bounty.
type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusSubmitted
	StatusPaid
	StatusCancelled
	StatusExpired
)

// String returns the human-readable status label.
func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusPaid:
		return "paid"
	case StatusCancelled:
		return "cancelled"
	case StatusExpired:
		return "expired"
	}
	return "unknown"
}

// IsActive reports whether the bounty still holds escrow and can move.
func (s Status) IsActive() bool {
	return s == StatusOpen || s == StatusClaimed || s == StatusSubmitted
}

// IsFinal reports whether the bounty has reached a terminal state.
func (s Status) IsFinal() bool {
	return s == StatusPaid || s == StatusCancelled || s == StatusExpired
}

// Validation limits. Lengths are measured in bytes.
const (
	MaxTitleLen       = 120
	MaxDescriptionLen = 2000
	MaxProofURILen    = 500

	// MaxRewardUgnot caps a single bounty at 1,000,000 GNOT.
	MaxRewardUgnot = 1_000_000_000_000

	// MaxDeadlineHorizon bounds how far in the future a deadline may be
	// set: 90 days from posting.
	MaxDeadlineHorizon = 90 * 24 * 3600

	// ReviewWindowSeconds is the grace period after the deadline during
	// which the poster may still approve submitted work. Once it closes,
	// unreviewed on-time work is paid automatically.
	ReviewWindowSeconds = 7 * 24 * 3600
)

// Bounty is one escrowed task. All times are unix seconds.
type Bounty struct {
	ID          int
	Poster      address
	Title       string
	Description string
	Reward      int64 // ugnot held in escrow while active
	Deadline    int64
	CreatedAt   int64

	Status      Status
	Claimer     address // zero until claimed
	ProofURI    string  // latest submitted proof, "" until submitted
	Submissions int     // number of work submissions (incl. resubmits)
}

// ValidateNew checks the parameters of a new bounty. It returns "" when
// valid, or a human-readable rejection reason.
func ValidateNew(title, description string, reward, deadline, now int64) string {
	if len(title) == 0 {
		return "title is required"
	}
	if len(title) > MaxTitleLen {
		return "title too long"
	}
	if len(description) > MaxDescriptionLen {
		return "description too long"
	}
	if reward <= 0 {
		return "reward must be positive"
	}
	if reward > MaxRewardUgnot {
		return "reward exceeds maximum"
	}
	if deadline <= now {
		return "deadline must be in the future"
	}
	if deadline > now+MaxDeadlineHorizon {
		return "deadline too far in the future"
	}
	return ""
}

// Claim assigns an open bounty to a worker. The poster may not claim
// their own bounty, and claims close at the deadline.
func (b *Bounty) Claim(by address, now int64) string {
	if b.Status != StatusOpen {
		return "bounty is not open"
	}
	if by == b.Poster {
		return "poster cannot claim own bounty"
	}
	if now >= b.Deadline {
		return "claim deadline passed"
	}
	b.Claimer = by
	b.Status = StatusClaimed
	return ""
}

// Submit records the claimer's proof of work. Work must arrive before
// the deadline; late work is never owed payment.
func (b *Bounty) Submit(by address, proofURI string, now int64) string {
	if b.Status != StatusClaimed {
		return "bounty is not claimed"
	}
	if by != b.Claimer {
		return "only the claimer can submit work"
	}
	if now >= b.Deadline {
		return "submission deadline passed"
	}
	if len(proofURI) == 0 {
		return "proof URI is required"
	}
	if len(proofURI) > MaxProofURILen {
		return "proof URI too long"
	}
	b.ProofURI = proofURI
	b.Submissions++
	b.Status = StatusSubmitted
	return ""
}

// Approve accepts submitted work and marks the bounty paid. The realm
// moves the escrowed coins after this transition succeeds. Approval is
// allowed at any time while work is submitted, including inside the
// review window after the deadline.
func (b *Bounty) Approve(by address) string {
	if by != b.Poster {
		return "only the poster can approve work"
	}
	if b.Status != StatusSubmitted {
		return "bounty is not submitted"
	}
	b.Status = StatusPaid
	return ""
}

// Reject sends submitted work back to the claimed state so the worker
// can resubmit. Rejection is only possible before the deadline: once
// resubmission is impossible, the poster may no longer reject.
func (b *Bounty) Reject(by address, now int64) string {
	if by != b.Poster {
		return "only the poster can reject work"
	}
	if b.Status != StatusSubmitted {
		return "bounty is not submitted"
	}
	if now >= b.Deadline {
		return "deadline passed: rejection no longer possible"
	}
	b.ProofURI = ""
	b.Status = StatusClaimed
	return ""
}

// Cancel withdraws an unclaimed bounty. The realm refunds the escrow to
// the poster after this transition succeeds. Once a worker has claimed,
// the poster is committed until the deadline rules resolve the bounty.
func (b *Bounty) Cancel(by address) string {
	if by != b.Poster {
		return "only the poster can cancel"
	}
	if b.Status != StatusOpen {
		return "only an unclaimed bounty can be cancelled"
	}
	b.Status = StatusCancelled
	return ""
}

// Expire resolves a bounty whose time has run out. It returns the action
// the realm must take with the escrow — "refund" (return to poster) or
// "pay" (release to claimer) — or an error string when expiry is not yet
// possible.
//
//   - Open or Claimed past the deadline: refund. Nobody delivered work.
//   - Submitted past deadline + review window: pay. The work arrived on
//     time and the poster let the review window close in silence, which
//     counts as acceptance.
func (b *Bounty) Expire(now int64) (action string, err string) {
	switch b.Status {
	case StatusOpen, StatusClaimed:
		if now <= b.Deadline {
			return "", "deadline not reached"
		}
		b.Status = StatusExpired
		return "refund", ""
	case StatusSubmitted:
		if now <= b.Deadline+ReviewWindowSeconds {
			return "", "review window still open"
		}
		b.Status = StatusPaid
		return "pay", ""
	default:
		return "", "bounty is already final"
	}
}

// Reputation is the public track record of one address across all
// bounties. Amounts are ugnot.
type Reputation struct {
	Posted    int   // bounties posted
	Completed int   // bounties completed as worker (paid)
	Earned    int64 // total ugnot earned as worker
	PaidOut   int64 // total ugnot paid out as poster
}

// OnPost records a newly posted bounty.
func (r *Reputation) OnPost() {
	r.Posted++
}

// OnPaidAsWorker records a payout received for completed work.
func (r *Reputation) OnPaidAsWorker(reward int64) {
	r.Completed++
	r.Earned += reward
}

// OnPaidAsPoster records a payout released for accepted work.
func (r *Reputation) OnPaidAsPoster(reward int64) {
	r.PaidOut += reward
}

// FormatGNOT renders an ugnot amount as a GNOT decimal string with
// trailing zeros trimmed: 1500000 -> "1.5 GNOT", 1000000 -> "1 GNOT",
// 1 -> "0.000001 GNOT", 0 -> "0 GNOT".
func FormatGNOT(ugnot int64) string {
	if ugnot == 0 {
		return "0 GNOT"
	}
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-pad to 6
		for len(fs) > 0 && fs[len(fs)-1] == '0' {
			fs = fs[:len(fs)-1]
		}
		s += "." + fs
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// FormatDeadline renders a unix timestamp as "2006-01-02 15:04 UTC".
func FormatDeadline(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// Remaining renders the time left until a deadline relative to now:
// "3d 4h left", "5h 12m left", "9m left", or "deadline passed".
func Remaining(deadline, now int64) string {
	left := deadline - now
	if left <= 0 {
		return "deadline passed"
	}
	d := left / 86400
	h := (left % 86400) / 3600
	m := (left % 3600) / 60
	switch {
	case d > 0:
		return strconv.FormatInt(d, 10) + "d " + strconv.FormatInt(h, 10) + "h left"
	case h > 0:
		return strconv.FormatInt(h, 10) + "h " + strconv.FormatInt(m, 10) + "m left"
	default:
		return strconv.FormatInt(m, 10) + "m left"
	}
}
