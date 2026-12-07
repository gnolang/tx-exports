package matchwell

import "testing"

// Distinct stand-ins for contributors. testing.SetRealm must be called in the
// same frame as the realm call for unsafe.CurrentRealm() to see it.
const (
	aFunder  = "g1wknlksdyjqu0vncdqgnrnjlpn78fstrv4skpmw"
	aAlice   = "g1mmyw2h9ngeuv2py8u807dxmk5c9ftygxuq3hsh"
	aBob     = "g1kcdd3n0d472g2p5l8svyg9t0wq6h5857nq992f"
	aCarol   = "g1d598tyfatprdstalqutk62cnzpm3thvyy9mypg"
	aDave    = "g1w4qqmxdk59xsh3x5hnp2z78s4ymyva8pnenfem"
	aErin    = "g14supzhx0v5sza947sdh4x74wnws9xvcfwdecef"
	aFrank   = "g1apl4u79zhexrxcf4h48y5qlyjncskdlrxtz6vg"
)

func reset() {
	label = ""
	pool = 0
	projects = nil
	contrib = nil
	closed = false
	settled = false
	alloc = nil
	matched = nil
	spent = 0
}

func open(cur realm, label string, p int64) {
	reset()
	testing.SetRealm(testing.NewUserRealm(address(aFunder)))
	Init(cur, label, p)
}

// setCur is a no-op kept so the tests read uniformly: `cur` is passed explicitly
// everywhere now (SetRealm only affects the frame that calls it).
func setCur(cur realm) {}

func expectPanic(t *testing.T, what string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s did not panic", what)
		}
	}()
	f()
}

func register(cur realm, who, name string) int {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	return Register(cur, name)
}

func fund(cur realm, who string, pid int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(address(who)))
	Fund(cur, pid, amount)
}

func closeRound(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address(aFrank)))
	Close(cur)
}

func settleRound(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address(aFrank)))
	Settle(cur)
}

// TestIsqrtIsExact: the integer root must be the floor of the real root, for
// perfect squares and for their neighbours. A float root rounded to an int is
// off by one on large inputs, and the match inherits the error squared.
func TestIsqrtIsExact(cur realm, t *testing.T) {
	perfect := []int64{0, 1, 4, 9, 16, 1024, 1000000, 1000000000000}
	for _, n := range perfect {
		r := Isqrt(n)
		if r*r != n {
			t.Fatalf("Isqrt(%d) = %d, want exact", n, r)
		}
	}
	for _, n := range []int64{2, 3, 15, 99, 1000001, 999999999999} {
		r := Isqrt(n)
		if !(r*r <= n && (r+1)*(r+1) > n) {
			t.Fatalf("Isqrt(%d) = %d, not the floor root", n, r)
		}
	}
	// A float64 carries 53 bits of mantissa: (2^26+1)^2 is still exact in
	// float64, so use a value whose floor root is not representable.
	const big = int64(1) << 62
	r := Isqrt(big)
	if r*r > big || (r+1)*(r+1) <= big || r != int64(1)<<31 {
		t.Fatalf("Isqrt(2^62) = %d, want 2^31", r)
	}
}

// TestAggregationBeforeRoot: one address contributing twice must match as one
// voice of the summed total, not as two voices. Splitting a transfer in two must
// not change the project's match — that is the contract's own promise.
func TestAggregationBeforeRoot(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "agg", 1000)
	pid := register(cur, aAlice, "well")
	fund(cur, aBob, pid, 25)
	fund(cur, aBob, pid, 75)
	if SupporterCount(pid) != 1 {
		t.Fatalf("contributors = %d, want 1 aggregated row", SupporterCount(pid))
	}
	if GivenAt(pid, 0) != 100 {
		t.Fatalf("aggregated total = %d, want 100", GivenAt(pid, 0))
	}
	oneRow := MatchRaw(pid)

	reset()
	setCur(cur)
	open(cur, "agg", 1000)
	pid = register(cur, aAlice, "well")
	fund(cur, aBob, pid, 100)
	if MatchRaw(pid) != oneRow {
		t.Fatalf("match differs by how the transfer was split: %d vs %d",
			MatchRaw(pid), oneRow)
	}
	// And two *different* addresses with the same money do match higher: that is
	// the Sybil property of QF, stated as a fact rather than a bug.
	reset()
	setCur(cur)
	open(cur, "agg", 1000)
	pid = register(cur, aAlice, "well")
	fund(cur, aBob, pid, 50)
	fund(cur, aCarol, pid, 50)
	if MatchRaw(pid) <= oneRow {
		t.Fatalf("two addresses (match %d) did not out-match one address (%d): QF is not quadratic",
			MatchRaw(pid), oneRow)
	}
}

// TestMatchFormulaByHand: the raw match is (Σ sqrt(c_i))² − Σ c_i, checked on
// numbers small enough to verify on paper.
func TestMatchFormulaByHand(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "hand", 100000)
	pid := register(cur, aAlice, "well")
	// 9 + 16 + 25 -> roots 3+4+5 = 12, 12² = 144, minus 50 = 94
	fund(cur, aBob, pid, 9)
	fund(cur, aCarol, pid, 16)
	fund(cur, aDave, pid, 25)
	if got := MatchRaw(pid); got != 94 {
		t.Fatalf("match = %d, want (3+4+5)^2 - 50 = 94", got)
	}
	// 2 alone: roots 1, 1² = 1, minus 2 -> negative match. The formula is
	// negative for contributions of 2 and 3, and the pool must not be charged
	// for it: the allocator only ever distributes the pool.
	reset()
	setCur(cur)
	open(cur, "hand", 100000)
	pid = register(cur, aAlice, "well")
	fund(cur, aBob, pid, 2)
	if got := MatchRaw(pid); got != -1 {
		t.Fatalf("match for a single 2 = %d, want -1", got)
	}
	// 1 alone: root 1, 1 - 1 = 0.
	reset()
	setCur(cur)
	open(cur, "hand", 100000)
	pid = register(cur, aAlice, "well")
	fund(cur, aBob, pid, 1)
	if got := MatchRaw(pid); got != 0 {
		t.Fatalf("match for a single 1 = %d, want 0", got)
	}
	// no contributors: 0
	reset()
	setCur(cur)
	open(cur, "hand", 100000)
	pid = register(cur, aAlice, "well")
	if got := MatchRaw(pid); got != 0 {
		t.Fatalf("match for an empty project = %d, want 0", got)
	}
}

// TestPoolIsFullyAwardedByLargestRemainder: the allocations must sum to the pool
// exactly, and a project must never receive less than its floor share. Truncating
// each share and dropping the remainder fails the sum; rounding each share up
// overshoots the pool.
func TestPoolIsFullyAwardedByLargestRemainder(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "split", 1000)
	a := register(cur, aAlice, "alpha")
	b := register(cur, aBob, "beta")
	c := register(cur, aCarol, "gamma")
	// Three projects with different support. Roots: a: 3+5=8 -> 64-34=30;
	// b: 2+1=3 -> 9-5=4; c: 1 -> 1-1=0.
	fund(cur, aDave, a, 9)
	fund(cur, aErin, a, 25)
	fund(cur, aDave, b, 4)
	fund(cur, aErin, b, 1)
	fund(cur, aDave, c, 1)
	closeRound(cur)
	settleRound(cur)
	if MatchOf(a) != 30 || MatchOf(b) != 4 || MatchOf(c) != 0 {
		t.Fatalf("raw matches = %d/%d/%d, want 30/4/0", MatchOf(a), MatchOf(b), MatchOf(c))
	}
	var sum int64
	for pid := 0; pid < 3; pid++ {
		sum += AllocOf(pid)
		q := (1000 * MatchOf(pid)) / 34
		if AllocOf(pid) < q {
			t.Fatalf("project %d got %d, below its floor share %d", pid, AllocOf(pid), q)
		}
	}
	if sum != 1000 {
		t.Fatalf("allocations sum to %d, want the pool 1000", sum)
	}
	if Awarded() != 1000 {
		t.Fatalf("Awarded() = %d, want 1000", Awarded())
	}
	// 1000*30/34 = 882.35 -> 882, 1000*4/34 = 117.6 -> 117, 0. 882+117 = 999,
	// one unit left; remainders 10/17 and 12/17 -> the extra unit goes to beta.
	if AllocOf(a) != 882 || AllocOf(b) != 118 || AllocOf(c) != 0 {
		t.Fatalf("allocations = %d/%d/%d, want 882/118/0 (largest remainder)",
			AllocOf(a), AllocOf(b), AllocOf(c))
	}
}

// TestTieBreakIsDeterministic: two projects with identical weight must split by
// the documented rule (lower id first) and the same inputs must always give the
// same page.
func TestTieBreakIsDeterministic(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "tie", 3)
	a := register(cur, aAlice, "left")
	b := register(cur, aBob, "right")
	// two contributors each: one address alone always matches 0, because
	// (sqrt(c))^2 - c = 0 — so the tie needs a shape that has real weight.
	fund(cur, aDave, a, 4)
	fund(cur, aErin, a, 9)
	fund(cur, aDave, b, 4)
	fund(cur, aErin, b, 9)
	closeRound(cur)
	settleRound(cur)
	if MatchOf(a) != MatchOf(b) {
		t.Fatalf("identical support gave different matches: %d vs %d", MatchOf(a), MatchOf(b))
	}
	if AllocOf(a)+AllocOf(b) != 3 {
		t.Fatalf("tie split awarded %d, want 3", AllocOf(a)+AllocOf(b))
	}
	// an odd pool and two equal remainders: the extra unit goes to the lower id
	if AllocOf(a) != 2 || AllocOf(b) != 1 {
		t.Fatalf("odd pool split = %d/%d, want 2/1 by the lower id", AllocOf(a), AllocOf(b))
	}
}

// TestZeroWeightPoolIsNotAwarded: a pool with no matching weight at all must
// distribute nothing rather than divide by zero or hand the pool to project 0.
func TestZeroWeightPoolIsNotAwarded(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "dust", 500)
	a := register(cur, aAlice, "only")
	fund(cur, aBob, a, 1) // match 0
	closeRound(cur)
	settleRound(cur)
	if AllocOf(a) != 0 || Awarded() != 0 {
		t.Fatalf("a zero-weight round awarded %d (awarded %d), want 0", AllocOf(a), Awarded())
	}
	if !IsSettled() {
		t.Fatal("round not settled")
	}
}

// TestLifecycleRules: contributes before close only, positive amounts, unique
// names, one init, and no writes after settlement.
func TestLifecycleRules(cur realm, t *testing.T) {
	setCur(cur)
	reset()
	expectPanic(t, "init with a zero pool", func() {
		testing.SetRealm(testing.NewUserRealm(address(aFunder)))
		Init(cur, "x", 0)
	})
	testing.SetRealm(testing.NewUserRealm(address(aFunder)))
	Init(cur, "life", 100)
	expectPanic(t, "a second init", func() {
		testing.SetRealm(testing.NewUserRealm(address(aFunder)))
		Init(cur, "again", 100)
	})
	pid := register(cur, aAlice, "well")
	expectPanic(t, "a duplicate project name", func() { register(cur, aBob, "well") })
	expectPanic(t, "an empty project name", func() { register(cur, aBob, "") })
	expectPanic(t, "a zero contribution", func() { fund(cur, aBob, pid, 0) })
	expectPanic(t, "a negative contribution", func() { fund(cur, aBob, pid, -7) })
	expectPanic(t, "a contribution to an unknown project", func() { fund(cur, aBob, 9, 5) })
	expectPanic(t, "settle before close", func() { settleRound(cur) })
	fund(cur, aBob, pid, 10)
	closeRound(cur)
	expectPanic(t, "close twice", func() { closeRound(cur) })
	expectPanic(t, "a contribution after close", func() { fund(cur, aBob, pid, 10) })
	expectPanic(t, "a project registered after close", func() { register(cur, aBob, "late") })
	settleRound(cur)
	expectPanic(t, "settle twice", func() { settleRound(cur) })
	expectPanic(t, "close after settle", func() { closeRound(cur) })
	if TotalOf(pid) != 10 {
		t.Fatalf("total = %d, want the pre-close 10", TotalOf(pid))
	}
}

// TestRenderStatesTheFacts: the page must report the round's state, the raw
// match and the awarded amount, and must not report a settlement before it
// happens.
func TestRenderStatesTheFacts(cur realm, t *testing.T) {
	setCur(cur)
	open(cur, "page", 1000)
	a := register(cur, aAlice, "alpha")
	fund(cur, aBob, a, 9)
	fund(cur, aCarol, a, 16)
	page := Render("")
	if !contains(page, "open for contributions") {
		t.Fatalf("page does not show the open state:\n%s", page)
	}
	if !contains(page, "| 0 | alpha | 2 | 25 |") {
		t.Fatalf("page does not show the project row:\n%s", page)
	}
	// 3+4 = 7, 49 - 25 = 24
	if MatchRaw(a) != 24 {
		t.Fatalf("match = %d, want 24", MatchRaw(a))
	}
	closeRound(cur)
	settleRound(cur)
	page = Render("")
	if !contains(page, "settled, 1000 of 1000 awarded") {
		t.Fatalf("page does not report the settled total:\n%s", page)
	}
	one := Render("0")
	if !contains(one, "match (formula): 24") || !contains(one, "awarded from the pool: 1000") {
		t.Fatalf("project page is missing its facts:\n%s", one)
	}
	if !contains(one, "contributors: 2") {
		t.Fatalf("project page does not count contributors:\n%s", one)
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
