package quorumvault

import (
	"strconv"
	"strings"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/policymath"
	"gno.land/p/nt/avl/v0"
)

const (
	StatusPending  = "Pending"
	StatusQueued   = "Queued"
	StatusReady    = "Ready"
	StatusExecuted = "Executed"
	StatusCanceled = "Canceled"
)

// Vault represents an isolated M-of-N treasury vault with value-scaled timelock
// bounds, a weighted two-bucket rolling epoch spending cap, and an optional
// guardian emergency circuit breaker.
type Vault struct {
	ID                  uint64
	Name                string
	Creator             address
	Signers             []address
	Threshold           int
	Guardian            address
	EpochCapUgnot       int64
	EpochDurationSec    int64
	MinDelaySec         int64
	MaxDelaySec         int64
	BalanceUgnot        int64
	TotalDepositedUgnot int64
	TotalExecutedUgnot  int64
	Epoch               policymath.EpochState
	Paused              bool
	PauseReason         string
	PausedAt            int64
	CreatedAt           int64
	ProposalCount       uint64
	ExecutedCount       uint64
	UnpauseApprovals    avl.Tree // string(signer) -> int64(unix)
}

// Proposal represents a treasury transfer awaiting M-of-N quorum, value-scaled
// timelock maturation, and rolling epoch cap clearance.
type Proposal struct {
	ID               uint64
	VaultID          uint64
	Proposer         address
	To               address
	AmountUgnot      int64
	Memo             string
	RequiredDelaySec int64
	CreatedAt        int64
	QuorumReachedAt  int64
	EarliestExecUnix int64
	ExecutedAt       int64
	CanceledAt       int64
	CanceledBy       address
	Status           string
	Approvals        avl.Tree // string(signer) -> int64(unix)
	ApprovalCount    int
}

// IsSigner returns true iff addr is a member of the vault's canonical signer set.
func (v *Vault) IsSigner(addr address) bool {
	for _, s := range v.Signers {
		if s == addr {
			return true
		}
	}
	return false
}

// EffectiveStatus returns "Ready" when a queued proposal's timelock has elapsed
// and its parent vault is not paused; otherwise returns the stored status.
func (p *Proposal) EffectiveStatus(v *Vault, now int64) string {
	if p.Status == StatusQueued && !v.Paused && p.EarliestExecUnix > 0 && now >= p.EarliestExecUnix {
		return StatusReady
	}
	return p.Status
}

// SecondsUntilExec returns remaining timelock seconds for a queued proposal, or 0.
func (p *Proposal) SecondsUntilExec(now int64) int64 {
	if p.Status != StatusQueued || p.EarliestExecUnix <= 0 || now >= p.EarliestExecUnix {
		return 0
	}
	return p.EarliestExecUnix - now
}

// ApproverList returns all current approver addresses in deterministic sorted order.
func (p *Proposal) ApproverList() []string {
	out := make([]string, 0, p.ApprovalCount)
	p.Approvals.Iterate("", "", func(key string, _ any) bool {
		out = append(out, key)
		return false
	})
	return out
}

// ToJSON serializes live vault metrics and policy parameters at `now`.
func (v *Vault) ToJSON(now int64) string {
	effSpent, advEpoch := policymath.EffectiveEpochSpent(v.Epoch, v.EpochDurationSec, now)
	remCap := policymath.RemainingEpochCap(v.Epoch, v.EpochCapUgnot, v.EpochDurationSec, now)
	utilBps := policymath.UtilizationBps(effSpent, v.EpochCapUgnot)

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(v.ID, 10))
	sb.WriteString(`,"name":`)
	writeJSONString(&sb, v.Name)
	sb.WriteString(`,"creator":`)
	writeJSONString(&sb, string(v.Creator))
	sb.WriteString(`,"signers":[`)
	for i, s := range v.Signers {
		if i > 0 {
			sb.WriteByte(',')
		}
		writeJSONString(&sb, string(s))
	}
	sb.WriteString(`],"threshold":`)
	sb.WriteString(strconv.Itoa(v.Threshold))
	sb.WriteString(`,"guardian":`)
	writeJSONString(&sb, string(v.Guardian))
	sb.WriteString(`,"epochCapUgnot":`)
	sb.WriteString(strconv.FormatInt(v.EpochCapUgnot, 10))
	sb.WriteString(`,"epochDurationSec":`)
	sb.WriteString(strconv.FormatInt(v.EpochDurationSec, 10))
	sb.WriteString(`,"minDelaySec":`)
	sb.WriteString(strconv.FormatInt(v.MinDelaySec, 10))
	sb.WriteString(`,"maxDelaySec":`)
	sb.WriteString(strconv.FormatInt(v.MaxDelaySec, 10))
	sb.WriteString(`,"balanceUgnot":`)
	sb.WriteString(strconv.FormatInt(v.BalanceUgnot, 10))
	sb.WriteString(`,"totalDepositedUgnot":`)
	sb.WriteString(strconv.FormatInt(v.TotalDepositedUgnot, 10))
	sb.WriteString(`,"totalExecutedUgnot":`)
	sb.WriteString(strconv.FormatInt(v.TotalExecutedUgnot, 10))
	sb.WriteString(`,"epochWindowStart":`)
	sb.WriteString(strconv.FormatInt(advEpoch.WindowStart, 10))
	sb.WriteString(`,"epochCurrentSpentUgnot":`)
	sb.WriteString(strconv.FormatInt(advEpoch.CurrentSpent, 10))
	sb.WriteString(`,"epochPrevSpentUgnot":`)
	sb.WriteString(strconv.FormatInt(advEpoch.PrevSpent, 10))
	sb.WriteString(`,"epochEffectiveSpentUgnot":`)
	sb.WriteString(strconv.FormatInt(effSpent, 10))
	sb.WriteString(`,"epochRemainingUgnot":`)
	sb.WriteString(strconv.FormatInt(remCap, 10))
	sb.WriteString(`,"epochUtilizationBps":`)
	sb.WriteString(strconv.FormatInt(utilBps, 10))
	sb.WriteString(`,"paused":`)
	sb.WriteString(strconv.FormatBool(v.Paused))
	sb.WriteString(`,"pauseReason":`)
	writeJSONString(&sb, v.PauseReason)
	sb.WriteString(`,"pausedAt":`)
	sb.WriteString(strconv.FormatInt(v.PausedAt, 10))
	sb.WriteString(`,"unpauseVotes":`)
	sb.WriteString(strconv.Itoa(v.UnpauseApprovals.Size()))
	sb.WriteString(`,"createdAt":`)
	sb.WriteString(strconv.FormatInt(v.CreatedAt, 10))
	sb.WriteString(`,"proposalCount":`)
	sb.WriteString(strconv.FormatUint(v.ProposalCount, 10))
	sb.WriteString(`,"executedCount":`)
	sb.WriteString(strconv.FormatUint(v.ExecutedCount, 10))
	sb.WriteByte('}')
	return sb.String()
}

// ToJSON serializes live proposal state, approvals, and timelock countdown at `now`.
func (p *Proposal) ToJSON(v *Vault, now int64) string {
	effStatus := p.EffectiveStatus(v, now)
	remSec := p.SecondsUntilExec(now)
	approvers := p.ApproverList()

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(p.ID, 10))
	sb.WriteString(`,"vaultId":`)
	sb.WriteString(strconv.FormatUint(p.VaultID, 10))
	sb.WriteString(`,"proposer":`)
	writeJSONString(&sb, string(p.Proposer))
	sb.WriteString(`,"to":`)
	writeJSONString(&sb, string(p.To))
	sb.WriteString(`,"amountUgnot":`)
	sb.WriteString(strconv.FormatInt(p.AmountUgnot, 10))
	sb.WriteString(`,"memo":`)
	writeJSONString(&sb, p.Memo)
	sb.WriteString(`,"requiredDelaySec":`)
	sb.WriteString(strconv.FormatInt(p.RequiredDelaySec, 10))
	sb.WriteString(`,"createdAt":`)
	sb.WriteString(strconv.FormatInt(p.CreatedAt, 10))
	sb.WriteString(`,"quorumReachedAt":`)
	sb.WriteString(strconv.FormatInt(p.QuorumReachedAt, 10))
	sb.WriteString(`,"earliestExecUnix":`)
	sb.WriteString(strconv.FormatInt(p.EarliestExecUnix, 10))
	sb.WriteString(`,"secondsUntilExec":`)
	sb.WriteString(strconv.FormatInt(remSec, 10))
	sb.WriteString(`,"executedAt":`)
	sb.WriteString(strconv.FormatInt(p.ExecutedAt, 10))
	sb.WriteString(`,"canceledAt":`)
	sb.WriteString(strconv.FormatInt(p.CanceledAt, 10))
	sb.WriteString(`,"canceledBy":`)
	writeJSONString(&sb, string(p.CanceledBy))
	sb.WriteString(`,"status":`)
	writeJSONString(&sb, p.Status)
	sb.WriteString(`,"effectiveStatus":`)
	writeJSONString(&sb, effStatus)
	sb.WriteString(`,"approvalCount":`)
	sb.WriteString(strconv.Itoa(p.ApprovalCount))
	sb.WriteString(`,"threshold":`)
	sb.WriteString(strconv.Itoa(v.Threshold))
	sb.WriteString(`,"approvers":[`)
	for i, a := range approvers {
		if i > 0 {
			sb.WriteByte(',')
		}
		writeJSONString(&sb, a)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func writeJSONString(sb *strings.Builder, s string) {
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
}
