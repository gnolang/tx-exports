// Package curve implements Tapster's bonding-curve math: a constant-product
// curve with virtual reserves (pump.fun style), priced in WUGNOT.
//
// Units: token amounts are base units (6 decimals); WUGNOT amounts are ugnot
// (1 WUGNOT unit == 1 ugnot, 1 GNOT == 1_000_000). The invariant
// k = xv * yv exceeds int64, so all products use uint256.
//
// Rounding always favours the curve: a buyer receives tokens rounded down and a
// seller receives WUGNOT rounded down, so no sequence of trades can create value.
//
// Fees are NOT handled here (see package fees): BuyQuote/SellQuote take and
// return net WUGNOT amounts that touch the reserves.
package curve

import (
	"errors"

	u256 "gno.land/p/onbloc/uint256/v0"
)

// Curve versions. Parameters are snapshotted into each token at creation and
// never change afterwards (spec 8.1b: GNOT constants are fixed per curve version).
const (
	VersionMainnetV1 = "mainnet-v1"
	VersionDemoV1    = "demo-v1"

	// MainnetChainID is the chain where demo parameters are refused (D26).
	MainnetChainID = "gnoland-1"

	// DemoBadge must be shown wherever demo-v1 numbers appear (D26).
	DemoBadge = "DEMO CURVE – symbolic numbers, not a real market cap"
)

var (
	ErrDemoOnMainnet  = errors.New("curve: demo-v1 parameters are refused on mainnet")
	ErrInvalidParams  = errors.New("curve: invalid curve parameters")
	ErrZeroAmount     = errors.New("curve: amount must be positive")
	ErrCurveFull      = errors.New("curve: curve is full")
	ErrOversell       = errors.New("curve: cannot sell more than sold on curve")
	ErrInsufficientIn = errors.New("curve: input too small to buy any token")
)

// Params are the immutable parameters of one curve version.
type Params struct {
	Version        string
	IsDemo         bool
	Supply         int64 // total supply, base units (1e9 tokens * 1e6)
	SoldOnCurve    int64 // alpha * Supply: tokens sold before the curve is full
	VirtualToken0  int64 // xv0, virtual token reserve at launch
	VirtualWugnot0 int64 // yv0, virtual WUGNOT reserve at launch (ugnot)
}

// LPAllocation is the token amount reserved for the GnoSwap LP: (1-alpha)*S.
func (p Params) LPAllocation() int64 { return p.Supply - p.SoldOnCurve }

// MainnetV1 targets FDV ≈ 40,000 USD when full (D25), computed by
// scripts/curve.py at GNOT = 0.03776748 USD (CoinGecko, 2026-12-09 16:12:56 UTC+7):
// 1,059,112 GNOT FDV, R ≈ 219,124 GNOT collected.
func MainnetV1() Params {
	return Params{
		Version:        VersionMainnetV1,
		IsDemo:         false,
		Supply:         1_000_000_000_000_000,
		SoldOnCurve:    793_130_114_416_843,
		VirtualToken0:  1_073_041_594_396_836,
		VirtualWugnot0: 77_333_354_235,
	}
}

// DemoV1 is the same curve shape scaled down so the bonding fund is full at
// 200 GNOT of testnet WUGNOT (D26). Numbers are symbolic.
func DemoV1() Params {
	return Params{
		Version:        VersionDemoV1,
		IsDemo:         true,
		Supply:         1_000_000_000_000_000,
		SoldOnCurve:    793_130_114_416_843,
		VirtualToken0:  1_073_041_594_396_836,
		VirtualWugnot0: 70_584_000,
	}
}

// Validate checks internal consistency and refuses demo parameters on mainnet.
func Validate(p Params, chainID string) error {
	if p.IsDemo && chainID == MainnetChainID {
		return ErrDemoOnMainnet
	}
	if p.Supply <= 0 || p.SoldOnCurve <= 0 || p.SoldOnCurve >= p.Supply {
		return ErrInvalidParams
	}
	if p.VirtualToken0 <= p.SoldOnCurve || p.VirtualWugnot0 <= 0 {
		return ErrInvalidParams
	}
	if p.Version == "" {
		return ErrInvalidParams
	}
	return nil
}

func u(v int64) *u256.Uint { return u256.NewUint(uint64(v)) }

func k(p Params) *u256.Uint {
	return new(u256.Uint).Mul(u(p.VirtualToken0), u(p.VirtualWugnot0))
}

// ceilDiv returns ceil(a/b).
func ceilDiv(a, b *u256.Uint) *u256.Uint {
	q, r := new(u256.Uint).DivMod(a, b, new(u256.Uint))
	if !r.IsZero() {
		q.Add(q, u256.One())
	}
	return q
}

func toInt64(x *u256.Uint) int64 {
	v, overflow := x.Uint64WithOverflow()
	if overflow || v > 9_223_372_036_854_775_807 {
		panic("curve: int64 overflow")
	}
	return int64(v)
}

// Reserves returns the virtual reserves (xv, yv) after soldTokens were sold.
// yv is rounded up so that the curve never under-prices.
func Reserves(p Params, soldTokens int64) (xv int64, yv *u256.Uint) {
	xv = p.VirtualToken0 - soldTokens
	return xv, ceilDiv(k(p), u(xv))
}

// RealReserve is the real WUGNOT the curve must hold after soldTokens were
// sold: yv(sold) - yv0.
func RealReserve(p Params, soldTokens int64) int64 {
	_, yv := Reserves(p, soldTokens)
	return toInt64(yv) - p.VirtualWugnot0
}

// Remaining is how many tokens can still be sold on the curve.
func Remaining(p Params, soldTokens int64) int64 { return p.SoldOnCurve - soldTokens }

// IsFull reports whether the curve sold its whole allocation.
func IsFull(p Params, soldTokens int64) bool { return soldTokens >= p.SoldOnCurve }

// BuyQuote returns tokens out for netIn WUGNOT, and the WUGNOT actually used.
// If netIn would overshoot the curve, tokensOut is capped at the remaining
// allocation and used < netIn (the caller only pulls what is used).
func BuyQuote(p Params, soldTokens, netIn int64) (tokensOut, used int64, err error) {
	if netIn <= 0 {
		return 0, 0, ErrZeroAmount
	}
	rem := Remaining(p, soldTokens)
	if rem <= 0 {
		return 0, 0, ErrCurveFull
	}
	// Use the real reserve as the source of truth: yv = yv0 + R.
	R := RealReserve(p, soldTokens)
	xv := p.VirtualToken0 - soldTokens
	yvNew := new(u256.Uint).Add(u(p.VirtualWugnot0+R), u(netIn))
	xvNew := ceilDiv(k(p), yvNew) // round up => fewer tokens out
	out := xv - toInt64(xvNew)
	if out <= 0 {
		return 0, 0, ErrInsufficientIn
	}
	if out >= rem {
		// Cap at remaining: price exactly the WUGNOT needed to reach full.
		need := RealReserve(p, p.SoldOnCurve) - R
		return rem, need, nil
	}
	// The reserve after the trade is recomputed from sold tokens, so the
	// WUGNOT "used" is the exact reserve delta (<= netIn; leftovers refunded).
	used = RealReserve(p, soldTokens+out) - R
	if used > netIn {
		used = netIn
	}
	return out, used, nil
}

// SellQuote returns WUGNOT out (net of curve, before fees) for tokensIn.
func SellQuote(p Params, soldTokens, tokensIn int64) (wugnotOut int64, err error) {
	if tokensIn <= 0 {
		return 0, ErrZeroAmount
	}
	if tokensIn > soldTokens {
		return 0, ErrOversell
	}
	before := RealReserve(p, soldTokens)
	after := RealReserve(p, soldTokens-tokensIn)
	return before - after, nil
}

// SpotPriceE18 returns the marginal price in ugnot per token base unit,
// scaled by 1e18 (yv * 1e18 / xv). Multiply by Supply/1e18 for FDV.
func SpotPriceE18(p Params, soldTokens int64) *u256.Uint {
	xv, yv := Reserves(p, soldTokens)
	num := new(u256.Uint).Mul(yv, u256.MustFromDecimal("1000000000000000000"))
	return new(u256.Uint).Div(num, u(xv))
}

// FDV returns the fully diluted valuation in ugnot at soldTokens
// (spot price × total supply).
func FDV(p Params, soldTokens int64) int64 {
	xv, yv := Reserves(p, soldTokens)
	num := new(u256.Uint).Mul(yv, u(p.Supply))
	return toInt64(new(u256.Uint).Div(num, u(xv)))
}
