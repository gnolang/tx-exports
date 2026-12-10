package keel

import (
	"strconv"
	"strings"

	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/keel"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves Keel's zero-server gnoweb Markdown & inline SVG interface.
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
	b.WriteString(md.H1("Keel — Auto-Rebalancing GnoSwap Vaults"))
	b.WriteString("Hands-free concentrated liquidity on GnoSwap (`wugnot:GNS:3000`) with composable `GRC20` shares, ")
	b.WriteString("TWAP manipulation guards, readable Go `RangePolicy` strategies, and in-place NFT `Reposition()`.\n\n")
	b.WriteString(md.Blockquote(
		"Revenue & Payer Model: LPs pay a 10% performance fee solely on harvested GnoSwap swap fees " +
			"(7% protocol treasury, 3% permissionless keeper bounty), settled atomically during Compound/Rebalance, with 0% deposit fee.",
	))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("Realm Address: `%s` · Treasury: `%s` · Policies: %d\n\n", rAddr, treasury.String(), len(policies)))

	tbl := mdtable.Table{
		Headers: []string{"ID", "Vault", "Policy", "Range", "Spot / TWAP", "NFT", "Actions"},
	}
	for _, e := range vaults {
		spot, twap, sqrtStr, _ := livePoolTicks(e.poolKey, e.state.Config.Window)
		tot0, tot1 := vaultPositionAmounts(e, sqrtStr)
		status := "IN RANGE"
		if spot < e.state.Lower || spot >= e.state.Upper {
			status = "OUT OF RANGE"
		}
		rebURL := txlink.NewLink("Rebalance").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
		cmpURL := txlink.NewLink("Compound").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()

		tbl.Rows = append(tbl.Rows, []string{
			ufmt.Sprintf("[%d](%s:vault/%d)", e.id, pkgRel, e.id),
			e.name,
			md.InlineCode(e.state.Policy.Name()),
			ufmt.Sprintf("[%d, %d) (%s)", e.state.Lower, e.state.Upper, status),
			ufmt.Sprintf("%d / %d", spot, twap),
			ufmt.Sprintf("#%d", e.state.PositionID),
			md.Link("Rebalance (3%)", rebURL) + " · " + md.Link("Compound", cmpURL),
		})

		b.WriteString(keel.RenderVaultRangeSVG(keel.RangeCard{
			VaultName:      e.name,
			PolicyName:     e.state.Policy.Name() + " — " + e.state.Policy.Description(),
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

	b.WriteString(md.H2("Vault Summary"))
	b.WriteString(tbl.String())
	b.WriteString("\n")
	b.WriteString(md.H2("Registered Go Range Policies"))
	for _, p := range policies {
		b.WriteString(ufmt.Sprintf("- **%s**: %s\n", md.InlineCode(p.Name()), p.Description()))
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
	b.WriteString(ufmt.Sprintf("[← All Vaults](%s)\n\n", pkgRel))
	b.WriteString(md.H1("Keel Vault: " + e.name))
	b.WriteString(keel.RenderVaultRangeSVG(keel.RangeCard{
		VaultName:      e.name,
		PolicyName:     e.state.Policy.Name(),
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
	b.WriteString(ufmt.Sprintf("- **Realm:** `%s` · **Pool:** `%s`\n", realmAddr, e.poolKey))
	b.WriteString(ufmt.Sprintf("- **Position NFT:** `#%d` · **Liquidity:** `%s` · **Total Shares:** `%d`\n", e.state.PositionID, e.state.Liquidity.String(), e.state.TotalSupply))
	b.WriteString(ufmt.Sprintf("- **Rebalance Check:** `%t` (`%s`)\n\n", canReb, note))

	rebURL := txlink.NewLink("Rebalance").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
	cmpURL := txlink.NewLink("Compound").AddArgs("vaultID", ufmt.Sprintf("%d", e.id), "deadline", "0").URL()
	b.WriteString(md.Link("Trigger Rebalance (Earn 3% Fee)", rebURL) + " · " + md.Link("Compound Fees", cmpURL) + "\n\n")

	if len(e.state.History) > 0 {
		ht := mdtable.Table{Headers: []string{"Timestamp", "NFT", "Spot", "TWAP", "New Range"}}
		for _, r := range e.state.History {
			ht.Rows = append(ht.Rows, []string{
				ufmt.Sprintf("%d", r.Time),
				ufmt.Sprintf("#%d", r.ID),
				ufmt.Sprintf("%d", r.Spot),
				ufmt.Sprintf("%d", r.Twap),
				ufmt.Sprintf("[%d, %d)", r.Lower, r.Upper),
			})
		}
		b.WriteString(md.H2("Rebalance History"))
		b.WriteString(ht.String())
	}
	return b.String()
}
