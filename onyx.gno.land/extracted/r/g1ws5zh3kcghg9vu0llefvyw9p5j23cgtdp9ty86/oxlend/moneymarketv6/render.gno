package moneymarketv6

import (
	"strconv"

	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/math"
)

// Render renders gnoweb UI pages for the moneymarket realm.
// Path is the URL path after the realm path (e.g. "/", "/deposit").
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

	return `<!DOCTYPE html>
<html>
<head><title>OxLend Money Market</title></head>
<body>
<h1>OxLend Money Market</h1>
<p>Isolated lending protocol on Gno.land</p>

<h2>Market Parameters</h2>
<ul>
<li>Collateral Factor: <b>70%</b> (max LTV)</li>
<li>Liquidation Threshold: <b>85%</b></li>
<li>Liquidation Incentive: <b>5%</b></li>
<li>Close Factor: <b>50%</b></li>
</ul>

<h2>Market State</h2>
<ul>
<li>Total Collateral Deposited: <b>` + formatInt(totalCollateral) + `</b> COLL</li>
<li>Total Shares Outstanding: <b>` + formatInt(totalShares) + `</b></li>
<li>Exchange Rate: <b>` + formatInt(exchangeRate) + `</b> (1 share = ` + formatInt(exchangeRate) + ` underlying)</li>
<li>Total Borrowed: <b>` + formatInt(totalBorrow) + `</b> BORW</li>
<li>Collateral Price (in BORW): <b>` + priceStr + `</b></li>
<li>Utilization: <b>` + formatInt(utilizationBP()/BPDenom) + `%</b></li>
</ul>

<h2>Actions</h2>
<ul>
<li><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/deposit">Deposit Collateral</a></li>
<li><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/borrow">Borrow</a></li>
<li><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/repay">Repay</a></li>
<li><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/liquidate">Liquidate</a></li>
</ul>

<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Refresh</a></p>
</body>
</html>`
}

// renderDeposit returns the deposit page.
func renderDeposit() string {
	return `<!DOCTYPE html>
<html>
<head><title>Deposit - OxLend</title></head>
<body>
<h1>Deposit Collateral</h1>
<p>Deposit COLL tokens to mint interest-bearing shares.</p>
<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/deposit">
<label>Amount (COLL):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Deposit</button>
</form>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
<p><b>Note:</b> You must first approve the moneymarket realm to spend your COLL tokens via the GRC20 Approve function.</p>
</body>
</html>`
}

// renderWithdraw returns the withdraw page.
func renderWithdraw() string {
	return `<!DOCTYPE html>
<html>
<head><title>Withdraw - OxLend</title></head>
<body>
<h1>Withdraw Collateral</h1>
<p>Withdraw COLL tokens by burning interest-bearing shares.</p>
<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/withdraw">
<label>Shares to burn:</label><br>
<input type="number" name="shares" step="any" required><br><br>
<button type="submit">Withdraw</button>
</form>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
</body>
</html>`
}

// renderBorrow returns the borrow page.
func renderBorrow() string {
	return `<!DOCTYPE html>
<html>
<head><title>Borrow - OxLend</title></head>
<body>
<h1>Borrow</h1>
<p>Borrow BORW tokens against your deposited collateral.</p>
<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/borrow">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Borrow</button>
</form>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
</body>
</html>`
}

// renderRepay returns the repay page.
func renderRepay() string {
	return `<!DOCTYPE html>
<html>
<head><title>Repay - OxLend</title></head>
<body>
<h1>Repay</h1>
<p>Repay your borrowed BORW tokens.</p>
<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/repay">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="any" required><br><br>
<button type="submit">Repay</button>
</form>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
<p><b>Note:</b> You must first approve the moneymarket realm to spend your BORW tokens via the GRC20 Approve function.</p>
</body>
</html>`
}

// renderLiquidate returns the liquidate page.
func renderLiquidate() string {
	return `<!DOCTYPE html>
<html>
<head><title>Liquidate - OxLend</title></head>
<body>
<h1>Liquidate</h1>
<p>Liquidate an under-collateralized position.</p>
<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/liquidate">
<label>Borrower Address:</label><br>
<input type="text" name="borrower" required><br><br>
<button type="submit">Liquidate</button>
</form>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
</body>
</html>`
}

// renderNotFound returns a 404 page.
func renderNotFound(path string) string {
	return `<!DOCTYPE html>
<html>
<head><title>Not Found - OxLend</title></head>
<body>
<h1>Not Found</h1>
<p>Path ` + path + ` not found.</p>
<p><a href="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv6$render/">Back to overview</a></p>
</body>
</html>`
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
