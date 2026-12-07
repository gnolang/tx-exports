package types

const (
	MaxParticipants  = 4
	MaxAllocations   = MaxParticipants
	MaxPathLength    = 128
	AddressLength    = 40
	MaxVersionLength = 24
	MaxLabelLength   = 64
	MaxRevision      = 2_147_483_647
	MaxCredit        = 1_000_000_000
	MaxScore         = 1_000_000
	BasisPoints      = 10_000

	Invited   = "INVITED"
	Active    = "ACTIVE"
	Open      = "OPEN"
	Pending   = "PENDING"
	Committed = "COMMITTED"
	Rejected  = "REJECTED"
	Cancelled = "CANCELLED"

	OK                = "OK"
	Capacity          = "ERR_CAPACITY_EXCEEDED"
	Overflow          = "ERR_OVERFLOW"
	Unregistered      = "ERR_UNREGISTERED_STRATEGY"
	Unapproved        = "ERR_UNAPPROVED_STRATEGY"
	Revoked           = "ERR_STRATEGY_REVOKED"
	StaleRegistration = "ERR_STALE_REGISTRATION"
	StaleApproval     = "ERR_STALE_APPROVAL"
	RoundClosed       = "ERR_ROUND_CLOSED"
	Replay            = "ERR_REPLAY"
)

type StrategyReference struct {
	Path                 string
	Identity             address
	RegistrationRevision int64
}

type StrategyMetadata struct {
	Reference StrategyReference
	Owner     address
	Version   string
	Label     string
	Status    string
}

type Approval struct {
	Strategy StrategyReference
	Revision int64
}

type Policy struct {
	ID            int
	Revision      int64
	MaxAllocation int64
	MaxShareBPS   int64
	RequireFull   bool
}

type Participant struct {
	Address         address
	Weight          int64
	MilestonePoints int64
}

type Round struct {
	ID                  int
	Revision            int64
	PolicyID            int
	Budget              int64
	Remaining           int64
	Status              string
	CommittedProposalID int
}

type RoundSnapshot struct {
	Round        Round
	Policy       Policy
	Participants [MaxParticipants]Participant
}

type Allocation struct {
	Recipient address
	Credits   int64
}

type Transition struct {
	RoundID        int
	RoundRevision  int64
	PolicyRevision int64
	Count          int
	Allocations    [MaxAllocations]Allocation
}

type Proposal struct {
	ID               int
	Strategy         StrategyReference
	ApprovalRevision int64
	Transition       Transition
	Status           string
}

type ValidationResult struct {
	Code    string
	Credits [MaxParticipants]int64
	Total   int64
}

type ExecutionReceipt struct {
	ProposalID        int
	RoundID           int
	Strategy          StrategyReference
	Operator          address
	Status            string
	Code              string
	CommittedCredits  int64
	ExecutionRevision int64
}

func ValidAddress(value address) bool {
	text := value.String()
	// The decoder also accepts all-uppercase Bech32. Store one spelling per identity.
	return len(text) == AddressLength && text[:2] == "g1" && value.IsValid()
}

func ValidParticipant(p Participant) bool {
	return ValidAddress(p.Address) && p.Weight >= 0 && p.Weight <= MaxScore &&
		p.MilestonePoints >= 0 && p.MilestonePoints <= MaxScore
}

func NextRevision(revision int64) int64 {
	if revision < 0 || revision >= MaxRevision {
		panic(Overflow)
	}
	return revision + 1
}
