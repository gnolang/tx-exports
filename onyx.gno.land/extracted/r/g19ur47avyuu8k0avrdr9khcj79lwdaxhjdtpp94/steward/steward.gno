// Package steward implements a non-custodial, policy-bounded treasury
// firewall, session-key guard, timelock escalation queue, and verifiable
// milestone escrow realm on Gno.land.
package steward

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math/overflow"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward/policy"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	DenomUgnot            = "ugnot"
	DefaultTimelockBlocks = int64(10)
	MaxLabelLen           = 80
	MaxMemoLen            = 240
)

// Proposal status constants.
const (
	ProposalPending  = "PENDING"
	ProposalExecuted = "EXECUTED"
	ProposalVetoed   = "VETOED"
)

// Event names emitted by Steward.
const (
	EventVaultCreated     = "StewardVaultCreated"
	EventDeposit          = "StewardDeposit"
	EventVaultFrozen      = "StewardVaultFrozen"
	EventVaultUnfrozen    = "StewardVaultUnfrozen"
	EventGuardianUpdated  = "StewardGuardianUpdated"
	EventOwnerWithdraw    = "StewardOwnerWithdraw"
	EventMandateCreated   = "StewardMandateCreated"
	EventMandateRevoked   = "StewardMandateRevoked"
	EventSpendExecuted    = "StewardSpendExecuted"
	EventProposalQueued   = "StewardProposalQueued"
	EventProposalExecuted = "StewardProposalExecuted"
	EventProposalVetoed   = "StewardProposalVetoed"
)

// Vault holds isolated per-vault balances, ownership, guardian circuit-breaker,
// and linked mandate/escrow indices.
type Vault struct {
	ID                    uint64
	Label                 string
	Ownership             *ownable.Ownable
	Guardian              address
	Frozen                bool
	DefaultTimelockBlocks int64
	Available             int64
	EscrowLocked          int64
	TimelockLocked        int64
	TotalDeposited        int64
	TotalSpent            int64
	CreatedHeight         int64
	MandateIDs            []uint64
	EscrowIDs             []uint64
	ProposalIDs           []uint64
}

// Mandate binds a delegate (EOA, session-key user, or autonomous realm) to a
// policy.Rule and rolling WindowTracker on a specific Vault.
type Mandate struct {
	ID            uint64
	VaultID       uint64
	Delegate      address
	Label         string
	Rule          policy.Rule
	Tracker       *policy.WindowTracker
	Revoked       bool
	CreatedHeight int64
}

// QueuedProposal represents a spend that exceeded TimelockThreshold and must
// wait DefaultTimelockBlocks before execution unless vetoed by Owner/Guardian.
type QueuedProposal struct {
	ID                 uint64
	VaultID            uint64
	MandateID          uint64
	Proposer           address
	To                 address
	Amount             int64
	Memo               string
	QueuedHeight       int64
	ExecuteAfterHeight int64
	Status             string
	ResolvedBy         address
	VetoReason         string
}

// AuditEntry records immutable protocol-level activity for gnoweb & queries.
type AuditEntry struct {
	ID      uint64
	VaultID uint64
	Height  int64
	Kind    string
	Actor   address
	Target  string
	Amount  int64
	Summary string
}

var (
	vaultSeq    seqid.ID
	mandateSeq  seqid.ID
	proposalSeq seqid.ID
	escrowSeq   seqid.ID
	auditSeq    seqid.ID

	vaults    = avl.NewTree() // seqid.ID(id).String() -> *Vault
	mandates  = avl.NewTree() // seqid.ID(id).String() -> *Mandate
	proposals = avl.NewTree() // seqid.ID(id).String() -> *QueuedProposal
	escrows   = avl.NewTree() // seqid.ID(id).String() -> *Escrow
	audits    = avl.NewTree() // seqid.ID(id).String() -> *AuditEntry

	totalTrackedUgnot int64
	totalDisbursed    int64
)

// CreateVault creates a new isolated Steward vault owned by the immediate caller.
// Optional initial ugnot may be attached via -send (requires direct EOA call).
func CreateVault(cur realm, label string, guardian address, defaultTimelockBlocks int64) uint64 {
	assertLiveRealm(cur)
	owner := cur.Previous().Address()
	if !owner.IsValid() {
		panic("steward: invalid caller address")
	}
	label = strings.TrimSpace(label)
	if label == "" || len(label) > MaxLabelLen {
		panic("steward: label must be 1..80 characters")
	}
	if guardian != "" && !guardian.IsValid() {
		panic("steward: invalid guardian address")
	}
	if defaultTimelockBlocks < 0 {
		panic("steward: defaultTimelockBlocks cannot be negative")
	}
	if defaultTimelockBlocks == 0 {
		defaultTimelockBlocks = DefaultTimelockBlocks
	}

	initialDeposit := collectOriginDeposit(cur, false)

	id := uint64(vaultSeq.Next())
	v := &Vault{
		ID:                    id,
		Label:                 label,
		Ownership:             ownable.NewWithAddress(owner),
		Guardian:              guardian,
		DefaultTimelockBlocks: defaultTimelockBlocks,
		Available:             initialDeposit,
		TotalDeposited:        initialDeposit,
		CreatedHeight:         runtime.ChainHeight(),
	}
	vaults.Set(seqid.ID(id).String(), v)

	if initialDeposit > 0 {
		totalTrackedUgnot = overflow.Add64p(totalTrackedUgnot, initialDeposit)
	}

	recordAudit(id, "VAULT_CREATED", owner, guardian.String(), initialDeposit, label)
	chain.Emit(EventVaultCreated,
		"vault_id", strconv.FormatUint(id, 10),
		"owner", owner.String(),
		"guardian", guardian.String(),
		"deposit_ugnot", strconv.FormatInt(initialDeposit, 10),
	)
	return id
}

// Deposit adds ugnot to an existing vault via direct user call (-send).
func Deposit(cur realm, vaultID uint64) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	amt := collectOriginDeposit(cur, true)

	v.Available = overflow.Add64p(v.Available, amt)
	v.TotalDeposited = overflow.Add64p(v.TotalDeposited, amt)
	totalTrackedUgnot = overflow.Add64p(totalTrackedUgnot, amt)

	caller := cur.Previous().Address()
	recordAudit(vaultID, "DEPOSIT", caller, v.Label, amt, "Deposited ugnot to vault")
	chain.Emit(EventDeposit,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"from", caller.String(),
		"amount_ugnot", strconv.FormatInt(amt, 10),
		"available_ugnot", strconv.FormatInt(v.Available, 10),
	)
}

// FreezeVault trips the emergency circuit breaker on a vault.
// Callable by either the Vault Owner or the Vault Guardian.
func FreezeVault(cur realm, vaultID uint64) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if !v.Ownership.OwnedBy(caller) && caller != v.Guardian {
		panic("steward: only owner or guardian may freeze vault")
	}
	if v.Frozen {
		panic("steward: vault already frozen")
	}
	v.Frozen = true
	recordAudit(vaultID, "VAULT_FROZEN", caller, v.Label, 0, "Emergency circuit breaker tripped")
	chain.Emit(EventVaultFrozen,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"by", caller.String(),
	)
}

// UnfreezeVault clears the emergency freeze. Callable ONLY by Vault Owner.
func UnfreezeVault(cur realm, vaultID uint64) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if !v.Frozen {
		panic("steward: vault is not frozen")
	}
	v.Frozen = false
	recordAudit(vaultID, "VAULT_UNFROZEN", caller, v.Label, 0, "Vault circuit breaker cleared by owner")
	chain.Emit(EventVaultUnfrozen,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"by", caller.String(),
	)
}

// SetGuardian updates the Guardian address for a vault (Owner only).
func SetGuardian(cur realm, vaultID uint64, guardian address) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if guardian != "" && !guardian.IsValid() {
		panic("steward: invalid guardian address")
	}
	v.Guardian = guardian
	recordAudit(vaultID, "GUARDIAN_SET", caller, guardian.String(), 0, "Updated vault guardian")
	chain.Emit(EventGuardianUpdated,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"guardian", guardian.String(),
	)
}

// TransferVaultOwnership transfers ownership of vaultID to newOwner (Owner only).
func TransferVaultOwnership(cur realm, vaultID uint64, newOwner address) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if err := v.Ownership.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err.Error())
	}
	recordAudit(vaultID, "OWNERSHIP_TRANSFER", caller, newOwner.String(), 0, "Vault ownership transferred")
}

// WithdrawOwner allows the Vault Owner to withdraw available (unlocked) ugnot
// when the vault is not frozen.
func WithdrawOwner(cur realm, vaultID uint64, to address, amount int64) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if !to.IsValid() {
		panic("steward: invalid recipient address")
	}
	if amount <= 0 {
		panic("steward: amount must be positive")
	}
	if amount > v.Available {
		panic("steward: insufficient available vault balance")
	}

	// Checks-Effects-Interactions
	v.Available = overflow.Sub64p(v.Available, amount)
	v.TotalSpent = overflow.Add64p(v.TotalSpent, amount)
	totalTrackedUgnot = overflow.Sub64p(totalTrackedUgnot, amount)
	totalDisbursed = overflow.Add64p(totalDisbursed, amount)

	sendUgnot(cur, to, amount)

	recordAudit(vaultID, "OWNER_WITHDRAW", caller, to.String(), amount, "Owner withdrawal")
	chain.Emit(EventOwnerWithdraw,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"to", to.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
}

// CreateMandate creates a policy-bounded spending mandate on vaultID for delegate.
func CreateMandate(
	cur realm,
	vaultID uint64,
	delegate address,
	label string,
	maxPerTx int64,
	windowCap int64,
	windowBlocks int64,
	maxTxsPerWindow int64,
	timelockThreshold int64,
	expiryHeight int64,
	destMode uint8,
	allowlistCSV string,
	denylistCSV string,
	sessionMode uint8,
	sessionPerTxCap int64,
	sessionTotalCap int64,
) uint64 {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)

	if !delegate.IsValid() {
		panic("steward: invalid delegate address")
	}
	label = strings.TrimSpace(label)
	if label == "" || len(label) > MaxLabelLen {
		panic("steward: mandate label must be 1..80 characters")
	}

	allowlist, err := policy.ParseAddressCSV(allowlistCSV)
	if err != nil {
		panic(err.Error())
	}
	denylist, err := policy.ParseAddressCSV(denylistCSV)
	if err != nil {
		panic(err.Error())
	}

	rule := policy.Rule{
		MaxPerTx:          maxPerTx,
		WindowCap:         windowCap,
		WindowBlocks:      windowBlocks,
		MaxTxsPerWindow:   maxTxsPerWindow,
		TimelockThreshold: timelockThreshold,
		ExpiryHeight:      expiryHeight,
		DestMode:          destMode,
		Allowlist:         allowlist,
		Denylist:          denylist,
		SessionMode:       sessionMode,
		SessionPerTxCap:   sessionPerTxCap,
		SessionTotalCap:   sessionTotalCap,
	}
	if err := rule.Validate(); err != nil {
		panic(err.Error())
	}

	mid := uint64(mandateSeq.Next())
	h := runtime.ChainHeight()
	m := &Mandate{
		ID:            mid,
		VaultID:       vaultID,
		Delegate:      delegate,
		Label:         label,
		Rule:          rule,
		Tracker:       policy.NewWindowTracker(h),
		CreatedHeight: h,
	}
	mandates.Set(seqid.ID(mid).String(), m)
	v.MandateIDs = append(v.MandateIDs, mid)

	recordAudit(vaultID, "MANDATE_CREATED", caller, delegate.String(), windowCap, label)
	chain.Emit(EventMandateCreated,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"mandate_id", strconv.FormatUint(mid, 10),
		"delegate", delegate.String(),
		"max_per_tx", strconv.FormatInt(maxPerTx, 10),
		"window_cap", strconv.FormatInt(windowCap, 10),
	)
	return mid
}

// RevokeMandate permanently disables a mandate. Callable by Owner or Guardian.
func RevokeMandate(cur realm, vaultID uint64, mandateID uint64) {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	m := mustMandate(mandateID)
	if m.VaultID != vaultID {
		panic("steward: mandate does not belong to vault")
	}
	caller := cur.Previous().Address()
	if !v.Ownership.OwnedBy(caller) && caller != v.Guardian {
		panic("steward: only owner or guardian may revoke mandate")
	}
	if m.Revoked {
		panic("steward: mandate already revoked")
	}
	m.Revoked = true

	recordAudit(vaultID, "MANDATE_REVOKED", caller, m.Delegate.String(), 0, m.Label)
	chain.Emit(EventMandateRevoked,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"mandate_id", strconv.FormatUint(mandateID, 10),
		"by", caller.String(),
	)
}

// Spend executes a delegated spend against vaultID under mandateID.
// Works seamlessly for EOA delegates (including session-key txs) and for
// autonomous consumer realms calling via cross(cur).
//
// Returns 0 if executed immediately, or a non-zero proposalID if escalated
// to the timelock queue. Panics if frozen, revoked, unauthorized, or policy-denied.
func Spend(cur realm, vaultID uint64, mandateID uint64, to address, amount int64, memo string) uint64 {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	m := mustMandate(mandateID)
	if m.VaultID != vaultID {
		panic("steward: mandate does not belong to vault")
	}
	caller := cur.Previous().Address()
	if caller != m.Delegate {
		panic("steward: caller is not mandate delegate")
	}
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if m.Revoked {
		panic("steward: mandate is revoked")
	}
	if len(memo) > MaxMemoLen {
		panic("steward: memo exceeds 240 chars")
	}
	if amount <= 0 {
		panic("steward: amount must be positive")
	}
	if amount > v.Available {
		panic("steward: insufficient available vault balance")
	}

	h := runtime.ChainHeight()
	nowUnix := time.Now().Unix()
	sess := policy.CurrentSessionContext()
	dec := m.Tracker.Evaluate(m.Rule, to, amount, h, nowUnix, sess)
	if !dec.Allowed {
		panic("steward: spend blocked: " + dec.Reason)
	}

	if dec.Action == policy.ActionTimelock {
		// Reserve balance & record window quota before queueing.
		v.Available = overflow.Sub64p(v.Available, amount)
		v.TimelockLocked = overflow.Add64p(v.TimelockLocked, amount)
		m.Tracker.Record(m.Rule, amount, h, sess)

		pid := uint64(proposalSeq.Next())
		execAfter := overflow.Add64p(h, v.DefaultTimelockBlocks)
		p := &QueuedProposal{
			ID:                 pid,
			VaultID:            vaultID,
			MandateID:          mandateID,
			Proposer:           caller,
			To:                 to,
			Amount:             amount,
			Memo:               memo,
			QueuedHeight:       h,
			ExecuteAfterHeight: execAfter,
			Status:             ProposalPending,
		}
		proposals.Set(seqid.ID(pid).String(), p)
		v.ProposalIDs = append(v.ProposalIDs, pid)

		recordAudit(vaultID, "SPEND_QUEUED", caller, to.String(), amount, memo)
		chain.Emit(EventProposalQueued,
			"proposal_id", strconv.FormatUint(pid, 10),
			"vault_id", strconv.FormatUint(vaultID, 10),
			"mandate_id", strconv.FormatUint(mandateID, 10),
			"to", to.String(),
			"amount_ugnot", strconv.FormatInt(amount, 10),
			"execute_after", strconv.FormatInt(execAfter, 10),
		)
		return pid
	}

	// Immediate execution: CEI state updates first, then Banker transfer.
	v.Available = overflow.Sub64p(v.Available, amount)
	v.TotalSpent = overflow.Add64p(v.TotalSpent, amount)
	totalTrackedUgnot = overflow.Sub64p(totalTrackedUgnot, amount)
	totalDisbursed = overflow.Add64p(totalDisbursed, amount)
	m.Tracker.Record(m.Rule, amount, h, sess)

	sendUgnot(cur, to, amount)

	recordAudit(vaultID, "SPEND_EXECUTED", caller, to.String(), amount, memo)
	chain.Emit(EventSpendExecuted,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"mandate_id", strconv.FormatUint(mandateID, 10),
		"delegate", caller.String(),
		"to", to.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
	return 0
}

// ExecuteQueuedSpend executes a timelocked spend proposal after ExecuteAfterHeight.
// Callable by the Vault Owner or the Mandate Delegate.
func ExecuteQueuedSpend(cur realm, proposalID uint64) {
	assertLiveRealm(cur)
	p := mustProposal(proposalID)
	v := mustVault(p.VaultID)
	m := mustMandate(p.MandateID)
	caller := cur.Previous().Address()
	if !v.Ownership.OwnedBy(caller) && caller != m.Delegate {
		panic("steward: only owner or delegate may execute proposal")
	}
	if p.Status != ProposalPending {
		panic("steward: proposal is not pending")
	}
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if m.Revoked {
		panic("steward: mandate is revoked")
	}
	h := runtime.ChainHeight()
	if h < p.ExecuteAfterHeight {
		panic("steward: timelock not elapsed yet")
	}

	p.Status = ProposalExecuted
	p.ResolvedBy = caller
	v.TimelockLocked = overflow.Sub64p(v.TimelockLocked, p.Amount)
	v.TotalSpent = overflow.Add64p(v.TotalSpent, p.Amount)
	totalTrackedUgnot = overflow.Sub64p(totalTrackedUgnot, p.Amount)
	totalDisbursed = overflow.Add64p(totalDisbursed, p.Amount)

	sendUgnot(cur, p.To, p.Amount)

	recordAudit(p.VaultID, "PROPOSAL_EXECUTED", caller, p.To.String(), p.Amount, p.Memo)
	chain.Emit(EventProposalExecuted,
		"proposal_id", strconv.FormatUint(proposalID, 10),
		"vault_id", strconv.FormatUint(p.VaultID, 10),
		"to", p.To.String(),
		"amount_ugnot", strconv.FormatInt(p.Amount, 10),
	)
}

// VetoQueuedSpend cancels a pending timelock proposal and returns its reserved
// balance to Vault.Available. Callable by Owner or Guardian.
func VetoQueuedSpend(cur realm, proposalID uint64, reason string) {
	assertLiveRealm(cur)
	p := mustProposal(proposalID)
	v := mustVault(p.VaultID)
	caller := cur.Previous().Address()
	if !v.Ownership.OwnedBy(caller) && caller != v.Guardian {
		panic("steward: only owner or guardian may veto proposal")
	}
	if p.Status != ProposalPending {
		panic("steward: proposal is not pending")
	}
	reason = strings.TrimSpace(reason)
	if len(reason) > MaxMemoLen {
		panic("steward: veto reason exceeds 240 chars")
	}

	p.Status = ProposalVetoed
	p.ResolvedBy = caller
	p.VetoReason = reason
	v.TimelockLocked = overflow.Sub64p(v.TimelockLocked, p.Amount)
	v.Available = overflow.Add64p(v.Available, p.Amount)

	recordAudit(p.VaultID, "PROPOSAL_VETOED", caller, p.To.String(), p.Amount, reason)
	chain.Emit(EventProposalVetoed,
		"proposal_id", strconv.FormatUint(proposalID, 10),
		"vault_id", strconv.FormatUint(p.VaultID, 10),
		"by", caller.String(),
		"reason", reason,
	)
}

// QuoteSpend performs a read-only policy pre-flight simulation and returns JSON.
func QuoteSpend(vaultID uint64, mandateID uint64, caller address, to address, amount int64) string {
	v := getVault(vaultID)
	if v == nil {
		return quoteJSON(false, policy.ActionDeny, "vault not found", 0, 0, -1, 0, 0)
	}
	m := getMandate(mandateID)
	if m == nil || m.VaultID != vaultID {
		return quoteJSON(false, policy.ActionDeny, "mandate not found for vault", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	if v.Frozen {
		return quoteJSON(false, policy.ActionDeny, "vault is frozen", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	if m.Revoked {
		return quoteJSON(false, policy.ActionDeny, "mandate is revoked", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	if caller != m.Delegate {
		return quoteJSON(false, policy.ActionDeny, "caller is not mandate delegate", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	if amount <= 0 {
		return quoteJSON(false, policy.ActionDeny, "amount must be positive", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	if amount > v.Available {
		return quoteJSON(false, policy.ActionDeny, "insufficient available vault balance", v.Available, 0, -1, 0, v.DefaultTimelockBlocks)
	}
	dec := m.Tracker.EvaluateLive(m.Rule, to, amount)
	return quoteJSON(dec.Allowed, dec.Action, dec.Reason, v.Available, dec.WindowRemaining, dec.SessionRemaining, dec.ResetsInBlocks, v.DefaultTimelockBlocks)
}

// VaultJSON returns a deterministic machine-readable JSON snapshot for vaultID.
func VaultJSON(vaultID uint64) string {
	v := getVault(vaultID)
	if v == nil {
		return `{"error":"vault not found"}`
	}
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(v.ID, 10))
	sb.WriteString(`,"label":"`)
	sb.WriteString(escapeJSON(v.Label))
	sb.WriteString(`","owner":"`)
	sb.WriteString(v.Ownership.Owner().String())
	sb.WriteString(`","guardian":"`)
	sb.WriteString(v.Guardian.String())
	sb.WriteString(`","frozen":`)
	sb.WriteString(boolStr(v.Frozen))
	sb.WriteString(`,"available_ugnot":`)
	sb.WriteString(strconv.FormatInt(v.Available, 10))
	sb.WriteString(`,"escrow_locked_ugnot":`)
	sb.WriteString(strconv.FormatInt(v.EscrowLocked, 10))
	sb.WriteString(`,"timelock_locked_ugnot":`)
	sb.WriteString(strconv.FormatInt(v.TimelockLocked, 10))
	sb.WriteString(`,"total_deposited_ugnot":`)
	sb.WriteString(strconv.FormatInt(v.TotalDeposited, 10))
	sb.WriteString(`,"total_spent_ugnot":`)
	sb.WriteString(strconv.FormatInt(v.TotalSpent, 10))
	sb.WriteString(`,"timelock_blocks":`)
	sb.WriteString(strconv.FormatInt(v.DefaultTimelockBlocks, 10))
	sb.WriteString(`,"mandates_count":`)
	sb.WriteString(strconv.Itoa(len(v.MandateIDs)))
	sb.WriteString(`,"escrows_count":`)
	sb.WriteString(strconv.Itoa(len(v.EscrowIDs)))
	sb.WriteString(`,"proposals_count":`)
	sb.WriteString(strconv.Itoa(len(v.ProposalIDs)))
	sb.WriteString(`}`)
	return sb.String()
}

// --- Internal helpers ---

func assertLiveRealm(cur realm) {
	if !cur.IsCurrent() {
		panic("steward: invalid realm token")
	}
}

func collectOriginDeposit(cur realm, required bool) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		if required {
			panic("steward: must attach ugnot via -send")
		}
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("steward: coin deposit requires direct user call (maketx call)")
	}
	for _, c := range sent {
		if c.Denom != DenomUgnot {
			panic("steward: only ugnot denom is accepted")
		}
		if c.Amount < 0 {
			panic("steward: negative coin amount")
		}
	}
	amt := sent.AmountOf(DenomUgnot)
	if required && amt <= 0 {
		panic("steward: deposit amount must be positive ugnot")
	}
	if amt > 0 {
		// Verify canonical OriginSend banker & physical bank solvency.
		b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		realmBal := b.GetCoin(cur.Address(), DenomUgnot)
		needed := overflow.Add64p(totalTrackedUgnot, amt)
		if realmBal < needed {
			panic("steward: realm bank balance below tracked deposit")
		}
	}
	return amt
}

func sendUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
}

func getVault(id uint64) *Vault {
	v := vaults.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*Vault)
}

func mustVault(id uint64) *Vault {
	v := getVault(id)
	if v == nil {
		panic("steward: vault not found")
	}
	return v
}

func getMandate(id uint64) *Mandate {
	v := mandates.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*Mandate)
}

func mustMandate(id uint64) *Mandate {
	m := getMandate(id)
	if m == nil {
		panic("steward: mandate not found")
	}
	return m
}

func getProposal(id uint64) *QueuedProposal {
	v := proposals.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*QueuedProposal)
}

func mustProposal(id uint64) *QueuedProposal {
	p := getProposal(id)
	if p == nil {
		panic("steward: proposal not found")
	}
	return p
}

func recordAudit(vaultID uint64, kind string, actor address, target string, amount int64, summary string) {
	aid := uint64(auditSeq.Next())
	entry := &AuditEntry{
		ID:      aid,
		VaultID: vaultID,
		Height:  runtime.ChainHeight(),
		Kind:    kind,
		Actor:   actor,
		Target:  target,
		Amount:  amount,
		Summary: summary,
	}
	audits.Set(seqid.ID(aid).String(), entry)
}

func quoteJSON(allowed bool, action string, reason string, avail int64, winRem int64, sessRem int64, resetsIn int64, tlBlocks int64) string {
	var sb strings.Builder
	sb.WriteString(`{"allowed":`)
	sb.WriteString(boolStr(allowed))
	sb.WriteString(`,"action":"`)
	sb.WriteString(escapeJSON(action))
	sb.WriteString(`","reason":"`)
	sb.WriteString(escapeJSON(reason))
	sb.WriteString(`","vault_available_ugnot":`)
	sb.WriteString(strconv.FormatInt(avail, 10))
	sb.WriteString(`,"window_remaining_ugnot":`)
	sb.WriteString(strconv.FormatInt(winRem, 10))
	sb.WriteString(`,"session_remaining_ugnot":`)
	sb.WriteString(strconv.FormatInt(sessRem, 10))
	sb.WriteString(`,"resets_in_blocks":`)
	sb.WriteString(strconv.FormatInt(resetsIn, 10))
	sb.WriteString(`,"timelock_blocks":`)
	sb.WriteString(strconv.FormatInt(tlBlocks, 10))
	sb.WriteString(`}`)
	return sb.String()
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func escapeJSON(s string) string {
	var sb strings.Builder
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
				sb.WriteByte(' ')
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}
