// Package agentvault is a spend-mandate vault for AI agents on Gno.land.
//
// The owner deposits ugnot and sets a mandate: a per-transaction cap, a
// daily (rolling block-window) cap, an allowlist of named payees, and a
// mandate expiry height. An agent address proposes spends; this realm's
// deterministic code allows or refuses each one. Every refusal is recorded
// in realm state and emitted as an event, so a refused drain attempt is a
// permanent, public, transaction-backed record — not a log line on a
// server the agent operator controls.
//
// The model proposes; the realm refuses. The agent key can be fully
// compromised and the worst case is a pile of refusal records: extraction
// outside the mandate is impossible by construction, because the only
// code path that moves coins checks the mandate first, in this file.
//
// Cap changes are asymmetric for safety: tightening a mandate (lower caps,
// shorter expiry, removing a payee) takes effect immediately; loosening
// one (raising a cap, extending expiry) is queued and only takes effect
// CapDelayBlocks later, giving the owner a window to notice a hostile
// change. Only the owner can change the mandate or the payee list.
package agentvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// DenomUgnot is the only denom this vault holds.
const DenomUgnot = "ugnot"

// CapDelayBlocks is how long a loosening mandate change waits before it
// takes effect (~6 minutes at Onyx's ~3.5s block time).
const CapDelayBlocks int64 = 100

// dayBlocks is the length of the "daily" cap window in blocks
// (~24h at ~3.5s/block). It is a var so tests can shrink the window.
var dayBlocks int64 = 24685

// Refusal reasons. Stable strings: clients and the demo script match on
// these, and they appear verbatim in events and in Render.
const (
	ReasonNoMandate           = "no_mandate"
	ReasonMandateExpired      = "mandate_expired"
	ReasonPayeeNotAllowed     = "payee_not_allowed"
	ReasonPerTxCapExceeded    = "per_tx_cap_exceeded"
	ReasonDailyCapExceeded    = "daily_cap_exceeded"
	ReasonInsufficientBalance = "insufficient_balance"
	ReasonInvalidAmount       = "invalid_amount"
)

// Spend is one executed agent spend.
type Spend struct {
	ID     int64
	Height int64
	Unix   int64
	To     address
	Amount int64
	Memo   string
}

// Refusal is one refused agent spend attempt. Refusals are the product:
// a compromised agent leaves evidence, not losses.
type Refusal struct {
	ID     int64
	Height int64
	Unix   int64
	To     address
	Amount int64
	Reason string
	Memo   string
}

var (
	initialized bool
	owner       address
	agent       address
	realmAddr   address
	realmPath   string

	mandateSet   bool
	perTxCap     int64
	dailyCap     int64
	expiryHeight int64

	pendingSet       bool
	pendingPerTxCap  int64
	pendingDailyCap  int64
	pendingExpiry    int64
	pendingAgent     address
	pendingEffective int64

	windowStart   int64
	spentInWindow int64

	payeeAddrs []address
	payeeNames map[string]string

	spends   []Spend
	refusals []Refusal

	totalDeposited int64
	totalSpent     int64
	totalWithdrawn int64
	totalRefused   int64 // sum of refused amounts
)

// ---------------------------------------------------------------------------
// Setup and mandate management (owner only)
// ---------------------------------------------------------------------------

// Initialize claims the vault for the caller and names the agent address.
// It can be called exactly once. The deployer calls it immediately after
// deploying; from then on only the owner can change anything.
func Initialize(cur realm, agentAddr address) {
	if initialized {
		panic("agentvault: already initialized")
	}
	caller := cur.Previous().Address()
	if !cur.Previous().IsUserCall() {
		panic("agentvault: Initialize requires a direct user call")
	}
	if agentAddr.String() == "" {
		panic("agentvault: agent address must not be empty")
	}
	rememberRealm(cur)
	initialized = true
	owner = caller
	agent = agentAddr
	chain.Emit("Initialized", "owner", owner.String(), "agent", agent.String())
}

// SetMandate sets the spend mandate. Only the owner may call it.
//
// The first mandate applies immediately. Later changes that only tighten
// (caps down or equal, expiry earlier or equal, same agent) apply
// immediately. Any loosening (a higher cap, a later expiry, or a new
// agent) is queued as pending and takes effect CapDelayBlocks later via
// ApplyPendingMandate (also applied lazily at the start of ProposeSpend).
func SetMandate(cur realm, agentAddr address, newPerTxCap, newDailyCap, newExpiryHeight int64) {
	requireOwner(cur)
	if newPerTxCap <= 0 || newDailyCap <= 0 {
		panic("agentvault: caps must be positive")
	}
	if newPerTxCap > newDailyCap {
		panic("agentvault: per-tx cap must not exceed daily cap")
	}
	if agentAddr.String() == "" {
		panic("agentvault: agent address must not be empty")
	}
	h := runtime.ChainHeight()

	if !mandateSet {
		applyMandate(agentAddr, newPerTxCap, newDailyCap, newExpiryHeight, h)
		chain.Emit("MandateSet", "agent", agent.String(),
			"perTxCap", itoa(perTxCap), "dailyCap", itoa(dailyCap),
			"expiryHeight", itoa(expiryHeight))
		return
	}

	loosening := agentAddr != agent ||
		newPerTxCap > perTxCap ||
		newDailyCap > dailyCap ||
		newExpiryHeight > expiryHeight

	if !loosening {
		applyMandate(agentAddr, newPerTxCap, newDailyCap, newExpiryHeight, h)
		pendingSet = false
		chain.Emit("MandateSet", "agent", agent.String(),
			"perTxCap", itoa(perTxCap), "dailyCap", itoa(dailyCap),
			"expiryHeight", itoa(expiryHeight))
		return
	}

	pendingSet = true
	pendingAgent = agentAddr
	pendingPerTxCap = newPerTxCap
	pendingDailyCap = newDailyCap
	pendingExpiry = newExpiryHeight
	pendingEffective = h + CapDelayBlocks
	chain.Emit("MandatePending", "agent", agentAddr.String(),
		"perTxCap", itoa(newPerTxCap), "dailyCap", itoa(newDailyCap),
		"expiryHeight", itoa(newExpiryHeight),
		"effectiveHeight", itoa(pendingEffective))
}

// ApplyPendingMandate applies a queued loosening change once its delay
// has elapsed. Anyone may call it; it can only ever apply what the owner
// already queued. Returns true if a mandate was applied.
func ApplyPendingMandate(cur realm) bool {
	rememberRealm(cur)
	return applyPendingIfDue(runtime.ChainHeight())
}

// AddPayee adds a named payee to the allowlist. Owner only. The name is
// what makes the allowlist human-auditable in Render ("vendor:api-credits"
// rather than a bare address).
func AddPayee(cur realm, payee address, name string) {
	requireOwner(cur)
	if payee.String() == "" {
		panic("agentvault: payee address must not be empty")
	}
	if payeeNames == nil {
		payeeNames = make(map[string]string)
	}
	if _, exists := payeeNames[payee.String()]; !exists {
		payeeAddrs = append(payeeAddrs, payee)
	}
	payeeNames[payee.String()] = name
	chain.Emit("PayeeAdded", "payee", payee.String(), "name", name)
}

// RemovePayee removes a payee from the allowlist. Owner only, immediate
// (removal is a tightening change).
func RemovePayee(cur realm, payee address) {
	requireOwner(cur)
	if payeeNames == nil {
		return
	}
	if _, exists := payeeNames[payee.String()]; !exists {
		return
	}
	delete(payeeNames, payee.String())
	next := make([]address, 0, len(payeeAddrs))
	for _, a := range payeeAddrs {
		if a != payee {
			next = append(next, a)
		}
	}
	payeeAddrs = next
	chain.Emit("PayeeRemoved", "payee", payee.String())
}

// ---------------------------------------------------------------------------
// Money in
// ---------------------------------------------------------------------------

// Deposit accepts ugnot attached to the call (gnokey maketx call
// -send <amount>ugnot). Anyone may fund the vault; only the mandate
// decides what the agent can do with it.
//
// Payment guard: IsUserCall (not IsUser) plus the send envelope, per the
// Gno security guide — a maketx-run ephemeral realm could otherwise
// consume the envelope and fake a deposit.
func Deposit(cur realm) {
	if !initialized {
		panic("agentvault: not initialized")
	}
	if !cur.Previous().IsUserCall() {
		panic("agentvault: Deposit requires a direct user call")
	}
	rememberRealm(cur)
	sent := unsafe.OriginSend().AmountOf(DenomUgnot)
	if sent <= 0 {
		panic("agentvault: Deposit requires ugnot attached with -send")
	}
	// For a direct user call the envelope really lands at this realm, so
	// the realm balance covers the deposit. Verify it: a deposit that
	// did not land must not be accounted.
	if balance() < totalDeposited-totalSpent-totalWithdrawn+sent {
		panic("agentvault: deposit did not land at realm")
	}
	totalDeposited += sent
	chain.Emit("Deposit", "from", cur.Previous().Address().String(),
		"amount", itoa(sent), "balance", itoa(balance()))
}

// OwnerWithdraw lets the owner pull funds back out. Owner only. Agent
// spends never use this path; it exists so the owner is never locked out
// of their own vault.
func OwnerWithdraw(cur realm, amount int64, dest address) {
	requireOwner(cur)
	if amount <= 0 {
		panic("agentvault: amount must be positive")
	}
	if dest.String() == "" {
		dest = owner
	}
	if amount > balance() {
		panic("agentvault: insufficient balance")
	}
	totalWithdrawn += amount
	send(cur, dest, amount)
	chain.Emit("OwnerWithdraw", "to", dest.String(), "amount", itoa(amount))
}

// ---------------------------------------------------------------------------
// Money out: the agent spend path (the whole point)
// ---------------------------------------------------------------------------

// ProposeSpend is the only path by which the agent can move vault funds.
// It returns (true, "executed") and pays, or (false, reason) and records
// a Refusal in state plus a SpendRefused event. Refusals deliberately do
// NOT panic: a panic would roll back the refusal record, and the record
// is the evidence. The transaction itself succeeds and carries a hash
// either way, so every attempt — allowed or refused — is onchain.
//
// Check order is deliberate: expiry, then payee, then per-tx cap, then
// daily cap, then balance. An attempt that violates several rules is
// refused for the first one, which keeps refusal reasons stable for
// clients and for the adversary table.
func ProposeSpend(cur realm, to address, amount int64, memo string) (bool, string) {
	if !initialized {
		panic("agentvault: not initialized")
	}
	caller := cur.Previous().Address()
	if caller != agent {
		// Not the agent: this is not a mandate decision, it is an
		// unauthorized caller. Panic, record nothing — otherwise anyone
		// could spam the refusal log.
		panic("agentvault: caller is not the agent")
	}
	if !cur.Previous().IsUserCall() {
		panic("agentvault: ProposeSpend requires a direct user call")
	}
	rememberRealm(cur)
	h := runtime.ChainHeight()
	applyPendingIfDue(h)
	rollWindow(h)

	reason := ""
	switch {
	case !mandateSet:
		reason = ReasonNoMandate
	case amount <= 0:
		reason = ReasonInvalidAmount
	case h >= expiryHeight:
		reason = ReasonMandateExpired
	case !isPayee(to):
		reason = ReasonPayeeNotAllowed
	case amount > perTxCap:
		reason = ReasonPerTxCapExceeded
	case spentInWindow+amount > dailyCap:
		reason = ReasonDailyCapExceeded
	case amount > balance():
		reason = ReasonInsufficientBalance
	}

	if reason != "" {
		id := int64(len(refusals)) + 1
		refusals = append(refusals, Refusal{
			ID: id, Height: h, Unix: time.Now().Unix(),
			To: to, Amount: amount, Reason: reason, Memo: memo,
		})
		totalRefused += amount
		chain.Emit("SpendRefused", "id", itoa(id), "reason", reason,
			"to", to.String(), "amount", itoa(amount), "height", itoa(h))
		return false, reason
	}

	// Checks-effects-interactions: mutate accounting before moving coins.
	id := int64(len(spends)) + 1
	spentInWindow += amount
	totalSpent += amount
	spends = append(spends, Spend{
		ID: id, Height: h, Unix: time.Now().Unix(),
		To: to, Amount: amount, Memo: memo,
	})
	send(cur, to, amount)
	chain.Emit("SpendExecuted", "id", itoa(id), "to", to.String(),
		"amount", itoa(amount), "height", itoa(h),
		"spentInWindow", itoa(spentInWindow))
	return true, "executed"
}

// ---------------------------------------------------------------------------
// Read-only getters (primitive tuples, query-friendly)
// ---------------------------------------------------------------------------

func Owner() address { return owner }
func Agent() address { return agent }

// Balance returns the vault's live ugnot balance.
func Balance() int64 { return balance() }

// GetMandate returns (set, agent, perTxCap, dailyCap, expiryHeight,
// windowStart, spentInWindow, windowRemaining).
func GetMandate() (bool, address, int64, int64, int64, int64, int64, int64) {
	remaining := dailyCap - spentInWindow
	if remaining < 0 {
		remaining = 0
	}
	return mandateSet, agent, perTxCap, dailyCap, expiryHeight,
		windowStart, spentInWindow, remaining
}

// GetPendingMandate returns (set, agent, perTxCap, dailyCap, expiryHeight,
// effectiveHeight).
func GetPendingMandate() (bool, address, int64, int64, int64, int64) {
	return pendingSet, pendingAgent, pendingPerTxCap, pendingDailyCap,
		pendingExpiry, pendingEffective
}

func PayeeCount() int { return len(payeeAddrs) }

// GetPayee returns the i-th payee (0-based) as (address, name, ok).
func GetPayee(i int) (address, string, bool) {
	if i < 0 || i >= len(payeeAddrs) {
		return address(""), "", false
	}
	a := payeeAddrs[i]
	return a, payeeNames[a.String()], true
}

func IsPayee(a address) bool { return isPayee(a) }

func SpendCount() int   { return len(spends) }
func RefusalCount() int { return len(refusals) }

// GetSpend returns the i-th spend (0-based) as
// (id, height, to, amount, memo, ok).
func GetSpend(i int) (int64, int64, address, int64, string, bool) {
	if i < 0 || i >= len(spends) {
		return 0, 0, address(""), 0, "", false
	}
	s := spends[i]
	return s.ID, s.Height, s.To, s.Amount, s.Memo, true
}

// GetRefusal returns the i-th refusal (0-based) as
// (id, height, to, amount, reason, memo, ok).
func GetRefusal(i int) (int64, int64, address, int64, string, string, bool) {
	if i < 0 || i >= len(refusals) {
		return 0, 0, address(""), 0, "", "", false
	}
	r := refusals[i]
	return r.ID, r.Height, r.To, r.Amount, r.Reason, r.Memo, true
}

// Totals returns (deposited, spent, withdrawn, refusedCount, refusedTotal).
// Invariant: Balance() == deposited - spent - withdrawn.
func Totals() (int64, int64, int64, int64, int64) {
	return totalDeposited, totalSpent, totalWithdrawn,
		int64(len(refusals)), totalRefused
}

// ---------------------------------------------------------------------------
// Render (gnoweb)
// ---------------------------------------------------------------------------

// Render is the gnoweb entry point. "" = vault front page (mandate,
// balance, payees, recent spends and refusals), "refusals" = full refusal
// log, "spends" = full spend log, "guide" = how to drive the vault.
func Render(path string) string {
	switch path {
	case "refusals":
		return renderRefusals(len(refusals))
	case "spends":
		return renderSpends(len(spends))
	case "guide":
		return renderGuide()
	default:
		return renderHome()
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# AgentVault — spend-mandate vault for AI agents\n\n")
	if !initialized {
		b.WriteString("Not initialized yet. The deployer calls `Initialize(agent)` once.\n")
		return b.String()
	}
	b.WriteString("The owner sets a mandate. The agent proposes spends. ")
	b.WriteString("Realm code allows or refuses — and every refusal is recorded here, permanently.\n\n")

	b.WriteString("## Vault\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Balance | **" + itoa(balance()) + " ugnot** (" + gnot(balance()) + " GNOT) |\n")
	b.WriteString("| Owner | `" + owner.String() + "` |\n")
	b.WriteString("| Agent | `" + agent.String() + "` |\n")
	b.WriteString("| Deposited | " + itoa(totalDeposited) + " ugnot |\n")
	b.WriteString("| Spent by agent | " + itoa(totalSpent) + " ugnot |\n")
	b.WriteString("| Withdrawn by owner | " + itoa(totalWithdrawn) + " ugnot |\n")
	b.WriteString("| Refused attempts | " + itoa(int64(len(refusals))) +
		" (" + itoa(totalRefused) + " ugnot requested, 0 extracted) |\n\n")

	b.WriteString("## Mandate\n\n")
	if !mandateSet {
		b.WriteString("No mandate set. The agent cannot spend anything.\n\n")
	} else {
		remaining := dailyCap - spentInWindow
		if remaining < 0 {
			remaining = 0
		}
		b.WriteString("| Rule | Value |\n|---|---|\n")
		b.WriteString("| Per-transaction cap | " + itoa(perTxCap) + " ugnot |\n")
		b.WriteString("| Daily cap | " + itoa(dailyCap) + " ugnot |\n")
		b.WriteString("| Spent in current window | " + itoa(spentInWindow) + " ugnot |\n")
		b.WriteString("| Window remaining | " + itoa(remaining) + " ugnot |\n")
		b.WriteString("| Window started at height | " + itoa(windowStart) + " |\n")
		b.WriteString("| Mandate expiry height | " + itoa(expiryHeight) + " |\n")
		b.WriteString("| Current height | " + itoa(runtime.ChainHeight()) + " |\n\n")
		if pendingSet {
			b.WriteString("**Pending loosening change** (applies at height " +
				itoa(pendingEffective) + "): per-tx " + itoa(pendingPerTxCap) +
				", daily " + itoa(pendingDailyCap) + ", expiry " +
				itoa(pendingExpiry) + ", agent `" + pendingAgent.String() + "`.\n\n")
		}
	}

	b.WriteString("## Named payees\n\n")
	if len(payeeAddrs) == 0 {
		b.WriteString("None. Every agent spend will be refused (`payee_not_allowed`).\n\n")
	} else {
		b.WriteString("| Name | Address |\n|---|---|\n")
		for _, a := range payeeAddrs {
			b.WriteString("| " + sanitize(payeeNames[a.String()]) + " | `" + a.String() + "` |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(renderRefusals(10))
	b.WriteString(renderSpends(10))
	b.WriteString("\nFull logs: `:refusals` and `:spends`. How to drive this vault: `:guide`.\n")
	return b.String()
}

func renderRefusals(limit int) string {
	var b strings.Builder
	b.WriteString("## Refusal log\n\n")
	if len(refusals) == 0 {
		b.WriteString("No refused attempts yet. A compromised agent key changes this table, not the balance.\n\n")
		return b.String()
	}
	b.WriteString("Every row is a transaction that extracted **0 ugnot**.\n\n")
	b.WriteString("| # | Height | To | Requested (ugnot) | Reason | Memo |\n|---|---|---|---|---|---|\n")
	n := len(refusals)
	if limit > n {
		limit = n
	}
	for i := 0; i < limit; i++ {
		r := refusals[n-1-i]
		b.WriteString("| " + itoa(r.ID) + " | " + itoa(r.Height) + " | `" +
			r.To.String() + "` | " + itoa(r.Amount) + " | `" + r.Reason +
			"` | " + sanitize(r.Memo) + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderSpends(limit int) string {
	var b strings.Builder
	b.WriteString("## Executed spends\n\n")
	if len(spends) == 0 {
		b.WriteString("No agent spends executed yet.\n\n")
		return b.String()
	}
	b.WriteString("| # | Height | To | Amount (ugnot) | Memo |\n|---|---|---|---|---|\n")
	n := len(spends)
	if limit > n {
		limit = n
	}
	for i := 0; i < limit; i++ {
		s := spends[n-1-i]
		b.WriteString("| " + itoa(s.ID) + " | " + itoa(s.Height) + " | `" +
			s.To.String() + "` | " + itoa(s.Amount) + " | " + sanitize(s.Memo) + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderGuide() string {
	return "# Driving AgentVault\n\n" +
		"1. Owner: `Initialize(agent)` once, then `SetMandate(agent, perTxCap, dailyCap, expiryHeight)` and `AddPayee(address, name)` per payee.\n" +
		"2. Anyone: `Deposit()` with `-send <amount>ugnot` attached.\n" +
		"3. Agent: `ProposeSpend(to, amount, memo)` returns `(true, \"executed\")` or `(false, reason)`. Refusals are recorded above and emitted as `SpendRefused` events.\n" +
		"4. Owner: tightening mandate changes apply immediately; loosening changes wait " + itoa(CapDelayBlocks) + " blocks, then `ApplyPendingMandate()`.\n" +
		"5. Owner: `OwnerWithdraw(amount, dest)` recovers funds at any time.\n\n" +
		"Refusal reasons: `no_mandate`, `mandate_expired`, `payee_not_allowed`, `per_tx_cap_exceeded`, `daily_cap_exceeded`, `insufficient_balance`, `invalid_amount`.\n"
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func rememberRealm(cur realm) {
	realmAddr = cur.Address()
	realmPath = cur.PkgPath()
}

func requireOwner(cur realm) {
	if !initialized {
		panic("agentvault: not initialized")
	}
	if cur.Previous().Address() != owner {
		panic("agentvault: caller is not the owner")
	}
	if !cur.Previous().IsUserCall() {
		panic("agentvault: owner actions require a direct user call")
	}
	rememberRealm(cur)
}

func applyMandate(agentAddr address, newPerTxCap, newDailyCap, newExpiryHeight, h int64) {
	agent = agentAddr
	perTxCap = newPerTxCap
	dailyCap = newDailyCap
	expiryHeight = newExpiryHeight
	mandateSet = true
	if windowStart == 0 {
		windowStart = h
	}
}

func applyPendingIfDue(h int64) bool {
	if !pendingSet || h < pendingEffective {
		return false
	}
	applyMandate(pendingAgent, pendingPerTxCap, pendingDailyCap, pendingExpiry, h)
	pendingSet = false
	chain.Emit("MandateSet", "agent", agent.String(),
		"perTxCap", itoa(perTxCap), "dailyCap", itoa(dailyCap),
		"expiryHeight", itoa(expiryHeight), "appliedFromPending", "true")
	return true
}

func rollWindow(h int64) {
	if windowStart == 0 {
		windowStart = h
		return
	}
	if h >= windowStart+dayBlocks {
		// Advance by whole windows so the window grid stays stable.
		windows := (h - windowStart) / dayBlocks
		windowStart += windows * dayBlocks
		spentInWindow = 0
	}
}

func isPayee(a address) bool {
	if payeeNames == nil {
		return false
	}
	_, ok := payeeNames[a.String()]
	return ok
}

func balance() int64 {
	addr := realmAddr
	if addr.String() == "" && realmPath != "" {
		addr = chain.PackageAddress(realmPath)
	}
	if addr.String() == "" {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(addr, DenomUgnot)
}

func send(cur realm, dest address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), dest, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }

// gnot formats ugnot as a decimal GNOT string for humans.
func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return itoa(whole)
	}
	fs := itoa(frac)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	return itoa(whole) + "." + fs
}

// sanitize strips markdown- and HTML-breaking characters from user
// strings before they reach Render output, and caps their length.
func sanitize(s string) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n >= 80 {
			break
		}
		switch r {
		case '<', '>', '[', ']', '(', ')', '`', '#', '|', '\\', '\n', '\r':
			b.WriteByte(' ')
		default:
			b.WriteRune(r)
		}
		n++
	}
	return b.String()
}
