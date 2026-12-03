// Package ward implements an on-chain AI agent policy guardrail, GNOT spending
// allowance vault, kill-switch, and cryptographic action-receipt ledger on Gno.land.
package ward

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1525jkqqf4htcyp0kych09e4hsxe2xt28p9mlny/wardpolicy"
	"gno.land/p/nt/avl/v0"
)

var (
	realmAddr        address
	realmPkgPath     string
	nextAgentID      uint64
	nextReceiptID    uint64
	agentsByID       avl.Tree // padID(agentID) -> *agentRecord
	agentIDByAddr    avl.Tree // agentAddr.String() -> uint64
	receiptsByID     avl.Tree // padID(receiptID) -> *actionReceipt
	receiptsByAgent  avl.Tree // padID(agentID)+"/"+padID(receiptID) -> uint64
	challengesByRcpt avl.Tree // padID(receiptID) -> *challengeRecord
	metrics          vaultMetrics
)

func init() {
	cur := unsafe.CurrentRealm()
	realmAddr = cur.Address()
	realmPkgPath = cur.PkgPath()
}

// RegisterAgent creates a new policy-guarded AI agent managed by the calling operator.
// Optionally accepts an initial ugnot vault deposit via transaction send coins.
func RegisterAgent(
	cur realm,
	agentAddr address,
	label string,
	modelTag string,
	maxPerAction int64,
	maxPerEpoch int64,
	epochBlocks int64,
	allowedTargets string,
) uint64 {
	operator := requireDirectUserCall(cur)
	if !agentAddr.IsValid() {
		panic("ward: invalid agent address")
	}
	if agentAddr == cur.Address() {
		panic("ward: agent address cannot be the ward realm")
	}
	if agentIDByAddr.Has(agentAddr.String()) {
		panic("ward: agent address already registered")
	}

	cleanLabel := validateBoundedText(label, 1, wardpolicy.MaxLabelLen, "label")
	cleanModel := validateBoundedText(modelTag, 1, wardpolicy.MaxModelLen, "modelTag")

	pol := wardpolicy.Policy{
		MaxPerAction:   maxPerAction,
		MaxPerEpoch:    maxPerEpoch,
		EpochBlocks:    epochBlocks,
		AllowedTargets: strings.TrimSpace(allowedTargets),
	}
	if err := wardpolicy.ValidatePolicy(pol); err != nil {
		panic("ward: invalid policy: " + err.Error())
	}

	deposit := parseOptionalUgnotSend()

	height := runtime.ChainHeight()
	nextAgentID++
	id := nextAgentID

	rec := &agentRecord{
		ID:               id,
		Operator:         operator,
		AgentAddr:        agentAddr,
		Label:            cleanLabel,
		ModelTag:         cleanModel,
		Status:           StatusActive,
		CreatedHeight:    height,
		UpdatedHeight:    height,
		MaxPerAction:     pol.MaxPerAction,
		MaxPerEpoch:      pol.MaxPerEpoch,
		EpochBlocks:      pol.EpochBlocks,
		AllowedTargets:   pol.AllowedTargets,
		EpochStartHeight: height,
		EpochSpent:       0,
		VaultBalance:     deposit,
		TotalDeposited:   deposit,
	}

	agentsByID.Set(padID(id), rec)
	agentIDByAddr.Set(agentAddr.String(), id)
	metrics.ActiveAgents++
	if deposit > 0 {
		metrics.TotalDeposited += deposit
		metrics.TotalLocked += deposit
	}

	chain.Emit(
		"AgentRegistered",
		"agentID", strconv.FormatUint(id, 10),
		"operator", operator.String(),
		"agent", agentAddr.String(),
		"depositUgnot", strconv.FormatInt(deposit, 10),
	)
	return id
}

// FundVault adds ugnot to an active or paused agent's escrow allowance vault.
func FundVault(cur realm, agentID uint64) {
	funder := requireDirectUserCall(cur)
	rec := mustGetAgent(agentID)
	if rec.Status == StatusRevoked {
		panic("ward: cannot fund a revoked agent")
	}

	amount := requirePositiveUgnotSend()
	rec.VaultBalance += amount
	rec.TotalDeposited += amount
	rec.UpdatedHeight = runtime.ChainHeight()
	metrics.TotalDeposited += amount
	metrics.TotalLocked += amount

	chain.Emit(
		"VaultFunded",
		"agentID", strconv.FormatUint(agentID, 10),
		"funder", funder.String(),
		"amountUgnot", strconv.FormatInt(amount, 10),
		"newBalanceUgnot", strconv.FormatInt(rec.VaultBalance, 10),
	)
}

// UpdatePolicy updates an agent's spending limits and allowed target prefixes.
// Only the agent's operator may update policy, and the agent must not be revoked.
func UpdatePolicy(
	cur realm,
	agentID uint64,
	maxPerAction int64,
	maxPerEpoch int64,
	epochBlocks int64,
	allowedTargets string,
) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()
	rec := mustGetAgent(agentID)
	requireOperator(rec, caller)
	if rec.Status == StatusRevoked {
		panic("ward: cannot update policy for a revoked agent")
	}

	pol := wardpolicy.Policy{
		MaxPerAction:   maxPerAction,
		MaxPerEpoch:    maxPerEpoch,
		EpochBlocks:    epochBlocks,
		AllowedTargets: strings.TrimSpace(allowedTargets),
	}
	if err := wardpolicy.ValidatePolicy(pol); err != nil {
		panic("ward: invalid policy: " + err.Error())
	}

	rec.MaxPerAction = pol.MaxPerAction
	rec.MaxPerEpoch = pol.MaxPerEpoch
	rec.EpochBlocks = pol.EpochBlocks
	rec.AllowedTargets = pol.AllowedTargets
	rec.UpdatedHeight = runtime.ChainHeight()

	chain.Emit(
		"PolicyUpdated",
		"agentID", strconv.FormatUint(agentID, 10),
		"operator", caller.String(),
		"maxPerAction", strconv.FormatInt(pol.MaxPerAction, 10),
		"maxPerEpoch", strconv.FormatInt(pol.MaxPerEpoch, 10),
		"epochBlocks", strconv.FormatInt(pol.EpochBlocks, 10),
	)
}

// PauseAgent triggers the operator kill-switch, immediately halting new actions.
func PauseAgent(cur realm, agentID uint64, reason string) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()
	rec := mustGetAgent(agentID)
	requireOperator(rec, caller)
	if rec.Status != StatusActive {
		panic("ward: agent is not active")
	}

	cleanReason := validateBoundedText(reason, 1, wardpolicy.MaxReasonLen, "reason")
	pauseAgentInternal(rec, cleanReason, runtime.ChainHeight())

	chain.Emit(
		"AgentPaused",
		"agentID", strconv.FormatUint(agentID, 10),
		"operator", caller.String(),
		"reason", cleanReason,
	)
}

// ResumeAgent re-activates a paused agent. Revoked agents cannot be resumed.
func ResumeAgent(cur realm, agentID uint64) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()
	rec := mustGetAgent(agentID)
	requireOperator(rec, caller)
	if rec.Status != StatusPaused {
		panic("ward: agent is not paused")
	}

	rec.Status = StatusActive
	rec.StatusReason = ""
	rec.UpdatedHeight = runtime.ChainHeight()
	metrics.PausedAgents--
	metrics.ActiveAgents++

	chain.Emit(
		"AgentResumed",
		"agentID", strconv.FormatUint(agentID, 10),
		"operator", caller.String(),
	)
}

// RevokeAgent permanently disables an agent and refunds any remaining vault
// balance back to the operator under checks-effects-interactions ordering.
func RevokeAgent(cur realm, agentID uint64, reason string) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()
	rec := mustGetAgent(agentID)
	requireOperator(rec, caller)
	if rec.Status == StatusRevoked {
		panic("ward: agent already revoked")
	}

	cleanReason := validateBoundedText(reason, 1, wardpolicy.MaxReasonLen, "reason")
	refund := rec.VaultBalance

	// Effects before interactions (CEI).
	if rec.Status == StatusActive {
		metrics.ActiveAgents--
	} else if rec.Status == StatusPaused {
		metrics.PausedAgents--
	}
	metrics.RevokedAgents++
	rec.Status = StatusRevoked
	rec.StatusReason = cleanReason
	rec.UpdatedHeight = runtime.ChainHeight()

	if refund > 0 {
		rec.VaultBalance = 0
		rec.TotalWithdrawn += refund
		metrics.TotalLocked -= refund
		metrics.TotalWithdrawn += refund

		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), rec.Operator, chain.Coins{{Denom: ugnotDenom, Amount: refund}})
	}

	chain.Emit(
		"AgentRevoked",
		"agentID", strconv.FormatUint(agentID, 10),
		"operator", caller.String(),
		"refundUgnot", strconv.FormatInt(refund, 10),
		"reason", cleanReason,
	)
}

// WithdrawVault returns up to VaultBalance ugnot from the agent's escrow vault
// to the operator under checks-effects-interactions ordering.
func WithdrawVault(cur realm, agentID uint64, amount int64) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()
	rec := mustGetAgent(agentID)
	requireOperator(rec, caller)
	if amount <= 0 {
		panic("ward: withdrawal amount must be positive")
	}
	if amount > rec.VaultBalance {
		panic("ward: withdrawal exceeds vault balance")
	}

	// Effects before interactions (CEI).
	rec.VaultBalance -= amount
	rec.TotalWithdrawn += amount
	rec.UpdatedHeight = runtime.ChainHeight()
	metrics.TotalLocked -= amount
	metrics.TotalWithdrawn += amount

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), rec.Operator, chain.Coins{{Denom: ugnotDenom, Amount: amount}})

	chain.Emit(
		"VaultWithdrawn",
		"agentID", strconv.FormatUint(agentID, 10),
		"operator", caller.String(),
		"amountUgnot", strconv.FormatInt(amount, 10),
		"remainingUgnot", strconv.FormatInt(rec.VaultBalance, 10),
	)
}

// RecordAction is called exclusively by a registered AI agent key to anchor a
// signed action receipt (SHA-256 input/output digests) and optionally execute a
// policy-bounded GNOT payout from its vault to recipient.
func RecordAction(
	cur realm,
	actionKind string,
	targetRealm string,
	inputHash string,
	outputHash string,
	summary string,
	recipient address,
	spendAmount int64,
) uint64 {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()

	agentID, exists := agentIDByAddr.Get(caller.String()).(uint64)
	if !exists {
		panic("ward: caller is not a registered agent")
	}
	rec := mustGetAgent(agentID)
	if rec.Status != StatusActive {
		panic("ward: agent is not active (status=" + rec.Status + ")")
	}

	cleanKind := validateBoundedText(actionKind, 1, wardpolicy.MaxActionKindLen, "actionKind")
	cleanTarget := strings.TrimSpace(targetRealm)
	if err := wardpolicy.ValidateTarget(cleanTarget); err != nil {
		panic("ward: invalid targetRealm: " + err.Error())
	}
	if err := wardpolicy.ValidateDigest(inputHash); err != nil {
		panic("ward: invalid inputHash: " + err.Error())
	}
	if err := wardpolicy.ValidateDigest(outputHash); err != nil {
		panic("ward: invalid outputHash: " + err.Error())
	}
	cleanSummary := validateBoundedText(summary, 1, wardpolicy.MaxSummaryLen, "summary")

	height := runtime.ChainHeight()
	updatedSnap, err := wardpolicy.EvaluateSpend(rec.policy(), rec.budgetSnapshot(), height, spendAmount, cleanTarget)
	if err != nil {
		panic("ward: policy rejected action: " + err.Error())
	}

	if spendAmount > 0 {
		if !recipient.IsValid() {
			panic("ward: valid recipient address required when spendAmount > 0")
		}
		if recipient == cur.Address() {
			panic("ward: recipient cannot be the ward realm")
		}
		if spendAmount > rec.VaultBalance {
			panic("ward: insufficient agent vault balance")
		}
	}

	sessionPubKey, _, _, isSession := runtime.GetSessionInfo()

	// Effects before interactions (CEI).
	nextReceiptID++
	rcptID := nextReceiptID

	rec.EpochStartHeight = updatedSnap.EpochStartHeight
	rec.EpochSpent = updatedSnap.EpochSpent
	rec.ReceiptCount++
	rec.UpdatedHeight = height
	if spendAmount > 0 {
		rec.VaultBalance -= spendAmount
		rec.TotalSpent += spendAmount
		metrics.TotalLocked -= spendAmount
		metrics.TotalSpent += spendAmount
	}

	rcpt := &actionReceipt{
		ID:              rcptID,
		AgentID:         rec.ID,
		AgentAddr:       caller,
		ActionKind:      cleanKind,
		TargetRealm:     cleanTarget,
		InputHash:       inputHash,
		OutputHash:      outputHash,
		Summary:         cleanSummary,
		Recipient:       recipient,
		SpendAmount:     spendAmount,
		BlockHeight:     height,
		Status:          ReceiptVerified,
		SignedBySession: isSession,
		SessionPubKey:   sessionPubKey,
	}

	receiptsByID.Set(padID(rcptID), rcpt)
	receiptsByAgent.Set(agentReceiptKey(rec.ID, rcptID), rcptID)

	if spendAmount > 0 {
		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: ugnotDenom, Amount: spendAmount}})
	}

	chain.Emit(
		"ActionRecorded",
		"receiptID", strconv.FormatUint(rcptID, 10),
		"agentID", strconv.FormatUint(rec.ID, 10),
		"agent", caller.String(),
		"kind", cleanKind,
		"target", cleanTarget,
		"spendUgnot", strconv.FormatInt(spendAmount, 10),
		"isSession", strconv.FormatBool(isSession),
	)
	return rcptID
}

// ChallengeReceipt flags a recorded action receipt for human review.
// If the challenger is the agent's own operator and the agent is active,
// the agent is automatically paused as an immediate safety measure.
func ChallengeReceipt(cur realm, receiptID uint64, reason string) {
	challenger := requireDirectUserCall(cur)
	requireNoCoinsSent()

	rcpt := mustGetReceipt(receiptID)
	if rcpt.Status != ReceiptVerified {
		panic("ward: receipt is already challenged or finalized")
	}
	if challengesByRcpt.Has(padID(receiptID)) {
		panic("ward: challenge already exists for receipt")
	}

	cleanReason := validateBoundedText(reason, 3, wardpolicy.MaxReasonLen, "reason")
	height := runtime.ChainHeight()

	ch := &challengeRecord{
		ReceiptID:    receiptID,
		AgentID:      rcpt.AgentID,
		Challenger:   challenger,
		Reason:       cleanReason,
		OpenedHeight: height,
	}
	challengesByRcpt.Set(padID(receiptID), ch)
	rcpt.Status = ReceiptChallenged
	metrics.TotalChallenges++
	metrics.OpenChallenges++

	autoPaused := false
	agent := mustGetAgent(rcpt.AgentID)
	if challenger == agent.Operator && agent.Status == StatusActive {
		pauseAgentInternal(agent, "auto-paused via challenge on receipt #"+strconv.FormatUint(receiptID, 10), height)
		autoPaused = true
	}

	chain.Emit(
		"ReceiptChallenged",
		"receiptID", strconv.FormatUint(receiptID, 10),
		"agentID", strconv.FormatUint(rcpt.AgentID, 10),
		"challenger", challenger.String(),
		"autoPaused", strconv.FormatBool(autoPaused),
	)
}

// ResolveChallenge lets the agent's operator resolve an open receipt challenge.
// Setting uphold=true marks the receipt slashed and records a policy violation;
// uphold=false clears the receipt.
func ResolveChallenge(cur realm, receiptID uint64, uphold bool, resolutionNote string) {
	caller := requireDirectUserCall(cur)
	requireNoCoinsSent()

	rcpt := mustGetReceipt(receiptID)
	agent := mustGetAgent(rcpt.AgentID)
	requireOperator(agent, caller)

	if rcpt.Status != ReceiptChallenged {
		panic("ward: receipt does not have an open challenge")
	}
	ch, exists := challengesByRcpt.Get(padID(receiptID)).(*challengeRecord)
	if !exists {
		panic("ward: challenge record missing")
	}
	if ch.Resolved {
		panic("ward: challenge already resolved")
	}

	cleanNote := validateBoundedText(resolutionNote, 1, wardpolicy.MaxReasonLen, "resolutionNote")
	height := runtime.ChainHeight()

	ch.Resolved = true
	ch.Upheld = uphold
	ch.ResolutionNote = cleanNote
	ch.ResolvedHeight = height
	metrics.OpenChallenges--

	if uphold {
		rcpt.Status = ReceiptSlashed
		agent.Violations++
		metrics.SlashedChallenges++
		if agent.Status == StatusActive {
			pauseAgentInternal(agent, "paused after upheld challenge on receipt #"+strconv.FormatUint(receiptID, 10), height)
		}
	} else {
		rcpt.Status = ReceiptCleared
	}
	agent.UpdatedHeight = height

	chain.Emit(
		"ChallengeResolved",
		"receiptID", strconv.FormatUint(receiptID, 10),
		"agentID", strconv.FormatUint(rcpt.AgentID, 10),
		"upheld", strconv.FormatBool(uphold),
		"operator", caller.String(),
	)
}

// ---- Read-only queries (callable via vm/qeval by CLI / MCP / other realms) ----

// AgentCount returns the total number of registered agents.
func AgentCount() uint64 {
	return nextAgentID
}

// ReceiptCount returns the total number of recorded action receipts.
func ReceiptCount() uint64 {
	return nextReceiptID
}

// AgentIDByAddress returns the agent ID registered for addr, or 0 if unregistered.
func AgentIDByAddress(addr address) uint64 {
	id, exists := agentIDByAddr.Get(addr.String()).(uint64)
	if !exists {
		return 0
	}
	return id
}

// VerifyReceiptDigest checks whether receiptID matches the given SHA-256 input
// and output digests on chain.
func VerifyReceiptDigest(receiptID uint64, inputHash, outputHash string) bool {
	rcpt, exists := receiptsByID.Get(padID(receiptID)).(*actionReceipt)
	if !exists {
		return false
	}
	return rcpt.InputHash == inputHash && rcpt.OutputHash == outputHash
}

// VerifyInvariant independently checks three solvency properties:
//  1. Global conservation: TotalDeposited == TotalLocked + TotalSpent + TotalWithdrawn
//  2. AVL reconciliation:  sum(agent.VaultBalance) == TotalLocked
//  3. Banker solvency:     banker.GetCoin(realmAddr, "ugnot") >= TotalLocked
func VerifyInvariant() (bool, string) {
	summedBalances := int64(0)
	agentsByID.Iterate("", "", func(_ string, v any) bool {
		a := v.(*agentRecord)
		summedBalances += a.VaultBalance
		return false
	})

	accountingOK := metrics.TotalDeposited == metrics.TotalLocked+metrics.TotalSpent+metrics.TotalWithdrawn
	treeOK := summedBalances == metrics.TotalLocked

	bankBalance := int64(0)
	if realmAddr.IsValid() {
		bankBalance = banker.NewReadonlyBanker().GetCoin(realmAddr, ugnotDenom)
	}
	bankOK := bankBalance >= metrics.TotalLocked

	ok := accountingOK && treeOK && bankOK
	surplus := bankBalance - metrics.TotalLocked
	summary := "ok=" + strconv.FormatBool(ok) +
		" accountingOK=" + strconv.FormatBool(accountingOK) +
		" treeOK=" + strconv.FormatBool(treeOK) +
		" bankOK=" + strconv.FormatBool(bankOK) +
		" deposited=" + strconv.FormatInt(metrics.TotalDeposited, 10) +
		" locked=" + strconv.FormatInt(metrics.TotalLocked, 10) +
		" spent=" + strconv.FormatInt(metrics.TotalSpent, 10) +
		" withdrawn=" + strconv.FormatInt(metrics.TotalWithdrawn, 10) +
		" summedVaults=" + strconv.FormatInt(summedBalances, 10) +
		" bankUgnot=" + strconv.FormatInt(bankBalance, 10) +
		" unsolicitedSurplus=" + strconv.FormatInt(surplus, 10)
	return ok, summary
}

// GetOverviewStats returns machine-parseable key=value stats for CLI and MCP tools.
func GetOverviewStats() string {
	invOK, invDetail := VerifyInvariant()
	return strings.Join([]string{
		"pkgPath=" + realmPkgPath,
		"realmAddr=" + realmAddr.String(),
		"height=" + strconv.FormatInt(runtime.ChainHeight(), 10),
		"agents=" + strconv.FormatUint(nextAgentID, 10),
		"activeAgents=" + strconv.FormatUint(metrics.ActiveAgents, 10),
		"pausedAgents=" + strconv.FormatUint(metrics.PausedAgents, 10),
		"revokedAgents=" + strconv.FormatUint(metrics.RevokedAgents, 10),
		"receipts=" + strconv.FormatUint(nextReceiptID, 10),
		"challenges=" + strconv.FormatUint(metrics.TotalChallenges, 10),
		"openChallenges=" + strconv.FormatUint(metrics.OpenChallenges, 10),
		"slashedChallenges=" + strconv.FormatUint(metrics.SlashedChallenges, 10),
		"totalDepositedUgnot=" + strconv.FormatInt(metrics.TotalDeposited, 10),
		"totalLockedUgnot=" + strconv.FormatInt(metrics.TotalLocked, 10),
		"totalSpentUgnot=" + strconv.FormatInt(metrics.TotalSpent, 10),
		"totalWithdrawnUgnot=" + strconv.FormatInt(metrics.TotalWithdrawn, 10),
		"invariantOK=" + strconv.FormatBool(invOK),
		"invariantDetail=" + invDetail,
	}, "\n")
}

// GetAgentInfo returns machine-parseable key=value details for agentID.
func GetAgentInfo(agentID uint64) string {
	a, exists := agentsByID.Get(padID(agentID)).(*agentRecord)
	if !exists {
		return "found=false"
	}
	rem := wardpolicy.RemainingEpochBudget(a.policy(), a.budgetSnapshot(), runtime.ChainHeight())
	return strings.Join([]string{
		"found=true",
		"id=" + strconv.FormatUint(a.ID, 10),
		"operator=" + a.Operator.String(),
		"agentAddr=" + a.AgentAddr.String(),
		"label=" + a.Label,
		"modelTag=" + a.ModelTag,
		"status=" + a.Status,
		"statusReason=" + a.StatusReason,
		"maxPerActionUgnot=" + strconv.FormatInt(a.MaxPerAction, 10),
		"maxPerEpochUgnot=" + strconv.FormatInt(a.MaxPerEpoch, 10),
		"epochBlocks=" + strconv.FormatInt(a.EpochBlocks, 10),
		"allowedTargets=" + a.AllowedTargets,
		"remainingEpochUgnot=" + strconv.FormatInt(rem, 10),
		"vaultBalanceUgnot=" + strconv.FormatInt(a.VaultBalance, 10),
		"totalDepositedUgnot=" + strconv.FormatInt(a.TotalDeposited, 10),
		"totalSpentUgnot=" + strconv.FormatInt(a.TotalSpent, 10),
		"totalWithdrawnUgnot=" + strconv.FormatInt(a.TotalWithdrawn, 10),
		"receiptCount=" + strconv.FormatUint(a.ReceiptCount, 10),
		"violations=" + strconv.FormatUint(a.Violations, 10),
	}, "\n")
}

// GetReceiptInfo returns machine-parseable key=value details for receiptID.
func GetReceiptInfo(receiptID uint64) string {
	r, exists := receiptsByID.Get(padID(receiptID)).(*actionReceipt)
	if !exists {
		return "found=false"
	}
	return strings.Join([]string{
		"found=true",
		"id=" + strconv.FormatUint(r.ID, 10),
		"agentID=" + strconv.FormatUint(r.AgentID, 10),
		"agentAddr=" + r.AgentAddr.String(),
		"actionKind=" + r.ActionKind,
		"targetRealm=" + r.TargetRealm,
		"inputHash=" + r.InputHash,
		"outputHash=" + r.OutputHash,
		"summary=" + r.Summary,
		"recipient=" + r.Recipient.String(),
		"spendUgnot=" + strconv.FormatInt(r.SpendAmount, 10),
		"blockHeight=" + strconv.FormatInt(r.BlockHeight, 10),
		"status=" + r.Status,
		"signedBySession=" + strconv.FormatBool(r.SignedBySession),
		"sessionPubKey=" + r.SessionPubKey.String(),
	}, "\n")
}

// ---- Internal guards and helpers ----

func requireDirectUserCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("ward: direct EOA MsgCall required")
	}
	return cur.Previous().Address()
}

func requireOperator(rec *agentRecord, caller address) {
	if rec.Operator != caller {
		panic("ward: caller is not the agent operator")
	}
}

func requireNoCoinsSent() {
	if len(unsafe.OriginSend()) > 0 {
		panic("ward: this call does not accept coins")
	}
}

func parseOptionalUgnotSend() int64 {
	coins := unsafe.OriginSend()
	if len(coins) == 0 {
		return 0
	}
	if len(coins) != 1 || coins[0].Denom != ugnotDenom || coins[0].Amount <= 0 {
		panic("ward: only a single positive ugnot coin may be sent")
	}
	return coins[0].Amount
}

func requirePositiveUgnotSend() int64 {
	amount := parseOptionalUgnotSend()
	if amount <= 0 {
		panic("ward: positive ugnot send required")
	}
	return amount
}

func mustGetAgent(agentID uint64) *agentRecord {
	rec, exists := agentsByID.Get(padID(agentID)).(*agentRecord)
	if !exists {
		panic("ward: agent not found")
	}
	return rec
}

func mustGetReceipt(receiptID uint64) *actionReceipt {
	rcpt, exists := receiptsByID.Get(padID(receiptID)).(*actionReceipt)
	if !exists {
		panic("ward: receipt not found")
	}
	return rcpt
}

func pauseAgentInternal(rec *agentRecord, reason string, height int64) {
	rec.Status = StatusPaused
	rec.StatusReason = reason
	rec.UpdatedHeight = height
	metrics.ActiveAgents--
	metrics.PausedAgents++
}

func validateBoundedText(raw string, minLen, maxLen int, field string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) < minLen {
		panic("ward: " + field + " is too short")
	}
	if len(trimmed) > maxLen {
		panic("ward: " + field + " exceeds max length")
	}
	return trimmed
}
