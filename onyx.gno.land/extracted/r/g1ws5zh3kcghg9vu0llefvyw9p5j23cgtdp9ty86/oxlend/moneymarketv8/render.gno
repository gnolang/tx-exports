package moneymarketv8

import (
	"strconv"
	"strings"

	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/math"
)

// NOTE (deploy copies): links below hardcode this realm's render base
// (".../oxlend/moneymarketv8$render"). When deploying a versioned copy
// (moneymarketvN), replace the "moneymarket$render" suffix with
// "moneymarketvN$render" in the copy, or every link/form points at the
// wrong realm. Verify with grep before broadcasting addpkg.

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
		// price is in priceScale units (1e6 = 1.0); render as a decimal.
		priceStr = formatFixed(price, 6)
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
- **Exchange Rate:** ` + formatFixed(exchangeRate, 9) + ` (1 share = ` + formatFixed(exchangeRate, 9) + ` underlying)
- **Total Borrowed:** ` + formatInt(totalBorrow) + ` BORW
- **Collateral Price (in BORW):** ` + priceStr + `
- **Utilization:** ` + formatInt(utilizationBP()/100) + `%

## Actions

- [Deposit Collateral](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/deposit)
- [Borrow](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/borrow)
- [Repay](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/repay)
- [Withdraw](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/withdraw)
- [Liquidate](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/liquidate)

[Refresh](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)
`
}

// renderDeposit returns the deposit page.
func renderDeposit() string {
	return `# Deposit Collateral

Deposit COLL tokens to mint interest-bearing shares.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/deposit">
<label>Amount (COLL):</label><br>
<input type="number" name="amount" step="1" min="1" inputmode="numeric" required><br><br>
<button type="submit">Deposit</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)

**Note:** You must first approve the moneymarket realm to spend your COLL tokens via the ApproveCollateral function.
`
}

// renderWithdraw returns the withdraw page.
func renderWithdraw() string {
	return `# Withdraw Collateral

Withdraw COLL tokens by burning interest-bearing shares.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/withdraw">
<label>Shares to burn:</label><br>
<input type="number" name="shares" step="1" min="1" inputmode="numeric" required><br><br>
<button type="submit">Withdraw</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)
`
}

// renderBorrow returns the borrow page.
func renderBorrow() string {
	return `# Borrow

Borrow BORW tokens against your deposited collateral.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/borrow">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="1" min="1" inputmode="numeric" required><br><br>
<button type="submit">Borrow</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)
`
}

// renderRepay returns the repay page.
func renderRepay() string {
	return `# Repay

Repay your borrowed BORW tokens.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/repay">
<label>Amount (BORW):</label><br>
<input type="number" name="amount" step="1" min="1" inputmode="numeric" required><br><br>
<button type="submit">Repay</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)

**Note:** You must first approve the moneymarket realm to spend your BORW tokens via the ApproveBorrow function.
`
}

// renderLiquidate returns the liquidate page.
func renderLiquidate() string {
	return `# Liquidate

Liquidate an under-collateralized position.

<form method="post" action="/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/liquidate">
<label>Borrower Address:</label><br>
<input type="text" name="borrower" required><br><br>
<button type="submit">Liquidate</button>
</form>

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)
`
}

// renderNotFound returns a 404 page.
func renderNotFound(path string) string {
	return `# Not Found

Path "` + sanitizePath(path) + `" not found.

[Back to overview](/r/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/moneymarketv8$render/)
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

// formatFixed formats a fixed-point int64 with the given number of
// decimal digits, trimming trailing zeros (keeping at least two
// fractional digits when decimals >= 2). E.g. formatFixed(1000000, 6)
// is "1.00" and formatFixed(1500000, 6) is "1.5".
func formatFixed(v int64, decimals int) string {
	if decimals <= 0 {
		return formatInt(v)
	}
	neg := v < 0
	if neg {
		v = -v
	}
	scale := int64(1)
	for i := 0; i < decimals; i++ {
		scale *= 10
	}
	whole := formatInt(v / scale)
	frac := strconv.FormatInt(v%scale, 10)
	for len(frac) < decimals {
		frac = "0" + frac
	}
	frac = strings.TrimRight(frac, "0")
	if frac == "" {
		if decimals >= 2 {
			frac = "00"
		} else {
			frac = "0"
		}
	}
	if neg {
		return "-" + whole + "." + frac
	}
	return whole + "." + frac
}

// sanitizePath allowlists a user-supplied render path for safe display:
// only [A-Za-z0-9/._-] survive, everything else becomes "?", capped at
// 128 bytes. Prevents reflected HTML/Markdown injection via crafted URLs.
func sanitizePath(path string) string {
	if len(path) > 128 {
		path = path[:128]
	}
	out := make([]byte, 0, len(path))
	for i := 0; i < len(path); i++ {
		c := path[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '/' || c == '.' || c == '_' || c == '-' {
			out = append(out, c)
		} else {
			out = append(out, '?')
		}
	}
	return string(out)
}
