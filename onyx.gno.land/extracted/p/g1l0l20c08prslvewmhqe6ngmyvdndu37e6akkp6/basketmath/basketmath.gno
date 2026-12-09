// Package basketmath implements the exact pro-rata arithmetic of the
// MaxxBaskets vault realms: oracle-free, in-kind index baskets of GRC20
// tokens.
//
// All amounts are raw integer units (int64, the same width the grc20
// ledgers use). The package is pure: no state, no realm calls, no panics.
// Every failure is reported as an error; realms turn those errors into
// clear panic messages at their boundary.
//
// Rounding policy: deposits round up (ceil) and redemptions round down
// (floor), so rounding always favours the vault. Depositing and then
// redeeming the same shares can never return more of any token than was
// paid in; the rounding dust stays in the vault for the remaining
// shareholders.
package basketmath

import (
	"errors"

	"math/bits"
)

// maxInt64 is the largest value an amount may take.
const maxInt64 = int64(9223372036854775807)

// pow10s[i] is 10^i; 10^18 is the largest power of ten that fits an int64.
var pow10s = []int64{
	1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000,
	100_000_000, 1_000_000_000, 10_000_000_000, 100_000_000_000,
	1_000_000_000_000, 10_000_000_000_000, 100_000_000_000_000,
	1_000_000_000_000_000, 10_000_000_000_000_000,
	100_000_000_000_000_000, 1_000_000_000_000_000_000,
}

// Errors reported by this package.
var (
	ErrNegativeInput      = errors.New("basketmath: negative input")
	ErrZeroDenominator    = errors.New("basketmath: zero denominator")
	ErrOverflow           = errors.New("basketmath: result does not fit in int64")
	ErrInvalidSupply      = errors.New("basketmath: supply must be positive")
	ErrInvalidShares      = errors.New("basketmath: shares must be positive")
	ErrSharesExceedSupply = errors.New("basketmath: shares exceed total supply")
	ErrNoConstituents     = errors.New("basketmath: no constituents")
	ErrZeroTokenAmount    = errors.New("basketmath: zero token amount for a constituent")
	ErrInvalidMinSupply   = errors.New("basketmath: negative minimum supply")
	ErrNegativeRemaining  = errors.New("basketmath: negative remaining supply")
	ErrBelowMinSupply     = errors.New("basketmath: remaining supply below minimum")
	ErrInvalidBps         = errors.New("basketmath: bps must be within 0..10000")
	ErrLengthMismatch     = errors.New("basketmath: parallel slices must have the same length")
	ErrInvalidHoldings    = errors.New("basketmath: holdings must be positive")
)

// MulDivFloor returns floor(a*b/c). The product a*b is computed exactly in
// 128 bits, so a*b may overflow int64 as long as the final quotient fits.
// Negative inputs, zero or negative denominators, and quotients that do not
// fit int64 are rejected.
func MulDivFloor(a, b, c int64) (int64, error) {
	q, _, err := mulDiv(a, b, c)
	if err != nil {
		return 0, err
	}
	return q, nil
}

// MulDivCeil returns ceil(a*b/c), computed on the same exact 128-bit
// intermediate product and with the same rejections as MulDivFloor.
func MulDivCeil(a, b, c int64) (int64, error) {
	q, r, err := mulDiv(a, b, c)
	if err != nil {
		return 0, err
	}
	if r > 0 {
		if q == maxInt64 {
			return 0, ErrOverflow
		}
		q++
	}
	return q, nil
}

// mulDiv divides the exact 128-bit product a*b by c and returns the
// quotient and the remainder, both non-negative. Precondition, enforced by
// the caller-visible checks below: a, b >= 0 and c > 0.
//
// bits.Div64 requires hi < c; when hi >= c the true quotient is at least
// 2^64, which cannot fit int64, so it is rejected as an overflow instead.
func mulDiv(a, b, c int64) (int64, int64, error) {
	if a < 0 || b < 0 {
		return 0, 0, ErrNegativeInput
	}
	if c <= 0 {
		return 0, 0, ErrZeroDenominator
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	uc := uint64(c)
	if hi >= uc {
		// (hi*2^64 + lo)/c >= 2^64 > maxInt64 for any positive c.
		return 0, 0, ErrOverflow
	}
	q, r := bits.Div64(hi, lo, uc)
	if q > uint64(maxInt64) {
		return 0, 0, ErrOverflow
	}
	return int64(q), int64(r), nil
}

// DepositAmounts returns the token amounts to pull from a depositor who
// asks for `shares` new share units against a basket whose tracked
// holdings are `holdings` and whose current share supply is `supply`:
// for every constituent, ceil(shares * holding / supply).
//
// Rounding up means the depositor always pays at least the exact pro-rata
// price; the excess stays in the vault. Errors if supply is not positive,
// shares is not positive, holdings is empty, or any constituent would be
// pulled in a zero amount (a broken basket: deposits must move every
// token).
func DepositAmounts(shares, supply int64, holdings []int64) ([]int64, error) {
	if supply <= 0 {
		return nil, ErrInvalidSupply
	}
	if shares <= 0 {
		return nil, ErrInvalidShares
	}
	if len(holdings) == 0 {
		return nil, ErrNoConstituents
	}
	amounts := make([]int64, len(holdings))
	for i, h := range holdings {
		amt, err := MulDivCeil(shares, h, supply)
		if err != nil {
			return nil, err
		}
		if amt == 0 {
			return nil, ErrZeroTokenAmount
		}
		amounts[i] = amt
	}
	return amounts, nil
}

// RedeemAmounts returns the token amounts to pay out to a redeemer who
// burns `shares` share units against a basket whose tracked holdings are
// `holdings` and whose current share supply is `supply`: for every
// constituent, floor(shares * holding / supply).
//
// Rounding down means the redeemer never receives more than the exact
// pro-rata share; the remainder stays in the vault. Errors if supply is
// not positive, shares is not positive, shares exceeds the total supply,
// holdings is empty, or any constituent would be paid out in a zero
// amount (the redemption must move every token or be rejected, so dust
// cannot strand one token inside a fully-redeemed basket).
func RedeemAmounts(shares, supply int64, holdings []int64) ([]int64, error) {
	if supply <= 0 {
		return nil, ErrInvalidSupply
	}
	if shares <= 0 {
		return nil, ErrInvalidShares
	}
	if shares > supply {
		return nil, ErrSharesExceedSupply
	}
	if len(holdings) == 0 {
		return nil, ErrNoConstituents
	}
	amounts := make([]int64, len(holdings))
	for i, h := range holdings {
		amt, err := MulDivFloor(shares, h, supply)
		if err != nil {
			return nil, err
		}
		if amt == 0 {
			return nil, ErrZeroTokenAmount
		}
		amounts[i] = amt
	}
	return amounts, nil
}

// MulDivBps returns floor(amount*bps/10000), the standard basis-point
// split. bps is validated to 0..10000 (100% allowed here; the calling
// realm applies its own, tighter policy). Like every split in this
// package it rounds down, so a fee never takes more than its exact
// share.
func MulDivBps(amount, bps int64) (int64, error) {
	if bps < 0 || bps > 10_000 {
		return 0, ErrInvalidBps
	}
	return MulDivFloor(amount, bps, 10_000)
}

// MaxDepositShares returns the largest raw share amount whose deposit
// pulls still fit the given per-constituent balances:
// min over constituents of floor(balance_i * supply / holdings_i).
//
// The bound is exact, not a rounded estimate: a deposit of N raw shares
// pulls ceil(N * holdings_i / supply) per constituent, and ceil(N*h/s)
// <= balance holds exactly when N <= balance*s/h — so no deposit of
// the returned size can ever fail on a balance. For a basket that has
// not taken its first deposit yet, pass the units table as holdings
// and 10^shareDecimals as supply: the first deposit of N raw shares
// pulls ceil(N*units/10^decimals), which is the same bound.
//
// Errors if supply is not positive, the slices are empty or of
// different lengths, any holding is not positive, or any balance is
// negative. A result of 0 (nothing to deposit) is not an error; the
// caller decides whether to reject it.
func MaxDepositShares(balances, holdings []int64, supply int64) (int64, error) {
	if supply <= 0 {
		return 0, ErrInvalidSupply
	}
	if len(balances) == 0 || len(holdings) == 0 {
		return 0, ErrNoConstituents
	}
	if len(balances) != len(holdings) {
		return 0, ErrLengthMismatch
	}
	n := maxInt64
	for i, h := range holdings {
		if h <= 0 {
			return 0, ErrInvalidHoldings
		}
		if balances[i] < 0 {
			return 0, ErrNegativeInput
		}
		bound, err := MulDivFloor(balances[i], supply, h)
		if err != nil {
			return 0, err
		}
		if bound < n {
			n = bound
		}
	}
	return n, nil
}

// CheckMinSupply guards the share supply of a basket after a redemption:
// the remaining supply is acceptable only if it is zero (the basket is
// fully redeemed and can be recreated cleanly) or at least minSupply raw
// share units. A supply strictly between zero and minSupply is rejected:
// it makes the next pro-rata deposit rounding heavy enough to hurt the
// last shareholders, so the redemption that would create it is refused.
func CheckMinSupply(remainingSupply, minSupply int64) error {
	if minSupply < 0 {
		return ErrInvalidMinSupply
	}
	if remainingSupply < 0 {
		return ErrNegativeRemaining
	}
	if remainingSupply != 0 && remainingSupply < minSupply {
		return ErrBelowMinSupply
	}
	return nil
}

// HoldingsPerWholeShare returns, for display only, how many raw units of
// each constituent one whole share (10^shareDecimals raw share units) is
// worth: floor(10^shareDecimals * holding / supply) per constituent.
//
// It is a view helper and must never panic, so invalid inputs (supply not
// positive, shareDecimals outside 0..18, a constituent whose display value
// would overflow) return nil instead of an error.
func HoldingsPerWholeShare(supply int64, holdings []int64, shareDecimals int) []int64 {
	if supply <= 0 || shareDecimals < 0 || shareDecimals >= len(pow10s) {
		return nil
	}
	whole := pow10s[shareDecimals]
	out := make([]int64, len(holdings))
	for i, h := range holdings {
		v, err := MulDivFloor(whole, h, supply)
		if err != nil {
			return nil
		}
		out[i] = v
	}
	return out
}
