package lots

import (
	"testing"
)

// Every fixture here asserts its own preconditions before asserting the
// property it is named for. The reason is specific to this package: the
// central claim is that cost is path-independent, and path-independence is
// satisfied *vacuously* by any lot whose cost divides evenly by its quantity —
// under which the naive per-take implementation the package doc calls wrong
// produces identical numbers. A telescoping trial over such a lot passes under
// both implementations and measures nothing.
//
// Two tests exist purely to keep the others honest:
// [TestNaiveCostingIsPathDependentOnThisLot] proves the property is
// non-vacuous on the fixtures used, and
// [TestNaiveCostingConservesOverTheWholeLife] proves the package doc's
// deliberately *weak* claim about the naive form — that it mis-times cost and
// does not lose it. A warning stated more strongly than the measurement
// supports gets checked once and then ignored.

// ---------------------------------------------------------------------------
// fixtures
// ---------------------------------------------------------------------------

// lotInexact is the measured counterexample from the package doc: 7 units
// costing 10 in total, so no unit cost is an integer and the first three
// single-unit shipments cost 1, 1 and 2.
func lotInexact(t *testing.T) Lot {
	t.Helper()
	l, err := NewLot(7, 10)
	if err != nil {
		t.Fatalf("NewLot: %v", err)
	}
	if l.Cost%l.Qty == 0 {
		t.Fatalf("precondition lost: cost %d divides evenly by qty %d, so this fixture no longer exercises rounding", l.Cost, l.Qty)
	}
	return l
}

// lotResidual is the fixture for trials with many cut points, and it exists
// because "cost does not divide evenly" is a weaker precondition than it
// looks. 1000 = 76*13 + 12: the remainder is 12 out of a quantity of 13, so
// k*remainder exceeds the quantity at k == 2 and almost every cut point lands
// inexactly. A fixture whose remainder is 1 — 1000 over 999, say — has
// floor(C*k/Q) == k*floor(C/Q) at every interior k, and the per-take
// truncating implementation is invisible on it.
func lotResidual(t *testing.T) Lot {
	t.Helper()
	l, err := NewLot(13, 1000)
	if err != nil {
		t.Fatalf("NewLot: %v", err)
	}
	rem := l.Cost % l.Qty
	if rem == 0 {
		t.Fatalf("precondition lost: cost %d divides evenly by qty %d", l.Cost, l.Qty)
	}
	// The interesting condition: the remainder must be large enough that
	// 2*rem >= Qty, or the first several cut points agree with per-unit
	// truncation and the fixture is no stronger than lotInexact.
	if 2*rem < l.Qty {
		t.Fatalf("precondition lost: remainder %d is small against qty %d; interior cut points will agree with per-unit truncation", rem, l.Qty)
	}
	return l
}

// lotExact divides evenly and is used only where the degenerate case is the
// point — to show that it is degenerate.
func lotExact(t *testing.T) Lot {
	t.Helper()
	l, err := NewLot(10, 1000)
	if err != nil {
		t.Fatalf("NewLot: %v", err)
	}
	if l.Cost%l.Qty != 0 {
		t.Fatalf("precondition lost: lotExact no longer divides evenly")
	}
	return l
}

// naiveTake is the implementation the package doc calls wrong, kept here so
// the claim against it is measured rather than asserted. It charges
// remainingCost*n/remainingQty and retains the truncation in the lot.
func naiveTake(remQty, remCost, n int64) (int64, int64, int64) {
	charge := (remCost * n) / remQty
	return remQty - n, remCost - charge, charge
}

// eachComposition calls fn with every ordered composition of q — every way of
// slicing a lot of q units into a sequence of positive shipments. There are
// 2^(q-1) of them, so callers keep q small.
func eachComposition(q int64, fn func([]int64)) {
	cur := []int64{}
	var rec func(left int64)
	rec = func(left int64) {
		if left == 0 {
			out := make([]int64, len(cur))
			copy(out, cur)
			fn(out)
			return
		}
		for first := int64(1); first <= left; first++ {
			cur = append(cur, first)
			rec(left - first)
			cur = cur[:len(cur)-1]
		}
	}
	rec(q)
}

func TestEachCompositionEnumeratesAllOfThem(t *testing.T) {
	// The enumerator is test infrastructure, so it gets its own check: one
	// that yielded only the single-shipment composition would make every
	// conservation and path-independence sweep below pass vacuously.
	for q := int64(1); q <= 8; q++ {
		n, sawSingle, sawUnits := 0, false, false
		want := int64(1)
		for i := int64(1); i < q; i++ {
			want *= 2
		}
		eachComposition(q, func(c []int64) {
			n++
			total := int64(0)
			for _, p := range c {
				if p <= 0 {
					t.Fatalf("q=%d: composition %v has a non-positive part", q, c)
				}
				total += p
			}
			if total != q {
				t.Fatalf("q=%d: composition %v sums to %d", q, c, total)
			}
			if len(c) == 1 {
				sawSingle = true
			}
			if int64(len(c)) == q {
				sawUnits = true
			}
		})
		if int64(n) != want {
			t.Fatalf("q=%d: enumerated %d compositions, want %d", q, n, want)
		}
		if !sawSingle || !sawUnits {
			t.Fatalf("q=%d: missing an extreme (single=%v, all-units=%v)", q, sawSingle, sawUnits)
		}
	}
}

// lcg is a fixed linear congruential generator. A deterministic sequence is
// required rather than preferred: a test that fails on one chain's random draw
// and passes on another is not a gate. The constants are Knuth's MMIX.
type lcg struct{ s uint64 }

func newLCG(seed uint64) *lcg { return &lcg{s: seed} }

func (g *lcg) next() uint64 {
	g.s = g.s*6364136223846793005 + 1442695040888963407
	return g.s
}

// intn returns a value in [0, n). The high bits are used because the low bits
// of an LCG have short periods — the bottom bit alternates — which would make
// "random" shipment sizes land on even boundaries far too often and quietly
// weaken every trial below.
func (g *lcg) intn(n int64) int64 {
	if n <= 0 {
		return 0
	}
	return int64((g.next() >> 33) % uint64(n))
}

func TestLCGCoversTheRangeItIsAskedFor(t *testing.T) {
	g := newLCG(1)
	seen := map[int64]bool{}
	for i := 0; i < 4000; i++ {
		v := g.intn(17)
		if v < 0 || v >= 17 {
			t.Fatalf("intn(17) = %d, outside [0,17)", v)
		}
		seen[v] = true
	}
	if len(seen) != 17 {
		t.Fatalf("intn(17) produced only %d of 17 values in 4000 draws", len(seen))
	}
	odd := 0
	for v := range seen {
		if v%2 == 1 {
			odd++
		}
	}
	if odd < 8 {
		t.Errorf("only %d odd values seen; intn is biased toward even and the trials below are weaker than they look", odd)
	}
}

// ---------------------------------------------------------------------------
// the cost function
// ---------------------------------------------------------------------------

func TestCostAtEndpointsAreExact(t *testing.T) {
	// The endpoint exactness at k == Qty is what makes a lot's whole life
	// charge exactly what it cost and makes dropExhausted cost-neutral. It
	// is swept rather than spot-checked because it is relied on by name in
	// three other places.
	inexact := 0
	for q := int64(1); q <= 40; q++ {
		for c := int64(0); c <= 200; c++ {
			l, err := NewLot(q, c)
			if err != nil {
				t.Fatalf("NewLot(%d,%d): %v", q, c, err)
			}
			zero, err := l.CostAt(0)
			if err != nil {
				t.Fatalf("CostAt(0) on (%d,%d): %v", q, c, err)
			}
			if zero != 0 {
				t.Fatalf("CostAt(0) on (%d,%d) = %d, want 0", q, c, zero)
			}
			full, err := l.CostAt(q)
			if err != nil {
				t.Fatalf("CostAt(%d) on (%d,%d): %v", q, q, c, err)
			}
			if full != c {
				t.Fatalf("CostAt(Qty) on (%d,%d) = %d, want exactly %d", q, c, full, c)
			}
			if c%q != 0 {
				inexact++
			}
		}
	}
	// Precondition: exactness at the endpoint is trivial for a lot that
	// divides evenly. The sweep must contain many that do not.
	if inexact < 2000 {
		t.Errorf("only %d of the swept lots had an inexact unit cost; the endpoint claim is weaker than it looks", inexact)
	}
}

func TestCostAtIsMonotoneNonDecreasing(t *testing.T) {
	for _, l := range []Lot{lotInexact(t), lotResidual(t), lotExact(t)} {
		prev := int64(-1)
		for k := int64(0); k <= l.Qty; k++ {
			v, err := l.CostAt(k)
			if err != nil {
				t.Fatalf("CostAt(%d): %v", k, err)
			}
			if v < prev {
				t.Fatalf("lot(%d,%d): CostAt(%d) = %d fell below CostAt(%d) = %d", l.Qty, l.Cost, k, v, k-1, prev)
			}
			prev = v
		}
	}
}

func TestCostAtRefusesOutOfRange(t *testing.T) {
	l := lotInexact(t)
	for _, k := range []int64{-1, 8, 100} {
		if _, err := l.CostAt(k); err != ErrBadConsumed {
			t.Errorf("CostAt(%d) err = %v, want ErrBadConsumed", k, err)
		}
	}
}

// ---------------------------------------------------------------------------
// the invariant the package exists for
// ---------------------------------------------------------------------------

func TestChargesTelescope(t *testing.T) {
	for _, base := range []Lot{lotInexact(t), lotResidual(t), lotExact(t)} {
		g := newLCG(0x5EED ^ uint64(base.Qty) ^ uint64(base.Cost)<<17)
		nonDegenerate, inexactCuts := 0, 0
		for trial := 0; trial < 500; trial++ {
			span := base.Qty + 1
			a := g.intn(span)
			b := g.intn(span)
			c := g.intn(span)
			if a > b {
				a, b = b, a
			}
			if b > c {
				b, c = c, b
			}
			if a > b {
				a, b = b, a
			}

			charge := func(from, to int64) int64 {
				t.Helper()
				lo, err := base.CostAt(from)
				if err != nil {
					t.Fatalf("CostAt(%d): %v", from, err)
				}
				hi, err := base.CostAt(to)
				if err != nil {
					t.Fatalf("CostAt(%d): %v", to, err)
				}
				return hi - lo
			}
			ab, bc, ac := charge(a, b), charge(b, c), charge(a, c)
			if ab+bc != ac {
				t.Fatalf("lot(%d,%d) telescoping failed at (%d,%d,%d): %d + %d = %d, want %d",
					base.Qty, base.Cost, a, b, c, ab, bc, ab+bc, ac)
			}
			if a != b && b != c {
				nonDegenerate++
			}
			if b > 0 && b < base.Qty && (base.Cost*b)%base.Qty != 0 {
				inexactCuts++
			}
		}
		// Both preconditions, because the property is satisfied vacuously
		// without them. A run of degenerate cuts asserts 0+x==x, and a run
		// of cuts that all land on exact divisions passes under the
		// per-take truncating implementation the package doc calls wrong.
		if nonDegenerate < 100 {
			t.Errorf("lot(%d,%d): only %d of 500 trials had three distinct cut points", base.Qty, base.Cost, nonDegenerate)
		}
		if base.Cost%base.Qty != 0 && inexactCuts < 100 {
			t.Errorf("lot(%d,%d): only %d of 500 trials cut at an inexact point", base.Qty, base.Cost, inexactCuts)
		}
		if base.Cost%base.Qty == 0 && inexactCuts != 0 {
			t.Errorf("lot(%d,%d) divides evenly yet reported %d inexact cuts; the counter is wrong", base.Qty, base.Cost, inexactCuts)
		}
	}
}

func TestTakesArePathIndependentOverEveryComposition(t *testing.T) {
	// The strong form of the property: the cumulative cost charged after k
	// units must not depend on how those k units were sliced, for *every*
	// slicing rather than for sampled ones.
	for q := int64(1); q <= 9; q++ {
		for c := int64(0); c <= 30; c++ {
			base, err := NewLot(q, c)
			if err != nil {
				t.Fatalf("NewLot(%d,%d): %v", q, c, err)
			}
			// baseline: cumulative charge shipping one unit at a time
			cum := make([]int64, q+1)
			l := base
			for i := int64(0); i < q; i++ {
				advanced, charge, err := l.Take(1)
				if err != nil {
					t.Fatalf("lot(%d,%d) Take(1) at %d: %v", q, c, i, err)
				}
				cum[i+1] = cum[i] + charge
				l = advanced
			}
			eachComposition(q, func(comp []int64) {
				cur := base
				acc, k := int64(0), int64(0)
				for _, n := range comp {
					advanced, charge, err := cur.Take(n)
					if err != nil {
						t.Fatalf("lot(%d,%d) Take(%d) in %v: %v", q, c, n, comp, err)
					}
					acc += charge
					k += n
					cur = advanced
					if acc != cum[k] {
						t.Fatalf("lot(%d,%d) path-dependent: composition %v charged %d by unit %d, want %d",
							q, c, comp, acc, k, cum[k])
					}
				}
				if cur.Remaining() != 0 {
					t.Fatalf("lot(%d,%d) composition %v left %d units", q, c, comp, cur.Remaining())
				}
			})
		}
	}
}

func TestLotLifeChargesExactlyItsCost(t *testing.T) {
	// Conservation, over every composition. Distinct from path-independence:
	// the naive form satisfies this one and fails that one, which is the
	// whole of the package doc's claim about it.
	for q := int64(1); q <= 9; q++ {
		for c := int64(0); c <= 30; c++ {
			base, err := NewLot(q, c)
			if err != nil {
				t.Fatalf("NewLot(%d,%d): %v", q, c, err)
			}
			eachComposition(q, func(comp []int64) {
				cur, total := base, int64(0)
				for _, n := range comp {
					advanced, charge, err := cur.Take(n)
					if err != nil {
						t.Fatalf("lot(%d,%d) Take(%d): %v", q, c, n, err)
					}
					total += charge
					cur = advanced
				}
				if total != c {
					t.Fatalf("lot(%d,%d) composition %v charged %d in total, want exactly %d", q, c, comp, total, c)
				}
				rem, err := cur.RemainingCost()
				if err != nil {
					t.Fatalf("RemainingCost: %v", err)
				}
				if rem != 0 {
					t.Fatalf("lot(%d,%d) composition %v left %d of cost on an exhausted lot", q, c, comp, rem)
				}
			})
		}
	}
}

// ---------------------------------------------------------------------------
// keeping the claims against the naive form honest
// ---------------------------------------------------------------------------

func TestNaiveCostingIsPathDependentOnThisLot(t *testing.T) {
	// This is the non-vacuity proof for every telescoping test above. If the
	// naive and telescoping forms agreed on these fixtures, those tests
	// would pass under the implementation the package doc calls wrong and
	// would be measuring nothing.
	l := lotInexact(t)

	// telescoping: the three single-unit shipments cost 1, 1, 2.
	wantTele := []int64{1, 1, 2}
	cur := l
	for i, want := range wantTele {
		advanced, charge, err := cur.Take(1)
		if err != nil {
			t.Fatalf("Take(1) #%d: %v", i, err)
		}
		if charge != want {
			t.Fatalf("telescoping shipment #%d charged %d, want %d (the package doc's measured counterexample)", i, charge, want)
		}
		cur = advanced
	}

	// naive: the same three shipments cost 1, 1, 1.
	rq, rc := l.Qty, l.Cost
	naiveTotal := int64(0)
	for i := 0; i < 3; i++ {
		var charge int64
		rq, rc, charge = naiveTake(rq, rc, 1)
		if charge != 1 {
			t.Fatalf("naive shipment #%d charged %d, want 1 (the measured counterexample)", i, charge)
		}
		naiveTotal += charge
	}
	if naiveTotal != 3 {
		t.Fatalf("naive charged %d for three units, want 3", naiveTotal)
	}
	if wantTele[0]+wantTele[1]+wantTele[2] != 4 {
		t.Fatalf("telescoping charged %d for three units, want 4", wantTele[0]+wantTele[1]+wantTele[2])
	}
	// And the fixture that divides evenly must NOT separate them, or the
	// precondition machinery above is pointing at the wrong property.
	e := lotExact(t)
	erq, erc := e.Qty, e.Cost
	ecur := e
	for i := 0; i < 3; i++ {
		advanced, tcharge, err := ecur.Take(1)
		if err != nil {
			t.Fatalf("Take(1) on lotExact #%d: %v", i, err)
		}
		var ncharge int64
		erq, erc, ncharge = naiveTake(erq, erc, 1)
		if tcharge != ncharge {
			t.Fatalf("lotExact shipment #%d: telescoping %d, naive %d — a lot that divides evenly must not separate them", i, tcharge, ncharge)
		}
		ecur = advanced
	}
}

func TestNaiveCostingConservesOverTheWholeLife(t *testing.T) {
	// The package doc says the naive form MIS-TIMES cost and does not lose
	// it, and declines to say "it loses money". That is a weaker claim than
	// a reader expects, so it is measured: over every composition, the naive
	// form reaches exactly the lot's cost.
	//
	// It also measures the mis-timing itself, so the doc's "worst case 3
	// units of cost at Qty=12 Cost=6" is reproducible from the suite rather
	// than only from the sweep script.
	worst := int64(0)
	drifting := 0
	for q := int64(1); q <= 9; q++ {
		for c := int64(0); c <= 30; c++ {
			base, err := NewLot(q, c)
			if err != nil {
				t.Fatalf("NewLot(%d,%d): %v", q, c, err)
			}
			// per-unit baseline, telescoping
			cum := make([]int64, q+1)
			l := base
			for i := int64(0); i < q; i++ {
				advanced, charge, _ := l.Take(1)
				cum[i+1] = cum[i] + charge
				l = advanced
			}
			eachComposition(q, func(comp []int64) {
				rq, rc, acc, k := q, c, int64(0), int64(0)
				for _, n := range comp {
					var charge int64
					rq, rc, charge = naiveTake(rq, rc, n)
					acc += charge
					k += n
					d := acc - cum[k]
					if d < 0 {
						d = -d
					}
					if d > 0 {
						drifting++
					}
					if d > worst {
						worst = d
					}
				}
				if acc != c {
					t.Fatalf("naive lot(%d,%d) composition %v charged %d in total, want %d — the doc's 'mis-times, does not lose' claim is wrong",
						q, c, comp, acc, c)
				}
				if rc != 0 {
					t.Fatalf("naive lot(%d,%d) composition %v left %d of cost", q, c, comp, rc)
				}
			})
		}
	}
	// Precondition: if nothing drifted, this test proved conservation over a
	// sweep in which the two forms never disagreed, and the doc's warning
	// would have no support at all.
	if drifting == 0 {
		t.Fatalf("no naive shipment mis-timed cost anywhere in the sweep; the package doc's warning is unsupported")
	}
	if worst < 2 {
		t.Errorf("worst naive mis-timing in the sweep was %d unit(s) of cost; the doc quotes a worst case of 3 over a wider sweep", worst)
	}
	t.Logf("naive mis-timing: %d shipment-prefixes drifted, worst %d units of cost", drifting, worst)
}

// ---------------------------------------------------------------------------
// Lot guards
// ---------------------------------------------------------------------------

func TestZeroLotIsInvalidAndEveryMethodSaysSo(t *testing.T) {
	var z Lot
	if z.Valid() {
		t.Fatalf("the zero Lot reports valid")
	}
	if _, err := z.CostAt(0); err != ErrBadQty {
		t.Errorf("CostAt err = %v, want ErrBadQty", err)
	}
	if _, err := z.ConsumedCost(); err != ErrBadQty {
		t.Errorf("ConsumedCost err = %v, want ErrBadQty", err)
	}
	if _, err := z.RemainingCost(); err != ErrBadQty {
		t.Errorf("RemainingCost err = %v, want ErrBadQty", err)
	}
	if _, _, err := z.Take(1); err != ErrBadQty {
		t.Errorf("Take err = %v, want ErrBadQty", err)
	}
	if z.Exhausted() {
		t.Errorf("the zero Lot reports exhausted; an invalid lot must not be mistaken for a spent one")
	}
}

func TestNewLotGuards(t *testing.T) {
	cases := []struct {
		qty, cost int64
		want      error
	}{
		{0, 10, ErrBadQty},
		{-1, 10, ErrBadQty},
		{10, -1, ErrBadCost},
		{2, maxInt64, ErrOverflow},
		{3, maxInt64/3 + 1, ErrOverflow},
	}
	for _, c := range cases {
		if _, err := NewLot(c.qty, c.cost); err != c.want {
			t.Errorf("NewLot(%d,%d) err = %v, want %v", c.qty, c.cost, err, c.want)
		}
	}
	// Just inside the bound must work, and must stay exact at the endpoint —
	// which is the point of the precondition in the first place.
	l, err := NewLot(3, maxInt64/3)
	if err != nil {
		t.Fatalf("NewLot at the bound: %v", err)
	}
	full, err := l.CostAt(3)
	if err != nil {
		t.Fatalf("CostAt at the bound: %v", err)
	}
	if full != maxInt64/3 {
		t.Fatalf("CostAt(Qty) at the bound = %d, want %d", full, maxInt64/3)
	}
}

func TestZeroCostLotIsLegitimateAndChargesNothing(t *testing.T) {
	l, err := NewLot(5, 0)
	if err != nil {
		t.Fatalf("NewLot(5,0): %v", err)
	}
	cur, total := l, int64(0)
	for i := 0; i < 5; i++ {
		advanced, charge, err := cur.Take(1)
		if err != nil {
			t.Fatalf("Take: %v", err)
		}
		if charge != 0 {
			t.Fatalf("a zero-cost lot charged %d", charge)
		}
		total += charge
		cur = advanced
	}
	if total != 0 || !cur.Exhausted() {
		t.Fatalf("zero-cost lot: total %d, exhausted %v", total, cur.Exhausted())
	}
}

func TestTakeGuards(t *testing.T) {
	l := lotInexact(t)
	if _, _, err := l.Take(0); err != ErrBadQty {
		t.Errorf("Take(0) err = %v, want ErrBadQty", err)
	}
	if _, _, err := l.Take(-1); err != ErrBadQty {
		t.Errorf("Take(-1) err = %v, want ErrBadQty", err)
	}
	if _, _, err := l.Take(8); err != ErrInsufficient {
		t.Errorf("Take(8) on a 7-unit lot err = %v, want ErrInsufficient", err)
	}
	// Exactly the remainder exhausts it and charges exactly what is left.
	advanced, charge, err := l.Take(7)
	if err != nil {
		t.Fatalf("Take(7): %v", err)
	}
	if charge != l.Cost || !advanced.Exhausted() {
		t.Fatalf("Take(all) charged %d (want %d), exhausted %v", charge, l.Cost, advanced.Exhausted())
	}
	// The receiver is a value, so the original is untouched.
	if l.Consumed != 0 {
		t.Fatalf("Take mutated its receiver: Consumed = %d", l.Consumed)
	}
}

func TestHandBuiltLotFieldsAreValidated(t *testing.T) {
	cases := []struct {
		l    Lot
		want error
	}{
		{Lot{Qty: 7, Cost: 10, Consumed: -1}, ErrBadConsumed},
		{Lot{Qty: 7, Cost: 10, Consumed: 8}, ErrBadConsumed},
		{Lot{Qty: 7, Cost: 10, Seq: -1}, ErrBadSeq},
	}
	for _, c := range cases {
		if err := c.l.check(); err != c.want {
			t.Errorf("check on %v = %v, want %v", c.l, err, c.want)
		}
	}
}

func TestSeqDoesNotEnterTheCostArithmetic(t *testing.T) {
	// The doc claims Seq orders lots and never costs them, which is what
	// lets the ordering decision and the costing arithmetic be reviewed
	// separately. Measured rather than asserted.
	a := Lot{Qty: 7, Cost: 10, Seq: 1}
	b := Lot{Qty: 7, Cost: 10, Seq: 999}
	for k := int64(0); k <= 7; k++ {
		ca, err := a.CostAt(k)
		if err != nil {
			t.Fatalf("CostAt: %v", err)
		}
		cb, err := b.CostAt(k)
		if err != nil {
			t.Fatalf("CostAt: %v", err)
		}
		if ca != cb {
			t.Fatalf("CostAt(%d) differs by Seq: %d vs %d", k, ca, cb)
		}
	}
}

// ---------------------------------------------------------------------------
// Pool construction and accessors
// ---------------------------------------------------------------------------

func TestNewPoolGuards(t *testing.T) {
	if _, err := NewPool(Method(0), 8); err != ErrBadMethod {
		t.Errorf("NewPool(0) err = %v, want ErrBadMethod", err)
	}
	if _, err := NewPool(Method(9), 8); err != ErrBadMethod {
		t.Errorf("NewPool(9) err = %v, want ErrBadMethod", err)
	}
	if _, err := NewPool(FIFO, 0); err != ErrBadMaxLots {
		t.Errorf("NewPool(FIFO,0) err = %v, want ErrBadMaxLots", err)
	}
	if _, err := NewPool(FIFO, MaxLotsLimit+1); err != ErrBadMaxLots {
		t.Errorf("NewPool over the limit err = %v, want ErrBadMaxLots", err)
	}
	p, err := NewPool(FIFO, MaxLotsLimit)
	if err != nil {
		t.Fatalf("NewPool at the limit: %v", err)
	}
	if p.MaxLots() != MaxLotsLimit || p.Method() != FIFO || p.LotCount() != 0 || p.ReceiptCount() != 0 {
		t.Fatalf("fresh pool: maxLots %d, method %v, lots %d, receipts %d",
			p.MaxLots(), p.Method(), p.LotCount(), p.ReceiptCount())
	}
	onHand, err := p.CostOnHand()
	if err != nil || onHand != 0 || p.QtyOnHand() != 0 {
		t.Fatalf("fresh pool: costOnHand %d (%v), qtyOnHand %d", onHand, err, p.QtyOnHand())
	}
}

func TestMethodValidAndString(t *testing.T) {
	for _, m := range []Method{FIFO, LIFO, WAVG} {
		if !m.Valid() {
			t.Errorf("%d reports invalid", uint8(m))
		}
		if m.String() == "invalid" || m.String() == "" {
			t.Errorf("%d renders as %q", uint8(m), m.String())
		}
	}
	for _, m := range []Method{Method(0), Method(4), Method(255)} {
		if m.Valid() {
			t.Errorf("%d reports valid", uint8(m))
		}
		if m.String() != "invalid" {
			t.Errorf("%d renders as %q, want \"invalid\"", uint8(m), m.String())
		}
	}
}

func TestMustNewPoolPanicsOnBadConfig(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("MustNewPool did not panic on an invalid method")
		}
	}()
	MustNewPool(Method(0), 8)
}

func TestLotsReturnsCopies(t *testing.T) {
	p := MustNewPool(FIFO, 8)
	if err := p.Receive(10, 100); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	got := p.Lots()
	if len(got) != 1 {
		t.Fatalf("Lots returned %d lots", len(got))
	}
	got[0].Qty = 9999
	got[0].Consumed = 5
	again := p.Lots()
	if again[0].Qty != 10 || again[0].Consumed != 0 {
		t.Fatalf("mutating the result of Lots changed the pool: %v", again[0])
	}
	if p.QtyOnHand() != 10 {
		t.Fatalf("qty on hand moved to %d after mutating a copy", p.QtyOnHand())
	}
}

func TestLotAccessorBounds(t *testing.T) {
	p := MustNewPool(FIFO, 8)
	if _, ok := p.Lot(0); ok {
		t.Errorf("Lot(0) on an empty pool reported ok")
	}
	if err := p.Receive(4, 40); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	l, ok := p.Lot(0)
	if !ok || l.Qty != 4 || l.Seq != 1 {
		t.Fatalf("Lot(0) = %v, ok=%v", l, ok)
	}
	if _, ok := p.Lot(-1); ok {
		t.Errorf("Lot(-1) reported ok")
	}
	if _, ok := p.Lot(1); ok {
		t.Errorf("Lot(1) reported ok with one lot held")
	}
}

// ---------------------------------------------------------------------------
// Receive and Consume
// ---------------------------------------------------------------------------

func TestReceiveGuards(t *testing.T) {
	p := MustNewPool(FIFO, 2)
	if err := p.Receive(0, 10); err != ErrBadQty {
		t.Errorf("Receive(0,_) err = %v, want ErrBadQty", err)
	}
	if err := p.Receive(-1, 10); err != ErrBadQty {
		t.Errorf("Receive(-1,_) err = %v, want ErrBadQty", err)
	}
	if err := p.Receive(1, -1); err != ErrBadCost {
		t.Errorf("Receive(_,-1) err = %v, want ErrBadCost", err)
	}
	if p.ReceiptCount() != 0 || p.LotCount() != 0 {
		t.Fatalf("a refused receipt moved the pool: receipts %d, lots %d", p.ReceiptCount(), p.LotCount())
	}
}

func TestPoolFullIsFailClosed(t *testing.T) {
	p := MustNewPool(FIFO, 2)
	if err := p.Receive(1, 10); err != nil {
		t.Fatalf("Receive #1: %v", err)
	}
	if err := p.Receive(1, 20); err != nil {
		t.Fatalf("Receive #2: %v", err)
	}
	before := snapshot(p)
	if err := p.Receive(1, 30); err != ErrPoolFull {
		t.Fatalf("Receive #3 err = %v, want ErrPoolFull", err)
	}
	before.mustMatch(t, p, "a refused receipt")

	// Consuming a whole lot frees a slot, because exhausted lots are
	// dropped. That is the only way the cap ever comes back down, and a
	// realm sizing its cap needs it to be true.
	if _, err := p.Consume(1); err != nil {
		t.Fatalf("Consume: %v", err)
	}
	if p.LotCount() != 1 {
		t.Fatalf("after consuming a whole lot, LotCount = %d, want 1", p.LotCount())
	}
	if err := p.Receive(1, 30); err != nil {
		t.Fatalf("Receive after a slot freed: %v", err)
	}
}

func TestConsumeGuards(t *testing.T) {
	p := MustNewPool(FIFO, 4)
	if _, err := p.Consume(1); err != ErrInsufficient {
		t.Errorf("Consume on an empty pool err = %v, want ErrInsufficient", err)
	}
	if err := p.Receive(5, 50); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	if _, err := p.Consume(0); err != ErrBadQty {
		t.Errorf("Consume(0) err = %v, want ErrBadQty", err)
	}
	if _, err := p.Consume(-1); err != ErrBadQty {
		t.Errorf("Consume(-1) err = %v, want ErrBadQty", err)
	}
	before := snapshot(p)
	if _, err := p.Consume(6); err != ErrInsufficient {
		t.Fatalf("Consume(6) of 5 on hand err = %v, want ErrInsufficient", err)
	}
	before.mustMatch(t, p, "a refused shipment")
}

func TestConsumeSpansLotsAndDropsTheExhaustedOnes(t *testing.T) {
	p := MustNewPool(FIFO, 8)
	if err := p.Receive(7, 10); err != nil { // the inexact lot
		t.Fatalf("Receive: %v", err)
	}
	if err := p.Receive(13, 1000); err != nil { // the residual lot
		t.Fatalf("Receive: %v", err)
	}
	// Ship 10: all 7 of the first lot (cost exactly 10) and 3 of the second
	// (1000*3/13 = 230).
	cogs, err := p.Consume(10)
	if err != nil {
		t.Fatalf("Consume: %v", err)
	}
	if cogs != 10+230 {
		t.Fatalf("cogs = %d, want %d", cogs, 10+230)
	}
	if p.LotCount() != 1 {
		t.Fatalf("LotCount = %d, want 1 (the exhausted lot must be dropped)", p.LotCount())
	}
	l, _ := p.Lot(0)
	if l.Seq != 2 || l.Consumed != 3 {
		t.Fatalf("surviving lot = %v, want the second receipt with 3 consumed", l)
	}
	onHand, err := p.CostOnHand()
	if err != nil {
		t.Fatalf("CostOnHand: %v", err)
	}
	if onHand != 1000-230 {
		t.Fatalf("cost on hand = %d, want %d", onHand, 1000-230)
	}
	mustFoot(t, p, "after a shipment spanning two lots")
}

func TestConsumeEverythingChargesExactlyWhatWasReceived(t *testing.T) {
	for _, m := range []Method{FIFO, LIFO, WAVG} {
		p := MustNewPool(m, 8)
		recv := []struct{ q, c int64 }{{7, 10}, {13, 1000}, {5, 3}}
		totalQ, totalC := int64(0), int64(0)
		for _, r := range recv {
			if err := p.Receive(r.q, r.c); err != nil {
				t.Fatalf("%v Receive(%d,%d): %v", m, r.q, r.c, err)
			}
			totalQ += r.q
			totalC += r.c
		}
		cogs, err := p.Consume(totalQ)
		if err != nil {
			t.Fatalf("%v Consume(%d): %v", m, totalQ, err)
		}
		if cogs != totalC {
			t.Fatalf("%v charged %d for everything, want exactly %d", m, cogs, totalC)
		}
		if p.LotCount() != 0 {
			t.Fatalf("%v left %d lots after consuming everything", m, p.LotCount())
		}
		onHand, err := p.CostOnHand()
		if err != nil || onHand != 0 || p.QtyOnHand() != 0 {
			t.Fatalf("%v after emptying: cost %d (%v), qty %d", m, onHand, err, p.QtyOnHand())
		}
		mustFoot(t, p, "after consuming everything under "+m.String())
	}
}

func TestFIFOAndLIFODifferWhenUnitCostsDiffer(t *testing.T) {
	// Precondition first: the two receipts must have different unit costs,
	// or the methods cannot be distinguished and this test measures nothing.
	q1, c1 := int64(10), int64(100) // 10 each
	q2, c2 := int64(10), int64(300) // 30 each
	if c1*q2 == c2*q1 {
		t.Fatalf("precondition lost: the two receipts have the same unit cost")
	}

	build := func(m Method) *Pool {
		t.Helper()
		p := MustNewPool(m, 8)
		if err := p.Receive(q1, c1); err != nil {
			t.Fatalf("Receive: %v", err)
		}
		if err := p.Receive(q2, c2); err != nil {
			t.Fatalf("Receive: %v", err)
		}
		return p
	}
	fifo, lifo, wavg := build(FIFO), build(LIFO), build(WAVG)

	fc, err := fifo.Consume(10)
	if err != nil {
		t.Fatalf("FIFO Consume: %v", err)
	}
	lc, err := lifo.Consume(10)
	if err != nil {
		t.Fatalf("LIFO Consume: %v", err)
	}
	wc, err := wavg.Consume(10)
	if err != nil {
		t.Fatalf("WAVG Consume: %v", err)
	}
	if fc != 100 {
		t.Errorf("FIFO charged %d for the first 10, want 100 (the earlier, cheaper lot)", fc)
	}
	if lc != 300 {
		t.Errorf("LIFO charged %d for the first 10, want 300 (the later, dearer lot)", lc)
	}
	if wc != 200 {
		t.Errorf("WAVG charged %d for the first 10, want 200 (the average of 400 over 20)", wc)
	}
	if fc == lc || fc == wc || lc == wc {
		t.Fatalf("the three methods did not separate: fifo %d, lifo %d, wavg %d", fc, lc, wc)
	}
	// All three must still foot, which is the point: the methods disagree
	// about timing and agree about totals.
	mustFoot(t, fifo, "FIFO")
	mustFoot(t, lifo, "LIFO")
	mustFoot(t, wavg, "WAVG")
}

func TestOrderIsReceiptOrderExceptUnderLIFO(t *testing.T) {
	for _, m := range []Method{FIFO, LIFO, WAVG} {
		p := MustNewPool(m, 8)
		n := 3
		if m == WAVG {
			n = 1 // WAVG holds one lot by construction
		}
		for i := 0; i < n; i++ {
			if err := p.Receive(1, int64(10*(i+1))); err != nil {
				t.Fatalf("%v Receive: %v", m, err)
			}
		}
		got := p.order()
		if len(got) != p.LotCount() {
			t.Fatalf("%v order() returned %d indices for %d lots", m, len(got), p.LotCount())
		}
		seen := map[int]bool{}
		for _, i := range got {
			if i < 0 || i >= p.LotCount() {
				t.Fatalf("%v order() returned out-of-range index %d", m, i)
			}
			if seen[i] {
				t.Fatalf("%v order() returned index %d twice", m, i)
			}
			seen[i] = true
		}
		if m == LIFO {
			for i, idx := range got {
				if idx != len(got)-1-i {
					t.Fatalf("LIFO order() = %v, want reverse receipt order", got)
				}
			}
		} else {
			for i, idx := range got {
				if idx != i {
					t.Fatalf("%v order() = %v, want receipt order", m, got)
				}
			}
		}
	}
}

func TestWAVGHoldsExactlyOneLot(t *testing.T) {
	p := MustNewPool(WAVG, 8)
	for i := 0; i < 5; i++ {
		if err := p.Receive(int64(i+1), int64(10*(i+1))); err != nil {
			t.Fatalf("Receive #%d: %v", i, err)
		}
		if p.LotCount() != 1 {
			t.Fatalf("after %d receipts WAVG holds %d lots, want 1", i+1, p.LotCount())
		}
	}
	if p.ReceiptCount() != 5 {
		t.Fatalf("ReceiptCount = %d after five receipts, want 5 — merges must still count", p.ReceiptCount())
	}
	// A cap of 1 must still admit every merge, because a merge replaces the
	// lot rather than appending one.
	q := MustNewPool(WAVG, 1)
	for i := 0; i < 5; i++ {
		if err := q.Receive(1, 10); err != nil {
			t.Fatalf("WAVG with maxLots=1 refused merge #%d: %v", i, err)
		}
	}
}

// ---------------------------------------------------------------------------
// the WAVG re-anchor
// ---------------------------------------------------------------------------

func TestWAVGReanchorIsRequiredNotCosmetic(t *testing.T) {
	// The claim under test: resetting Consumed at a receipt is FORCED, and
	// the alternative — keeping the consumed count against the merged
	// quantity and cost — destroys cost. Measured against the alternative
	// rather than asserted, because "required" is the kind of word a reader
	// discounts.
	p := MustNewPool(WAVG, 4)
	if err := p.Receive(10, 100); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	charged, err := p.Consume(4)
	if err != nil {
		t.Fatalf("Consume: %v", err)
	}
	if charged != 40 {
		t.Fatalf("charged %d for 4 of 10 @ 100, want 40", charged)
	}
	cur, _ := p.Lot(0)
	remCost, err := cur.RemainingCost()
	if err != nil {
		t.Fatalf("RemainingCost: %v", err)
	}
	if cur.Consumed != 4 || remCost != 60 {
		t.Fatalf("precondition lost: lot %v has remaining cost %d; the re-anchor must happen on a PARTLY consumed lot or there is nothing to re-anchor", cur, remCost)
	}

	if err := p.Receive(10, 200); err != nil {
		t.Fatalf("Receive #2: %v", err)
	}
	merged, _ := p.Lot(0)
	if merged.Qty != 16 || merged.Cost != 260 || merged.Consumed != 0 {
		t.Fatalf("re-anchored lot = %v, want Qty 16, Cost 260, Consumed 0", merged)
	}
	mustFoot(t, p, "after a WAVG re-anchor on a partly consumed lot")

	// The alternative: merge Qty and Cost from the ORIGINALS and keep
	// Consumed. It is arithmetically well-formed and loses 20 of cost.
	naiveMerged := Lot{Qty: 10 + 10, Cost: 100 + 200, Consumed: 4, Seq: 1}
	if err := naiveMerged.check(); err != nil {
		t.Fatalf("the alternative merge is not even well-formed (%v); the comparison would be unfair", err)
	}
	naiveRem, err := naiveMerged.RemainingCost()
	if err != nil {
		t.Fatalf("RemainingCost: %v", err)
	}
	wantRem, err := merged.RemainingCost()
	if err != nil {
		t.Fatalf("RemainingCost: %v", err)
	}
	if naiveRem == wantRem {
		t.Fatalf("the alternative merge agreed with the re-anchor (%d); this test proves nothing", naiveRem)
	}
	if naiveRem != 240 || wantRem != 260 {
		t.Fatalf("alternative merge carries %d, re-anchor carries %d; want 240 and 260", naiveRem, wantRem)
	}
	// And state the consequence in the pool's own terms: the alternative
	// breaks the cost identity by exactly the amount it destroyed.
	recv, chg := p.ReceivedCost(), p.ChargedCost()
	if recv-chg != wantRem {
		t.Fatalf("cost identity: received %d - charged %d != on hand %d", recv, chg, wantRem)
	}
	if recv-chg-naiveRem != 20 {
		t.Fatalf("the alternative merge's shortfall is %d, want 20", recv-chg-naiveRem)
	}
}

func TestWAVGMergeCanRefuseWhatFIFOAccepts(t *testing.T) {
	// The overflow precondition is a property of the merged pair, so under
	// WAVG it is a property of HISTORY and not only of the arguments. Two
	// receipts that each satisfy it can have a merge that does not.
	half := maxInt64 / 2
	if _, err := NewLot(1, half); err != nil {
		t.Fatalf("precondition lost: a 1-unit lot costing %d is refused on its own (%v)", half, err)
	}
	if _, err := NewLot(2, half+half); err == nil {
		t.Fatalf("precondition lost: the merged pair (2, %d) is accepted, so there is no refusal to observe", half+half)
	}

	// FIFO accepts both, because they stay separate lots.
	f := MustNewPool(FIFO, 4)
	if err := f.Receive(1, half); err != nil {
		t.Fatalf("FIFO Receive #1: %v", err)
	}
	if err := f.Receive(1, half); err != nil {
		t.Fatalf("FIFO Receive #2: %v — the asymmetry claim requires FIFO to accept it", err)
	}
	mustFoot(t, f, "FIFO holding two near-maximal lots")

	// WAVG refuses the second, and leaves the pool exactly as it was.
	w := MustNewPool(WAVG, 4)
	if err := w.Receive(1, half); err != nil {
		t.Fatalf("WAVG Receive #1: %v", err)
	}
	before := snapshot(w)
	if err := w.Receive(1, half); err != ErrOverflow {
		t.Fatalf("WAVG Receive #2 err = %v, want ErrOverflow", err)
	}
	before.mustMatch(t, w, "a refused WAVG merge")
	mustFoot(t, w, "WAVG after a refused merge")
}

// TestCrossFootsHoldOverInterleavings is also where cost neutrality across the
// WAVG re-anchor is exercised at volume: across a re-anchor what holds is not
// telescoping but exact cost neutrality, and the cross-foot is what proves it.
// Its `reanchors` counter is the precondition that the case was actually
// reached, since a trial that never consumed before receiving would re-anchor
// only untouched lots and prove nothing.
func TestCrossFootsHoldOverInterleavings(t *testing.T) {
	for _, m := range []Method{FIFO, LIFO, WAVG} {
		g := newLCG(0xA11CE ^ uint64(m)<<24)
		p := MustNewPool(m, 32)
		receipts, shipments, refusals, reanchors := 0, 0, 0, 0
		for step := 0; step < 2000; step++ {
			if g.intn(2) == 0 {
				// a receipt, deliberately with costs that do not divide
				// evenly by their quantities
				q := 1 + g.intn(9)
				c := g.intn(37)
				partly := false
				if m == WAVG && p.LotCount() == 1 {
					l, _ := p.Lot(0)
					partly = l.Consumed > 0
				}
				if err := p.Receive(q, c); err != nil {
					if err != ErrPoolFull {
						t.Fatalf("%v Receive(%d,%d): %v", m, q, c, err)
					}
					refusals++
				} else {
					receipts++
					if partly {
						reanchors++
					}
				}
			} else {
				onHand := p.QtyOnHand()
				if onHand == 0 {
					continue
				}
				n := 1 + g.intn(onHand)
				if _, err := p.Consume(n); err != nil {
					t.Fatalf("%v Consume(%d) of %d on hand: %v", m, n, onHand, err)
				}
				shipments++
			}
			mustFoot(t, p, m.String()+" interleaving")
		}
		// Preconditions. Without them this is a cross-foot over a pool that
		// may never have been consumed, or — under WAVG — may never have
		// re-anchored on a partly consumed lot, which is the one case the
		// re-anchor exists for.
		if receipts < 100 || shipments < 100 {
			t.Errorf("%v: %d receipts and %d shipments in 2000 steps; the trial is too one-sided to mean anything", m, receipts, shipments)
		}
		if m == WAVG && reanchors < 50 {
			t.Errorf("WAVG: only %d of %d receipts re-anchored a partly consumed lot; cost neutrality across the re-anchor is barely exercised", reanchors, receipts)
		}
		if m != WAVG && refusals == 0 {
			t.Logf("%v: the pool never filled in this trial (%d receipts)", m, receipts)
		}
	}
}

// ---------------------------------------------------------------------------
// the cross-foots themselves
// ---------------------------------------------------------------------------

func TestCrossFootCostReportsItsTerms(t *testing.T) {
	p := MustNewPool(FIFO, 8)
	if err := p.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	if _, err := p.Consume(3); err != nil {
		t.Fatalf("Consume: %v", err)
	}
	recv, chg, onHand, foots := p.CrossFootCost()
	if !foots {
		t.Fatalf("cost cross-foot failed: %d != %d + %d", recv, chg, onHand)
	}
	if recv != 10 || chg != 4 || onHand != 6 {
		t.Fatalf("cost cross-foot = (%d, %d, %d), want (10, 4, 6)", recv, chg, onHand)
	}
	rq, cq, oq, qfoots := p.CrossFootQty()
	if !qfoots || rq != 7 || cq != 3 || oq != 4 {
		t.Fatalf("qty cross-foot = (%d, %d, %d, %v), want (7, 3, 4, true)", rq, cq, oq, qfoots)
	}
}

func TestCrossFootCostFailsWhenTheWalkFails(t *testing.T) {
	// The documented behaviour: foots is false and onHand is zero when a lot
	// fails validation, rather than a partial sum being reported as the
	// inventory value.
	p := MustNewPool(FIFO, 8)
	if err := p.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	p.lots[0].Consumed = 99 // corrupt it: beyond Qty
	if _, err := p.CostOnHand(); err != ErrBadConsumed {
		t.Fatalf("CostOnHand over a corrupt lot err = %v, want ErrBadConsumed", err)
	}
	recv, chg, onHand, foots := p.CrossFootCost()
	if foots {
		t.Fatalf("cost cross-foot footed over a corrupt lot")
	}
	if onHand != 0 {
		t.Fatalf("cost cross-foot reported on hand %d over a failed walk, want 0", onHand)
	}
	if recv != 10 || chg != 0 {
		t.Fatalf("the counters moved: received %d, charged %d", recv, chg)
	}
}

func TestCrossFootQtyIsNotImpliedByCrossFootCost(t *testing.T) {
	// The doc claims both cross-foots are needed because the cost one does
	// not imply the quantity one. Proved by construction rather than
	// argued: a zero-cost lot holding real units is removed, which is
	// invisible to the cost identity and fails the quantity identity.
	//
	// The corruption is applied to the unexported slice directly. No public
	// method can produce this state, which is the point — the cross-foot
	// exists for states no public method produces.
	p := MustNewPool(FIFO, 8)
	if err := p.Receive(10, 100); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	if err := p.Receive(7, 0); err != nil {
		t.Fatalf("Receive of a zero-cost lot: %v", err)
	}
	mustFoot(t, p, "before the corruption")

	p.lots = p.lots[:1] // drop the zero-cost lot, units and all

	if _, _, _, foots := p.CrossFootCost(); !foots {
		t.Fatalf("precondition lost: the cost cross-foot noticed the corruption, so it does not demonstrate the gap")
	}
	rq, cq, oq, qfoots := p.CrossFootQty()
	if qfoots {
		t.Fatalf("the quantity cross-foot footed after 7 units vanished: %d == %d + %d", rq, cq, oq)
	}
	if rq != 17 || cq != 0 || oq != 10 {
		t.Fatalf("qty cross-foot = (%d, %d, %d), want (17, 0, 10)", rq, cq, oq)
	}
}

// ---------------------------------------------------------------------------
// housekeeping
// ---------------------------------------------------------------------------

func TestDropExhaustedIsCostNeutral(t *testing.T) {
	// Cost neutrality is a property of CostAt's exactness at Qty, not of
	// dropExhausted. So the precondition is asserted explicitly: the lot
	// about to be dropped must be exhausted AND must carry exactly zero
	// remaining cost, on a lot whose unit cost is not an integer.
	l := lotInexact(t)
	spent, charged, err := l.Take(l.Qty)
	if err != nil {
		t.Fatalf("Take(all): %v", err)
	}
	if charged != l.Cost {
		t.Fatalf("Take(all) charged %d, want %d", charged, l.Cost)
	}
	if !spent.Exhausted() {
		t.Fatalf("precondition lost: the lot is not exhausted")
	}
	rem, err := spent.RemainingCost()
	if err != nil {
		t.Fatalf("RemainingCost: %v", err)
	}
	if rem != 0 {
		t.Fatalf("precondition lost: the exhausted lot carries %d of cost, so dropping it would destroy value", rem)
	}
	if l.Cost%l.Qty == 0 {
		t.Fatalf("precondition lost: the fixture divides evenly and exactness at Qty is trivial")
	}

	live, err := NewLot(13, 1000)
	if err != nil {
		t.Fatalf("NewLot: %v", err)
	}
	before := []Lot{spent, live}
	sumBefore := int64(0)
	for _, x := range before {
		c, err := x.RemainingCost()
		if err != nil {
			t.Fatalf("RemainingCost: %v", err)
		}
		sumBefore += c
	}
	after := dropExhausted(before)
	if len(after) != 1 || after[0].Qty != 13 {
		t.Fatalf("dropExhausted = %v, want only the live lot", after)
	}
	sumAfter := int64(0)
	for _, x := range after {
		c, err := x.RemainingCost()
		if err != nil {
			t.Fatalf("RemainingCost: %v", err)
		}
		sumAfter += c
	}
	if sumAfter != sumBefore {
		t.Fatalf("dropExhausted changed the carried cost from %d to %d", sumBefore, sumAfter)
	}
}

func TestDropExhaustedKeepsInvalidLots(t *testing.T) {
	// Documented behaviour: an invalid lot survives housekeeping so it keeps
	// failing CostOnHand, rather than being swept out of a pool whose
	// counters still count it.
	bad := Lot{Qty: 7, Cost: 10, Consumed: 99}
	if bad.Valid() {
		t.Fatalf("precondition lost: the fixture is valid")
	}
	if bad.Exhausted() {
		t.Fatalf("an invalid lot reports exhausted")
	}
	out := dropExhausted([]Lot{bad})
	if len(out) != 1 {
		t.Fatalf("dropExhausted swept out an invalid lot; it would vanish from CostOnHand and the counters would not notice")
	}
}

func TestSeqExhaustionIsRefused(t *testing.T) {
	// Unreachable through the public API in any realistic life, and checked
	// because the alternative is two lots sharing a sequence and a silently
	// non-deterministic consumption order.
	p := MustNewPool(FIFO, 4)
	p.nextSeq = maxInt64
	before := snapshot(p)
	if err := p.Receive(1, 10); err != ErrSeqExhausted {
		t.Fatalf("Receive at the sequence ceiling err = %v, want ErrSeqExhausted", err)
	}
	before.mustMatch(t, p, "a receipt refused at the sequence ceiling")
}

func TestReceiveRefusesCounterOverflow(t *testing.T) {
	p := MustNewPool(FIFO, 4)
	p.recvQty = maxInt64 - 1
	before := snapshot(p)
	if err := p.Receive(2, 1); err != ErrOverflow {
		t.Fatalf("Receive at the quantity ceiling err = %v, want ErrOverflow", err)
	}
	before.mustMatch(t, p, "a receipt refused at the quantity ceiling")

	q := MustNewPool(FIFO, 4)
	q.recvCost = maxInt64 - 1
	qbefore := snapshot(q)
	if err := q.Receive(1, 2); err != ErrOverflow {
		t.Fatalf("Receive at the cost ceiling err = %v, want ErrOverflow", err)
	}
	qbefore.mustMatch(t, q, "a receipt refused at the cost ceiling")
}

func TestBadMethodOnAHandBuiltPoolIsRefused(t *testing.T) {
	// A Pool obtained other than through NewPool — a zero value a realm
	// declared rather than constructed — must not transact.
	var p Pool
	if err := p.Receive(1, 10); err != ErrBadMethod {
		t.Errorf("Receive on a zero Pool err = %v, want ErrBadMethod", err)
	}
	if _, err := p.Consume(1); err != ErrBadMethod {
		t.Errorf("Consume on a zero Pool err = %v, want ErrBadMethod", err)
	}
}

// ---------------------------------------------------------------------------
// gaps found by the mutation sweep
//
// Every test below closes a sabotage that tools/test_lots_sabotage.sh ran and
// this file did not catch. They are grouped rather than filed next to their
// subjects so the sweep's own record stays legible: a reader comparing the
// harness to this file can see exactly what the harness bought.
// ---------------------------------------------------------------------------

func TestMethodStringNamesEachMethod(t *testing.T) {
	// TestMethodValidAndString asserts only that a valid method does not name
	// itself "invalid" or "", which leaves the names themselves free —
	// swapping "fifo" and "lifo" passed the whole suite. The names reach a
	// reader through a realm's Render, so a pool costing LIFO while reporting
	// fifo misstates the accounting method with no other symptom anywhere.
	if got := FIFO.String(); got != "fifo" {
		t.Errorf("FIFO.String() = %q, want %q", got, "fifo")
	}
	if got := LIFO.String(); got != "lifo" {
		t.Errorf("LIFO.String() = %q, want %q", got, "lifo")
	}
	if got := WAVG.String(); got != "weighted-average" {
		t.Errorf("WAVG.String() = %q, want %q", got, "weighted-average")
	}
	if got := Method(0).String(); got != "invalid" {
		t.Errorf("Method(0).String() = %q, want %q", got, "invalid")
	}
}

func TestTheOverflowPreconditionDoesNotDependOnConsumption(t *testing.T) {
	// check's last term bounds Cost*k for every k in [0, Qty], because k is
	// Consumed at one call site and Consumed+n at another. Checking it against
	// Consumed instead of Qty passes on a fresh lot and still lets Cost*Qty
	// overflow later — and the worse half is that a lot could then become
	// invalid merely by being consumed, which strands every unit left in it:
	// CostOnHand would start erroring on a pool whose arithmetic had been
	// fine, with no receipt in between to blame.
	const qty = int64(3)
	l, err := NewLot(qty, maxInt64/qty)
	if err != nil {
		t.Fatalf("NewLot at exactly the overflow bound: %v", err)
	}
	for k := int64(0); k <= qty; k++ {
		l.Consumed = k
		if !l.Valid() {
			t.Fatalf("a lot at exactly the bound became invalid at consumed %d: %v", k, l.check())
		}
		if _, err := l.CostAt(qty); err != nil {
			t.Fatalf("CostAt(%d) at consumed %d: %v", qty, k, err)
		}
	}
	// The positive control. Without it the loop above also passes when the
	// term is deleted outright, so it would be measuring the absence of a
	// check rather than the position of a bound.
	over := Lot{Qty: qty, Cost: maxInt64/qty + 1}
	for k := int64(0); k <= qty; k++ {
		over.Consumed = k
		if err := over.check(); err != ErrOverflow {
			t.Fatalf("a lot one over the bound at consumed %d: err = %v, want ErrOverflow", k, err)
		}
	}
}

func TestNewLotReturnsTheZeroLotOnRejection(t *testing.T) {
	// A constructor that returns the half-built value alongside its error
	// hands a caller who ignored the error a lot whose fields look
	// deliberate — Lot{Qty: 2, Cost: maxInt64} reads as a real receipt. The
	// zero Lot does not: it fails Valid, so every method refuses it.
	for _, c := range []struct {
		qty, cost int64
		want      error
	}{
		{0, 10, ErrBadQty},
		{-1, 10, ErrBadQty},
		{10, -1, ErrBadCost},
		{2, maxInt64, ErrOverflow},
	} {
		l, err := NewLot(c.qty, c.cost)
		if err != c.want {
			t.Errorf("NewLot(%d, %d) err = %v, want %v", c.qty, c.cost, err, c.want)
			continue
		}
		if l != (Lot{}) {
			t.Errorf("NewLot(%d, %d) was rejected and returned %v, want the zero Lot", c.qty, c.cost, l)
		}
		if l.Valid() {
			t.Errorf("NewLot(%d, %d) returned a valid lot alongside %v", c.qty, c.cost, err)
		}
	}
}

func TestTakeIsBoundedByWhatRemainsNotByWhatWasReceived(t *testing.T) {
	// Take's overdraw bound is Remaining, not Qty. Bounding it by Qty lets a
	// partly-consumed lot be overdrawn: the take is accepted, Consumed passes
	// Qty, and the lot is invalid *afterwards* — which check cannot catch,
	// because it runs on entry and not on exit.
	l := lotInexact(t) // 7 units at 10
	l, _, err := l.Take(4)
	if err != nil {
		t.Fatalf("Take(4): %v", err)
	}
	if l.Remaining() != 3 || l.Qty != 7 {
		t.Fatalf("precondition lost: %d remaining of qty %d, want 3 of 7", l.Remaining(), l.Qty)
	}
	// 4 is within Qty and beyond Remaining — the gap the wrong bound opens.
	// 7 is at Qty exactly, which is the boundary a clamp would accept.
	for _, n := range []int64{4, 7} {
		if _, _, err := l.Take(n); err != ErrInsufficient {
			t.Fatalf("Take(%d) with 3 remaining err = %v, want ErrInsufficient", n, err)
		}
	}
	if _, _, err := l.Take(3); err != nil {
		t.Fatalf("Take(3) with exactly 3 remaining: %v", err)
	}
}

func TestTheCumulativeAccessorsAreNotEachOther(t *testing.T) {
	// The cross-foots read the unexported counters directly, so they hold
	// even when an accessor returns the wrong one of them. A realm posts its
	// journal lines from the accessors, so ConsumedQty returning recvQty
	// balances every cross-foot in this file and still posts a wrong number
	// into a ledger. The four values are deliberately all distinct here;
	// 7 units at 10 with 3 shipped charges 10*3/7 == 4.
	p := MustNewPool(FIFO, 4)
	if err := p.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	charged, err := p.Consume(3)
	if err != nil {
		t.Fatalf("Consume: %v", err)
	}
	if charged != 4 {
		t.Fatalf("precondition lost: Consume(3) charged %d, want 4; the accessors below are no longer distinguishable", charged)
	}
	for _, c := range []struct {
		what      string
		got, want int64
	}{
		{"ReceivedQty", p.ReceivedQty(), 7},
		{"ConsumedQty", p.ConsumedQty(), 3},
		{"ReceivedCost", p.ReceivedCost(), 10},
		{"ChargedCost", p.ChargedCost(), 4},
		{"ReceiptCount", p.ReceiptCount(), 1},
		{"QtyOnHand", p.QtyOnHand(), 4},
	} {
		if c.got != c.want {
			t.Errorf("%s() = %d, want %d", c.what, c.got, c.want)
		}
	}
	if p.LotCount() != 1 {
		t.Errorf("LotCount() = %d, want 1", p.LotCount())
	}
	mustFoot(t, p, "one receipt and one partial shipment")
}

func TestAFailedConsumeLeavesThePoolUntouched(t *testing.T) {
	// Two sabotages hide behind one another here and this test refuses both:
	// staging the walk on p.lots itself rather than on a copy, and ignoring
	// the error from a mid-walk Take. Either one needs a shipment that
	// succeeds on an earlier lot and fails on a later one, which needs a lot
	// that is invalid but still *reports* units available — exactly what
	// dropExhausted deliberately keeps (TestDropExhaustedKeepsInvalidLots).
	p := MustNewPool(FIFO, 4)
	if err := p.Receive(5, 50); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	bad := Lot{Qty: 4, Cost: maxInt64, Seq: 2}
	if bad.Valid() {
		t.Fatalf("precondition lost: %v is valid, so the walk will not fail on it", bad)
	}
	if bad.Remaining() != 4 {
		t.Fatalf("precondition lost: %v reports %d remaining, so the walk will skip it instead of failing on it", bad, bad.Remaining())
	}
	p.lots = append(p.lots, bad)
	if p.QtyOnHand() != 9 {
		t.Fatalf("precondition lost: QtyOnHand is %d, want 9; Consume(9) must get past the entry guard to reach the bad lot", p.QtyOnHand())
	}

	before := snapshot(p)
	charged, err := p.Consume(9)
	if err != ErrOverflow {
		t.Fatalf("Consume(9) across a good lot and an overflowing one err = %v, want ErrOverflow", err)
	}
	if charged != 0 {
		t.Errorf("a refused Consume charged %d, want 0", charged)
	}
	before.mustMatch(t, p, "a shipment that failed on the second lot")
}

func TestConsumeSkipsALotWithNothingAvailable(t *testing.T) {
	// Consume's `avail <= 0 { continue }` has to hold in both directions, and
	// both are reachable only on a hand-built pool: a lot with exactly zero
	// remaining (valid and exhausted, which dropExhausted removes only
	// *after* a shipment) and one with negative remaining (invalid, which
	// dropExhausted keeps on purpose). Not skipping either turns a legitimate
	// shipment into ErrBadQty, because take would be 0 or negative.
	p := MustNewPool(FIFO, 4)
	spent := Lot{Qty: 4, Cost: 40, Consumed: 4, Seq: 1}
	spoiled := Lot{Qty: 4, Cost: 40, Consumed: 9, Seq: 2}
	if !spent.Valid() || spent.Remaining() != 0 {
		t.Fatalf("precondition lost: %v is not a valid exhausted lot (%d remaining)", spent, spent.Remaining())
	}
	if spoiled.Valid() || spoiled.Remaining() >= 0 {
		t.Fatalf("precondition lost: %v is not an invalid lot with negative remaining (%d)", spoiled, spoiled.Remaining())
	}
	p.lots = []Lot{spent, spoiled}
	p.nextSeq = 3
	if err := p.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	if p.QtyOnHand() != 2 {
		t.Fatalf("precondition lost: QtyOnHand is %d, want 2 (0 + -5 + 7)", p.QtyOnHand())
	}

	want := lotInexact(t)
	_, wantCharge, err := want.Take(2)
	if err != nil {
		t.Fatalf("Take(2) on the reference lot: %v", err)
	}
	charged, err := p.Consume(2)
	if err != nil {
		t.Fatalf("Consume(2) over two unavailable lots and one live one: %v", err)
	}
	if charged != wantCharge {
		t.Errorf("charged %d, want %d — the shipment must come entirely out of the live lot", charged, wantCharge)
	}
	// The exhausted lot is swept, the invalid one is not, and the live one
	// stays. The cross-foots are deliberately not asserted: this pool was
	// hand-built with lots the counters never saw, so they cannot foot, which
	// is itself the thing TestCrossFootsHoldOverInterleavings is for.
	if p.LotCount() != 2 {
		t.Fatalf("LotCount() = %d, want 2", p.LotCount())
	}
	if p.lots[0] != spoiled {
		t.Errorf("lot 0 is %v, want the untouched invalid lot %v", p.lots[0], spoiled)
	}
}

func TestConsumeReturnsTheShipmentNotTheRunningTotal(t *testing.T) {
	// Consume returns what *this* shipment cost; ChargedCost returns what
	// every shipment has cost. Returning the pool counter instead is right on
	// the first shipment and wrong on every one after it, so a single-shipment
	// test cannot see it — which is why the two numbers are asserted to differ
	// before they are asserted at all.
	p := MustNewPool(FIFO, 4)
	if err := p.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	first, err := p.Consume(3)
	if err != nil {
		t.Fatalf("first Consume: %v", err)
	}
	second, err := p.Consume(3)
	if err != nil {
		t.Fatalf("second Consume: %v", err)
	}
	// 10*3/7 == 4 and 10*6/7 - 10*3/7 == 8 - 4 == 4.
	if first != 4 || second != 4 {
		t.Fatalf("shipments charged %d and %d, want 4 and 4", first, second)
	}
	if p.ChargedCost() != 8 {
		t.Fatalf("ChargedCost() = %d, want 8", p.ChargedCost())
	}
	if second == p.ChargedCost() {
		t.Fatalf("precondition lost: the shipment and the running total are both %d, so returning either one passes", second)
	}
}

func TestCrossFootCostCanFailOnTheIdentity(t *testing.T) {
	// TestCrossFootCostFailsWhenTheWalkFails covers the error path, where
	// foots is false because CostOnHand could not answer. The identity itself
	// — received == charged + on hand — was never observed false, so asserting
	// it as a constant passed. Here the walk succeeds and the identity is the
	// only thing that can fail.
	p := MustNewPool(FIFO, 4)
	if err := p.Receive(10, 100); err != nil {
		t.Fatalf("first Receive: %v", err)
	}
	if err := p.Receive(5, 60); err != nil {
		t.Fatalf("second Receive: %v", err)
	}
	mustFoot(t, p, "two receipts, nothing shipped")

	// Lose a lot without touching a counter — the one failure mode a
	// cross-foot exists to detect, and not reachable through the public API.
	p.lots = p.lots[:1]
	if _, err := p.CostOnHand(); err != nil {
		t.Fatalf("precondition lost: CostOnHand errors (%v), so the error path would be under test rather than the identity", err)
	}
	recv, chg, onHand, foots := p.CrossFootCost()
	if foots {
		t.Fatalf("the cost cross-foot held after a lot went missing: received %d, charged %d, on hand %d", recv, chg, onHand)
	}
	if recv != 160 || chg != 0 || onHand != 100 {
		t.Errorf("terms are (%d, %d, %d), want (160, 0, 100)", recv, chg, onHand)
	}
}

func TestMaxInt64IsTheInt64Maximum(t *testing.T) {
	// maxInt64 is a hand-written literal and every overflow guard in this
	// package divides by it or subtracts from it. A wrong value is caught by
	// nothing else here: the guards still fire, consistently, at the wrong
	// place. Pinned by behaviour rather than by a second copy of the literal,
	// which would prove only that the two copies agree.
	v := maxInt64
	if v <= 0 {
		t.Fatalf("maxInt64 = %d is not positive", v)
	}
	if v+1 >= 0 {
		t.Fatalf("maxInt64 = %d does not wrap when incremented, so it is below the int64 maximum", v)
	}
}

// ---------------------------------------------------------------------------
// gaps found by the audit
//
// The mutation sweep above and the audit were run over the same source hours
// apart and found different things, which is the pairing CLAUDE.md records for
// onyx/r/assets: an audit establishes that the code is right, a sweep
// establishes that the tests would notice if it stopped being right. Neither
// of the two below was reachable by the sweep — the first because the term it
// would sabotage did not exist, the second because the term it did sabotage is
// caught everywhere the accessor is right.
// ---------------------------------------------------------------------------

func TestConsumeRefusesCounterOverflow(t *testing.T) {
	// The mirror of TestReceiveRefusesCounterOverflow, and it exists because
	// the audit found Consume's two commit-time adds were the only running
	// sums in the package with no guard in front of them — justified by an
	// invariant rather than checked. The invariant is real; the point is that
	// it is a claim about the current call graph, and this is what would
	// notice if an edit broke it. Both ceilings are reached by writing the
	// unexported counter directly, the same device the Receive test uses: no
	// caller can reach this state, and a later edit to Receive could.
	p := MustNewPool(FIFO, 4)
	if err := p.Receive(5, 50); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	p.consQty = maxInt64 - 1
	before := snapshot(p)
	if p.QtyOnHand() < 2 {
		t.Fatalf("precondition lost: %d on hand, so Consume(2) would be refused by the sizing guard instead", p.QtyOnHand())
	}
	charged, err := p.Consume(2)
	if err != ErrOverflow {
		t.Fatalf("Consume at the consumed-quantity ceiling err = %v, want ErrOverflow", err)
	}
	if charged != 0 {
		t.Errorf("a refused Consume charged %d, want 0", charged)
	}
	before.mustMatch(t, p, "a shipment refused at the consumed-quantity ceiling")

	q := MustNewPool(FIFO, 4)
	if err := q.Receive(7, 10); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	q.chgCost = maxInt64 - 1
	qbefore := snapshot(q)
	charged, err = q.Consume(3)
	if err != ErrOverflow {
		t.Fatalf("Consume at the charged-cost ceiling err = %v, want ErrOverflow", err)
	}
	if charged != 0 {
		t.Errorf("a refused Consume charged %d, want 0", charged)
	}
	qbefore.mustMatch(t, q, "a shipment refused at the charged-cost ceiling")
}

func TestReceiptCountOnAZeroPoolIsZero(t *testing.T) {
	// nextSeq is 1 on a constructed pool, so the unclamped `nextSeq - 1`
	// reported MINUS ONE RECEIPT on a Pool a realm declared rather than built.
	// Nothing here read it on a zero pool — every other assertion is on a
	// constructed one — and the sabotage harness could not see it either,
	// because its case mutates the `- 1` term and any constructed-pool test
	// catches that. An accessor measured only where it is right is not
	// measured.
	var zero Pool
	if got := zero.ReceiptCount(); got != 0 {
		t.Errorf("a zero Pool reports %d receipts, want 0", got)
	}
	// The controls, so the clamp cannot be a constant: the count must still
	// move with the receipts on a pool that has any.
	p := MustNewPool(FIFO, 4)
	if got := p.ReceiptCount(); got != 0 {
		t.Fatalf("a fresh pool reports %d receipts, want 0", got)
	}
	if err := p.Receive(5, 50); err != nil {
		t.Fatalf("Receive: %v", err)
	}
	if got := p.ReceiptCount(); got != 1 {
		t.Errorf("after one receipt the pool reports %d, want 1", got)
	}
	if err := p.Receive(5, 60); err != nil {
		t.Fatalf("second Receive: %v", err)
	}
	if got := p.ReceiptCount(); got != 2 {
		t.Errorf("after two receipts the pool reports %d, want 2", got)
	}
}

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

// poolState is a snapshot used to assert that a refused operation left the
// pool untouched. An error return does not revert a Gno transaction, so "the
// pool is unchanged on error" is a property that has to be tested rather than
// inherited from the runtime.
type poolState struct {
	lots     []Lot
	nextSeq  int64
	recvQty  int64
	recvCost int64
	consQty  int64
	chgCost  int64
}

func snapshot(p *Pool) poolState {
	cp := make([]Lot, len(p.lots))
	copy(cp, p.lots)
	return poolState{
		lots: cp, nextSeq: p.nextSeq,
		recvQty: p.recvQty, recvCost: p.recvCost,
		consQty: p.consQty, chgCost: p.chgCost,
	}
}

func (s poolState) mustMatch(t *testing.T, p *Pool, what string) {
	t.Helper()
	if len(s.lots) != len(p.lots) {
		t.Fatalf("%s changed the lot count from %d to %d", what, len(s.lots), len(p.lots))
	}
	for i := range s.lots {
		if s.lots[i] != p.lots[i] {
			t.Fatalf("%s changed lot %d from %v to %v", what, i, s.lots[i], p.lots[i])
		}
	}
	if s.nextSeq != p.nextSeq {
		t.Fatalf("%s moved nextSeq from %d to %d", what, s.nextSeq, p.nextSeq)
	}
	if s.recvQty != p.recvQty || s.recvCost != p.recvCost {
		t.Fatalf("%s moved the received counters from (%d,%d) to (%d,%d)", what, s.recvQty, s.recvCost, p.recvQty, p.recvCost)
	}
	if s.consQty != p.consQty || s.chgCost != p.chgCost {
		t.Fatalf("%s moved the consumed counters from (%d,%d) to (%d,%d)", what, s.consQty, s.chgCost, p.consQty, p.chgCost)
	}
}

// mustFoot asserts both cross-foots, because the cost one does not imply the
// quantity one. See TestCrossFootQtyIsNotImpliedByCrossFootCost.
func mustFoot(t *testing.T, p *Pool, what string) {
	t.Helper()
	recv, chg, onHand, foots := p.CrossFootCost()
	if !foots {
		t.Fatalf("%s: cost cross-foot failed, received %d != charged %d + on hand %d", what, recv, chg, onHand)
	}
	rq, cq, oq, qfoots := p.CrossFootQty()
	if !qfoots {
		t.Fatalf("%s: qty cross-foot failed, received %d != consumed %d + on hand %d", what, rq, cq, oq)
	}
}
