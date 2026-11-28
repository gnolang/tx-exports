package launcher

import (
	"math/overflow"
)

// Curve numbers, per token. All amounts are int64, same as GRC20.
const (
	totalSupply   = 1_000_000_000
	curveSupply   = 800_000_000
	poolReserve   = 200_000_000
	virtualWugnot = 30_000_000
	virtualTokens = 800_000_000
	graduationAt  = 85_000
	priceScale    = 1_000_000_000
	tokenDecimals = 6
)

// buyOut returns how many tokens a payment of pay WUGNOT buys, given the
// curve state. wugnotReserve and tokensSold are the real amounts so far,
// the virtual reserves sit on top of them.
func buyOut(wugnotReserve, tokensSold, pay int64) int64 {
	if pay <= 0 {
		return 0
	}
	left := virtualTokens - tokensSold
	if left <= 0 {
		return 0
	}
	w := virtualWugnot + wugnotReserve
	return overflow.Div64p(overflow.Mul64p(left, pay), w+pay)
}

// sellOut returns how much WUGNOT selling amount tokens pays back.
func sellOut(wugnotReserve, tokensSold, amount int64) int64 {
	if amount <= 0 {
		return 0
	}
	w := virtualWugnot + wugnotReserve
	left := virtualTokens - tokensSold
	return overflow.Div64p(overflow.Mul64p(w, amount), left+amount)
}

// curvePrice returns the current price in WUGNOT per token, scaled by
// priceScale, so the opening price reads 37500000, meaning 0.0000375.
func curvePrice(wugnotReserve, tokensSold int64) int64 {
	left := virtualTokens - tokensSold
	if left <= 0 {
		return 0
	}
	w := virtualWugnot + wugnotReserve
	return overflow.Div64p(overflow.Mul64p(w, priceScale), left)
}
