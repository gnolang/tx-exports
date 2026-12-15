package mandate

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-terrakin009/policy"
)

const (
	StatusPending   = "PENDING"
	StatusApproved  = "APPROVED"
	StatusRejected  = "REJECTED"
	StatusCancelled = "CANCELLED"
	StatusExpired   = "EXPIRED"

	// MaxPendingEscalations bounds active pending escalations per vault to prevent
	// unbounded state growth or queue flooding by a looping agent on mainnet.
	MaxPendingEscalations = 25

	// DefaultEscalationTTLBlocks sets the default expiry window for pending
	// escalations (~24 hours at ~5s blocks). Owners may override via SetEscalationTTL.
	DefaultEscalationTTLBlocks = 17280
)

// Vault holds custody of ugnot funds and governs all scoped agent mandates.
type Vault struct {
	ID                  string
	Label               string
	Owner               address
	Guardian            address // Optional watchtower: may ONLY call EmergencyFreeze.
	Balance             int64
	TotalDeposited      int64
	TotalSpent          int64
	Frozen              bool
	CreatedHeight       int64
	EscalationTTLBlocks int64

	Mandates     *avl.Tree // agentAddr.String() -> *AgentMandate
	Escalations  *avl.Tree // seqid.ID.String() -> *Escalation
	AuditLog     *avl.Tree // seqid.ID.String() -> *AuditReceipt
	EscSeq       seqid.ID
	AuditSeq     seqid.ID
	PendingCount int64
}

// AgentMandate binds an agent address to a policy and live rolling-window tracker.
type AgentMandate struct {
	Agent         address
	Label         string
	Policy        policy.Policy
	Tracker       *policy.WindowTracker
	Revoked       bool
	TotalExecuted int64
	TxCount       int64
	CreatedHeight int64
	UpdatedHeight int64
}

// Escalation represents a spend or cross-realm action awaiting owner decision.
type Escalation struct {
	ID             string
	VaultID        string
	Agent          address
	Recipient      address
	Amount         int64
	ActionTag      string
	Memo           string
	ReasonCode     string
	CallerRealm    string
	IsVaultSpend   bool
	Status         string
	CreatedHeight  int64
	ExpiresHeight  int64
	ResolvedHeight int64
	ResolutionNote string
}

// AuditReceipt records an immutable on-chain record of every evaluated or admin event.
type AuditReceipt struct {
	ID          string
	VaultID     string
	Height      int64
	Actor       address
	Recipient   address
	Amount      int64
	ActionTag   string
	Outcome     string
	ReasonCode  string
	Memo        string
	CallerRealm string
}

var (
	vaults            *avl.Tree // vaultID -> *Vault
	vaultSeq          seqid.ID
	vaultOrder        []string
	totalAuditCount   int64
	totalEscalations  int64
	totalFrozenEvents int64
)

func init() {
	vaults = avl.NewTree()
}
