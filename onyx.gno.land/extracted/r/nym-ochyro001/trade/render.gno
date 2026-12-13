package trade

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-ochyro001/policy"
)

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-5:]
}

func formatToken(amount int64, sym string) string {
	if sym == SymbolGNOT {
		return policy.FormatGNOT(amount)
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	if frac < 0 {
		frac = -frac
	}
	s := strconv.FormatInt(frac, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return strconv.FormatInt(whole, 10) + "." + s + " " + sym
}

// Render serves the gnoweb dashboard and raw JSON API:
//   - ""               -> Ochyro Trade Vault overview
//   - "v/<vaultID>"    -> Live vault portfolio, Trade-Only Bot Keys, and trade receipts
//   - "api/vault/<id>" -> Machine-readable JSON snapshot
func Render(path string) string {
	p := strings.Trim(path, "/")
	if p == "" {
		return renderHome()
	}
	if strings.HasPrefix(p, "v/") {
		return renderVault(strings.TrimPrefix(p, "v/"))
	}
	if strings.HasPrefix(p, "api/vault/") {
		return GetVaultJSON(strings.TrimPrefix(p, "api/vault/"))
	}
	return "# Ochyro — Route Not Found\n\n[Back to Ochyro Trade Vault](/r/nym-ochyro001/trade)"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Ochyro — Trade-Only Bot Keys for GnoSwap\n\n")
	b.WriteString("> **Exchange-style Trade-Only Bot Keys (`Trade = YES · Withdraw = NEVER`) on Gno.land — 100% non-custodial, zero servers.**\n\n")
	b.WriteString("| Metric | Value |\n| :--- | :--- |\n")
	b.WriteString("| Active Vaults | **" + strconv.Itoa(vaults.Size()) + "** |\n")
	b.WriteString("| Live GnoSwap Bot Trades | **" + strconv.FormatInt(totalSwaps, 10) + "** |\n")
	b.WriteString("| Blocked Threats | **" + strconv.FormatInt(totalBlocked, 10) + "** |\n")
	b.WriteString("| Block Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n\n")

	if vaults.Size() > 0 {
		b.WriteString("## Protected Trading Vaults\n\n")
		b.WriteString("| Vault | Label | Owner | GNOT | GNS | Bot Keys | Trades |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :---: | :---: |\n")
		vaults.Iterate("", "", func(key string, val any) bool {
			v := val.(*TradeVault)
			b.WriteString("| [" + v.ID + "](/r/nym-ochyro001/trade:v/" + v.ID + ") | ")
			b.WriteString(v.Label + " | `" + shortAddr(string(v.Owner)) + "` | ")
			b.WriteString(formatToken(v.WugnotBalance, SymbolGNOT) + " | ")
			b.WriteString(formatToken(v.GnsBalance, SymbolGNS) + " | ")
			b.WriteString(strconv.Itoa(v.BotKeys.Size()) + " | ")
			b.WriteString(strconv.FormatInt(v.SwapCount, 10) + " |\n")
			return false
		})
	}
	return b.String()
}

func renderVault(vaultID string) string {
	raw := vaults.Get(vaultID)
	if raw == nil {
		return "# Vault Not Found\n\n[Back to Ochyro](/r/nym-ochyro001/trade)"
	}
	v := raw.(*TradeVault)
	var b strings.Builder
	b.WriteString("# " + v.Label + " (`" + v.ID + "`)\n\n")
	b.WriteString("* **Owner:** `" + string(v.Owner) + "`\n")
	b.WriteString("* **GNOT Balance:** **" + formatToken(v.WugnotBalance, SymbolGNOT) + "**\n")
	b.WriteString("* **GNS Balance:** **" + formatToken(v.GnsBalance, SymbolGNS) + "**\n")
	b.WriteString("* **Trades Executed:** **" + strconv.FormatInt(v.SwapCount, 10) + "** | **Blocked:** **" + strconv.FormatInt(v.BlockedCount, 10) + "**\n\n")

	b.WriteString("## Recent Activity\n\n")
	b.WriteString("| Event | Block | Action | Pair / Amount | Verdict | Details |\n")
	b.WriteString("| :--- | :---: | :--- | :--- | :--- | :--- |\n")
	for i := len(v.Logs) - 1; i >= 0; i-- {
		ev := v.Logs[i]
		amt := "-"
		if ev.AmountIn > 0 {
			amt = formatToken(ev.AmountIn, ev.TokenIn)
			if ev.AmountOut > 0 && ev.TokenOut != "" {
				amt += " -> " + formatToken(ev.AmountOut, ev.TokenOut)
			}
		}
		b.WriteString("| `" + ev.ID + "` | `" + strconv.FormatInt(ev.Height, 10) + "` | **" + ev.Action + "** | " + amt + " | `" + ev.Code + "` | " + ev.Memo + " |\n")
	}
	return b.String()
}
