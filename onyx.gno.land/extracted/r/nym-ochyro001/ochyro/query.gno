package ochyro

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-ochyro001/policy"
)

func jsonEscape(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteByte(' ')
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jsonBool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func jsonInt64(v int64) string {
	return strconv.FormatInt(v, 10)
}

func jsonStringSlice(items []string) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, item := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jsonEscape(item))
	}
	b.WriteByte(']')
	return b.String()
}

// SimulateSpend performs a gas-free, read-only policy dry-run against live
// on-chain vault and session state and returns a structured JSON verdict.
// Used by the local Go simulator (ochyro simulate) and ochyro-mcp before signing.
func SimulateSpend(vaultID string, agentAddr string, recipient string, amount int64, isNativeSession bool) string {
	rawVault := vaults.Get(vaultID)
	if rawVault == nil {
		return `{"allowed":false,"requiresApproval":false,"code":"ERR_VAULT_NOT_FOUND","reason":"vault not found"}`
	}
	v := rawVault.(*Vault)

	rawGrant := v.Sessions.Get(agentAddr)
	if rawGrant == nil {
		return `{"allowed":false,"requiresApproval":false,"code":"ERR_UNAUTHORIZED","reason":"agent session key not registered on vault"}`
	}
	grant := rawGrant.(*SessionGrant)
	height := runtime.ChainHeight()

	ctx := policy.SessionContext{
		IsNativeSession: isNativeSession,
		SessionPubKey:   agentAddr,
	}
	verdict := policy.EvaluateSpend(
		grant.Policy,
		grant.Window,
		v.AvailableBalance(),
		v.Frozen,
		height,
		ctx,
		recipient,
		amount,
	)

	var b strings.Builder
	b.WriteString(`{"allowed":`)
	b.WriteString(jsonBool(verdict.Allowed))
	b.WriteString(`,"requiresApproval":`)
	b.WriteString(jsonBool(verdict.RequiresApproval))
	b.WriteString(`,"code":`)
	b.WriteString(jsonEscape(verdict.Code))
	b.WriteString(`,"reason":`)
	b.WriteString(jsonEscape(verdict.Reason))
	b.WriteString(`,"effectiveWindow":`)
	b.WriteString(jsonInt64(verdict.EffectiveWindow))
	b.WriteString(`,"remainingInWindow":`)
	b.WriteString(jsonInt64(verdict.RemainingInWindow))
	b.WriteString(`,"cooldownRemaining":`)
	b.WriteString(jsonInt64(verdict.CooldownRemaining))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(jsonInt64(height))
	b.WriteString(`,"vaultBalance":`)
	b.WriteString(jsonInt64(v.Balance))
	b.WriteString(`,"availableBalance":`)
	b.WriteString(jsonInt64(v.AvailableBalance()))
	b.WriteByte('}')
	return b.String()
}

// GetSessionJSON returns live policy + sliding-window state for one agent session key.
func GetSessionJSON(vaultID string, agentAddr string) string {
	rawVault := vaults.Get(vaultID)
	if rawVault == nil {
		return `{"error":"vault not found"}`
	}
	v := rawVault.(*Vault)
	rawGrant := v.Sessions.Get(agentAddr)
	if rawGrant == nil {
		return `{"error":"session key not found"}`
	}
	g := rawGrant.(*SessionGrant)
	height := runtime.ChainHeight()
	eff := policy.EffectiveWindowSpend(g.Policy, g.Window, height)
	rem := g.Policy.MaxPerWindow - eff
	if rem < 0 {
		rem = 0
	}

	var b strings.Builder
	b.WriteString(`{"vaultId":`)
	b.WriteString(jsonEscape(v.ID))
	b.WriteString(`,"agentAddr":`)
	b.WriteString(jsonEscape(string(g.AgentAddr)))
	b.WriteString(`,"label":`)
	b.WriteString(jsonEscape(g.Label))
	b.WriteString(`,"vaultFrozen":`)
	b.WriteString(jsonBool(v.Frozen))
	b.WriteString(`,"vaultBalance":`)
	b.WriteString(jsonInt64(v.Balance))
	b.WriteString(`,"availableBalance":`)
	b.WriteString(jsonInt64(v.AvailableBalance()))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(jsonInt64(height))
	b.WriteString(`,"maxPerTx":`)
	b.WriteString(jsonInt64(g.Policy.MaxPerTx))
	b.WriteString(`,"instantCap":`)
	b.WriteString(jsonInt64(g.Policy.InstantCap))
	b.WriteString(`,"maxPerWindow":`)
	b.WriteString(jsonInt64(g.Policy.MaxPerWindow))
	b.WriteString(`,"windowBlocks":`)
	b.WriteString(jsonInt64(g.Policy.WindowBlocks))
	b.WriteString(`,"cooldownBlocks":`)
	b.WriteString(jsonInt64(g.Policy.CooldownBlocks))
	b.WriteString(`,"expiresAtHeight":`)
	b.WriteString(jsonInt64(g.Policy.ExpiresAtHeight))
	b.WriteString(`,"requireAllowlist":`)
	b.WriteString(jsonBool(g.Policy.RequireAllowlist))
	b.WriteString(`,"requireNativeSession":`)
	b.WriteString(jsonBool(g.Policy.RequireNativeSession))
	b.WriteString(`,"revoked":`)
	b.WriteString(jsonBool(g.Policy.Revoked))
	b.WriteString(`,"allowedRecipients":`)
	b.WriteString(jsonStringSlice(g.Policy.AllowedRecipients))
	b.WriteString(`,"effectiveWindow":`)
	b.WriteString(jsonInt64(eff))
	b.WriteString(`,"remainingInWindow":`)
	b.WriteString(jsonInt64(rem))
	b.WriteString(`,"lastSpendHeight":`)
	b.WriteString(jsonInt64(g.Window.LastSpendHeight))
	b.WriteString(`,"totalSpent":`)
	b.WriteString(jsonInt64(g.Window.TotalSpent))
	b.WriteString(`,"spendCount":`)
	b.WriteString(jsonInt64(g.Window.SpendCount))
	b.WriteString(`,"nativeSessionCount":`)
	b.WriteString(jsonInt64(g.NativeSessionCount))
	b.WriteByte('}')
	return b.String()
}

// GetVaultJSON returns a complete JSON snapshot of vault state, sessions, pending queue, and recent logs.
func GetVaultJSON(vaultID string) string {
	rawVault := vaults.Get(vaultID)
	if rawVault == nil {
		return `{"error":"vault not found"}`
	}
	v := rawVault.(*Vault)
	height := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(jsonEscape(v.ID))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonEscape(string(v.Owner)))
	b.WriteString(`,"label":`)
	b.WriteString(jsonEscape(v.Label))
	b.WriteString(`,"balance":`)
	b.WriteString(jsonInt64(v.Balance))
	b.WriteString(`,"reserved":`)
	b.WriteString(jsonInt64(v.Reserved))
	b.WriteString(`,"availableBalance":`)
	b.WriteString(jsonInt64(v.AvailableBalance()))
	b.WriteString(`,"frozen":`)
	b.WriteString(jsonBool(v.Frozen))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(jsonInt64(height))
	b.WriteString(`,"totalSpent":`)
	b.WriteString(jsonInt64(v.TotalSpent))
	b.WriteString(`,"executedCount":`)
	b.WriteString(jsonInt64(v.ExecutedCount))
	b.WriteString(`,"blockedCount":`)
	b.WriteString(jsonInt64(v.BlockedCount))

	b.WriteString(`,"sessions":[`)
	first := true
	v.Sessions.Iterate("", "", func(key string, val any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(GetSessionJSON(vaultID, key))
		return false
	})
	b.WriteByte(']')

	b.WriteString(`,"pending":[`)
	first = true
	v.Pending.Iterate("", "", func(key string, val any) bool {
		req := val.(*PendingSpend)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":`)
		b.WriteString(jsonEscape(req.ID))
		b.WriteString(`,"agentAddr":`)
		b.WriteString(jsonEscape(string(req.AgentAddr)))
		b.WriteString(`,"recipient":`)
		b.WriteString(jsonEscape(string(req.Recipient)))
		b.WriteString(`,"amount":`)
		b.WriteString(jsonInt64(req.Amount))
		b.WriteString(`,"memo":`)
		b.WriteString(jsonEscape(req.Memo))
		b.WriteString(`,"createdAtHeight":`)
		b.WriteString(jsonInt64(req.CreatedAtHeight))
		b.WriteString(`,"status":`)
		b.WriteString(jsonEscape(req.Status))
		b.WriteByte('}')
		return false
	})
	b.WriteByte(']')

	b.WriteString(`,"logs":[`)
	for i := len(v.Logs) - 1; i >= 0; i-- {
		ev := v.Logs[i]
		if i < len(v.Logs)-1 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":`)
		b.WriteString(jsonEscape(ev.ID))
		b.WriteString(`,"height":`)
		b.WriteString(jsonInt64(ev.Height))
		b.WriteString(`,"action":`)
		b.WriteString(jsonEscape(ev.Action))
		b.WriteString(`,"actor":`)
		b.WriteString(jsonEscape(string(ev.Actor)))
		b.WriteString(`,"recipient":`)
		b.WriteString(jsonEscape(string(ev.Recipient)))
		b.WriteString(`,"amount":`)
		b.WriteString(jsonInt64(ev.Amount))
		b.WriteString(`,"code":`)
		b.WriteString(jsonEscape(ev.Code))
		b.WriteString(`,"memo":`)
		b.WriteString(jsonEscape(ev.Memo))
		b.WriteString(`,"nativeSession":`)
		b.WriteString(jsonBool(ev.NativeSession))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}
