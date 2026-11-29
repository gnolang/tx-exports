// Package ward implements on-chain Hierarchical Object-Capability (OCap) Vaults,
// deterministic integer Token-Bucket Rate Limiters, monotonic multi-hop
// sub-delegation trees, 1-click cascading DFS subtree revocation, and a
// composable cross-realm firewall for AI agents and DAO treasuries.
package ward

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ocap"
)

const (
	StatusActive    = "ACTIVE"
	StatusThrottled = "THROTTLED"
	StatusRevoked   = "REVOKED"
	StatusFrozen    = "FROZEN"
	StatusExpired   = "EXPIRED"

	OutcomeAllowed          = "ALLOWED"
	OutcomeBlockedPerTx     = "BLOCKED_PER_TX"
	OutcomeBlockedRateLimit = "BLOCKED_RATE_LIMIT"
	OutcomeBlockedAllowance = "BLOCKED_ALLOWANCE"
	OutcomeBlockedScope     = "BLOCKED_SCOPE"
	OutcomeBlockedRevoked   = "BLOCKED_REVOKED"
	OutcomeBlockedFrozen    = "BLOCKED_FROZEN"
	OutcomeBlockedExpired   = "BLOCKED_EXPIRED"
	OutcomeBlockedCaller    = "BLOCKED_CALLER"
	OutcomeBlockedBalance   = "BLOCKED_BALANCE"
	OutcomeGranted          = "GRANTED"
	OutcomeSubDelegated     = "SUB_DELEGATED"
	OutcomeRevoked          = "REVOKED"
	OutcomeFrozen           = "FROZEN"
	OutcomeUnfrozen         = "UNFROZEN"
	OutcomeDeposited        = "DEPOSITED"
	OutcomeWithdrawn        = "WITHDRAWN"

	maxLabelLen  = 64
	maxMemoLen   = 140
	maxReasonLen = 140
	maxPageSize  = 25
	maxInt64     = int64(9223372036854775807)
)

// Vault is a realm-declared treasury container guarded by Ward capability trees.
// All fields are unexported; callers receive immutable VaultSnapshot value copies.
type Vault struct {
	id           uint64
	owner        address
	label        string
	balance      int64
	frozen       bool
	freezeReason string
	createdAt    int64
	capCount     int
	auditCount   int
}

// CapNode is a realm-declared object-capability node in a Vault's delegation tree.
type CapNode struct {
	id         uint64
	vaultID    uint64
	parentID   uint64 // 0 for root grant directly under Vault
	depth      int    // 1 for root grant, 2+ for sub-delegations
	grantor    address
	grantee    address
	label      string
	caveat     ocap.Caveat
	bucket     ocap.TokenBucket
	spentTotal int64
	txCount    uint64
	status     string
	createdAt  int64
	lastUsedAt int64
	revokedAt  int64
	revokedBy  address
}

// AuditEvent is an immutable forensic record of allowed, blocked, or governance actions.
type AuditEvent struct {
	id          uint64
	vaultID     uint64
	capID       uint64
	actor       address
	sourceRealm string
	action      string
	outcome     string
	amount      int64
	detail      string
	timestamp   int64
	blockHeight int64
}

// VaultSnapshot is a read-only value copy returned by public queries (vm/qeval_json friendly).
type VaultSnapshot struct {
	ID           uint64
	Owner        address
	Label        string
	BalanceUGNOT int64
	Frozen       bool
	FreezeReason string
	CreatedAt    int64
	CapCount     int
	AuditCount   int
}

// CapSnapshot is a read-only value copy of a capability node including live refilled bucket state.
type CapSnapshot struct {
	ID              uint64
	VaultID         uint64
	ParentID        uint64
	Depth           int
	Grantor         address
	Grantee         address
	Label           string
	Status          string
	MaxPerTx        int64
	BucketCapacity  int64
	BucketRemaining int64
	RefillPerSec    int64
	TotalAllowance  int64
	SpentTotal      int64
	AllowanceLeft   int64
	TargetRealm     string
	AllowedFuncs    string
	ExpiresAtUnix   int64
	MaxDepth        int
	TxCount         uint64
	CreatedAt       int64
	LastUsedAt      int64
	RevokedAt       int64
	RevokedBy       address
}

// AuditSnapshot is a read-only value copy of a forensic audit record.
type AuditSnapshot struct {
	ID          uint64
	VaultID     uint64
	CapID       uint64
	Actor       address
	SourceRealm string
	Action      string
	Outcome     string
	Amount      int64
	Detail      string
	Timestamp   int64
	BlockHeight int64
}

// AgentPolicySnapshot is a structured value-copy manifest tailored for gnomcp / vm/qeval_json.
type AgentPolicySnapshot struct {
	Agent        address
	ActiveCount  int
	TotalCount   int
	Capabilities []CapSnapshot
}

// Persistent state — strictly unexported AVL trees (zero Go maps, zero leaked pointers).
var (
	vaults      *avl.Tree // keyU64(vaultID) -> *Vault
	caps        *avl.Tree // keyU64(capID) -> *CapNode
	audits      *avl.Tree // keyU64(auditID) -> *AuditEvent
	vaultCaps   *avl.Tree // pairKey(vaultID, capID) -> uint64(capID)
	vaultAudits *avl.Tree // pairKey(vaultID, auditID) -> uint64(auditID)
	agentCaps   *avl.Tree // addrCapKey(grantee, capID) -> uint64(capID)
	capChildren *avl.Tree // pairKey(parentCapID, childCapID) -> uint64(childCapID)

	nextVaultID       uint64
	nextCapID         uint64
	nextAuditID       uint64
	totalAllowedCount uint64
	totalBlockedCount uint64
	totalVolumeUGNOT  int64
)

func init() {
	vaults = avl.NewTree()
	caps = avl.NewTree()
	audits = avl.NewTree()
	vaultCaps = avl.NewTree()
	vaultAudits = avl.NewTree()
	agentCaps = avl.NewTree()
	capChildren = avl.NewTree()
}

// keyU64 formats id as a fixed 20-character zero-padded decimal string so AVL
// lexicographical ordering matches exact chronological uint64 ordering.
func keyU64(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func pairKey(a, b uint64) string {
	return keyU64(a) + ":" + keyU64(b)
}

func pairStart(a uint64) string {
	return keyU64(a) + ":"
}

func pairEnd(a uint64) string {
	return keyU64(a) + ";"
}

func addrCapKey(addr address, capID uint64) string {
	return string(addr) + ":" + keyU64(capID)
}

func addrStart(addr address) string {
	return string(addr) + ":"
}

func addrEnd(addr address) string {
	return string(addr) + ";"
}

func getVault(id uint64) *Vault {
	raw := vaults.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	v, ok := raw.(*Vault)
	if !ok {
		return nil
	}
	return v
}

func mustVault(id uint64) *Vault {
	v := getVault(id)
	if v == nil {
		panic("ward: vault not found")
	}
	return v
}

func getCap(id uint64) *CapNode {
	raw := caps.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	c, ok := raw.(*CapNode)
	if !ok {
		return nil
	}
	return c
}

func mustCap(id uint64) *CapNode {
	c := getCap(id)
	if c == nil {
		panic("ward: capability not found")
	}
	return c
}

func getAudit(id uint64) *AuditEvent {
	raw := audits.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	ev, ok := raw.(*AuditEvent)
	if !ok {
		return nil
	}
	return ev
}

func (c *CapNode) remainingAllowance() int64 {
	rem := c.caveat.TotalAllowance - c.spentTotal
	if rem < 0 {
		return 0
	}
	return rem
}

func (v *Vault) snapshot() VaultSnapshot {
	return VaultSnapshot{
		ID:           v.id,
		Owner:        v.owner,
		Label:        v.label,
		BalanceUGNOT: v.balance,
		Frozen:       v.frozen,
		FreezeReason: v.freezeReason,
		CreatedAt:    v.createdAt,
		CapCount:     v.capCount,
		AuditCount:   v.auditCount,
	}
}

func (c *CapNode) snapshot(v *Vault, nowUnix int64) CapSnapshot {
	remBucket := c.bucket.Remaining(nowUnix)
	return CapSnapshot{
		ID:              c.id,
		VaultID:         c.vaultID,
		ParentID:        c.parentID,
		Depth:           c.depth,
		Grantor:         c.grantor,
		Grantee:         c.grantee,
		Label:           c.label,
		Status:          effectiveCapStatus(v, c, nowUnix),
		MaxPerTx:        c.caveat.MaxPerTx,
		BucketCapacity:  c.caveat.BucketCapacity,
		BucketRemaining: remBucket,
		RefillPerSec:    c.caveat.RefillPerSec,
		TotalAllowance:  c.caveat.TotalAllowance,
		SpentTotal:      c.spentTotal,
		AllowanceLeft:   c.remainingAllowance(),
		TargetRealm:     c.caveat.TargetRealm,
		AllowedFuncs:    c.caveat.AllowedFuncs,
		ExpiresAtUnix:   c.caveat.ExpiresAtUnix,
		MaxDepth:        c.caveat.MaxDepth,
		TxCount:         c.txCount,
		CreatedAt:       c.createdAt,
		LastUsedAt:      c.lastUsedAt,
		RevokedAt:       c.revokedAt,
		RevokedBy:       c.revokedBy,
	}
}

func (ev *AuditEvent) snapshot() AuditSnapshot {
	return AuditSnapshot{
		ID:          ev.id,
		VaultID:     ev.vaultID,
		CapID:       ev.capID,
		Actor:       ev.actor,
		SourceRealm: ev.sourceRealm,
		Action:      ev.action,
		Outcome:     ev.outcome,
		Amount:      ev.amount,
		Detail:      ev.detail,
		Timestamp:   ev.timestamp,
		BlockHeight: ev.blockHeight,
	}
}

// collectChain returns [leaf, parent, ..., root] bounded by MaxDelegationDepth+2.
func collectChain(c *CapNode) []*CapNode {
	chainNodes := make([]*CapNode, 0, ocap.MaxDelegationDepth+1)
	curr := c
	for steps := 0; curr != nil && steps <= ocap.MaxDelegationDepth+2; steps++ {
		chainNodes = append(chainNodes, curr)
		if curr.parentID == 0 {
			break
		}
		curr = getCap(curr.parentID)
	}
	return chainNodes
}

// effectiveCapStatus computes a capability's live display status (read-only).
func effectiveCapStatus(v *Vault, c *CapNode, nowUnix int64) string {
	if c.status == StatusRevoked {
		return StatusRevoked
	}
	chainNodes := collectChain(c)
	for _, n := range chainNodes {
		if n.status == StatusRevoked {
			return StatusRevoked
		}
	}
	if v != nil && v.frozen {
		return StatusFrozen
	}
	for _, n := range chainNodes {
		if n.caveat.IsExpired(nowUnix) {
			return StatusExpired
		}
	}
	if c.remainingAllowance() == 0 {
		return StatusThrottled
	}
	rem := c.bucket.Remaining(nowUnix)
	if rem < c.caveat.MaxPerTx || rem == 0 {
		return StatusThrottled
	}
	return StatusActive
}

func validateText(s string, maxLen int, allowEmpty bool, fieldName string) string {
	trimmed := strings.TrimSpace(s)
	if !allowEmpty && trimmed == "" {
		panic("ward: " + fieldName + " cannot be empty")
	}
	if len(trimmed) > maxLen {
		panic("ward: " + fieldName + " exceeds max length")
	}
	return trimmed
}

func recordAudit(vaultID, capID uint64, actor address, sourceRealm, action, outcome string, amount int64, detail string, nowUnix, height int64) uint64 {
	nextAuditID++
	id := nextAuditID
	if len(detail) > maxReasonLen {
		detail = detail[:maxReasonLen]
	}
	ev := &AuditEvent{
		id:          id,
		vaultID:     vaultID,
		capID:       capID,
		actor:       actor,
		sourceRealm: sourceRealm,
		action:      action,
		outcome:     outcome,
		amount:      amount,
		detail:      detail,
		timestamp:   nowUnix,
		blockHeight: height,
	}
	audits.Set(keyU64(id), ev)
	if vaultID > 0 {
		vaultAudits.Set(pairKey(vaultID, id), id)
		if v := getVault(vaultID); v != nil {
			v.auditCount++
		}
	}
	return id
}
