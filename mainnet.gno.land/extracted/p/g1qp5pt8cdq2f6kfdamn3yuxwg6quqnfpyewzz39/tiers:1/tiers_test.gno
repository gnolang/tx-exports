package tiers

import (
	"testing"
)

// Every fixture here asserts its own preconditions before asserting the
// property it is named for, and two things specific to this package decide
// how the suite is shaped.
//
// First, the headline claim — the slices add up to the amount — is the
// weakest assertion available over this package. `p/statements`' sabotage
// harness measured the same shape two products earlier: over a chart drawn
// from a `journal.Book`, `A = L + Q + NI` reduces to
// `totalDebits == totalCredits`, which the Book enforces on every Post, so an
// account misfiled into the wrong same-side bucket still balanced and every
// cross-foot was blind to it. `sum(SliceAt) == amount` is that shape exactly:
// **moving mass between adjacent slices preserves the sum.**
// [TestTheCrossFootIsBlindToAMisfiledSlice] measures that blindness rather
// than assuming it, and every partition claim below is asserted against the
// slice vector, never against the sum.
//
// Second, the edge comparisons are tested one at a time. A schedule with two
// edges has two `amount < edge` decisions and a single fixture that straddles
// both cannot say which of them is wrong.
//
// Where a number in the package doc came from a figure this suite computes,
// the suite computes it: the no-cliff bound, the per-slice-floor
// counterexample, the `check` comparison count and the one-tier agreement with
// `p/nt/grc721/royalty` are all asserted here rather than asserted in prose.

// ---------------------------------------------------------------------------
// fixtures
// ---------------------------------------------------------------------------

// std is the schedule the package doc uses in its example: 1% on the first
// 1000, 2.5% on the next 4000, 5% above 5000.
func std(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{1000, 5000}, []int64{100, 250, 500})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.NumTiers() != 3 {
		t.Fatalf("precondition lost: NumTiers = %d, want 3", s.NumTiers())
	}
	return s
}

// flat is the one-tier schedule: no edges, 2.5% on everything. It is the
// degenerate case the package doc claims subsumes p/nt/grc721/royalty's
// arithmetic, and it is a *valid* schedule here where p/aging refuses its own
// one-bucket analogue.
func flat(t *testing.T) Schedule {
	t.Helper()
	s, err := New(nil, []int64{250})
	if err != nil {
		t.Fatalf("New(nil, {250}): %v", err)
	}
	if s.NumTiers() != 1 {
		t.Fatalf("precondition lost: NumTiers = %d, want 1", s.NumTiers())
	}
	if len(s.Edges()) != 0 {
		t.Fatalf("precondition lost: a one-tier schedule has %d edges", len(s.Edges()))
	}
	return s
}

// topRate is the no-cliff probe: nothing on the first 100, 100% above it. The
// cliff formula and the graduated formula disagree by 100 at the edge, which is
// the largest disagreement any schedule can produce at a single edge.
func topRate(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{100}, []int64{0, RateScale})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.Rates()[1] != RateScale {
		t.Fatalf("precondition lost: the top rate is %d, not RateScale, so the cliff gap is not maximal", s.Rates()[1])
	}
	return s
}

// flatHalf is the schedule the per-slice floor misbehaves under: one edge at
// 1, the same 50% either side. Its rates are EQUAL, which is what makes it the
// right probe — the charge differs from the one-floor-at-the-end form even
// though the price is the same on both sides of the edge, so a difference
// cannot be attributed to the schedule being graduated at all.
func flatHalf(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{1}, []int64{5000, 5000})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.Rates()[0] != s.Rates()[1] {
		t.Fatalf("precondition lost: flatHalf's rates differ, so a change in charge could be a change in price")
	}
	return s
}

// discount is a FALLING schedule: 5% on the first 100, 1% above it. It is a
// volume discount, and p/aging would refuse it outright. It exists as a
// fixture so that the acceptance is exercised by the arithmetic tests and not
// only asserted once in TestNewAcceptsAFallingSchedule.
func discount(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{100}, []int64{500, 100})
	if err != nil {
		t.Fatalf("New rejected a falling schedule: %v", err)
	}
	if s.Rates()[1] >= s.Rates()[0] {
		t.Fatalf("precondition lost: discount's rates do not fall")
	}
	return s
}

// notConst launders a constant through a variable so that an expression using
// it is evaluated at RUN time, where int64 silently wraps, instead of at
// COMPILE time, where an overflowing constant expression is a hard error.
//
// Two tests below need a product that genuinely wraps, as the discriminator
// proving the 128-bit path in chargeSlice is doing work rather than restating
// an identity. Written with bare constants they do not compile at all:
//
//	tiers_test.gno:1120:13: maxInt64 * bps (constant 2305843009213693951750
//	    of type int64) overflows int64 (code=gnoTypeCheckError)
//	tiers_test.gno:1144:11: (maxInt64 - 5000) * 500 (constant
//	    4611686018427385403500 of type int64) overflows int64
//
// That was measured, not predicted -- it is the first thing this suite did.
// A compile error is a different outcome from the one being measured, and it
// is the failure mode that would have been mistaken for "the test is wrong"
// rather than "the test cannot be written that way".
//
// The wrapped values are stated here because each assertion is a !=, and a !=
// against an unknown is satisfied by accident. Computed independently:
// maxInt64*250 wraps to -250 and truncates to 0, against a true 230584300921369395;
// (maxInt64-5000)*500 wraps to -250, against a true 461168601842738540.
// Both differ, so both discriminators discriminate.
func notConst(v int64) int64 { return v }

func eqSlice(a, b []int64) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// constants
// ---------------------------------------------------------------------------

func TestConstantsAreTheDocumentedValues(t *testing.T) {
	// The package doc quotes these figures in its bounds argument, and a bound
	// stated in prose beside a constant nobody checked is the defect this
	// project has shipped more than once.
	if RateScale != 10000 {
		t.Errorf("RateScale = %d, want 10000; every rate in every doc comment is in basis points", RateScale)
	}
	if MaxTiers != 16 {
		t.Errorf("MaxTiers = %d, want 16", MaxTiers)
	}
	if maxInt64 != 9223372036854775807 {
		t.Errorf("maxInt64 = %d", maxInt64)
	}
	// The doc's `check` cost, with its decomposition rather than only its
	// total: two leading comparisons, two for the first-edge pair, one per
	// adjacent edge pair, and two per rate.
	want := 2 + 2 + (MaxTiers - 2) + 2*MaxTiers
	if want != 50 {
		t.Errorf("check's worst case decomposes to %d, but the package doc says 50", want)
	}
	// And the doc's claim about the 128-bit path: at most one multiply and one
	// divide per tier.
	if MaxTiers != 16 {
		t.Errorf("the doc says at most 16 128-bit multiplications; MaxTiers is %d", MaxTiers)
	}
}

// ---------------------------------------------------------------------------
// New and check
// ---------------------------------------------------------------------------

func TestNewRejects(t *testing.T) {
	sixteenEdges := make([]int64, MaxTiers)
	seventeenRates := make([]int64, MaxTiers+1)
	for i := range sixteenEdges {
		sixteenEdges[i] = int64(i + 1)
	}

	cases := []struct {
		name  string
		edges []int64
		rates []int64
		want  error
	}{
		// Each row names the ONE clause it is aimed at. A case that could be
		// rejected by two clauses tells a reader nothing about either.
		{"too many edges", sixteenEdges, seventeenRates, ErrBadTierCount},
		{"nil rates", []int64{10}, nil, ErrBadRateCount},
		{"one rate too few", []int64{10, 20}, []int64{0, 0}, ErrBadRateCount},
		{"one rate too many", []int64{10, 20}, []int64{0, 0, 0, 0}, ErrBadRateCount},
		{"no edges and no rates", nil, nil, ErrBadRateCount},
		{"no edges and two rates", nil, []int64{0, 0}, ErrBadRateCount},
		// The first edge, which is p/aging's finding Y2. Both of these are
		// here because `< 0` would accept the first and reject the second, and
		// that was the shipped defect.
		{"first edge zero", []int64{0, 10}, []int64{0, 0, 0}, ErrBadEdges},
		{"first edge negative", []int64{-5, 10}, []int64{0, 0, 0}, ErrBadEdges},
		{"only edge is zero", []int64{0}, []int64{0, 0}, ErrBadEdges},
		{"equal adjacent edges", []int64{10, 10}, []int64{0, 0, 0}, ErrBadEdges},
		{"decreasing edges", []int64{10, 5}, []int64{0, 0, 0}, ErrBadEdges},
		{"decreasing at the third edge", []int64{10, 20, 15}, []int64{0, 0, 0, 0}, ErrBadEdges},
		{"negative rate", []int64{10}, []int64{-1, 0}, ErrBadRate},
		{"rate above RateScale", []int64{10}, []int64{0, RateScale + 1}, ErrBadRate},
		{"negative rate in a one-tier schedule", nil, []int64{-1}, ErrBadRate},
	}
	for _, c := range cases {
		s, err := New(c.edges, c.rates)
		if err != c.want {
			t.Errorf("%s: New = %v, want %v", c.name, err, c.want)
		}
		if s.Valid() {
			t.Errorf("%s: New returned a schedule that reports Valid", c.name)
		}
		if s.NumTiers() != 0 {
			t.Errorf("%s: rejected schedule reports NumTiers = %d, want 0", c.name, s.NumTiers())
		}
		// And it must be the ZERO Schedule, not merely an invalid one. The two
		// assertions above cannot tell those apart, and that is not an
		// oversight in them — it is structural. New rejects by returning
		// `Schedule{}, err`; the half-built alternative, `return s, err`, hands
		// back the very schedule check() just refused, so it reports
		// `Valid() == false` and `NumTiers() == 0` for exactly the same reason
		// the zero value does. Invalidity is what the two sides SHARE, so an
		// assertion about invalidity is satisfied by both.
		//
		// The sabotage harness found this: `New: a rejected schedule is
		// returned half-built beside its error` read UNCAUGHT over a suite of
		// 40 tests. The discriminating predicate already existed, correctly
		// written, in TestZeroScheduleIsInertAndLoud — aimed at a directly
		// declared `var z Schedule` rather than at a New return, so it sat one
		// call short of the path that needed it. The hazard is real and not
		// cosmetic: Edges() and Rates() would then answer about a schedule the
		// package declined to build, and they are the two methods that do not
		// route through check().
		if len(s.Edges()) != 0 || len(s.Rates()) != 0 {
			t.Errorf("%s: rejected schedule carries %d edges and %d rates, want the zero value",
				c.name, len(s.Edges()), len(s.Rates()))
		}
	}
}

func TestNewAcceptsBoundaries(t *testing.T) {
	fifteen := make([]int64, MaxTiers-1)
	for i := range fifteen {
		fifteen[i] = int64(i + 1)
	}
	sixteenRates := make([]int64, MaxTiers)

	cases := []struct {
		name  string
		edges []int64
		rates []int64
		tiers int
	}{
		{"the smallest schedule: no edges, one rate", nil, []int64{0}, 1},
		{"an empty non-nil edge slice is the same thing", []int64{}, []int64{0}, 1},
		{"the smallest legal first edge", []int64{1}, []int64{0, 0}, 2},
		{"rate 0 and rate RateScale together", []int64{1}, []int64{0, RateScale}, 2},
		{"RateScale on every tier", []int64{1, 2}, []int64{RateScale, RateScale, RateScale}, 3},
		{"the largest schedule", fifteen, sixteenRates, MaxTiers},
		{"an edge at maxInt64", []int64{maxInt64}, []int64{0, 0}, 2},
	}
	for _, c := range cases {
		s, err := New(c.edges, c.rates)
		if err != nil {
			t.Errorf("%s: New = %v, want nil", c.name, err)
			continue
		}
		if !s.Valid() {
			t.Errorf("%s: New returned nil error but the schedule is not Valid", c.name)
		}
		if s.NumTiers() != c.tiers {
			t.Errorf("%s: NumTiers = %d, want %d", c.name, s.NumTiers(), c.tiers)
		}
	}
}

func TestNewAcceptsAFallingSchedule(t *testing.T) {
	// The deliberate difference from p/aging, which refuses this. Both of its
	// reasons are stated in its own doc and neither transfers: a falling loss
	// rate is a domain error, and its exact-rational monotonicity needs the
	// ordering because an obligation can cross into a cheaper bucket. Nothing
	// crosses into anything here.
	//
	// This test is the one that fails if that check is ever copied across, and
	// it asserts the arithmetic as well as the acceptance, because a check
	// could be "removed" by being made vacuous.
	s := discount(t)
	ch, err := s.Charge(200)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	// 5% of the first 100 is 5; 1% of the next 100 is 1.
	if ch != 6 {
		t.Errorf("Charge(200) on a falling schedule = %d, want 6", ch)
	}
	// And the marginal rate genuinely falls, so the schedule is being read as
	// a discount and not quietly sorted.
	lo, err := s.MarginalRate(0)
	if err != nil {
		t.Fatalf("MarginalRate(0): %v", err)
	}
	hi, err := s.MarginalRate(100)
	if err != nil {
		t.Fatalf("MarginalRate(100): %v", err)
	}
	if lo != 500 || hi != 100 {
		t.Errorf("MarginalRate(0), MarginalRate(100) = %d, %d; want 500, 100", lo, hi)
	}
}

func TestNewCopiesItsInputs(t *testing.T) {
	edges := []int64{1000, 5000}
	rates := []int64{100, 250, 500}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	before, err := s.Charge(7000)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	// Mutate the caller's slices into something `check` would have refused.
	edges[0] = 0
	edges[1] = -1
	rates[0] = RateScale * 99
	if !s.Valid() {
		t.Fatalf("mutating the caller's slices invalidated the schedule; New did not copy")
	}
	after, err := s.Charge(7000)
	if err != nil {
		t.Fatalf("Charge after mutation: %v", err)
	}
	if after != before {
		t.Errorf("Charge changed from %d to %d after the caller mutated its own slices", before, after)
	}
}

func TestEdgesAndRatesReturnCopies(t *testing.T) {
	s := std(t)
	e := s.Edges()
	r := s.Rates()
	e[0] = 0
	r[0] = RateScale * 99
	if !s.Valid() {
		t.Fatalf("mutating an accessor's result invalidated the schedule")
	}
	if got := s.Edges(); got[0] != 1000 {
		t.Errorf("Edges()[0] = %d after the first copy was mutated, want 1000", got[0])
	}
	if got := s.Rates(); got[0] != 100 {
		t.Errorf("Rates()[0] = %d after the first copy was mutated, want 100", got[0])
	}
}

func TestZeroScheduleIsInvalidWithErrBadRateCount(t *testing.T) {
	// The specific error matters here in a way it does not in p/aging. There,
	// the zero value has no edges and no edges is illegal, so ErrBadBucketCount
	// rejects it. Here no edges is LEGAL — it is the one-tier flat schedule —
	// so the only thing standing between the zero Schedule and a working
	// one-tier schedule is the rate count. check's doc claims exactly that,
	// and this asserts it rather than accepting any error.
	var z Schedule
	if err := z.check(); err != ErrBadRateCount {
		t.Errorf("zero Schedule check = %v, want ErrBadRateCount", err)
	}
}

func TestZeroScheduleIsInertAndLoud(t *testing.T) {
	var z Schedule
	if z.Valid() {
		t.Error("the zero Schedule reports Valid")
	}
	if z.NumTiers() != 0 {
		t.Errorf("the zero Schedule reports NumTiers = %d; 1 would be indistinguishable from the flat schedule", z.NumTiers())
	}
	if len(z.Edges()) != 0 || len(z.Rates()) != 0 {
		t.Errorf("the zero Schedule has %d edges and %d rates", len(z.Edges()), len(z.Rates()))
	}
	if _, err := z.TierOf(5); err != ErrBadRateCount {
		t.Errorf("TierOf on the zero Schedule = %v, want ErrBadRateCount", err)
	}
	if _, err := z.MarginalRate(5); err != ErrBadRateCount {
		t.Errorf("MarginalRate on the zero Schedule = %v, want ErrBadRateCount", err)
	}
	if _, err := z.SliceAt(5); err != ErrBadRateCount {
		t.Errorf("SliceAt on the zero Schedule = %v, want ErrBadRateCount", err)
	}
	if _, err := z.ChargeByTier(5); err != ErrBadRateCount {
		t.Errorf("ChargeByTier on the zero Schedule = %v, want ErrBadRateCount", err)
	}
	if _, err := z.Charge(5); err != ErrBadRateCount {
		t.Errorf("Charge on the zero Schedule = %v, want ErrBadRateCount", err)
	}
	if _, _, _, err := z.TierRange(0); err != ErrBadRateCount {
		t.Errorf("TierRange on the zero Schedule = %v, want ErrBadRateCount", err)
	}
}

// ---------------------------------------------------------------------------
// TierOf and TierRange
// ---------------------------------------------------------------------------

func TestTierOfIsHalfOpenAtEveryEdgeSeparately(t *testing.T) {
	s := std(t)
	// One sub-case per edge. A fixture that straddled both edges could not say
	// which comparison was wrong.
	for i, edge := range s.Edges() {
		below, err := s.TierOf(edge - 1)
		if err != nil {
			t.Fatalf("edge %d: TierOf(%d): %v", i, edge-1, err)
		}
		at, err := s.TierOf(edge)
		if err != nil {
			t.Fatalf("edge %d: TierOf(%d): %v", i, edge, err)
		}
		if below != i {
			t.Errorf("edge %d (%d): TierOf(edge-1) = %d, want %d", i, edge, below, i)
		}
		if at != i+1 {
			t.Errorf("edge %d (%d): TierOf(edge) = %d, want %d -- the range is [lo,hi) so an amount AT an edge is in the upper tier", i, edge, at, i+1)
		}
	}
}

func TestTierOfCoversEveryTier(t *testing.T) {
	s := std(t)
	seen := make([]bool, s.NumTiers())
	for amount := int64(0); amount <= 6000; amount++ {
		i, err := s.TierOf(amount)
		if err != nil {
			t.Fatalf("TierOf(%d): %v", amount, err)
		}
		if i < 0 || i >= s.NumTiers() {
			t.Fatalf("TierOf(%d) = %d, outside [0,%d)", amount, i, s.NumTiers())
		}
		seen[i] = true
	}
	for i, ok := range seen {
		if !ok {
			t.Errorf("no amount in [0,6000] landed in tier %d; the sweep is weaker than it looks", i)
		}
	}
}

func TestTierOfIsMonotoneInTheAmount(t *testing.T) {
	s := std(t)
	prev := 0
	for amount := int64(0); amount <= 6000; amount++ {
		i, err := s.TierOf(amount)
		if err != nil {
			t.Fatalf("TierOf(%d): %v", amount, err)
		}
		if i < prev {
			t.Fatalf("TierOf(%d) = %d after %d; the tier index fell as the amount rose", amount, i, prev)
		}
		prev = i
	}
	if prev != s.NumTiers()-1 {
		t.Errorf("the sweep ended in tier %d, not the top tier %d", prev, s.NumTiers()-1)
	}
}

func TestTierOfTheOneTierScheduleIsAlwaysZero(t *testing.T) {
	s := flat(t)
	for _, amount := range []int64{0, 1, 10000, maxInt64} {
		i, err := s.TierOf(amount)
		if err != nil {
			t.Fatalf("TierOf(%d): %v", amount, err)
		}
		if i != 0 {
			t.Errorf("TierOf(%d) on a one-tier schedule = %d, want 0", amount, i)
		}
	}
}

func TestTierOfRefusesANegativeAmount(t *testing.T) {
	s := std(t)
	if _, err := s.TierOf(-1); err != ErrBadAmount {
		t.Errorf("TierOf(-1) = %v, want ErrBadAmount", err)
	}
	// Zero is NOT refused, unlike p/aging's obligation amount.
	if _, err := s.TierOf(0); err != nil {
		t.Errorf("TierOf(0) = %v, want nil; an amount of zero is legitimate", err)
	}
}

func TestTierRange(t *testing.T) {
	s := std(t)
	cases := []struct {
		i         int
		lo, hi    int64
		unbounded bool
	}{
		{0, 0, 1000, false},
		{1, 1000, 5000, false},
		{2, 5000, 0, true},
	}
	for _, c := range cases {
		lo, hi, unb, err := s.TierRange(c.i)
		if err != nil {
			t.Fatalf("TierRange(%d): %v", c.i, err)
		}
		if lo != c.lo || unb != c.unbounded || (!unb && hi != c.hi) {
			t.Errorf("TierRange(%d) = [%d,%d) unbounded=%v; want [%d,%d) unbounded=%v",
				c.i, lo, hi, unb, c.lo, c.hi, c.unbounded)
		}
	}
	if _, _, _, err := s.TierRange(-1); err != ErrBadTierIndex {
		t.Errorf("TierRange(-1) = %v, want ErrBadTierIndex", err)
	}
	if _, _, _, err := s.TierRange(3); err != ErrBadTierIndex {
		t.Errorf("TierRange(3) on a 3-tier schedule = %v, want ErrBadTierIndex", err)
	}
	// The one-tier schedule: tier 0 is the whole line and is unbounded.
	f := flat(t)
	lo, _, unb, err := f.TierRange(0)
	if err != nil {
		t.Fatalf("flat TierRange(0): %v", err)
	}
	if lo != 0 || !unb {
		t.Errorf("flat TierRange(0) = lo %d unbounded %v; want 0, true", lo, unb)
	}
}

func TestTierRangeAgreesWithTierOf(t *testing.T) {
	// The two are independent implementations of the same half-open
	// convention: one scans the edges, the other indexes them. Disagreement
	// between them is the off-by-one TierRange exists to prevent, so it is
	// measured rather than argued.
	s := std(t)
	for amount := int64(0); amount <= 6000; amount++ {
		i, err := s.TierOf(amount)
		if err != nil {
			t.Fatalf("TierOf(%d): %v", amount, err)
		}
		lo, hi, unb, err := s.TierRange(i)
		if err != nil {
			t.Fatalf("TierRange(%d): %v", i, err)
		}
		if amount < lo {
			t.Fatalf("amount %d is in tier %d but below its floor %d", amount, i, lo)
		}
		if !unb && amount >= hi {
			t.Fatalf("amount %d is in tier %d but at or above its ceiling %d", amount, i, hi)
		}
	}
}

// ---------------------------------------------------------------------------
// MarginalRate
// ---------------------------------------------------------------------------

func TestMarginalRateAtAnEdgeIsTheUpperTier(t *testing.T) {
	// The convention the package doc commits to: MarginalRate(n) prices unit
	// n+1. At an edge that is the upper tier. The other reading -- "the rate
	// the last unit was charged at" -- would answer with the lower tier, and
	// is not offered because it is undefined at amount 0.
	//
	// This is the off-by-one p/aging shipped in its own discovery record, so
	// it gets its own fixture at every edge rather than being covered
	// incidentally by TestTierOfIsHalfOpenAtEveryEdgeSeparately.
	s := std(t)
	rates := s.Rates()
	for i, edge := range s.Edges() {
		got, err := s.MarginalRate(edge)
		if err != nil {
			t.Fatalf("MarginalRate(%d): %v", edge, err)
		}
		if got != rates[i+1] {
			t.Errorf("MarginalRate(%d) = %d, want the UPPER tier's rate %d (not the lower tier's %d)",
				edge, got, rates[i+1], rates[i])
		}
		// And the claim that makes it the right convention: the next unit is
		// actually charged at this rate.
		one, err := s.Charge(edge + 1)
		if err != nil {
			t.Fatalf("Charge(%d): %v", edge+1, err)
		}
		zero, err := s.Charge(edge)
		if err != nil {
			t.Fatalf("Charge(%d): %v", edge, err)
		}
		exact := (one - zero) * RateScale
		// The unit's charge is floored, so the realised rate is 0 or
		// RateScale rather than the marginal rate itself. What is checkable
		// is the direction: a zero marginal rate charges nothing, and a
		// RateScale marginal rate charges exactly one.
		if got == 0 && one != zero {
			t.Errorf("edge %d: marginal rate is 0 but the next unit cost %d", edge, one-zero)
		}
		if got == RateScale && one-zero != 1 {
			t.Errorf("edge %d: marginal rate is RateScale but the next unit cost %d, want 1", edge, one-zero)
		}
		_ = exact
	}
}

func TestMarginalRateAtZeroIsTheBottomTier(t *testing.T) {
	s := std(t)
	got, err := s.MarginalRate(0)
	if err != nil {
		t.Fatalf("MarginalRate(0): %v", err)
	}
	if got != s.Rates()[0] {
		t.Errorf("MarginalRate(0) = %d, want %d", got, s.Rates()[0])
	}
}

func TestMarginalRateRefusesANegativeAmount(t *testing.T) {
	s := std(t)
	if _, err := s.MarginalRate(-1); err != ErrBadAmount {
		t.Errorf("MarginalRate(-1) = %v, want ErrBadAmount", err)
	}
}

// ---------------------------------------------------------------------------
// SliceAt
// ---------------------------------------------------------------------------

func TestSliceAtPartitions(t *testing.T) {
	s := std(t)
	cases := []struct {
		amount int64
		want   []int64
	}{
		{0, []int64{0, 0, 0}},
		{1, []int64{1, 0, 0}},
		{999, []int64{999, 0, 0}},
		{1000, []int64{1000, 0, 0}},
		{1001, []int64{1000, 1, 0}},
		{4999, []int64{1000, 3999, 0}},
		{5000, []int64{1000, 4000, 0}},
		{5001, []int64{1000, 4000, 1}},
		{7000, []int64{1000, 4000, 2000}},
		{1000000, []int64{1000, 4000, 995000}},
	}
	for _, c := range cases {
		got, err := s.SliceAt(c.amount)
		if err != nil {
			t.Fatalf("SliceAt(%d): %v", c.amount, err)
		}
		// Asserted against the VECTOR, never against the sum. See the file
		// header and TestTheCrossFootIsBlindToAMisfiledSlice.
		if !eqSlice(got, c.want) {
			t.Errorf("SliceAt(%d) = %v, want %v", c.amount, got, c.want)
		}
	}
}

func TestSliceAtAlwaysHasNumTiersEntries(t *testing.T) {
	// Including for amounts that reach no higher tier. A result truncated at
	// the last non-empty tier would make a caller rendering line items against
	// Rates() index out of range, or worse, silently skip a tier.
	s := std(t)
	for _, amount := range []int64{0, 1, 500, 7000} {
		got, err := s.SliceAt(amount)
		if err != nil {
			t.Fatalf("SliceAt(%d): %v", amount, err)
		}
		if len(got) != s.NumTiers() {
			t.Errorf("SliceAt(%d) returned %d entries, want NumTiers = %d", amount, len(got), s.NumTiers())
		}
	}
}

func TestSliceAtCrossFoots(t *testing.T) {
	// The weak assertion, run broadly because it is cheap and because the
	// `break` in SliceAt is the thing it does catch: a `continue` there emits
	// a NEGATIVE slice for every tier above the amount, and that breaks the
	// sum. What it does not catch is in the next test.
	g := newLCG(7)
	checked := 0
	for trial := 0; trial < 200; trial++ {
		s := randomSchedule(t, g)
		for k := 0; k < 12; k++ {
			amount := int64(g.intn(400))
			parts, err := s.SliceAt(amount)
			if err != nil {
				t.Fatalf("SliceAt(%d): %v", amount, err)
			}
			var sum int64
			for i, p := range parts {
				if p < 0 {
					t.Fatalf("SliceAt(%d) returned a negative slice %d at tier %d: %v", amount, p, i, parts)
				}
				sum += p
			}
			if sum != amount {
				t.Fatalf("SliceAt(%d) = %v, sums to %d", amount, parts, sum)
			}
			checked++
		}
	}
	if checked < 2000 {
		t.Errorf("only %d cross-foots ran; the sweep is not the size it claims", checked)
	}
}

func TestTheCrossFootIsBlindToAMisfiledSlice(t *testing.T) {
	// Measure the blindness rather than assume it. Two partitions of 1500
	// under a 2-tier schedule, both summing to 1500, one of them the correct
	// one and one of them a plausible misfiling with the slices transposed.
	// The cross-foot cannot tell them apart; the charge can.
	s, err := New([]int64{1000}, []int64{100, 500})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	correct := []int64{1000, 500}
	misfiled := []int64{500, 1000}

	var sumC, sumM int64
	for i := range correct {
		sumC += correct[i]
		sumM += misfiled[i]
	}
	if sumC != sumM {
		t.Fatalf("the fixture is wrong: the two partitions do not have the same sum (%d vs %d)", sumC, sumM)
	}
	if sumC != 1500 {
		t.Fatalf("the fixture is wrong: the partitions sum to %d, not 1500", sumC)
	}

	// So: the cross-foot is satisfied by both. That is the blindness.
	got, err := s.SliceAt(1500)
	if err != nil {
		t.Fatalf("SliceAt: %v", err)
	}
	if !eqSlice(got, correct) {
		t.Fatalf("SliceAt(1500) = %v, want %v", got, correct)
	}

	rates := s.Rates()
	priceOf := func(parts []int64) int64 {
		var total int64
		for i, p := range parts {
			total += p * rates[i] / RateScale
		}
		return total
	}
	pC, pM := priceOf(correct), priceOf(misfiled)
	if pC == pM {
		t.Fatalf("the fixture is wrong: both partitions price to %d, so the charge is blind too", pC)
	}
	if pC != 35 || pM != 55 {
		t.Errorf("prices = %d and %d, want 35 and 55", pC, pM)
	}
	charge, err := s.Charge(1500)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	if charge != pC {
		t.Errorf("Charge(1500) = %d, want the correctly-filed price %d (the misfiled one is %d)", charge, pC, pM)
	}
}

func TestSliceAtZeroIsZeroAndNotAnError(t *testing.T) {
	s := std(t)
	parts, err := s.SliceAt(0)
	if err != nil {
		t.Fatalf("SliceAt(0) = %v, want nil; a realm pricing an empty cart should not special-case it", err)
	}
	if !eqSlice(parts, []int64{0, 0, 0}) {
		t.Errorf("SliceAt(0) = %v, want all zeros", parts)
	}
	ch, err := s.Charge(0)
	if err != nil || ch != 0 {
		t.Errorf("Charge(0) = %d, %v; want 0, nil", ch, err)
	}
}

func TestSliceAtRefusesANegativeAmount(t *testing.T) {
	s := std(t)
	if _, err := s.SliceAt(-1); err != ErrBadAmount {
		t.Errorf("SliceAt(-1) = %v, want ErrBadAmount", err)
	}
	if _, err := s.ChargeByTier(-1); err != ErrBadAmount {
		t.Errorf("ChargeByTier(-1) = %v, want ErrBadAmount", err)
	}
	if _, err := s.Charge(-1); err != ErrBadAmount {
		t.Errorf("Charge(-1) = %v, want ErrBadAmount", err)
	}
}

func TestSliceAtDoesNotAliasAcrossCalls(t *testing.T) {
	s := std(t)
	a, err := s.SliceAt(7000)
	if err != nil {
		t.Fatalf("SliceAt: %v", err)
	}
	a[0] = -999
	b, err := s.SliceAt(7000)
	if err != nil {
		t.Fatalf("SliceAt: %v", err)
	}
	if b[0] != 1000 {
		t.Errorf("the second SliceAt saw %d at tier 0; the two calls share a backing array", b[0])
	}
}

func TestSliceAtTheTopOfTheRange(t *testing.T) {
	// maxInt64 is a legal amount, and the top slice carries almost all of it.
	// This is also the precondition for TestChargeNeedsThe128BitPath: that
	// test's slice is this slice.
	s := std(t)
	parts, err := s.SliceAt(maxInt64)
	if err != nil {
		t.Fatalf("SliceAt(maxInt64): %v", err)
	}
	want := []int64{1000, 4000, maxInt64 - 5000}
	if !eqSlice(parts, want) {
		t.Errorf("SliceAt(maxInt64) = %v, want %v", parts, want)
	}
	var sum int64
	for _, p := range parts {
		sum += p
	}
	if sum != maxInt64 {
		t.Errorf("the slices of maxInt64 sum to %d", sum)
	}
}

// ---------------------------------------------------------------------------
// ChargeByTier and Charge
// ---------------------------------------------------------------------------

func TestChargeByTierSumsToCharge(t *testing.T) {
	// Charge is DEFINED as this sum, so the real content of the test is that
	// the definition has not been bypassed by a second implementation --
	// which is how the two figures come to disagree in practice.
	g := newLCG(11)
	for trial := 0; trial < 300; trial++ {
		s := randomSchedule(t, g)
		amount := int64(g.intn(100000))
		col, err := s.ChargeByTier(amount)
		if err != nil {
			t.Fatalf("ChargeByTier(%d): %v", amount, err)
		}
		if len(col) != s.NumTiers() {
			t.Fatalf("ChargeByTier returned %d entries, want %d", len(col), s.NumTiers())
		}
		var sum int64
		for _, c := range col {
			if c < 0 {
				t.Fatalf("ChargeByTier(%d) = %v: a negative line item", amount, col)
			}
			sum += c
		}
		got, err := s.Charge(amount)
		if err != nil {
			t.Fatalf("Charge(%d): %v", amount, err)
		}
		if got != sum {
			t.Fatalf("Charge(%d) = %d but the line items sum to %d: %v", amount, got, sum, col)
		}
	}
}

func TestChargeMatchesTheDocumentedExample(t *testing.T) {
	// The package doc's own worked example. A doc comment that disagrees with
	// the code is the defect this project has shipped more than once, and the
	// example is the first thing a reader copies.
	s := std(t)
	parts, err := s.SliceAt(7000)
	if err != nil {
		t.Fatalf("SliceAt: %v", err)
	}
	if !eqSlice(parts, []int64{1000, 4000, 2000}) {
		t.Errorf("the doc says SliceAt(7000) is [1000 4000 2000]; got %v", parts)
	}
	col, err := s.ChargeByTier(7000)
	if err != nil {
		t.Fatalf("ChargeByTier: %v", err)
	}
	if !eqSlice(col, []int64{10, 100, 100}) {
		t.Errorf("the doc says ChargeByTier(7000) is [10 100 100]; got %v", col)
	}
	ch, err := s.Charge(7000)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	if ch != 210 {
		t.Errorf("the doc says Charge(7000) is 210; got %d", ch)
	}
}

func TestFloorIsPerSliceNotAtTheEnd(t *testing.T) {
	// The counterexample, pinned so that a later "simplification" to one floor
	// at the end fails the suite rather than silently changing every published
	// number.
	//
	// flatHalf is edge 1 at a flat 50% either side. At amount 2 the slices are
	// [1,1]; each floors to 0, so the charge is 0, while one floor taken at the
	// end of the exact rational total 1.0 would give 1.
	s := flatHalf(t)
	cases := []struct{ amount, perSlice, atTheEnd int64 }{
		{0, 0, 0},
		{1, 0, 0},
		{2, 0, 1},
		{3, 1, 1},
		{4, 1, 2},
	}
	disagreements := 0
	for _, c := range cases {
		got, err := s.Charge(c.amount)
		if err != nil {
			t.Fatalf("Charge(%d): %v", c.amount, err)
		}
		if got != c.perSlice {
			t.Errorf("Charge(%d) = %d, want the per-slice floor %d", c.amount, got, c.perSlice)
		}
		// And the figure the other policy would have produced, computed here
		// so a reader can see the two are genuinely different numbers.
		end := c.amount * 5000 / RateScale
		if end != c.atTheEnd {
			t.Fatalf("the fixture is wrong: one floor at the end of %d gives %d, not %d", c.amount, end, c.atTheEnd)
		}
		if end != c.perSlice {
			disagreements++
		}
	}
	if disagreements < 2 {
		t.Errorf("only %d of the cases distinguish the two floor policies; the test is weaker than it claims", disagreements)
	}
}

func TestChargeAtTheRateBoundaries(t *testing.T) {
	// Rate 0 on every tier charges nothing.
	zero, err := New([]int64{1000, 5000}, []int64{0, 0, 0})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	for _, amount := range []int64{0, 1, 7000, maxInt64} {
		ch, err := zero.Charge(amount)
		if err != nil {
			t.Fatalf("Charge(%d): %v", amount, err)
		}
		if ch != 0 {
			t.Errorf("a zero-rate schedule charged %d on %d", ch, amount)
		}
	}
	// RateScale on every tier charges exactly the amount -- and exactly,
	// because RateScale divides RateScale with no remainder, so no slice loses
	// anything to its floor. This is the upper bound of Charge(n) <= n being
	// attained rather than merely sound.
	full, err := New([]int64{1000, 5000}, []int64{RateScale, RateScale, RateScale})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	for _, amount := range []int64{0, 1, 7777, maxInt64} {
		ch, err := full.Charge(amount)
		if err != nil {
			t.Fatalf("Charge(%d): %v", amount, err)
		}
		if ch != amount {
			t.Errorf("a RateScale schedule charged %d on %d, want %d", ch, amount, amount)
		}
	}
}

func TestChargeNeverExceedsTheAmount(t *testing.T) {
	// The consequence of the rate cap stated in the package doc. It is the
	// property a realm actually relies on when it subtracts a fee.
	g := newLCG(13)
	for trial := 0; trial < 400; trial++ {
		s := randomSchedule(t, g)
		amount := int64(g.intn(1000000))
		ch, err := s.Charge(amount)
		if err != nil {
			t.Fatalf("Charge(%d): %v", amount, err)
		}
		if ch < 0 || ch > amount {
			t.Fatalf("Charge(%d) = %d, outside [0,%d]", amount, ch, amount)
		}
	}
	// And at the top of the range, where a wrapped product would show up as a
	// negative or absurd charge rather than as an error.
	s := std(t)
	ch, err := s.Charge(maxInt64)
	if err != nil {
		t.Fatalf("Charge(maxInt64): %v", err)
	}
	if ch < 0 || ch > maxInt64 {
		t.Errorf("Charge(maxInt64) = %d", ch)
	}
}

func TestChargeHasNoCliffAtAnyEdge(t *testing.T) {
	// Charge(n) <= Charge(n+1) <= Charge(n) + 1, asserted at and around every
	// edge of every schedule, one edge at a time. This is the no-cliff
	// property the package exists for, and the bound on the right is the half
	// a cliff formula violates.
	schedules := []Schedule{std(t), topRate(t), flatHalf(t), discount(t)}
	for si, s := range schedules {
		for ei, edge := range s.Edges() {
			for _, n := range []int64{edge - 2, edge - 1, edge, edge + 1} {
				if n < 0 {
					continue
				}
				a, err := s.Charge(n)
				if err != nil {
					t.Fatalf("schedule %d edge %d: Charge(%d): %v", si, ei, n, err)
				}
				b, err := s.Charge(n + 1)
				if err != nil {
					t.Fatalf("schedule %d edge %d: Charge(%d): %v", si, ei, n+1, err)
				}
				if b < a {
					t.Errorf("schedule %d edge %d (%d): Charge(%d)=%d > Charge(%d)=%d -- the charge fell", si, ei, edge, n, a, n+1, b)
				}
				if b > a+1 {
					t.Errorf("schedule %d edge %d (%d): Charge(%d)=%d, Charge(%d)=%d -- one more unit cost %d, which is a cliff", si, ei, edge, n, a, n+1, b, b-a)
				}
			}
		}
	}
}

func TestCliffFormulaViolatesIt(t *testing.T) {
	// The negative control. Without it, TestChargeHasNoCliffAtAnyEdge could
	// pass over a schedule where no formula could produce a cliff, and nobody
	// would know. topRate is the maximal case: the cliff form jumps by the
	// whole edge.
	s := topRate(t)
	edge := s.Edges()[0]
	topTierRate := s.Rates()[1]

	cliff := func(amount int64) int64 {
		// What a single-threshold implementation does: pick the rate by
		// comparison, then apply it to the WHOLE amount.
		r := s.Rates()[0]
		if amount >= edge {
			r = topTierRate
		}
		return amount * r / RateScale
	}
	below, at := cliff(edge-1), cliff(edge)
	if at <= below+1 {
		t.Fatalf("the fixture is wrong: the cliff form goes %d -> %d, which is not a cliff", below, at)
	}
	if at-below != 100 {
		t.Errorf("the cliff form jumps by %d at the edge, want 100", at-below)
	}
	// And the graduated form does not.
	g0, err := s.Charge(edge - 1)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	g1, err := s.Charge(edge)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	g2, err := s.Charge(edge + 1)
	if err != nil {
		t.Fatalf("Charge: %v", err)
	}
	if g0 != 0 || g1 != 0 || g2 != 1 {
		t.Errorf("graduated charges around the edge = %d, %d, %d; want 0, 0, 1", g0, g1, g2)
	}
}

func TestChargeIsMonotone(t *testing.T) {
	// p/aging published the analogous claim as settled and its own code
	// falsified it -- 418 drops in 64000 steps, bounded by one unit per
	// bucket, because mass MOVES between its buckets as time advances. Here
	// increasing the amount only adds mass at the top, so no floored subtotal
	// can shrink, and the sweep is what turns that argument into a
	// measurement.
	//
	// The discovery record for this package committed to amending itself
	// rather than quietly editing if this found a drop.
	g := newLCG(17)
	drops, steps, rises := 0, 0, 0
	worstJump := int64(0)
	for trial := 0; trial < 200; trial++ {
		s := randomSchedule(t, g)
		base := int64(g.intn(5000))
		prev, err := s.Charge(base)
		if err != nil {
			t.Fatalf("Charge(%d): %v", base, err)
		}
		for k := int64(1); k <= 320; k++ {
			n := base + k
			got, err := s.Charge(n)
			if err != nil {
				t.Fatalf("Charge(%d): %v", n, err)
			}
			steps++
			if got < prev {
				drops++
				t.Errorf("Charge(%d) = %d < Charge(%d) = %d on edges %v rates %v",
					n, got, n-1, prev, s.Edges(), s.Rates())
			}
			if got > prev {
				rises++
			}
			if got-prev > worstJump {
				worstJump = got - prev
			}
			prev = got
		}
	}
	if steps < 60000 {
		t.Errorf("only %d steps swept; the sweep is not the size it claims", steps)
	}
	if rises == 0 {
		t.Fatalf("the charge never rose in %d steps; the sweep is vacuous", steps)
	}
	if worstJump > 1 {
		t.Errorf("the largest single-unit jump was %d, want at most 1", worstJump)
	}
	if drops != 0 {
		t.Errorf("%d drops in %d steps -- the package doc's monotonicity claim is FALSE and owes an amendment", drops, steps)
	}
}

func TestChargeIsMonotoneNearTheTopOfInt64(t *testing.T) {
	// The sweep above is large and lives entirely in the small numbers:
	// randomSchedule draws its edges from `g.intn(400)+1` and the base from
	// `g.intn(5000)`, so no amount it evaluates exceeds about 5320 and no edge
	// about 2400. Every one of those 64000 steps therefore takes `bits.Mul64`
	// down the path where the high word is zero -- which is to say the 128-bit
	// arithmetic the no-cliff bound actually rests on was never the thing being
	// measured. An adversarial audit raised this as a coverage gap at 88%
	// confidence and predicted the measurement would come back clean.
	//
	// It did: 7680 steps, 0 drops, 5555 rises, worst jump 1. So the finding was
	// REFUTED as a defect and CONFIRMED as a gap -- the doc's claim held, and
	// nothing in the committed suite had asked. That asymmetry is the reason
	// this test exists rather than a doc amendment: a true claim with narrow
	// evidence is repaired by widening the evidence, and leaving it on the
	// strength of one throwaway probe would put the measurement outside the
	// tree that gets re-run. DISCOVERY.md § 6 limitation 7 named this as an
	// owed measurement; this discharges it.
	//
	// Note the quarter-point construction. Edges at q, 2q, 3q with q =
	// maxInt64/4 are what force a multi-tier partition whose slices are each near
	// 2^61, so `slice × rate` genuinely occupies a non-zero high word and the
	// `bits.Div64` path is load-bearing. Bases sit 200 below each edge and below
	// maxInt64, because a cliff -- if one existed -- would be at a boundary, and
	// a sweep through the middle of a tier could not find it.
	q := maxInt64 / 4
	scheds := []struct {
		name  string
		edges []int64
		rates []int64
	}{
		{"quarters, rising", []int64{q, 2 * q, 3 * q}, []int64{1, 2500, 7777, RateScale}},
		{"quarters, falling", []int64{q, 2 * q, 3 * q}, []int64{RateScale, 7777, 2500, 1}},
		{"quarters, odd rates", []int64{q, 2 * q, 3 * q}, []int64{3, 9999, 1, 5001}},
		{"one tier at the cap", nil, []int64{RateScale}},
		{"one tier, odd rate", nil, []int64{9999}},
		{"edge one below the top", []int64{maxInt64 - 200}, []int64{9999, 1}},
	}
	bases := []int64{maxInt64 - 400, q - 200, 2*q - 200, 3*q - 200}

	drops, rises, steps := 0, 0, 0
	worstJump := int64(0)
	for _, sc := range scheds {
		s, err := New(sc.edges, sc.rates)
		if err != nil {
			t.Fatalf("%s: New = %v", sc.name, err)
		}
		for _, base := range bases {
			prev, err := s.Charge(base)
			if err != nil {
				t.Fatalf("%s: Charge(%d) = %v", sc.name, base, err)
			}
			for k := int64(1); k <= 320; k++ {
				n := base + k
				if n < 0 {
					t.Fatalf("%s: the sweep overflowed its own amount at k=%d; the fixture is wrong, not the subject", sc.name, k)
				}
				cur, err := s.Charge(n)
				if err != nil {
					t.Fatalf("%s: Charge(%d) = %v", sc.name, n, err)
				}
				steps++
				if cur < prev {
					drops++
					t.Errorf("%s: DROP Charge(%d) = %d < Charge(%d) = %d", sc.name, n, cur, n-1, prev)
				}
				if cur > prev {
					rises++
				}
				if cur-prev > worstJump {
					worstJump = cur - prev
				}
				// A charge may never exceed the amount it is charged on. At
				// these magnitudes that is the assertion a wrapped product
				// fails, and it is cheap, so it rides along.
				if cur > n {
					t.Errorf("%s: Charge(%d) = %d exceeds the amount", sc.name, n, cur)
				}
				prev = cur
			}
		}
	}
	if steps != 7680 {
		t.Errorf("swept %d steps, want the 7680 this test's recorded measurement was taken over", steps)
	}
	if rises == 0 {
		t.Fatalf("the charge never rose in %d steps; the sweep is vacuous", steps)
	}
	if worstJump > 1 {
		t.Errorf("the largest single-unit jump was %d, want at most 1", worstJump)
	}
	if drops != 0 {
		t.Errorf("%d drops in %d steps at the top of int64 -- the doc's monotonicity claim is FALSE there and owes an amendment", drops, steps)
	}
}

func TestOneTierSchedule(t *testing.T) {
	// The claim that this package subsumes p/nt/grc721/royalty's arithmetic:
	// `salePrice * Bps / FeeDenominator` against the same 10000 denominator.
	// Royalty multiplies before dividing in plain int64, so it is implicitly
	// bounded at about maxInt64/10000; the agreement is pinned over the range
	// where both are defined.
	const bps = 250
	s := flat(t)
	if s.Rates()[0] != bps {
		t.Fatalf("the fixture's rate is %d, not the %d this test compares against", s.Rates()[0], bps)
	}
	bound := maxInt64 / RateScale
	for _, salePrice := range []int64{0, 1, 3, 99, 100, 1000, 123456789, bound} {
		royalty := salePrice * bps / RateScale // the royalty package's own line
		got, err := s.Charge(salePrice)
		if err != nil {
			t.Fatalf("Charge(%d): %v", salePrice, err)
		}
		if got != royalty {
			t.Errorf("Charge(%d) = %d, royalty's salePrice*Bps/FeeDenominator = %d", salePrice, got, royalty)
		}
	}
	// Above royalty's implicit bound this package still answers, which is the
	// stated difference. The plain form would wrap; this is the right answer.
	got, err := s.Charge(maxInt64)
	if err != nil {
		t.Fatalf("Charge(maxInt64): %v", err)
	}
	if got != 230584300921369395 {
		t.Errorf("Charge(maxInt64) at 2.5%% = %d, want 230584300921369395", got)
	}
	// And a plain int64 product at this size genuinely wraps, so the previous
	// assertion is a real difference and not a restated identity.
	wrapped := notConst(maxInt64) * bps / RateScale
	if wrapped == got {
		t.Errorf("maxInt64*%d/RateScale did not wrap, so the 128-bit path is not doing anything here", bps)
	}
}

func TestChargeNeedsThe128BitPath(t *testing.T) {
	// The top slice of maxInt64 under std is maxInt64-5000, and at 5% the
	// product is about 4.6e22 -- five thousand times what an int64 holds. A
	// plain multiply would wrap to a negative and the charge would come back
	// absurd, so this is the test that fails if the 128-bit path is replaced
	// by the obvious two lines.
	s := std(t)
	ch, err := s.Charge(maxInt64)
	if err != nil {
		t.Fatalf("Charge(maxInt64): %v", err)
	}
	// 1% of 1000 = 10; 2.5% of 4000 = 100; 5% of (maxInt64-5000).
	top := (maxInt64 - 5000) / 20 // exact: rate 500/10000 == 1/20
	want := int64(10) + 100 + top
	if ch != want {
		t.Errorf("Charge(maxInt64) = %d, want %d", ch, want)
	}
	// The discriminator: the same figure computed the naive way is wrong.
	naive := (notConst(maxInt64) - 5000) * 500 / RateScale
	if naive == top {
		t.Errorf("the naive product did not wrap at this size; this test is not measuring the 128-bit path")
	}
}

// ---------------------------------------------------------------------------
// chargeSlice -- the guards the exported API cannot reach
// ---------------------------------------------------------------------------

func TestChargeSliceAgreesWithPlainArithmeticWhereBothFit(t *testing.T) {
	// The 128-bit path is only worth having if it is also RIGHT at ordinary
	// sizes, where the plain form is unambiguous. A positive control for every
	// guard assertion in TestChargeSliceGuardsAPreconditionTheAPICannotReach
	// below: without it, chargeSlice could refuse every input and all of those
	// would still pass.
	//
	// This comment said "the two guard tests below", a count wrong in two ways
	// at once -- there is one test function below, not two, and the function
	// under test holds four guards rather than two. See AUDIT.md § 5 item 1.
	g := newLCG(23)
	bound := maxInt64 / RateScale
	for i := 0; i < 2000; i++ {
		slice := int64(g.intn(1000000))
		rate := int64(g.intn(int32(RateScale) + 1))
		if slice > bound {
			t.Fatalf("the fixture drew %d, above the bound where the plain form is defined", slice)
		}
		got, err := chargeSlice(slice, rate)
		if err != nil {
			t.Fatalf("chargeSlice(%d, %d): %v", slice, rate, err)
		}
		if want := slice * rate / RateScale; got != want {
			t.Fatalf("chargeSlice(%d, %d) = %d, want %d", slice, rate, got, want)
		}
	}
	// And at the exact boundary of the plain form's validity.
	got, err := chargeSlice(bound, RateScale)
	if err != nil {
		t.Fatalf("chargeSlice(maxInt64/RateScale, RateScale): %v", err)
	}
	if got != bound {
		t.Errorf("chargeSlice(%d, RateScale) = %d, want %d", bound, got, bound)
	}
}

func TestChargeSliceGuardsAPreconditionTheAPICannotReach(t *testing.T) {
	// Every guard in chargeSlice is provably unreachable from a validated
	// Schedule -- the proof is in the package doc and rests on
	// `0 <= rate <= RateScale` plus the partition. They are kept anyway, because a proof resting on a
	// cap expires silently the day someone raises the cap. That makes them
	// untestable through the exported API, so they are tested here, directly,
	// with rates the API would have refused.
	//
	// Without this test the guards have no sabotage case at all, and a guard
	// with no sabotage case is a line nobody has proven does anything.

	// Guard 1, `hi >= m`: bits.Div64 PANICS when hi >= y, so the guard is what
	// turns a wrapping input into an error instead of an aborted transaction.
	// At rate = maxInt64 the product's high word is ~4.6e18, far above 10000.
	if _, err := chargeSlice(maxInt64, maxInt64); err != ErrOverflow {
		t.Errorf("chargeSlice(maxInt64, maxInt64) = %v, want ErrOverflow", err)
	}
	// The tightest input that still trips guard 1: rate 20001 puts the high
	// word at exactly 10000, which is `>= m` by one.
	if _, err := chargeSlice(maxInt64, 2*RateScale+1); err != ErrOverflow {
		t.Errorf("chargeSlice(maxInt64, 20001) = %v, want ErrOverflow from the hi>=m guard", err)
	}

	// Guard 2, `q > maxInt64`: a rate strictly between RateScale and
	// 2*RateScale leaves the high word BELOW m -- so guard 1 does not fire --
	// while the quotient exceeds what an int64 holds. 15000 puts hi at 7499.
	// This is why the two OVERFLOW guards are not redundant, and the arithmetic is
	// asserted rather than described.
	if _, err := chargeSlice(maxInt64, 3*RateScale/2); err != ErrOverflow {
		t.Errorf("chargeSlice(maxInt64, 15000) = %v, want ErrOverflow from the q>maxInt64 guard", err)
	}
	// 20000 exactly: hi is 9999, one below m, so guard 1 misses it by one and
	// guard 2 is the only thing standing there.
	if _, err := chargeSlice(maxInt64, 2*RateScale); err != ErrOverflow {
		t.Errorf("chargeSlice(maxInt64, 20000) = %v, want ErrOverflow", err)
	}

	// And the negative slice branch, which IS reachable from nothing in this
	// package but is the precondition the callers' comments claim to
	// establish.
	if _, err := chargeSlice(-1, 100); err != ErrBadAmount {
		t.Errorf("chargeSlice(-1, 100) = %v, want ErrBadAmount", err)
	}

	// The rate-sign guard. This test had four overflow cases and a negative
	// SLICE case and no negative RATE case, and that omission is exactly the
	// shape of the defect it now covers: the guards above were written from a
	// proof about the rate CAP, an upper bound, and the test was written to
	// match the guards. Measured before the guard existed:
	//
	//	chargeSlice(1, -1)      = (1844674407370955, nil)
	//	chargeSlice(1, -10000)  = (1844674407370954, nil)
	//	chargeSlice(1, -10001)  = (1844674407370954, nil)
	//
	// A positive charge and a nil error, because `uint64(-1)` multiplied by a
	// small slice has a zero high word and sails past `hi >= m`.
	for _, rate := range []int64{-1, -100, -RateScale, -RateScale - 1, -maxInt64} {
		if _, err := chargeSlice(1, rate); err != ErrBadRate {
			t.Errorf("chargeSlice(1, %d) = %v, want ErrBadRate", rate, err)
		}
	}
	// The case that made the hole survive review: at the top of int64 the
	// EXISTING `hi >= m` guard already caught a negative rate, so a probe aimed
	// at the dramatic end reported an error and looked like proof the family was
	// handled. It is pinned here as ErrBadRate specifically -- if the new guard
	// is ever removed this returns ErrOverflow, which is still an error and
	// still not the right one, and an assertion on "some error" would not tell
	// the difference.
	if _, err := chargeSlice(maxInt64, -1); err != ErrBadRate {
		t.Errorf("chargeSlice(maxInt64, -1) = %v, want ErrBadRate -- not ErrOverflow, which is what the hi>=m guard answers when the rate-sign guard is absent", err)
	}
	// Zero slice, negative rate: before the guard this returned (0, nil), so it
	// is the one input in the family whose VALUE was already correct. The guard
	// must still refuse it, because the caller's precondition is broken whatever
	// the arithmetic happens to produce.
	if _, err := chargeSlice(0, -1); err != ErrBadRate {
		t.Errorf("chargeSlice(0, -1) = %v, want ErrBadRate", err)
	}
	// Non-vacuity for the rate-sign guard: rate 0 is legal and is the boundary below
	// which the guard fires. Without this, `rate <= 0` would pass every
	// assertion above while breaking every free bottom tier in the package.
	if got, err := chargeSlice(maxInt64, 0); err != nil || got != 0 {
		t.Errorf("chargeSlice(maxInt64, 0) = %d, %v; want 0, nil -- a zero rate is legal and the rate-sign guard must not claim it", got, err)
	}

	// The non-vacuity check for all four overflow cases above: at a legal rate
	// the same slice prices fine. Without this, a chargeSlice that returned
	// ErrOverflow unconditionally would pass every assertion in this test.
	if got, err := chargeSlice(maxInt64, RateScale); err != nil || got != maxInt64 {
		t.Errorf("chargeSlice(maxInt64, RateScale) = %d, %v; want maxInt64, nil -- the guards above are firing for the wrong reason", got, err)
	}
}

// ---------------------------------------------------------------------------
// test infrastructure
// ---------------------------------------------------------------------------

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
// of an LCG have short periods -- the bottom bit alternates -- which would
// make the sweeps above land on even amounts far too often and quietly weaken
// every trial.
func (g *lcg) intn(n int32) int32 {
	if n <= 0 {
		return 0
	}
	return int32((g.next() >> 33) % uint64(n))
}

func TestLCGCoversTheRangeItIsAskedFor(t *testing.T) {
	// The generator is test infrastructure, so it gets its own check: a broken
	// intn returning 0 forever would make every sweep above pass vacuously. A
	// property suite whose generator was never checked has no measured
	// coverage at all.
	g := newLCG(1)
	seen := map[int32]bool{}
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
		t.Errorf("only %d odd values seen; intn is biased toward even and the sweeps are weaker than they look", odd)
	}
}

// randomSchedule returns a valid schedule with between 1 and 6 tiers and rates
// in any order. The ordering is deliberately unconstrained, unlike p/aging's
// generator: a sweep that only ever drew rising schedules would not exercise
// the discount case at all, and the monotonicity claim this package makes is
// supposed to hold without it.
//
// It asserts its own output is valid, so a generator that drifted into
// producing rejected schedules would show up as a failure here rather than as
// a sweep that silently stopped sweeping.
func randomSchedule(t *testing.T, g *lcg) Schedule {
	t.Helper()
	k := int(g.intn(6)) + 1 // 1..6 tiers
	edges := make([]int64, k-1)
	prev := int64(0)
	for i := range edges {
		prev += int64(g.intn(400)) + 1
		edges[i] = prev
	}
	rates := make([]int64, k)
	for i := range rates {
		rates[i] = int64(g.intn(int32(RateScale) + 1))
	}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("randomSchedule produced an invalid schedule: edges %v rates %v: %v", edges, rates, err)
	}
	return s
}

func TestRandomScheduleProducesVariety(t *testing.T) {
	// randomSchedule is load-bearing for five sweeps, so its output is
	// measured rather than trusted. One that always returned a single tier, or
	// always a rising rate curve, would narrow every one of them without
	// failing anything.
	g := newLCG(99)
	tierCounts := map[int]bool{}
	rising, falling, oneTier := 0, 0, 0
	maxRate := int64(0)
	minRate := RateScale
	for i := 0; i < 600; i++ {
		s := randomSchedule(t, g)
		tierCounts[s.NumTiers()] = true
		rates := s.Rates()
		if len(rates) == 1 {
			oneTier++
		}
		for _, r := range rates {
			if r > maxRate {
				maxRate = r
			}
			if r < minRate {
				minRate = r
			}
		}
		for i := 1; i < len(rates); i++ {
			if rates[i] > rates[i-1] {
				rising++
			}
			if rates[i] < rates[i-1] {
				falling++
			}
		}
	}
	if len(tierCounts) != 6 {
		t.Errorf("randomSchedule produced only %d distinct tier counts in 600 draws, want 6 (1..6)", len(tierCounts))
	}
	if oneTier == 0 {
		t.Errorf("no one-tier schedule in 600 draws; the flat case is never swept")
	}
	if rising == 0 {
		t.Errorf("no rising rate pair in 600 draws; the progressive case is never swept")
	}
	if falling == 0 {
		t.Errorf("no falling rate pair in 600 draws; the DISCOUNT case is never swept, which is half of what this package accepts")
	}
	if maxRate < RateScale*9/10 {
		t.Errorf("the highest rate drawn was %d; the sweeps never approach the rate cap", maxRate)
	}
	if minRate > RateScale/10 {
		t.Errorf("the lowest rate drawn was %d; the sweeps never approach zero", minRate)
	}
}
