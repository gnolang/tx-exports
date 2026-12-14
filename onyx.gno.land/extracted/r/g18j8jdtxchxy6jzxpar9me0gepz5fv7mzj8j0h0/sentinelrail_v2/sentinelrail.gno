// Package sentinelrail_v2 implements a hardened, policy-enforced on-chain ugnot
// custody realm for autonomous AI agents on Gno.land.
//
// Security Hardening in v2:
//  1. Zero Pointer Escape: internal vault/proposal records are unexported; read
//     APIs (GetVault, GetProposal, ListVaultAllowlist, GetProtocolStats) return
//     pure value copies with deep-copied slices and zero internal *avl.Tree refs.
//  2. Epoch-Indexed Accounting: proposals record EpochIndex & CreatedEpoch;
//     VetoSpend refunds EpochSpent ONLY if the veto occurs within the same active
//     epoch, preventing cross-epoch budget inflation attacks.
//  3. Injection-Proof gnoweb Rendering: all untrusted text (Name, Memo,
//     FreezeReason, Reason, routes) passes through strict Markdown/HTML/txlink
//     escaping (escapeMD) to neutralize spoofed txlink phishing links.
//  4. Dual-Key Isolation Telemetry & Defense-in-Depth: explicit Owner != Agent
//     isolation visibility, allowlist re-verification on ApproveSpend, and split
//     recipient cardinality bounds.
package sentinelrail_v2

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
	sr "gno.land/p/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail_v2"
)

type ProposalStatus string

const (
	StatusExecutedInstant ProposalStatus = "EXECUTED_INSTANT"
	StatusPendingApproval ProposalStatus = "PENDING_APPROVAL"
	StatusApproved        ProposalStatus = "APPROVED"
	StatusVetoed          ProposalStatus = "VETOED"

	MaxSplitRecipients = 10
	MaxNameLen         = 80
	MaxMemoLen         = 240
	MaxReasonLen       = 160
)

var (
	ErrUserCallOnly       = errors.New("sentinelrail_v2: direct user call required")
	ErrEmptyName          = errors.New("sentinelrail_v2: vault name is empty")
	ErrInvalidAddress     = errors.New("sentinelrail_v2: invalid address")
	ErrVaultNotFound      = errors.New("sentinelrail_v2: vault not found")
	ErrProposalNotFound   = errors.New("sentinelrail_v2: proposal not found")
	ErrNotOwner           = errors.New("sentinelrail_v2: caller is not vault owner")
	ErrNotAuthorized      = errors.New("sentinelrail_v2: caller is neither vault agent nor owner")
	ErrNoUgnotSent        = errors.New("sentinelrail_v2: attach positive ugnot coins")
	ErrInvalidDenom       = errors.New("sentinelrail_v2: only ugnot coin denomination is accepted")
	ErrInsufficientFunds  = errors.New("sentinelrail_v2: insufficient unreserved vault balance")
	ErrProposalNotPending = errors.New("sentinelrail_v2: proposal is not pending approval")
	ErrVaultBankerShort   = errors.New("sentinelrail_v2: realm banker balance shortfall")
	ErrSplitMismatch      = errors.New("sentinelrail_v2: recipients and basis points length mismatch")
	ErrTooManyRecipients  = errors.New("sentinelrail_v2: too many split recipients")
)

// vault is unexported so external realms can never obtain mutable pointers or
// touch its internal *avl.Tree directly.
type vault struct {
	id              uint64
	name            string
	owner           address
	agent           address
	policy          sr.Policy
	paused          bool
	freezeReason    string
	balance         int64 // Total ugnot credited to this vault
	reserved        int64 // ugnot locked in PENDING_APPROVAL proposals
	totalDeposited  int64
	totalReleased   int64
	epochIndex      uint64
	epochStart      int64
	epochSpent      int64
	lastSpendHeight int64
	executedCount   int
	escalatedCount  int
	vetoedCount     int
	createdHeight   int64
	allowlist       *avl.Tree // address string -> bool
}

func (v *vault) available() int64 {
	if v.balance <= v.reserved {
		return 0
	}
	return v.balance - v.reserved
}

func (v *vault) isAllowed(recipient address) bool {
	if v.allowlist == nil {
		return false
	}
	return v.allowlist.Has(string(recipient))
}

func (v *vault) cloneAllowlist() []address {
	if v.allowlist == nil || v.allowlist.Size() == 0 {
		return []address{}
	}
	out := make([]address, 0, v.allowlist.Size())
	v.allowlist.Iterate("", "", func(key string, _ any) bool {
		out = append(out, address(key))
		return false
	})
	return out
}

func (v *vault) toView(height int64) VaultView {
	return VaultView{
		ID:              v.id,
		Name:            v.name,
		Owner:           v.owner,
		Agent:           v.agent,
		DualKeyIsolated: v.owner != v.agent,
		Policy:          v.policy,
		Paused:          v.paused,
		FreezeReason:    v.freezeReason,
		Balance:         v.balance,
		Reserved:        v.reserved,
		Available:       v.available(),
		TotalDeposited:  v.totalDeposited,
		TotalReleased:   v.totalReleased,
		EpochIndex:      v.epochIndex,
		EpochStart:      v.epochStart,
		EpochSpent:      liveEpochSpent(v, height),
		LastSpendHeight: v.lastSpendHeight,
		ExecutedCount:   v.executedCount,
		EscalatedCount:  v.escalatedCount,
		VetoedCount:     v.vetoedCount,
		CreatedHeight:   v.createdHeight,
		Allowlist:       v.cloneAllowlist(),
	}
}

// VaultView is an immutable pure-value snapshot of a Vault safe to pass across realms.
type VaultView struct {
	ID              uint64
	Name            string
	Owner           address
	Agent           address
	DualKeyIsolated bool
	Policy          sr.Policy
	Paused          bool
	FreezeReason    string
	Balance         int64
	Reserved        int64
	Available       int64
	TotalDeposited  int64
	TotalReleased   int64
	EpochIndex      uint64
	EpochStart      int64
	EpochSpent      int64
	LastSpendHeight int64
	ExecutedCount   int
	EscalatedCount  int
	VetoedCount     int
	CreatedHeight   int64
	Allowlist       []address
}

// proposal is unexported to guarantee immutable external inspection.
type proposal struct {
	id            uint64
	vaultID       uint64
	requester     address
	recipients    []address
	shares        []int64
	totalAmount   int64
	memo          string
	status        ProposalStatus
	riskScore     int
	reason        string
	epochIndex    uint64
	createdEpoch  int64
	createdHeight int64
	resolvedAt    int64
}

func (p *proposal) toView() ProposalView {
	recips := make([]address, len(p.recipients))
	copy(recips, p.recipients)
	shares := make([]int64, len(p.shares))
	copy(shares, p.shares)
	return ProposalView{
		ID:            p.id,
		VaultID:       p.vaultID,
		Requester:     p.requester,
		Recipients:    recips,
		Shares:        shares,
		TotalAmount:   p.totalAmount,
		Memo:          p.memo,
		Status:        p.status,
		RiskScore:     p.riskScore,
		Reason:        p.reason,
		EpochIndex:    p.epochIndex,
		CreatedEpoch:  p.createdEpoch,
		CreatedHeight: p.createdHeight,
		ResolvedAt:    p.resolvedAt,
	}
}

// ProposalView is an immutable pure-value snapshot of a Proposal with deep-copied slices.
type ProposalView struct {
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
	EpochIndex    uint64
	CreatedEpoch  int64
	CreatedHeight int64
	ResolvedAt    int64
}

// ProtocolStats is a pure-value summary of realm-wide custody metrics.
type ProtocolStats struct {
	VaultCount         int
	ProposalCount      int
	TotalEscrowed      int64
	TotalClearedVolume int64
	TotalPendingCount  int
	TotalExecutedCount int
	BlockHeight        int64
}

var (
	vaultSeq    seqid.ID
	proposalSeq seqid.ID
	vaults      = avl.NewTree() // seqid.String() -> *vault
	proposals   = avl.NewTree() // seqid.String() -> *proposal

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

func clampText(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	if maxLen > 0 && len(s) > maxLen {
		return s[:maxLen]
	}
	return s
}

func mustVault(id uint64) *vault {
	val := vaults.Get(seqid.ID(id).String())
	if val == nil {
		panic(ErrVaultNotFound)
	}
	return val.(*vault)
}

func mustProposal(id uint64) *proposal {
	val := proposals.Get(seqid.ID(id).String())
	if val == nil {
		panic(ErrProposalNotFound)
	}
	return val.(*proposal)
}

func syncVaultEpoch(v *vault, height int64) {
	if v.epochStart <= 0 || (v.policy.EpochBlocks > 0 && height >= v.epochStart+v.policy.EpochBlocks) {
		v.epochStart = height
		v.epochSpent = 0
		v.epochIndex++
	}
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
	name = clampText(name, MaxNameLen)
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

	v := &vault{
		id:             uint64(id),
		name:           name,
		owner:          owner,
		agent:          agent,
		policy:         policy,
		balance:        attached,
		totalDeposited: attached,
		epochIndex:     1,
		epochStart:     height,
		createdHeight:  height,
		allowlist:      avl.NewTree(),
	}
	vaults.Set(id.String(), v)
	totalEscrowed += attached

	chain.Emit(
		"VaultCreated",
		"vault_id", strconv.FormatUint(v.id, 10),
		"owner", string(owner),
		"agent", string(agent),
		"dual_key_isolated", strconv.FormatBool(owner != agent),
		"funded_ugnot", strconv.FormatInt(attached, 10),
	)
	return v.id
}

// FundVault deposits attached ugnot into an existing vault's escrow balance.
func FundVault(cur realm, vaultID uint64) int64 {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	attached := readAttachedUGNOT()
	if attached <= 0 {
		panic(ErrNoUgnotSent)
	}

	v.balance += attached
	v.totalDeposited += attached
	totalEscrowed += attached

	chain.Emit(
		"VaultFunded",
		"vault_id", strconv.FormatUint(v.id, 10),
		"funder", string(caller),
		"amount_ugnot", strconv.FormatInt(attached, 10),
		"new_balance", strconv.FormatInt(v.balance, 10),
	)
	return v.balance
}

// SetAllowlist adds or removes a recipient address on the vault allowlist (Owner only).
func SetAllowlist(cur realm, vaultID uint64, recipient address, allowed bool) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	if !recipient.IsValid() {
		panic(ErrInvalidAddress)
	}
	if allowed {
		v.allowlist.Set(string(recipient), true)
	} else {
		v.allowlist.Remove(string(recipient))
	}

	chain.Emit(
		"AllowlistUpdated",
		"vault_id", strconv.FormatUint(v.id, 10),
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
	if caller != v.owner {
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
	v.policy = policy

	chain.Emit(
		"PolicyUpdated",
		"vault_id", strconv.FormatUint(v.id, 10),
		"max_per_tx", strconv.FormatInt(maxPerTx, 10),
		"epoch_limit", strconv.FormatInt(epochLimit, 10),
		"approval_threshold", strconv.FormatInt(approvalThreshold, 10),
	)
}

// FreezeVault immediately engages the emergency circuit breaker (Owner only).
func FreezeVault(cur realm, vaultID uint64, reason string) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	v.paused = true
	v.freezeReason = clampText(reason, MaxReasonLen)

	chain.Emit(
		"VaultFrozen",
		"vault_id", strconv.FormatUint(v.id, 10),
		"reason", v.freezeReason,
	)
}

// UnfreezeVault re-enables policy-gated agent spending (Owner only).
func UnfreezeVault(cur realm, vaultID uint64) {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	v.paused = false
	v.freezeReason = ""

	chain.Emit("VaultUnfrozen", "vault_id", strconv.FormatUint(v.id, 10))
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
	if len(rawRecips) > MaxSplitRecipients {
		panic(ErrTooManyRecipients)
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
	if caller != v.agent && caller != v.owner {
		panic(ErrNotAuthorized)
	}
	if len(recipients) == 0 || len(recipients) > MaxSplitRecipients {
		panic(ErrTooManyRecipients)
	}

	shares, err := sr.SplitAmount(totalAmount, bps)
	if err != nil {
		panic(err)
	}

	allAllowed := true
	for _, r := range recipients {
		if !v.isAllowed(r) {
			allAllowed = false
			break
		}
	}

	height := runtime.ChainHeight()
	eval := sr.EvaluateSpend(v.policy, sr.EvalInput{
		Paused:           v.paused,
		AvailableBalance: v.available(),
		Amount:           totalAmount,
		CurrentHeight:    height,
		EpochStartHeight: v.epochStart,
		EpochSpent:       v.epochSpent,
		LastSpendHeight:  v.lastSpendHeight,
		RecipientAllowed: allAllowed,
	})

	if eval.Decision != sr.DecisionAllowInstant && eval.Decision != sr.DecisionRequireApproval {
		panic("sentinelrail_v2: " + string(eval.Decision) + ": " + eval.Reason)
	}

	// Advance epoch index strictly when EvaluateSpend rolled over to a fresh window.
	if eval.EpochRolledOver {
		v.epochIndex++
		v.epochStart = eval.NextEpochStart
	}
	v.epochSpent = eval.EpochSpentAfter
	v.lastSpendHeight = height

	recipsCopy := make([]address, len(recipients))
	copy(recipsCopy, recipients)
	sharesCopy := make([]int64, len(shares))
	copy(sharesCopy, shares)

	pid := proposalSeq.Next()
	prop := &proposal{
		id:            uint64(pid),
		vaultID:       v.id,
		requester:     caller,
		recipients:    recipsCopy,
		shares:        sharesCopy,
		totalAmount:   totalAmount,
		memo:          clampText(memo, MaxMemoLen),
		riskScore:     eval.RiskScore,
		reason:        eval.Reason,
		epochIndex:    v.epochIndex,
		createdEpoch:  v.epochStart,
		createdHeight: height,
	}

	if eval.Decision == sr.DecisionAllowInstant {
		disburseCoins(cur, v, recipsCopy, sharesCopy, totalAmount)
		prop.status = StatusExecutedInstant
		prop.resolvedAt = height
		v.executedCount++
		totalExecutedCount++
		proposals.Set(pid.String(), prop)

		chain.Emit(
			"SpendExecuted",
			"proposal_id", strconv.FormatUint(prop.id, 10),
			"vault_id", strconv.FormatUint(v.id, 10),
			"requester", string(caller),
			"epoch_index", strconv.FormatUint(prop.epochIndex, 10),
			"amount_ugnot", strconv.FormatInt(totalAmount, 10),
			"risk_score", strconv.Itoa(eval.RiskScore),
		)
		return prop.id
	}

	// Escalate high-value spend and reserve funds so they cannot be double-spent.
	v.reserved += totalAmount
	v.escalatedCount++
	totalPendingCount++
	prop.status = StatusPendingApproval
	proposals.Set(pid.String(), prop)

	chain.Emit(
		"SpendEscalated",
		"proposal_id", strconv.FormatUint(prop.id, 10),
		"vault_id", strconv.FormatUint(v.id, 10),
		"requester", string(caller),
		"epoch_index", strconv.FormatUint(prop.epochIndex, 10),
		"amount_ugnot", strconv.FormatInt(totalAmount, 10),
		"risk_score", strconv.Itoa(eval.RiskScore),
	)
	return prop.id
}

// ApproveSpend co-signs a pending escalated proposal and releases reserved ugnot (Owner only).
func ApproveSpend(cur realm, proposalID uint64) {
	caller := requireUserCall(cur)
	prop := mustProposal(proposalID)
	v := mustVault(prop.vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	if prop.status != StatusPendingApproval {
		panic(ErrProposalNotPending)
	}
	if v.paused {
		panic("sentinelrail_v2: " + string(sr.DecisionRejectPaused) + ": unfreeze vault before approving")
	}
	// Defense-in-depth: re-verify strict allowlist in case owner revoked a compromised recipient while pending.
	if v.policy.StrictAllowlist {
		for _, r := range prop.recipients {
			if !v.isAllowed(r) {
				panic("sentinelrail_v2: " + string(sr.DecisionRejectAllowlist) + ": recipient was revoked from allowlist")
			}
		}
	}

	v.reserved -= prop.totalAmount
	disburseCoins(cur, v, prop.recipients, prop.shares, prop.totalAmount)

	prop.status = StatusApproved
	prop.resolvedAt = runtime.ChainHeight()
	v.executedCount++
	totalPendingCount--
	totalExecutedCount++

	chain.Emit(
		"SpendApproved",
		"proposal_id", strconv.FormatUint(prop.id, 10),
		"vault_id", strconv.FormatUint(v.id, 10),
		"approver", string(caller),
		"amount_ugnot", strconv.FormatInt(prop.totalAmount, 10),
	)
}

// VetoSpend rejects a pending escalated proposal and unlocks reserved ugnot (Owner only).
// Security Fix #2: EpochSpent is refunded ONLY if the proposal belongs to the
// vault's current active epoch (EpochIndex and CreatedEpoch match after rollover sync).
func VetoSpend(cur realm, proposalID uint64, reason string) {
	caller := requireUserCall(cur)
	prop := mustProposal(proposalID)
	v := mustVault(prop.vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	if prop.status != StatusPendingApproval {
		panic(ErrProposalNotPending)
	}

	height := runtime.ChainHeight()
	syncVaultEpoch(v, height)

	v.reserved -= prop.totalAmount
	refundedEpochBudget := false
	if prop.epochIndex == v.epochIndex && prop.createdEpoch == v.epochStart {
		if v.epochSpent >= prop.totalAmount {
			v.epochSpent -= prop.totalAmount
		} else {
			v.epochSpent = 0
		}
		refundedEpochBudget = true
	}

	prop.status = StatusVetoed
	prop.reason = clampText(reason, MaxReasonLen)
	prop.resolvedAt = height
	v.vetoedCount++
	totalPendingCount--

	chain.Emit(
		"SpendVetoed",
		"proposal_id", strconv.FormatUint(prop.id, 10),
		"vault_id", strconv.FormatUint(v.id, 10),
		"epoch_refunded", strconv.FormatBool(refundedEpochBudget),
		"reason", prop.reason,
	)
}

// OwnerWithdraw allows the vault owner to safely reclaim unreserved ugnot at any time.
func OwnerWithdraw(cur realm, vaultID uint64, amount int64) int64 {
	caller := requireUserCall(cur)
	v := mustVault(vaultID)
	if caller != v.owner {
		panic(ErrNotOwner)
	}
	if amount <= 0 || amount > v.available() {
		panic(ErrInsufficientFunds)
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, sr.Denom) < amount {
		panic(ErrVaultBankerShort)
	}
	banker_.SendCoins(realmAddr, v.owner, chain.Coins{chain.NewCoin(sr.Denom, amount)})

	v.balance -= amount
	totalEscrowed -= amount

	chain.Emit(
		"OwnerWithdrew",
		"vault_id", strconv.FormatUint(v.id, 10),
		"owner", string(v.owner),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
	return v.balance
}

func disburseCoins(cur realm, v *vault, recipients []address, shares []int64, totalAmount int64) {
	if v.balance < totalAmount {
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
	v.balance -= totalAmount
	v.totalReleased += totalAmount
	totalEscrowed -= totalAmount
	totalClearedVolume += totalAmount
}

// DryRunSpend lets any AI Agent, MCP server, or UI pre-flight check a spend without mutating state or spending gas.
func DryRunSpend(vaultID uint64, recipient address, amount int64) string {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return `{"error":"vault_not_found"}`
	}
	v := val.(*vault)
	eval := sr.EvaluateSpend(v.policy, sr.EvalInput{
		Paused:           v.paused,
		AvailableBalance: v.available(),
		Amount:           amount,
		CurrentHeight:    runtime.ChainHeight(),
		EpochStartHeight: v.epochStart,
		EpochSpent:       v.epochSpent,
		LastSpendHeight:  v.lastSpendHeight,
		RecipientAllowed: v.isAllowed(recipient),
	})
	return `{"vaultId":` + strconv.FormatUint(v.id, 10) +
		`,"decision":"` + string(eval.Decision) +
		`","riskScore":` + strconv.Itoa(eval.RiskScore) +
		`,"utilizationBps":` + strconv.FormatInt(eval.UtilizationBps, 10) +
		`,"epochRolledOver":` + strconv.FormatBool(eval.EpochRolledOver) +
		`,"dualKeyIsolated":` + strconv.FormatBool(v.owner != v.agent) +
		`,"reason":"` + sr.EscapeJSON(eval.Reason) + `"}`
}

// GetVault returns an immutable pure-value VaultView snapshot (never exposes internal pointers).
func GetVault(vaultID uint64) (VaultView, bool) {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return VaultView{}, false
	}
	return val.(*vault).toView(runtime.ChainHeight()), true
}

// GetProposal returns an immutable pure-value ProposalView snapshot (deep-copied slices).
func GetProposal(proposalID uint64) (ProposalView, bool) {
	val := proposals.Get(seqid.ID(proposalID).String())
	if val == nil {
		return ProposalView{}, false
	}
	return val.(*proposal).toView(), true
}

// ListVaultAllowlist returns a fresh deep-copied slice of approved recipient addresses.
func ListVaultAllowlist(vaultID uint64) []address {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return []address{}
	}
	return val.(*vault).cloneAllowlist()
}

// GetProtocolStats returns a pure-value summary of realm-wide custody totals.
func GetProtocolStats() ProtocolStats {
	return ProtocolStats{
		VaultCount:         vaults.Size(),
		ProposalCount:      proposals.Size(),
		TotalEscrowed:      totalEscrowed,
		TotalClearedVolume: totalClearedVolume,
		TotalPendingCount:  totalPendingCount,
		TotalExecutedCount: totalExecutedCount,
		BlockHeight:        runtime.ChainHeight(),
	}
}
