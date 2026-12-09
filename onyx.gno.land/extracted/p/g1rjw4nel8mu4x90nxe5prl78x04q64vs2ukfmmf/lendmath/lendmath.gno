// Package lendmath is a small, dependency-free fixed-point toolkit for
// building money markets on gno.land.
//
// It contains everything a lending protocol needs that is pure math:
//
//   - 128-bit safe MulDiv / MulDivUp on int64 amounts
//   - a kinked ("jump rate") interest rate model
//   - compounding of borrow indexes over time
//   - share <-> asset conversions for supply pools
//   - USD valuation with oracle prices and token decimals
//   - health factor and liquidation seize calculations
//
// Conventions:
//
//   - Rates, factors and bonuses are expressed in basis points (BPS = 10_000 = 100%).
//   - Prices are USD per whole token, scaled by PriceScale (1e8), Chainlink style.
//   - USD values returned by ValueOf are scaled by PriceScale as well.
//   - Borrow indexes are scaled by IndexScale (1e12) and start at IndexScale.
//   - Health factors are scaled by HFScale (1e4): 10_000 == 1.00.
//
// The package keeps no state, so any realm can import it.
package lendmath

import (
	"errors"
	"math"
	"math/bits"
)

const (
	BPS            int64 = 10_000
	IndexScale     int64 = 1_000_000_000_000 // 1e12
	PriceScale     int64 = 100_000_000       // 1e8
	HFScale        int64 = 10_000            // 1.00 == 10_000
	SecondsPerYear int64 = 31_536_000
	// MaxRateBps bounds any annual rate a model may output (1000% APR).
	MaxRateBps int64 = 100_000
)

var (
	ErrNegative    = errors.New("lendmath: negative input")
	ErrDivByZero   = errors.New("lendmath: division by zero")
	ErrOverflow    = errors.New("lendmath: overflow")
	ErrInvalidRate = errors.New("lendmath: invalid rate model")
)

// MulDiv returns floor(a*b/c) computed with a 128-bit intermediate product.
// It panics on negative inputs, c == 0, or a result above MaxInt64.
func MulDiv(a, b, c int64) int64 {
	q, _ := mulDivRem(a, b, c)
	return q
}

// MulDivUp returns ceil(a*b/c). Same panics as MulDiv.
func MulDivUp(a, b, c int64) int64 {
	q, r := mulDivRem(a, b, c)
	if r > 0 {
		if q == math.MaxInt64 {
			panic(ErrOverflow)
		}
		q++
	}
	return q
}

func mulDivRem(a, b, c int64) (int64, uint64) {
	if a < 0 || b < 0 || c < 0 {
		panic(ErrNegative)
	}
	if c == 0 {
		panic(ErrDivByZero)
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic(ErrOverflow)
	}
	q, r := bits.Div64(hi, lo, uint64(c))
	if q > math.MaxInt64 {
		panic(ErrOverflow)
	}
	return int64(q), r
}

// Pow10 returns 10^n for 0 <= n <= 18.
func Pow10(n int) int64 {
	if n < 0 || n > 18 {
		panic("lendmath: decimals out of range")
	}
	v := int64(1)
	for i := 0; i < n; i++ {
		v *= 10
	}
	return v
}

// RateModel is a kinked interest rate model: the borrow rate grows by
// Slope1Bps up to the kink utilization, then by Slope2Bps above it.
// All fields are annual rates in basis points except KinkBps, which is a
// utilization in basis points.
type RateModel struct {
	BaseBps   int64
	Slope1Bps int64
	Slope2Bps int64
	KinkBps   int64
}

// Validate checks the model is well formed and bounded.
func (m RateModel) Validate() error {
	if m.BaseBps < 0 || m.Slope1Bps < 0 || m.Slope2Bps < 0 {
		return ErrInvalidRate
	}
	if m.KinkBps <= 0 || m.KinkBps >= BPS {
		return ErrInvalidRate
	}
	if m.BaseBps+m.Slope1Bps+m.Slope2Bps > MaxRateBps {
		return ErrInvalidRate
	}
	return nil
}

// Utilization returns borrows / (cash + borrows - reserves) in basis points,
// clamped to [0, BPS].
func Utilization(cash, borrows, reserves int64) int64 {
	if borrows <= 0 {
		return 0
	}
	total := cash + borrows - reserves
	if total <= 0 {
		return BPS
	}
	u := MulDiv(borrows, BPS, total)
	if u > BPS {
		return BPS
	}
	return u
}

// BorrowRateBps returns the annual borrow rate for a utilization (bps).
func (m RateModel) BorrowRateBps(utilBps int64) int64 {
	if utilBps <= m.KinkBps {
		return m.BaseBps + MulDiv(utilBps, m.Slope1Bps, m.KinkBps)
	}
	excess := utilBps - m.KinkBps
	return m.BaseBps + m.Slope1Bps + MulDiv(excess, m.Slope2Bps, BPS-m.KinkBps)
}

// SupplyRateBps returns the annual rate earned by suppliers:
// borrowRate * utilization * (1 - reserveFactor).
func (m RateModel) SupplyRateBps(utilBps, reserveFactorBps int64) int64 {
	br := m.BorrowRateBps(utilBps)
	gross := MulDiv(br, utilBps, BPS)
	return MulDiv(gross, BPS-reserveFactorBps, BPS)
}

// AccrueIndex compounds a borrow index by rateBps (annual) over dtSeconds
// using a linear per-period approximation, which is what most money markets
// do between interactions.
func AccrueIndex(index, rateBps, dtSeconds int64) int64 {
	if dtSeconds <= 0 || rateBps <= 0 {
		return index
	}
	growth := MulDiv(index, rateBps*dtSeconds, BPS*SecondsPerYear)
	return index + growth
}

// ScaleDown converts an amount into index units (rounding up, so a borrower
// never owes less than they took).
func ScaleDown(amount, index int64) int64 {
	return MulDivUp(amount, IndexScale, index)
}

// ScaleUp converts index units back into an amount (rounding up: debt).
func ScaleUp(scaled, index int64) int64 {
	return MulDivUp(scaled, index, IndexScale)
}

// SharesForDeposit returns the pool shares minted for depositing amount into
// a pool holding totalAssets backed by totalShares. A virtual share and a
// virtual asset make the first deposit 1:1 and blunt donation games.
func SharesForDeposit(amount, totalShares, totalAssets int64) int64 {
	return MulDiv(amount, totalShares+1, totalAssets+1)
}

// AssetsForShares returns the underlying amount redeemable for shares.
func AssetsForShares(shares, totalShares, totalAssets int64) int64 {
	return MulDiv(shares, totalAssets+1, totalShares+1)
}

// SharesForWithdraw returns the shares to burn to withdraw amount (rounded
// up, in the pool's favour).
func SharesForWithdraw(amount, totalShares, totalAssets int64) int64 {
	return MulDivUp(amount, totalShares+1, totalAssets+1)
}

// ValueOf returns the USD value (scaled by PriceScale) of amount base units
// of a token with the given decimals and price.
func ValueOf(amount, price int64, decimals int) int64 {
	if amount == 0 || price == 0 {
		return 0
	}
	return MulDiv(amount, price, Pow10(decimals))
}

// AmountForValue is the inverse of ValueOf (rounded down).
func AmountForValue(value, price int64, decimals int) int64 {
	if price == 0 {
		panic(ErrDivByZero)
	}
	return MulDiv(value, Pow10(decimals), price)
}

// HealthFactor returns (collateral adjusted by liquidation threshold) / debt,
// scaled by HFScale. With no debt it returns math.MaxInt64.
func HealthFactor(adjustedCollateralValue, debtValue int64) int64 {
	if debtValue <= 0 {
		return math.MaxInt64
	}
	return MulDiv(adjustedCollateralValue, HFScale, debtValue)
}

// Seize returns how much collateral (base units) a liquidator receives for
// repaying repayAmount of debt, including the liquidation bonus.
func Seize(repayAmount, debtPrice int64, debtDecimals int, collPrice int64, collDecimals int, bonusBps int64) int64 {
	repayValue := ValueOf(repayAmount, debtPrice, debtDecimals)
	withBonus := MulDiv(repayValue, BPS+bonusBps, BPS)
	return AmountForValue(withBonus, collPrice, collDecimals)
}

// RepayForSeize is the inverse of Seize: the debt a liquidator must repay to
// receive seizeAmount of collateral (rounded up).
func RepayForSeize(seizeAmount, collPrice int64, collDecimals int, debtPrice int64, debtDecimals int, bonusBps int64) int64 {
	seizeValue := ValueOf(seizeAmount, collPrice, collDecimals)
	base := MulDivUp(seizeValue, BPS, BPS+bonusBps)
	return MulDivUp(base, Pow10(debtDecimals), debtPrice)
}

// ApplyBps returns amount * bps / BPS.
func ApplyBps(amount, bps int64) int64 {
	return MulDiv(amount, bps, BPS)
}
