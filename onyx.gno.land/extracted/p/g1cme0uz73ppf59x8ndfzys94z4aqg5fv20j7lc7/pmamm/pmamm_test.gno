package pmamm

import (
	"math"
	"testing"
)

func near(t *testing.T, name string, got, want, tol float64) {
	t.Helper()
	if math.Abs(got-want) > tol*math.Max(1, math.Abs(want)) {
		t.Errorf("%s: got %v, want %v (tolerance %v)", name, got, want, tol)
	}
}

func TestNormal(t *testing.T) {
	near(t, "Phi(0)", Phi(0), 0.5, 1e-15)
	near(t, "Phi(1)", Phi(1), 0.8413447460685429, 1e-14)
	near(t, "Phi(-2)", Phi(-2), 0.022750131948179195, 1e-14)
	for _, p := range []float64{0.001, 0.03, 0.3, 0.5, 0.77, 0.97, 0.999} {
		near(t, "PhiInv round trip", Phi(PhiInv(p)), p, 1e-12)
	}
}

// H(u) = G(−u) is what makes the curve symmetric between YES and NO.
func TestCurveSymmetry(t *testing.T) {
	for _, u := range []float64{-5, -1.3, 0, 0.4, 2, 6} {
		near(t, "H(u) = G(-u)", H(u), G(-u), 1e-12)
	}
}

func TestSolvers(t *testing.T) {
	for _, u := range []float64{-5.9, -3.2, -1, -0.01, 0, 0.5, 1.7, 4, 5.9} {
		// Deep in the tails G is a difference of two tiny numbers, so allow 1e-6 there.
		near(t, "SolveG(G(u))", SolveG(G(u)), u, 1e-6)
		near(t, "SolveH(H(u))", SolveH(H(u)), u, 1e-6)
	}
}

func TestReservesAndPrice(t *testing.T) {
	for _, p := range []float64{0.03, 0.2, 0.5, 0.8, 0.97} {
		x, y := Reserves(p, 1000)
		near(t, "price from reserves", Price(x, y, 1000), p, 1e-12)
		l := LiquidityFor(p, 100)
		x, y = Reserves(p, l)
		near(t, "the bigger reserve uses the whole deposit", math.Max(x, y), 100, 1e-12)
	}
}

// Swap outputs from the reference pm-AMM SDK (@pm-amm/sdk 0.2.0, estimateSwapOutput), which
// uses a 7-digit normal approximation; our exact Φ agrees to about 6 significant figures.
func TestMatchesReferenceSDK(t *testing.T) {
	cases := []struct{ x, y, l, d, buyYes, buyNo float64 }{
		{100e6, 60e6, 80e6, 5e6, 92766716.24466772, 61064204.7869052},
		{40e6, 90e6, 50e6, 1e6, 40296811.19879658, 83481308.04658833},
		{10e6, 10e6, 25e6, 20e6, 28403589.897247292, 28403589.897247292},
		{500e6, 200e6, 300e6, 50e6, 506212165.9593226, 245925638.5525038},
		{7e6, 30e6, 12e6, 2.5e6, 9487580.700557102, 30577488.14106749},
	}
	for _, c := range cases {
		near(t, "buy YES", c.d+YesOut(c.x, c.y, c.l, c.d), c.buyYes, 2e-6)
		near(t, "buy NO", c.d+NoOut(c.x, c.y, c.l, c.d), c.buyNo, 2e-6)
	}
}

// Buying then selling straight back never returns more than was paid, and a bigger
// trade gets a worse average price.
func TestNoFreeMoney(t *testing.T) {
	for _, p := range []float64{0.05, 0.3, 0.5, 0.7, 0.95} {
		l := LiquidityFor(p, 100e6)
		x, y := Reserves(p, l)
		for _, d := range []float64{1e3, 1e6, 10e6, 80e6} {
			got := d + YesOut(x, y, l, d)
			x2, y2 := x-(got-d), y+d
			back := CashForYes(x2, y2, l, got)
			if back > d*(1+1e-12) {
				t.Errorf("p=%v d=%v: bought %v YES, sold back for %v", p, d, got, back)
			}
			gotNo := d + NoOut(x, y, l, d)
			x3, y3 := x+d, y-(gotNo-d)
			backNo := CashForNo(x3, y3, l, gotNo)
			if backNo > d*(1+1e-12) {
				t.Errorf("p=%v d=%v: bought %v NO, sold back for %v", p, d, gotNo, backNo)
			}
		}
		small := (1e3 + YesOut(x, y, l, 1e3)) / 1e3
		big := (50e6 + YesOut(x, y, l, 50e6)) / 50e6
		if big >= small {
			t.Errorf("p=%v: a big trade got %v YES per dollar, a small one %v", p, big, small)
		}
	}
}

// After a trade the pool is still on the curve for the same liquidity.
func TestTradeStaysOnCurve(t *testing.T) {
	l := LiquidityFor(0.4, 100e6)
	x, y := Reserves(0.4, l)
	d := 7e6
	out := YesOut(x, y, l, d)
	x2, y2 := x-out, y+d
	near(t, "y on curve after buy", y2/l, G((y2-x2)/l), 1e-9)
	c := CashForNo(x2, y2, l, 3e6)
	x3, y3 := x2-c, y2+3e6-c
	near(t, "x on curve after sell", x3/l, H((y3-x3)/l), 1e-9)
}

func TestChanceAbove(t *testing.T) {
	// At the money with no drift correction the chance is a little under a half.
	c := ChanceAbove(100, 100, 0.5, 7.0/365.25)
	if !(c < 0.5 && c > 0.48) {
		t.Errorf("at-the-money weekly chance %v", c)
	}
	near(t, "deep in the money", ChanceAbove(200, 100, 0.5, 1.0/365.25), 1, 1e-9)
	near(t, "expired, above", ChanceAbove(101, 100, 0.5, 0), 1, 0)
	near(t, "expired, below", ChanceAbove(99, 100, 0.5, 0), 0, 0)
}

func TestChanceVolAbove(t *testing.T) {
	// A strike at the expected volatility is a bit under even money (the mean of the log is −ν²/2).
	c := ChanceVolAbove(0.5, 0.5, 0.3)
	if !(c < 0.5 && c > 0.4) {
		t.Errorf("at-the-money vol chance %v", c)
	}
	if ChanceVolAbove(0.5, 0.75, 0.3) >= ChanceVolAbove(0.5, 0.6, 0.3) {
		t.Errorf("a higher strike must be less likely")
	}
}

// One swap quote, to keep an eye on gas.
func TestGasOneSwap(t *testing.T) {
	l := LiquidityFor(0.4, 60e6)
	x, y := Reserves(0.4, l)
	_ = YesOut(x, y, l, 5e6)
}
