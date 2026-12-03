package quorumvault

import (
	"gno.land/p/nt/avl/v0"
)

const (
	PropTypeTransfer     = "transfer"
	PropTypeStream       = "stream"
	PropTypeGovernance   = "governance"
	PropTypeCancelStream = "cancel_stream"

	PropStatusPending  = "pending"
	PropStatusExecuted = "executed"
)

type Vault struct {
	ID                uint64
	Name              string
	Description       string
	Creator           address
	Members           []address
	Threshold         int
	BalanceUgnot      int64
	LockedStreamUgnot int64
	DailyLimitUgnot   int64
	DailySpentUgnot   int64
	LastSpendDay      int64
	ProposalCount     int
	StreamCount       int
	CreatedAt         int64
}

type Proposal struct {
	ID                 uint64
	VaultID            uint64
	VaultName          string
	PropType           string
	Status             string
	Proposer           address
	Title              string
	Description        string
	Recipient          address
	AmountUgnot        int64
	StartUnix          int64
	CliffSeconds       int64
	DurationSeconds    int64
	Cancelable         bool
	TargetStreamID     uint64
	NewMembers         []address
	NewThreshold       int
	NewDailyLimitUgnot int64
	Approvals          []address
	ThresholdSnapshot  int
	CreatedAt          int64
	ExecutedAt         int64
}

type PaymentStream struct {
	ID            uint64
	VaultID       uint64
	VaultName     string
	Recipient     address
	Title         string
	TotalUgnot    int64
	ClaimedUgnot  int64
	RefundedUgnot int64
	StartUnix     int64
	CliffUnix     int64
	EndUnix       int64
	Cancelable    bool
	Cancelled     bool
	CancelledAt   int64
	CreatedAt     int64
}

type AuditEvent struct {
	ID          uint64
	VaultID     uint64
	Action      string
	Actor       address
	Summary     string
	AmountUgnot int64
	Timestamp   int64
}

var (
	vaults             avl.Tree // padID(uint64) -> *Vault
	proposals          avl.Tree // padID(uint64) -> *Proposal
	streams            avl.Tree // padID(uint64) -> *PaymentStream
	events             []*AuditEvent
	nextVaultID        uint64
	nextProposalID     uint64
	nextStreamID       uint64
	nextEventID        uint64
	totalStreamedUgnot int64
)

func mustGetVault(vaultID uint64) *Vault {
	raw := vaults.Get(padID(vaultID))
	require(raw != nil, "vault not found")
	return raw.(*Vault)
}

func mustGetProposal(proposalID uint64) *Proposal {
	raw := proposals.Get(padID(proposalID))
	require(raw != nil, "proposal not found")
	return raw.(*Proposal)
}

func mustGetStream(streamID uint64) *PaymentStream {
	raw := streams.Get(padID(streamID))
	require(raw != nil, "stream not found")
	return raw.(*PaymentStream)
}

func recordEvent(vaultID uint64, action string, actor address, summary string, amountUgnot int64, nowUnix int64) {
	nextEventID++
	evt := &AuditEvent{
		ID:          nextEventID,
		VaultID:     vaultID,
		Action:      action,
		Actor:       actor,
		Summary:     summary,
		AmountUgnot: amountUgnot,
		Timestamp:   nowUnix,
	}
	events = append(events, evt)
	if len(events) > MaxStoredEvents {
		events = events[len(events)-MaxStoredEvents:]
	}
}
