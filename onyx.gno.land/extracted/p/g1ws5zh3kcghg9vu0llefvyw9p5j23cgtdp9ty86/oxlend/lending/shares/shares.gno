package shares

import (
	"errors"

	"gno.land/p/nt/avl/v0"
	lendmath "gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/math"
)

const (
	// Ray is fixed-point precision for the exchange rate (1e9 = 1.0).
	// 9 decimal places is sufficient for an interest-bearing exchange rate.
	Ray int64 = 1_000_000_000
)

// ShareLedger tracks interest-bearing share balances per address.
// Shares represent a depositor's proportional claim on the underlying collateral.
// The exchange rate (underlying per share) grows as supply interest accrues,
// so existing shares become worth more underlying over time.
type ShareLedger struct {
	balances   avl.Tree // address.String() -> int64 (share balance)
	totalShares int64
}

// MarketState holds the aggregate state of a lending market's supply side.
type MarketState struct {
	// ExchangeRate is the number of underlying units per share, in Ray.
	// Starts at Ray (1:1) and grows as interest accrues.
	ExchangeRate int64
	// TotalShares is the total number of shares outstanding.
	TotalShares int64
	// TotalUnderlying is the total underlying collateral deposited.
	TotalUnderlying int64
}

// NewMarketState creates a MarketState with the exchange rate initialized to Ray (1:1).
func NewMarketState() MarketState {
	return MarketState{ExchangeRate: Ray}
}

// BalanceOf returns the share balance of addr.
func (led *ShareLedger) BalanceOf(addr address) int64 {
	raw := led.balances.Get(addr.String())
	if raw == nil {
		return 0
	}
	return raw.(int64)
}

// setBalance sets the share balance of addr, removing the entry if zero.
func (led *ShareLedger) setBalance(addr address, shares int64) {
	if shares == 0 {
		led.balances.Remove(addr.String())
	} else {
		led.balances.Set(addr.String(), shares)
	}
}

// TotalShares returns the total shares outstanding.
func (led *ShareLedger) TotalShares() int64 {
	return led.totalShares
}

// MintShares mints shares to addr in exchange for an underlying deposit.
// Returns the number of shares minted, or an error if the deposit is too small.
//
// Computation: shares = underlying * Ray / exchangeRate
// Uses safe chunked multiplication to avoid int64 overflow.
func MintShares(led *ShareLedger, state *MarketState, addr address, underlying int64) (int64, error) {
	if underlying <= 0 {
		return 0, errors.New("underlying must be positive")
	}
	if state.ExchangeRate <= 0 {
		return 0, errors.New("exchange rate must be positive")
	}
	// shares = underlying * Ray / exchangeRate (safe mulDiv)
	q := underlying / state.ExchangeRate
	r := underlying % state.ExchangeRate
	shares := q*Ray + r*Ray/state.ExchangeRate
	if shares <= 0 {
		return 0, errors.New("deposit too small to mint shares")
	}
	current := led.BalanceOf(addr)
	newShares := current + shares
	led.setBalance(addr, newShares)
	led.totalShares += shares
	state.TotalShares += shares
	state.TotalUnderlying += underlying
	return shares, nil
}

// RedeemShares burns shares from addr and returns the underlying amount.
// Returns the underlying amount withdrawn, or an error if shares are insufficient.
//
// Computation: underlying = shares * exchangeRate / Ray
// Uses safe chunked multiplication to avoid int64 overflow.
func RedeemShares(led *ShareLedger, state *MarketState, addr address, shares int64) (int64, error) {
	if shares <= 0 {
		return 0, errors.New("shares must be positive")
	}
	current := led.BalanceOf(addr)
	if current < shares {
		return 0, errors.New("insufficient shares")
	}
	// underlying = shares * exchangeRate / Ray (safe mulDiv)
	q := shares / Ray
	r := shares % Ray
	underlying := q*state.ExchangeRate + r*state.ExchangeRate/Ray
	if underlying <= 0 {
		return 0, errors.New("shares too small to redeem")
	}
	newShares := current - shares
	led.setBalance(addr, newShares)
	led.totalShares -= shares
	state.TotalShares -= shares
	state.TotalUnderlying -= underlying
	return underlying, nil
}

// AccrueInterest updates the exchange rate based on supply interest accrued
// over the given number of blocks. rateNano is the per-block supply rate
// in NanoRay units.
func AccrueInterest(state *MarketState, rateNano int64, blocks int64) {
	if rateNano == 0 || blocks == 0 {
		return
	}
	interest := lendmath.InterestAccrued(state.ExchangeRate, rateNano, blocks)
	state.ExchangeRate += interest
}

// UnderlyingForShares converts a share count to underlying units at the given
// exchange rate.
func UnderlyingForShares(shares int64, exchangeRate int64) int64 {
	if exchangeRate <= 0 {
		return 0
	}
	// underlying = shares * exchangeRate / Ray (safe mulDiv)
	q := shares / Ray
	r := shares % Ray
	return q*exchangeRate + r*exchangeRate/Ray
}

// SharesForUnderlying converts an underlying amount to shares at the given
// exchange rate.
func SharesForUnderlying(underlying int64, exchangeRate int64) int64 {
	if exchangeRate <= 0 {
		return 0
	}
	q := underlying / exchangeRate
	r := underlying % exchangeRate
	return q*Ray + r*Ray/exchangeRate
}
