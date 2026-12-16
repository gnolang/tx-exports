// Package vault is a live ugnot Treasury Realm protected by CrossGuard.
//
// It demonstrates real Gno v1.8.1 custody best practices:
//   - Keeps `cur realm` and `banker.Banker` strictly private inside the vault
//   - Queries balance via single-denom `GetCoin(addr, "ugnot")` (dust-DoS safe)
//   - Delegates policy enforcement to the composable `p/crossguard` pure package
//   - Publishes unforgeable cross-realm telemetry to `r/crossguard_hub`
package crossguard_vault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	hub "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_hub"
)

const ugnotDenom = "ugnot"

var (
	guard        *crossguard.Engine
	vaultAddr    address
	vaultPkgPath string
	totalSpent   int64
	txCount      uint64
)

func init(cur realm) {
	vaultAddr = cur.Address()
	vaultPkgPath = cur.PkgPath()
	owner := cur.Previous().Address()
	if !owner.IsValid() {
		owner = vaultAddr
	}

	pol := crossguard.DefaultAgentPolicy()
	guard = crossguard.NewEngine("AgentTreasuryVault", owner, owner, pol)

	// Allow owner as initial safe recipient for quick live demos.
	_ = guard.AllowRecipient(0, cur, owner)

	// Register this vault in the shared CrossGuard Ecosystem Hub.
	_ = hub.RegisterRealm(
		cross(cur),
		"Agent Treasury Vault",
		"Live ugnot treasury protected by CrossGuard v1.8.1 policy firewall",
		pol.MaxPerTx,
		pol.MaxPerWindow,
		pol.WindowSeconds,
	)
}

// Owner returns the vault's policy administrator address.
func Owner() address {
	return guard.Owner()
}

// VaultAddress returns the on-chain address holding this vault's ugnot balance.
func VaultAddress() address {
	return vaultAddr
}

// BalanceUGNOT returns the vault's current ugnot balance using single-denom GetCoin (dust-DoS safe).
func BalanceUGNOT() int64 {
	return banker.NewReadonlyBanker().GetCoin(vaultAddr, ugnotDenom)
}

// Deposit accepts ugnot attached to a direct user call (`--send 1000000ugnot`).
func Deposit(cur realm) string {
	if !cur.Previous().IsUserCall() {
		panic("vault: Deposit requires a direct user MsgCall")
	}
	bal := BalanceUGNOT()
	chain.Emit(
		"VaultDeposited",
		"from", cur.Previous().Address().String(),
		"vault_balance_ugnot", strconv.FormatInt(bal, 10),
	)
	return ufmt.Sprintf("DEPOSITED: vault balance is now %s", crossguard.FormatUGNOT(bal))
}

// GuardedSpend evaluates the request through CrossGuard and transfers real ugnot ONLY if allowed.
// On policy violation, zero coins move and the blocked attempt is permanently logged on-chain
// in both this vault's audit log and the CrossGuard Hub telemetry feed.
func GuardedSpend(cur realm, to address, amount int64, memo string) string {
	if !to.IsValid() {
		panic("vault: invalid recipient address")
	}
	if amount <= 0 {
		panic("vault: amount must be positive")
	}

	dec, err := guard.CheckAndRecord(0, cur, crossguard.Request{
		Action:    "spend",
		Recipient: to,
		Amount:    amount,
		Memo:      memo,
	})
	_ = hub.RecordTelemetry(
		cross(cur),
		dec.Allowed,
		string(dec.Reason),
		string(dec.CallerClass),
		amount,
		guard.IsPaused(),
		memo,
	)

	if err != nil {
		return ufmt.Sprintf("BLOCKED [%s]: %s", string(dec.Reason), memo)
	}

	bal := BalanceUGNOT()
	if bal < amount {
		panic(ufmt.Sprintf("vault: insufficient balance (%d < %d ugnot)", bal, amount))
	}

	// Mint an ephemeral RealmSend banker scoped strictly to this call; never persist or leak it.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: ugnotDenom, Amount: amount}})

	totalSpent += amount
	txCount++
	return ufmt.Sprintf("ALLOWED [#%d]: sent %s to %s", dec.ID, crossguard.FormatUGNOT(amount), to.String())
}

// MustGuardedSpend is the strict atomic-revert variant: panics immediately if CrossGuard denies.
func MustGuardedSpend(cur realm, to address, amount int64, memo string) {
	res := GuardedSpend(cur, to, amount, memo)
	if strings.HasPrefix(res, "BLOCKED") {
		panic("vault: " + res)
	}
}

// QueueLargeSpend enqueues a high-value spend (> TimelockThreshold) for delayed execution.
func QueueLargeSpend(cur realm, to address, amount int64, memo string) uint64 {
	if !to.IsValid() {
		panic("vault: invalid recipient address")
	}
	qa, err := guard.QueueAction(0, cur, crossguard.Request{
		Action:    "spend",
		Recipient: to,
		Amount:    amount,
		Memo:      memo,
	})
	if err != nil {
		panic("vault: failed to queue spend: " + err.Error())
	}
	return qa.ID
}

// ExecuteQueuedSpend executes a matured timelocked spend and transfers ugnot.
func ExecuteQueuedSpend(cur realm, id uint64) string {
	qa, dec, err := guard.ExecuteQueued(0, cur, id)
	if err != nil {
		if dec.ID > 0 {
			_ = hub.RecordTelemetry(cross(cur), false, string(dec.Reason), string(dec.CallerClass), qa.Amount, guard.IsPaused(), qa.Memo)
		}
		panic("vault: execute queued failed: " + err.Error())
	}

	bal := BalanceUGNOT()
	if bal < qa.Amount {
		panic(ufmt.Sprintf("vault: insufficient balance (%d < %d ugnot)", bal, qa.Amount))
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), qa.Recipient, chain.Coins{{Denom: ugnotDenom, Amount: qa.Amount}})

	totalSpent += qa.Amount
	txCount++
	_ = hub.RecordTelemetry(cross(cur), true, string(dec.Reason), string(dec.CallerClass), qa.Amount, guard.IsPaused(), "timelock:"+qa.Memo)
	return ufmt.Sprintf("EXECUTED TIMELOCK #%d: sent %s to %s", qa.ID, crossguard.FormatUGNOT(qa.Amount), qa.Recipient.String())
}

// CancelQueuedSpend cancels a pending timelocked spend (owner OR guardian).
func CancelQueuedSpend(cur realm, id uint64) {
	if err := guard.CancelQueued(0, cur, id); err != nil {
		panic("vault: " + err.Error())
	}
}

// --- Policy & Guardian Administration ---

func Pause(cur realm, reason string) {
	if err := guard.Pause(0, cur, reason); err != nil {
		panic("vault: " + err.Error())
	}
	_ = hub.SetRealmPaused(cross(cur), true)
}

func Unpause(cur realm) {
	if err := guard.Unpause(0, cur); err != nil {
		panic("vault: " + err.Error())
	}
	_ = hub.SetRealmPaused(cross(cur), false)
}

func SetGuardian(cur realm, guardian address) {
	if err := guard.SetGuardian(0, cur, guardian); err != nil {
		panic("vault: " + err.Error())
	}
}

func AllowRealm(cur realm, pkgPath string) {
	if err := guard.AllowRealm(0, cur, pkgPath); err != nil {
		panic("vault: " + err.Error())
	}
}

func RemoveRealm(cur realm, pkgPath string) {
	if err := guard.RemoveRealm(0, cur, pkgPath); err != nil {
		panic("vault: " + err.Error())
	}
}

func AllowCaller(cur realm, addr address) {
	if err := guard.AllowCaller(0, cur, addr); err != nil {
		panic("vault: " + err.Error())
	}
}

func AllowRecipient(cur realm, addr address) {
	if err := guard.AllowRecipient(0, cur, addr); err != nil {
		panic("vault: " + err.Error())
	}
}

func RemoveRecipient(cur realm, addr address) {
	if err := guard.RemoveRecipient(0, cur, addr); err != nil {
		panic("vault: " + err.Error())
	}
}

func RevokeSession(cur realm, sessionAddr address) {
	if err := guard.RevokeSession(0, cur, sessionAddr); err != nil {
		panic("vault: " + err.Error())
	}
}

func RestoreSession(cur realm, sessionAddr address) {
	if err := guard.RestoreSession(0, cur, sessionAddr); err != nil {
		panic("vault: " + err.Error())
	}
}

func UpdateLimits(
	cur realm,
	maxPerTx int64,
	windowSec int64,
	maxPerWindow int64,
	maxCalls int64,
	timelockThreshold int64,
	timelockDelaySec int64,
) {
	p := guard.Policy()
	p.MaxPerTx = maxPerTx
	p.WindowSeconds = windowSec
	p.MaxPerWindow = maxPerWindow
	p.MaxCallsPerWindow = maxCalls
	p.TimelockThreshold = timelockThreshold
	p.TimelockDelaySec = timelockDelaySec
	if err := guard.SetPolicy(0, cur, p); err != nil {
		panic("vault: " + err.Error())
	}
	_ = hub.RegisterRealm(
		cross(cur),
		"Agent Treasury Vault",
		"Live ugnot treasury protected by CrossGuard v1.8.1 policy firewall",
		p.MaxPerTx,
		p.MaxPerWindow,
		p.WindowSeconds,
	)
}

// GetStateJSON returns complete live vault & firewall state as JSON for RPC frontends.
func GetStateJSON() string {
	st := guard.Stats()
	p := guard.Policy()
	var sb strings.Builder
	sb.WriteString(`{"vault_address":`)
	sb.WriteString(strconv.Quote(vaultAddr.String()))
	sb.WriteString(`,"pkg_path":`)
	sb.WriteString(strconv.Quote(vaultPkgPath))
	sb.WriteString(`,"balance_ugnot":`)
	sb.WriteString(strconv.FormatInt(BalanceUGNOT(), 10))
	sb.WriteString(`,"total_spent_ugnot":`)
	sb.WriteString(strconv.FormatInt(totalSpent, 10))
	sb.WriteString(`,"owner":`)
	sb.WriteString(strconv.Quote(guard.Owner().String()))
	sb.WriteString(`,"guardian":`)
	sb.WriteString(strconv.Quote(guard.Guardian().String()))
	sb.WriteString(`,"paused":`)
	sb.WriteString(strconv.FormatBool(st.Paused))
	sb.WriteString(`,"pause_reason":`)
	sb.WriteString(strconv.Quote(st.PauseReason))
	sb.WriteString(`,"stats":{"window_spend_used":`)
	sb.WriteString(strconv.FormatInt(st.WindowSpendUsed, 10))
	sb.WriteString(`,"window_spend_cap":`)
	sb.WriteString(strconv.FormatInt(st.WindowSpendCap, 10))
	sb.WriteString(`,"window_calls_used":`)
	sb.WriteString(strconv.FormatInt(st.WindowCallsUsed, 10))
	sb.WriteString(`,"window_calls_cap":`)
	sb.WriteString(strconv.FormatInt(st.WindowCallsCap, 10))
	sb.WriteString(`,"total_allowed":`)
	sb.WriteString(strconv.FormatUint(st.TotalAllowed, 10))
	sb.WriteString(`,"total_denied":`)
	sb.WriteString(strconv.FormatUint(st.TotalDenied, 10))
	sb.WriteString(`,"total_volume_allowed":`)
	sb.WriteString(strconv.FormatInt(st.TotalVolumeAllowed, 10))
	sb.WriteString(`,"total_volume_blocked":`)
	sb.WriteString(strconv.FormatInt(st.TotalVolumeBlocked, 10))
	sb.WriteString(`,"pending_queued":`)
	sb.WriteString(strconv.Itoa(st.PendingQueued))
	sb.WriteString(`},"policy":{"deny_ephemeral_run":`)
	sb.WriteString(strconv.FormatBool(p.DenyEphemeralRun))
	sb.WriteString(`,"allow_code_realms":`)
	sb.WriteString(strconv.FormatBool(p.AllowCodeRealms))
	sb.WriteString(`,"restrict_callers":`)
	sb.WriteString(strconv.FormatBool(p.RestrictCallers))
	sb.WriteString(`,"restrict_recipients":`)
	sb.WriteString(strconv.FormatBool(p.RestrictRecipients))
	sb.WriteString(`,"max_per_tx":`)
	sb.WriteString(strconv.FormatInt(p.MaxPerTx, 10))
	sb.WriteString(`,"window_seconds":`)
	sb.WriteString(strconv.FormatInt(p.WindowSeconds, 10))
	sb.WriteString(`,"max_per_window":`)
	sb.WriteString(strconv.FormatInt(p.MaxPerWindow, 10))
	sb.WriteString(`,"max_calls_per_window":`)
	sb.WriteString(strconv.FormatInt(p.MaxCallsPerWindow, 10))
	sb.WriteString(`,"timelock_threshold":`)
	sb.WriteString(strconv.FormatInt(p.TimelockThreshold, 10))
	sb.WriteString(`,"timelock_delay_sec":`)
	sb.WriteString(strconv.FormatInt(p.TimelockDelaySec, 10))
	sb.WriteString(`,"require_session_expiry":`)
	sb.WriteString(strconv.FormatBool(p.RequireSessionExpiry))
	sb.WriteString(`,"session_max_spend":`)
	sb.WriteString(strconv.FormatInt(p.SessionMaxSpend, 10))
	sb.WriteString(`,"session_max_calls":`)
	sb.WriteString(strconv.FormatInt(p.SessionMaxCalls, 10))
	sb.WriteString(`},"allowed_realms":`)
	writeStringArray(&sb, guard.AllowedRealms())
	sb.WriteString(`,"allowed_recipients":`)
	writeStringArray(&sb, guard.AllowedRecipients())
	sb.WriteString(`,"revoked_sessions":`)
	writeStringArray(&sb, guard.RevokedSessions())
	sb.WriteString(`,"decisions":[`)
	decs := guard.RecentDecisions(20)
	for i, d := range decs {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"id":`)
		sb.WriteString(strconv.FormatUint(d.ID, 10))
		sb.WriteString(`,"timestamp":`)
		sb.WriteString(strconv.FormatInt(d.Timestamp, 10))
		sb.WriteString(`,"height":`)
		sb.WriteString(strconv.FormatInt(d.BlockHeight, 10))
		sb.WriteString(`,"allowed":`)
		sb.WriteString(strconv.FormatBool(d.Allowed))
		sb.WriteString(`,"reason":`)
		sb.WriteString(strconv.Quote(string(d.Reason)))
		sb.WriteString(`,"caller_addr":`)
		sb.WriteString(strconv.Quote(d.CallerAddr.String()))
		sb.WriteString(`,"caller_pkg":`)
		sb.WriteString(strconv.Quote(d.CallerPkgPath))
		sb.WriteString(`,"caller_class":`)
		sb.WriteString(strconv.Quote(string(d.CallerClass)))
		sb.WriteString(`,"is_session":`)
		sb.WriteString(strconv.FormatBool(d.IsSession))
		sb.WriteString(`,"action":`)
		sb.WriteString(strconv.Quote(d.Action))
		sb.WriteString(`,"recipient":`)
		sb.WriteString(strconv.Quote(d.Recipient.String()))
		sb.WriteString(`,"amount":`)
		sb.WriteString(strconv.FormatInt(d.Amount, 10))
		sb.WriteString(`,"memo":`)
		sb.WriteString(strconv.Quote(d.Memo))
		sb.WriteString(`}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func writeStringArray(sb *strings.Builder, items []string) {
	sb.WriteString("[")
	for i, s := range items {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Quote(s))
	}
	sb.WriteString("]")
}

// Render renders the native gnoweb Treasury & Firewall Control Panel with live txlink actions.
func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# CrossGuard Demo Vault — Bounded Agent Treasury\n\n")
	sb.WriteString(ufmt.Sprintf("- **Vault Address**: `%s`\n", vaultAddr.String()))
	sb.WriteString(ufmt.Sprintf("- **Live Balance**: **%s**\n", crossguard.FormatUGNOT(BalanceUGNOT())))
	sb.WriteString(ufmt.Sprintf("- **Total Disbursed**: %s across %d settlement(s)\n\n", crossguard.FormatUGNOT(totalSpent), txCount))

	// Interactive gnoweb txlink action bar
	depositLink := txlink.NewLink("Deposit").SetSend("500000ugnot").URL()
	spendOKLink := txlink.NewLink("GuardedSpend").AddArgs("to", guard.Owner().String(), "amount", "50000", "memo", "routine_demo_payout").URL()
	spendBlockedLink := txlink.NewLink("GuardedSpend").AddArgs("to", guard.Owner().String(), "amount", "350000", "memo", "over_cap_attack_test").URL()
	pauseLink := txlink.NewLink("Pause").AddArgs("reason", "guardian_emergency_freeze").URL()
	unpauseLink := txlink.NewLink("Unpause").URL()

	sb.WriteString("### Quick On-Chain Actions (`gnoweb` + Adena)\n\n")
	sb.WriteString(ufmt.Sprintf(
		"- [Deposit 0.5 GNOT](%s) | [Test Valid Spend (0.05 GNOT)](%s) | [Trigger Policy Block (0.35 GNOT)](%s) | [Emergency Freeze](%s) | [Unpause](%s)\n\n",
		depositLink, spendOKLink, spendBlockedLink, pauseLink, unpauseLink,
	))

	sb.WriteString(guard.RenderSummary(15))
	return sb.String()
}
