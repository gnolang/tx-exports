package bastion

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// OperationStatus tracks the lifecycle of a timelocked governance operation.
type OperationStatus uint8

const (
	OpPending OperationStatus = iota
	OpExecuted
	OpCancelled
)

// String returns a human-readable status label.
func (s OperationStatus) String() string {
	switch s {
	case OpPending:
		return "PENDING"
	case OpExecuted:
		return "EXECUTED"
	case OpCancelled:
		return "CANCELLED"
	default:
		return "UNKNOWN"
	}
}

// Operation represents a queued, timelocked, M-of-N multisig governance action.
type Operation struct {
	ID           uint64
	Target       string
	Action       string
	Payload      string
	Proposer     address
	CreatedAt    int64
	ReadyAt      int64
	ExpiresAt    int64
	Threshold    int
	Status       OperationStatus
	ExecutedBy   address
	ExecutedAt   int64
	CancelReason string
	approvals    *avl.Tree // address.String() -> int64 (approvedAt unix)
}

// ApprovalCount returns the number of unique approvals collected for this operation.
func (op *Operation) ApprovalCount() int {
	if op == nil || op.approvals == nil {
		return 0
	}
	return op.approvals.Size()
}

// HasApproved reports whether `addr` has approved this operation.
func (op *Operation) HasApproved(addr address) bool {
	if op == nil || op.approvals == nil || !addr.IsValid() {
		return false
	}
	return op.approvals.Has(addr.String())
}

// Approvers returns all addresses that have approved this operation.
func (op *Operation) Approvers() []address {
	if op == nil || op.approvals == nil {
		return nil
	}
	out := make([]address, 0, op.approvals.Size())
	op.approvals.Iterate("", "", func(key string, _ any) bool {
		out = append(out, address(key))
		return false
	})
	return out
}

// IsReady reports whether the operation is pending, has met its approval threshold,
// and is within its [ReadyAt, ExpiresAt] execution window at nowUnix.
func (op *Operation) IsReady(nowUnix int64) bool {
	if op == nil || op.Status != OpPending {
		return false
	}
	if op.ApprovalCount() < op.Threshold {
		return false
	}
	return nowUnix >= op.ReadyAt && nowUnix <= op.ExpiresAt
}

// SetTimelockConfig updates the minimum delay, execution grace period, and M-of-N
// approval threshold for new operations. Requires RoleAdmin.
func (g *Guard) SetTimelockConfig(_ int, rlm realm, minDelaySec, gracePeriodSec int64, threshold int) error {
	if g == nil {
		return ErrNilGuard
	}
	if minDelaySec < 0 {
		return ErrInvalidDelay
	}
	if gracePeriodSec <= 0 {
		return ErrInvalidGracePeriod
	}
	if threshold < 1 {
		return ErrInvalidThreshold
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.checkRoleFrame(cf, RoleAdmin); err != nil {
		return err
	}
	g.minDelaySec = minDelaySec
	g.gracePeriodSec = gracePeriodSec
	g.threshold = threshold
	chain.Emit(
		EventTimelockConfigured,
		"min_delay_sec", strconv.FormatInt(minDelaySec, 10),
		"grace_period_sec", strconv.FormatInt(gracePeriodSec, 10),
		"threshold", strconv.Itoa(threshold),
		"by", cf.addr.String(),
	)
	return nil
}

// TimelockConfig returns (minDelaySec, gracePeriodSec, threshold).
func (g *Guard) TimelockConfig() (int64, int64, int) {
	if g == nil {
		return 0, 0, 0
	}
	return g.minDelaySec, g.gracePeriodSec, g.threshold
}

// isProposerOrAdmin checks if cf holds RoleProposer or RoleAdmin.
func (g *Guard) isProposerOrAdmin(cf callerFrame) error {
	if err := g.checkRoleFrame(cf, RoleProposer); err == nil {
		return nil
	}
	return g.checkRoleFrame(cf, RoleAdmin)
}

// isExecutorOrAdmin checks if cf holds RoleExecutor or RoleAdmin.
func (g *Guard) isExecutorOrAdmin(cf callerFrame) error {
	if err := g.checkRoleFrame(cf, RoleExecutor); err == nil {
		return nil
	}
	return g.checkRoleFrame(cf, RoleAdmin)
}

// Propose queues a new timelocked operation. The proposer's address automatically
// counts as the first approval (1 of M).
func (g *Guard) Propose(_ int, rlm realm, target, action, payload string, delaySec int64) (uint64, error) {
	if g == nil {
		return 0, ErrNilGuard
	}
	if target == "" || action == "" {
		return 0, ErrInvalidOperation
	}
	if err := g.CheckNotPaused("timelock"); err != nil {
		return 0, err
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return 0, err
	}
	if err := g.isProposerOrAdmin(cf); err != nil {
		return 0, err
	}
	if delaySec < g.minDelaySec {
		return 0, ErrInvalidDelay
	}

	now := time.Now().Unix()
	id := uint64(g.opSeq.Next())
	approvals := avl.NewTree()
	approvals.Set(cf.addr.String(), now)

	op := &Operation{
		ID:        id,
		Target:    target,
		Action:    action,
		Payload:   payload,
		Proposer:  cf.addr,
		CreatedAt: now,
		ReadyAt:   now + delaySec,
		ExpiresAt: now + delaySec + g.gracePeriodSec,
		Threshold: g.threshold,
		Status:    OpPending,
		approvals: approvals,
	}
	g.operations.Set(seqid.ID(id).String(), op)

	chain.Emit(
		EventOperationProposed,
		"id", strconv.FormatUint(id, 10),
		"target", target,
		"action", action,
		"proposer", cf.addr.String(),
		"ready_at", strconv.FormatInt(op.ReadyAt, 10),
		"threshold", strconv.Itoa(op.Threshold),
	)
	return id, nil
}

// Approve records an additional approval on a pending operation.
// Callable by RoleProposer or RoleAdmin.
func (g *Guard) Approve(_ int, rlm realm, opID uint64) error {
	if g == nil {
		return ErrNilGuard
	}
	if err := g.CheckNotPaused("timelock"); err != nil {
		return err
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.isProposerOrAdmin(cf); err != nil {
		return err
	}
	op, ok := g.GetOperation(opID)
	if !ok {
		return ErrOperationNotFound
	}
	if op.Status != OpPending {
		return ErrOperationNotPending
	}
	if op.HasApproved(cf.addr) {
		return ErrAlreadyApproved
	}
	now := time.Now().Unix()
	if now > op.ExpiresAt {
		return ErrOperationExpired
	}
	op.approvals.Set(cf.addr.String(), now)

	chain.Emit(
		EventOperationApproved,
		"id", strconv.FormatUint(opID, 10),
		"approver", cf.addr.String(),
		"approvals", strconv.Itoa(op.ApprovalCount()),
		"threshold", strconv.Itoa(op.Threshold),
	)
	return nil
}

// Cancel permanently cancels a pending operation.
// Callable by RoleGuardian, RoleAdmin, or the original Proposer.
func (g *Guard) Cancel(_ int, rlm realm, opID uint64, reason string) error {
	if g == nil {
		return ErrNilGuard
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	op, ok := g.GetOperation(opID)
	if !ok {
		return ErrOperationNotFound
	}
	if op.Status != OpPending {
		return ErrOperationNotPending
	}
	if cf.addr != op.Proposer {
		if err := g.isGuardianOrAdmin(cf); err != nil {
			return err
		}
	}
	op.Status = OpCancelled
	op.CancelReason = reason

	chain.Emit(
		EventOperationCancelled,
		"id", strconv.FormatUint(opID, 10),
		"by", cf.addr.String(),
		"reason", reason,
	)
	return nil
}

// MarkExecuted verifies that operation `opID` has satisfied its timelock delay,
// grace period, M-of-N approval threshold, executor role/policy, and circuit breaker,
// transitions it to OpExecuted, and returns the Operation so the calling realm
// can dispatch the concrete state change.
func (g *Guard) MarkExecuted(_ int, rlm realm, opID uint64) (*Operation, error) {
	if g == nil {
		return nil, ErrNilGuard
	}
	if err := g.CheckNotPaused("timelock"); err != nil {
		return nil, err
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return nil, err
	}
	if err := g.isExecutorOrAdmin(cf); err != nil {
		return nil, err
	}
	op, ok := g.GetOperation(opID)
	if !ok {
		return nil, ErrOperationNotFound
	}
	if op.Status != OpPending {
		return nil, ErrOperationNotPending
	}
	if op.ApprovalCount() < op.Threshold {
		return nil, ErrInsufficientApprovals
	}
	now := time.Now().Unix()
	if now < op.ReadyAt {
		return nil, ErrOperationNotReady
	}
	if now > op.ExpiresAt {
		return nil, ErrOperationExpired
	}

	op.Status = OpExecuted
	op.ExecutedBy = cf.addr
	op.ExecutedAt = now

	chain.Emit(
		EventOperationExecuted,
		"id", strconv.FormatUint(opID, 10),
		"target", op.Target,
		"action", op.Action,
		"executor", cf.addr.String(),
	)
	return op, nil
}

// GetOperation retrieves an operation by ID.
func (g *Guard) GetOperation(opID uint64) (*Operation, bool) {
	if g == nil || opID == 0 {
		return nil, false
	}
	v := g.operations.Get(seqid.ID(opID).String())
	if v == nil {
		return nil, false
	}
	return v.(*Operation), true
}

// OperationCount returns the total number of queued operations.
func (g *Guard) OperationCount() int {
	if g == nil {
		return 0
	}
	return g.operations.Size()
}

// ListOperations returns up to `limit` operations in reverse-chronological order
// (newest first). If limit <= 0, returns all operations.
func (g *Guard) ListOperations(limit int) []*Operation {
	if g == nil {
		return nil
	}
	out := make([]*Operation, 0)
	g.operations.ReverseIterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Operation))
		if limit > 0 && len(out) >= limit {
			return true
		}
		return false
	})
	return out
}
