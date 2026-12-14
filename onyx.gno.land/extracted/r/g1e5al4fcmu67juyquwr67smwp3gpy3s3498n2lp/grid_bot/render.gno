package grid_bot

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render serves a native gnoweb Markdown dashboard for Phase 2 Grid Strategies.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if strings.HasPrefix(clean, "vault/") {
		idStr := strings.TrimPrefix(clean, "vault/")
		if vid, err := strconv.ParseUint(idStr, 10, 64); err == nil {
			return renderSingleGrid(vid)
		}
	}
	return renderOverview()
}

func renderOverview() string {
	var b strings.Builder
	b.WriteString("# Anthesis Phase 2 — Autonomous On-Chain Grid Bot\n\n")
	b.WriteString(ufmt.Sprintf("Bot Realm Address (for `vaults.SetOperator`): `%s`\n\n", botAddr.String()))
	b.WriteString(ufmt.Sprintf("Configured Grid Strategies: **%d**\n\n", gridsTree.Size()))

	if gridsTree.Size() == 0 {
		b.WriteString("_No vault grid strategies configured yet._\n")
		return b.String()
	}

	b.WriteString("| Vault | Status | Delegated | Price Band (GNOT/GNS) | Next Buy / Sell | Live Spot | Step Ready | Fills |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")

	height := runtime.ChainHeight()
	gridsTree.Iterate("", "", func(_ string, val any) bool {
		g := val.(*GridStrategy)
		snap, err := tryGetVaultSnapshot(g.VaultID)
		if err != nil {
			return false
		}
		plan := evaluateStep(g, snap, height)
		buyStr := "—"
		if g.NextBuyLevel >= 0 {
			buyStr = fmtScale6(priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextBuyLevel))
		}
		sellStr := "—"
		if g.NextSellLevel >= 0 {
			sellStr = fmtScale6(priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextSellLevel))
		}
		delegated := snap.Operator == botAddr && snap.OperatorKind == "BOT"
		ready := plan.Reason
		if plan.ShouldStep {
			if plan.ZeroForOne {
				ready = "**BUY READY**"
			} else {
				ready = "**SELL READY**"
			}
		}
		b.WriteString(ufmt.Sprintf(
			"| [#%d %s](:vault/%d) | %s | %v | `%s` – `%s` (%d rungs) | `%s` / `%s` | `%s` | %s | %d |\n",
			g.VaultID, snap.Name, g.VaultID,
			snap.Status, delegated,
			fmtScale6(g.LowerPriceE6), fmtScale6(g.UpperPriceE6), g.NumGrids,
			buyStr, sellStr, fmtScale6(plan.SpotPriceE6), ready, g.TotalFills,
		))
		return false
	})

	return b.String()
}

func renderSingleGrid(vaultID uint64) string {
	g := getGrid(vaultID)
	if g == nil {
		return ufmt.Sprintf("# Grid Strategy — Vault #%d\n\n_Not configured._\n\n[<- All Grids](:)\n", vaultID)
	}
	snap, err := tryGetVaultSnapshot(vaultID)
	if err != nil {
		return ufmt.Sprintf("# Grid Strategy — Vault #%d\n\nError querying vault: `%s`\n", vaultID, err.Error())
	}
	plan := evaluateStep(g, snap, runtime.ChainHeight())

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Vault #%d Grid Strategy — %s\n\n", vaultID, snap.Name))
	b.WriteString("[<- All Grids](:)\n\n")
	b.WriteString("| Parameter | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| **Active / Vault Status** | %v / %s |\n", g.Active, snap.Status))
	b.WriteString(ufmt.Sprintf("| **Price Band** | `%s` – `%s` GNOT per GNS |\n", fmtScale6(g.LowerPriceE6), fmtScale6(g.UpperPriceE6)))
	b.WriteString(ufmt.Sprintf("| **Grid Levels / Order Size** | %d / `%s` wugnot |\n", g.NumGrids, fmtScale6(g.OrderSizeBase)))
	b.WriteString(ufmt.Sprintf("| **Live Spot Price** | `%s` GNOT per GNS |\n", fmtScale6(plan.SpotPriceE6)))
	b.WriteString(ufmt.Sprintf("| **Step Trigger Status** | `%s` |\n", plan.Reason))
	b.WriteString(ufmt.Sprintf("| **Total Grid Fills** | %d |\n\n", g.TotalFills))

	if len(g.Fills) > 0 {
		b.WriteString("## Recent Grid Fills\n\n")
		b.WriteString("| # | Side | Grid Rung | Spot | In | Out | Block |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		for i := len(g.Fills) - 1; i >= 0; i-- {
			f := g.Fills[i]
			side := "SELL GNS"
			if f.ZeroForOne {
				side = "BUY GNS"
			}
			b.WriteString(ufmt.Sprintf(
				"| #%d | %s | L%d | `%s` | `%s` | `%s` | #%d |\n",
				f.ID, side, f.GridLevel, fmtScale6(f.SpotPriceE6),
				fmtScale6(f.AmountIn), fmtScale6(f.AmountOut), f.BlockHeight,
			))
		}
	}
	return b.String()
}

func fmtScale6(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	whole := v / PriceScale
	frac := (v % PriceScale) / 100 // 4 decimal places
	prefix := ""
	if neg {
		prefix = "-"
	}
	return ufmt.Sprintf("%s%d.%04d", prefix, whole, frac)
}
