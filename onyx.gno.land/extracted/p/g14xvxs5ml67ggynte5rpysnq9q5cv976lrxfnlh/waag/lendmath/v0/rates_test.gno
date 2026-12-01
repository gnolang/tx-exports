package lendmath

import "testing"

// Every expected value below is hand-computed from the O27 curve, with the
// arithmetic shown. Anchor: Onyx year = 5,256,000 blocks (6s target), so
// APR_ppm converts to per-block parts-per-billion via *1000/5256000.

// ---- UtilizationPPM --------------------------------------------------------

func TestUtilizationPPM(t *testing.T) {
	cases := []struct {
		name      string
		borrowed  int64
		supplied  int64
		want      int64
	}{
		{"empty pool reads zero", 0, 0, 0},
		{"nothing borrowed", 0, 1000000000, 0},
		{"half utilized", 500000000, 1000000000, 500000},
		{"fully utilized", 1000000000, 1000000000, PpmScale},
		{"one third floors", 1, 3, 333333}, // 1e6/3 = 333333.33 -> 333333
		{"broken state stays capped", MaxPoolTotalMicro, 1000000000, PpmScale},
		// capped row: borrowed 2e9 > supplied 1e9 cannot happen behind the
		// bank's invariants; the cap bounds it anyway instead of exploding.
		{"seed pool, demo borrow", 100000000, 1000000000, 100000}, // 10%
	}
	for _, c := range cases {
		if got := UtilizationPPM(c.borrowed, c.supplied); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
	mustPanic(t, "negative borrowed", func() { UtilizationPPM(-1, 1000000000) })
	mustPanic(t, "negative supplied", func() { UtilizationPPM(0, -1) })
	mustPanic(t, "borrowed over cap", func() { UtilizationPPM(MaxPoolTotalMicro + 1, MaxPoolTotalMicro) })
}

// ---- BorrowAPRPPM: the O27 curve -------------------------------------------

func TestBorrowAPRPPM(t *testing.T) {
	cases := []struct {
		name string
		u    int64
		want int64
	}{
		{"floor of curve: 10% APR", 0, 100000},
		{"ceiling of curve: 100% APR", PpmScale, 1000000},
		{"halfway: 55% APR", 500000, 550000},   // 100000 + 500000*900000/1e6
		{"quarter: 32.5% APR", 250000, 325000}, // 100000 + 225000
	}
	for _, c := range cases {
		if got := BorrowAPRPPM(c.u); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
	mustPanic(t, "negative utilization", func() { BorrowAPRPPM(-1) })
	mustPanic(t, "over-scale utilization", func() { BorrowAPRPPM(PpmScale + 1) })
}

// ---- BorrowRatePerBlock: the 19 -> 190 anchors ------------------------------

func TestBorrowRatePerBlock(t *testing.T) {
	// The two numbers O27 was approved against:
	//   u=0:   APR 100000 ppm -> 100000*1000/5256000 = 1e8/5.256e6
	//          = 19.025... -> 19
	//   u=1e6: APR 1e6 ppm   -> 1e9/5256000 = 190.258... -> 190
	if got := BorrowRatePerBlock(0); got != 19 {
		t.Errorf("idle rate: got %d, want 19", got)
	}
	if got := BorrowRatePerBlock(PpmScale); got != 190 {
		t.Errorf("full rate: got %d, want 190", got)
	}
	// halfway: APR 550000 ppm -> 5.5e8/5.256e6 = 104.64... -> 104
	if got := BorrowRatePerBlock(500000); got != 104 {
		t.Errorf("half-utilized rate: got %d, want 104", got)
	}

	// Monotonic and bounded across the whole curve.
	prev := int64(0)
	for u := int64(0); u <= PpmScale; u += 25000 {
		r := BorrowRatePerBlock(u)
		if r < prev {
			t.Fatalf("u=%d: rate %d below previous %d (curve must not dip)", u, r, prev)
		}
		if r < 19 || r > 190 {
			t.Fatalf("u=%d: rate %d outside [19, 190]", u, r)
		}
		prev = r
	}
}

// The realized APR must stay within one rate-unit-per-block of nominal, in
// the borrower's favor. At the curve ceiling: 190/5256000 blocks * 1e9 =
// 99.95% realized vs 100% nominal; at the floor: 19*5256000/1e9 = 9.986%.
func TestRateNeverOvercharges(t *testing.T) {
	for u := int64(0); u <= PpmScale; u += 25000 {
		nominal := BorrowAPRPPM(u)
		realized := BorrowRatePerBlock(u) * BlocksPerYear * PpmScale / RateScale
		if realized > nominal {
			t.Fatalf("u=%d: realized APR %d ppm exceeds nominal %d ppm", u, realized, nominal)
		}
		if nominal-realized > 6000 { // one rate unit per block = 5256 ppm/yr
			t.Fatalf("u=%d: realized APR %d too far under nominal %d", u, realized, nominal)
		}
	}
}

// ---- AccrueInterest ---------------------------------------------------------
//
// Worked examples (interest = debt*rate*blocks/1e9, split around 1e9):
//
//	1000 WUSD @ full rate, 10000 blocks:
//	  q=1, r=0 -> 1*190*10000 = 1,900,000 micro-WUSD (= 1.9 WUSD)
//	1500 WUSD @ idle rate, 5256 blocks:
//	  19*5256 = 99,864; q-term 1*99,864 = 99,864;
//	  r-term 5e8*99,864/1e9 = 4.9932e13/1e9 = 49,932; total 149,796
//	1 WUSD @ idle rate, 10000 blocks:
//	  q=0; 1e6*19*10000/1e9 = 1.9e11/1e9 = 190
//	1 unit @ idle rate, 10000 blocks:
//	  19*10000/1e9 = 0   (dust accrues nothing; favors the borrower)
//	max everything: debt 2e9, rate 1000, blocks 10000:
//	  q=2 -> 2*1000*10000 = 20,000,000
//	worst remainder: debt 1,999,999,999, rate 1000, blocks 10000:
//	  q-term 10,000,000; r-term 999,999,999*1e7/1e9 = floor(9,999,999.99)
//	  = 9,999,999; total 19,999,999

func TestAccrueInterest(t *testing.T) {
	cases := []struct {
		name   string
		debt   int64
		rate   int64
		blocks int64
		want   int64
	}{
		{"zero elapsed", 1000000000, 190, 0, 0},
		{"zero debt", 0, 190, 10000, 0},
		{"zero rate", 1000000000, 0, 10000, 0},
		{"thousand WUSD one chunk at full rate", 1000000000, 190, 10000, 1900000},
		{"split product with remainder", 1500000000, 19, 5256, 149796},
		{"one WUSD idle chunk", 1000000, 19, 10000, 190},
		{"dust debt accrues nothing", 1, 19, 10000, 0},
		{"max debt, max rate, max chunk", MaxPoolTotalMicro, MaxRatePerBlock, MaxAccrualBlocks, 20000000},
		{"worst remainder term", 1999999999, MaxRatePerBlock, MaxAccrualBlocks, 19999999},
	}
	for _, c := range cases {
		if got := AccrueInterest(c.debt, c.rate, c.blocks); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "chunk too long", func() { AccrueInterest(1000000000, 190, MaxAccrualBlocks+1) })
	mustPanic(t, "negative elapsed", func() { AccrueInterest(1000000000, 190, -1) })
	mustPanic(t, "rate over ceiling", func() { AccrueInterest(1000000000, MaxRatePerBlock+1, 100) })
	mustPanic(t, "negative rate", func() { AccrueInterest(1000000000, -1, 100) })
	mustPanic(t, "debt over cap", func() { AccrueInterest(MaxPoolTotalMicro+1, 190, 100) })
}

// The split product must equal the naive floor(debt*rate*blocks/1e9)
// exactly - it is an algebraic identity, not an approximation:
// debt = q*1e9 + r, so debt*rate*blocks/1e9 = q*rate*blocks + r*rate*blocks/1e9
// with the same floor. The naive product fits int64 across this whole sweep
// (worst case 2e9 * 190 * 10000 = 3.8e15), so the comparison is direct.
func TestAccrueMatchesNaive(t *testing.T) {
	debts := []int64{0, 1, 999999, 1000000, 123456789, 1000000000, 1999999999, MaxPoolTotalMicro}
	rates := []int64{0, 1, 19, 104, 190}
	blocks := []int64{0, 1, 6, 1000, 5256, MaxAccrualBlocks}
	for _, d := range debts {
		for _, r := range rates {
			for _, b := range blocks {
				want := d * r * b / RateScale
				if got := AccrueInterest(d, r, b); got != want {
					t.Fatalf("debt=%d rate=%d blocks=%d: split %d, naive %d", d, r, b, got, want)
				}
			}
		}
	}
}

// ---- SplitInterest ------------------------------------------------------------

func TestSplitInterest(t *testing.T) {
	cases := []struct {
		name         string
		total        int64
		wantSavers   int64
		wantProtocol int64
	}{
		{"nothing accrued", 0, 0, 0},
		{"round thousand", 1000, 900, 100},
		{"999 floors protocol to 99", 999, 900, 99}, // protocol = 999000/1e4 = 99.9 -> 99
		{"dust goes to savers", 1, 1, 0},
		{"nineteen", 19, 18, 1}, // protocol = 19000/1e4 = 1
		{"one chunk of full-rate interest", 1900000, 1710000, 190000},
		{"seed-scale", 1000000000, 900000000, 100000000},
	}
	for _, c := range cases {
		savers, protocol := SplitInterest(c.total)
		if savers != c.wantSavers || protocol != c.wantProtocol {
			t.Errorf("%s: got (%d, %d), want (%d, %d)",
				c.name, savers, protocol, c.wantSavers, c.wantProtocol)
		}
	}
	mustPanic(t, "negative", func() { SplitInterest(-1) })
	mustPanic(t, "over cap", func() { SplitInterest(MaxPoolTotalMicro + 1) })
}

// The split must be exact (no unit created or lost) and the protocol's cut
// must never exceed 10%, for every legal total.
func TestSplitConservation(t *testing.T) {
	totals := []int64{0, 1, 2, 9, 10, 11, 999, 1000, 1001, 123456789, 1900000, MaxPoolTotalMicro}
	for _, total := range totals {
		savers, protocol := SplitInterest(total)
		if savers+protocol != total {
			t.Fatalf("total=%d: split sums to %d", total, savers+protocol)
		}
		if protocol*BpsScale > total*ProtocolCutBps {
			t.Fatalf("total=%d: protocol got %d, more than 10%%", total, protocol)
		}
		if savers < 0 || protocol < 0 {
			t.Fatalf("total=%d: negative side (%d, %d)", total, savers, protocol)
		}
	}
}
