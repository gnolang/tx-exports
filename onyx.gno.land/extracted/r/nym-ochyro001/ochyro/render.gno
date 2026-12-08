package ochyro

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-ochyro001/policy"
)

// Render serves the multi-route gnoweb dashboard and raw JSON API route:
//   - ""               -> Ochyro overview, global stats, and vault directory
//   - "v/<vaultID>"    -> Live vault dashboard (session keys, co-sign queue, audit log)
//   - "api/vault/<id>" -> Machine-readable JSON snapshot for CLI / MCP / static UI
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
	return "# Ochyro — Route Not Found\n\nUnknown path: `" + path + "`\n\n[Back to Ochyro Home](/r/nym-ochyro001/ochyro)"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Ochyro — Programmable Session-Key Firewall for AI Agents\n\n")
	b.WriteString("> **Defense-in-depth for autonomous `$GNOT` agents, `x402` micropayments, and native GnoVM session keys (`chain/runtime.GetSessionInfo`).**\n")
	b.WriteString("> Master keys stay cold. Agents get disposable, rule-bound allowance keys enforced both off-chain (`ochyro-mcp`) and on-chain.\n\n")

	b.WriteString("## Network Telemetry\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString("| Active Vaults | **" + strconv.Itoa(vaults.Size()) + "** |\n")
	b.WriteString("| Protected Value | **" + policy.FormatGNOT(totalProtected) + "** |\n")
	b.WriteString("| Authorized Spends | **" + strconv.FormatInt(totalExecuted, 10) + "** |\n")
	b.WriteString("| Blocked / Vetoed Threats | **" + strconv.FormatInt(totalBlocked, 10) + "** |\n")
	b.WriteString("| Current Block Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n\n")

	b.WriteString("## Protected Vaults\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults deployed yet. Call `CreateVault` to deploy your first protected agent vault._\n\n")
	} else {
		b.WriteString("| Vault | Label | Owner | Balance | Status | Sessions | Spends |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :---: | :---: |\n")
		vaults.Iterate("", "", func(key string, val any) bool {
			v := val.(*Vault)
			status := "ACTIVE"
			if v.Frozen {
				status = "FROZEN"
			}
			b.WriteString("| [" + v.ID + "](/r/nym-ochyro001/ochyro:v/" + v.ID + ") | ")
			b.WriteString(v.Label + " | ")
			b.WriteString("`" + shortAddr(string(v.Owner)) + "` | ")
			b.WriteString(policy.FormatGNOT(v.Balance) + " | ")
			b.WriteString("**" + status + "** | ")
			b.WriteString(strconv.Itoa(v.Sessions.Size()) + " | ")
			b.WriteString(strconv.FormatInt(v.ExecutedCount, 10) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Composable Policy Engine (`gno.land/p/nym-ochyro001/policy`)\n\n")
	b.WriteString("Any Gno realm can import Ochyro's zero-dependency sliding-window policy engine in 5 lines:\n\n")
	b.WriteString("```go\n")
	b.WriteString("import \"gno.land/p/nym-ochyro001/policy\"\n\n")
	b.WriteString("verdict := policy.EvaluateSpend(p, win, balance, frozen, runtime.ChainHeight(), ctx, recipient, amount)\n")
	b.WriteString("if !verdict.Allowed {\n")
	b.WriteString("    panic(\"[BLOCKED: \" + verdict.Code + \"] \" + verdict.Reason)\n")
	b.WriteString("}\n")
	b.WriteString("```\n")
	return b.String()
}

func renderVault(vaultID string) string {
	raw := vaults.Get(vaultID)
	if raw == nil {
		return "# Vault Not Found\n\nVault `" + vaultID + "` does not exist.\n\n[Back to Ochyro Home](/r/nym-ochyro001/ochyro)"
	}
	v := raw.(*Vault)
	height := runtime.ChainHeight()

	status := "ACTIVE"
	if v.Frozen {
		status = "FROZEN (ALL SPENDS HALTED)"
	}

	var b strings.Builder
	b.WriteString("# Ochyro Vault `" + v.ID + "` — " + v.Label + "\n\n")
	b.WriteString("[← All Vaults](/r/nym-ochyro001/ochyro) | [Raw JSON State](/r/nym-ochyro001/ochyro:api/vault/" + v.ID + ")\n\n")

	b.WriteString("| Property | Value |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString("| Status | **" + status + "** |\n")
	b.WriteString("| Owner (Master Key) | `" + string(v.Owner) + "` |\n")
	b.WriteString("| Total Balance | **" + policy.FormatGNOT(v.Balance) + "** |\n")
	b.WriteString("| Available Liquid Balance | " + policy.FormatGNOT(v.AvailableBalance()) + " |\n")
	b.WriteString("| Reserved (Pending Co-Sign) | " + policy.FormatGNOT(v.Reserved) + " |\n")
	b.WriteString("| Lifetime Spent | " + policy.FormatGNOT(v.TotalSpent) + " (" + strconv.FormatInt(v.ExecutedCount, 10) + " txs) |\n")
	b.WriteString("| Blocked / Vetoed Threats | **" + strconv.FormatInt(v.BlockedCount, 10) + "** |\n")
	b.WriteString("| Current Block Height | `" + strconv.FormatInt(height, 10) + "` |\n\n")

	b.WriteString("## Session Keys & Guardrails\n\n")
	if v.Sessions.Size() == 0 {
		b.WriteString("_No session keys granted yet._\n\n")
	} else {
		b.WriteString("| Agent Key | Label | Status | Max/Tx | Instant Cap | Sliding Window Remaining | Expiry | Mode |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
		v.Sessions.Iterate("", "", func(key string, val any) bool {
			g := val.(*SessionGrant)
			st := "ACTIVE"
			if g.Policy.Revoked {
				st = "REVOKED"
			} else if g.Policy.ExpiresAtHeight > 0 && height >= g.Policy.ExpiresAtHeight {
				st = "EXPIRED"
			}
			eff := policy.EffectiveWindowSpend(g.Policy, g.Window, height)
			rem := g.Policy.MaxPerWindow - eff
			if rem < 0 {
				rem = 0
			}
			expStr := "None"
			if g.Policy.ExpiresAtHeight > 0 {
				if height >= g.Policy.ExpiresAtHeight {
					expStr = "Expired @" + strconv.FormatInt(g.Policy.ExpiresAtHeight, 10)
				} else {
					expStr = strconv.FormatInt(g.Policy.ExpiresAtHeight-height, 10) + " blocks left"
				}
			}
			mode := "Delegated + Native"
			if g.Policy.RequireNativeSession {
				mode = "Native Session Only"
			}
			instantStr := "Same as Max/Tx"
			if g.Policy.InstantCap > 0 {
				instantStr = policy.FormatGNOT(g.Policy.InstantCap)
			}
			b.WriteString("| `" + shortAddr(string(g.AgentAddr)) + "` | ")
			b.WriteString(g.Label + " | ")
			b.WriteString("**" + st + "** | ")
			b.WriteString(policy.FormatGNOT(g.Policy.MaxPerTx) + " | ")
			b.WriteString(instantStr + " | ")
			b.WriteString(policy.FormatGNOT(rem) + " / " + policy.FormatGNOT(g.Policy.MaxPerWindow) + " | ")
			b.WriteString(expStr + " | ")
			b.WriteString(mode + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## 2-Tier Owner Co-Sign Queue\n\n")
	if v.Pending.Size() == 0 {
		b.WriteString("_No queued co-sign requests._\n\n")
	} else {
		b.WriteString("| ID | Status | Agent | Recipient | Amount | Memo | Block |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
		v.Pending.Iterate("", "", func(key string, val any) bool {
			req := val.(*PendingSpend)
			b.WriteString("| `" + req.ID + "` | **" + req.Status + "** | `")
			b.WriteString(shortAddr(string(req.AgentAddr)) + "` | `")
			b.WriteString(shortAddr(string(req.Recipient)) + "` | ")
			b.WriteString(policy.FormatGNOT(req.Amount) + " | ")
			b.WriteString(req.Memo + " | `")
			b.WriteString(strconv.FormatInt(req.CreatedAtHeight, 10) + "` |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Immutable Audit Trail (Latest Events)\n\n")
	if len(v.Logs) == 0 {
		b.WriteString("_No events yet._\n")
	} else {
		b.WriteString("| Event | Block | Action | Actor | Recipient | Amount | Code | Memo |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
		for i := len(v.Logs) - 1; i >= 0; i-- {
			ev := v.Logs[i]
			recStr := "-"
			if ev.Recipient != "" {
				recStr = "`" + shortAddr(string(ev.Recipient)) + "`"
			}
			amtStr := "-"
			if ev.Amount > 0 {
				amtStr = policy.FormatGNOT(ev.Amount)
			}
			b.WriteString("| `" + ev.ID + "` | `" + strconv.FormatInt(ev.Height, 10) + "` | **" + ev.Action + "** | `")
			b.WriteString(shortAddr(string(ev.Actor)) + "` | " + recStr + " | " + amtStr + " | `")
			b.WriteString(ev.Code + "` | " + ev.Memo + " |\n")
		}
	}

	return b.String()
}

func shortAddr(a string) string {
	if len(a) <= 16 {
		return a
	}
	return a[:10] + "..." + a[len(a)-6:]
}
