package coil

// Coil — a bonding curve where buying and selling are exact inverses.
//
// A curve that prices the n-th unit at f(n) and charges the sum of the first n
// prices is a one-line idea with three places to get it wrong, and all three are
// silent:
//
//   * the sum must be closed-form, not a loop, or the price of unit 10000 is a
//     transaction that never lands. For a linear curve (price of unit k is base +
//     slope*k) the sum of the first n is n*base + slope*n*(n-1)/2 — and that
//     product must be computed without overflowing int64 on the way.
//   * sell must be the exact inverse of buy: selling k units out of n returns
//     precisely the cost of the last k units, so a buy-then-sell of the same size
//     returns the same amount, to the unit, with no rounding drift.
//   * the reserve must hold what the curve says it owes. If the supply is n the
//     reserve is cost(n); a sale that pays more than the reserve is paying out of
//     somebody else's pocket.
//
// Each has a test that fails when the choice is reversed, and each was injected
// as a defect to prove the test fails.

import (
	"strconv"
)

// MaxUnits bounds the supply so that cost() stays inside int64 for the default
// curve and the render stays short.
const MaxUnits = int64(1000000)

// Curve is one market: price of unit k (1-based) = Base + Slope*k.
type Curve struct {
	Name  string
	Base  int64
	Slope int64
	Units int64
	// Reserve is the amount the contract holds for this curve; every buy adds
	// its cost to it and every sell subtracts its refund from it.
	Reserve int64
	// PaidIn and PaidOut are the running totals, so the reserve identity
	// Reserve == PaidIn - PaidOut can be checked after every trade.
	PaidIn  int64
	PaidOut int64
}

var curves []Curve

func mustCurve(c int) {
	if c < 0 || c >= len(curves) {
		panic("coil: no such curve: " + strconv.Itoa(c))
	}
}

// Open creates a market. base and slope are in the smallest unit; slope may be 0
// for a flat price.
func Open(cur realm, name string, base, slope int64) int {
	if name == "" {
		panic("coil: empty name")
	}
	if base <= 0 {
		panic("coil: base price must be positive")
	}
	if slope < 0 {
		panic("coil: slope must not be negative")
	}
	// The price of a full supply must be representable: refuse parameters that
	// would wrap. Failing at Open is better than a wrong quote at unit 900000.
	if base > maxInt/MaxUnits {
		panic("coil: base price past the arithmetic bound")
	}
	if triangular(MaxUnits) > maxInt/(slope+1) {
		panic("coil: slope past the arithmetic bound")
	}
	for i := 0; i < len(curves); i++ {
		if curves[i].Name == name {
			panic("coil: that market already exists")
		}
	}
	curves = append(curves, Curve{Name: name, Base: base, Slope: slope})
	return len(curves) - 1
}

// maxInt is used by Open to refuse parameters whose price would not fit int64.
const maxInt = 9223372036854775807 // 2^63-1

// triangular returns n*(n+1)/2 for non-negative n without overflowing on the way:
// one of the two factors is even, so it is halved before the multiplication. This
// is the whole reason a large buy has a price at all — the untutored
// slope*n*(n+1)/2 wraps int64 once n gets into the millions.
func triangular(n int64) int64 {
	if n%2 == 0 {
		return (n / 2) * (n + 1)
	}
	return n * ((n + 1) / 2)
}

// costOfFirst is the total price of units 1..n: n*base + slope*n*(n+1)/2, where
// unit k is priced at base + slope*k.
//
// It is closed-form on purpose. Summing in a loop would make the price of a large
// buy depend on how long the transaction is allowed to run, and two callers with
// different gas limits would be quoted different prices.
func costOfFirst(cv Curve, n int64) int64 {
	if n <= 0 {
		return 0
	}
	if n > MaxUnits {
		panic("coil: supply past the bound")
	}
	lin := n * cv.Base // bounded at Open
	quad := cv.Slope * triangular(n)
	if cv.Slope != 0 && quad/cv.Slope != triangular(n) {
		panic("coil: curve arithmetic overflows int64")
	}
	return lin + quad
}

// Buy purchases n units and returns what was paid. The payment must equal the
// difference between the cost of the new supply and the cost of the old one, so
// the quoted unit price is the price the buyer actually pays.
func Buy(cur realm, c int, n int64) int64 {
	mustCurve(c)
	if n <= 0 {
		panic("coil: buy at least one unit")
	}
	cv := &curves[c]
	if cv.Units+n > MaxUnits {
		panic("coil: past the supply bound")
	}
	cost := costOfFirst(*cv, cv.Units+n) - costOfFirst(*cv, cv.Units)
	cv.Units += n
	cv.Reserve += cost
	cv.PaidIn += cost
	return cost
}

// Sell sells n units back and returns the refund. The refund is exactly what the
// last n units cost, which makes Buy followed by Sell of the same size a no-op in
// value: nothing is created and nothing is lost to rounding.
func Sell(cur realm, c int, n int64) int64 {
	mustCurve(c)
	if n <= 0 {
		panic("coil: sell at least one unit")
	}
	cv := &curves[c]
	if n > cv.Units {
		panic("coil: not that many units outstanding")
	}
	refund := costOfFirst(*cv, cv.Units) - costOfFirst(*cv, cv.Units-n)
	if refund > cv.Reserve {
		panic("coil: the reserve does not cover this refund")
	}
	cv.Units -= n
	cv.Reserve -= refund
	cv.PaidOut += refund
	return refund
}

// ---- reads ----------------------------------------------------------------

func CurveCount() int { return len(curves) }

func NameOf(c int) string {
	if c < 0 || c >= len(curves) {
		return ""
	}
	return curves[c].Name
}

func UnitsOf(c int) int64 {
	if c < 0 || c >= len(curves) {
		return 0
	}
	return curves[c].Units
}

func ReserveOf(c int) int64 {
	if c < 0 || c >= len(curves) {
		return 0
	}
	return curves[c].Reserve
}

// UnitPrice is the price of the next unit (unit Units+1).
func UnitPrice(c int) int64 {
	if c < 0 || c >= len(curves) {
		return -1
	}
	return curves[c].Base + curves[c].Slope*(curves[c].Units+1)
}

// CostOf is the price of buying n more units at the current supply — the number a
// buyer is quoted, computed by the same closed form the trade uses.
func CostOf(c int, n int64) int64 {
	if c < 0 || c >= len(curves) || n <= 0 {
		return -1
	}
	cv := curves[c]
	if cv.Units+n > MaxUnits {
		return -1
	}
	return costOfFirst(cv, cv.Units+n) - costOfFirst(cv, cv.Units)
}

func Render(path string) string {
	s := "# Coil\n\nA bonding curve where buying and selling are exact inverses.\n\n"
	if len(curves) == 0 {
		return s + "No markets yet.\n"
	}
	s += "| market | base | slope | units | next unit | reserve | paid in | paid out |\n|---|---|---|---|---|---|---|---|\n"
	for c := 0; c < len(curves); c++ {
		cv := curves[c]
		s += "| " + cv.Name + " | " + strconv.FormatInt(cv.Base, 10) + " | " +
			strconv.FormatInt(cv.Slope, 10) + " | " + strconv.FormatInt(cv.Units, 10) + " | " +
			strconv.FormatInt(UnitPrice(c), 10) + " | " + strconv.FormatInt(cv.Reserve, 10) + " | " +
			strconv.FormatInt(cv.PaidIn, 10) + " | " + strconv.FormatInt(cv.PaidOut, 10) + " |\n"
	}
	return s
}
