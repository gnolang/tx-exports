// Package sentinelrail implements a policy-enforced on-chain ugnot custody realm
// for autonomous AI agents. Owners fund isolated vaults with strict per-tx caps,
// rolling-epoch budgets, cooldown windows, recipient allowlists, two-tier human
// co-sign escalation, zero-dust multi-recipient splits, and a 1-click kill switch.
package sentinelrail

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	sr "gno.land/p/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail"
)

type ProposalStatus string

const (
	StatusExecutedInstant ProposalStatus = "EXECUTED_INSTANT"
	StatusPendingApproval ProposalStatus = "PENDING_APPROVAL"
	StatusApproved        ProposalStatus = "APPROVED"
	StatusVetoed          ProposalStatus = "VETOED"
)

var (
	ErrUserCallOnly       = errors.New("sentinelrail: direct user call required")
	ErrEmptyName          = errors.New("sentinelrail: vault name is empty")
	ErrInvalidAddress     = errors.New("sentinelrail: invalid address")
	ErrVaultNotFound      = errors.New("sentinelrail: vault not found")
	ErrProposalNotFound   = errors.New("sentinelrail: proposal not found")
	ErrNotOwner           = errors.New("sentinelrail: caller is not vault owner")
	ErrNotAuthorized      = errors.New("sentinelrail: caller is neither vault agent nor owner")
	ErrNoUgnotSent        = errors.New("sentinelrail: attach positive ugnot coins")
	ErrInvalidDenom       = errors.New("sentinelrail: only ugnot coin denomination is accepted")
	ErrInsufficientFunds  = errors.New("sentinelrail: insufficient unreserved vault balance")
	ErrProposalNotPending = errors.New("sentinelrail: proposal is not pending approval")
	ErrVaultBankerShort   = errors.New("sentinelrail: realm banker balance shortfall")
	ErrSplitMismatch      = errors.New("sentinelrail: recipients and basis points length mismatch")
)

// Vault holds escrowed ugnot and deterministic spending guardrails for one AI agent.
type Vault struct {
	ID              uint64
	Name            string
	Owner           address
	Agent           address
	Policy          sr.Policy
	Paused          bool
	FreezeReason    string
	Balance         int64 // Total ugnot credited to this vault
	Reserved        int64 // ugnot locked in PENDING_APPROVAL proposals
	TotalDeposited  int64
	TotalReleased   int64
	EpochStart      int64
	EpochSpent      int64
	LastSpendHeight int64
	ExecutedCount   int
	EscalatedCount  int
	VetoedCount     int
	CreatedHeight   int64
	Allowlist       *avl.Tree // address string -> bool
}

// Available returns unreserved ugnot currently spendable or withdrawable.
func (v *Vault) Available() int64 {
	if v.Balance <= v.Reserved {
		return 0
	}
	return v.Balance - v.Reserved
}

// IsAllowed checks whether recipient is present on the vault allowlist.
func (v *Vault) IsAllowed(recipient address) bool {
	if v.Allowlist == nil {
		return false
	}
	return v.Allowlist.Has(string(recipient))
}

// Proposal records an executed, pending, approved, or vetoed agent spend request.
type Proposal struct {
	ID            uint64
	VaultID       uint64
	Requester     address
	Recipients    []address
	Shares        []int64
	TotalAmount   int64
	Memo          string
	Status        ProposalStatus
	RiskScore     int
	Reason        string
	CreatedHeight int64
	ResolvedAt    int64
}

var (
	vaultSeq    seqid.ID
	proposalSeq seqid.ID
	vaults      = avl.NewTree() // seqid.String() -> *Vault
	proposals   = avl.NewTree() // seqid.String() -> *Proposal

	totalEscrowed      int64
	totalClearedVolume int64
	totalPendingCount  int
	totalExecutedCount int
)

func requireUserCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	return cur.Previous().Address()
}

func readAttachedUGNOT() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if len(sent) != 1 || sent[0].Denom != sr.Denom || sent[0].Amount <= 0 {
		panic(ErrInvalidDenom)
	}
	return sent[0].Amount
}

func mustVault(id uint64) *Vault {
	val := vaults.Get(seqid.ID(id).String())
	if val == nil {
		panic(ErrVaultNotFound)
	}
	return val.(*Vault)
}

func mustProposal(id uint64) *Proposal {
	val := proposals.Get(seqid.ID(id).String())
	if val == nil {
		panic(ErrProposalNotFound)
	}
	return val.(*Proposal)
}

// CreateVault creates a new AI Agent treasury vault with deterministic guardrails
// and optionally credits attached ugnot in the same transaction.
func CreateVault(
	cur realm,
	name string,
	agent address,
	maxPerTx int64,
	epochLimit int64,
	epochBlocks int64,
	approvalThreshold int64,
	cooldownBlocks int64,
	strictAllowlist bool,
) uint64 {
	owner := requireUserCall(cur)
	name = strings.TrimSpace(name)
	if name == "" {
		panic(ErrEmptyName)
	}
	if !agent.IsValid() {
		panic(ErrInvalidAddress)
	}

	policy := sr.Policy{
		MaxPerTx:          maxPerTx,
		EpochLimit:        epochLimit,
		EpochBlocks:       epochBlocks,
		ApprovalThreshold: approvalThreshold,
		CooldownBlocks:    cooldownBlocks,
		StrictAllowlist:   strictAllowlist,
	}
	if err := sr.ValidatePolicy(policy); err != nil {
		panic(err)
	}

	attached := readAttachedUGNOT()
	height := runtime.ChainHeight()
	id := vaultSeq.Next()

	v := &Vault{
		ID:             uint64(id),
		Name:           name,
		Owner:          owner,
		Agent:          agent,
		Policy:         policy,
		Balance:        attached,
		TotalDeposited: attached,
		EpochStart:     height,
		CreatedHeight:  height,
		Allowlist:      avl.NewTree(),
	}
	vaults.Set(id.String(), v)
	totalEscrowed += attached

	chain.Emit(
		"VaultCreated",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"owner", string(owner),
		"agent", string(agent),
		"funded_ugnot", strconv.FormatInt(attached, 10),
	)
	return v.ID
}

// FundVault deposits attached ugnot into an existing vault's escrow balance.
func FundVault(cur realm, vaultID uint64) int64 {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	attached := readAttachedUGNOT()
	if attached <= 0 {
		panic(ErrNoUgnotSent)
	}

	v.Balance += attached
	v.TotalDeposited += attached
	totalEscrowed += attached

	chain.Emit(
		"VaultFunded",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"funder", string(caller),
		"amount_ugnot", strconv.FormatInt(attached, 10),
		"new_balance", strconv.FormatInt(v.Balance, 10),
	)
	return v.Balance
}

// SetAllowlist adds or removes a recipient address on the vault allowlist (Owner only).
func SetAllowlist(cur realm, vaultID uint64, recipient address, allowed bool) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	if !recipient.IsValid() {
		panic(ErrInvalidAddress)
	}
	if allowed {
		v.Allowlist.Set(string(recipient), true)
	} else {
		v.Allowlist.Remove(string(recipient))
	}

	chain.Emit(
		"AllowlistUpdated",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"recipient", string(recipient),
		"allowed", strconv.FormatBool(allowed),
	)
}

// UpdatePolicy updates guardrail bounds on an existing vault (Owner only).
func UpdatePolicy(
	cur realm,
	vaultID uint64,
	maxPerTx int64,
	epochLimit int64,
	epochBlocks int64,
	approvalThreshold int64,
	cooldownBlocks int64,
	strictAllowlist bool,
) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	policy := sr.Policy{
		MaxPerTx:          maxPerTx,
		EpochLimit:        epochLimit,
		EpochBlocks:       epochBlocks,
		ApprovalThreshold: approvalThreshold,
		CooldownBlocks:    cooldownBlocks,
		StrictAllowlist:   strictAllowlist,
	}
	if err := sr.ValidatePolicy(policy); err != nil {
		panic(err)
	}
	v.Policy = policy

	chain.Emit(
		"PolicyUpdated",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"max_per_tx", strconv.FormatInt(maxPerTx, 10),
		"epoch_limit", strconv.FormatInt(epochLimit, 10),
		"approval_threshold", strconv.FormatInt(approvalThreshold, 10),
	)
}

// FreezeVault immediately engages the emergency circuit breaker (Owner only).
func FreezeVault(cur realm, vaultID uint64, reason string) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	v.Paused = true
	v.FreezeReason = strings.TrimSpace(reason)

	chain.Emit(
		"VaultFrozen",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"reason", v.FreezeReason,
	)
}

// UnfreezeVault re-enables policy-gated agent spending (Owner only).
func UnfreezeVault(cur realm, vaultID uint64) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	v.Paused = false
	v.FreezeReason = ""

	chain.Emit("VaultUnfrozen", "vault_id", strconv.FormatUint(v.ID, 10))
}

// RequestSpend executes an agent spend if under ApprovalThreshold, escalates it to
// owner co-sign approval if between ApprovalThreshold and MaxPerTx, or panics on
// any guardrail violation.
func RequestSpend(cur realm, vaultID uint64, recipient address, amount int64, memo string) uint64 {
	if !recipient.IsValid() {
		panic(ErrInvalidAddress)
	}
	return requestMultiSpend(cur, vaultID, []address{recipient}, []int64{sr.MaxBps}, amount, memo)
}

// RequestSplitSpend atomically splits a single policy-gated payout across multiple
// comma-separated recipients using basis points summing to 10,000 (zero trapped dust).
func RequestSplitSpend(cur realm, vaultID uint64, recipientsCSV string, bpsCSV string, totalAmount int64, memo string) uint64 {
	rawRecips := strings.Split(recipientsCSV, ",")
	rawBps := strings.Split(bpsCSV, ",")
	if len(rawRecips) == 0 || len(rawRecips) != len(rawBps) {
		panic(ErrSplitMismatch)
	}

	recips := make([]address, len(rawRecips))
	bps := make([]int64, len(rawBps))
	for i := range rawRecips {
		a := address(strings.TrimSpace(rawRecips[i]))
		if !a.IsValid() {
			panic(ErrInvalidAddress)
		}
		b, err := strconv.ParseInt(strings.TrimSpace(rawBps[i]), 10, 64)
		if err != nil {
			panic(sr.ErrInvalidSplit)
		}
		recips[i] = a
		bps[i] = b
	}
	return requestMultiSpend(cur, vaultID, recips, bps, totalAmount, memo)
}

func requestMultiSpend(cur realm, vaultID uint64, recipients []address, bps []int64, totalAmount int64, memo string) uint64 {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Agent && caller != v.Owner {
		panic(ErrNotAuthorized)
	}

	shares, err := sr.SplitAmount(totalAmount, bps)
	if err != nil {
		panic(err)
	}

	allAllowed := true
	for _, r := range recipients {
		if !v.IsAllowed(r) {
			allAllowed = false
			break
		}
	}

	height := runtime.ChainHeight()
	eval := sr.EvaluateSpend(v.Policy, sr.EvalInput{
		Paused:           v.Paused,
		AvailableBalance: v.Available(),
		Amount:           totalAmount,
		CurrentHeight:    height,
		EpochStartHeight: v.EpochStart,
		EpochSpent:       v.EpochSpent,
		LastSpendHeight:  v.LastSpendHeight,
		RecipientAllowed: allAllowed,
	})

	if eval.Decision != sr.DecisionAllowInstant && eval.Decision != sr.DecisionRequireApproval {
		panic("sentinelrail: " + string(eval.Decision) + ": " + eval.Reason)
	}

	// Commit updated epoch tracking and cooldown timestamp.
	v.EpochStart = eval.NextEpochStart
	v.EpochSpent = eval.EpochSpentAfter
	v.LastSpendHeight = height

	pid := proposalSeq.Next()
	prop := &Proposal{
		ID:            uint64(pid),
		VaultID:       v.ID,
		Requester:     caller,
		Recipients:    recipients,
		Shares:        shares,
		TotalAmount:   totalAmount,
		Memo:          strings.TrimSpace(memo),
		RiskScore:     eval.RiskScore,
		Reason:        eval.Reason,
		CreatedHeight: height,
	}

	if eval.Decision == sr.DecisionAllowInstant {
		disburseCoins(cur, v, recipients, shares, totalAmount)
		prop.Status = StatusExecutedInstant
		prop.ResolvedAt = height
		v.ExecutedCount++
		totalExecutedCount++
		proposals.Set(pid.String(), prop)

		chain.Emit(
			"SpendExecuted",
			"proposal_id", strconv.FormatUint(prop.ID, 10),
			"vault_id", strconv.FormatUint(v.ID, 10),
			"amount_ugnot", strconv.FormatInt(totalAmount, 10),
			"risk_score", strconv.Itoa(eval.RiskScore),
		)
		return prop.ID
	}

	// Escalate high-value spend and reserve funds so they cannot be double-spent.
	v.Reserved += totalAmount
	v.EscalatedCount++
	totalPendingCount++
	prop.Status = StatusPendingApproval
	proposals.Set(pid.String(), prop)

	chain.Emit(
		"SpendEscalated",
		"proposal_id", strconv.FormatUint(prop.ID, 10),
		"vault_id", strconv.FormatUint(v.ID, 10),
		"amount_ugnot", strconv.FormatInt(totalAmount, 10),
		"risk_score", strconv.Itoa(eval.RiskScore),
	)
	return prop.ID
}

// ApproveSpend co-signs a pending escalated proposal and releases reserved ugnot (Owner only).
func ApproveSpend(cur realm, proposalID uint64) {
	caller := requireUserCall(cur)
	prop := mustProposal(proposalID)
	v := mustVault(prop.VaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	if prop.Status != StatusPendingApproval {
		panic(ErrProposalNotPending)
	}
	if v.Paused {
		panic("sentinelrail: " + string(sr.DecisionRejectPaused) + ": unfreeze vault before approving")
	}

	v.Reserved -= prop.TotalAmount
	disburseCoins(cur, v, prop.Recipients, prop.Shares, prop.TotalAmount)

	prop.Status = StatusApproved
	prop.ResolvedAt = runtime.ChainHeight()
	v.ExecutedCount++
	totalPendingCount--
	totalExecutedCount++

	chain.Emit(
		"SpendApproved",
		"proposal_id", strconv.FormatUint(prop.ID, 10),
		"vault_id", strconv.FormatUint(v.ID, 10),
		"amount_ugnot", strconv.FormatInt(prop.TotalAmount, 10),
	)
}

// VetoSpend rejects a pending escalated proposal and unlocks reserved ugnot (Owner only).
func VetoSpend(cur realm, proposalID uint64, reason string) {
	caller := requireUserCall(cur)
	prop := mustProposal(proposalID)
	v := mustVault(prop.VaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	if prop.Status != StatusPendingApproval {
		panic(ErrProposalNotPending)
	}

	v.Reserved -= prop.TotalAmount
	if v.EpochSpent >= prop.TotalAmount {
		v.EpochSpent -= prop.TotalAmount
	}
	prop.Status = StatusVetoed
	prop.Reason = strings.TrimSpace(reason)
	prop.ResolvedAt = runtime.ChainHeight()
	v.VetoedCount++
	totalPendingCount--

	chain.Emit(
		"SpendVetoed",
		"proposal_id", strconv.FormatUint(prop.ID, 10),
		"vault_id", strconv.FormatUint(v.ID, 10),
		"reason", prop.Reason,
	)
}

// OwnerWithdraw allows the vault owner to safely reclaim unreserved ugnot at any time.
func OwnerWithdraw(cur realm, vaultID uint64, amount int64) int64 {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.Owner {
		panic(ErrNotOwner)
	}
	if amount <= 0 || amount > v.Available() {
		panic(ErrInsufficientFunds)
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, sr.Denom) < amount {
		panic(ErrVaultBankerShort)
	}
	banker_.SendCoins(realmAddr, v.Owner, chain.Coins{chain.NewCoin(sr.Denom, amount)})

	v.Balance -= amount
	totalEscrowed -= amount

	chain.Emit(
		"OwnerWithdrew",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"owner", string(v.Owner),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
	return v.Balance
}

func disburseCoins(cur realm, v *Vault, recipients []address, shares []int64, totalAmount int64) {
	if v.Balance < totalAmount {
		panic(ErrInsufficientFunds)
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, sr.Denom) < totalAmount {
		panic(ErrVaultBankerShort)
	}
	for i, r := range recipients {
		if shares[i] > 0 {
			banker_.SendCoins(realmAddr, r, chain.Coins{chain.NewCoin(sr.Denom, shares[i])})
		}
	}
	v.Balance -= totalAmount
	v.TotalReleased += totalAmount
	totalEscrowed -= totalAmount
	totalClearedVolume += totalAmount
}

// DryRunSpend lets any AI Agent or UI pre-flight check a spend without mutating state or spending gas.
func DryRunSpend(vaultID uint64, recipient address, amount int64) string {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return `{"error":"vault_not_found"}`
	}
	v := val.(*Vault)
	eval := sr.EvaluateSpend(v.Policy, sr.EvalInput{
		Paused:           v.Paused,
		AvailableBalance: v.Available(),
		Amount:           amount,
		CurrentHeight:    runtime.ChainHeight(),
		EpochStartHeight: v.EpochStart,
		EpochSpent:       v.EpochSpent,
		LastSpendHeight:  v.LastSpendHeight,
		RecipientAllowed: v.IsAllowed(recipient),
	})
	return `{"vaultId":` + strconv.FormatUint(v.ID, 10) +
		`,"decision":"` + string(eval.Decision) +
		`","riskScore":` + strconv.Itoa(eval.RiskScore) +
		`,"utilizationBps":` + strconv.FormatInt(eval.UtilizationBps, 10) +
		`,"reason":"` + sr.EscapeJSON(eval.Reason) + `"}`
}

// GetVault returns a vault pointer if found (for tests and inter-realm inspection).
func GetVault(vaultID uint64) (*Vault, bool) {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return nil, false
	}
	return val.(*Vault), true
}

// GetProposal returns a proposal pointer if found.
func GetProposal(proposalID uint64) (*Proposal, bool) {
	val := proposals.Get(seqid.ID(proposalID).String())
	if val == nil {
		return nil, false
	}
	return val.(*Proposal), true
}
