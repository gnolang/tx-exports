// Package tavernstream implements an on-chain native-GNOT streaming treasury,
// milestone bounty escrow, and 2-of-3 arbiter dispute arbitration protocol for gno.land.
package tavernstream

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1kzl2zw5a3py0t8nv3ppmkcell5me0ru5xlt9v0/streammath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	DenomUgnot        = "ugnot"
	MaxMilestones     = 10
	MaxTitleLen       = 120
	MaxDeliverableLen = 256
	ArbiterPanelSize  = 3
	ArbiterQuorum     = 2
)

type StreamStatus int

const (
	StreamActive StreamStatus = iota
	StreamCompleted
	StreamCancelled
)

func (s StreamStatus) String() string {
	switch s {
	case StreamActive:
		return "ACTIVE"
	case StreamCompleted:
		return "COMPLETED"
	case StreamCancelled:
		return "CANCELLED"
	default:
		return "UNKNOWN"
	}
}

type Stream struct {
	ID          uint64
	Sponsor     address
	Recipient   address
	Title       string
	TotalAmount int64
	Claimed     int64
	StartTime   int64
	CliffTime   int64
	EndTime     int64
	Cancelable  bool
	Status      StreamStatus
	CreatedAt   int64
	CancelledAt int64
	Refunded    int64
}

type MilestoneStatus int

const (
	MilestonePending MilestoneStatus = iota
	MilestoneSubmitted
	MilestoneApproved
	MilestoneDisputed
	MilestoneResolved
	MilestoneExpiredRefunded
)

func (m MilestoneStatus) String() string {
	switch m {
	case MilestonePending:
		return "PENDING"
	case MilestoneSubmitted:
		return "SUBMITTED"
	case MilestoneApproved:
		return "APPROVED"
	case MilestoneDisputed:
		return "DISPUTED"
	case MilestoneResolved:
		return "RESOLVED"
	case MilestoneExpiredRefunded:
		return "EXPIRED_REFUNDED"
	default:
		return "UNKNOWN"
	}
}

type Milestone struct {
	Index         int
	Title         string
	Amount        int64
	Status        MilestoneStatus
	Deliverable   string
	SubmittedAt   int64
	PaidToBuilder int64
	RefundSponsor int64

	// Dispute state (active when Status == MilestoneDisputed or MilestoneResolved)
	DisputeReason string
	DisputeOpened int64
	Votes         [ArbiterPanelSize]streammath.Verdict
	FinalVerdict  streammath.Verdict
}

type Bounty struct {
	ID            uint64
	Sponsor       address
	Builder       address
	Title         string
	Arbiters      [ArbiterPanelSize]address
	TotalFunded   int64
	TotalReleased int64
	TotalRefunded int64
	Deadline      int64
	CreatedAt     int64
	Milestones    []*Milestone
}

var (
	streamSeq seqid.ID
	bountySeq seqid.ID

	streams  = avl.NewTree() // seqid.ID.String() -> *Stream
	bounties = avl.NewTree() // seqid.ID.String() -> *Bounty

	// Protocol-wide accounting invariants
	totalLockedUgnot    int64
	totalDisbursedUgnot int64
	totalRefundedUgnot  int64
	disputesResolved    int64
)

// requireOriginUgnot enforces direct EOA call (`IsUserCall`) to prevent cross-realm
// `OriginSend()` confusion attacks and returns the exact ugnot amount attached to the tx.
func requireOriginUgnot(cur realm) (caller address, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls (maketx call) accepted")
	}
	caller = cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUgnot || sent[0].Amount <= 0 {
		panic("tavernstream: must attach positive ugnot only")
	}
	amount = sent[0].Amount
	// Verify realm actually holds at least the newly locked funds plus existing locked liabilities.
	b := banker.NewReadonlyBanker()
	if b.GetCoin(cur.Address(), DenomUgnot) < totalLockedUgnot+amount {
		panic("tavernstream: realm balance solvency invariant failed")
	}
	return caller, amount
}

func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
}

func validateTitle(title string) string {
	trimmed := strings.TrimSpace(title)
	if trimmed == "" || len(trimmed) > MaxTitleLen {
		panic("tavernstream: title must be 1..120 bytes")
	}
	return trimmed
}

func parseUint64ID(id uint64) string {
	return seqid.ID(id).String()
}

// TreasuryStats returns (lockedUgnot, disbursedUgnot, refundedUgnot, streamCount, bountyCount, disputesResolvedCount).
func TreasuryStats() (int64, int64, int64, int, int, int64) {
	return totalLockedUgnot, totalDisbursedUgnot, totalRefundedUgnot, streams.Size(), bounties.Size(), disputesResolved
}
