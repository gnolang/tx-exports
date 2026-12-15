// Package wmath is the fixed-point arithmetic shared by every Deloan market.
//
// All values are unsigned 256-bit integers. Rates and indexes are WAD-scaled
// (1e18 = 1.0). Every operation that divides names its rounding direction, and
// callers must always round against the user and in favour of the protocol:
// shares minted round down, shares burned round up, debt rounds up.
//
// Division by zero and multiplication overflow PANIC. The underlying uint256
// library silently returns zero on division by zero, which in a money market
// turns a bug into a free withdrawal; nothing here may inherit that.
package wmath

import u256 "gno.land/p/onbloc/uint256/v0"

const (
	// WAD is 1.0 in 18-decimal fixed point.
	WAD uint64 = 1_000_000_000_000_000_000

	// VirtualShares and VirtualAssets offset every share conversion, so the
	// first depositor cannot inflate the share price and steal from the next
	// one (the ERC-4626 inflation attack). Same constants as Morpho Blue.
	VirtualShares uint64 = 1_000_000
	VirtualAssets uint64 = 1

	// SecondsPerYear converts annual rates to per-second rates.
	SecondsPerYear uint64 = 365 * 24 * 60 * 60
)

// U builds a Uint from a uint64.
func U(v uint64) *u256.Uint { return u256.NewUint(v) }

// Wad returns 1.0.
func Wad() *u256.Uint { return U(WAD) }

func mul(x, y *u256.Uint) *u256.Uint {
	z, overflow := new(u256.Uint).MulOverflow(x, y)
	if overflow {
		panic("wmath: multiplication overflow")
	}
	return z
}

func add(x, y *u256.Uint) *u256.Uint {
	z, overflow := new(u256.Uint).AddOverflow(x, y)
	if overflow {
		panic("wmath: addition overflow")
	}
	return z
}

// Add returns x + y, panicking on overflow.
func Add(x, y *u256.Uint) *u256.Uint { return add(x, y) }

// Sub returns x - y, panicking on underflow.
func Sub(x, y *u256.Uint) *u256.Uint {
	z, underflow := new(u256.Uint).SubOverflow(x, y)
	if underflow {
		panic("wmath: subtraction underflow")
	}
	return z
}

// Min returns the smaller of x and y.
func Min(x, y *u256.Uint) *u256.Uint {
	if x.Lt(y) {
		return x.Clone()
	}
	return y.Clone()
}

// MulDivDown returns floor(x * y / d).
func MulDivDown(x, y, d *u256.Uint) *u256.Uint {
	if d.IsZero() {
		panic("wmath: division by zero")
	}
	return new(u256.Uint).Div(mul(x, y), d)
}

// MulDivUp returns ceil(x * y / d).
func MulDivUp(x, y, d *u256.Uint) *u256.Uint {
	if d.IsZero() {
		panic("wmath: division by zero")
	}
	p := mul(x, y)
	q := new(u256.Uint).Div(p, d)
	if !new(u256.Uint).Mod(p, d).IsZero() {
		q = add(q, U(1))
	}
	return q
}

// WMulDown returns x * y / WAD, rounded down.
func WMulDown(x, y *u256.Uint) *u256.Uint { return MulDivDown(x, y, Wad()) }

// WMulUp returns x * y / WAD, rounded up.
func WMulUp(x, y *u256.Uint) *u256.Uint { return MulDivUp(x, y, Wad()) }

// WDivDown returns x * WAD / y, rounded down.
func WDivDown(x, y *u256.Uint) *u256.Uint { return MulDivDown(x, Wad(), y) }

// WDivUp returns x * WAD / y, rounded up.
func WDivUp(x, y *u256.Uint) *u256.Uint { return MulDivUp(x, Wad(), y) }

// WTaylorCompounded approximates e^(rate*dt) - 1 with the first three Taylor
// terms, where rate is a WAD per-second rate and dt is in seconds. The result
// is WAD-scaled growth: debt grows by debt * result / WAD. It slightly
// understates true continuous compounding, which is the conventional choice
// (Morpho Blue does the same) and is exact enough for accrual intervals of a
// few days at realistic rates.
func WTaylorCompounded(rate *u256.Uint, dt uint64) *u256.Uint {
	first := mul(rate, U(dt))
	second := MulDivDown(first, first, mul(U(2), Wad()))
	third := MulDivDown(second, first, mul(U(3), Wad()))
	return add(add(first, second), third)
}

// ToSharesDown converts assets to shares, rounding down. Use when minting
// shares for a deposit.
func ToSharesDown(assets, totalAssets, totalShares *u256.Uint) *u256.Uint {
	return MulDivDown(assets, add(totalShares, U(VirtualShares)), add(totalAssets, U(VirtualAssets)))
}

// ToSharesUp converts assets to shares, rounding up. Use when burning shares
// for a withdrawal of a given asset amount, or minting debt shares for a borrow.
func ToSharesUp(assets, totalAssets, totalShares *u256.Uint) *u256.Uint {
	return MulDivUp(assets, add(totalShares, U(VirtualShares)), add(totalAssets, U(VirtualAssets)))
}

// ToAssetsDown converts shares to assets, rounding down. Use for what a
// supplier can withdraw.
func ToAssetsDown(shares, totalAssets, totalShares *u256.Uint) *u256.Uint {
	return MulDivDown(shares, add(totalAssets, U(VirtualAssets)), add(totalShares, U(VirtualShares)))
}

// ToAssetsUp converts shares to assets, rounding up. Use for what a borrower owes.
func ToAssetsUp(shares, totalAssets, totalShares *u256.Uint) *u256.Uint {
	return MulDivUp(shares, add(totalAssets, U(VirtualAssets)), add(totalShares, U(VirtualShares)))
}
