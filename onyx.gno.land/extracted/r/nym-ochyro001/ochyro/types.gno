package ochyro

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-ochyro001/policy"
)

const (
	maxAuditLogsPerVault = 60

	pendingStatusPending  = "PENDING"
	pendingStatusApproved = "APPROVED"
	pendingStatusVetoed   = "VETOED"
)

// Vault holds ugnot controlled by a single owner master key, while delegating
// tightly scoped spending authority to disposable AI agent keys and native
// GnoVM protocol session keys.
type Vault struct {
	ID              string
	Owner           address
	Label           string
	Balance         int64 // Total ugnot owned by this vault
	Reserved        int64 // ugnot locked for pending 2-tier owner co-sign requests
	Frozen          bool  // Emergency kill-switch halting all agent spends
	CreatedAtHeight int64
	Sessions        *avl.Tree // string(agentAddr) -> *SessionGrant
	Pending         *avl.Tree // pendingID -> *PendingSpend
	Logs            []AuditEvent
	TotalSpent      int64
	ExecutedCount   int64
	BlockedCount    int64
}

// AvailableBalance returns liquid vault ugnot not reserved by pending approvals.
func (v *Vault) AvailableBalance() int64 {
	avail := v.Balance - v.Reserved
	if avail < 0 {
		return 0
	}
	return avail
}

// SessionGrant binds an AI agent address or native GnoVM session pubkey to a
// policy.Policy and its two-bucket sliding WindowState.
type SessionGrant struct {
	AgentAddr          address
	Label              string
	Policy             policy.Policy
	Window             policy.WindowState
	CreatedAtHeight    int64
	NativeSessionCount int64
}

// PendingSpend represents a 2-tier medium-sized spend (InstantCap < amount <= MaxPerTx)
// waiting for explicit vault owner approval or veto.
type PendingSpend struct {
	ID              string
	AgentAddr       address
	Recipient       address
	Amount          int64
	Memo            string
	CreatedAtHeight int64
	Status          string
}

// AuditEvent is an immutable on-chain log entry rendered in gnoweb and exposed
// to off-chain monitoring tools.
type AuditEvent struct {
	ID            string
	Height        int64
	Action        string // CREATED, DEPOSIT, WITHDRAW, GRANTED, SPEND, QUEUED, APPROVED, VETOED, BLOCKED, REVOKED, FROZEN, UNFROZEN
	Actor         address
	Recipient     address
	Amount        int64
	Code          string
	Memo          string
	NativeSession bool
}
