// Package mandate implements a Cross-Realm AI Agent Policy, Escalation & Audit
// Protocol on Gno.land. Owners fund ugnot vaults, assign deterministic spending
// mandates to agent addresses, review escalated actions, and enforce a 1-tx
// emergency freeze kill switch.
package mandate

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-terrakin009/policy"
)

var (
	ErrVaultNotFound        = errors.New("vault not found")
	ErrUnauthorized         = errors.New("caller is not vault owner")
	ErrNonUserFunding       = errors.New("funding requires a direct EOA call")
	ErrInvalidAmount        = errors.New("amount must be positive")
	ErrInsufficientBalance  = errors.New("insufficient vault balance")
	ErrVaultFrozen          = errors.New("vault is frozen")
	ErrMandateNotFound      = errors.New("mandate not found for agent")
	ErrEscalationNotFound   = errors.New("escalation not found")
	ErrEscalationResolved   = errors.New("escalation already resolved")
	ErrEscalationExpired    = errors.New("escalation has expired")
	ErrNotExpired           = errors.New("escalation has not expired yet")
	ErrInvalidTTL           = errors.New("escalation TTL must be >= 0")
	ErrCrossRealmCallerOnly = errors.New("AuthorizeAction must be called by another realm")
	ErrInvalidAgentIdentity = errors.New("agent does not match origin caller or calling realm")
)

// CreateVault creates a new ugnot custody vault owned by the direct EOA caller.
// Optional initial funding attached via -send is credited immediately.
func CreateVault(cur realm, label string) string {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic(ErrNonUserFunding)
	}
	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "Agent Vault"
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < 0 {
		panic(ErrInvalidAmount)
	}

	seq := vaultSeq.Next()
	vaultID := "v" + strconv.FormatUint(uint64(seq), 10)
	h := runtime.ChainHeight()

	v := &Vault{
		ID:                  vaultID,
		Label:               cleanLabel,
		Owner:               caller.Address(),
		Balance:             sent,
		TotalDeposited:      sent,
		CreatedHeight:       h,
		EscalationTTLBlocks: DefaultEscalationTTLBlocks,
		Mandates:            avl.NewTree(),
		Escalations:         avl.NewTree(),
		AuditLog:            avl.NewTree(),
	}

	vaults.Set(vaultID, v)
	vaultOrder = append(vaultOrder, vaultID)

	appendAudit(v, h, caller.Address(), cur.Address(), sent, "vault_create", "ADMIN_OK", "VAULT_CREATED", cleanLabel, "")
	chain.Emit("VaultCreated", "vault_id", vaultID, "owner", caller.Address().String(), "amount", strconv.FormatInt(sent, 10))
	return vaultID
}

// Deposit adds ugnot funds to an existing vault via direct EOA call.
func Deposit(cur realm, vaultID string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic(ErrNonUserFunding)
	}
	v := mustGetVault(vaultID)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic(ErrInvalidAmount)
	}

	newBal, ok := policy.SafeAddInt64(v.Balance, sent)
	if !ok {
		panic("vault balance overflow")
	}
	newDep, ok := policy.SafeAddInt64(v.TotalDeposited, sent)
	if !ok {
		panic("total deposited overflow")
	}
	v.Balance = newBal
	v.TotalDeposited = newDep

	h := runtime.ChainHeight()
	depMemo := "vault deposit"
	if caller.Address() == v.Owner {
		depMemo = "owner deposit"
	}
	appendAudit(v, h, caller.Address(), cur.Address(), sent, "vault_deposit", "ADMIN_OK", "DEPOSIT", depMemo, "")
	chain.Emit("VaultFunded", "vault_id", vaultID, "sender", caller.Address().String(), "amount", strconv.FormatInt(sent, 10))
}

// Withdraw returns unused ugnot from a vault back to the vault owner.
// Allowed even while frozen so an owner can always recover custody funds.
func Withdraw(cur realm, vaultID string, amount int64) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if amount <= 0 {
		panic(ErrInvalidAmount)
	}
	if v.Balance < amount {
		panic(ErrInsufficientBalance)
	}

	// Update balance before transfer (checks-effects-interactions).
	v.Balance -= amount
	h := runtime.ChainHeight()
	appendAudit(v, h, caller.Address(), v.Owner, amount, "vault_withdraw", "ADMIN_OK", "WITHDRAW", "owner withdrawal", "")

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), v.Owner, chain.NewCoins(chain.NewCoin("ugnot", amount)))

	chain.Emit("VaultWithdrawn", "vault_id", vaultID, "owner", v.Owner.String(), "amount", strconv.FormatInt(amount, 10))
}

// IssueMandate creates or updates a scoped spending policy for an agent address.
// Updating an existing mandate preserves its WindowTracker so rolling spend
// accounting cannot be reset by policy parameter changes.
func IssueMandate(
	cur realm,
	vaultID string,
	agent address,
	label string,
	autoMax int64,
	hardMax int64,
	windowBlocks int64,
	windowBudget int64,
	recipientsCSV string,
	actionsCSV string,
	escalateNewRecipient bool,
	expiryHeight int64,
) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if !agent.IsValid() {
		panic("invalid agent address")
	}

	recipients, err := policy.ParseAddressCSV(recipientsCSV)
	if err != nil {
		panic(err)
	}
	actions := policy.ParseTagsCSV(actionsCSV)

	p := policy.Policy{
		AutoApproveMax:       autoMax,
		HardCapMax:           hardMax,
		WindowBlocks:         windowBlocks,
		WindowBudget:         windowBudget,
		AllowedRecipients:    recipients,
		EscalateNewRecipient: escalateNewRecipient,
		AllowedActions:       actions,
		ExpiryHeight:         expiryHeight,
		Frozen:               false,
	}
	if err := p.Validate(); err != nil {
		panic(err)
	}

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "Agent"
	}

	h := runtime.ChainHeight()
	existing := getMandate(v, agent)
	if existing != nil {
		existing.Label = cleanLabel
		existing.Policy = p
		existing.Revoked = false
		existing.UpdatedHeight = h
		v.Mandates.Set(agent.String(), existing)
	} else {
		m := &AgentMandate{
			Agent:         agent,
			Label:         cleanLabel,
			Policy:        p,
			Tracker:       policy.NewWindowTracker(),
			Revoked:       false,
			CreatedHeight: h,
			UpdatedHeight: h,
		}
		v.Mandates.Set(agent.String(), m)
	}

	appendAudit(v, h, caller.Address(), agent, 0, "mandate_issue", "ADMIN_OK", "MANDATE_ISSUED", cleanLabel, "")
	chain.Emit("MandateIssued", "vault_id", vaultID, "agent", agent.String(), "hard_cap", strconv.FormatInt(hardMax, 10))
}

// RevokeMandate permanently disables an agent's mandate until re-issued by the owner.
func RevokeMandate(cur realm, vaultID string, agent address) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	m := getMandate(v, agent)
	if m == nil {
		panic(ErrMandateNotFound)
	}
	m.Revoked = true
	m.Policy.Frozen = true
	m.UpdatedHeight = runtime.ChainHeight()
	v.Mandates.Set(agent.String(), m)

	appendAudit(v, m.UpdatedHeight, caller.Address(), agent, 0, "mandate_revoke", "ADMIN_OK", "MANDATE_REVOKED", "agent revoked", "")
	chain.Emit("MandateRevoked", "vault_id", vaultID, "agent", agent.String())
}

// SetGuardian assigns or clears an optional watchtower guardian address.
// A guardian has strictly least-privilege pause authority: it may ONLY call
// EmergencyFreeze and can never move funds, unfreeze, approve escalations,
// or modify mandates. Pass an empty address ("") to clear the guardian.
func SetGuardian(cur realm, vaultID string, guardian address) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if guardian != "" && !guardian.IsValid() {
		panic("invalid guardian address")
	}
	v.Guardian = guardian
	h := runtime.ChainHeight()

	code := "GUARDIAN_UPDATED"
	memo := "watchtower guardian set"
	if guardian == "" {
		code = "GUARDIAN_CLEARED"
		memo = "watchtower guardian cleared"
	}
	appendAudit(v, h, caller.Address(), guardian, 0, "guardian_set", "ADMIN_OK", code, memo, "")
	chain.Emit("GuardianUpdated", "vault_id", vaultID, "guardian", guardian.String())
}

// SetEscalationTTL configures the expiry window (in blocks) for new pending
// escalations on this vault. Set 0 to disable expiry.
func SetEscalationTTL(cur realm, vaultID string, ttlBlocks int64) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if ttlBlocks < 0 {
		panic(ErrInvalidTTL)
	}
	v.EscalationTTLBlocks = ttlBlocks
	h := runtime.ChainHeight()
	appendAudit(v, h, caller.Address(), cur.Address(), ttlBlocks, "escalation_ttl", "ADMIN_OK", "TTL_UPDATED", "escalation TTL updated", "")
	chain.Emit("EscalationTTLUpdated", "vault_id", vaultID, "ttl_blocks", strconv.FormatInt(ttlBlocks, 10))
}

// EmergencyFreeze triggers a 1-tx kill switch across all agents in the vault.
// Callable by the vault owner OR the configured watchtower guardian.
func EmergencyFreeze(cur realm, vaultID string) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	isOwner := caller.Address() == v.Owner
	isGuardian := v.Guardian != "" && caller.Address() == v.Guardian
	if !isOwner && !isGuardian {
		panic(ErrUnauthorized)
	}
	v.Frozen = true
	totalFrozenEvents++

	h := runtime.ChainHeight()
	memo := "kill switch activated by owner"
	if !isOwner {
		memo = "kill switch activated by watchtower guardian"
	}
	appendAudit(v, h, caller.Address(), cur.Address(), 0, "emergency_freeze", "ADMIN_FREEZE", "VAULT_FROZEN", memo, "")
	chain.Emit("VaultFrozen", "vault_id", vaultID, "owner", v.Owner.String(), "actor", caller.Address().String())
}

// UnfreezeVault clears a vault-level freeze (individually revoked mandates remain revoked).
func UnfreezeVault(cur realm, vaultID string) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	v.Frozen = false

	h := runtime.ChainHeight()
	appendAudit(v, h, caller.Address(), cur.Address(), 0, "unfreeze", "ADMIN_OK", "VAULT_UNFROZEN", "vault resumed", "")
	chain.Emit("VaultUnfrozen", "vault_id", vaultID, "owner", caller.Address().String())
}

// ExecuteSpend is called by an agent address to spend ugnot from a vault.
// Outcomes:
//   - "ALLOW_INSTANT:<receiptID>" — executed immediately
//   - "ESCALATE_PENDING:<escID>" — parked in human approval queue
//   - "DENY:<reasonCode>" — blocked and logged with zero funds moved
func ExecuteSpend(cur realm, vaultID string, recipient address, amount int64, actionTag, memo string) string {
	caller := cur.Previous()
	agent := caller.Address()
	v := mustGetVault(vaultID)
	h := runtime.ChainHeight()
	tag := strings.TrimSpace(actionTag)
	if tag == "" {
		tag = "spend"
	}

	m := getMandate(v, agent)
	if m == nil {
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), "NO_MANDATE", memo, "")
		chain.Emit("SpendDenied", "vault_id", vaultID, "agent", agent.String(), "reason", "NO_MANDATE")
		return "DENY:NO_MANDATE"
	}

	eff := effectivePolicy(v, m)
	dec := policy.Evaluate(eff, m.Tracker, policy.Request{
		Recipient:     recipient,
		Amount:        amount,
		ActionTag:     tag,
		CurrentHeight: h,
	})

	switch dec.Outcome {
	case policy.OutcomeAllowInstant:
		if v.Balance < amount {
			appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), "INSUFFICIENT_VAULT_BALANCE", memo, "")
			chain.Emit("SpendDenied", "vault_id", vaultID, "agent", agent.String(), "reason", "INSUFFICIENT_VAULT_BALANCE")
			return "DENY:INSUFFICIENT_VAULT_BALANCE"
		}
		v.Balance -= amount
		if nextSpent, ok := policy.SafeAddInt64(v.TotalSpent, amount); ok {
			v.TotalSpent = nextSpent
		} else {
			v.TotalSpent = math.MaxInt64
		}
		if nextExec, ok := policy.SafeAddInt64(m.TotalExecuted, amount); ok {
			m.TotalExecuted = nextExec
		} else {
			m.TotalExecuted = math.MaxInt64
		}
		m.TxCount++
		m.Tracker.Record(h, amount, eff.WindowBlocks)
		v.Mandates.Set(agent.String(), m)

		receiptID := appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeAllowInstant), dec.ReasonCode, memo, "")
		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", amount)))

		chain.Emit("SpendExecuted", "vault_id", vaultID, "agent", agent.String(), "recipient", recipient.String(), "amount", strconv.FormatInt(amount, 10), "receipt", receiptID)
		return "ALLOW_INSTANT:" + receiptID

	case policy.OutcomeEscalatePending:
		if v.PendingCount >= MaxPendingEscalations {
			appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), "QUEUE_FULL", memo, "")
			chain.Emit("SpendDenied", "vault_id", vaultID, "agent", agent.String(), "reason", "QUEUE_FULL")
			return "DENY:QUEUE_FULL"
		}
		esc := createEscalation(v, h, agent, recipient, amount, tag, memo, dec.ReasonCode, "", true)
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeEscalatePending), dec.ReasonCode, memo+" [esc:"+esc.ID+"]", "")
		chain.Emit("SpendEscalated", "vault_id", vaultID, "esc_id", esc.ID, "agent", agent.String(), "amount", strconv.FormatInt(amount, 10), "reason", dec.ReasonCode)
		return "ESCALATE_PENDING:" + esc.ID

	default:
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), dec.ReasonCode, memo, "")
		chain.Emit("SpendDenied", "vault_id", vaultID, "agent", agent.String(), "reason", dec.ReasonCode)
		return "DENY:" + dec.ReasonCode
	}
}

// ApproveEscalation executes a pending escalation after human owner review.
func ApproveEscalation(cur realm, vaultID, escID string) string {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if v.Frozen {
		panic(ErrVaultFrozen)
	}
	esc := mustGetEscalation(v, escID)
	if esc.Status != StatusPending {
		panic(ErrEscalationResolved)
	}

	m := getMandate(v, esc.Agent)
	if m == nil {
		panic(ErrMandateNotFound)
	}
	if m.Revoked || m.Policy.Frozen {
		panic("agent mandate is revoked or frozen")
	}

	h := runtime.ChainHeight()
	if esc.ExpiresHeight > 0 && h > esc.ExpiresHeight {
		panic(ErrEscalationExpired)
	}
	if m.Policy.ExpiryHeight > 0 && h > m.Policy.ExpiryHeight {
		panic("mandate expired before approval")
	}
	if esc.IsVaultSpend && v.Balance < esc.Amount {
		panic(ErrInsufficientBalance)
	}
	if m.Policy.WindowBlocks > 0 && m.Policy.WindowBudget > 0 {
		used, ok := m.Tracker.SpentInWindow(h, m.Policy.WindowBlocks)
		if !ok {
			panic("window spend overflow")
		}
		proj, ok2 := policy.SafeAddInt64(used, esc.Amount)
		if !ok2 || proj > m.Policy.WindowBudget {
			panic("approval would exceed rolling window budget")
		}
	}

	esc.Status = StatusApproved
	esc.ResolvedHeight = h
	esc.ResolutionNote = "approved by owner"
	setEscalation(v, esc)
	if v.PendingCount > 0 {
		v.PendingCount--
	}

	if nextExec, ok := policy.SafeAddInt64(m.TotalExecuted, esc.Amount); ok {
		m.TotalExecuted = nextExec
	} else {
		m.TotalExecuted = math.MaxInt64
	}
	m.TxCount++
	m.Tracker.Record(h, esc.Amount, m.Policy.WindowBlocks)
	v.Mandates.Set(esc.Agent.String(), m)

	var receiptID string
	if esc.IsVaultSpend {
		v.Balance -= esc.Amount
		if nextSpent, ok := policy.SafeAddInt64(v.TotalSpent, esc.Amount); ok {
			v.TotalSpent = nextSpent
		} else {
			v.TotalSpent = math.MaxInt64
		}
		receiptID = appendAudit(v, h, caller.Address(), esc.Recipient, esc.Amount, esc.ActionTag, "APPROVED_EXECUTED", esc.ID, esc.Memo, esc.CallerRealm)

		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), esc.Recipient, chain.NewCoins(chain.NewCoin("ugnot", esc.Amount)))
	} else {
		receiptID = appendAudit(v, h, caller.Address(), esc.Recipient, esc.Amount, esc.ActionTag, "APPROVED_AUTH", esc.ID, esc.Memo, esc.CallerRealm)
	}

	chain.Emit("EscalationApproved", "vault_id", vaultID, "esc_id", esc.ID, "receipt", receiptID)
	return "APPROVED:" + receiptID
}

// RejectEscalation declines a pending escalation with zero coins moved.
func RejectEscalation(cur realm, vaultID, escID, note string) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	if caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	esc := mustGetEscalation(v, escID)
	if esc.Status != StatusPending {
		panic(ErrEscalationResolved)
	}

	h := runtime.ChainHeight()
	cleanNote := strings.TrimSpace(note)
	if cleanNote == "" {
		cleanNote = "rejected by owner"
	}
	esc.Status = StatusRejected
	esc.ResolvedHeight = h
	esc.ResolutionNote = cleanNote
	setEscalation(v, esc)
	if v.PendingCount > 0 {
		v.PendingCount--
	}

	appendAudit(v, h, caller.Address(), esc.Recipient, esc.Amount, esc.ActionTag, "ESCALATION_REJECTED", esc.ID, cleanNote, esc.CallerRealm)
	chain.Emit("EscalationRejected", "vault_id", vaultID, "esc_id", esc.ID)
}

// CancelEscalation lets the requesting agent or vault owner withdraw a pending
// escalation, freeing queue capacity with zero coins moved.
func CancelEscalation(cur realm, vaultID, escID string) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	esc := mustGetEscalation(v, escID)
	if caller.Address() != esc.Agent && caller.Address() != v.Owner {
		panic(ErrUnauthorized)
	}
	if esc.Status != StatusPending {
		panic(ErrEscalationResolved)
	}

	h := runtime.ChainHeight()
	note := "cancelled by agent"
	if caller.Address() == v.Owner {
		note = "cancelled by owner"
	}
	esc.Status = StatusCancelled
	esc.ResolvedHeight = h
	esc.ResolutionNote = note
	setEscalation(v, esc)
	if v.PendingCount > 0 {
		v.PendingCount--
	}

	appendAudit(v, h, caller.Address(), esc.Recipient, esc.Amount, esc.ActionTag, "ESCALATION_CANCELLED", esc.ID, note, esc.CallerRealm)
	chain.Emit("EscalationCancelled", "vault_id", vaultID, "esc_id", esc.ID, "actor", caller.Address().String())
}

// PruneExpiredEscalation allows any caller to mark an expired pending escalation
// as EXPIRED, freeing vault queue capacity once its TTL height has passed.
func PruneExpiredEscalation(cur realm, vaultID, escID string) {
	caller := cur.Previous()
	v := mustGetVault(vaultID)
	esc := mustGetEscalation(v, escID)
	if esc.Status != StatusPending {
		panic(ErrEscalationResolved)
	}
	h := runtime.ChainHeight()
	if esc.ExpiresHeight <= 0 || h <= esc.ExpiresHeight {
		panic(ErrNotExpired)
	}

	esc.Status = StatusExpired
	esc.ResolvedHeight = h
	esc.ResolutionNote = "expired after block " + strconv.FormatInt(esc.ExpiresHeight, 10)
	setEscalation(v, esc)
	if v.PendingCount > 0 {
		v.PendingCount--
	}

	appendAudit(v, h, caller.Address(), esc.Recipient, esc.Amount, esc.ActionTag, "ESCALATION_EXPIRED", esc.ID, esc.ResolutionNote, esc.CallerRealm)
	chain.Emit("EscalationExpired", "vault_id", vaultID, "esc_id", esc.ID)
}

// AuthorizeAction is the cross-realm policy enforcement hook imported by
// external Gno realms. It validates the calling realm + origin caller, evaluates
// the agent's mandate, consumes rolling window budget on ALLOW_INSTANT, and logs
// an AuditReceipt tagged with the calling realm path.
func AuthorizeAction(
	cur realm,
	vaultID string,
	agent address,
	recipient address,
	amount int64,
	actionTag string,
	memo string,
) (bool, string, string) {
	caller := cur.Previous()
	callerRealm := caller.PkgPath()
	if callerRealm == "" {
		panic(ErrCrossRealmCallerOnly)
	}
	if agent != unsafe.OriginCaller() && agent != caller.Address() {
		panic(ErrInvalidAgentIdentity)
	}

	v := mustGetVault(vaultID)
	h := runtime.ChainHeight()
	tag := strings.TrimSpace(actionTag)
	if tag == "" {
		tag = "cross_realm_action"
	}

	m := getMandate(v, agent)
	if m == nil {
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), "NO_MANDATE", memo, callerRealm)
		chain.Emit("ActionDenied", "vault_id", vaultID, "caller_realm", callerRealm, "reason", "NO_MANDATE")
		return false, string(policy.OutcomeDeny), "NO_MANDATE"
	}

	eff := effectivePolicy(v, m)
	dec := policy.Evaluate(eff, m.Tracker, policy.Request{
		Recipient:     recipient,
		Amount:        amount,
		ActionTag:     tag,
		CurrentHeight: h,
	})

	switch dec.Outcome {
	case policy.OutcomeAllowInstant:
		if nextExec, ok := policy.SafeAddInt64(m.TotalExecuted, amount); ok {
			m.TotalExecuted = nextExec
		} else {
			m.TotalExecuted = math.MaxInt64
		}
		m.TxCount++
		m.Tracker.Record(h, amount, eff.WindowBlocks)
		v.Mandates.Set(agent.String(), m)

		receiptID := appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeAllowInstant), dec.ReasonCode, memo, callerRealm)
		chain.Emit("ActionAuthorized", "vault_id", vaultID, "caller_realm", callerRealm, "agent", agent.String(), "receipt", receiptID)
		return true, string(policy.OutcomeAllowInstant), receiptID

	case policy.OutcomeEscalatePending:
		if v.PendingCount >= MaxPendingEscalations {
			appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), "QUEUE_FULL", memo, callerRealm)
			chain.Emit("ActionDenied", "vault_id", vaultID, "caller_realm", callerRealm, "reason", "QUEUE_FULL")
			return false, string(policy.OutcomeDeny), "QUEUE_FULL"
		}
		esc := createEscalation(v, h, agent, recipient, amount, tag, memo, dec.ReasonCode, callerRealm, false)
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeEscalatePending), dec.ReasonCode, memo+" [esc:"+esc.ID+"]", callerRealm)
		chain.Emit("ActionEscalated", "vault_id", vaultID, "caller_realm", callerRealm, "esc_id", esc.ID)
		return false, string(policy.OutcomeEscalatePending), esc.ID

	default:
		appendAudit(v, h, agent, recipient, amount, tag, string(policy.OutcomeDeny), dec.ReasonCode, memo, callerRealm)
		chain.Emit("ActionDenied", "vault_id", vaultID, "caller_realm", callerRealm, "reason", dec.ReasonCode)
		return false, string(policy.OutcomeDeny), dec.ReasonCode
	}
}

// MustAuthorizeAction is a convenience wrapper around AuthorizeAction that
// panics if the action is not immediately allowed, enabling 1-line guards in
// external realms.
func MustAuthorizeAction(cur realm, vaultID string, recipient address, amount int64, actionTag, memo string) string {
	allowed, outcome, detail := AuthorizeAction(cur, vaultID, unsafe.OriginCaller(), recipient, amount, actionTag, memo)
	if !allowed {
		panic(ufmt.Sprintf("mandate blocked action: %s (%s)", outcome, detail))
	}
	return detail
}

func mustGetVault(vaultID string) *Vault {
	raw := vaults.Get(vaultID)
	if raw == nil {
		panic(ErrVaultNotFound)
	}
	return raw.(*Vault)
}

func getMandate(v *Vault, agent address) *AgentMandate {
	if !agent.IsValid() {
		return nil
	}
	raw := v.Mandates.Get(agent.String())
	if raw == nil {
		return nil
	}
	return raw.(*AgentMandate)
}

func escTreeKey(escID string) (string, bool) {
	if !strings.HasPrefix(escID, "e") {
		return "", false
	}
	n, err := strconv.ParseUint(strings.TrimPrefix(escID, "e"), 10, 64)
	if err != nil || n == 0 {
		return "", false
	}
	return seqid.ID(n).String(), true
}

func setEscalation(v *Vault, esc *Escalation) {
	key, ok := escTreeKey(esc.ID)
	if !ok {
		panic(ErrEscalationNotFound)
	}
	v.Escalations.Set(key, esc)
}

func mustGetEscalation(v *Vault, escID string) *Escalation {
	key, ok := escTreeKey(escID)
	if !ok {
		panic(ErrEscalationNotFound)
	}
	raw := v.Escalations.Get(key)
	if raw == nil {
		panic(ErrEscalationNotFound)
	}
	return raw.(*Escalation)
}

func effectivePolicy(v *Vault, m *AgentMandate) policy.Policy {
	p := m.Policy
	if v.Frozen || m.Revoked {
		p.Frozen = true
	}
	return p
}

func createEscalation(
	v *Vault,
	height int64,
	agent address,
	recipient address,
	amount int64,
	actionTag string,
	memo string,
	reasonCode string,
	callerRealm string,
	isVaultSpend bool,
) *Escalation {
	seq := v.EscSeq.Next()
	escID := "e" + strconv.FormatUint(uint64(seq), 10)
	expires := int64(0)
	if v.EscalationTTLBlocks > 0 {
		if sum, ok := policy.SafeAddInt64(height, v.EscalationTTLBlocks); ok {
			expires = sum
		} else {
			expires = math.MaxInt64
		}
	}
	esc := &Escalation{
		ID:            escID,
		VaultID:       v.ID,
		Agent:         agent,
		Recipient:     recipient,
		Amount:        amount,
		ActionTag:     actionTag,
		Memo:          memo,
		ReasonCode:    reasonCode,
		CallerRealm:   callerRealm,
		IsVaultSpend:  isVaultSpend,
		Status:        StatusPending,
		CreatedHeight: height,
		ExpiresHeight: expires,
	}
	v.Escalations.Set(seq.String(), esc)
	v.PendingCount++
	totalEscalations++
	return esc
}

func appendAudit(
	v *Vault,
	height int64,
	actor address,
	recipient address,
	amount int64,
	actionTag string,
	outcome string,
	reasonCode string,
	memo string,
	callerRealm string,
) string {
	seq := v.AuditSeq.Next()
	receiptID := "a" + strconv.FormatUint(uint64(seq), 10)
	rec := &AuditReceipt{
		ID:          receiptID,
		VaultID:     v.ID,
		Height:      height,
		Actor:       actor,
		Recipient:   recipient,
		Amount:      amount,
		ActionTag:   actionTag,
		Outcome:     outcome,
		ReasonCode:  reasonCode,
		Memo:        memo,
		CallerRealm: callerRealm,
	}
	v.AuditLog.Set(seq.String(), rec)
	totalAuditCount++
	return receiptID
}
