package bank

// Render is a free read-only query and must never panic, even in a partial
// state. It shows stored numbers only; the health factor appears once the
// price-dependent entry points exist.

import (
	"strconv"
	"strings"

	"chain/runtime"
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

func renderDashboard() string {
	height := runtime.ChainHeight()

	var b strings.Builder
	b.WriteString("# weighhouse bank v2\n\n")
	b.WriteString("chain height: " + strconv.FormatInt(height, 10) + "\n")
	b.WriteString("collateral:   GNOT, held at " + poolAddr.String() + "\n")
	b.WriteString("oracle:       " + OraclePath + "\n")
	b.WriteString("pause key:    " + admin.String() + "\n")
	b.WriteString("parameters:   fixed at deploy; no setter\n")
	if pausedFlag {
		b.WriteString("status:       PAUSED (new risk stopped; repay and savings stay open)\n")
	} else {
		b.WriteString("status:       OPEN\n")
	}

	b.WriteString("\n## Totals\n\n")
	b.WriteString("total debt:        " + formatWUSD(totalDebtMicroWUSD) + "\n")
	b.WriteString("pool WUSD:         " + formatWUSD(poolWusdMicro) + "\n")
	b.WriteString("savings shares:    " + strconv.FormatInt(totalShares, 10) + "\n")
	b.WriteString("reserve WUSD:      " + formatWUSD(reserveWusdMicro) + "\n")
	b.WriteString("reserve GNOT:      " + formatGNOT(reserveGnotUgnot) + "\n")
	b.WriteString("bad debt:          " + formatWUSD(badDebtMicroWUSD) + "\n")
	b.WriteString("collateral held:   " + formatGNOT(totalCollateralUgnot) + "\n")
	b.WriteString("WUSD in existence: " + formatWUSD(Token.TotalSupply()) + "\n")

	b.WriteString("\n## Positions\n\n")
	hasRows := false
	positions.Iterate("", "", func(key string, value any) bool {
		p, ok := value.(*position)
		if !ok || (p.collateralUgnot == 0 && p.debt() == 0) {
			return false
		}
		hasRows = true
		b.WriteString("| " + key +
			" | " + formatGNOT(p.collateralUgnot) +
			" | " + formatWUSD(p.debt()) + " |\n")
		return false
	})
	if !hasRows {
		b.WriteString("(no open positions)\n")
	}

	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# weighhouse bank v2 help\n\n")
	b.WriteString("WUSD is a dollar-denominated asset minted only against GNOT collateral.\n")
	b.WriteString("The minimum collateral ratio is 200 percent. The liquidation threshold is 160 percent.\n")
	b.WriteString("A mint pays a one-time 1 percent fee, added to the debt; there is no annual interest.\n")
	b.WriteString("The liquidation penalty is 10 percent, the close factor is 50 percent of the debt per call.\n")
	b.WriteString("Caps: 5,000 WUSD total debt and 1,000 WUSD per position.\n")
	b.WriteString("All parameters are fixed at deploy. One pause key can stop new risk only.\n")

	b.WriteString("\n## Rules\n\n")
	b.WriteString("Mint, remove collateral, liquidation and repay-in-GNOT need a fresh oracle price.\n")
	b.WriteString("WUSD repay, add collateral, deposit savings and withdraw savings never need a price.\n")
	b.WriteString("A frozen feed blocks new risk; it does not block an exit with WUSD.\n")
	b.WriteString("WUSD is not a claim on a bank account and carries no redemption promise.\n")

	return b.String()
}

func formatWUSD(micro int64) string {
	return strconv.FormatInt(micro/1000000, 10) + "." + pad6(micro%1000000) + " WUSD"
}

func formatGNOT(ugnot int64) string {
	return strconv.FormatInt(ugnot/1000000, 10) + "." + pad6(ugnot%1000000) + " GNOT"
}

func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}
