package gimbal

import (
	"strconv"
	"strings"

	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves Gimbal's zero-server gnoweb Markdown & inline SVG interface.
func Render(path string) string {
	rAddr := realmAddr.String()
	pkgRel := strings.TrimPrefix(realmPath, "gno.land")

	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || int(id) >= len(vaults) {
			return "# Vault not found\n"
		}
		return renderVaultPage(mustVault(id), rAddr, pkgRel)
	}

	var b strings.Builder
	b.WriteString(md.H1("Gimbal: self-rebalancing GnoSwap vaults"))
	b.WriteString("Each vault keeps a GnoSwap liquidity position in a range around the price, moves the range when the price drifts away, ")
	b.WriteString("and puts the fees back in. Vault shares are GRC20 tokens.\n\n")
	b.WriteString("Fees: 10% of harvested swap fees, 7% to the treasury and 3% to whoever sends the call that collects them (Compound, Rebalance, Deposit or Withdraw). No deposit or withdrawal fee.\n\n")
	b.WriteString("The code is unaudited. A deposit can come back worth less than you put in: the pool price moves, and each range move pays swap fees.\n\n")
	b.WriteString(ufmt.Sprintf("Realm: `%s` · Treasury: `%s` · Strategies: %d\n\n", rAddr, treasury.String(), len(policies)))

	tbl := mdtable.Table{
		Headers: []string{"ID", "Vault", "Strategy", "Range", "Spot / 5-min average", "NFT", "Actions"},
	}
	for _, e := range vaults {
		spot, twap, sqrtStr, _ := livePoolTicks(e.poolKey, e.state.Config.Window)
		tot0, tot1 := vaultPositionAmounts(e, sqrtStr)
		status := "in range"
		if spot < e.state.Lower || spot >= e.state.Upper {
			status = "out of range"
		}
		rebURL := txlink.NewLink("Rebalance").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
		cmpURL := txlink.NewLink("Compound").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()

		tbl.Rows = append(tbl.Rows, []string{
			ufmt.Sprintf("[%d](%s:vault/%d)", e.id, pkgRel, e.id),
			md.EscapeText(e.name),
			md.InlineCode(e.policy),
			ufmt.Sprintf("[%d, %d) (%s)", e.state.Lower, e.state.Upper, status),
			ufmt.Sprintf("%d / %d", spot, twap),
			ufmt.Sprintf("#%d", e.state.PositionID),
			md.Link("Rebalance", rebURL) + " · " + md.Link("Compound", cmpURL),
		})

		b.WriteString(gimbal.RenderVaultRangeSVG(gimbal.RangeCard{
			VaultName:      e.name,
			PolicyName:     e.policy + " — " + policyDesc(e.policy),
			TickLower:      int(e.state.Lower),
			TickUpper:      int(e.state.Upper),
			SpotTick:       int(spot),
			TwapTick:       int(twap),
			TVL:            fmtTVL(tot0, tot1),
			Rebalances:     e.rebalances,
			FeeLPBps:       9000,
			FeeTreasuryBps: 700,
			FeeKeeperBps:   300,
		}))
		b.WriteString("\n\n")
	}

	b.WriteString(md.H2("Vaults"))
	b.WriteString(tbl.String())
	b.WriteString("\n")
	b.WriteString(md.H2("Strategies"))
	for _, p := range policies {
		b.WriteString(ufmt.Sprintf("- **%s**: %s\n", md.InlineCode(p.name), md.EscapeText(p.desc)))
	}
	return b.String()
}

func fmtUnits(v int64) string {
	if v <= 0 {
		return "0"
	}
	whole := v / 1000000
	frac := (v % 1000000) / 10000
	if frac == 0 {
		return ufmt.Sprintf("%d", whole)
	}
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d", whole, frac)
	}
	return ufmt.Sprintf("%d.%d", whole, frac)
}

func fmtTVL(tot0, tot1 int64) string {
	return ufmt.Sprintf("%s wugnot / %s GNS", fmtUnits(tot0), fmtUnits(tot1))
}

func renderVaultPage(e *VaultEntry, realmAddr, pkgRel string) string {
	spot, twap, sqrtStr, _ := livePoolTicks(e.poolKey, e.state.Config.Window)
	tot0, tot1 := vaultPositionAmounts(e, sqrtStr)
	canReb, note := CanRebalance(e.id)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← All vaults](%s)\n\n", pkgRel))
	b.WriteString(md.H1(md.EscapeText(e.name)))
	b.WriteString(gimbal.RenderVaultRangeSVG(gimbal.RangeCard{
		VaultName:      e.name,
		PolicyName:     e.policy,
		TickLower:      int(e.state.Lower),
		TickUpper:      int(e.state.Upper),
		SpotTick:       int(spot),
		TwapTick:       int(twap),
		TVL:            fmtTVL(tot0, tot1),
		Rebalances:     e.rebalances,
		FeeLPBps:       9000,
		FeeTreasuryBps: 700,
		FeeKeeperBps:   300,
	}))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("- Realm: `%s` · Pool: `%s`\n", realmAddr, e.poolKey))
	b.WriteString(ufmt.Sprintf("- Position NFT: `#%d` · Liquidity: `%s` · Total shares: `%d`\n", e.state.PositionID, e.state.Liquidity.String(), e.state.TotalSupply))
	b.WriteString(ufmt.Sprintf("- Ready to rebalance: `%t` (%s)\n", canReb, note))
	if e.pendingPolicy != "" {
		b.WriteString(ufmt.Sprintf("- Strategy switch announced: `%s` applies from unix time %d\n", e.pendingPolicy, e.pendingAt))
	}
	b.WriteString("\n")

	rebURL := txlink.NewLink("Rebalance").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
	cmpURL := txlink.NewLink("Compound").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
	b.WriteString(md.Link("Rebalance", rebURL) + " · " + md.Link("Compound", cmpURL) + " (the caller earns 3% of the harvested fees)" + "\n\n")

	if len(e.state.History) > 0 {
		ht := mdtable.Table{Headers: []string{"Time (unix)", "NFT", "Spot", "5-min average", "New range"}}
		for _, r := range e.state.History {
			ht.Rows = append(ht.Rows, []string{
				ufmt.Sprintf("%d", r.Time),
				ufmt.Sprintf("#%d", r.ID),
				ufmt.Sprintf("%d", r.Spot),
				ufmt.Sprintf("%d", r.Twap),
				ufmt.Sprintf("[%d, %d)", r.Lower, r.Upper),
			})
		}
		b.WriteString(md.H2("Range moves"))
		b.WriteString(ht.String())
	}
	return b.String()
}
