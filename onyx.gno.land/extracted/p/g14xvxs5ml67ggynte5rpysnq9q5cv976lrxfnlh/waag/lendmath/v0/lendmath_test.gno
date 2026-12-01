package lendmath

import "testing"

// ---- shared panic helpers ------------------------------------------------
//
// Same pattern as feedmath_test.gno, for the same reason: lendmath is a pure
// package that never crosses a realm boundary, so its panics are ordinary Go
// panics and recover() catches them (revive() is only for realm-crossing
// panics and would let these through - verified the hard way in M2).

func didPanic(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if !didPanic(fn) {
		t.Errorf("%s: expected a panic, got none", label)
	}
}

func mustNotPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if didPanic(fn) {
		t.Errorf("%s: unexpected panic", label)
	}
}

// ---- shared price fixture ------------------------------------------------
//
// Most tables price GNOT at $0.05 = 50000 micro-USD, a real recent quote
// scale (the oracle's own demo uses ~49050). 100 GNOT = 1e8 ugnot, so the
// running example position is: 100 GNOT collateral, worth $5.00 = 5e6
// micro-USD, borrow cap $3.50 (70%), liquidation trigger at $3.75 (75%).

const (
	px050    = int64(50000) // $0.05
	col100   = int64(100000000)
	val5usd  = int64(5000000) // 100 GNOT * $0.05 = $5.00
	cap350   = int64(3500000) // 70% of $5.00
	trig375  = int64(3750000) // 75% of $5.00
	seed1kusd = int64(1000000000) // O26 seed: 1,000 WUSD = 1e9 micro
)

// ---- validators ----------------------------------------------------------

func TestMustValidAmount(t *testing.T) {
	mustPanic(t, "zero", func() { MustValidAmount(0) })
	mustPanic(t, "negative", func() { MustValidAmount(-1) })
	mustPanic(t, "over cap", func() { MustValidAmount(MaxAmountMicro + 1) })
	mustPanic(t, "way over cap", func() { MustValidAmount(9223372036854775807) })
	mustNotPanic(t, "one", func() { MustValidAmount(1) })
	mustNotPanic(t, "at cap", func() { MustValidAmount(MaxAmountMicro) })
	mustNotPanic(t, "seed", func() { MustValidAmount(seed1kusd) })
}

func TestMustValidTotal(t *testing.T) {
	mustPanic(t, "negative", func() { MustValidTotal(-1) })
	mustPanic(t, "over cap", func() { MustValidTotal(MaxPoolTotalMicro + 1) })
	mustNotPanic(t, "zero", func() { MustValidTotal(0) })
	mustNotPanic(t, "at cap", func() { MustValidTotal(MaxPoolTotalMicro) })
}

func TestMustValidCollateral(t *testing.T) {
	mustPanic(t, "negative", func() { MustValidCollateral(-1) })
	mustPanic(t, "over cap", func() { MustValidCollateral(MaxCollateralUgnot + 1) })
	mustNotPanic(t, "zero (empty vault)", func() { MustValidCollateral(0) })
	mustNotPanic(t, "at cap", func() { MustValidCollateral(MaxCollateralUgnot) })
}

func TestMustValidLendPrice(t *testing.T) {
	mustPanic(t, "zero is not a quote", func() { MustValidLendPrice(0) })
	mustPanic(t, "negative", func() { MustValidLendPrice(-1) })
	mustPanic(t, "over cap", func() { MustValidLendPrice(MaxLendPrice + 1) })
	mustNotPanic(t, "smallest positive", func() { MustValidLendPrice(1) })
	mustNotPanic(t, "real quote", func() { MustValidLendPrice(49050) })
	mustNotPanic(t, "at cap ($10k GNOT)", func() { MustValidLendPrice(MaxLendPrice) })
}

// ---- CollateralValueMicroUSD ---------------------------------------------
//
// Every expected value is computed by hand from value = floor(c*p/1e6):
//
//	100 GNOT @ $0.05:  1e8*5e4/1e6      = 5,000,000   ($5.00)
//	123.456789 GNOT:   123456789*5e4    = 6,172,839,450,000 -> /1e6
//	                   floor            = 6,172,839
//	1 GNOT @ $10,000:  1e6*1e10/1e6     = 10,000,000,000
//	1 ugnot @ $0.05:   1*5e4/1e6        = 0            (dust floors to zero)
//	0.999999 GNOT:     999999*5e4/1e6   = 49,999.95    -> 49,999

func TestCollateralValueMicroUSD(t *testing.T) {
	cases := []struct {
		name       string
		collateral int64
		price      int64
		want       int64
	}{
		{"empty vault", 0, px050, 0},
		{"100 GNOT @ $0.05", col100, px050, val5usd},
		{"odd collateral floors", 123456789, px050, 6172839},
		{"one ugnot is dust", 1, px050, 0},
		{"just under 1 GNOT", 999999, px050, 49999},
		{"1 GNOT at the price cap", MicroScale, MaxLendPrice, 10000000000},
		{"cap collateral at cap price", MaxCollateralUgnot, MaxLendPrice, 10000000000000},
	}
	for _, c := range cases {
		if got := CollateralValueMicroUSD(c.collateral, c.price); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "collateral over cap", func() { CollateralValueMicroUSD(MaxCollateralUgnot+1, px050) })
	mustPanic(t, "zero price", func() { CollateralValueMicroUSD(col100, 0) })
	mustPanic(t, "price over cap", func() { CollateralValueMicroUSD(col100, MaxLendPrice+1) })
}

// The split product must equal the naive product-then-divide wherever the
// naive form cannot overflow. This pins the split as an exact rewrite of the
// obvious formula, not an approximation of it.
func TestCollateralValueMatchesNaive(t *testing.T) {
	prices := []int64{1, 50000, 49050, 1000000, 100000000, MaxLendPrice}
	step := int64(1375621) // deliberately coprime-ish stride, hits remainders
	for c := int64(0); c <= MaxCollateralUgnot; c += step {
		for _, p := range prices {
			if c <= 9223372036854775807/p { // naive product fits int64
				want := c * p / MicroScale
				if got := CollateralValueMicroUSD(c, p); got != want {
					t.Fatalf("c=%d p=%d: split got %d, naive %d", c, p, got, want)
				}
			}
		}
	}
}

// ---- HealthFactor100 ------------------------------------------------------
//
// Worked examples on the $5.00 collateral fixture (value = 5e6):
//
//	debt $3.75 = trig:  5e6*7500 = 3.75e10; /1e4 = 3.75e6; *100 = 3.75e8;
//	                    /3.75e6 = 100          (exactly 1.00 -> safe)
//	debt $3.76:         3.75e8/3.76e6 = 99.73  -> 99   (liquidatable)
//	debt $2.50:         3.75e8/2.5e6  = 150    -> 150
//	debt $5.00:         3.75e8/5e6    = 75     -> 75
//
// Odd-collateral example: value = 6,172,839 (from above);
//
//	6172839*7500 = 46,296,292,500; /1e4 = 4,629,629 (floor of 4629629.25);
//	*100 = 462,962,900; /1e6 = 462

// "debt $10.00 on $5.00 collateral" worked: 3.75e8/1e7 = 37.5 -> 37.
func TestHealthFactor100(t *testing.T) {
	cases := []struct {
		name       string
		collateral int64
		price      int64
		debt       int64
		want       int64
	}{
		{"no debt sentinel", col100, px050, 0, NoDebtHealthFactor100},
		{"no debt, no collateral", 0, px050, 0, NoDebtHealthFactor100},
		{"exactly at trigger = 1.00", col100, px050, trig375, 100},
		{"one unit under trigger", col100, px050, trig375 - 1, 100},
		{"one unit over trigger", col100, px050, trig375 + 1, 99},
		{"healthy 1.50", col100, px050, 2500000, 150},
		{"deep underwater 0.75", col100, px050, val5usd, 75},
		{"debt over collateral value", col100, px050, 10000000, 37},
		{"odd collateral", 123456789, px050, 1000000, 462},
		{"zero collateral with debt", 0, px050, 1, 0},
		{"max borrow sits near 1.07", col100, px050, cap350, 107},
	}
	for _, c := range cases {
		if got := HealthFactor100(c.collateral, c.price, c.debt); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "negative debt", func() { HealthFactor100(col100, px050, -1) })
	mustPanic(t, "debt over cap", func() { HealthFactor100(col100, px050, MaxPoolTotalMicro+1) })
	mustPanic(t, "bad price", func() { HealthFactor100(col100, 0, 1) })
}

// ---- IsLiquidatable -------------------------------------------------------
//
// The cross-product rule value*7500 < debt*1e4 has NO division, so the
// boundary is exact: at the trigger the position is safe, one unit of debt
// over it is liquidatable.

func TestIsLiquidatable(t *testing.T) {
	cases := []struct {
		name       string
		collateral int64
		price      int64
		debt       int64
		want       bool
	}{
		{"no debt", col100, px050, 0, false},
		{"exactly at trigger (safe)", col100, px050, trig375, false},
		{"one unit over (dead)", col100, px050, trig375 + 1, true},
		{"one unit under (safe)", col100, px050, trig375 - 1, false},
		{"healthy", col100, px050, cap350, false},
		{"deep underwater", col100, px050, val5usd, true},
		{"zero collateral, any debt", 0, px050, 1, true},
		{"dust collateral, dust debt", 1, px050, 1, true}, // value 0 < 1e4
		{"price crash kills max borrow", col100, 40000, cap350, true},
		// last row worked: value = 1e8*4e4/1e6 = 4e6; 4e6*7500 = 3e10;
		// debt*1e4 = 3.5e6*1e4 = 3.5e10; 3e10 < 3.5e10 -> true. A $0.04
		// GNOT makes a 70% LTV borrow liquidatable. This is the oracle
		// being load-bearing (O25).
	}
	for _, c := range cases {
		if got := IsLiquidatable(c.collateral, c.price, c.debt); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

// The two liquidation readings must never disagree: IsLiquidatable is true
// EXACTLY when HealthFactor100 < 100. Proof sketch that makes the sweep
// meaningful: inter = floor(value*7500/1e4) >= debt iff value*7500 >=
// debt*1e4, so on the safe side HF = floor(inter*100/debt) >= 100, and on
// the dead side inter <= debt-1 gives HF <= floor((debt-1)*100/debt) < 100.
// At $1.00 GNOT the collateral value equals the ugnot count, so the sweep
// covers every small-integer shape of the inequality.
func TestHealthFactorAgreesWithIsLiquidatable(t *testing.T) {
	const px = MicroScale // $1.00, so value == collateral exactly
	for collateral := int64(0); collateral <= 60; collateral++ {
		for debt := int64(0); debt <= 60; debt++ {
			hf := HealthFactor100(collateral, px, debt)
			liq := IsLiquidatable(collateral, px, debt)
			if liq != (hf < 100) {
				t.Fatalf("c=%d debt=%d: HF100=%d but IsLiquidatable=%v",
					collateral, debt, hf, liq)
			}
			if debt == 0 && hf != NoDebtHealthFactor100 {
				t.Fatalf("c=%d: zero-debt HF %d, want sentinel", collateral, hf)
			}
		}
	}
}

// ---- MaxAdditionalBorrowMicroWUSD -----------------------------------------
//
// Worked: cap = floor(value*7000/1e4).
//
//	$5.00 fixture:  5e6*7000/1e4 = 3,500,000
//	odd value 6,172,839: *7000 = 43,209,873,000; /1e4 = 4,320,987
//	                     (floor of 4,320,987.3)

func TestMaxAdditionalBorrow(t *testing.T) {
	cases := []struct {
		name       string
		collateral int64
		price      int64
		debt       int64
		want       int64
	}{
		{"fresh vault gets the full 70%", col100, px050, 0, cap350},
		{"half used", col100, px050, 1000000, 2500000},
		{"at the cap", col100, px050, cap350, 0},
		{"over the cap (price fell)", col100, px050, 4000000, 0},
		{"empty vault", 0, px050, 0, 0},
		{"odd collateral floors", 123456789, px050, 0, 4320987},
		// clamp row worked: value = 1e9*1e10/1e6 = 1e13; limit = 7e12;
		// room 7e12 > MaxPoolTotalMicro -> clamped to 2e9. No pool could
		// ever hold 7e12 of debt; the clamp keeps the answer a legal total.
		{"extreme price clamps to pool cap", MaxCollateralUgnot, MaxLendPrice, 0, MaxPoolTotalMicro},
	}
	for _, c := range cases {
		if got := MaxAdditionalBorrowMicroWUSD(c.collateral, c.price, c.debt); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
}

// Borrowing exactly the max must never be instantly liquidatable, and must
// keep the O27 headroom of HF >= 107 (75/70 = 1.0714...) for any non-dust
// position. The dust caveat is real and provable, not hand-waving: floor
// rounding can pull HF below 107 on tiny values (worked example: value =
// 123 gives cap = floor(86.1) = 86, inter = floor(92.25) = 92, HF =
// floor(9200/86) = 106). Once cap >= 1000 units, value >= cap/0.7 >= 1429,
// and (75*value - 100)/(0.7*value) >= 107.04, so HF >= 107 is guaranteed.
// Below that the universal claim is HF >= 100: safe, never born-dead.
func TestMaxBorrowKeepsHeadroom(t *testing.T) {
	prices := []int64{1, 30000, 49050, 50000, 1000000, 100000000, MaxLendPrice}
	collaterals := []int64{1, 999999, col100, 123456789, MaxCollateralUgnot}
	for _, c := range collaterals {
		for _, p := range prices {
			max := MaxAdditionalBorrowMicroWUSD(c, p, 0)
			value := CollateralValueMicroUSD(c, p)
			if max > value {
				t.Fatalf("c=%d p=%d: cap %d exceeds value %d", c, p, max, value)
			}
			if max == 0 {
				continue // dust collateral: nothing borrowable, nothing to check
			}
			if IsLiquidatable(c, p, max) {
				t.Fatalf("c=%d p=%d: max borrow %d is instantly liquidatable", c, p, max)
			}
			hf := HealthFactor100(c, p, max)
			if hf < 100 {
				t.Fatalf("c=%d p=%d: HF at max borrow = %d, want >= 100", c, p, hf)
			}
			if max >= 1000 && hf < 107 {
				t.Fatalf("c=%d p=%d: HF at max borrow = %d, want >= 107 for cap %d", c, p, hf, max)
			}
		}
	}
}

// ---- SeizeUgnotForRepayMicroWUSD ------------------------------------------
//
// Worked examples:
//
//	repay $1.00 @ $0.05: seizeValue = 1e6*11000/1e4 = 1,100,000;
//	                     seize = ceil(1.1e6*1e6/5e4) = ceil(22e6) = 22,000,000
//	repay $1.00 @ $0.03: ceil(1.1e12/3e4) = ceil(36,666,666.67) = 36,666,667
//	repay 1 unit @ $0.05: seizeValue = floor(11000/1e4) = 1;
//	                     ceil(1*1e6/5e4) = 20
//	repay 1 unit @ $0.03: ceil(1e6/3e4) = ceil(33.33) = 34

func TestSeizeUgnot(t *testing.T) {
	cases := []struct {
		name  string
		repay int64
		price int64
		want  int64
	}{
		{"nothing repaid, nothing seized", 0, px050, 0},
		{"$1 repay @ $0.05", 1000000, px050, 22000000},
		{"$1 repay @ $0.03 (ceiling bites)", 1000000, 30000, 36666667},
		{"1 unit @ $0.05", 1, px050, 20},
		{"1 unit @ $0.03", 1, 30000, 34},
		{"$1000 repay @ $0.05", 1000000000, px050, 22000000000},
		{"max debt @ $1 (bounds check)", MaxPoolTotalMicro, MicroScale, 2200000000},
	}
	for _, c := range cases {
		if got := SeizeUgnotForRepayMicroWUSD(c.repay, c.price); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "repay over cap", func() { SeizeUgnotForRepayMicroWUSD(MaxPoolTotalMicro+1, px050) })
	mustPanic(t, "zero price", func() { SeizeUgnotForRepayMicroWUSD(1, 0) })
}

// The $1000-repay row worked: seizeValue = 1e9*11000/1e4 = 1.1e9;
// ceil(1.1e9*1e6/5e4) = 1.1e15/5e4 = 22e9 = 22,000,000,000 ugnot. That is
// 22,000 GNOT - far over MaxCollateralUgnot - which is exactly why the
// doc says the realm MUST clamp the seize to the vault's balance. The math
// quotes honestly; the vault knows what it holds.
//
// The bounds row: seizeValue = 2e9*11000/1e4 = 2.2e9; ceil(2.2e9*1e6/1e6)
// = 2,200,000,000 ugnot. Product 2.2e15 fits int64 (9.22e18).

// The ceiling must overshoot the exact value by less than one ugnot, and
// never undershoot. Checked against exact big-rational arithmetic via the
// numerator form: exact_seize = (seizeValue*1e6 + price - 1) / price is the
// definition of ceil, so this sweep pins the implementation to the naive
// ceil wherever the naive product fits.
func TestSeizeIsExactCeiling(t *testing.T) {
	prices := []int64{1, 2, 3, 7, 30000, 49050, 50000, 999983, MicroScale, 33333333, MaxLendPrice}
	for _, repay := range []int64{0, 1, 2, 3, 999999, 1000000, 1234567, 1000000000, MaxPoolTotalMicro} {
		seizeValue := repay * (BpsScale + LiqBonusBps) / BpsScale
		for _, p := range prices {
			if seizeValue <= (9223372036854775807-p+1)/MicroScale { // product fits
				want := (seizeValue*MicroScale + p - 1) / p
				if got := SeizeUgnotForRepayMicroWUSD(repay, p); got != want {
					t.Fatalf("repay=%d p=%d: got %d, exact ceil %d", repay, p, got, want)
				}
			}
		}
	}
}

// ---- MaxRepayableMicroWUSD -------------------------------------------------
//
// Worked: debt*5000/1e4, floor.
//
//	3.75e6 -> 18,750,000,000/1e4 = 1,875,000
//	3      -> 15,000/1e4 = 1
//	1      -> 5,000/1e4 = 0   (dust debt: nothing is worth liquidating)
//	2e9    -> 1e13/1e4 = 1e9

func TestMaxRepayable(t *testing.T) {
	cases := []struct {
		name string
		debt int64
		want int64
	}{
		{"zero debt", 0, 0},
		{"one unit of debt is unliquidatable dust", 1, 0},
		{"three units floors to one", 3, 1},
		{"fixture debt", trig375, 1875000},
		{"max debt halves exactly", MaxPoolTotalMicro, 1000000000},
	}
	for _, c := range cases {
		if got := MaxRepayableMicroWUSD(c.debt); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
	mustPanic(t, "negative", func() { MaxRepayableMicroWUSD(-1) })
	mustPanic(t, "over cap", func() { MaxRepayableMicroWUSD(MaxPoolTotalMicro + 1) })
}

// Half-debt rule invariant: the cap is never more than half (rounded down),
// and repaying it always leaves residual debt (a liquidation can never zero
// a position in one call, O27).
func TestMaxRepayableIsHalfAtMost(t *testing.T) {
	for debt := int64(0); debt <= 1000; debt++ {
		got := MaxRepayableMicroWUSD(debt)
		if got*2 > debt {
			t.Fatalf("debt=%d: repayable %d is more than half", debt, got)
		}
		if debt > 0 && got >= debt {
			t.Fatalf("debt=%d: repayable %d could zero the position", debt, got)
		}
	}
}
