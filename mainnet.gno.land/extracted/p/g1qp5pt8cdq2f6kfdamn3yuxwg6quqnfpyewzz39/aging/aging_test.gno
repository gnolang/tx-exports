package aging

import (
	"testing"
)

// Every fixture here asserts its own preconditions before asserting the
// property it is named for, and the reason is specific to this package.
//
// The headline claim of an aging schedule — the bucket totals add up to the
// balance — is the weakest assertion available over it. `p/statements`'
// sabotage harness measured the same shape one product earlier: over a chart
// drawn from a `journal.Book`, `A = L + Q + NI` reduces to
// `totalDebits == totalCredits`, which the Book enforces on every Post, so an
// account misfiled into the wrong same-side bucket still balanced and every
// cross-foot was blind to it. `sum(Buckets) == Total` is that shape exactly:
// moving an obligation from one bucket to an adjacent one preserves the sum.
// [TestTheCrossFootIsBlindToAMisfiledObligation] measures that blindness
// rather than assuming it, and every classification claim below is asserted
// against the bucket vector, never against the sum.
//
// The second thing a reader should know: the edge comparisons are tested one
// at a time. A schedule with three edges has three `age < edge` decisions and
// a single fixture that happens to straddle all three cannot say which of
// them is wrong.

// ---------------------------------------------------------------------------
// fixtures
// ---------------------------------------------------------------------------

// std is the conventional four-bucket schedule: current, 30, 60, 90.
func std(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{30, 60, 90}, []int64{0, 1000, 2500, 5000})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.NumBuckets() != 4 {
		t.Fatalf("precondition lost: NumBuckets = %d, want 4", s.NumBuckets())
	}
	return s
}

// flatHalf is the schedule the per-bucket floor misbehaves under: one edge,
// the same 50% either side. Its rates are equal, which New permits because
// non-decreasing includes equal, and that is what makes it the right probe —
// the provision changes as obligations move across the edge even though the
// price did not.
func flatHalf(t *testing.T) Schedule {
	t.Helper()
	s, err := New([]int64{30}, []int64{5000, 5000})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.Rates()[0] != s.Rates()[1] {
		t.Fatalf("precondition lost: flatHalf's rates differ, so a change in provision could be a change in price")
	}
	return s
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// ---------------------------------------------------------------------------
// constants
// ---------------------------------------------------------------------------

func TestConstantsAreTheDocumentedValues(t *testing.T) {
	// The package doc quotes these figures in its bounds argument, and a
	// bound stated in prose beside a constant nobody checked is the defect
	// this project has shipped more than once.
	if RateScale != 10000 {
		t.Errorf("RateScale = %d, want 10000; every rate in every doc comment is in basis points", RateScale)
	}
	if MaxBuckets != 16 {
		t.Errorf("MaxBuckets = %d, want 16", MaxBuckets)
	}
	if MaxObligations != 1024 {
		t.Errorf("MaxObligations = %d, want 1024", MaxObligations)
	}
	// The doc's worst-case figure is MaxObligations * (MaxBuckets-1).
	if MaxObligations*(MaxBuckets-1) != 15360 {
		t.Errorf("worst-case comparisons = %d, but the package doc says 15,360", MaxObligations*(MaxBuckets-1))
	}
	if maxInt64 != 9223372036854775807 {
		t.Errorf("maxInt64 = %d", maxInt64)
	}
	// maxInt64 is a literal because the shift idiom does not compile. Prove
	// it is actually the machine bound rather than a plausible
	// transcription. The increment goes through a variable deliberately:
	// `maxInt64 + 1` written inline is a constant expression and is a
	// compile error, which is the same hazard the constant's own doc
	// comment names one level up.
	v := maxInt64
	v++
	if v >= 0 {
		t.Errorf("maxInt64+1 = %d, which does not wrap; maxInt64 is not the machine bound", v)
	}
}

// ---------------------------------------------------------------------------
// construction
// ---------------------------------------------------------------------------

func TestNewRejects(t *testing.T) {
	cases := []struct {
		name  string
		edges []int64
		rates []int64
		want  error
	}{
		{"nil edges", nil, []int64{0}, ErrBadBucketCount},
		{"no edges", []int64{}, []int64{0}, ErrBadBucketCount},
		{"too many edges", make([]int64, MaxBuckets), make([]int64, MaxBuckets+1), ErrBadBucketCount},
		{"one rate short", []int64{30, 60}, []int64{0, 1000}, ErrBadRateCount},
		{"one rate long", []int64{30, 60}, []int64{0, 1000, 2000, 3000}, ErrBadRateCount},
		{"no rates", []int64{30}, nil, ErrBadRateCount},
		{"negative edge", []int64{-1}, []int64{0, 1000}, ErrBadEdges},
		// A first edge of 0 makes bucket 0 the empty range [0,0): no age can
		// ever land in it, so the schedule silently has one fewer band than
		// NumBuckets reports. Accepted until the pre-deployment audit; see
		// AUDIT.md Y2. The boundary just above it is asserted legal in
		// TestNewAcceptsBoundaries, so this pair pins `<= 0` rather than
		// letting `<= 1` pass too.
		{"zero first edge", []int64{0}, []int64{0, RateScale}, ErrBadEdges},
		{"zero first edge among several", []int64{0, 30, 60}, []int64{0, 1, 2, 3}, ErrBadEdges},
		{"negative later edge", []int64{30, -1}, []int64{0, 1, 2}, ErrBadEdges},
		{"equal edges", []int64{30, 30}, []int64{0, 1, 2}, ErrBadEdges},
		{"decreasing edges", []int64{60, 30}, []int64{0, 1, 2}, ErrBadEdges},
		// Three edges, with the disorder ABOVE the first one. Every two-edge
		// case above has edges[i-1] == edges[0] by construction, so an
		// ordering loop written against the FIRST edge instead of the
		// PREVIOUS one accepts a non-monotonic set and still passes all of
		// them. Measured UNCAUGHT by tools/test_aging_sabotage.sh before
		// these two rows existed — while the parallel sabotage on the RATES
		// loop was caught, because "rates dip in the middle" below is four
		// long. Two adjacent loops, the same defect available in both, caught
		// in one and blind in the other: the asymmetry was invisible to
		// reading and it took the sweep to find.
		{"later edges out of order above the first", []int64{30, 90, 60}, []int64{0, 1, 2, 3}, ErrBadEdges},
		{"later edges equal above the first", []int64{30, 60, 60}, []int64{0, 1, 2, 3}, ErrBadEdges},
		{"negative rate", []int64{30}, []int64{-1, 1000}, ErrBadRate},
		{"rate above scale", []int64{30}, []int64{0, RateScale + 1}, ErrBadRate},
		{"rates decrease", []int64{30}, []int64{5000, 2500}, ErrRatesDecrease},
		{"rates transposed", []int64{30, 60, 90}, []int64{5000, 2500, 1000, 0}, ErrRatesDecrease},
		{"rates dip in the middle", []int64{30, 60, 90}, []int64{0, 2500, 1000, 5000}, ErrRatesDecrease},
	}
	for _, c := range cases {
		s, err := New(c.edges, c.rates)
		if err != c.want {
			t.Errorf("%s: New = %v, want %v", c.name, err, c.want)
			continue
		}
		// A rejected schedule must come back as the ZERO value, not as the
		// half-built one. Edges and Rates are the two accessors that do not
		// re-check, so handing back `s` beside the error would give a caller
		// who ignored the error a readable set of edges that never passed
		// check — and every other method would then disagree with them.
		if len(s.Edges()) != 0 || len(s.Rates()) != 0 {
			t.Errorf("%s: New returned edges %v rates %v beside %v, want the zero Schedule",
				c.name, s.Edges(), s.Rates(), err)
		}
	}
	// Non-vacuity: every sentinel above must have been reachable, or a
	// mis-wired table would report a passing suite over cases that all hit
	// the same first check.
	seen := map[error]bool{}
	for _, c := range cases {
		_, err := New(c.edges, c.rates)
		seen[err] = true
	}
	for _, want := range []error{ErrBadBucketCount, ErrBadRateCount, ErrBadEdges, ErrBadRate, ErrRatesDecrease} {
		if !seen[want] {
			t.Errorf("no case in this table produced %v, so that check is untested here", want)
		}
	}
}

func TestNewAcceptsBoundaries(t *testing.T) {
	cases := []struct {
		name  string
		edges []int64
		rates []int64
		want  int
	}{
		// Edge 1, not edge 0. A row here read `{"edge zero is legal",
		// []int64{0}, ...}` and ASSERTED the Y2 defect — so the sabotage
		// that tightened the check to `<= 0` was caught, by this table,
		// defending the wrong side. A green sweep certified it. The row is
		// now in TestNewRejects, which is where the package doc always said
		// it belonged.
		{"minimum two buckets", []int64{1}, []int64{0, RateScale}, 2},
		{"all rates zero", []int64{30, 60}, []int64{0, 0, 0}, 3},
		{"all rates at scale", []int64{30, 60}, []int64{RateScale, RateScale, RateScale}, 3},
		{"equal rates are non-decreasing", []int64{30}, []int64{5000, 5000}, 2},
	}
	for _, c := range cases {
		s, err := New(c.edges, c.rates)
		if err != nil {
			t.Errorf("%s: New = %v, want nil", c.name, err)
			continue
		}
		if s.NumBuckets() != c.want {
			t.Errorf("%s: NumBuckets = %d, want %d", c.name, s.NumBuckets(), c.want)
		}
	}
	// The maximum, built separately because its slices are generated.
	edges := make([]int64, MaxBuckets-1)
	rates := make([]int64, MaxBuckets)
	for i := range edges {
		edges[i] = int64(i + 1)
	}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("maximum schedule: New = %v, want nil", err)
	}
	if s.NumBuckets() != MaxBuckets {
		t.Errorf("maximum schedule: NumBuckets = %d, want %d", s.NumBuckets(), MaxBuckets)
	}
}

func TestNewCopiesItsInputs(t *testing.T) {
	// The whole reason Schedule's fields are unexported: a retained slice
	// would let a caller mutate a validated schedule into one that never
	// passed check, and every later call would price against it silently.
	edges := []int64{30, 60, 90}
	rates := []int64{0, 1000, 2500, 5000}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	edges[0] = -999
	rates[0] = RateScale
	rates[3] = 0

	if got := s.Edges()[0]; got != 30 {
		t.Errorf("mutating the caller's edge slice changed the schedule: Edges()[0] = %d, want 30", got)
	}
	if got := s.Rates()[0]; got != 0 {
		t.Errorf("mutating the caller's rate slice changed the schedule: Rates()[0] = %d, want 0", got)
	}
	if !s.Valid() {
		t.Errorf("the schedule became invalid after the caller mutated its own slices")
	}
}

func TestEdgesAndRatesReturnCopies(t *testing.T) {
	s := std(t)
	e := s.Edges()
	e[0] = -999
	r := s.Rates()
	r[0] = RateScale

	if got := s.Edges()[0]; got != 30 {
		t.Errorf("Edges() aliased the schedule: second read gives %d, want 30", got)
	}
	if got := s.Rates()[0]; got != 0 {
		t.Errorf("Rates() aliased the schedule: second read gives %d, want 0", got)
	}
	if !s.Valid() {
		t.Errorf("mutating an accessor's result invalidated the schedule")
	}
}

func TestZeroScheduleIsInertAndLoud(t *testing.T) {
	// Every exported method calls check rather than trusting its receiver,
	// so the zero value must fail everywhere. A method that quietly
	// succeeded on nil slices would price a portfolio against no schedule.
	var s Schedule

	if s.Valid() {
		t.Errorf("the zero Schedule reports Valid")
	}
	if n := s.NumBuckets(); n != 0 {
		t.Errorf("zero Schedule NumBuckets = %d, want 0", n)
	}
	if _, _, _, err := s.BucketRange(0); err != ErrBadBucketCount {
		t.Errorf("zero BucketRange = %v, want ErrBadBucketCount", err)
	}
	if _, err := s.BucketOf(5); err != ErrBadBucketCount {
		t.Errorf("zero BucketOf = %v, want ErrBadBucketCount", err)
	}
	if _, err := s.ReportAt(nil, 0); err != ErrBadBucketCount {
		t.Errorf("zero ReportAt = %v, want ErrBadBucketCount", err)
	}
	if _, err := s.ProvisionByBucket(Report{}); err != ErrBadBucketCount {
		t.Errorf("zero ProvisionByBucket = %v, want ErrBadBucketCount", err)
	}
	if _, err := s.Provision(Report{}); err != ErrBadBucketCount {
		t.Errorf("zero Provision = %v, want ErrBadBucketCount", err)
	}
	if _, err := s.ProvisionFor(nil, 0); err != ErrBadBucketCount {
		t.Errorf("zero ProvisionFor = %v, want ErrBadBucketCount", err)
	}
	// Edges and Rates are the two that do NOT error, and that is recorded
	// rather than fixed: they return empty slices, which is an honest
	// answer about a schedule with no bands, and making them error would
	// cost them their single-value signature for no information gained.
	if len(s.Edges()) != 0 || len(s.Rates()) != 0 {
		t.Errorf("zero Schedule accessors returned non-empty slices")
	}
}

func TestValidAcceptsAWellFormedSchedule(t *testing.T) {
	// The complement of the test above. A Valid that returned false for
	// everything would pass TestZeroScheduleIsInertAndLoud outright.
	if !std(t).Valid() {
		t.Errorf("the conventional four-bucket schedule does not report Valid")
	}
}

// ---------------------------------------------------------------------------
// Age
// ---------------------------------------------------------------------------

func TestAge(t *testing.T) {
	cases := []struct {
		name  string
		dueAt int64
		now   int64
		want  int64
		err   error
	}{
		{"due exactly now is age zero", 100, 100, 0, nil},
		{"one past due", 100, 101, 1, nil},
		{"long past due", 0, 90, 90, nil},
		{"not yet due by one", 100, 99, 0, ErrNotYetDue},
		{"not yet due by a lot", maxInt64, 0, 0, ErrNotYetDue},
		{"negative due time", -50, 50, 100, nil},

		// The uint64 span argument, at its boundaries. These are the cases
		// an int64 subtraction gets wrong, and they are stated as numbers
		// rather than reasoned about.
		{"span is exactly maxInt64", -1 - maxInt64, -1, maxInt64, nil},
		{"span is maxInt64 from zero", 0, maxInt64, maxInt64, nil},
		{"span is maxInt64 plus one", -1, maxInt64, 0, ErrOverflow},
		{"span is the full uint64 range", -1 - maxInt64, maxInt64, 0, ErrOverflow},
		{"span is 2^63 exactly", -1 - maxInt64, 0, 0, ErrOverflow},
	}
	for _, c := range cases {
		got, err := Age(c.dueAt, c.now)
		if err != c.err {
			t.Errorf("%s: Age(%d, %d) err = %v, want %v", c.name, c.dueAt, c.now, err, c.err)
			continue
		}
		if err == nil && got != c.want {
			t.Errorf("%s: Age(%d, %d) = %d, want %d", c.name, c.dueAt, c.now, got, c.want)
		}
	}
	// Non-vacuity: both error sentinels and the success path must each have
	// been reached, or this table is testing one branch under many names.
	gotNotYetDue, gotOverflow, gotOK := false, false, false
	for _, c := range cases {
		_, err := Age(c.dueAt, c.now)
		switch err {
		case nil:
			gotOK = true
		case ErrNotYetDue:
			gotNotYetDue = true
		case ErrOverflow:
			gotOverflow = true
		}
	}
	if !gotOK || !gotNotYetDue || !gotOverflow {
		t.Errorf("table did not reach all three outcomes: ok=%t notYetDue=%t overflow=%t", gotOK, gotNotYetDue, gotOverflow)
	}
}

func TestAgeAgainstExactArithmetic(t *testing.T) {
	// A differential sweep against an independent reference, rather than
	// against a restatement of the implementation. The reference uses the
	// fact that for dueAt < 0 the quantity maxInt64+dueAt is itself in
	// range, so the overflow condition can be written without performing
	// the overflowing subtraction at all.
	interesting := []int64{
		-1 - maxInt64, -1 - maxInt64 + 1, -maxInt64, -1 << 40, -1000, -1, 0,
		1, 1000, 1 << 40, maxInt64 - 1, maxInt64,
	}
	checkedOK, checkedNotYetDue, checkedOverflow := 0, 0, 0
	for _, dueAt := range interesting {
		for _, now := range interesting {
			got, err := Age(dueAt, now)
			switch {
			case now < dueAt:
				checkedNotYetDue++
				if err != ErrNotYetDue {
					t.Errorf("Age(%d, %d) = (%d, %v), want ErrNotYetDue", dueAt, now, got, err)
				}
			case dueAt < 0 && now > maxInt64+dueAt:
				checkedOverflow++
				if err != ErrOverflow {
					t.Errorf("Age(%d, %d) = (%d, %v), want ErrOverflow", dueAt, now, got, err)
				}
			default:
				checkedOK++
				// now >= dueAt and the difference is representable, so
				// the plain subtraction is exact here and is a genuine
				// second opinion.
				if err != nil || got != now-dueAt {
					t.Errorf("Age(%d, %d) = (%d, %v), want (%d, nil)", dueAt, now, got, err, now-dueAt)
				}
			}
		}
	}
	if checkedOK == 0 || checkedNotYetDue == 0 || checkedOverflow == 0 {
		t.Fatalf("sweep did not exercise all three branches: ok=%d notYetDue=%d overflow=%d",
			checkedOK, checkedNotYetDue, checkedOverflow)
	}
	t.Logf("differential sweep: %d ok, %d not-yet-due, %d overflow", checkedOK, checkedNotYetDue, checkedOverflow)
}

// ---------------------------------------------------------------------------
// the partition: every edge comparison on its own
// ---------------------------------------------------------------------------

func TestBucketOfIsHalfOpenAtEveryEdgeSeparately(t *testing.T) {
	// One assertion per edge comparison, in both directions. A fixture that
	// straddled all three edges at once would fail identically whichever
	// comparison was wrong, and the harness could not say which.
	s := std(t)
	edges := s.Edges()
	for i, edge := range edges {
		below, err := s.BucketOf(edge - 1)
		if err != nil {
			t.Fatalf("edge %d: BucketOf(%d): %v", i, edge-1, err)
		}
		at, err := s.BucketOf(edge)
		if err != nil {
			t.Fatalf("edge %d: BucketOf(%d): %v", i, edge, err)
		}
		if below != i {
			t.Errorf("edge %d (=%d): age %d is in bucket %d, want %d", i, edge, edge-1, below, i)
		}
		if at != i+1 {
			t.Errorf("edge %d (=%d): age %d is in bucket %d, want %d — an age equal to an edge belongs to the OLDER bucket",
				i, edge, edge, at, i+1)
		}
	}
}

func TestBucketOfCoversEveryBucket(t *testing.T) {
	// Non-vacuity for the partition itself: a BucketOf that returned 0
	// always, or len(edges) always, would satisfy plenty of the assertions
	// elsewhere in this file.
	s := std(t)
	seen := make([]bool, s.NumBuckets())
	for age := int64(0); age <= 200; age++ {
		i, err := s.BucketOf(age)
		if err != nil {
			t.Fatalf("BucketOf(%d): %v", age, err)
		}
		if i < 0 || i >= s.NumBuckets() {
			t.Fatalf("BucketOf(%d) = %d, outside [0,%d)", age, i, s.NumBuckets())
		}
		seen[i] = true
	}
	for i, ok := range seen {
		if !ok {
			t.Errorf("no age in [0,200] lands in bucket %d; the partition is not exhaustive over the fixture's range", i)
		}
	}
}

func TestBucketOfIsMonotoneInAge(t *testing.T) {
	// The property the monotonicity argument rests on: an obligation only
	// ever moves to a HIGHER-indexed bucket as time passes. If this fails,
	// even the exact rational provision is not non-decreasing.
	s := std(t)
	prev := 0
	for age := int64(0); age <= 200; age++ {
		i, err := s.BucketOf(age)
		if err != nil {
			t.Fatalf("BucketOf(%d): %v", age, err)
		}
		if i < prev {
			t.Fatalf("BucketOf(%d) = %d but BucketOf(%d) = %d: the bucket index fell as age rose", age, i, age-1, prev)
		}
		prev = i
	}
	if prev != s.NumBuckets()-1 {
		t.Errorf("the sweep never reached the oldest bucket (ended at %d of %d)", prev, s.NumBuckets()-1)
	}
}

func TestBucketOfRefusesNegativeAge(t *testing.T) {
	s := std(t)
	for _, age := range []int64{-1, -100, -1 - maxInt64} {
		if _, err := s.BucketOf(age); err != ErrNotYetDue {
			t.Errorf("BucketOf(%d) = %v, want ErrNotYetDue — a negative age IS a not-yet-due obligation", age, err)
		}
	}
}

func TestBucketRange(t *testing.T) {
	s := std(t)
	cases := []struct {
		i         int
		lo        int64
		hi        int64
		unbounded bool
	}{
		{0, 0, 30, false},
		{1, 30, 60, false},
		{2, 60, 90, false},
		{3, 90, 0, true},
	}
	for _, c := range cases {
		lo, hi, unbounded, err := s.BucketRange(c.i)
		if err != nil {
			t.Errorf("BucketRange(%d): %v", c.i, err)
			continue
		}
		if lo != c.lo || unbounded != c.unbounded || (!unbounded && hi != c.hi) {
			t.Errorf("BucketRange(%d) = (%d, %d, %t), want (%d, %d, %t)", c.i, lo, hi, unbounded, c.lo, c.hi, c.unbounded)
		}
	}
	for _, i := range []int{-1, 4, 100} {
		if _, _, _, err := s.BucketRange(i); err != ErrBadBucketIndex {
			t.Errorf("BucketRange(%d) = %v, want ErrBadBucketIndex", i, err)
		}
	}
	// Exactly one bucket is unbounded, and it is the last. A BucketRange
	// that reported unbounded for all of them would satisfy the table above
	// for bucket 3 and is excluded here.
	unboundedCount := 0
	for i := 0; i < s.NumBuckets(); i++ {
		_, _, unbounded, err := s.BucketRange(i)
		if err != nil {
			t.Fatalf("BucketRange(%d): %v", i, err)
		}
		if unbounded {
			unboundedCount++
			if i != s.NumBuckets()-1 {
				t.Errorf("bucket %d is unbounded above but is not the last", i)
			}
		}
	}
	if unboundedCount != 1 {
		t.Errorf("%d buckets report unbounded, want exactly 1", unboundedCount)
	}
}

func TestBucketRangeAgreesWithBucketOf(t *testing.T) {
	// The accessor exists so a caller does not reconstruct the half-open
	// convention and get it wrong. That is only worth anything if the
	// accessor and the classifier agree, so they are checked against each
	// other rather than each against the same table.
	s := std(t)
	for i := 0; i < s.NumBuckets(); i++ {
		lo, hi, unbounded, err := s.BucketRange(i)
		if err != nil {
			t.Fatalf("BucketRange(%d): %v", i, err)
		}
		if !unbounded && lo == hi {
			// Both causes are named, because this message used to name only
			// one of them and the OTHER was the live defect: equal adjacent
			// edges were refused, a first edge of 0 was not, and a {0}
			// schedule reaching here would have been misdiagnosed by its own
			// assertion. See AUDIT.md Y2.
			t.Fatalf("bucket %d is empty ([%d,%d)); New should have refused it — equal adjacent edges, or a first edge of 0", i, lo, hi)
		}
		got, err := s.BucketOf(lo)
		if err != nil {
			t.Fatalf("BucketOf(%d): %v", lo, err)
		}
		if got != i {
			t.Errorf("bucket %d starts at %d but BucketOf(%d) = %d", i, lo, lo, got)
		}
		if unbounded {
			continue
		}
		got, err = s.BucketOf(hi - 1)
		if err != nil {
			t.Fatalf("BucketOf(%d): %v", hi-1, err)
		}
		if got != i {
			t.Errorf("bucket %d ends below %d but BucketOf(%d) = %d", i, hi, hi-1, got)
		}
		got, err = s.BucketOf(hi)
		if err != nil {
			t.Fatalf("BucketOf(%d): %v", hi, err)
		}
		if got != i+1 {
			t.Errorf("bucket %d's upper bound %d classifies as bucket %d, want %d", i, hi, got, i+1)
		}
	}
}

// ---------------------------------------------------------------------------
// ReportAt
// ---------------------------------------------------------------------------

func TestReportAtPartitions(t *testing.T) {
	s := std(t)
	now := int64(1000)
	obs := []Obligation{
		{Amount: 100, DueAt: now},      // age 0   -> bucket 0
		{Amount: 200, DueAt: now - 29}, // age 29  -> bucket 0
		{Amount: 300, DueAt: now - 30}, // age 30  -> bucket 1
		{Amount: 400, DueAt: now - 59}, // age 59  -> bucket 1
		{Amount: 500, DueAt: now - 60}, // age 60  -> bucket 2
		{Amount: 600, DueAt: now - 89}, // age 89  -> bucket 2
		{Amount: 700, DueAt: now - 90}, // age 90  -> bucket 3
		{Amount: 800, DueAt: now - 900},
	}
	rep, err := s.ReportAt(obs, now)
	if err != nil {
		t.Fatalf("ReportAt: %v", err)
	}
	want := []int64{300, 700, 1100, 1500}
	if len(rep.Buckets) != len(want) {
		t.Fatalf("Buckets has length %d, want %d", len(rep.Buckets), len(want))
	}
	for i, w := range want {
		if rep.Buckets[i] != w {
			t.Errorf("Buckets[%d] = %d, want %d", i, rep.Buckets[i], w)
		}
	}
	if rep.Total != 3600 {
		t.Errorf("Total = %d, want 3600", rep.Total)
	}
	// Precondition on the fixture itself: every bucket must be non-empty,
	// or the assertions above are reporting on a narrower partition than
	// they look like they cover.
	for i, b := range rep.Buckets {
		if b == 0 {
			t.Errorf("fixture leaves bucket %d empty; it no longer exercises the whole partition", i)
		}
	}
}

func TestTheCrossFootIsBlindToAMisfiledObligation(t *testing.T) {
	// The measurement, not the assumption. `sum(Buckets) == Total` is the
	// weakest claim available over a report, and this fixture quantifies
	// exactly how weak: moving one obligation across one edge leaves both
	// the total and the cross-foot untouched, and changes the answer.
	s := std(t)
	now := int64(1000)

	right := []Obligation{{Amount: 1000, DueAt: now - 29}} // bucket 0, rate 0
	wrong := []Obligation{{Amount: 1000, DueAt: now - 30}} // bucket 1, rate 1000

	repRight, err := s.ReportAt(right, now)
	if err != nil {
		t.Fatalf("ReportAt(right): %v", err)
	}
	repWrong, err := s.ReportAt(wrong, now)
	if err != nil {
		t.Fatalf("ReportAt(wrong): %v", err)
	}

	// Both cross-foot. This is the blindness.
	for _, rep := range []Report{repRight, repWrong} {
		var sum int64
		for _, b := range rep.Buckets {
			sum += b
		}
		if sum != rep.Total {
			t.Fatalf("a report from ReportAt failed to cross-foot: %d != %d", sum, rep.Total)
		}
	}
	if repRight.Total != repWrong.Total {
		t.Fatalf("the two fixtures differ in total (%d vs %d), so this is not a misfiling test",
			repRight.Total, repWrong.Total)
	}

	// And the bucket vector — the thing every classification assertion in
	// this file uses instead — does see it.
	if repRight.Buckets[0] == repWrong.Buckets[0] {
		t.Errorf("the bucket vector did not change across the edge, so there is nothing for the cross-foot to be blind to")
	}

	provRight, err := s.Provision(repRight)
	if err != nil {
		t.Fatalf("Provision(right): %v", err)
	}
	provWrong, err := s.Provision(repWrong)
	if err != nil {
		t.Fatalf("Provision(wrong): %v", err)
	}
	if provRight != 0 {
		t.Errorf("provision for a 1000 obligation at age 29 = %d, want 0 (bucket 0 is priced at 0)", provRight)
	}
	if provWrong != 100 {
		t.Errorf("provision for a 1000 obligation at age 30 = %d, want 100 (10%% of 1000)", provWrong)
	}
	t.Logf("one obligation, one day either side of one edge: cross-foot identical, provision %d vs %d",
		provRight, provWrong)
}

func TestReportAtRejects(t *testing.T) {
	s := std(t)
	now := int64(1000)

	if _, err := s.ReportAt([]Obligation{{Amount: 0, DueAt: now}}, now); err != ErrBadAmount {
		t.Errorf("zero amount = %v, want ErrBadAmount", err)
	}
	if _, err := s.ReportAt([]Obligation{{Amount: -1, DueAt: now}}, now); err != ErrBadAmount {
		t.Errorf("negative amount = %v, want ErrBadAmount", err)
	}
	if _, err := s.ReportAt([]Obligation{{Amount: 1, DueAt: now + 1}}, now); err != ErrNotYetDue {
		t.Errorf("not yet due = %v, want ErrNotYetDue", err)
	}
	if _, err := s.ReportAt([]Obligation{{Amount: 1, DueAt: -1}}, maxInt64); err != ErrOverflow {
		t.Errorf("unrepresentable age = %v, want ErrOverflow", err)
	}
	if _, err := s.ReportAt([]Obligation{
		{Amount: maxInt64, DueAt: now},
		{Amount: 1, DueAt: now},
	}, now); err != ErrOverflow {
		t.Errorf("total overflow = %v, want ErrOverflow", err)
	}
	// One obligation of exactly maxInt64 is REFUSED, and that assertion is the
	// inverse of what stood here. It read `want nil`, because the
	// running-total guard is `>` and not `>=` so maxInt64 does not wrap — true
	// about wrapping, and the report it let through could not be priced:
	// Provision refused the very report ReportAt had just returned with a nil
	// error. That is Y1. The refusal now comes from the pricing guard, so the
	// two guards are distinguished by the three cases below rather than
	// conflated by this one.
	if _, err := s.ReportAt([]Obligation{{Amount: maxInt64, DueAt: now}}, now); err != ErrOverflow {
		t.Errorf("one obligation of exactly maxInt64 = %v, want ErrOverflow", err)
	}
	// The pricing bound, exactly: accepted at the bound, refused one above it.
	// This is the `>` vs `>=` pair for the pricing guard specifically.
	priceableTotal := maxInt64 / RateScale
	if rep, err := s.ReportAt([]Obligation{{Amount: priceableTotal, DueAt: now}}, now); err != nil {
		t.Errorf("a total of exactly maxInt64/RateScale = %v, want nil", err)
	} else if rep.Total != priceableTotal {
		t.Errorf("Total = %d, want %d", rep.Total, priceableTotal)
	}
	if _, err := s.ReportAt([]Obligation{{Amount: priceableTotal + 1, DueAt: now}}, now); err != ErrOverflow {
		t.Errorf("a total one above maxInt64/RateScale = %v, want ErrOverflow", err)
	}
	// The pricing guard is on the running TOTAL and not on each amount: two
	// individually-priceable obligations whose sum is not priceable. A guard
	// written against `ob.Amount` would accept this and hand back a report
	// Provision cannot price — Y1 again, one refactor later.
	half := priceableTotal/2 + 1
	if _, err := s.ReportAt([]Obligation{
		{Amount: half, DueAt: now},
		{Amount: half, DueAt: now - 100},
	}, now); err != ErrOverflow {
		t.Errorf("two priceable amounts summing above the bound = %v, want ErrOverflow", err)
	}
	// And the WRAPPING guard, which is a different branch: it is reachable
	// only for an amount within RateScale of maxInt64, where `maxInt64-total`
	// is the quantity that goes negative and the pricing guard cannot see it
	// because the sum has already wrapped. Dropping it leaves a report with a
	// NEGATIVE Total and a nil error.
	if _, err := s.ReportAt([]Obligation{
		{Amount: 1, DueAt: now},
		{Amount: maxInt64, DueAt: now},
	}, now); err != ErrOverflow {
		t.Errorf("an amount that wraps the running total = %v, want ErrOverflow", err)
	}

	tooMany := make([]Obligation, MaxObligations+1)
	for i := range tooMany {
		tooMany[i] = Obligation{Amount: 1, DueAt: now}
	}
	if _, err := s.ReportAt(tooMany, now); err != ErrTooManyObligations {
		t.Errorf("%d obligations = %v, want ErrTooManyObligations", len(tooMany), err)
	}
	// The bound is inclusive, and that is asserted rather than assumed: an
	// off-by-one here would make the documented cap 1023.
	exactly := tooMany[:MaxObligations]
	rep, err := s.ReportAt(exactly, now)
	if err != nil {
		t.Fatalf("exactly MaxObligations = %v, want nil", err)
	}
	if rep.Total != MaxObligations {
		t.Errorf("Total = %d, want %d", rep.Total, MaxObligations)
	}

	// A refusal must refuse the WHOLE call. A partial report that silently
	// dropped the bad entry is the failure mode this asserts against: the
	// good obligation comes first, so an implementation that accumulated
	// before validating would have something to return.
	if _, err := s.ReportAt([]Obligation{
		{Amount: 500, DueAt: now - 100},
		{Amount: 0, DueAt: now},
	}, now); err != ErrBadAmount {
		t.Errorf("a bad entry after a good one = %v, want ErrBadAmount", err)
	}
}

func TestReportAtEmptyIsZeroAndNotAnError(t *testing.T) {
	s := std(t)
	for _, obs := range [][]Obligation{nil, {}} {
		rep, err := s.ReportAt(obs, 1000)
		if err != nil {
			t.Fatalf("ReportAt(empty): %v", err)
		}
		if rep.Total != 0 {
			t.Errorf("Total = %d, want 0", rep.Total)
		}
		if len(rep.Buckets) != s.NumBuckets() {
			t.Errorf("Buckets has length %d, want %d even when empty", len(rep.Buckets), s.NumBuckets())
		}
		prov, err := s.Provision(rep)
		if err != nil {
			t.Fatalf("Provision of an empty report: %v", err)
		}
		if prov != 0 {
			t.Errorf("provision of nothing = %d, want 0", prov)
		}
	}
}

func TestReportAtDoesNotAliasAcrossCalls(t *testing.T) {
	// Each call allocates its own bucket slice. A shared one would make two
	// reports taken minutes apart silently equal, which is the shape a
	// realm storing a prior report would hit and never see.
	s := std(t)
	now := int64(1000)
	a, err := s.ReportAt([]Obligation{{Amount: 10, DueAt: now}}, now)
	if err != nil {
		t.Fatalf("ReportAt: %v", err)
	}
	b, err := s.ReportAt([]Obligation{{Amount: 20, DueAt: now - 100}}, now)
	if err != nil {
		t.Fatalf("ReportAt: %v", err)
	}
	if a.Buckets[0] != 10 || a.Total != 10 {
		t.Errorf("the first report changed when the second was taken: %v total %d", a.Buckets, a.Total)
	}
	if b.Buckets[3] != 20 {
		t.Errorf("second report Buckets[3] = %d, want 20", b.Buckets[3])
	}
}

// ---------------------------------------------------------------------------
// the provision, and the floor
// ---------------------------------------------------------------------------

func TestProvisionByBucketSumsToProvision(t *testing.T) {
	// Provision is DEFINED as this sum, so the test is not checking
	// arithmetic — it is pinning the definition. A later refactor that
	// computed the headline number independently would break here, which is
	// the point: the line items a reader sees and the number in the ledger
	// must not be able to disagree.
	s := std(t)
	now := int64(1000)
	obs := []Obligation{
		{Amount: 1234, DueAt: now - 5},
		{Amount: 5678, DueAt: now - 45},
		{Amount: 999, DueAt: now - 75},
		{Amount: 4321, DueAt: now - 365},
	}
	rep, err := s.ReportAt(obs, now)
	if err != nil {
		t.Fatalf("ReportAt: %v", err)
	}
	parts, err := s.ProvisionByBucket(rep)
	if err != nil {
		t.Fatalf("ProvisionByBucket: %v", err)
	}
	prov, err := s.Provision(rep)
	if err != nil {
		t.Fatalf("Provision: %v", err)
	}
	// The line-item column has one entry per bucket. A longer or shorter one
	// still sums to the same provision — Provision ignores the length — so
	// the length is asserted here or nowhere.
	if len(parts) != s.NumBuckets() {
		t.Fatalf("ProvisionByBucket returned %d line items, want %d", len(parts), s.NumBuckets())
	}
	var sum int64
	nonZero := 0
	for _, p := range parts {
		sum += p
		if p != 0 {
			nonZero++
		}
	}
	if sum != prov {
		t.Errorf("line items sum to %d but Provision = %d", sum, prov)
	}
	if nonZero < 2 {
		t.Fatalf("only %d line items are non-zero; this fixture does not exercise the sum", nonZero)
	}
	// Spelled out, so the expected numbers are in the record and not only
	// in the arithmetic: 0% of 6912, 10% of 5678, 25% of 999, 50% of 4321.
	want := []int64{0, 567, 249, 2160}
	for i, w := range want {
		if parts[i] != w {
			t.Errorf("line item %d = %d, want %d", i, parts[i], w)
		}
	}
	if prov != 2976 {
		t.Errorf("Provision = %d, want 2976", prov)
	}
}

func TestFloorIsPerBucketNotAtTheEnd(t *testing.T) {
	// The counterexample the package doc states in full, pinned here so a
	// later "fix" that moves to a single floor at the end fails the suite
	// rather than silently changing every published number.
	s := flatHalf(t)
	now := int64(1000)

	// Two obligations of 1, both inside the first bucket.
	together := []Obligation{{Amount: 1, DueAt: now - 1}, {Amount: 1, DueAt: now - 2}}
	// The same two, one aged across the single edge at 30.
	apart := []Obligation{{Amount: 1, DueAt: now - 1}, {Amount: 1, DueAt: now - 30}}

	repTogether, err := s.ReportAt(together, now)
	if err != nil {
		t.Fatalf("ReportAt(together): %v", err)
	}
	repApart, err := s.ReportAt(apart, now)
	if err != nil {
		t.Fatalf("ReportAt(apart): %v", err)
	}
	if repTogether.Buckets[0] != 2 || repTogether.Buckets[1] != 0 {
		t.Fatalf("precondition lost: together buckets = %v, want [2 0]", repTogether.Buckets)
	}
	if repApart.Buckets[0] != 1 || repApart.Buckets[1] != 1 {
		t.Fatalf("precondition lost: apart buckets = %v, want [1 1]", repApart.Buckets)
	}
	if repTogether.Total != repApart.Total {
		t.Fatalf("the two states differ in total; this is not a floor test")
	}

	provTogether, err := s.Provision(repTogether)
	if err != nil {
		t.Fatalf("Provision(together): %v", err)
	}
	provApart, err := s.Provision(repApart)
	if err != nil {
		t.Fatalf("Provision(apart): %v", err)
	}
	if provTogether != 1 {
		t.Errorf("provision with both in bucket 0 = %d, want 1 (floor(2*5000/10000))", provTogether)
	}
	if provApart != 0 {
		t.Errorf("provision with one in each bucket = %d, want 0 (floor(5000/10000) twice)", provApart)
	}

	// The number one floor at the end would have produced, computed here so
	// the two are compared rather than asserted to differ.
	endFloor := func(rep Report) int64 {
		var num int64
		for i, b := range rep.Buckets {
			num += b * s.Rates()[i]
		}
		return num / RateScale
	}
	if endFloor(repTogether) != 1 || endFloor(repApart) != 1 {
		t.Fatalf("the end-floor reference gives %d and %d; it should be 1 in both states",
			endFloor(repTogether), endFloor(repApart))
	}
	if provApart == endFloor(repApart) {
		t.Errorf("the per-bucket floor agrees with one floor at the end on the one fixture built to separate them")
	}
	t.Logf("same two obligations, same total: per-bucket floor %d -> %d as one ages across the edge; one floor at the end stays 1",
		provTogether, provApart)
}

func TestProvisionRejects(t *testing.T) {
	s := std(t)

	if _, err := s.Provision(Report{Buckets: []int64{1, 2, 3}, Total: 6}); err != ErrBadReport {
		t.Errorf("three buckets against a four-bucket schedule = %v, want ErrBadReport", err)
	}
	if _, err := s.Provision(Report{Buckets: nil, Total: 0}); err != ErrBadReport {
		t.Errorf("nil buckets = %v, want ErrBadReport", err)
	}
	if _, err := s.Provision(Report{Buckets: []int64{1, 2, 3, 4}, Total: 99}); err != ErrCrossFoot {
		t.Errorf("wrong total = %v, want ErrCrossFoot", err)
	}
	if _, err := s.Provision(Report{Buckets: []int64{1, -2, 3, 4}, Total: 6}); err != ErrBadAmount {
		t.Errorf("negative bucket = %v, want ErrBadAmount", err)
	}
	// Per-bucket pricing overflow: a bucket above maxInt64/RateScale cannot
	// be multiplied by a rate.
	big := maxInt64/RateScale + 1
	if _, err := s.Provision(Report{Buckets: []int64{big, 0, 0, 0}, Total: big}); err != ErrOverflow {
		t.Errorf("unpriceable bucket = %v, want ErrOverflow", err)
	}
	// And the running-sum guard, which is a different branch and is
	// reachable only because the per-bucket guard is checked after it. Two
	// buckets whose sum wraps, with the first one priceable.
	priceable := maxInt64 / RateScale
	if _, err := s.Provision(Report{Buckets: []int64{priceable, maxInt64, 0, 0}, Total: 0}); err != ErrOverflow {
		t.Errorf("bucket sum overflow = %v, want ErrOverflow", err)
	}
	// The boundary itself is accepted, so the guard is `>` and not `>=`.
	if _, err := s.Provision(Report{Buckets: []int64{priceable, 0, 0, 0}, Total: priceable}); err != nil {
		t.Errorf("a bucket of exactly maxInt64/RateScale = %v, want nil", err)
	}
	// The cross-foot must refuse BOTH directions. Written as an inequality
	// rather than as `!=` it would still refuse the overstated report above
	// and would let an understated Total through — and understating the Total
	// is the direction that understates a provision, so it is the one a
	// reader would not notice.
	if _, err := s.Provision(Report{Buckets: []int64{1, 2, 3, 4}, Total: 3}); err != ErrCrossFoot {
		t.Errorf("understated total = %v, want ErrCrossFoot", err)
	}
	// The guard ORDER inside ProvisionByBucket, which the code comments claim
	// is load-bearing: the pricing guard is per bucket and must not be taken
	// from the report's Total, because the Total is not trusted until the
	// cross-foot that runs after the loop. A report whose Total understates an
	// unpriceable bucket is therefore an OVERFLOW and not merely a cross-foot
	// failure — a Total-driven guard would report the weaker error and would
	// have let the multiplication happen first.
	if _, err := s.Provision(Report{Buckets: []int64{big, 0, 0, 0}, Total: 0}); err != ErrOverflow {
		t.Errorf("unpriceable bucket under an understated total = %v, want ErrOverflow", err)
	}
	// ProvisionByBucket must refuse identically; Provision is defined in
	// terms of it, so a divergence here would mean one of them validates
	// and the other does not.
	if _, err := s.ProvisionByBucket(Report{Buckets: []int64{1, 2, 3, 4}, Total: 99}); err != ErrCrossFoot {
		t.Errorf("ProvisionByBucket wrong total = %v, want ErrCrossFoot", err)
	}
}

func TestProvisionAtTheRateBoundaries(t *testing.T) {
	now := int64(1000)
	obs := []Obligation{
		{Amount: 1000, DueAt: now},
		{Amount: 2000, DueAt: now - 50},
		{Amount: 3000, DueAt: now - 500},
	}

	all, err := New([]int64{30, 60}, []int64{RateScale, RateScale, RateScale})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	prov, err := all.ProvisionFor(obs, now)
	if err != nil {
		t.Fatalf("ProvisionFor: %v", err)
	}
	if prov != 6000 {
		t.Errorf("provision at 100%% = %d, want 6000 (the whole balance)", prov)
	}

	none, err := New([]int64{30, 60}, []int64{0, 0, 0})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	prov, err = none.ProvisionFor(obs, now)
	if err != nil {
		t.Fatalf("ProvisionFor: %v", err)
	}
	if prov != 0 {
		t.Errorf("provision at 0%% = %d, want 0", prov)
	}
}

func TestProvisionNeverExceedsTheBalance(t *testing.T) {
	// A rate is capped at RateScale, so the provision cannot exceed what is
	// owed. Checked over a sweep rather than one case, because the claim is
	// about every schedule and not about one.
	g := newLCG(20261010)
	for trial := 0; trial < 300; trial++ {
		s := randomSchedule(t, g)
		obs, now := randomObligations(t, g, 24)
		rep, err := s.ReportAt(obs, now)
		if err != nil {
			t.Fatalf("trial %d: ReportAt: %v", trial, err)
		}
		prov, err := s.Provision(rep)
		if err != nil {
			t.Fatalf("trial %d: Provision: %v", trial, err)
		}
		if prov < 0 {
			t.Fatalf("trial %d: provision %d is negative", trial, prov)
		}
		if prov > rep.Total {
			t.Fatalf("trial %d: provision %d exceeds the balance %d", trial, prov, rep.Total)
		}
	}
}

func TestProvisionForEqualsTheTwoSteps(t *testing.T) {
	g := newLCG(7)
	agreed := 0
	for trial := 0; trial < 200; trial++ {
		s := randomSchedule(t, g)
		obs, now := randomObligations(t, g, 16)
		one, err1 := s.ProvisionFor(obs, now)
		rep, err2 := s.ReportAt(obs, now)
		if err1 != nil || err2 != nil {
			t.Fatalf("trial %d: ProvisionFor %v / ReportAt %v", trial, err1, err2)
		}
		two, err := s.Provision(rep)
		if err != nil {
			t.Fatalf("trial %d: Provision: %v", trial, err)
		}
		if one != two {
			t.Fatalf("trial %d: ProvisionFor = %d but ReportAt+Provision = %d", trial, one, two)
		}
		if one != 0 {
			agreed++
		}
	}
	if agreed == 0 {
		t.Fatalf("every trial produced a provision of 0, so the agreement above is vacuous")
	}
	t.Logf("%d of 200 trials produced a non-zero provision", agreed)
}

func TestEveryReportAtReportCanBePriced(t *testing.T) {
	// The assertion whose ABSENCE was finding Y1, stated as the implication
	// it is: if ReportAt returns a report with a nil error, Provision must
	// price that report with a nil error. The two functions guarded different
	// overflow thresholds — maxInt64 against maxInt64/RateScale, a factor of
	// 10,000 apart — so ReportAt handed back reports Provision refused.
	//
	// The suite could not have caught it before: TestProvisionForEqualsTheTwoSteps
	// above composes the two calls but over randomObligations, whose amounts
	// are nowhere near the bound, and TestProvisionRejects exercises the
	// per-bucket guard with a report built BY HAND rather than by ReportAt.
	// Composing the two calls is not enough; they have to be composed at the
	// boundary where their preconditions differ. That is the lesson, and it is
	// why the amounts below are chosen rather than drawn.
	s := std(t)
	now := int64(10000)
	bound := maxInt64 / RateScale

	type fixture struct {
		name string
		obs  []Obligation
	}
	fixtures := []fixture{
		{"one small", []Obligation{{Amount: 1, DueAt: now - 1}}},
		{"just under the bound", []Obligation{{Amount: bound - 1, DueAt: now - 1}}},
		{"exactly the bound", []Obligation{{Amount: bound, DueAt: now - 1}}},
		{"one over the bound", []Obligation{{Amount: bound + 1, DueAt: now - 1}}},
		{"maxInt64", []Obligation{{Amount: maxInt64, DueAt: now - 1}}},
		{"two halves of the bound", []Obligation{
			{Amount: bound / 2, DueAt: now - 1},
			{Amount: bound / 2, DueAt: now - 100},
		}},
		{"two halves, one over", []Obligation{
			{Amount: bound/2 + 1, DueAt: now - 1},
			{Amount: bound/2 + 1, DueAt: now - 100},
		}},
		{"the bound spread over every bucket", []Obligation{
			{Amount: bound / 4, DueAt: now},
			{Amount: bound / 4, DueAt: now - 45},
			{Amount: bound / 4, DueAt: now - 75},
			{Amount: bound / 4, DueAt: now - 500},
		}},
		{"wrapping the running total", []Obligation{
			{Amount: 1, DueAt: now},
			{Amount: maxInt64, DueAt: now},
		}},
	}

	priced, refused := 0, 0
	for _, f := range fixtures {
		rep, err := s.ReportAt(f.obs, now)
		if err != nil {
			refused++
			continue
		}
		if _, perr := s.Provision(rep); perr != nil {
			t.Errorf("%s: ReportAt succeeded (Total %d) but Provision = %v — a report this package produced and cannot price",
				f.name, rep.Total, perr)
			continue
		}
		if _, perr := s.ProvisionByBucket(rep); perr != nil {
			t.Errorf("%s: Provision priced the report but ProvisionByBucket = %v", f.name, perr)
			continue
		}
		priced++
	}
	// Non-vacuity in BOTH directions. All-refused would make the implication
	// trivially true, which is the shape a tightened guard could produce
	// silently; all-priced would mean the fixtures never reach the bound.
	if priced == 0 {
		t.Fatalf("every fixture was refused by ReportAt, so the implication is vacuous")
	}
	if refused == 0 {
		t.Fatalf("no fixture was refused by ReportAt, so none of them reach the pricing bound")
	}
	t.Logf("%d of %d fixtures reported and priced; %d refused at report time. bound = %d",
		priced, len(fixtures), refused, bound)
}

// ---------------------------------------------------------------------------
// monotonicity, at its true strength
// ---------------------------------------------------------------------------

func TestProvisionNearlyMonotone(t *testing.T) {
	// The invariant the discovery record got wrong. The strong form — the
	// provision is non-decreasing in `now` — is FALSE under the per-bucket
	// floor, and [TestFloorIsPerBucketNotAtTheEnd] exhibits a two-obligation
	// counterexample. What holds is two weaker statements, and both are
	// asserted here:
	//
	//   1. the EXACT rational provision is non-decreasing, compared as
	//      integer numerators over the shared denominator RateScale;
	//   2. the integer provision falls by strictly less than
	//      min(NumBuckets, len(obs)).
	//
	// The sweep also records the largest drop it actually saw, and FAILS if
	// it saw none: a sweep that never produced a drop would pass while
	// saying nothing at all about the bound.
	g := newLCG(31337)
	maxDrop := int64(0)
	drops := 0
	steps := 0

	for trial := 0; trial < 400; trial++ {
		s := randomSchedule(t, g)
		k := int64(s.NumBuckets())
		n := int(g.intn(12)) + 1

		// All amounts 1 and all ages small, so obligations cross edges
		// often and the floors bite. A sweep with large amounts almost
		// never loses anything to a floor and would measure nothing.
		obs := make([]Obligation, n)
		for i := range obs {
			obs[i] = Obligation{Amount: 1, DueAt: -int64(g.intn(40))}
		}

		var prevInt, prevExact int64
		first := true
		for now := int64(0); now <= 160; now++ {
			rep, err := s.ReportAt(obs, now)
			if err != nil {
				t.Fatalf("trial %d now %d: ReportAt: %v", trial, now, err)
			}
			prov, err := s.Provision(rep)
			if err != nil {
				t.Fatalf("trial %d now %d: Provision: %v", trial, now, err)
			}
			// The exact rational provision, as a numerator over RateScale.
			// Amounts are 1 and n <= 12, so this cannot overflow.
			var exact int64
			rates := s.Rates()
			for i, b := range rep.Buckets {
				exact += b * rates[i]
			}

			if !first {
				if exact < prevExact {
					t.Fatalf("trial %d now %d: the EXACT provision fell, %d -> %d. That is the claim that survives, and it did not",
						trial, now, prevExact, exact)
				}
				if prov < prevInt {
					drop := prevInt - prov
					drops++
					if drop > maxDrop {
						maxDrop = drop
					}
					bound := int64(minInt(int(k), n))
					if drop >= bound {
						t.Fatalf("trial %d now %d: the integer provision fell by %d, which is not strictly less than min(NumBuckets=%d, len(obs)=%d)",
							trial, now, drop, k, n)
					}
				}
				steps++
			}
			prevInt, prevExact, first = prov, exact, false
		}
	}

	if drops == 0 {
		t.Fatalf("the sweep observed no drop in %d steps, so the bound it asserts is untested", steps)
	}
	t.Logf("%d steps, %d drops, largest drop %d — the proven bound is strictly below min(NumBuckets, len(obs))",
		steps, drops, maxDrop)
}

// spreadDrop builds the worst shape for the per-bucket floor at k buckets and
// a single flat rate: k obligations of amount 1, first all in bucket 0 and
// then one in each bucket. It returns the provision in each state.
//
// The edges are 1..k-1 and the ages are 0..k-1, so the second state puts
// exactly one obligation in every bucket — asserted, not assumed, because an
// off-by-one in the age ladder would quietly collapse two buckets and
// understate the drop.
func spreadDrop(t *testing.T, k int, rate int64) (together, apart int64) {
	t.Helper()
	edges := make([]int64, k-1)
	rates := make([]int64, k)
	for i := range edges {
		edges[i] = int64(i + 1)
	}
	for i := range rates {
		rates[i] = rate
	}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("k=%d: New: %v", k, err)
	}

	all := make([]Obligation, k)
	one := make([]Obligation, k)
	for i := 0; i < k; i++ {
		all[i] = Obligation{Amount: 1, DueAt: 0}
		one[i] = Obligation{Amount: 1, DueAt: -int64(i)}
	}
	repAll, err := s.ReportAt(all, 0)
	if err != nil {
		t.Fatalf("k=%d: ReportAt(all): %v", k, err)
	}
	repOne, err := s.ReportAt(one, 0)
	if err != nil {
		t.Fatalf("k=%d: ReportAt(one): %v", k, err)
	}
	if repAll.Buckets[0] != int64(k) {
		t.Fatalf("k=%d: the together state is %v, want all %d in bucket 0", k, repAll.Buckets, k)
	}
	for i, b := range repOne.Buckets {
		if b != 1 {
			t.Fatalf("k=%d: the apart state is %v, want exactly 1 in every bucket (bucket %d has %d)",
				k, repOne.Buckets, i, b)
		}
	}
	if repAll.Total != repOne.Total {
		t.Fatalf("k=%d: the two states differ in total", k)
	}
	together, err = s.Provision(repAll)
	if err != nil {
		t.Fatalf("k=%d: Provision(all): %v", k, err)
	}
	apart, err = s.Provision(repOne)
	if err != nil {
		t.Fatalf("k=%d: Provision(one): %v", k, err)
	}
	return together, apart
}

func TestTheMonotonicityBoundIsAttained(t *testing.T) {
	// The random sweep above reported a largest drop of 1, and that is a
	// property of the sweep and not of the package: with random rates the
	// shape that loses the most to the floors almost never comes up. This
	// test constructs it, at every bucket count the package allows, so the
	// bound in the package doc is stated at its real strength.
	//
	// A rate of RateScale-1 is the worst flat rate: n obligations of amount
	// 1 all in one bucket price to floor(n*(RateScale-1)/RateScale) = n-1
	// for any n <= RateScale, and one obligation per bucket prices to 0 in
	// every bucket. So the drop is exactly min(NumBuckets, len(obs)) - 1 —
	// the largest value the proven bound permits. The bound is therefore
	// TIGHT, not merely sound, and no slack is available to a future
	// implementation that wanted some.
	for k := 2; k <= MaxBuckets; k++ {
		together, apart := spreadDrop(t, k, RateScale-1)
		if apart != 0 {
			t.Errorf("k=%d: one-per-bucket prices to %d, want 0", k, apart)
		}
		if together != int64(k-1) {
			t.Errorf("k=%d: all-in-one-bucket prices to %d, want %d", k, together, k-1)
		}
		drop := together - apart
		bound := int64(minInt(k, k)) // min(NumBuckets, len(obs)); len(obs) == k here
		if drop != bound-1 {
			t.Errorf("k=%d: drop %d, want %d — the bound is min(%d,%d)=%d and should be attained exactly",
				k, drop, bound-1, k, k, bound)
		}
		if drop >= bound {
			t.Fatalf("k=%d: drop %d violates the proven bound of strictly less than %d", k, drop, bound)
		}
	}
	// And the flat-50% schedule, which is the shape the package doc's
	// two-obligation counterexample generalises: the drop is floor(k/2).
	for k := 2; k <= MaxBuckets; k++ {
		together, apart := spreadDrop(t, k, RateScale/2)
		if apart != 0 || together != int64(k/2) {
			t.Errorf("k=%d at 50%%: %d -> %d, want %d -> 0", k, together, apart, k/2)
		}
	}
	t.Logf("at every bucket count in [2,%d] the drop reaches min(NumBuckets,len(obs))-1 at rate %d, and floor(k/2) at 50%%",
		MaxBuckets, RateScale-1)
}

func TestExactProvisionFallsIfTheRatesAreAllowedToDecrease(t *testing.T) {
	// Why New refuses a decreasing rate schedule. The refusal is not
	// fastidiousness: with a falling rate even the EXACT provision — the one
	// claim this package still makes — is not non-decreasing in `now`. The
	// counterexample is built by hand out of a schedule New would reject,
	// so the reason for the rule is in the record rather than only its
	// enforcement.
	bad := Schedule{edges: []int64{30}, rates: []int64{RateScale, 0}}
	if bad.Valid() {
		t.Fatalf("New's refusal is not what makes this schedule invalid; the fixture no longer demonstrates anything")
	}
	if err := bad.check(); err != ErrRatesDecrease {
		t.Fatalf("check = %v, want ErrRatesDecrease", err)
	}

	// Price it by hand, exactly, with no floors involved at all.
	exactAt := func(now int64) int64 {
		var num int64
		for _, ob := range []Obligation{{Amount: 1000, DueAt: 0}} {
			age := now - ob.DueAt
			i := 0
			if age >= bad.edges[0] {
				i = 1
			}
			num += ob.Amount * bad.rates[i]
		}
		return num
	}
	young, old := exactAt(29), exactAt(30)
	if old >= young {
		t.Fatalf("the hand-priced fixture did not fall: %d -> %d", young, old)
	}
	t.Logf("with a decreasing rate the exact provision falls %d -> %d as one obligation crosses the edge; this is what ErrRatesDecrease prevents",
		young, old)
}

// ---------------------------------------------------------------------------
// the degenerate two-bucket case, and the off-by-one in the discovery record
// ---------------------------------------------------------------------------

// strictlyOverdue mirrors r/invoices' own predicate, which is `now >
// dueHeight` — strictly passed, so an invoice at exactly its due height is
// due and not yet late.
func strictlyOverdue(ob Obligation, now int64) bool { return now > ob.DueAt }

func TestTwoBucketScheduleReproducesStrictlyOverdue(t *testing.T) {
	// The claim that identified r/invoices as this package's CONSUMER
	// rather than its incumbent: a two-bucket schedule priced {0, 100%}
	// reproduces `OverdueFrom` exactly.
	//
	// It reproduces it at edge 1. DISCOVERY.md § 1 says edge 0, and that is
	// off by one: `isOverdue` is strict, so an obligation due exactly now
	// has age 0 and must land in the UNPRICED bucket. Both schedules are
	// evaluated here and the overstatement is quantified, because an
	// off-by-one on a half-open boundary is the failure this package is
	// most exposed to and the record shipped one in the very sentence that
	// found the consumer.
	now := int64(1000)
	obs := []Obligation{
		{Amount: 100, DueAt: now},     // due today: NOT overdue
		{Amount: 200, DueAt: now},     // due today: NOT overdue
		{Amount: 400, DueAt: now - 1}, // overdue by one
		{Amount: 800, DueAt: now - 90},
	}
	var reference, dueExactlyNow int64
	for _, ob := range obs {
		if strictlyOverdue(ob, now) {
			reference += ob.Amount
		} else {
			dueExactlyNow += ob.Amount
		}
	}
	if reference == 0 || dueExactlyNow == 0 {
		t.Fatalf("fixture does not separate the two cases: overdue %d, due-today %d", reference, dueExactlyNow)
	}

	right, err := New([]int64{1}, []int64{0, RateScale})
	if err != nil {
		t.Fatalf("New(edge 1): %v", err)
	}
	got, err := right.ProvisionFor(obs, now)
	if err != nil {
		t.Fatalf("ProvisionFor(edge 1): %v", err)
	}
	if got != reference {
		t.Errorf("edge 1 gives %d, want %d — it should reproduce `now > dueAt` exactly", got, reference)
	}

	// The off-by-one is now UNBUILDABLE rather than merely documented: a first
	// edge of 0 is ErrBadEdges since the pre-deployment audit (AUDIT.md Y2).
	//
	// So the figure this test used to print — edge 0 = 1500 against edge 1's
	// 1200, overstating by 300 — can no longer be produced by running the
	// schedule, and DISCOVERY.md § 4a(ii) cites it. The overstatement is
	// therefore still DERIVED here, from the fixture rather than from the
	// broken schedule: it is exactly the balance due today, which the loop
	// above already separates out. A record citing a transcript that cannot
	// reproduce is a defect this project has shipped before, so the number
	// stays reachable even though the path that produced it is closed.
	if _, err := New([]int64{0}, []int64{0, RateScale}); err != ErrBadEdges {
		t.Errorf("New(edge 0) = %v, want ErrBadEdges — the off-by-one must not be expressible", err)
	}
	if dueExactlyNow == 0 {
		t.Fatal("the overstatement is zero, so this fixture no longer demonstrates the off-by-one")
	}
	t.Logf("edge 1 = %d (matches isOverdue); edge 0 would have given %d, overstating by %d — every obligation due exactly today — and is now refused at New",
		got, got+dueExactlyNow, dueExactlyNow)

	// And the other half of the correspondence: an obligation that is not
	// yet due is REFUSED here, where OverdueFrom simply skips it. So the
	// equivalence holds over the due-or-later set, which is what the
	// package doc says and is the caller's filter to apply.
	withFuture := append([]Obligation{{Amount: 1, DueAt: now + 1}}, obs...)
	if _, err := right.ProvisionFor(withFuture, now); err != ErrNotYetDue {
		t.Errorf("a not-yet-due obligation = %v, want ErrNotYetDue", err)
	}
}

// ---------------------------------------------------------------------------
// test infrastructure
// ---------------------------------------------------------------------------

// lcg is a fixed linear congruential generator. A deterministic sequence is
// required rather than preferred: a test that fails on one chain's random
// draw and passes on another is not a gate. The constants are Knuth's MMIX.
type lcg struct{ s uint64 }

func newLCG(seed uint64) *lcg { return &lcg{s: seed} }

func (g *lcg) next() uint64 {
	g.s = g.s*6364136223846793005 + 1442695040888963407
	return g.s
}

// intn returns a value in [0, n). The high bits are used because the low bits
// of an LCG have short periods — the bottom bit alternates — which would make
// the sweeps above land on even ages far too often and quietly weaken every
// trial.
func (g *lcg) intn(n int32) int32 {
	if n <= 0 {
		return 0
	}
	return int32((g.next() >> 33) % uint64(n))
}

func TestLCGCoversTheRangeItIsAskedFor(t *testing.T) {
	// The generator is test infrastructure, so it gets its own check: a
	// broken intn returning 0 forever would make every sweep above pass
	// vacuously. A property suite whose generator was never checked has no
	// measured coverage at all.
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

// randomSchedule returns a valid schedule with between 2 and 6 buckets and
// non-decreasing rates. It asserts its own output is valid, so a generator
// that drifted into producing rejected schedules would show up as a failure
// here rather than as a sweep that silently stopped sweeping.
func randomSchedule(t *testing.T, g *lcg) Schedule {
	t.Helper()
	k := int(g.intn(5)) + 2 // 2..6 buckets
	edges := make([]int64, k-1)
	prev := int64(0)
	for i := range edges {
		prev += int64(g.intn(25)) + 1
		edges[i] = prev
	}
	rates := make([]int64, k)
	r := int64(0)
	for i := range rates {
		r += int64(g.intn(3000))
		if r > RateScale {
			r = RateScale
		}
		rates[i] = r
	}
	s, err := New(edges, rates)
	if err != nil {
		t.Fatalf("randomSchedule produced an invalid schedule: edges %v rates %v: %v", edges, rates, err)
	}
	return s
}

// randomObligations returns up to n due obligations and the `now` they are
// due against. Every DueAt is at or before now by construction, so the sweeps
// above measure the arithmetic and not the refusal path.
func randomObligations(t *testing.T, g *lcg, n int32) ([]Obligation, int64) {
	t.Helper()
	now := int64(100000)
	count := int(g.intn(n)) + 1
	obs := make([]Obligation, count)
	for i := range obs {
		obs[i] = Obligation{
			Amount: int64(g.intn(5000)) + 1,
			DueAt:  now - int64(g.intn(400)),
		}
	}
	return obs, now
}

func TestRandomGeneratorsProduceVariety(t *testing.T) {
	// Both generators are load-bearing for four sweeps, so their output is
	// measured rather than trusted. A randomSchedule that always returned
	// two buckets, or randomObligations that always returned one obligation,
	// would narrow every sweep above without failing anything.
	g := newLCG(99)
	bucketCounts := map[int]bool{}
	obCounts := map[int]bool{}
	rateVariety := false
	for i := 0; i < 300; i++ {
		s := randomSchedule(t, g)
		bucketCounts[s.NumBuckets()] = true
		rates := s.Rates()
		if rates[0] != rates[len(rates)-1] {
			rateVariety = true
		}
		obs, _ := randomObligations(t, g, 16)
		obCounts[len(obs)] = true
	}
	if len(bucketCounts) < 5 {
		t.Errorf("randomSchedule produced only %d distinct bucket counts in 300 draws, want 5 (2..6)", len(bucketCounts))
	}
	if len(obCounts) < 10 {
		t.Errorf("randomObligations produced only %d distinct lengths in 300 draws", len(obCounts))
	}
	if !rateVariety {
		t.Errorf("every generated schedule had a flat rate curve; the sweeps never exercise a priced band boundary")
	}
}
