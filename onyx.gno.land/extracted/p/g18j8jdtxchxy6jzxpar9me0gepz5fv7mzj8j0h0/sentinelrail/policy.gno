// Package sentinelrail provides pure, deterministic spending-rail policy
// evaluation, anomaly risk scoring, zero-dust multi-recipient splitting, and
// gnoweb Markdown/JSON formatting utilities for on-chain AI Agent treasuries.
package sentinelrail

import "errors"

const (
	// Denom is the native micro-unit of Gno.land.
	Denom = "ugnot"
	// MaxBps represents 100.00% in basis points.
	MaxBps int64 = 10000
)

// Decision enumerates deterministic policy engine verdicts.
type Decision string

const (
	DecisionAllowInstant              Decision = "ALLOW_INSTANT"
	DecisionRequireApproval           Decision = "REQUIRE_APPROVAL"
	DecisionRejectPaused              Decision = "REJECT_PAUSED"
	DecisionRejectInvalidAmount       Decision = "REJECT_INVALID_AMOUNT"
	DecisionRejectInsufficientBalance Decision = "REJECT_INSUFFICIENT_BALANCE"
	DecisionRejectPerTxCap            Decision = "REJECT_PER_TX_CAP"
	DecisionRejectEpochCap            Decision = "REJECT_EPOCH_CAP"
	DecisionRejectAllowlist           Decision = "REJECT_ALLOWLIST"
	DecisionRejectCooldown            Decision = "REJECT_COOLDOWN"
)

var (
	ErrInvalidPolicy = errors.New("sentinelrail: invalid policy bounds")
	ErrInvalidSplit  = errors.New("sentinelrail: split basis points must be positive and sum to 10000")
	ErrBadAmount     = errors.New("sentinelrail: amount must be positive")
)

// Policy defines deterministic spending guardrails for an AI Agent vault.
type Policy struct {
	// MaxPerTx is the absolute maximum ugnot allowed in a single spend request.
	MaxPerTx int64
	// EpochLimit is the maximum cumulative ugnot allowed within one EpochBlocks window.
	EpochLimit int64
	// EpochBlocks is the block length of each rolling spend window (>= 1).
	EpochBlocks int64
	// ApprovalThreshold is the ceiling for instant execution; spends above this
	// value (up to MaxPerTx) automatically escalate to owner co-sign approval.
	ApprovalThreshold int64
	// CooldownBlocks is the minimum block gap required between consecutive spends (>= 0).
	CooldownBlocks int64
	// StrictAllowlist restricts spends solely to owner-approved recipient addresses.
	StrictAllowlist bool
}

// ValidatePolicy ensures all guardrail invariants hold before saving on-chain.
func ValidatePolicy(p Policy) error {
	if p.MaxPerTx <= 0 || p.EpochLimit <= 0 || p.EpochBlocks <= 0 {
		return ErrInvalidPolicy
	}
	if p.MaxPerTx > p.EpochLimit {
		return ErrInvalidPolicy
	}
	if p.ApprovalThreshold < 0 || p.ApprovalThreshold > p.MaxPerTx {
		return ErrInvalidPolicy
	}
	if p.CooldownBlocks < 0 {
		return ErrInvalidPolicy
	}
	return nil
}

// EvalInput supplies live vault state to the pure policy engine.
type EvalInput struct {
	Paused           bool
	AvailableBalance int64
	Amount           int64
	CurrentHeight    int64
	EpochStartHeight int64
	EpochSpent       int64
	LastSpendHeight  int64
	RecipientAllowed bool
}

// EvalResult is the deterministic output returned by EvaluateSpend.
type EvalResult struct {
	Decision        Decision
	Reason          string
	RiskScore       int
	NextEpochStart  int64
	EpochSpentAfter int64
	UtilizationBps  int64
}

// EvaluateSpend checks every guardrail axis in strict precedence order and
// returns a deterministic verdict plus a 0-100 risk telemetry score.
func EvaluateSpend(p Policy, in EvalInput) EvalResult {
	epochStart := in.EpochStartHeight
	epochSpent := in.EpochSpent
	if epochStart <= 0 || (p.EpochBlocks > 0 && in.CurrentHeight >= epochStart+p.EpochBlocks) {
		epochStart = in.CurrentHeight
		epochSpent = 0
	}

	res := EvalResult{
		NextEpochStart:  epochStart,
		EpochSpentAfter: epochSpent,
	}

	if in.Paused {
		res.Decision = DecisionRejectPaused
		res.Reason = "vault circuit breaker is frozen by owner"
		res.RiskScore = 100
		return res
	}
	if in.Amount <= 0 {
		res.Decision = DecisionRejectInvalidAmount
		res.Reason = "spend amount must be greater than zero"
		res.RiskScore = 100
		return res
	}
	if in.Amount > in.AvailableBalance {
		res.Decision = DecisionRejectInsufficientBalance
		res.Reason = "amount exceeds unreserved vault balance"
		res.RiskScore = 95
		return res
	}
	if p.StrictAllowlist && !in.RecipientAllowed {
		res.Decision = DecisionRejectAllowlist
		res.Reason = "recipient is not on the owner allowlist"
		res.RiskScore = 95
		return res
	}
	if in.Amount > p.MaxPerTx {
		res.Decision = DecisionRejectPerTxCap
		res.Reason = "amount exceeds single-transaction cap"
		res.RiskScore = 95
		return res
	}
	if p.CooldownBlocks > 0 && in.LastSpendHeight > 0 && (in.CurrentHeight-in.LastSpendHeight) < p.CooldownBlocks {
		res.Decision = DecisionRejectCooldown
		res.Reason = "spend cooldown window has not elapsed"
		res.RiskScore = 85
		return res
	}
	if epochSpent+in.Amount > p.EpochLimit {
		res.Decision = DecisionRejectEpochCap
		res.Reason = "amount exceeds remaining rolling-epoch budget"
		res.RiskScore = 90
		return res
	}

	after := epochSpent + in.Amount
	res.EpochSpentAfter = after
	res.UtilizationBps = (after * MaxBps) / p.EpochLimit
	res.RiskScore = ComputeRiskScore(p, in.Amount, after, in.RecipientAllowed)

	if in.Amount > p.ApprovalThreshold {
		res.Decision = DecisionRequireApproval
		res.Reason = "amount exceeds instant threshold; escalated to owner co-sign queue"
		return res
	}

	res.Decision = DecisionAllowInstant
	res.Reason = "cleared all guardrails for instant execution"
	return res
}

// ComputeRiskScore returns a deterministic 0-100 risk telemetry index based on
// single-tx concentration, rolling epoch utilization, escalation tier, and recipient trust.
func ComputeRiskScore(p Policy, amount, epochSpentAfter int64, recipientAllowed bool) int {
	score := 0
	if p.MaxPerTx > 0 {
		txPct := int((amount * 35) / p.MaxPerTx)
		if txPct > 35 {
			txPct = 35
		}
		score += txPct
	}
	if p.EpochLimit > 0 {
		epochPct := int((epochSpentAfter * 35) / p.EpochLimit)
		if epochPct > 35 {
			epochPct = 35
		}
		score += epochPct
	}
	if amount > p.ApprovalThreshold {
		score += 15
	}
	if !recipientAllowed {
		score += 15
	}
	if score > 100 {
		score = 100
	}
	if score < 0 {
		score = 0
	}
	return score
}

// SplitAmount splits total ugnot across recipients according to basis points
// summing to 10,000. Any integer-division remainder is deterministically given
// to index 0 so sum(shares) == total always holds with zero trapped dust.
func SplitAmount(total int64, bps []int64) ([]int64, error) {
	if total <= 0 {
		return nil, ErrBadAmount
	}
	if len(bps) == 0 {
		return nil, ErrInvalidSplit
	}
	var sumBps int64
	for _, b := range bps {
		if b <= 0 {
			return nil, ErrInvalidSplit
		}
		sumBps += b
	}
	if sumBps != MaxBps {
		return nil, ErrInvalidSplit
	}

	shares := make([]int64, len(bps))
	var distributed int64
	for i, b := range bps {
		s := (total * b) / MaxBps
		shares[i] = s
		distributed += s
	}
	remainder := total - distributed
	shares[0] += remainder
	return shares, nil
}
