package trade

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-ochyro001/policy"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
)

var (
	vaults         = avl.NewTree() // vaultID -> *TradeVault
	nextVaultSeq   int64
	nextEventSeq   int64
	totalSwaps     int64
	totalBlocked   int64
	totalVolumeAll int64
)

func mustGetVault(vaultID string) *TradeVault {
	raw := vaults.Get(vaultID)
	if raw == nil {
		panic("ochyro: vault not found: " + vaultID)
	}
	return raw.(*TradeVault)
}

func assertOwnerOrBlockBot(v *TradeVault, caller address, action string) {
	if caller == v.Owner {
		return
	}
	if v.BotKeys.Get(string(caller)) != nil && action == "WITHDRAW" {
		panic("[OCHYRO BLOCKED: ERR_WITHDRAW_FORBIDDEN] bot keys have Trade-Only permission and can never withdraw")
	}
	panic("[OCHYRO BLOCKED: ERR_UNAUTHORIZED] only vault owner " + string(v.Owner) + " may call this function")
}

func appendLog(v *TradeVault, action string, actor address, tokenIn, tokenOut string, amountIn, amountOut int64, code, memo string) string {
	nextEventSeq++
	id := "e" + strconv.FormatInt(nextEventSeq, 10)
	ev := TradeEvent{
		ID:        id,
		Height:    runtime.ChainHeight(),
		Action:    action,
		Actor:     actor,
		TokenIn:   tokenIn,
		TokenOut:  tokenOut,
		AmountIn:  amountIn,
		AmountOut: amountOut,
		Code:      code,
		Memo:      memo,
	}
	v.Logs = append(v.Logs, ev)
	if len(v.Logs) > maxAuditLogsPerVault {
		v.Logs = v.Logs[len(v.Logs)-maxAuditLogsPerVault:]
	}
	return id
}

func parsePairsCSV(csv string) []string {
	var out []string
	for _, raw := range strings.Split(csv, ",") {
		p := strings.ToUpper(strings.TrimSpace(raw))
		if p != "" {
			out = append(out, p)
		}
	}
	if len(out) == 0 {
		return []string{"GNOT/GNS", "GNS/GNOT"}
	}
	return out
}

// CreateVault creates a new Trade-Only GnoSwap vault owned by the calling user.
// If initialWugnot > 0, the caller must have approved this realm on wugnot first
// (handled automatically in 1 click by Adena multi-message tx).
func CreateVault(cur realm, label string, initialWugnot int64) string {
	if !cur.Previous().IsUserCall() {
		panic("ochyro: CreateVault must be called directly by a user wallet")
	}
	if initialWugnot < 0 {
		panic("ochyro: initial deposit cannot be negative")
	}

	owner := cur.Previous().Address()
	realmAddr := cur.Address()

	if initialWugnot > 0 {
		before := wugnot.BalanceOf(realmAddr)
		wugnot.TransferFrom(cross(cur), owner, realmAddr, initialWugnot)
		after := wugnot.BalanceOf(realmAddr)
		if after-before < initialWugnot {
			panic("ochyro: wugnot deposit balance invariant failed")
		}
	}

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "GnoSwap Trading Vault"
	}

	nextVaultSeq++
	id := "v" + strconv.FormatInt(nextVaultSeq, 10)

	v := &TradeVault{
		ID:              id,
		Owner:           owner,
		Label:           cleanLabel,
		WugnotBalance:   initialWugnot,
		GnsBalance:      0,
		CreatedAtHeight: runtime.ChainHeight(),
		BotKeys:         avl.NewTree(),
	}
	vaults.Set(id, v)
	appendLog(v, "CREATED", owner, SymbolGNOT, "", initialWugnot, 0, policy.CodeOK, cleanLabel)
	return id
}

// DepositWugnot pulls approved wugnot from caller into vaultID.
func DepositWugnot(cur realm, vaultID string, amount int64) {
	if amount <= 0 {
		panic("ochyro: deposit amount must be > 0")
	}
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	realmAddr := cur.Address()

	if v.WugnotBalance > maxInt64-amount {
		panic("ochyro: balance overflow")
	}

	before := wugnot.BalanceOf(realmAddr)
	wugnot.TransferFrom(cross(cur), caller, realmAddr, amount)
	after := wugnot.BalanceOf(realmAddr)
	if after-before < amount {
		panic("ochyro: deposit balance invariant failed")
	}

	v.WugnotBalance += amount
	appendLog(v, "DEPOSIT", caller, SymbolGNOT, "", amount, 0, policy.CodeOK, "vault funded")
}

// Withdraw returns GNOT (wugnot) or GNS strictly to the vault owner.
// Any Bot Key attempting to call Withdraw is immediately blocked on-chain.
func Withdraw(cur realm, vaultID string, tokenSymbol string, amount int64) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	assertOwnerOrBlockBot(v, caller, "WITHDRAW")

	if amount <= 0 {
		panic("ochyro: withdraw amount must be > 0")
	}

	sym := strings.ToUpper(strings.TrimSpace(tokenSymbol))
	switch sym {
	case SymbolGNOT, "WUGNOT":
		if amount > v.WugnotBalance {
			panic("ochyro: insufficient GNOT balance in vault")
		}
		v.WugnotBalance -= amount
		wugnot.Transfer(cross(cur), v.Owner, amount)
		appendLog(v, "WITHDRAW", v.Owner, SymbolGNOT, "", amount, 0, policy.CodeOK, "owner withdrawal")
	case SymbolGNS:
		if amount > v.GnsBalance {
			panic("ochyro: insufficient GNS balance in vault")
		}
		v.GnsBalance -= amount
		gns.Transfer(cross(cur), v.Owner, amount)
		appendLog(v, "WITHDRAW", v.Owner, SymbolGNS, "", amount, 0, policy.CodeOK, "owner withdrawal")
	default:
		panic("ochyro: unsupported token symbol: " + tokenSymbol)
	}
}

// GrantBotKey registers a Trade-Only Bot Key on vaultID.
// Bot Keys can execute swaps on GnoSwap within these bounds and can NEVER withdraw.
func GrantBotKey(
	cur realm,
	vaultID string,
	botAddr address,
	label string,
	maxPerTrade int64,
	dailyVolumeCap int64,
	windowBlocks int64,
	cooldownBlocks int64,
	expiresAtHeight int64,
	maxSlippageBps int64,
	allowedPairsCSV string,
) {
	v := mustGetVault(vaultID)
	assertOwnerOrBlockBot(v, cur.Previous().Address(), "GRANT")

	if !botAddr.IsValid() {
		panic("ochyro: invalid bot address")
	}
	if botAddr == v.Owner {
		panic("ochyro: bot key must be separate from owner master wallet")
	}
	if maxSlippageBps <= 0 || maxSlippageBps > 5000 {
		panic("ochyro: maxSlippageBps must be between 1 and 5000 (0.01% - 50%)")
	}

	pairs := parsePairsCSV(allowedPairsCSV)
	p := policy.Policy{
		MaxPerTx:             maxPerTrade,
		InstantCap:           0, // Trades inside daily/per-trade limits execute autonomously
		MaxPerWindow:         dailyVolumeCap,
		WindowBlocks:         windowBlocks,
		CooldownBlocks:       cooldownBlocks,
		ExpiresAtHeight:      expiresAtHeight,
		RequireAllowlist:     true,
		RequireNativeSession: false,
		AllowedRecipients:    pairs,
		Revoked:              false,
	}
	if err := policy.ValidatePolicy(p); err != nil {
		panic("ochyro: invalid bot key rules: " + err.Error())
	}

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "GnoSwap Bot Key"
	}

	grant := &BotKeyGrant{
		BotAddr:         botAddr,
		Label:           cleanLabel,
		Policy:          p,
		MaxSlippageBps:  maxSlippageBps,
		AllowedPairs:    pairs,
		CreatedAtHeight: runtime.ChainHeight(),
	}
	v.BotKeys.Set(string(botAddr), grant)
	appendLog(v, "BOT_KEY_GRANTED", v.Owner, SymbolGNOT, "", dailyVolumeCap, 0, policy.CodeOK, cleanLabel)
}

// RevokeBotKey permanently kills a Trade-Only Bot Key in 1 click.
func RevokeBotKey(cur realm, vaultID string, botAddr address) {
	v := mustGetVault(vaultID)
	assertOwnerOrBlockBot(v, cur.Previous().Address(), "REVOKE")

	raw := v.BotKeys.Get(string(botAddr))
	if raw == nil {
		panic("ochyro: bot key not found")
	}
	g := raw.(*BotKeyGrant)
	g.Policy.Revoked = true
	appendLog(v, "BOT_KEY_REVOKED", v.Owner, "", "", 0, 0, "REVOKED", g.Label)
}

// FreezeVault immediately halts all bot trading on vaultID.
func FreezeVault(cur realm, vaultID string) {
	v := mustGetVault(vaultID)
	assertOwnerOrBlockBot(v, cur.Previous().Address(), "FREEZE")
	v.Frozen = true
	appendLog(v, "FROZEN", v.Owner, "", "", 0, 0, policy.CodeVaultFrozen, "emergency freeze enabled")
}

// UnfreezeVault resumes normal bot trading on vaultID.
func UnfreezeVault(cur realm, vaultID string) {
	v := mustGetVault(vaultID)
	assertOwnerOrBlockBot(v, cur.Previous().Address(), "UNFREEZE")
	v.Frozen = false
	appendLog(v, "UNFROZEN", v.Owner, "", "", 0, 0, policy.CodeOK, "vault unfrozen")
}

// RecordBlockedAttempt anchors a blocked withdrawal or unauthorized trade attempt
// permanently onto the vault's on-chain receipt log.
func RecordBlockedAttempt(cur realm, vaultID string, code string, detail string) string {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner && v.BotKeys.Get(string(caller)) == nil {
		panic("ochyro: only vault owner or registered bot key may record blocked events")
	}
	v.BlockedCount++
	totalBlocked++
	cleanCode := strings.TrimSpace(code)
	if cleanCode == "" {
		cleanCode = "ERR_WITHDRAW_FORBIDDEN"
	}
	return appendLog(v, "BLOCKED", caller, "", "", 0, 0, cleanCode, detail)
}
