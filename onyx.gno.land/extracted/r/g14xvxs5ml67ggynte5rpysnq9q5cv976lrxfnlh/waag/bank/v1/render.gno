package bank

// Render for the bank. Same rule as the oracle's and the demo vault's: a
// free read-only query that must NEVER panic - a page that fails to load
// looks like a dead bank even when the money is fine.
//
// The formatting helpers follow the demo realm's (integer-only, ledger O7:
// no floats anywhere). Public text keeps the house style: plain sentences,
// facts, no decoration.

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/feedmath/v0"
	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"
)

// Render builds the bank's public page.
func Render(path string) string {
	switch path {
	case "", "/":
		return renderDashboard()
	case "help":
		return renderHelp()
	default:
		return "unknown path: " + path + "\n\ntry:\n  (nothing)  bank dashboard\n  help       how to use the bank\n"
	}
}

// safeFeedProbe is the dashboard's ONLY contact with the oracle, built
// exclusively from calls that cannot panic. Two rehearsal runs proved both
// failure modes the hard way: plain recover() cannot catch a cross-realm
// panic (run 3: an unregistered asset killed the page with "oracle:
// unknown asset"), and revive() is TEST-MODE ONLY (run 4: "revive() not
// enabled" on a real chain). Receipt for both:
// gfeed-runs/m7_bank_gnodev_rehearsal.log. So the probe checks first and
// calls second, using only panic-free reads: assetRegistered() probes via
// oracle.Render (contractually panic-free, text immutable), then the
// feedAnswering() gate - the pattern the demo vault proved live on Onyx -
// makes the final GetPrice safe by its documented sufficiency proof.
func safeFeedProbe() (answering bool, status string, price int64, priceAt int64) {
	if !assetRegistered() {
		return false, "oracle has no feed for " + Asset, 0, 0
	}
	if !feedAnswering() {
		return false, feedStatusText(), 0, 0
	}
	p, h := oracle.GetPrice(Asset)
	return true, "ANSWERING", int64(p), h
}

func renderDashboard() string {
	height := runtime.ChainHeight()
	answering, status, price, priceAt := safeFeedProbe()
	utilPPM, aprPPM, ratePPB := CurrentRates()

	var b strings.Builder
	b.WriteString("# The Waag - bank (WUSD money market)\n\n")
	b.WriteString("chain height: " + strconv.FormatInt(height, 10) + "\n")
	b.WriteString("collateral:   " + Asset + " (real GNOT, held at " + poolAddr.String() + ")\n")
	b.WriteString("debt + savings: WUSD, the bank's own testnet dollar\n")
	b.WriteString("oracle:       " + OraclePath + "\n")

	b.WriteString("\n## Feed\n\n")
	if answering {
		b.WriteString("status: ANSWERING at " + formatUSD(price) +
			" per GNOT (published at height " + strconv.FormatInt(priceAt, 10) +
			", " + strconv.FormatInt(feedmath.BlockAge(priceAt, height), 10) +
			" blocks ago)\n")
	} else {
		b.WriteString("*** FEED FROZEN *** " + status + "\n")
		b.WriteString("Borrow, RemoveCollateral and Liquidate refuse while frozen.\n")
		b.WriteString("Repay, Withdraw, Deposit, AddCollateral and Faucet stay open.\n")
	}

	b.WriteString("\n## Pool\n\n")
	b.WriteString("savings supplied: " + formatWUSD(totalSupplied) + "\n")
	b.WriteString("borrowed out:     " + formatWUSD(totalBorrowed) + "\n")
	b.WriteString("protocol reserve: " + formatWUSD(reserveMicro) + "\n")
	b.WriteString("liquidity (cash): " + formatWUSD(poolCash()) + "\n")
	b.WriteString("GNOT collateral:  " + formatGNOT(totalCollateralUgnot) + "\n")
	b.WriteString("savers: " + strconv.Itoa(saverShares.Size()) +
		"   borrowers: " + strconv.Itoa(vaults.Size()) + "\n")
	b.WriteString("utilization: " + formatPPM(utilPPM) +
		"   borrow APR now: " + formatPPM(aprPPM) +
		"   rate/block: " + strconv.FormatInt(ratePPB, 10) + " ppb\n")
	b.WriteString("WUSD in existence: " + formatWUSD(Token.TotalSupply()) +
		" (unbounded testnet money, minted by the open faucet)\n")
	b.WriteString("protocol seed: " + formatWUSD(SeedMicroWUSD) +
		" deposited at deploy, locked forever, redeemable by nobody (not even the admin)\n")
	b.WriteString("Rates are demo parameters, not a promise of returns.\n")

	b.WriteString("\n## Borrowers\n\n")
	hasRows := false
	vaults.Iterate("", "", func(key string, value any) bool {
		v, ok := value.(*vault)
		if !ok || (v.collateralUgnot == 0 && v.borrowShares == 0) {
			return false // keep going; skip empty/malformed rows
		}
		hasRows = true
		debt := debtOf(address(key))
		hfText, state := "n/a", "FROZEN"
		if debt == 0 {
			hfText, state = "no debt", "OK"
		} else if answering {
			hf := lendmath.HealthFactor100(v.collateralUgnot, price, debt)
			hfText = formatHF(hf)
			if lendmath.IsLiquidatable(v.collateralUgnot, price, debt) {
				state = "LIQUIDATABLE"
			} else {
				state = "OK"
			}
		}
		b.WriteString("| " + key +
			" | " + formatGNOT(v.collateralUgnot) +
			" | " + formatWUSD(debt) +
			" | " + hfText +
			" | " + state + " |\n")
		return false
	})
	if hasRows {
		b.WriteString("\nhealth factor is collateral value x 75% / debt; below 1.00 anyone may liquidate.\n")
		b.WriteString("frozen rows keep their numbers as evidence; nothing is hidden or guessed while the feed is down.\n")
	} else {
		b.WriteString("(no open vaults)\n")
	}

	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# The Waag - bank help\n\n")
	b.WriteString("WUSD is the bank's own testnet dollar (6 decimals, micro-units in every call).\n")
	b.WriteString("The supply is unbounded play money: the faucet exists so anyone can save, borrow and repay interest.\n")
	b.WriteString("GNOT collateral is real testnet GNOT (faucet it from the Onyx faucet).\n\n")
	b.WriteString("## Functions (amounts are micro-units: 1 WUSD = 1000000, 1 GNOT = 1000000 ugnot)\n\n")
	b.WriteString("- Faucet(amountMicroWUSD): mint up to 1000 WUSD of test dollars to yourself\n")
	b.WriteString("- Deposit(amountMicroWUSD): save WUSD, receive pool shares; interest raises the share price\n")
	b.WriteString("- Withdraw(shares): redeem shares for WUSD; open even while the feed is frozen\n")
	b.WriteString("- AddCollateral(): send ugnot with the call (-send) to lock it as collateral\n")
	b.WriteString("- Borrow(amountMicroWUSD): borrow up to 70% of your collateral's USD value\n")
	b.WriteString("- Repay(amountMicroWUSD): pay back debt; never takes more than you owe\n")
	b.WriteString("- RemoveCollateral(amountUgnot): unlock GNOT, staying within the 70% limit\n")
	b.WriteString("- Liquidate(borrower, repayMicroWUSD): repay up to 50% of an underwater debt, seize collateral plus a 10% bonus\n")
	b.WriteString("- Transfer(to, amount), BalanceOf(addr), TotalSupply(): the WUSD token surface\n\n")
	b.WriteString("## Rules\n\n")
	b.WriteString("- Borrow, RemoveCollateral and Liquidate refuse while the oracle feed is frozen. Repay, Withdraw, Deposit, AddCollateral and Faucet stay open.\n")
	b.WriteString("- Liquidation trigger: debt above 75% of collateral value (health factor below 1.00). Bonus 10%. Close factor 50% per call.\n")
	b.WriteString("- The 1000 WUSD protocol seed is locked forever by code; nobody can withdraw it.\n")
	b.WriteString("- Interest: borrow APR 10% at 0% utilization to 100% at full utilization, per block; savers receive 90%, the protocol reserve 10%.\n")
	b.WriteString("- All of these are demo parameters, not a promise of returns. They are v1 constants; changing one means a new realm version.\n\n")
	b.WriteString("Motto: we freeze before we lie.\n")
	return b.String()
}

// ---- formatting (integer-only) ---------------------------------------------------

// formatUSD renders a micro-USD price as $X.XXXXXX.
func formatUSD(microUSD int64) string {
	return "$" + strconv.FormatInt(microUSD/1000000, 10) + "." +
		pad6(microUSD%1000000)
}

// formatWUSD renders micro-WUSD as X.XXXXXX WUSD.
func formatWUSD(micro int64) string {
	return strconv.FormatInt(micro/1000000, 10) + "." + pad6(micro%1000000) + " WUSD"
}

// formatGNOT renders ugnot as X.XXXXXX GNOT.
func formatGNOT(ugnot int64) string {
	return strconv.FormatInt(ugnot/1000000, 10) + "." + pad6(ugnot%1000000) + " GNOT"
}

// formatPPM renders parts-per-million as a percentage with two decimals.
func formatPPM(ppm int64) string {
	return strconv.FormatInt(ppm/10000, 10) + "." +
		pad2((ppm%10000)/100) + "%"
}

// formatHF renders a health factor x100 as X.XX.
func formatHF(hf100 int64) string {
	return strconv.FormatInt(hf100/100, 10) + "." + pad2(hf100%100)
}

func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func pad2(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 2 {
		s = "0" + s
	}
	return s
}
