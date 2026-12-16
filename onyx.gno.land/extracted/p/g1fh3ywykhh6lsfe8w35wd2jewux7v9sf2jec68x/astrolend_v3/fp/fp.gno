// Package fp provides overflow-checked 64-bit, 128-bit and 192-bit-intermediate
// fixed-point arithmetic and pure-integer WExp / WCompound for AstroLend.
//
// Zero floating point is used anywhere; deterministic across all GnoVM nodes.
package fp

import (
	"math/bits"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

const (
	WAD           uint64 = 1_000_000_000_000_000_000 // 1e18
	PriceScale    uint64 = 100_000_000               // 1e8 (AstroOracle oracle_v2)
	BpsScale      uint64 = 10_000                    // 100.00%
	SecPerYear    uint64 = 31_536_000                // 365 * 86400
	VirtualShares uint64 = 1_000                     // 1e3 virtual share offset (Morpho-style asymmetric scaling)
	VirtualAssets uint64 = 1                         // 1 wei virtual asset offset (<= 1 wei bias)
	MaxUint64     uint64 = ^uint64(0)
	MaxPow10Exp   uint8  = 19

	// ln(2) in WAD (1e18) + 9 extra sub-wei fractional digits for Cody-Waite reduction:
	// ln(2) = 0.693147180559945309417232121458...
	ln2WadHi uint64 = 693_147_180_559_945_309
	ln2LoE9  uint64 = 417_232_121
)

// Domain bounds for WExp(x) where x is scaled by WAD and result fits in U128:
// exp(-41.4465317) < 1e-18 (< 1 wei in WAD)
// exp(47.276) * 1e18 ~ 3.40e38 (< 2^128 - 1)
func wexpMinNegMag() types_v2.U128 {
	return types_v2.Mul64(414_465_317, 100_000_000_000)
}

func wexpMaxPosMag() types_v2.U128 {
	return types_v2.Mul64(472_760_000, 100_000_000_000)
}

// ---------------------------------------------------------------- 64-bit checked arithmetic

func AddU64(a, b uint64) (uint64, bool) {
	s, c := bits.Add64(a, b, 0)
	if c != 0 {
		return 0, false
	}
	return s, true
}

func SubU64(a, b uint64) (uint64, bool) {
	if b > a {
		return 0, false
	}
	return a - b, true
}

func MulU64(a, b uint64) (uint64, bool) {
	hi, lo := bits.Mul64(a, b)
	if hi != 0 {
		return 0, false
	}
	return lo, true
}

func SatSubU64(a, b uint64) uint64 {
	if b >= a {
		return 0
	}
	return a - b
}

func MinU64(a, b uint64) uint64 {
	if a < b {
		return a
	}
	return b
}

func MaxU64(a, b uint64) uint64 {
	if a > b {
		return a
	}
	return b
}

func Pow10(exp uint8) (uint64, bool) {
	if exp > MaxPow10Exp {
		return 0, false
	}
	res := uint64(1)
	for i := uint8(0); i < exp; i++ {
		res *= 10
	}
	return res, true
}

// MulDivDown computes floor(a * b / d) using exact 128-bit intermediate.
func MulDivDown(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, _ := bits.Div64(hi, lo, d)
	return q, true
}

// MulDivUp computes ceil(a * b / d) using exact 128-bit intermediate.
func MulDivUp(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, r := bits.Div64(hi, lo, d)
	if r > 0 {
		if q == MaxUint64 {
			return 0, false
		}
		q++
	}
	return q, true
}

// WMulDown computes floor(a * b / WAD).
func WMulDown(a, b uint64) (uint64, bool) {
	return MulDivDown(a, b, WAD)
}

// WMulUp computes ceil(a * b / WAD).
func WMulUp(a, b uint64) (uint64, bool) {
	return MulDivUp(a, b, WAD)
}

// WDivDown computes floor(a * WAD / b).
func WDivDown(a, b uint64) (uint64, bool) {
	return MulDivDown(a, WAD, b)
}

// WDivUp computes ceil(a * WAD / b).
func WDivUp(a, b uint64) (uint64, bool) {
	return MulDivUp(a, WAD, b)
}

// ---------------------------------------------------------------- 128-bit / 192-bit helpers

func U128From64(v uint64) types_v2.U128 {
	return types_v2.U128{Lo: v}
}

func U128ToU64(x types_v2.U128) (uint64, bool) {
	if x.Hi != 0 {
		return 0, false
	}
	return x.Lo, true
}

func mulU128x64(x types_v2.U128, m uint64) (w2, w1, w0 uint64) {
	p0Hi, lo := bits.Mul64(x.Lo, m)
	p1Hi, p1Lo := bits.Mul64(x.Hi, m)
	mid, c := bits.Add64(p1Lo, p0Hi, 0)
	top, _ := bits.Add64(p1Hi, 0, c)
	return top, mid, lo
}

func div192x64(w2, w1, w0, d uint64) (types_v2.U128, uint64, bool) {
	if d == 0 || w2 >= d {
		return types_v2.U128{}, 0, false
	}
	qHi, r1 := bits.Div64(w2, w1, d)
	qLo, r0 := bits.Div64(r1, w0, d)
	return types_v2.U128{Hi: qHi, Lo: qLo}, r0, true
}

// MulDivU128x64Down computes floor(x * mul / div) with 192-bit intermediate.
func MulDivU128x64Down(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
	if div == 0 {
		return types_v2.U128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.U128{}, true
	}
	w2, w1, w0 := mulU128x64(x, mul)
	q, _, ok := div192x64(w2, w1, w0, div)
	return q, ok
}

// MulDivU128x64Up computes ceil(x * mul / div) with 192-bit intermediate.
func MulDivU128x64Up(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
	if div == 0 {
		return types_v2.U128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.U128{}, true
	}
	w2, w1, w0 := mulU128x64(x, mul)
	q, rem, ok := div192x64(w2, w1, w0, div)
	if !ok {
		return types_v2.U128{}, false
	}
	if rem > 0 {
		s, ov := q.Add(types_v2.U128{Lo: 1})
		if ov {
			return types_v2.U128{}, false
		}
		q = s
	}
	return q, true
}

// MulDivU128x64ToU64Floor computes floor(x * mul / div) and narrows to uint64.
func MulDivU128x64ToU64Floor(x types_v2.U128, mul, div uint64) (uint64, bool) {
	q, ok := MulDivU128x64Down(x, mul, div)
	if !ok {
		return 0, false
	}
	return U128ToU64(q)
}

// MulDivU128x64ToU64Ceil computes ceil(x * mul / div) and narrows to uint64.
func MulDivU128x64ToU64Ceil(x types_v2.U128, mul, div uint64) (uint64, bool) {
	q, ok := MulDivU128x64Up(x, mul, div)
	if !ok {
		return 0, false
	}
	return U128ToU64(q)
}

// ShlU128 returns x << s, ok=false if any set bit shifts past 128 bits.
func ShlU128(x types_v2.U128, s uint) (types_v2.U128, bool) {
	if x.IsZero() || s == 0 {
		return x, true
	}
	if s >= 128 {
		return types_v2.U128{}, false
	}
	if s >= 64 {
		shift := s - 64
		if x.Hi != 0 || (shift > 0 && (x.Lo>>(64-shift)) != 0) {
			return types_v2.U128{}, false
		}
		return types_v2.U128{Hi: x.Lo << shift, Lo: 0}, true
	}
	if (x.Hi >> (64 - s)) != 0 {
		return types_v2.U128{}, false
	}
	hi := (x.Hi << s) | (x.Lo >> (64 - s))
	lo := x.Lo << s
	return types_v2.U128{Hi: hi, Lo: lo}, true
}

// ShrU128 returns floor(x / 2^s).
func ShrU128(x types_v2.U128, s uint) types_v2.U128 {
	if x.IsZero() || s == 0 {
		return x
	}
	if s >= 128 {
		return types_v2.U128{}
	}
	if s >= 64 {
		return types_v2.U128{Hi: 0, Lo: x.Hi >> (s - 64)}
	}
	lo := (x.Lo >> s) | (x.Hi << (64 - s))
	hi := x.Hi >> s
	return types_v2.U128{Hi: hi, Lo: lo}
}

// ---------------------------------------------------------------- Pure-Integer WExp & WCompound

// WExp computes floor(exp(x / WAD) * WAD) purely in integer arithmetic using
// Cody-Waite floor range reduction (x = q*ln(2) + r, 0 <= r < ln(2)) and a
// 14-term Horner Taylor polynomial, scaled by 2^q.
//
// Returns (0, true) when x <= -41.4465 WAD, and (0, false) on U128 overflow (>= ~47.276 WAD).
func WExp(x types_v2.I128) (types_v2.U128, bool) {
	if x.IsZero() {
		return U128From64(WAD), true
	}
	if x.IsNeg() {
		if x.Mag.Cmp(wexpMinNegMag()) >= 0 {
			return types_v2.U128{}, true
		}
		qAbsU128, rem := x.Mag.Div64(ln2WadHi)
		qAbs := qAbsU128.Lo
		var q int64
		var r uint64
		if rem == 0 {
			q = -int64(qAbs)
			r = 0
		} else {
			q = -int64(qAbs) - 1
			r = ln2WadHi - rem
		}
		// Subtract q * ln2LoE9 / 1e9 (here q < 0, so subtracting negative adds magnitude).
		cwAdj := (uint64(-q)*ln2LoE9 + 500_000_000) / 1_000_000_000
		r += cwAdj
		if r >= ln2WadHi {
			r -= ln2WadHi
			q++
		}
		p := taylorExp0ToLn2(r)
		if q >= 0 {
			return ShlU128(U128From64(p), uint(q))
		}
		return ShrU128(U128From64(p), uint(-q)), true
	}

	// Positive x
	if x.Mag.Cmp(wexpMaxPosMag()) >= 0 {
		return types_v2.U128{}, false
	}
	qU128, r := x.Mag.Div64(ln2WadHi)
	q := int64(qU128.Lo)
	cwAdj := (uint64(q)*ln2LoE9 + 500_000_000) / 1_000_000_000
	if r >= cwAdj {
		r -= cwAdj
	} else {
		q--
		r = r + ln2WadHi - cwAdj
	}
	p := taylorExp0ToLn2(r)
	if q >= 0 {
		return ShlU128(U128From64(p), uint(q))
	}
	return ShrU128(U128From64(p), uint(-q)), true
}

// taylorExp0ToLn2 evaluates exp(r / WAD) * WAD for 0 <= r < ln2WadHi via 14-term Horner.
// At r <= 0.6932, remainder r^15 / 15! < 3.2e-15 WAD; every divisor k*WAD fits in uint64.
func taylorExp0ToLn2(r uint64) uint64 {
	if r == 0 {
		return WAD
	}
	term := WAD
	for k := uint64(14); k >= 1; k-- {
		prod, _ := MulDivDown(r, term, k*WAD)
		term = WAD + prod
	}
	return term
}

// WCompoundU128 computes (exp(ratePerSecWad * dt / WAD) - 1) scaled by WAD without narrowing to uint64.
func WCompoundU128(ratePerSecWad, dt uint64) (types_v2.U128, bool) {
	if ratePerSecWad == 0 || dt == 0 {
		return types_v2.U128{}, true
	}
	prod := types_v2.Mul64(ratePerSecWad, dt)
	if prod.Cmp(wexpMaxPosMag()) >= 0 {
		return types_v2.U128{}, false
	}
	e, ok := WExp(types_v2.I128FromU128(prod, false))
	if !ok {
		return types_v2.U128{}, false
	}
	wad128 := U128From64(WAD)
	if e.Cmp(wad128) < 0 {
		return types_v2.U128{}, false
	}
	diff, underflow := e.Sub(wad128)
	if underflow {
		return types_v2.U128{}, false
	}
	return diff, true
}

// WCompound computes (exp(ratePerSecWad * dt / WAD) - 1) scaled by WAD.
// Caps huge products cleanly if caller passes extreme dt by reporting ok=false on U64 overflow.
func WCompound(ratePerSecWad, dt uint64) (uint64, bool) {
	c, ok := WCompoundU128(ratePerSecWad, dt)
	if !ok {
		return 0, false
	}
	return U128ToU64(c)
}
