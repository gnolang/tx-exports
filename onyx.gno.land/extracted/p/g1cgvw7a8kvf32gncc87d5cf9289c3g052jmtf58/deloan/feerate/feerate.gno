// Package feerate is Deloan's borrow fee rate model: a kinked utilization curve.
//
//	u <= kink: rate = base + u * slope1
//	u >  kink: rate = base + kink * slope1 + (u - kink) * slope2
//
// Rates are annual and WAD-scaled (0.05e18 = 5% APR) at configuration time;
// BorrowRate returns the per-second rate the market accrues with. The model is
// a pure value: a market stores one and changing it means storing a new one.
package feerate

import (
	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/wmath"
)

// MaxAnnualRate caps the curve at 1000% APR. Beyond that the three-term
// Taylor accrual in wmath loses accuracy over multi-day gaps, and no sane
// parameter set needs it.
const MaxAnnualRate uint64 = 10 * wmath.WAD

// Kinked is a two-slope utilization curve. All fields are annual WAD values
// except Kink, which is a WAD utilization (0.8e18 = 80%).
type Kinked struct {
	Base   uint64
	Slope1 uint64
	Slope2 uint64
	Kink   uint64
}

// Validate rejects curves that are malformed or can exceed MaxAnnualRate.
func (k Kinked) Validate() error {
	if k.Kink == 0 || k.Kink >= wmath.WAD {
		return errKink
	}
	top := wmath.Add(wmath.U(k.Base), wmath.WMulDown(wmath.U(k.Kink), wmath.U(k.Slope1)))
	top = wmath.Add(top, wmath.WMulDown(wmath.U(wmath.WAD-k.Kink), wmath.U(k.Slope2)))
	if top.GtUint64(MaxAnnualRate) {
		return errTooHigh
	}
	return nil
}

// Utilization returns borrowed / supplied as WAD, capped at 1.0. An empty
// market has zero utilization.
func Utilization(supplied, borrowed *u256.Uint) *u256.Uint {
	if supplied.IsZero() {
		return wmath.U(0)
	}
	return wmath.Min(wmath.WDivDown(borrowed, supplied), wmath.Wad())
}

// AnnualBorrowRate returns the annual WAD borrow rate at utilization u.
func (k Kinked) AnnualBorrowRate(u *u256.Uint) *u256.Uint {
	kink := wmath.U(k.Kink)
	if u.Lte(kink) {
		return wmath.Add(wmath.U(k.Base), wmath.WMulDown(u, wmath.U(k.Slope1)))
	}
	r := wmath.Add(wmath.U(k.Base), wmath.WMulDown(kink, wmath.U(k.Slope1)))
	return wmath.Add(r, wmath.WMulDown(wmath.Sub(u, kink), wmath.U(k.Slope2)))
}

// BorrowRate returns the per-second WAD borrow rate for a market's totals.
func (k Kinked) BorrowRate(supplied, borrowed *u256.Uint) *u256.Uint {
	annual := k.AnnualBorrowRate(Utilization(supplied, borrowed))
	return new(u256.Uint).Div(annual, wmath.U(wmath.SecondsPerYear))
}

// AnnualSupplyRate returns the annual WAD rate suppliers earn before
// compounding: borrowRate * utilization * (1 - reserveFactor). Display only;
// the market never uses it for accounting.
func (k Kinked) AnnualSupplyRate(supplied, borrowed *u256.Uint, reserveFactor uint64) *u256.Uint {
	u := Utilization(supplied, borrowed)
	r := wmath.WMulDown(k.AnnualBorrowRate(u), u)
	return wmath.WMulDown(r, wmath.U(wmath.WAD-reserveFactor))
}
