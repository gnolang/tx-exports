package ochyro

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-ochyro001/policy"
)

const maxInt64 = int64(^uint64(0) >> 1)

var (
	vaults         = avl.NewTree() // vaultID -> *Vault
	nextVaultSeq   int64
	nextPendingSeq int64
	nextEventSeq   int64
	totalProtected int64
	totalExecuted  int64
	totalBlocked   int64
)

func mustGetVault(vaultID string) *Vault {
	raw := vaults.Get(vaultID)
	if raw == nil {
		panic("ochyro: vault not found: " + vaultID)
	}
	return raw.(*Vault)
}

func assertOwner(v *Vault, caller address) address {
	if caller != v.Owner {
		panic("ochyro: unauthorized — only vault owner " + string(v.Owner) + " may call this function")
	}
	return caller
}

func appendLog(v *Vault, action string, actor, recipient address, amount int64, code, memo string, nativeSess bool) string {
	nextEventSeq++
	id := "e" + strconv.FormatInt(nextEventSeq, 10)
	ev := AuditEvent{
		ID:            id,
		Height:        runtime.ChainHeight(),
		Action:        action,
		Actor:         actor,
		Recipient:     recipient,
		Amount:        amount,
		Code:          code,
		Memo:          memo,
		NativeSession: nativeSess,
	}
	v.Logs = append(v.Logs, ev)
	if len(v.Logs) > maxAuditLogsPerVault {
		v.Logs = v.Logs[len(v.Logs)-maxAuditLogsPerVault:]
	}
	return id
}

func extractAttachedUGNOT(isUserCall bool, realmAddr address) int64 {
	// Guard against cross-realm / ephemeral phantom OriginSend spoofing.
	if !isUserCall {
		panic("ochyro: direct user call (MsgCall) required when attaching coins")
	}
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	var ugnot int64
	for _, c := range sent {
		if c.Denom != "ugnot" {
			panic("ochyro: only ugnot deposits are supported, got " + c.Denom)
		}
		if c.Amount <= 0 {
			panic("ochyro: deposit amount must be > 0")
		}
		if ugnot > maxInt64-c.Amount {
			panic("ochyro: deposit overflow")
		}
		ugnot += c.Amount
	}
	// Verify realm actually holds at least the credited balance.
	b := banker.NewReadonlyBanker()
	if b.GetCoin(realmAddr, "ugnot") < ugnot {
		panic("ochyro: realm balance check failed for attached deposit")
	}
	return ugnot
}

// CreateVault creates a new Ochyro vault owned by the calling EOA.
// Optional attached ugnot coins are credited as the vault's starting balance.
func CreateVault(cur realm, label string) string {
	if !cur.Previous().IsUserCall() {
		panic("ochyro: CreateVault must be called directly by a user account")
	}
	owner := cur.Previous().Address()
	initialDeposit := extractAttachedUGNOT(cur.Previous().IsUserCall(), cur.Address())

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "Agent Vault"
	}

	nextVaultSeq++
	id := "v" + strconv.FormatInt(nextVaultSeq, 10)

	v := &Vault{
		ID:              id,
		Owner:           owner,
		Label:           cleanLabel,
		Balance:         initialDeposit,
		CreatedAtHeight: runtime.ChainHeight(),
		Sessions:        avl.NewTree(),
		Pending:         avl.NewTree(),
	}
	vaults.Set(id, v)
	if initialDeposit > 0 {
		if totalProtected > maxInt64-initialDeposit {
			panic("ochyro: total protected overflow")
		}
		totalProtected += initialDeposit
	}

	appendLog(v, "CREATED", owner, "", initialDeposit, policy.CodeOK, cleanLabel, false)
	return id
}

// Deposit credits attached ugnot from a direct user call into vaultID.
func Deposit(cur realm, vaultID string) {
	v := mustGetVault(vaultID)
	amount := extractAttachedUGNOT(cur.Previous().IsUserCall(), cur.Address())
	if amount <= 0 {
		panic("ochyro: attach > 0 ugnot to deposit")
	}
	if v.Balance > maxInt64-amount || totalProtected > maxInt64-amount {
		panic("ochyro: vault balance overflow")
	}
	v.Balance += amount
	totalProtected += amount

	appendLog(v, "DEPOSIT", cur.Previous().Address(), "", amount, policy.CodeOK, "vault funded", false)
}

// Withdraw lets the vault owner reclaim liquid (unreserved) ugnot back to their master wallet.
func Withdraw(cur realm, vaultID string, amount int64) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())

	if amount <= 0 {
		panic("ochyro: withdraw amount must be > 0")
	}
	if amount > v.AvailableBalance() {
		panic("ochyro: insufficient available vault balance (check pending co-sign reserves)")
	}

	// Checks-Effects-Interactions: deduct state BEFORE moving coins.
	v.Balance -= amount
	totalProtected -= amount
	appendLog(v, "WITHDRAW", owner, owner, amount, policy.CodeOK, "owner withdrawal", false)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), owner, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// GrantSessionKey registers or updates a scoped AI agent / session key policy on vaultID.
// If updating an existing non-revoked session key, its sliding WindowState is preserved
// so tightening caps never resets prior spend accounting.
func GrantSessionKey(
	cur realm,
	vaultID string,
	agentAddr address,
	label string,
	maxPerTx int64,
	instantCap int64,
	maxPerWindow int64,
	windowBlocks int64,
	cooldownBlocks int64,
	expiresAtHeight int64,
	requireAllowlist bool,
	requireNativeSession bool,
	allowedRecipientsCSV string,
) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())

	if strings.TrimSpace(string(agentAddr)) == "" {
		panic("ochyro: agentAddr cannot be empty")
	}
	if agentAddr == cur.Address() {
		panic("ochyro: agentAddr cannot be the vault realm address")
	}

	p := policy.Policy{
		MaxPerTx:             maxPerTx,
		InstantCap:           instantCap,
		MaxPerWindow:         maxPerWindow,
		WindowBlocks:         windowBlocks,
		CooldownBlocks:       cooldownBlocks,
		ExpiresAtHeight:      expiresAtHeight,
		AllowedRecipients:    policy.ParseRecipientsCSV(allowedRecipientsCSV),
		RequireAllowlist:     requireAllowlist,
		RequireNativeSession: requireNativeSession,
		Revoked:              false,
	}
	if err := policy.ValidatePolicy(p); err != nil {
		panic("ochyro: invalid policy: " + err.Error())
	}

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "Agent Session"
	}

	keyStr := string(agentAddr)
	if raw := v.Sessions.Get(keyStr); raw != nil {
		existing := raw.(*SessionGrant)
		if existing.Policy.Revoked {
			panic("ochyro: revoked session key cannot be resurrected — mint a fresh key")
		}
		existing.Label = cleanLabel
		existing.Policy = p
	} else {
		grant := &SessionGrant{
			AgentAddr:       agentAddr,
			Label:           cleanLabel,
			Policy:          p,
			CreatedAtHeight: runtime.ChainHeight(),
		}
		v.Sessions.Set(keyStr, grant)
	}

	appendLog(v, "GRANTED", owner, agentAddr, maxPerWindow, policy.CodeOK, cleanLabel, requireNativeSession)
}

// RevokeSessionKey permanently kills an agent session key (1-click panic switch).
func RevokeSessionKey(cur realm, vaultID string, agentAddr address) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())

	raw := v.Sessions.Get(string(agentAddr))
	if raw == nil {
		panic("ochyro: session key not found on vault " + vaultID)
	}
	grant := raw.(*SessionGrant)
	grant.Policy.Revoked = true

	appendLog(v, "REVOKED", owner, agentAddr, 0, policy.CodeKeyRevoked, "panic revoke by owner", false)
}

// FreezeVault immediately halts all agent spends and pending approvals on vaultID.
func FreezeVault(cur realm, vaultID string) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())
	v.Frozen = true
	appendLog(v, "FROZEN", owner, "", 0, policy.CodeVaultFrozen, "emergency vault freeze", false)
}

// UnfreezeVault re-enables agent spends on vaultID.
func UnfreezeVault(cur realm, vaultID string) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())
	v.Frozen = false
	appendLog(v, "UNFROZEN", owner, "", 0, policy.CodeOK, "vault unfrozen by owner", false)
}

// RecordBlockedAttempt allows the vault owner or an active session key guardrail
// (such as ochyro-mcp after catching a prompt-injection attack locally) to anchor
// an immutable blocked-threat entry onto the vault's on-chain audit log.
func RecordBlockedAttempt(cur realm, vaultID string, agentAddr address, recipient address, amount int64, code string, memo string) string {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		if !v.Sessions.Has(string(caller)) {
			panic("ochyro: unauthorized — only vault owner or registered session key may log blocked attempts")
		}
	}
	if strings.TrimSpace(code) == "" {
		code = policy.CodeRecipientDenied
	}
	v.BlockedCount++
	totalBlocked++
	return appendLog(v, "BLOCKED", agentAddr, recipient, amount, code, memo, false)
}
