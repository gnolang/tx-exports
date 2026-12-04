package escrow

import (
	"gno.land/p/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/pactmath"
)

// MilestoneStatus represents the lifecycle state of a single milestone tranche.
type MilestoneStatus uint8

const (
	MilestonePending MilestoneStatus = iota
	MilestoneSubmitted
	MilestoneReleased
	MilestoneDisputed
	MilestoneRefunded
)

func (s MilestoneStatus) String() string {
	switch s {
	case MilestonePending:
		return "Pending"
	case MilestoneSubmitted:
		return "Submitted"
	case MilestoneReleased:
		return "Released"
	case MilestoneDisputed:
		return "Disputed"
	case MilestoneRefunded:
		return "Refunded"
	default:
		return "Unknown"
	}
}

func (s MilestoneStatus) Badge() string {
	switch s {
	case MilestonePending:
		return "⏳ Pending"
	case MilestoneSubmitted:
		return "📦 Submitted"
	case MilestoneReleased:
		return "✅ Released"
	case MilestoneDisputed:
		return "⚖️ Disputed"
	case MilestoneRefunded:
		return "↩️ Refunded"
	default:
		return "❓ Unknown"
	}
}

func (s MilestoneStatus) IsSettled() bool {
	return s == MilestoneReleased || s == MilestoneRefunded
}

// PactStatus represents the aggregate lifecycle state of a pact.
type PactStatus uint8

const (
	PactActive PactStatus = iota
	PactCompleted
)

func (s PactStatus) String() string {
	switch s {
	case PactActive:
		return "Active"
	case PactCompleted:
		return "Completed"
	default:
		return "Unknown"
	}
}

// DisputeOutcome records the binding jury verdict on a disputed milestone.
type DisputeOutcome uint8

const (
	OutcomePending DisputeOutcome = iota
	OutcomeReleasedToBuilder
	OutcomeRefundedToClient
)

func (o DisputeOutcome) String() string {
	switch o {
	case OutcomePending:
		return "Awaiting Quorum"
	case OutcomeReleasedToBuilder:
		return "Released to Builder"
	case OutcomeRefundedToClient:
		return "Refunded to Client"
	default:
		return "Unknown"
	}
}

// ArbiterVote captures a single binding jury ballot cast on-chain.
type ArbiterVote struct {
	Arbiter          address
	ReleaseToBuilder bool
	Rationale        string
	Height           int64
}

// Dispute holds on-chain arbitration state for a locked milestone.
type Dispute struct {
	OpenedBy       address
	Reason         string
	OpenedHeight   int64
	ResolvedHeight int64
	Resolved       bool
	Outcome        DisputeOutcome
	YesVotes       int
	NoVotes        int
	Votes          []*ArbiterVote
}

// HasVoted reports whether addr already cast a ballot in this dispute.
func (d *Dispute) HasVoted(addr address) bool {
	for _, v := range d.Votes {
		if v.Arbiter == addr {
			return true
		}
	}
	return false
}

// Milestone represents a single funded deliverable tranche within a Pact.
type Milestone struct {
	Index           int
	Title           string
	BPS             int64
	Amount          int64
	Status          MilestoneStatus
	ProofHash       string
	ProofURI        string
	SubmittedHeight int64
	SettledHeight   int64
	Dispute         *Dispute
}

// Pact is an on-chain milestone escrow agreement backed by native ugnot custody.
type Pact struct {
	ID             uint64
	Client         address
	Builder        address
	Title          string
	SpecHash       string
	TotalAmount    int64
	ReleasedAmount int64
	RefundedAmount int64
	CreatedHeight  int64
	DeadlineHeight int64
	Status         PactStatus
	Arbiters       []address
	Milestones     []*Milestone
}

// LockedAmount returns the exact ugnot still held in escrow for this pact.
func (p *Pact) LockedAmount() int64 {
	return p.TotalAmount - p.ReleasedAmount - p.RefundedAmount
}

// SettledCount returns the number of milestones finalized (released or refunded).
func (p *Pact) SettledCount() int {
	n := 0
	for _, m := range p.Milestones {
		if m.Status.IsSettled() {
			n++
		}
	}
	return n
}

// ReleasedCount returns the number of milestones released to the builder.
func (p *Pact) ReleasedCount() int {
	n := 0
	for _, m := range p.Milestones {
		if m.Status == MilestoneReleased {
			n++
		}
	}
	return n
}

// DisputedCount returns the number of currently active disputes on this pact.
func (p *Pact) DisputedCount() int {
	n := 0
	for _, m := range p.Milestones {
		if m.Status == MilestoneDisputed {
			n++
		}
	}
	return n
}

// IsArbiter reports whether addr is on this pact's registered arbiter jury.
func (p *Pact) IsArbiter(addr address) bool {
	for _, a := range p.Arbiters {
		if a == addr {
			return true
		}
	}
	return false
}

// BuilderProfile tracks deterministic on-chain delivery reputation per builder.
type BuilderProfile struct {
	Address             address
	PactsCreated        int
	PactsCompleted      int
	MilestonesCompleted int
	OnTimeMilestones    int
	DisputesWon         int
	DisputesLost        int
	CompletedVolume     int64
}

// TrustScore computes the builder's 0..1000 PactForge Trust Score.
func (bp *BuilderProfile) TrustScore() int {
	return pactmath.ComputeTrustScore(
		bp.MilestonesCompleted,
		bp.OnTimeMilestones,
		bp.DisputesWon,
		bp.DisputesLost,
		bp.CompletedVolume,
	)
}

// Tier maps the builder's trust score to a display badge.
func (bp *BuilderProfile) Tier() string {
	return pactmath.TrustTier(bp.TrustScore())
}

// OnTimePct returns the integer percentage (0..100) of on-time milestones.
func (bp *BuilderProfile) OnTimePct() int {
	if bp.MilestonesCompleted == 0 {
		return 100
	}
	return (bp.OnTimeMilestones * 100) / bp.MilestonesCompleted
}

// ArbiterProfile tracks jury participation across pacts.
type ArbiterProfile struct {
	Address          address
	PactsAssigned    int
	VotesCast        int
	DisputesResolved int
}

// ProtocolStats aggregates live protocol-wide escrow telemetry.
type ProtocolStats struct {
	TotalPacts        uint64
	ActivePacts       int
	CompletedPacts    int
	TotalFunded       int64
	TotalReleased     int64
	TotalRefunded     int64
	TotalLocked       int64
	ActiveDisputes    int
	ResolvedDisputes  int
	MilestonesSettled int
	UniqueBuilders    int
	UniqueArbiters    int
}
