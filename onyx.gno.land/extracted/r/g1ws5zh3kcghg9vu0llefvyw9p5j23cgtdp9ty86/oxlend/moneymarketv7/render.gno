package moneymarketv7

import (
	"strconv"

	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/math"
)

// Render renders gnoweb UI pages for the moneymarket realm.
// Path is the URL path after the realm path (e.g. "/", "/deposit").
// Pages are Markdown (gnoweb renders Render() output as Markdown and
// strips raw HTML unless unsafe HTML is enabled, which blanks pure-HTML
// pages on the official explorer). Forms stay as raw HTML blocks: they
// render on unsafe-HTML gnowebs and degrade to plain text elsewhere.
func Render(path string) string {
	switch path {
	case "", "/":
		return renderOverview()
	case "/deposit":
		return renderDeposit()
	case "/borrow":
		return renderBorrow()
	case "/repay":
		return renderRepay()
	case "/withdraw":
		return renderWithdraw()
	case "/liquidate":
		return renderLiquidate()
	default:
		return renderNotFound(path)
	}
}

// renderOverview returns the market overview page.
func renderOverview() string {
	price, err := getPrice()
	priceStr := "unavailable"
	if err == nil && price > 0 {
		priceStr = strconv.FormatInt(price, 10)
	}

	totalCollateral := collateralState.TotalUnderlying
	totalShares := collateralState.TotalShares
	exchangeRate := collateralState.ExchangeRate

	return `# OxLend Money Market

Isolated lending protocol on Gno.land

## Market Parameters

- **Collateral Factor:** 70% (max LTV)
- **Liquidation Threshold:** 85%
- **Liquidation Incentive:** 5%
- **Close Factor:** 50%

## Market State

- **Total Collateral Deposited:** ` + formatInt(totalCollateral) + ` COLL
- **Total Shares Outstanding:** ` + formatInt(totalShares) + `
- **Exchange Rate:** ` + formatInt(exchangeRate) + ` (1 share = ` + formatInt(exchangeRate) + ` underlying)
- **Total Borrowed:** ` + formatInt(totalBorrow) + ` BORW
- **Collateral Price (in BORW):** ` + priceStr + `
- **Utilization:** ` + formatInt(utilizationBP()/BPDenom) + `%

## Actions

- [Deposit Collateral](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/deposit)
- [Borrow](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/borrow)
- [Repay](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/repay)
- [Withdraw](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/withdraw)
- [Liquidate](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/liquidate)

[Refresh](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)
`
}

// renderDeposit returns the deposit page.
func renderDeposit() string {
	return `# Deposit Collateral

Deposit COLL tokens to mint interest-bearing shares.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/deposit">
<label>Amount (COLL):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Deposit</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)

**Note:** You must first approve the moneymarket realm to spend your COLL tokens via the GRC20 Approve function.
`
}

// renderWithdraw returns the withdraw page.
func renderWithdraw() string {
	return `# Withdraw Collateral

Withdraw COLL tokens by burning interest-bearing shares.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/withdraw">
<label>Shares to burn:</label><br>
<input type="number" name="shares" step="any" required><br><br>
<button type="submit">Withdraw</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)
`
}

// renderBorrow returns the borrow page.
func renderBorrow() string {
	return `# Borrow

Borrow BORW tokens against your deposited collateral.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/borrow">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Borrow</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)
`
}

// renderRepay returns the repay page.
func renderRepay() string {
	return `# Repay

Repay your borrowed BORW tokens.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/repay">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Repay</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)

**Note:** You must first approve the moneymarket realm to spend your BORW tokens via the GRC20 Approve function.
`
}

// renderLiquidate returns the liquidate page.
func renderLiquidate() string {
	return `# Liquidate

Liquidate an under-collateralized position.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/liquidate">
<label>Borrower Address:</label><br>
<input type="text" name="borrower" required><br><br>
<button type="submit">Liquidate</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)
`
}

// renderNotFound returns a 404 page.
func renderNotFound(path string) string {
	return `# Not Found

Path "` + path + `" not found.

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv7$render/)
`
}

// utilizationBP returns the current utilization in basis points.
func utilizationBP() int64 {
	if collateralState.TotalUnderlying == 0 {
		return 0
	}
	return math.UtilizationBPS(totalBorrow, collateralState.TotalUnderlying)
}

// formatInt formats an int64 as a decimal string.
func formatInt(n int64) string {
	return strconv.FormatInt(n, 10)
}
