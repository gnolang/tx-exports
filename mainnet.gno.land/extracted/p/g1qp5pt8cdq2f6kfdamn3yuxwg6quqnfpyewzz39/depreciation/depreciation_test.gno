package depreciation

import (
	"testing"
)

// Every fixture here asserts its own preconditions before asserting the
// property it is named for. The reason is specific to this package: nearly
// every interesting claim has a degenerate case that satisfies it vacuously —
// a straight-line schedule whose basis divides evenly never exercises the
// rounding, a declining-balance schedule that reaches salvage early never
// exercises the clamp at Life, and a telescoping trial whose cuts all land on
// exact period boundaries passes under the very accumulator implementation the
// package doc says is wrong. A test that does not assert it reached the
// interesting case is reporting on the case it happened to get.

// ---------------------------------------------------------------------------
// fixtures
// ---------------------------------------------------------------------------

// slRounding is the straight-line fixture used wherever rounding matters.
// Basis is 90000 over a life of 7, which does not divide evenly; every test
// using it asserts that.
//
// It is NOT sufficient on its own, and the reason was measured rather than
// reasoned. 90000 = 12857*7 + 1, and a remainder of 1 means n*1 < 7 for every
// interior n, so floor(90000n/7) equals n*floor(90000/7) at every single
// period this fixture has. The sabotage that replaces the total-truncating
// formula with a per-period-truncating one is therefore INVISIBLE here — it
// was reported UNCAUGHT on the first harness run. [slResidual] is the fixture
// with a remainder large enough to tell them apart; a check that basis does
// not divide evenly is a weaker precondition than it looks.
func slRounding(t *testing.T) Schedule {
	t.Helper()
	s, err := New(100000, 10000, 7)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.Basis()%int64(s.Life) == 0 {
		t.Fatalf("precondition lost: basis %d divides evenly by life %d, so this fixture no longer exercises rounding", s.Basis(), s.Life)
	}
	return s
}

// slResidual is the straight-line fixture whose remainder is large enough that
// truncating the accumulated total and truncating each period give different
// numbers. Basis is 900 over a life of 7: 900 = 128*7 + 4, and 4n exceeds 7
// from the second period on. The fixture asserts that divergence exists rather
// than assuming the remainder is big enough, because "big enough" depends on
// both the remainder and the life.
func slResidual(t *testing.T) Schedule {
	t.Helper()
	s, err := New(1000, 100, 7)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	perPeriod := s.Basis() / int64(s.Life)
	diverges := 0
	for n := int64(1); n < int64(s.Life); n++ {
		if (s.Basis()*n)/int64(s.Life) != perPeriod*n {
			diverges++
		}
	}
	if diverges == 0 {
		t.Fatalf("precondition lost: with basis %d over life %d, truncating the total and truncating each period agree at every period, so this fixture cannot tell them apart", s.Basis(), s.Life)
	}
	return s
}

// dbClamping is the declining-balance fixture whose carrying amount is still
// far above salvage one period before Life, so the clamp in CarryingAt is
// doing the work the doc claims. 1/10 over a life of 5 decays far too slowly
// to reach a 10% salvage floor on its own.
func dbClamping(t *testing.T) Schedule {
	t.Helper()
	s, err := NewDeclining(100000, 10000, 5, 1, 10)
	if err != nil {
		t.Fatalf("NewDeclining: %v", err)
	}
	last, err := s.CarryingAt(s.Life - 1)
	if err != nil {
		t.Fatalf("CarryingAt(Life-1): %v", err)
	}
	if last <= s.Salvage {
		t.Fatalf("precondition lost: carrying at Life-1 is %d, already at or below salvage %d, so the clamp at Life is not exercised", last, s.Salvage)
	}
	return s
}

// dbFloorEarly reaches the salvage floor inside the loop, well before Life, so
// it exercises the early-exit and the partial-charge truncation in CarryingAt
// that dbClamping never reaches.
func dbFloorEarly(t *testing.T) Schedule {
	t.Helper()
	s, err := NewDeclining(100000, 15000, 20, 9, 10)
	if err != nil {
		t.Fatalf("NewDeclining: %v", err)
	}
	early, err := s.CarryingAt(1)
	if err != nil {
		t.Fatalf("CarryingAt(1): %v", err)
	}
	if early != s.Salvage {
		t.Fatalf("precondition lost: carrying at period 1 is %d, want salvage %d; this fixture no longer exercises the in-loop floor", early, s.Salvage)
	}
	if s.Life <= 1 {
		t.Fatalf("precondition lost: life %d, so reaching the floor at period 1 is just the n>=Life clamp", s.Life)
	}
	return s
}

// ---------------------------------------------------------------------------
// construction
// ---------------------------------------------------------------------------

func TestNewRejects(t *testing.T) {
	cases := []struct {
		name          string
		cost, salvage int64
		life          int32
		want          error
	}{
		{"zero cost", 0, 0, 10, ErrBadCost},
		{"negative cost", -1, 0, 10, ErrBadCost},
		{"negative salvage", 1000, -1, 10, ErrBadSalvage},
		{"salvage equals cost", 1000, 1000, 10, ErrBadSalvage},
		{"salvage above cost", 1000, 1001, 10, ErrBadSalvage},
		{"zero life", 1000, 0, 0, ErrBadLife},
		{"negative life", 1000, 0, -1, ErrBadLife},
		{"life above MaxLife", 1000, 0, MaxLife + 1, ErrBadLife},
		{"basis overflows at life", maxInt64, 0, MaxLife, ErrOverflow},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := New(tc.cost, tc.salvage, tc.life)
			if err != tc.want {
				t.Fatalf("New(%d,%d,%d) error = %v, want %v", tc.cost, tc.salvage, tc.life, err, tc.want)
			}
			if got != (Schedule{}) {
				t.Errorf("a rejected New returned %+v, want the zero Schedule", got)
			}
		})
	}
}

func TestNewAcceptsBoundaries(t *testing.T) {
	// Life exactly at MaxLife.
	s, err := New(1000, 0, MaxLife)
	if err != nil {
		t.Fatalf("New at MaxLife: %v", err)
	}
	if s.Life != MaxLife {
		t.Errorf("Life = %d, want %d", s.Life, int32(MaxLife))
	}

	// Basis exactly at the overflow precondition's bound, which must pass
	// while one more must not. Without both halves the bound is untested:
	// a check of `>=` instead of `>` would pass the rejection case.
	bound := maxInt64 / int64(MaxLife)
	if _, err := New(bound, 0, MaxLife); err != nil {
		t.Fatalf("New at the exact basis bound %d: %v", bound, err)
	}
	if _, err := New(bound+1, 0, MaxLife); err != ErrOverflow {
		t.Fatalf("New one past the basis bound: error = %v, want %v", err, ErrOverflow)
	}

	// The bound must then actually hold through the widest multiplication
	// CarryingAt performs, which is Basis*(Life-1).
	wide, err := New(bound, 0, MaxLife)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	c, err := wide.CarryingAt(MaxLife - 1)
	if err != nil {
		t.Fatalf("CarryingAt(MaxLife-1) on the bound fixture: %v", err)
	}
	if c < 0 || c > wide.Cost {
		t.Errorf("CarryingAt(MaxLife-1) = %d, outside [0, %d]; the overflow precondition does not cover the widest product", c, wide.Cost)
	}
}

func TestNewDecliningRejects(t *testing.T) {
	cases := []struct {
		name     string
		cost     int64
		salvage  int64
		life     int32
		num, den int64
		want     error
	}{
		{"zero numerator", 1000, 0, 10, 0, 10, ErrBadRate},
		{"negative numerator", 1000, 0, 10, -1, 10, ErrBadRate},
		{"zero denominator", 1000, 0, 10, 1, 0, ErrBadRate},
		{"negative denominator", 1000, 0, 10, 1, -10, ErrBadRate},
		{"rate of one", 1000, 0, 10, 10, 10, ErrBadRate},
		{"rate above one", 1000, 0, 10, 11, 10, ErrBadRate},
		{"cost overflows at denominator", maxInt64/10 + 1, 0, 10, 2, 10, ErrOverflow},
		// The field checks run ahead of the rate checks, so a schedule
		// that is bad in both ways reports the field. Asserting it pins
		// the order rather than leaving it to whichever branch moves.
		{"bad cost outranks bad rate", 0, 0, 10, 10, 10, ErrBadCost},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := NewDeclining(tc.cost, tc.salvage, tc.life, tc.num, tc.den); err != tc.want {
				t.Fatalf("NewDeclining error = %v, want %v", err, tc.want)
			}
		})
	}

	// Boundary: cost exactly at the bound passes, one past does not.
	bound := maxInt64 / 10
	if _, err := NewDeclining(bound, 0, 10, 2, 10); err != nil {
		t.Fatalf("NewDeclining at the exact cost bound: %v", err)
	}
}

func TestBadMethodRejected(t *testing.T) {
	// Reachable only through a struct literal, which is why it is tested:
	// the constructors cannot produce it, and a realm deserialising a
	// stored Schedule can.
	cases := []struct {
		name string
		m    Method
	}{
		{"zero method", Method(0)},
		{"unknown method", Method(7)},
		{"one past declining", Method(3)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s := Schedule{Cost: 1000, Salvage: 100, Life: 10, Method: tc.m}
			if err := s.check(); err != ErrBadMethod {
				t.Fatalf("check() = %v, want %v", err, ErrBadMethod)
			}
			if s.Valid() {
				t.Error("Valid() = true for an unknown method")
			}
			if _, err := s.CarryingAt(1); err != ErrBadMethod {
				t.Errorf("CarryingAt = %v, want %v", err, ErrBadMethod)
			}
		})
	}
}

func TestValidAcceptsAWellFormedSchedule(t *testing.T) {
	// The positive half of Valid, which the suite was missing: every other
	// assertion on it checks that a BAD schedule is rejected, so a Valid that
	// returned false unconditionally passed the whole suite. Found by the
	// sabotage harness, not by reading.
	for _, s := range []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)} {
		if !s.Valid() {
			t.Errorf("%s fixture reports not Valid: check() = %v", s.Method.String(), s.check())
		}
	}
}

func TestZeroScheduleIsInertAndLoud(t *testing.T) {
	var s Schedule
	if s.Valid() {
		t.Fatal("the zero Schedule reports Valid")
	}
	// Every entry point must refuse it, because a Schedule can arrive from a
	// struct literal or a deserialised realm field without passing a
	// constructor. A method that trusted its receiver would answer Cost=0
	// confidently.
	if _, err := s.CarryingAt(3); err != ErrBadCost {
		t.Errorf("CarryingAt = %v, want %v", err, ErrBadCost)
	}
	if _, err := s.AccumulatedAt(3); err != ErrBadCost {
		t.Errorf("AccumulatedAt = %v, want %v", err, ErrBadCost)
	}
	if _, err := s.Charge(0, 3); err != ErrBadCost {
		t.Errorf("Charge = %v, want %v", err, ErrBadCost)
	}
	if _, err := s.FullyDepreciatedAt(0, Monthly); err != ErrBadCost {
		t.Errorf("FullyDepreciatedAt = %v, want %v", err, ErrBadCost)
	}

	// Charge must report the SCHEDULE's problem ahead of the span's, which is
	// the only observable consequence of Charge running check() itself rather
	// than inheriting it from CarryingAt. On a forward span CarryingAt's own
	// check masks it exactly — so without this case, deleting Charge's check
	// is invisible, which is how the harness found the gap. A realm handed
	// ErrBadSpan for a malformed Schedule would go looking at its dates.
	if _, err := s.Charge(3, 0); err != ErrBadCost {
		t.Errorf("Charge(3,0) on the zero Schedule = %v, want %v (the schedule, not the span)", err, ErrBadCost)
	}
	// Same shape one level along: a bad span on a VALID schedule is the span.
	good := slRounding(t)
	if _, err := good.Charge(3, 0); err != ErrBadSpan {
		t.Errorf("Charge(3,0) on a valid schedule = %v, want %v", err, ErrBadSpan)
	}
}

func TestInternalBoundsAreTheMachineBounds(t *testing.T) {
	// maxInt64 and maxInt32 are the subject of every overflow precondition in
	// this package, and every boundary test above derives its fixture FROM
	// them — New(maxInt64/MaxLife, …) and so on. So a wrong constant moves the
	// test and the code together and nothing notices: the harness reported
	// halving maxInt64 as UNCAUGHT across the whole suite.
	//
	// Asserted by behaviour rather than against a copied literal, which would
	// be the restated-number defect CLAUDE.md § 4a names. A value is the
	// largest int64 exactly when adding one to it wraps negative.
	m64 := maxInt64
	if m64 <= 0 {
		t.Fatalf("maxInt64 = %d, not positive", m64)
	}
	if m64+1 > 0 {
		t.Errorf("maxInt64 = %d is not the largest int64: adding one gives %d, still positive", m64, m64+1)
	}

	m32 := maxInt32
	if m32 <= 0 {
		t.Fatalf("maxInt32 = %d, not positive", m32)
	}
	if int64(int32(m32)) != m32 {
		t.Errorf("maxInt32 = %d does not survive a round trip through int32", m32)
	}
	over := m32 + 1
	if int64(int32(over)) == over {
		t.Errorf("maxInt32 = %d is not the largest int32: %d also survives the round trip", m32, over)
	}

	// minInt64Const, which Periods' hostile fixtures are built from. Asserted
	// by behaviour for the same reason as the two above: it is the smallest
	// int64 exactly when subtracting one from it wraps positive.
	n64 := minInt64Const
	if n64 >= 0 {
		t.Fatalf("minInt64Const = %d, not negative", n64)
	}
	if n64-1 < 0 {
		t.Errorf("minInt64Const = %d is not the smallest int64: subtracting one gives %d, still negative", n64, n64-1)
	}
	// And the distinction that the Periods defect turned on. -maxInt64 is the
	// smallest NEGATABLE int64 and minInt64Const is one below it; a suite that
	// treats them as interchangeable tests the broken guard's good case and
	// calls the hole covered, which is exactly what happened here.
	if n64 == -maxInt64 {
		t.Error("minInt64Const equals -maxInt64; the two must differ by one, or every Periods wrap fixture below collapses onto the shape the old guard already handled")
	}
	if n64+1 != -maxInt64 {
		t.Errorf("minInt64Const + 1 = %d, want -maxInt64 = %d", n64+1, -maxInt64)
	}
}

// ---------------------------------------------------------------------------
// Method
// ---------------------------------------------------------------------------

func TestMethodValidAndString(t *testing.T) {
	cases := []struct {
		m     Method
		valid bool
		str   string
	}{
		{StraightLine, true, "straight-line"},
		{DecliningBalance, true, "declining-balance"},
		{Method(0), false, "invalid"},
		{Method(3), false, "invalid"},
		{Method(255), false, "invalid"},
	}
	for _, tc := range cases {
		if got := tc.m.Valid(); got != tc.valid {
			t.Errorf("Method(%d).Valid() = %t, want %t", uint8(tc.m), got, tc.valid)
		}
		if got := tc.m.String(); got != tc.str {
			t.Errorf("Method(%d).String() = %q, want %q", uint8(tc.m), got, tc.str)
		}
	}
	// The zero Method's string is specified as "invalid" and not "" — a
	// realm rendering it without checking Valid should print something that
	// reads as wrong rather than something that reads as absent.
	if Method(0).String() == "" {
		t.Error("the zero Method renders as the empty string")
	}
}

// ---------------------------------------------------------------------------
// straight line
// ---------------------------------------------------------------------------

func TestStraightLineIsClosedFormAndTruncatesTowardCost(t *testing.T) {
	s := slRounding(t)

	// Hand-computed from Cost - (Basis*n)/Life with Basis=90000, Life=7.
	// These are written out rather than derived from the same expression the
	// implementation uses, which would assert nothing.
	want := []int64{100000, 87143, 74286, 61429, 48572, 35715, 22858, 10000}
	inexact := 0
	for n := int32(0); n < int32(len(want)); n++ {
		got, err := s.CarryingAt(n)
		if err != nil {
			t.Fatalf("CarryingAt(%d): %v", n, err)
		}
		if got != want[n] {
			t.Errorf("CarryingAt(%d) = %d, want %d", n, got, want[n])
		}
		if n > 0 && n < s.Life && (s.Basis()*int64(n))%int64(s.Life) != 0 {
			inexact++
		}
	}
	if inexact == 0 {
		t.Fatal("precondition lost: no interior period had an inexact division, so truncation was never exercised")
	}

	// Truncating the accumulated figure means the carrying amount is at or
	// above the exact real-valued one. That direction is the conservative one
	// for an asset register: it never understates what the asset is worth by
	// more than a unit, and it is a property of the formula rather than of
	// these particular numbers.
	for n := int32(1); n < s.Life; n++ {
		got, _ := s.CarryingAt(n)
		exactNumer := s.Basis() * int64(n)
		if got*int64(s.Life) < s.Cost*int64(s.Life)-exactNumer {
			t.Errorf("CarryingAt(%d) = %d is below the exact value; truncation ran the wrong way", n, got)
		}
	}
}

func TestStraightLineTruncatesTheTotalNotThePeriod(t *testing.T) {
	// The distinction [slResidual] exists for. A schedule that computes a
	// per-period charge and multiplies loses the remainder every period; one
	// that truncates the accumulated total loses it once. The second is
	// correct — it is what makes the charges over a full life sum to exactly
	// the basis — and the two differ by only a unit or two, which is why no
	// other fixture here notices.
	s := slResidual(t)

	// Hand-computed as Cost - floor(900n/7), Cost = 1000.
	want := []int64{1000, 872, 743, 615, 486, 358, 229, 100}
	perPeriodWrong := []int64{}
	naive := s.Basis() / int64(s.Life)
	for n := int32(0); n < int32(len(want)); n++ {
		got, err := s.CarryingAt(n)
		if err != nil {
			t.Fatalf("CarryingAt(%d): %v", n, err)
		}
		if got != want[n] {
			t.Errorf("CarryingAt(%d) = %d, want %d", n, got, want[n])
		}
		if n > 0 && n < s.Life {
			perPeriodWrong = append(perPeriodWrong, s.Cost-naive*int64(n))
		}
	}

	// The precondition, asserted against the values actually returned: at
	// least one interior period must differ from what the naive per-period
	// formula gives, or this test is a duplicate of the one above.
	differ := 0
	for i, wrong := range perPeriodWrong {
		if want[i+1] != wrong {
			differ++
		}
	}
	if differ == 0 {
		t.Fatal("precondition lost: the naive per-period formula agrees at every interior period")
	}

	// The property that follows and is the reason it matters: the charges over
	// a full life sum to the basis exactly, which the naive formula cannot do
	// whenever the division is inexact.
	var total int64
	for n := int32(0); n < s.Life; n++ {
		c, err := s.Charge(n, n+1)
		if err != nil {
			t.Fatalf("Charge(%d,%d): %v", n, n+1, err)
		}
		total += c
	}
	if total != s.Basis() {
		t.Errorf("per-period charges sum to %d, want basis %d", total, s.Basis())
	}
	if naive*int64(s.Life) >= s.Basis() {
		t.Fatalf("precondition lost: the naive constant charge %d over %d periods reaches the basis %d, so it would have summed correctly too", naive, s.Life, s.Basis())
	}
}

func TestStraightLineExactDivisionHasNoResidual(t *testing.T) {
	// The complement of slRounding: when the basis divides evenly the per
	// period charge is constant and the schedule has no rounding residual at
	// all. Without this case the suite cannot tell a correct implementation
	// from one whose rounding happens to cancel.
	s, err := New(120000, 0, 12)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if s.Basis()%int64(s.Life) != 0 {
		t.Fatalf("precondition lost: basis %d does not divide evenly by life %d", s.Basis(), s.Life)
	}
	per := s.Basis() / int64(s.Life)
	for n := int32(1); n <= s.Life; n++ {
		got, err := s.Charge(n-1, n)
		if err != nil {
			t.Fatalf("Charge(%d,%d): %v", n-1, n, err)
		}
		if got != per {
			t.Errorf("Charge(%d,%d) = %d, want the constant %d", n-1, n, got, per)
		}
	}
}

// ---------------------------------------------------------------------------
// declining balance
// ---------------------------------------------------------------------------

func TestDecliningBalanceCharges(t *testing.T) {
	s, err := NewDeclining(100000, 10000, 10, 2, 10)
	if err != nil {
		t.Fatalf("NewDeclining: %v", err)
	}
	// Hand-computed: each period charges floor(c*2/10) of the remaining
	// carrying amount.
	want := []int64{100000, 80000, 64000, 51200, 40960, 32768, 26215, 20972, 16778, 13423, 10000}
	for n := int32(0); n < int32(len(want)); n++ {
		got, err := s.CarryingAt(n)
		if err != nil {
			t.Fatalf("CarryingAt(%d): %v", n, err)
		}
		if got != want[n] {
			t.Errorf("CarryingAt(%d) = %d, want %d", n, got, want[n])
		}
	}
	// Early periods must charge strictly more than late ones; that is the
	// whole point of the method and distinguishes it from straight line.
	first, _ := s.Charge(0, 1)
	second, _ := s.Charge(1, 2)
	if first <= second {
		t.Errorf("first charge %d is not greater than the second %d; this is not declining", first, second)
	}
}

func TestDecliningBalanceLastPeriodAbsorbsTheRemainder(t *testing.T) {
	s := dbClamping(t)

	penultimate, err := s.CarryingAt(s.Life - 1)
	if err != nil {
		t.Fatalf("CarryingAt(Life-1): %v", err)
	}
	atLife, err := s.CarryingAt(s.Life)
	if err != nil {
		t.Fatalf("CarryingAt(Life): %v", err)
	}
	if atLife != s.Salvage {
		t.Fatalf("CarryingAt(Life) = %d, want salvage %d", atLife, s.Salvage)
	}

	lastCharge, err := s.Charge(s.Life-1, s.Life)
	if err != nil {
		t.Fatalf("Charge(Life-1,Life): %v", err)
	}
	if lastCharge != penultimate-s.Salvage {
		t.Errorf("last charge = %d, want %d", lastCharge, penultimate-s.Salvage)
	}

	// The documented and surprising consequence: the final charge can be far
	// larger than the one before it, because this package does not cross over
	// to straight line. Asserting it means a future crossover cannot be added
	// silently.
	prevCharge, err := s.Charge(s.Life-2, s.Life-1)
	if err != nil {
		t.Fatalf("Charge(Life-2,Life-1): %v", err)
	}
	if lastCharge <= prevCharge {
		t.Fatalf("precondition lost: last charge %d is not larger than the previous %d, so this fixture no longer demonstrates the clamp absorbing the remainder", lastCharge, prevCharge)
	}
}

func TestDecliningBalanceStopsAtTheFloor(t *testing.T) {
	s := dbFloorEarly(t)

	// Once the floor is reached it is never left, for every later period, and
	// the clamp inside the loop — not just the n>=Life clamp — is what put it
	// there. The fixture asserts that distinction.
	for n := int32(1); n <= s.Life+3; n++ {
		got, err := s.CarryingAt(n)
		if err != nil {
			t.Fatalf("CarryingAt(%d): %v", n, err)
		}
		if got != s.Salvage {
			t.Errorf("CarryingAt(%d) = %d, want salvage %d", n, got, s.Salvage)
		}
	}
	// And no charge is posted after the floor: an asset at salvage is done.
	for n := int32(1); n <= s.Life+2; n++ {
		got, err := s.Charge(n, n+1)
		if err != nil {
			t.Fatalf("Charge(%d,%d): %v", n, n+1, err)
		}
		if got != 0 {
			t.Errorf("Charge(%d,%d) = %d, want 0 past the floor", n, n+1, got)
		}
	}
	// The total charged still equals the basis exactly — the in-loop clamp
	// must not overshoot the floor.
	total, err := s.Charge(0, s.Life)
	if err != nil {
		t.Fatalf("Charge(0,Life): %v", err)
	}
	if total != s.Basis() {
		t.Errorf("total charged = %d, want basis %d", total, s.Basis())
	}
}

// ---------------------------------------------------------------------------
// the clamps and monotonicity, both methods
// ---------------------------------------------------------------------------

func TestCarryingAtClampsBothEnds(t *testing.T) {
	for _, s := range []Schedule{slRounding(t), dbClamping(t)} {
		for _, n := range []int32{0, -1, -1000, -maxInt32Const} {
			got, err := s.CarryingAt(n)
			if err != nil {
				t.Fatalf("%s CarryingAt(%d): %v", s.Method.String(), n, err)
			}
			if got != s.Cost {
				t.Errorf("%s CarryingAt(%d) = %d, want cost %d", s.Method.String(), n, got, s.Cost)
			}
		}
		for _, n := range []int32{s.Life, s.Life + 1, s.Life + 1000, maxInt32Const} {
			got, err := s.CarryingAt(n)
			if err != nil {
				t.Fatalf("%s CarryingAt(%d): %v", s.Method.String(), n, err)
			}
			if got != s.Salvage {
				t.Errorf("%s CarryingAt(%d) = %d, want salvage %d", s.Method.String(), n, got, s.Salvage)
			}
		}
	}
}

// maxInt32Const is written as a literal rather than as int32(1)<<31 - 1,
// which does not compile: the shift overflows int32 before the subtraction.
const maxInt32Const int32 = 2147483647

// minInt64Const is the one int64 whose magnitude is not representable as a
// positive int64, which is why it gets its own name instead of -maxInt64.
// Those two are DIFFERENT NUMBERS and the difference is the whole of the
// Periods defect: -maxInt64 was the suite's only wrap fixture, it is the one
// shape the broken guard caught, and so the hole read as covered. See
// TestInternalBoundsAreTheMachineBounds for the assertion that keeps them
// apart.
const minInt64Const int64 = -9223372036854775808

func TestDecliningScheduleWhoseChargeTruncatesToZero(t *testing.T) {
	// The documented degenerate case, pinned so it is a declared behaviour and
	// not an accident nobody noticed. A declining charge is (c*RateNum)/RateDen
	// in integers, so a cost small enough against the denominator charges zero
	// forever and the whole basis falls in the final period.
	//
	// It is also the shape that defeats CarryingAt's early exit at the floor,
	// which is the claim [MaxLife]'s doc now makes about the loop's cost, so
	// this test is what stops that claim from being a guess.
	s, err := NewDeclining(1, 0, 10, 1, 2)
	if err != nil {
		t.Fatalf("NewDeclining: %v", err)
	}
	// Preconditions, asserted rather than assumed: the fixture only means what
	// it says while the first charge really does truncate away.
	if s.Cost*s.RateNum >= s.RateDen {
		t.Fatalf("precondition lost: cost %d * num %d = %d, not below den %d; this fixture no longer truncates to zero", s.Cost, s.RateNum, s.Cost*s.RateNum, s.RateDen)
	}
	if s.Life < 3 {
		t.Fatalf("precondition lost: life %d is too short to distinguish 'never charges' from 'charges at the clamp'", s.Life)
	}

	for n := int32(1); n < s.Life; n++ {
		got, err := s.CarryingAt(n)
		if err != nil {
			t.Fatalf("CarryingAt(%d): %v", n, err)
		}
		if got != s.Cost {
			t.Errorf("CarryingAt(%d) = %d, want cost %d: the charge truncates to zero, so nothing should have been booked yet", n, got, s.Cost)
		}
	}
	// And at Life the clamp books the entire basis at once.
	atLife, err := s.CarryingAt(s.Life)
	if err != nil {
		t.Fatalf("CarryingAt(Life): %v", err)
	}
	if atLife != s.Salvage {
		t.Errorf("CarryingAt(Life) = %d, want salvage %d", atLife, s.Salvage)
	}
	last, err := s.Charge(s.Life-1, s.Life)
	if err != nil {
		t.Fatalf("Charge(Life-1, Life): %v", err)
	}
	if last != s.Basis() {
		t.Errorf("the final period charges %d, want the whole basis %d: a schedule that charges nothing until the clamp must charge everything at it", last, s.Basis())
	}
}

func TestCarryingAtIsMonotoneAndBounded(t *testing.T) {
	for _, s := range []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)} {
		prev := s.Cost
		for n := int32(0); n <= s.Life+2; n++ {
			got, err := s.CarryingAt(n)
			if err != nil {
				t.Fatalf("%s CarryingAt(%d): %v", s.Method.String(), n, err)
			}
			if got > prev {
				t.Errorf("%s CarryingAt(%d) = %d rose above CarryingAt(%d) = %d", s.Method.String(), n, got, n-1, prev)
			}
			if got < s.Salvage || got > s.Cost {
				t.Errorf("%s CarryingAt(%d) = %d outside [%d, %d]", s.Method.String(), n, got, s.Salvage, s.Cost)
			}
			prev = got
		}
	}
}

func TestAccumulatedAtComplementsCarrying(t *testing.T) {
	for _, s := range []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)} {
		for n := int32(-2); n <= s.Life+2; n++ {
			acc, err := s.AccumulatedAt(n)
			if err != nil {
				t.Fatalf("%s AccumulatedAt(%d): %v", s.Method.String(), n, err)
			}
			carry, err := s.CarryingAt(n)
			if err != nil {
				t.Fatalf("%s CarryingAt(%d): %v", s.Method.String(), n, err)
			}
			if acc+carry != s.Cost {
				t.Errorf("%s at n=%d: accumulated %d + carrying %d != cost %d", s.Method.String(), n, acc, carry, s.Cost)
			}
		}
		full, err := s.AccumulatedAt(s.Life)
		if err != nil {
			t.Fatalf("%s AccumulatedAt(Life): %v", s.Method.String(), err)
		}
		if full != s.Basis() {
			t.Errorf("%s AccumulatedAt(Life) = %d, want basis %d", s.Method.String(), full, s.Basis())
		}
	}
}

// ---------------------------------------------------------------------------
// Charge
// ---------------------------------------------------------------------------

func TestChargeRejectsBackwardSpan(t *testing.T) {
	s := slRounding(t)
	for _, tc := range [][2]int32{{1, 0}, {5, 4}, {s.Life, 0}, {0, -1}} {
		if _, err := s.Charge(tc[0], tc[1]); err != ErrBadSpan {
			t.Errorf("Charge(%d,%d) error = %v, want %v", tc[0], tc[1], err, ErrBadSpan)
		}
	}
	// The degenerate forward span is zero, not an error: a realm that books
	// twice in one period must get 0 rather than a failure it has to special
	// case.
	for n := int32(0); n <= s.Life; n++ {
		got, err := s.Charge(n, n)
		if err != nil {
			t.Fatalf("Charge(%d,%d): %v", n, n, err)
		}
		if got != 0 {
			t.Errorf("Charge(%d,%d) = %d, want 0", n, n, got)
		}
	}
}

func TestChargeIsNeverNegativeAndCapsAtBasis(t *testing.T) {
	for _, s := range []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)} {
		for from := int32(-2); from <= s.Life+2; from++ {
			for to := from; to <= s.Life+2; to++ {
				got, err := s.Charge(from, to)
				if err != nil {
					t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), from, to, err)
				}
				if got < 0 {
					t.Errorf("%s Charge(%d,%d) = %d, negative", s.Method.String(), from, to, got)
				}
				if got > s.Basis() {
					t.Errorf("%s Charge(%d,%d) = %d, above basis %d", s.Method.String(), from, to, got, s.Basis())
				}
			}
		}
		// The widest possible span charges exactly the basis, and no more
		// however far past Life it runs.
		for _, to := range []int32{s.Life, s.Life + 1, s.Life + 500, maxInt32Const} {
			got, err := s.Charge(-10, to)
			if err != nil {
				t.Fatalf("%s Charge(-10,%d): %v", s.Method.String(), to, err)
			}
			if got != s.Basis() {
				t.Errorf("%s Charge(-10,%d) = %d, want basis %d", s.Method.String(), to, got, s.Basis())
			}
		}
	}
}

// ---------------------------------------------------------------------------
// the invariant the package exists for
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
// "random" cut points land on even boundaries far too often and quietly
// weaken every trial below.
func (g *lcg) intn(n int32) int32 {
	if n <= 0 {
		return 0
	}
	return int32((g.next() >> 33) % uint64(n))
}

func TestLCGCoversTheRangeItIsAskedFor(t *testing.T) {
	// The generator is test infrastructure, so it gets its own check: a
	// broken intn that returned 0 forever would make every property test
	// below pass vacuously. A property suite whose generator
	// was never checked is a suite with no measured coverage at all.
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
	// Odd values must appear, or the high-bit choice above did not work and
	// every cut point would be even.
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

func TestChargesTelescope(t *testing.T) {
	schedules := []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)}
	for _, s := range schedules {
		g := newLCG(0x5EED ^ uint64(s.Cost) ^ uint64(s.Life)<<17)
		span := s.Life + 3
		inexactCuts, nonDegenerate := 0, 0
		for trial := 0; trial < 500; trial++ {
			a := g.intn(span)
			b := g.intn(span)
			c := g.intn(span)
			// sort a <= b <= c
			if a > b {
				a, b = b, a
			}
			if b > c {
				b, c = c, b
			}
			if a > b {
				a, b = b, a
			}

			ab, err := s.Charge(a, b)
			if err != nil {
				t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), a, b, err)
			}
			bc, err := s.Charge(b, c)
			if err != nil {
				t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), b, c, err)
			}
			ac, err := s.Charge(a, c)
			if err != nil {
				t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), a, c, err)
			}
			if ab+bc != ac {
				t.Fatalf("%s telescoping failed at (%d,%d,%d): %d + %d = %d, want %d",
					s.Method.String(), a, b, c, ab, bc, ab+bc, ac)
			}
			if a != b && b != c {
				nonDegenerate++
			}
			if b > 0 && b < s.Life && (s.Basis()*int64(b))%int64(s.Life) != 0 {
				inexactCuts++
			}
		}
		// Both preconditions, because the property is satisfied vacuously
		// without them. A run of degenerate cuts asserts 0+x==x, and a run
		// of cuts that all land on exact divisions passes under the
		// truncating accumulator the package doc calls wrong.
		if nonDegenerate < 100 {
			t.Errorf("%s: only %d of 500 trials had three distinct cut points", s.Method.String(), nonDegenerate)
		}
		if s.Method == StraightLine && inexactCuts < 100 {
			t.Errorf("%s: only %d of 500 trials cut at a period where the division is inexact; the mid-period case is barely exercised", s.Method.String(), inexactCuts)
		}
	}
}

func TestRunningTheScheduleMoreOftenBooksTheSameTotal(t *testing.T) {
	// The bug the package doc names, stated as a test: a realm that posts
	// every period and a realm that posts once at the end must book the same
	// number. An accumulator that truncates per call books less the more
	// often it runs, which for an asset register overstates asset value.
	for _, s := range []Schedule{slRounding(t), slResidual(t), dbClamping(t), dbFloorEarly(t)} {
		single, err := s.Charge(0, s.Life)
		if err != nil {
			t.Fatalf("%s Charge(0,Life): %v", s.Method.String(), err)
		}
		if single != s.Basis() {
			t.Errorf("%s single span charged %d, want basis %d", s.Method.String(), single, s.Basis())
		}

		var perPeriod int64
		for n := int32(0); n < s.Life; n++ {
			c, err := s.Charge(n, n+1)
			if err != nil {
				t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), n, n+1, err)
			}
			perPeriod += c
		}
		if perPeriod != single {
			t.Errorf("%s: %d booked period-by-period vs %d in one span", s.Method.String(), perPeriod, single)
		}

		// Ragged slicing too — 500 posts over a 7-period life, most of them
		// landing inside a period and charging nothing.
		g := newLCG(0xC0FFEE ^ uint64(s.Life))
		var ragged int64
		at := int32(0)
		posts := 0
		for at < s.Life {
			step := g.intn(3) // 0, 1 or 2 -- zero-length posts included
			next := at + step
			if next > s.Life {
				next = s.Life
			}
			c, err := s.Charge(at, next)
			if err != nil {
				t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), at, next, err)
			}
			ragged += c
			if step == 0 {
				posts++
				if posts > 10000 {
					t.Fatalf("%s: ragged walk did not advance", s.Method)
				}
				at++ // force progress past a zero-length post
				c2, err := s.Charge(next, at)
				if err != nil {
					t.Fatalf("%s Charge(%d,%d): %v", s.Method.String(), next, at, err)
				}
				ragged += c2
				continue
			}
			at = next
		}
		if ragged != s.Basis() {
			t.Errorf("%s: ragged slicing booked %d, want basis %d", s.Method.String(), ragged, s.Basis())
		}
	}
}

// ---------------------------------------------------------------------------
// Periods
// ---------------------------------------------------------------------------

func TestPeriodConstantsAreTheDocumentedLengths(t *testing.T) {
	// Asserted against literal seconds rather than against each other, which
	// would make the test a restatement of the declaration. These three are
	// API: a realm stores a period length and reads carrying amounts out of it
	// for the asset's whole life, so a change to Monthly silently re-dates
	// every schedule in that realm. Every other test here uses the constants
	// symbolically — correctly, since they should not break when the
	// convention is deliberately changed — which leaves this as the only place
	// the convention itself is pinned.
	if Daily != 86400 {
		t.Errorf("Daily = %d, want 86400", Daily)
	}
	if Monthly != 2592000 {
		t.Errorf("Monthly = %d, want 2592000 (30 days)", Monthly)
	}
	if Yearly != 31536000 {
		t.Errorf("Yearly = %d, want 31536000 (365 days)", Yearly)
	}
	// And the documented non-property: these are not a calendar. Twelve
	// Monthly periods are five days short of a Yearly one, which is the fact a
	// caller needing real months has to go and handle itself.
	if 12*Monthly == Yearly {
		t.Error("twelve Monthly periods now equal a Yearly one; the doc's warning that these are not a calendar no longer describes them")
	}
	if Yearly-12*Monthly != 5*Daily {
		t.Errorf("Yearly - 12*Monthly = %d, want %d", Yearly-12*Monthly, 5*Daily)
	}
}

func TestPeriods(t *testing.T) {
	cases := []struct {
		name                  string
		placedAt, now, period int64
		want                  int32
		wantErr               error
	}{
		{"exactly three monthly", 1000, 1000 + 3*Monthly, Monthly, 3, nil},
		{"a partial period is not counted", 1000, 1000 + 3*Monthly + Monthly - 1, Monthly, 3, nil},
		{"one second short of one", 0, Monthly - 1, Monthly, 0, nil},
		{"same instant", 500, 500, Daily, 0, nil},
		{"yearly", 0, 7 * Yearly, Yearly, 7, nil},
		{"zero period", 0, 100, 0, 0, ErrBadPeriod},
		{"negative period", 0, 100, -1, 0, ErrBadPeriod},
		{"now before placedAt", 100, 99, Daily, 0, ErrBackwards},
		{"count exceeds int32", 0, maxInt64, 1, 0, ErrOverflow},
		{"span of 2^63 at period 1 exceeds int32", -maxInt64, 1, 1, 0, ErrOverflow},

		// Spans that do not fit in an int64. `now >= placedAt` is enforced, so
		// the true span is non-negative and at most maxInt64 - minInt64 =
		// 2^64 - 1; everything from here down is in the band above maxInt64,
		// where the int64 subtraction wraps and the answer is nonetheless
		// well-defined and often small. Every `want` below is hand-computed in
		// exact arithmetic OUTSIDE this tree and written in as a literal — a
		// reference implementation here would be a second copy of the code
		// under test, which proves nothing.
		//
		// The rows matter because the guard this replaces was wrong in both
		// directions and the suite did not see it. Its only wrap fixture was
		// the line above, at -maxInt64, which is the one shape all three of its
		// conjuncts happened to catch.
		//
		// Fail-OPEN: the old guard required `now > 0`, so a now of exactly zero
		// walked straight past it into wrapped arithmetic.
		{"minInt64 placedAt with a now of zero", minInt64Const, 0, 1, 0, ErrOverflow},
		// and this is the dangerous one: the old code returned -2 with a NIL
		// error. A negative period count is not a late answer or a refusal, it
		// is a wrong number that a realm has no way to detect.
		{"wrapped quotient was negative", minInt64Const, 0, 1 << 62, 2, nil},
		{"the widest possible span, period maxInt64", minInt64Const, 0, maxInt64, 1, nil},
		// Fail-CLOSED: the old guard rejected these, and the audit did not
		// report the class at all. The span wraps; the QUOTIENT is 1.
		{"span one past maxInt64", -1, maxInt64, maxInt64, 1, nil},
		{"span two past maxInt64", -2, maxInt64, maxInt64, 1, nil},
		{"wrapping span, period just under half", -maxInt64, maxInt64, (maxInt64 / 2) + 1, 3, nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := Periods(tc.placedAt, tc.now, tc.period)
			if err != tc.wantErr {
				t.Fatalf("Periods(%d,%d,%d) error = %v, want %v", tc.placedAt, tc.now, tc.period, err, tc.wantErr)
			}
			if got != tc.want {
				t.Errorf("Periods(%d,%d,%d) = %d, want %d", tc.placedAt, tc.now, tc.period, got, tc.want)
			}
		})
	}

	// The int32 bound, both sides. Exactly maxInt32 periods must pass, or the
	// guard is off by one in the direction that rejects legitimate inputs.
	if got, err := Periods(0, int64(maxInt32Const), 1); err != nil || got != maxInt32Const {
		t.Errorf("Periods at exactly maxInt32 = %d, %v; want %d, nil", got, err, maxInt32Const)
	}
	if _, err := Periods(0, int64(maxInt32Const)+1, 1); err != ErrOverflow {
		t.Errorf("Periods one past maxInt32 error = %v, want %v", err, ErrOverflow)
	}

	// A negative placedAt that does not wrap is legitimate arithmetic and
	// must not be rejected by the wrap guard. Without this the guard could be
	// `placedAt < 0 -> ErrOverflow` and the suite would not notice.
	if got, err := Periods(-100, 100, 50); err != nil || got != 4 {
		t.Errorf("Periods(-100,100,50) = %d, %v; want 4, nil", got, err)
	}
}

func TestPeriodsIsNeverNegativeAndIsMonotone(t *testing.T) {
	// Two properties of a period count, swept over the hostile corners rather
	// than asserted at one point. The table above pins specific numbers, which
	// is the stronger evidence where it reaches; this reaches further and
	// asserts less, and the pair is deliberate — the defect it is aimed at was
	// a WRONG NUMBER WITH A NIL ERROR, the one failure mode a realm cannot see
	// downstream, and the old code produced it at exactly one of the corners
	// below.
	//
	// What is NOT asserted here: the value. A reference computation would be a
	// second copy of the implementation and would agree with it by
	// construction, including when both are wrong. Only properties that follow
	// from what a count IS get asserted.
	// Strictly ascending, and asserted to be below rather than eyeballed: the
	// monotone check reads the previous element's count and the coverage check
	// counts ascending pairs, so both are wrong if two entries tie or invert.
	// minInt64Const + 1 is NOT in the list because it IS -maxInt64 — the same
	// identity the defect turned on, which is how a duplicate would have got
	// in here looking like extra coverage.
	bounds := []int64{
		minInt64Const, -maxInt64, -(1 << 62), -(1 << 31), -1000, -1, 0,
		1, 1000, 1 << 31, 1 << 62, maxInt64 - 1, maxInt64,
	}
	periods := []int64{1, 2, 3, 1000, Daily, Monthly, Yearly, 1 << 31, 1 << 62, maxInt64}

	for i := 1; i < len(bounds); i++ {
		if bounds[i] <= bounds[i-1] {
			t.Fatalf("bounds is not strictly ascending at index %d: %d then %d", i, bounds[i-1], bounds[i])
		}
	}

	pairs := 0
	for _, period := range periods {
		for _, placedAt := range bounds {
			prevNow := int64(0)
			prev := int32(0)
			havePrev := false
			for _, now := range bounds {
				if now < placedAt {
					// ErrBackwards territory; asserted in the table.
					continue
				}
				pairs++
				got, err := Periods(placedAt, now, period)
				if err != nil {
					if err != ErrOverflow {
						t.Errorf("Periods(%d,%d,%d) error = %v, want nil or ErrOverflow", placedAt, now, period, err)
					}
					// An overflow at this `now` says nothing about a larger
					// one, so the monotone chain restarts rather than
					// comparing against a count that was never returned.
					havePrev = false
					continue
				}
				if got < 0 {
					t.Errorf("Periods(%d,%d,%d) = %d with a nil error: a period count is never negative", placedAt, now, period, got)
				}
				// Monotone in `now` for a fixed placedAt and period: more time
				// elapsed can never be fewer whole periods. `bounds` is
				// ascending, which this relies on.
				if havePrev && got < prev {
					t.Errorf("Periods(%d,%d,%d) = %d but Periods(%d,%d,%d) = %d: the count fell as `now` rose", placedAt, now, period, got, placedAt, prevNow, period, prev)
				}
				prev, prevNow, havePrev = got, now, true
			}
		}
	}

	// The sweep must have swept. An empty or near-empty enumeration passes
	// every assertion above and is the fail-open shape this project keeps
	// finding; the floor is the ascending-pair count implied by the two
	// tables, so a shrinking `bounds` is a failure and not a quieter run.
	if want := len(periods) * (len(bounds) * (len(bounds) + 1) / 2); pairs != want {
		t.Errorf("swept %d (placedAt, now, period) triples, want %d: the enumeration moved and the sweep's coverage moved with it", pairs, want)
	}
}

func TestPeriodsFeedsCarryingAt(t *testing.T) {
	// The documented composition: a realm holds placedAt and now, and the
	// two functions meet at a period count. Asserting the join means a change
	// to either signature breaks here rather than in a realm.
	s := slRounding(t)
	placedAt := int64(1700000000)
	n, err := Periods(placedAt, placedAt+4*Monthly+Daily, Monthly)
	if err != nil {
		t.Fatalf("Periods: %v", err)
	}
	if n != 4 {
		t.Fatalf("Periods = %d, want 4", n)
	}
	got, err := s.CarryingAt(n)
	if err != nil {
		t.Fatalf("CarryingAt: %v", err)
	}
	if got != 48572 {
		t.Errorf("CarryingAt(4) via Periods = %d, want 48572", got)
	}
}

// ---------------------------------------------------------------------------
// FullyDepreciatedAt
// ---------------------------------------------------------------------------

func TestFullyDepreciatedAt(t *testing.T) {
	s, err := New(120000, 0, 10)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	placedAt := int64(1700000000)
	got, err := s.FullyDepreciatedAt(placedAt, Monthly)
	if err != nil {
		t.Fatalf("FullyDepreciatedAt: %v", err)
	}
	want := placedAt + 10*Monthly
	if got != want {
		t.Errorf("FullyDepreciatedAt = %d, want %d", got, want)
	}

	// It must agree with Periods: at exactly that instant the period count is
	// Life and the carrying amount is salvage; one second earlier it is not.
	n, err := Periods(placedAt, got, Monthly)
	if err != nil {
		t.Fatalf("Periods: %v", err)
	}
	if n != s.Life {
		t.Errorf("Periods at FullyDepreciatedAt = %d, want Life %d", n, s.Life)
	}
	carry, err := s.CarryingAt(n)
	if err != nil {
		t.Fatalf("CarryingAt: %v", err)
	}
	if carry != s.Salvage {
		t.Errorf("carrying at FullyDepreciatedAt = %d, want salvage %d", carry, s.Salvage)
	}
	nBefore, err := Periods(placedAt, got-1, Monthly)
	if err != nil {
		t.Fatalf("Periods: %v", err)
	}
	if nBefore != s.Life-1 {
		t.Errorf("Periods one second earlier = %d, want %d", nBefore, s.Life-1)
	}
	carryBefore, err := s.CarryingAt(nBefore)
	if err != nil {
		t.Fatalf("CarryingAt: %v", err)
	}
	if carryBefore <= s.Salvage {
		t.Errorf("carrying one second before full depreciation = %d, already at salvage %d", carryBefore, s.Salvage)
	}
}

func TestFullyDepreciatedAtRejects(t *testing.T) {
	s, err := New(1000, 0, 10)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if _, err := s.FullyDepreciatedAt(0, 0); err != ErrBadPeriod {
		t.Errorf("zero period error = %v, want %v", err, ErrBadPeriod)
	}
	if _, err := s.FullyDepreciatedAt(0, -1); err != ErrBadPeriod {
		t.Errorf("negative period error = %v, want %v", err, ErrBadPeriod)
	}

	// Life*period overflows.
	wide, err := New(1000, 0, MaxLife)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if _, err := wide.FullyDepreciatedAt(0, maxInt64/1000); err != ErrOverflow {
		t.Errorf("span overflow error = %v, want %v", err, ErrOverflow)
	}

	// The span guard must be the one that catches it, and the case above does
	// not establish that: 1200 * (maxInt64/1000) wraps to a large NEGATIVE
	// number, whereupon `placedAt > maxInt64-span` overflows in its turn and
	// happens to fire. Deleting the span guard entirely was reported UNCAUGHT.
	//
	// This period is chosen so the product wraps to a small POSITIVE span —
	// 1200 * 15372286728091294 = 2^64 + 1184 — which clears the placedAt guard
	// cleanly and, with the span guard gone, returns 1184 as the moment a
	// century-long schedule completes. Measured, not reasoned: the two guards
	// are not interchangeable and only one of these inputs says so.
	if _, err := wide.FullyDepreciatedAt(0, 15372286728091294); err != ErrOverflow {
		t.Errorf("a period whose product wraps positive: error = %v, want %v", err, ErrOverflow)
	}
	// And the boundary just inside it must succeed, or the guard is merely
	// rejecting large periods.
	safe := maxInt64 / int64(MaxLife)
	if _, err := wide.FullyDepreciatedAt(0, safe); err != nil {
		t.Errorf("at the exact span bound: %v", err)
	}

	// placedAt + span overflows.
	span := int64(s.Life) * Monthly
	if _, err := s.FullyDepreciatedAt(maxInt64-span+1, Monthly); err != ErrOverflow {
		t.Errorf("placedAt overflow error = %v, want %v", err, ErrOverflow)
	}
	if _, err := s.FullyDepreciatedAt(maxInt64-span, Monthly); err != nil {
		t.Errorf("at the exact placedAt bound: %v", err)
	}
}

// ---------------------------------------------------------------------------
// the Basis accessor
// ---------------------------------------------------------------------------

func TestBasis(t *testing.T) {
	s := slRounding(t)
	if got := s.Basis(); got != 90000 {
		t.Errorf("Basis = %d, want 90000", got)
	}
	// Basis deliberately does not validate, so it answers 0 for the zero
	// Schedule rather than erroring. Recorded as behaviour so a caller does
	// not read a 0 as "nothing left to depreciate".
	var zero Schedule
	if got := zero.Basis(); got != 0 {
		t.Errorf("zero Schedule Basis = %d, want 0", got)
	}
}
