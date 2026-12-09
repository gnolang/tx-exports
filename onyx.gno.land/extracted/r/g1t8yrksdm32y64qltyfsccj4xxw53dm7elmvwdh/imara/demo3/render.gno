package demo3

import (
	"strconv"
	"strings"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/mathx/v1"
	"gno.land/p/moul/txlink/v0"
)

func u(n uint64) string         { return strconv.FormatUint(n, 10) }
func action(name string) string { return "[" + name + "](" + txlink.Call(name) + ")" }

func ratioText(coll, debt, price uint64) string {
	ratio, ok := mathx.ICRBps(coll, debt, price)
	if !ok {
		return "— (ratio outside display range)"
	}
	return u(ratio)
}

func Render(path string) string {
	path = strings.TrimPrefix(path, ":")
	path = strings.TrimPrefix(path, "/")
	out := "# Imara\n\nTestnet only. Unaudited.\n\n"
	if InstanceKind == "demo" {
		out += "**DEMO — deployer-set price; not a market oracle.**\n\n"
	}
	price, ok, source := OraclePrice()
	if !ok {
		out += "**Frozen: price unavailable** — " + source + ".\n\n"
	}
	switch {
	case strings.HasPrefix(path, "trove/"):
		who := address(strings.TrimPrefix(path, "trove/"))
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
	case path == "params":
		out += "MCR bps: " + u(MCRBps) + "; borrow fee bps: " + u(BorrowFeeBps) + "; redemption fee bps: " + u(RedemptionFeeBps) + "; liquidation bonus bps: " + u(LiquidatorBonusBps) + "; reserve micro-IMD: " + u(LiquidationReserve) + "; minimum net debt (micro-IMD): " + u(MinNetDebt) + ".\n\nRedemption limit: 20; batch liquidation limit: 10; quorum: 3; demo freshness: 900 blocks. Oracle price range (8 decimals): " + u(OracleMinPrice) + " to " + u(OracleMaxPrice) + "; savings virtual offset: " + u(SavingsVirtualOffset) + ".\n\nUnallocatedRedemptionFees (ugnot): " + u(UnallocatedRedemptionFees()) + ". Future SP depositors cannot claim past unallocated fees.\n\nLiquidation uses available SP deposits, then redistributes remaining debt and collateral to surviving stakes. A final trove still requires full SP coverage. Liquidator receives the existing 0.5 IMD reserve and 0.5% GNOT bonus. Live oracle has no admin setter."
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
		out += "SP deposits (micro-IMD): " + u(spTotal) + "; [Stability Pool](:sp).\n\n[Savings](:savings) assets (micro-IMD): " + u(BalanceOf(savingsAddress)) + "; realised annualised rate since launch: " + savingsRateText() + ".\n\n" + action("OpenTrove") + " · " + action("Redeem") + " · " + action("Transfer") + " · " + action("Approve") + " · " + action("TransferFrom") + " · [Troves](:troves) · [Parameters](:params)"
	}
	if InstanceKind == "demo" {
		out += "\n\n" + action("SetDemoPrice")
	}
	return out
}
