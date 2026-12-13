package trade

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

func jsonInt64(v int64) string { return strconv.FormatInt(v, 10) }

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

// SimulateBotSwap runs a gas-free dry-run combining Ochyro's sliding-window rules
// with a live GnoSwap pool quote (router.DrySwapRoute).
func SimulateBotSwap(vaultID, botAddr, tokenInSym, tokenOutSym string, amountIn int64) string {
	rawVault := vaults.Get(vaultID)
	if rawVault == nil {
		return `{"allowed":false,"code":"ERR_VAULT_NOT_FOUND","reason":"vault not found"}`
	}
	v := rawVault.(*TradeVault)
	rawGrant := v.BotKeys.Get(botAddr)
	if rawGrant == nil {
		return `{"allowed":false,"code":"ERR_UNAUTHORIZED","reason":"bot key not registered on vault"}`
	}
	grant := rawGrant.(*BotKeyGrant)

	height := runtime.ChainHeight()
	ev := evaluateSwapQuoteAndPolicy(v, grant, botAddr, tokenInSym, tokenOutSym, amountIn, height)

	var b strings.Builder
	b.WriteString(`{"allowed":`)
	b.WriteString(jsonBool(ev.verdict.Allowed))
	b.WriteString(`,"code":`)
	b.WriteString(jsonEscape(ev.code))
	b.WriteString(`,"reason":`)
	b.WriteString(jsonEscape(ev.verdict.Reason))
	b.WriteString(`,"quotedOut":`)
	b.WriteString(jsonInt64(ev.quotedOut))
	b.WriteString(`,"minOutWithSlippage":`)
	b.WriteString(jsonInt64(ev.slippageFloor))
	b.WriteString(`,"remainingDailyBudget":`)
	b.WriteString(jsonInt64(ev.verdict.RemainingInWindow))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(jsonInt64(height))
	b.WriteByte('}')
	return b.String()
}

// GetVaultJSON returns the complete live vault, token balances, bot keys, and trade receipts as JSON.
func GetVaultJSON(vaultID string) string {
	rawVault := vaults.Get(vaultID)
	if rawVault == nil {
		return `{"error":"vault not found"}`
	}
	v := rawVault.(*TradeVault)
	height := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(jsonEscape(v.ID))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonEscape(string(v.Owner)))
	b.WriteString(`,"label":`)
	b.WriteString(jsonEscape(v.Label))
	b.WriteString(`,"wugnotBalance":`)
	b.WriteString(jsonInt64(v.WugnotBalance))
	b.WriteString(`,"gnsBalance":`)
	b.WriteString(jsonInt64(v.GnsBalance))
	b.WriteString(`,"frozen":`)
	b.WriteString(jsonBool(v.Frozen))
	b.WriteString(`,"currentHeight":`)
	b.WriteString(jsonInt64(height))
	b.WriteString(`,"totalVolume":`)
	b.WriteString(jsonInt64(v.TotalVolume))
	b.WriteString(`,"swapCount":`)
	b.WriteString(jsonInt64(v.SwapCount))
	b.WriteString(`,"blockedCount":`)
	b.WriteString(jsonInt64(v.BlockedCount))

	b.WriteString(`,"botKeys":[`)
	first := true
	v.BotKeys.Iterate("", "", func(key string, val any) bool {
		g := val.(*BotKeyGrant)
		eff := policy.EffectiveWindowSpend(g.Policy, g.Window, height)
		rem := g.Policy.MaxPerWindow - eff
		if rem < 0 {
			rem = 0
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"botAddr":`)
		b.WriteString(jsonEscape(string(g.BotAddr)))
		b.WriteString(`,"label":`)
		b.WriteString(jsonEscape(g.Label))
		b.WriteString(`,"maxPerTrade":`)
		b.WriteString(jsonInt64(g.Policy.MaxPerTx))
		b.WriteString(`,"dailyVolumeCap":`)
		b.WriteString(jsonInt64(g.Policy.MaxPerWindow))
		b.WriteString(`,"remainingDaily":`)
		b.WriteString(jsonInt64(rem))
		b.WriteString(`,"windowBlocks":`)
		b.WriteString(jsonInt64(g.Policy.WindowBlocks))
		b.WriteString(`,"cooldownBlocks":`)
		b.WriteString(jsonInt64(g.Policy.CooldownBlocks))
		b.WriteString(`,"expiresAtHeight":`)
		b.WriteString(jsonInt64(g.Policy.ExpiresAtHeight))
		b.WriteString(`,"maxSlippageBps":`)
		b.WriteString(jsonInt64(g.MaxSlippageBps))
		b.WriteString(`,"allowedPairs":`)
		b.WriteString(jsonStringSlice(g.AllowedPairs))
		b.WriteString(`,"revoked":`)
		b.WriteString(jsonBool(g.Policy.Revoked))
		b.WriteString(`,"swapCount":`)
		b.WriteString(jsonInt64(g.Window.SpendCount))
		b.WriteString(`,"totalVolume":`)
		b.WriteString(jsonInt64(g.Window.TotalSpent))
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
		b.WriteString(`,"tokenIn":`)
		b.WriteString(jsonEscape(ev.TokenIn))
		b.WriteString(`,"tokenOut":`)
		b.WriteString(jsonEscape(ev.TokenOut))
		b.WriteString(`,"amountIn":`)
		b.WriteString(jsonInt64(ev.AmountIn))
		b.WriteString(`,"amountOut":`)
		b.WriteString(jsonInt64(ev.AmountOut))
		b.WriteString(`,"code":`)
		b.WriteString(jsonEscape(ev.Code))
		b.WriteString(`,"memo":`)
		b.WriteString(jsonEscape(ev.Memo))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}
