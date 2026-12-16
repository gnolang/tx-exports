package idox

import (
	"chain"
	"gno.land/p/nt/avl/v0"
)

type MilestoneStatus uint8

const (
	StatusPending MilestoneStatus = iota
	StatusSubmitted
	StatusApproved
	StatusRejected
)

type LoanKind uint8

const (
	LoanKindEscrow LoanKind = iota
	LoanKindPooledRehab
	LoanKindEquipment
	LoanKindCommercial
)

type Badge struct {
	ID          string
	Name        string
	Issuer      address
	IssuedBlock int64
}

type BuilderProfile struct {
	Addr            address
	Handle          string
	Badges          *avl.Tree
	CompletedTasks  int
	TotalEarned     int64
	ReputationScore int
}

type GuardrailPolicy struct {
	AgentAddr         address
	MaxSinglePayout   int64
	DailySpendLimit   int64
	CooldownBlocks    int64
	RequireBadgeMatch bool
	Paused            bool
}

type VaultPolicySnapshot struct {
	MaxSinglePayout   int64
	CooldownBlocks    int64
	RequireBadgeMatch bool
	RetainageBps      int
	ContingencyBps    int
}

type Milestone struct {
	ID              int
	Title           string
	RequiredBadge   string
	Allocation      int64
	ProofHash       string
	AttestationHash string
	AuditNote       string
	Status          MilestoneStatus
}

type ProjectVault struct {
	ID             uint64
	Title          string
	LoanKind       LoanKind
	LocationID     string
	DocRef         string
	Sponsor        address
	Contractor     address
	TotalEscrowed  chain.Coin
	ReleasedAmount int64
	PolicySnap     VaultPolicySnapshot
	Milestones     []*Milestone
	CreatedBlock   int64
	Cancelled      bool
}

type AuditLog struct {
	BlockHeight int64
	ProjectID   uint64
	MilestoneID int
	Action      string
	Reason      string
}
