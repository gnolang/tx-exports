package ward

import (
	"strconv"

	"gno.land/p/g1525jkqqf4htcyp0kych09e4hsxe2xt28p9mlny/wardpolicy"
)

const (
	StatusActive  = "active"
	StatusPaused  = "paused"
	StatusRevoked = "revoked"

	ReceiptVerified   = "verified"
	ReceiptChallenged = "challenged"
	ReceiptSlashed    = "slashed"
	ReceiptCleared    = "cleared"

	ugnotDenom = "ugnot"
)

// All mutable persisted structs are declared inside /r/ward (Gno interrealm
// safety hypothesis A: no /p/-declared mutable state types).

type agentRecord struct {
	ID               uint64
	Operator         address
	AgentAddr        address
	Label            string
	ModelTag         string
	Status           string
	StatusReason     string
	CreatedHeight    int64
	UpdatedHeight    int64
	MaxPerAction     int64
	MaxPerEpoch      int64
	EpochBlocks      int64
	AllowedTargets   string
	EpochStartHeight int64
	EpochSpent       int64
	VaultBalance     int64
	TotalDeposited   int64
	TotalSpent       int64
	TotalWithdrawn   int64
	ReceiptCount     uint64
	Violations       uint64
}

func (a *agentRecord) policy() wardpolicy.Policy {
	return wardpolicy.Policy{
		MaxPerAction:   a.MaxPerAction,
		MaxPerEpoch:    a.MaxPerEpoch,
		EpochBlocks:    a.EpochBlocks,
		AllowedTargets: a.AllowedTargets,
	}
}

func (a *agentRecord) budgetSnapshot() wardpolicy.BudgetSnapshot {
	return wardpolicy.BudgetSnapshot{
		EpochStartHeight: a.EpochStartHeight,
		EpochSpent:       a.EpochSpent,
	}
}

type actionReceipt struct {
	ID              uint64
	AgentID         uint64
	AgentAddr       address
	ActionKind      string
	TargetRealm     string
	InputHash       string
	OutputHash      string
	Summary         string
	Recipient       address
	SpendAmount     int64
	BlockHeight     int64
	Status          string
	SignedBySession bool
	SessionPubKey   address
}

type challengeRecord struct {
	ReceiptID      uint64
	AgentID        uint64
	Challenger     address
	Reason         string
	OpenedHeight   int64
	Resolved       bool
	Upheld         bool
	ResolutionNote string
	ResolvedHeight int64
}

type vaultMetrics struct {
	TotalDeposited    int64
	TotalLocked       int64
	TotalSpent        int64
	TotalWithdrawn    int64
	ActiveAgents      uint64
	PausedAgents      uint64
	RevokedAgents     uint64
	TotalChallenges   uint64
	OpenChallenges    uint64
	SlashedChallenges uint64
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func agentReceiptKey(agentID, receiptID uint64) string {
	return padID(agentID) + "/" + padID(receiptID)
}
