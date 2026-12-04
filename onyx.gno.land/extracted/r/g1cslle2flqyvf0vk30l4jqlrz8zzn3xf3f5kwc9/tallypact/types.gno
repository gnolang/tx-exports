package tallypact

// MilestoneStatus represents the lifecycle state of a single escrow milestone.
type MilestoneStatus int

const (
	StatusPending MilestoneStatus = iota
	StatusSubmitted
	StatusApproved
	StatusDisputed
	StatusResolvedRelease
	StatusResolvedRefund
	StatusExpiredRefunded
)

func (s MilestoneStatus) String() string {
	switch s {
	case StatusPending:
		return "PENDING"
	case StatusSubmitted:
		return "SUBMITTED"
	case StatusApproved:
		return "APPROVED"
	case StatusDisputed:
		return "DISPUTED"
	case StatusResolvedRelease:
		return "RESOLVED_RELEASE"
	case StatusResolvedRefund:
		return "RESOLVED_REFUND"
	case StatusExpiredRefunded:
		return "EXPIRED_REFUNDED"
	default:
		return "UNKNOWN"
	}
}

func (s MilestoneStatus) IsSettled() bool {
	return s == StatusApproved || s == StatusResolvedRelease || s == StatusResolvedRefund || s == StatusExpiredRefunded
}

// ArbiterVote captures a single master-key signed verdict cast on a disputed milestone.
type ArbiterVote struct {
	Arbiter             address
	ReleaseToContractor bool
	Rationale           string
	Height              int64
}

// Milestone represents one funded deliverable tranche inside a Pact.
type Milestone struct {
	Index           int
	Title           string
	AmountUgnot     int64
	Status          MilestoneStatus
	DeliverableURI  string
	DeliverableHash string // 64-char lowercase hex SHA-256 fingerprint
	SubmitNotes     string
	SubmittedHeight int64
	SubmittedByKey  string // "master" or "session:<addr>"
	DisputeReason   string
	DisputeOpener   address
	Votes           []ArbiterVote
	SettledHeight   int64
	SettlementNote  string
}

// Pact is an on-chain milestone escrow agreement with M-of-N arbiter dispute resolution
// and native Gno v1.8.1 session-key spending guardrails.
type Pact struct {
	ID                uint64
	Title             string
	SpecSummary       string
	Client            address
	Contractor        address
	Arbiters          []address
	Quorum            int
	TotalDepositUgnot int64
	ReleasedUgnot     int64
	RefundedUgnot     int64
	SessionApproveCap int64 // Max ugnot milestone approvable via a scoped session key (0 = master key only)
	CreatedHeight     int64
	DeadlineHeight    int64
	Milestones        []Milestone
}

func (p *Pact) RemainingLocked() int64 {
	rem := p.TotalDepositUgnot - p.ReleasedUgnot - p.RefundedUgnot
	if rem < 0 {
		return 0
	}
	return rem
}

func (p *Pact) IsActive() bool {
	return p.RemainingLocked() > 0
}
