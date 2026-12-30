package imara

import (
	"strconv"
	"strings"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/mathx/v1"
	"gno.land/p/moul/txlink/v0"
)

func u(n uint64) string         { return strconv.FormatUint(n, 10) }
func action(name string) string { return "[" + name + "](" + txlink.Call(name) + ")" }

func ratioText(coll, debt, price uint64) string {
	if debt == 0 {
		return "— (no debt)"
	}
	ratio, ok := mathx.ICRBps(coll, debt, price)
	if !ok {
		return "— (ratio outside display range)"
	}
	return u(ratio)
}

func Render(path string) string {
	path = strings.TrimPrefix(path, ":")
	path = strings.TrimPrefix(path, "/")
	out := "# Imara\n\nMainnet. Unaudited.\n\n"
	if InstanceKind == "demo" {
		out += "**DEMO — deployer-set price; not a market oracle.**\n\n"
	}
	price, ok, source := OraclePrice()
	if Paused() {
		out += "**Paused until block " + strconv.FormatInt(PausedUntil(), 10) + "**: no new loans, no more borrowing, no collateral withdrawals. Repay, close, add collateral and liquidations still work.\n\n"
	}
	if !ok {
		out += "**Frozen: price unavailable** — " + source + ".\n\n"
	}
	switch {
	case strings.HasPrefix(path, "trove/"):
		who := address(strings.TrimPrefix(path, "trove/"))
		if !who.IsValid() {
			return out + "Not an address."
		}
		t := GetTrove(who)
		out += "Owner: " + string(who) + "\n\nCollateral (ugnot): " + u(t.Collateral) + "; debt (micro-IMD): " + u(t.Debt) + "\n\n"
		needed := uint64(0)
		if t.Debt >= LiquidationReserve {
			needed = t.Debt - LiquidationReserve
		}
		balance := BalanceOf(who)
		out += "IMD needed to close (micro-IMD): " + u(needed) + "; owner's IMD balance (micro-IMD): " + u(balance) + "\n\n"
		if balance < needed {
			out += "IMD shortfall to close (micro-IMD): " + u(needed-balance) + "\n\n"
		}
		if ok && t.Debt > 0 {
			out += "ICR (bps): " + ratioText(t.Collateral, t.Debt, price) + "\n\n"
		}
		out += action("AddColl") + " · " + action("WithdrawColl") + " · " + action("Borrow") + " · " + action("Repay") + " · " + action("CloseTrove") + " · " + action("ClaimSurplus") + "\n\nSurplus (ugnot): " + u(SurplusOf(who))
	case strings.HasPrefix(path, "troves"):
		offset := 0
		parts := strings.Split(path, "/")
		if len(parts) == 2 {
			n, err := strconv.Atoi(parts[1])
			if err == nil && n >= 0 {
				offset = n
			}
		}
		out += "## Troves (ascending NICR)\n\n| Owner | ugnot | micro-IMD |\n|---|---:|---:|\n"
		troveIndex.IterateByOffset(offset, MaxRedeemTroves, func(key string, value any) bool {
			who := value.(address)
			t := GetTrove(who)
			out += "| [" + string(who) + "](:trove/" + string(who) + ") | " + u(t.Collateral) + " | " + u(t.Debt) + " |\n"
			return false
		})
		if offset <= troveIndex.Size()-MaxRedeemTroves {
			out += "\n[Next](:troves/" + strconv.Itoa(offset+MaxRedeemTroves) + ")"
		}
	case strings.HasPrefix(path, "sp"):
		out += "## Stability Pool\n\nDeposits (micro-IMD): " + u(spTotal) + "; unclaimed GNOT including rounding dust (ugnot): " + u(spCollateral) + "; maximum amount (micro-IMD): " + u(maxAmount) + "; P: " + u(spP) + "; epoch: " + u(spEpoch) + "; scale: " + u(spScale) + "\n\n" + action("DepositSP") + " · " + action("WithdrawSP") + " · " + action("ClaimSPGains") + " · " + action("Liquidate") + " · " + action("LiquidateBatch")
	case strings.HasPrefix(path, "savings"):
		out += "## Savings (sIMD)\n\nVault assets (micro-IMD): " + u(SavingsAssets()) + "; shares: " + u(totalSavingsShares) + "; virtual assets and shares: " + u(SavingsVirtualOffset) + ".\n\nShare price (micro-IMD per 1e6 shares, including virtual offset): " + u(SavingsSharePrice()) + ". Total fees to savers (micro-IMD): " + u(SavingsTotalFees()) + ". Realised annualised rate since launch: " + savingsRateText() + ". Estimate: 22,600 blocks/day, 8,249,000 blocks/year; simple share-price change, including rounding and donations. Block times vary.\n\n" + action("DepositSavings") + " · " + action("WithdrawSavings") + "\n\nWithdrawSavings takes shares. Tiny deposits minting zero shares are refused."
	case path == "controls":
		out += controlsText()
	case path == "params":
		out += "MCR bps: " + u(mcrBps) + "; borrow fee bps: " + u(borrowFeeBps) + "; redemption fee bps: " + u(redemptionFeeBps) + "; liquidation bonus bps: " + u(LiquidatorBonusBps) + "; reserve micro-IMD: " + u(LiquidationReserve) + "; minimum net debt (micro-IMD): " + u(MinNetDebt) + ".\n\nRedemption limit: 20; batch liquidation limit: 10; quorum: 2; demo freshness: 900 blocks. Oracle price range (8 decimals): " + u(OracleMinPrice) + " to " + u(OracleMaxPrice) + "; savings virtual offset: " + u(SavingsVirtualOffset) + ".\n\nUnallocatedRedemptionFees (ugnot): " + u(UnallocatedRedemptionFees()) + ". Future SP depositors cannot claim past unallocated fees.\n\nLiquidation uses available SP deposits, then redistributes remaining debt and collateral to surviving stakes. A final trove still requires full SP coverage. Liquidator receives the existing 0.5 IMD reserve and 0.5% GNOT bonus. The pool takes GNOT worth the debt it pays plus 10%, and troves taking shared-out debt take GNOT worth it plus the minimum ratio less 100% (both at the lower of the published and posters' price); the rest goes back to the borrower as claimable surplus. Live oracle has no admin setter.\n\n" + controlsText()
	default:
		bank, assigned, dust := NativeCustody()
		if bank < assigned {
			out += "**CUSTODY MISMATCH** — bank below assigned collateral; deficit (ugnot): " + u(assigned-bank) + "\n\n"
		}
		out += "Native custody (ugnot): " + u(bank) + "; assigned: " + u(assigned) + "; protocol dust and unsolicited transfers: " + u(dust) + "\n\n"
		out += "Total collateral (ugnot): " + u(totalCollateral) + "; debt (micro-IMD): " + u(totalDebt) + "; troves: " + strconv.Itoa(troves.Size()) + "\n\n"
		if ok {
			out += "Price (USD/GNOT, 8 decimals): " + u(price) + "; " + source + ". TCR (bps): " + ratioText(totalCollateral, totalDebt, price) + "\n\n"
		}
		out += "SP deposits (micro-IMD): " + u(spTotal) + "; [Stability Pool](:sp).\n\n[Savings](:savings) assets (micro-IMD): " + u(BalanceOf(savingsAddress)) + "; realised annualised rate since launch: " + savingsRateText() + ".\n\n" + action("OpenTrove") + " · " + action("Redeem") + " · [Troves](:troves) · [Parameters](:params) · [Controls](:controls). IMD transfers happen in the IMD realm (imara/imd/v1)."
	}
	if InstanceKind == "demo" {
		out += "\n\n" + action("SetDemoPrice")
	}
	return out
}

func controlsText() string {
	out := "## Team controls\n\nSigners (" + strconv.Itoa(board.Threshold()) + " needed):"
	for _, s := range board.Signers() {
		out += " " + string(s)
	}
	capText := u(debtCap)
	if debtCap == maxAmount {
		capText = "none"
	}
	out += ".\n\nSettings: MCR bps " + u(mcrBps) + "; borrow fee bps " + u(borrowFeeBps) + "; redemption fee bps " + u(redemptionFeeBps) +
		"; treasury share bps " + u(treasuryShareBps) + "; treasury " + string(treasury) + "; debt cap (micro-IMD) " + capText +
		"; brake bps " + u(brakeBps) + ".\n\nLimits: MCR 15000-25000; brake from the MCR to 30000; borrow fee 0-500; redemption fee floor 25-500; treasury share 0-3000. " +
		"Changes wait " + strconv.FormatInt(ChangeDelayBlocks, 10) + " blocks (about 48 hours) after approval, except lowering the cap, removing a signer and ending a pause. " +
		"Any one signer can pause for up to " + strconv.FormatInt(PauseMaxBlocks, 10) + " blocks. The controls cannot mint IMD in this realm, move anyone's GNOT or IMD, change a loan or set a price. They can change who posts prices (see the oracle) and add IMD branches (see the IMD realm), each under its own rules and waits.\n\nProposals: " + u(board.Count())
	return out
}
