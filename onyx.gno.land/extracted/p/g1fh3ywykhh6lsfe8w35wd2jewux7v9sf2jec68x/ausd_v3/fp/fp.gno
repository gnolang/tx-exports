// Package fp provides overflow-checked 64-bit, 128-bit and 192-bit-intermediate
// fixed-point helpers for the aUSD protocol, layered on AstroOracle's
// types_v2.U128 / types_v2.I128 (math/bits only, zero floating point).
//
// Every fallible helper returns (value, ok). ok == false signals overflow,
// underflow or division by zero; callers MUST treat it as a hard failure.
package fp

import (
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

const (
	// PriceScale is 1.0 USD in 8-decimal oracle precision (1e8).
	PriceScale uint64 = 100_000_000
	// UsdScale is 1.0 USD in internal 8-decimal accounting precision (1e8).
	UsdScale uint64 = 100_000_000
	// AusdScale is 1.000000 aUSD (6 decimals).
	AusdScale uint64 = 1_000_000
	// UgnotScale is 1.000000 GNOT (6 decimals).
	UgnotScale uint64 = 1_000_000
	// UsdToAusdFactor converts between Usd8 and aUSD 6-dec units (100).
	UsdToAusdFactor uint64 = UsdScale / AusdScale
	// AccScale is 1.0 in 18-decimal accumulator precision (1e18).
	AccScale uint64 = 1_000_000_000_000_000_000
	// ScaleFactor is the Stability Pool scale-bump multiplier (1e9).
	ScaleFactor uint64 = 1_000_000_000
	// BpsScale is 100.00% in basis points.
	BpsScale uint64 = 10_000
	// SecPerYear is 365 * 86400 seconds.
	SecPerYear uint64 = 31_536_000
	// MaxUint64 is the largest uint64 value.
	MaxUint64 uint64 = ^uint64(0)
	// MaxPow10Exp is the largest n such that 10^n fits in uint64.
	MaxPow10Exp uint8 = 19
)

// ---------------------------------------------------------------- 64-bit checked arithmetic

// AddU64 returns a + b, ok=false on overflow.
func AddU64(a, b uint64) (uint64, bool) {
	s, carry := bits.Add64(a, b, 0)
	if carry != 0 {
		return 0, false
	}
	return s, true
}

// SubU64 returns a - b, ok=false on underflow (b > a).
func SubU64(a, b uint64) (uint64, bool) {
	if b > a {
		return 0, false
	}
	return a - b, true
}

// MulU64 returns a * b, ok=false on overflow.
func MulU64(a, b uint64) (uint64, bool) {
	hi, lo := bits.Mul64(a, b)
	if hi != 0 {
		return 0, false
	}
	return lo, true
}

// SatSubU64 returns max(a - b, 0).
func SatSubU64(a, b uint64) uint64 {
	if b >= a {
		return 0
	}
	return a - b
}

// MinU64 returns the smaller of a and b.
func MinU64(a, b uint64) uint64 {
	if a < b {
		return a
	}
	return b
}

// MaxU64 returns the larger of a and b.
func MaxU64(a, b uint64) uint64 {
	if a > b {
		return a
	}
	return b
}

// MulDiv64Floor computes floor(a * b / d) with a 128-bit intermediate.
func MulDiv64Floor(a, b, d uint64) (uint64, bool) {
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

// MulDiv64Ceil computes ceil(a * b / d) with a 128-bit intermediate.
func MulDiv64Ceil(a, b, d uint64) (uint64, bool) {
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

// CeilDiv64 computes ceil(a / d).
func CeilDiv64(a, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	q := a / d
	if a%d != 0 {
		q++
	}
	return q, true
}

// ---------------------------------------------------------------- 128-bit helpers

// U128From64 lifts a uint64 into a U128.
func U128From64(v uint64) types_v2.U128 {
	return types_v2.U128{Lo: v}
}

// U128Zero returns 0.
func U128Zero() types_v2.U128 {
	return types_v2.U128{}
}

// AddU128 returns x + y, ok=false on 128-bit overflow.
func AddU128(x, y types_v2.U128) (types_v2.U128, bool) {
	s, ov := x.Add(y)
	if ov {
		return types_v2.U128{}, false
	}
	return s, true
}

// SubU128 returns x - y, ok=false on underflow.
func SubU128(x, y types_v2.U128) (types_v2.U128, bool) {
	d, borrow := x.Sub(y)
	if borrow {
		return types_v2.U128{}, false
	}
	return d, true
}

// U128ToU64 narrows x to uint64, ok=false if it does not fit.
func U128ToU64(x types_v2.U128) (uint64, bool) {
	if x.Hi != 0 {
		return 0, false
	}
	return x.Lo, true
}

// MulU128x64 returns x * m, ok=false on 128-bit overflow.
func MulU128x64(x types_v2.U128, m uint64) (types_v2.U128, bool) {
	w2, w1, w0 := mulU128x64(x, m)
	if w2 != 0 {
		return types_v2.U128{}, false
	}
	return types_v2.U128{Hi: w1, Lo: w0}, true
}

// DivU128x64 returns floor(x / d) and the remainder, ok=false when d == 0.
func DivU128x64(x types_v2.U128, d uint64) (types_v2.U128, uint64, bool) {
	if d == 0 {
		return types_v2.U128{}, 0, false
	}
	q, r := x.Div64(d)
	return q, r, true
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

// MulDivU128x64Floor computes floor(x * mul / div) with an exact 192-bit intermediate.
func MulDivU128x64Floor(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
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

// MulDivU128x64Ceil computes ceil(x * mul / div) with an exact 192-bit intermediate.
func MulDivU128x64Ceil(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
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
		sum, ov := q.Add(types_v2.U128{Lo: 1})
		if ov {
			return types_v2.U128{}, false
		}
		q = sum
	}
	return q, true
}

// MulDivU128x64ToU64Floor computes floor(x * mul / div) and narrows to uint64.
func MulDivU128x64ToU64Floor(x types_v2.U128, mul, div uint64) (uint64, bool) {
	q, ok := MulDivU128x64Floor(x, mul, div)
	if !ok {
		return 0, false
	}
	return U128ToU64(q)
}

// MulDivU128x64ToU64Ceil computes ceil(x * mul / div) and narrows to uint64.
func MulDivU128x64ToU64Ceil(x types_v2.U128, mul, div uint64) (uint64, bool) {
	q, ok := MulDivU128x64Ceil(x, mul, div)
	if !ok {
		return 0, false
	}
	return U128ToU64(q)
}

// MulDivU128x64AddRemToU64Floor computes floor((x * mul + carry) / div) and the
// exact remainder using a 192-bit intermediate, returning ok=false on overflow or div==0.
func MulDivU128x64AddRemToU64Floor(x types_v2.U128, mul, carry, div uint64) (uint64, uint64, bool) {
	if div == 0 {
		return 0, 0, false
	}
	var w2, w1, w0 uint64
	if !x.IsZero() && mul != 0 {
		w2, w1, w0 = mulU128x64(x, mul)
	}
	if carry > 0 {
		var c1, c2, c3 uint64
		w0, c1 = bits.Add64(w0, carry, 0)
		w1, c2 = bits.Add64(w1, 0, c1)
		w2, c3 = bits.Add64(w2, 0, c2)
		if c3 != 0 {
			return 0, 0, false
		}
	}
	q, rem, ok := div192x64(w2, w1, w0, div)
	if !ok {
		return 0, 0, false
	}
	qv, ok := U128ToU64(q)
	if !ok {
		return 0, 0, false
	}
	return qv, rem, true
}

// MulDivI128x64TowardZero computes trunc(x * mul / div) with an exact 192-bit intermediate.
func MulDivI128x64TowardZero(x types_v2.I128, mul, div uint64) (types_v2.I128, bool) {
	if div == 0 {
		return types_v2.I128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.I128Zero(), true
	}
	q, ok := MulDivU128x64Floor(x.Mag, mul, div)
	if !ok {
		return types_v2.I128{}, false
	}
	return types_v2.I128FromU128(q, x.Neg), true
}

// ---------------------------------------------------------------- decimals

// Pow10 returns 10^exp, ok=false when exp > 19.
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

// DivPow10U128 computes floor(x / 10^exp) (or ceil when roundUp) for any exp,
// splitting the divisor into <=1e19 chunks (nested floor division is exact).
func DivPow10U128(x types_v2.U128, exp uint8, roundUp bool) types_v2.U128 {
	inexact := false
	rem := exp
	for rem > 0 {
		step := rem
		if step > MaxPow10Exp {
			step = MaxPow10Exp
		}
		p, _ := Pow10(step)
		q, r := x.Div64(p)
		if r != 0 {
			inexact = true
		}
		x = q
		rem -= step
	}
	if roundUp && inexact {
		s, ov := x.Add(types_v2.U128{Lo: 1})
		if !ov {
			x = s
		}
	}
	return x
}

// NormalizeToScale rescales amount from fromDec to toDec decimals.
// Scaling up is exact (ok=false on overflow); scaling down floors, or ceils when roundUp.
func NormalizeToScale(amount uint64, fromDec, toDec uint8, roundUp bool) (uint64, bool) {
	if fromDec == toDec || amount == 0 {
		return amount, true
	}
	if toDec > fromDec {
		f, ok := Pow10(toDec - fromDec)
		if !ok {
			return 0, false
		}
		return MulU64(amount, f)
	}
	q := DivPow10U128(U128From64(amount), fromDec-toDec, roundUp)
	return U128ToU64(q)
}

// Usd8ToAusd6Floor converts 8-decimal USD to 6-decimal aUSD rounding down (usd8 / 100).
func Usd8ToAusd6Floor(usd8 uint64) uint64 {
	return usd8 / UsdToAusdFactor
}

// Usd8ToAusd6Ceil converts 8-decimal USD to 6-decimal aUSD rounding up ((usd8 + 99) / 100),
// computed without the intermediate overflow of the naive form.
func Usd8ToAusd6Ceil(usd8 uint64) uint64 {
	q := usd8 / UsdToAusdFactor
	if usd8%UsdToAusdFactor != 0 {
		q++
	}
	return q
}

// Ausd6ToUsd8 converts 6-decimal aUSD to 8-decimal USD (exact), ok=false on overflow.
func Ausd6ToUsd8(ausd uint64) (uint64, bool) {
	return MulU64(ausd, UsdToAusdFactor)
}

// ---------------------------------------------------------------- U128 <-> decimal string

// U128String formats x as an unsigned base-10 string.
func U128String(x types_v2.U128) string {
	if x.IsZero() {
		return "0"
	}
	const chunkBase uint64 = 1_000_000_000
	var chunks []uint64
	cur := x
	for !cur.IsZero() {
		q, r := cur.Div64(chunkBase)
		chunks = append(chunks, r)
		cur = q
	}
	var b strings.Builder
	b.WriteString(strconv.FormatUint(chunks[len(chunks)-1], 10))
	for i := len(chunks) - 2; i >= 0; i-- {
		s := strconv.FormatUint(chunks[i], 10)
		for pad := 9 - len(s); pad > 0; pad-- {
			b.WriteByte('0')
		}
		b.WriteString(s)
	}
	return b.String()
}

// ParseU128 parses an unsigned base-10 string (digits only, no sign, max 39 digits).
// The empty string is rejected; ok=false on any invalid character or overflow.
func ParseU128(s string) (types_v2.U128, bool) {
	if len(s) == 0 || len(s) > 39 {
		return types_v2.U128{}, false
	}
	var x types_v2.U128
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return types_v2.U128{}, false
		}
		m, ok := MulU128x64(x, 10)
		if !ok {
			return types_v2.U128{}, false
		}
		x, ok = AddU128(m, U128From64(uint64(c-'0')))
		if !ok {
			return types_v2.U128{}, false
		}
	}
	return x, true
}

// MustParseU128 parses s or panics; "" is treated as 0 for zero-valued struct fields.
func MustParseU128(s string) types_v2.U128 {
	if s == "" {
		return types_v2.U128{}
	}
	x, ok := ParseU128(s)
	if !ok {
		panic("ausd/fp: invalid U128 string")
	}
	return x
}
