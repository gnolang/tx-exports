package settle

import (
	"strconv"
	"testing"
)

func nonZero(balances []Balance) int {
	n := 0
	for _, b := range balances {
		if b.Amount != 0 {
			n++
		}
	}
	return n
}

// checkSettles asserts (via Check) that the transfers zero every balance,
// use positive amounts, never pay oneself, and number at most n-1.
func checkSettles(t *testing.T, balances []Balance, ts []Transfer) {
	t.Helper()
	if err := Check(balances, ts); err != nil {
		t.Fatalf("transfers %v do not settle %v: %v", ts, balances, err)
	}
	if n := nonZero(balances); n > 0 && len(ts) > n-1 {
		t.Fatalf("%d transfers for %d non-zero participants (max %d)", len(ts), n, n-1)
	}
}

func TestMinimalExample(t *testing.T) {
	balances := []Balance{
		{ID: "alice", Amount: 30},
		{ID: "bob", Amount: -10},
		{ID: "carol", Amount: -20},
	}
	ts, err := Minimal(balances)
	if err != nil {
		t.Fatal(err)
	}
	want := []Transfer{
		{From: "carol", To: "alice", Amount: 20},
		{From: "bob", To: "alice", Amount: 10},
	}
	if len(ts) != len(want) {
		t.Fatalf("got %v, want %v", ts, want)
	}
	for i := range want {
		if ts[i] != want[i] {
			t.Fatalf("transfer %d: got %v, want %v", i, ts[i], want[i])
		}
	}
	checkSettles(t, balances, ts)
}

// The night-out example from the README, hand-worked:
// ada +50.833333, bo +3.333333, cy -18.166666, di -36 (in ugnot).
func TestMinimalNightOut(t *testing.T) {
	balances := []Balance{
		{ID: "ada", Amount: 50_833_333},
		{ID: "bo", Amount: 3_333_333},
		{ID: "cy", Amount: -18_166_666},
		{ID: "di", Amount: -36_000_000},
	}
	ts, err := Minimal(balances)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"di -> ada: 36000000",
		"cy -> ada: 14833333",
		"cy -> bo: 3333333",
	}
	if len(ts) != len(want) {
		t.Fatalf("got %v", ts)
	}
	for i := range want {
		if ts[i].String() != want[i] {
			t.Errorf("transfer %d: got %q, want %q", i, ts[i].String(), want[i])
		}
	}
	checkSettles(t, balances, ts)
}

func TestMinimalEmptyAndZero(t *testing.T) {
	ts, err := Minimal(nil)
	if err != nil || len(ts) != 0 {
		t.Fatalf("nil input: %v %v", ts, err)
	}
	ts, err = Minimal([]Balance{{ID: "a"}, {ID: "b"}})
	if err != nil || len(ts) != 0 {
		t.Fatalf("all zero: %v %v", ts, err)
	}
}

func TestMinimalErrors(t *testing.T) {
	cases := []struct {
		name string
		in   []Balance
		want error
	}{
		{"unbalanced", []Balance{{ID: "a", Amount: 1}}, ErrUnbalanced},
		{"empty id", []Balance{{ID: "", Amount: 0}}, ErrEmptyID},
		{"duplicate", []Balance{{ID: "a", Amount: 1}, {ID: "a", Amount: -1}}, ErrDuplicate},
		{"min int64", []Balance{{ID: "a", Amount: minInt64}}, ErrOverflow},
		{"sum overflow", []Balance{{ID: "a", Amount: maxInt64}, {ID: "b", Amount: 1}, {ID: "c", Amount: -1}}, ErrOverflow},
	}
	for _, c := range cases {
		_, err := Minimal(c.in)
		if err != c.want {
			t.Errorf("%s: got %v, want %v", c.name, err, c.want)
		}
	}
}

func TestMinimalLargeAmounts(t *testing.T) {
	balances := []Balance{
		{ID: "a", Amount: maxInt64},
		{ID: "b", Amount: -maxInt64},
	}
	ts, err := Minimal(balances)
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) != 1 || ts[0].Amount != maxInt64 {
		t.Fatalf("got %v", ts)
	}
}

// Same input in any order gives the same output.
func TestMinimalDeterministic(t *testing.T) {
	base := []Balance{
		{ID: "e", Amount: -5},
		{ID: "a", Amount: 10},
		{ID: "c", Amount: -5},
		{ID: "b", Amount: 10},
		{ID: "d", Amount: -10},
	}
	ref, err := Minimal(base)
	if err != nil {
		t.Fatal(err)
	}
	// Two optimal partitions exist ({a,d}+{b,c,e} and {b,d}+{a,c,e}); the
	// search always picks the same one, whatever the input order.
	wantRef := []Transfer{
		{From: "d", To: "b", Amount: 10},
		{From: "c", To: "a", Amount: 5}, // same amount: ordered by From
		{From: "e", To: "a", Amount: 5},
	}
	sameTransfers(t, "Minimal", ref, wantRef)
	gref, err := Greedy(base)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, base, gref)
	perm := []int{0, 1, 2, 3, 4}
	for round := 0; round < 30; round++ {
		// rotate and swap to visit many orders
		perm = append(perm[1:], perm[0])
		if round%2 == 1 {
			perm[0], perm[2] = perm[2], perm[0]
		}
		in := make([]Balance, len(base))
		for i, p := range perm {
			in[i] = base[p]
		}
		got, err := Minimal(in)
		if err != nil {
			t.Fatal(err)
		}
		sameTransfers(t, "Minimal order "+strconv.Itoa(round), got, ref)
		g, err := Greedy(in)
		if err != nil {
			t.Fatal(err)
		}
		sameTransfers(t, "Greedy order "+strconv.Itoa(round), g, gref)
	}

	// Same From and same amount: ordered by To.
	ts, err := Minimal([]Balance{{ID: "z", Amount: -10}, {ID: "b", Amount: 5}, {ID: "a", Amount: 5}})
	if err != nil {
		t.Fatal(err)
	}
	sameTransfers(t, "To tie-break", ts, []Transfer{
		{From: "z", To: "a", Amount: 5},
		{From: "z", To: "b", Amount: 5},
	})
}

func sameTransfers(t *testing.T, what string, got, want []Transfer) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s: got %v, want %v", what, got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("%s: got %v, want %v", what, got, want)
		}
	}
}

// Minimal must not modify its input.
func TestMinimalDoesNotMutateInput(t *testing.T) {
	in := []Balance{{ID: "a", Amount: 7}, {ID: "b", Amount: -7}}
	if _, err := Minimal(in); err != nil {
		t.Fatal(err)
	}
	if in[0].Amount != 7 || in[1].Amount != -7 {
		t.Fatalf("input changed: %v", in)
	}
}

// Randomised property check with a fixed-seed LCG: for many random groups,
// the transfers always settle exactly and stay within n-1.
func TestMinimalProperties(t *testing.T) {
	seed := uint64(42)
	next := func(n int64) int64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int64((seed >> 33) % uint64(n))
	}
	for round := 0; round < 200; round++ {
		n := int(next(12)) + 1
		balances := make([]Balance, n)
		var sum int64
		for i := 0; i < n-1; i++ {
			amt := next(2_000_001) - 1_000_000
			if next(5) == 0 {
				amt = 0
			}
			balances[i] = Balance{ID: "p" + strconv.Itoa(i), Amount: amt}
			sum += amt
		}
		balances[n-1] = Balance{ID: "p" + strconv.Itoa(n-1), Amount: -sum}
		ts, err := Minimal(balances)
		if err != nil {
			t.Fatalf("round %d: %v", round, err)
		}
		checkSettles(t, balances, ts)
	}
}

func TestLedger(t *testing.T) {
	l := NewLedger()
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	must(l.Owe("bob", "alice", 10))
	must(l.Owe("carol", "alice", 20))
	must(l.Owe("alice", "bob", 5))
	must(l.Owe("dave", "dave", 99)) // self-debt: only registers dave
	if l.Balance("alice") != 25 || l.Balance("bob") != -5 || l.Balance("carol") != -20 || l.Balance("dave") != 0 {
		t.Fatalf("balances %v", l.Balances())
	}
	bs := l.Balances()
	ids := ""
	for _, b := range bs {
		ids += b.ID + ","
	}
	if ids != "alice,bob,carol,dave," {
		t.Fatalf("Balances not sorted by id: %s", ids)
	}

	must(l.Paid("carol", "alice", 20)) // carol pays the debt
	if l.Balance("carol") != 0 || l.Balance("alice") != 5 {
		t.Fatalf("after Paid: %v", l.Balances())
	}
	ts, err := l.Transfers()
	must(err)
	if len(ts) != 1 || ts[0] != (Transfer{From: "bob", To: "alice", Amount: 5}) {
		t.Fatalf("transfers %v", ts)
	}

	if l.Owe("", "a", 1) != ErrEmptyID || l.Owe("a", "b", -1) != ErrNegative || l.Add("", 1) != ErrEmptyID {
		t.Fatal("expected input errors")
	}
	must(l.Add("x", maxInt64))
	if l.Add("x", 1) != ErrOverflow {
		t.Fatal("expected overflow")
	}
	// A failed Owe or Add must not register anyone or change anything.
	before := len(l.Balances())
	if l.Owe("y", "x", 1) != ErrOverflow {
		t.Fatal("expected overflow on creditor")
	}
	if l.Add("x", 1) != ErrOverflow {
		t.Fatal("expected overflow on Add")
	}
	must(l.Add("w", -maxInt64))
	before++
	if l.Add("w", -2) != ErrOverflow || l.Owe("w", "v", 2) != ErrOverflow {
		t.Fatal("expected overflow on debtor")
	}
	if got := len(l.Balances()); got != before {
		t.Fatalf("failed calls registered participants: %v", l.Balances())
	}
	if l.Balance("x") != maxInt64 || l.Balance("w") != -maxInt64 {
		t.Fatalf("failed calls changed balances: %v", l.Balances())
	}

	// Zero amounts and self-debts still register the IDs.
	must(l.Owe("p", "q", 0))
	must(l.Owe("r", "r", 3))
	if got := len(l.Balances()); got != before+3 {
		t.Fatalf("zero/self Owe should register ids: %v", l.Balances())
	}
}

func TestLedgerPaidErrors(t *testing.T) {
	l := NewLedger()
	if l.Paid("a", "b", -1) != ErrNegative || l.Paid("", "b", 1) != ErrEmptyID {
		t.Fatal("expected Paid input errors")
	}
	if len(l.Balances()) != 0 {
		t.Fatalf("failed Paid registered ids: %v", l.Balances())
	}
	if err := l.Paid("a", "a", 5); err != nil {
		t.Fatal(err)
	}
	if bs := l.Balances(); len(bs) != 1 || bs[0] != (Balance{ID: "a", Amount: 0}) {
		t.Fatalf("self Paid: %v", bs)
	}
}

func TestLedgerUnbalanced(t *testing.T) {
	l := NewLedger()
	if err := l.Add("a", 5); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Transfers(); err != ErrUnbalanced {
		t.Fatalf("got %v, want ErrUnbalanced", err)
	}
}

func TestLedgerZeroValue(t *testing.T) {
	var l Ledger
	if len(l.Balances()) != 0 || l.Balance("a") != 0 {
		t.Fatal("zero Ledger should be empty")
	}
	if err := l.Owe("a", "b", 1); err != nil {
		t.Fatal(err)
	}
	ts, err := l.Transfers()
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) != 1 || ts[0] != (Transfer{From: "a", To: "b", Amount: 1}) {
		t.Fatalf("transfers %v", ts)
	}
}

func TestSplitEqual(t *testing.T) {
	cases := []struct {
		total int64
		n     int
		want  []int64
	}{
		{100, 4, []int64{25, 25, 25, 25}},
		{10, 3, []int64{4, 3, 3}},
		{11, 3, []int64{4, 4, 3}},
		{2, 5, []int64{1, 1, 0, 0, 0}},
		{0, 2, []int64{0, 0}},
		{36_500_000, 3, []int64{12_166_667, 12_166_667, 12_166_666}},
	}
	for _, c := range cases {
		got, err := SplitEqual(c.total, c.n)
		if err != nil {
			t.Fatal(err)
		}
		var sum int64
		for i := range c.want {
			if got[i] != c.want[i] {
				t.Errorf("SplitEqual(%d,%d) = %v, want %v", c.total, c.n, got, c.want)
				break
			}
			sum += got[i]
		}
		if sum != c.total {
			t.Errorf("SplitEqual(%d,%d) sums to %d", c.total, c.n, sum)
		}
	}
	if _, err := SplitEqual(10, 0); err == nil {
		t.Error("n=0 should fail")
	}
	if _, err := SplitEqual(-1, 2); err != ErrNegative {
		t.Error("negative total should fail")
	}
}

// The package doc's example: greedy needs 4 transfers, the optimum is 3.
func TestGreedyVsMinimal(t *testing.T) {
	balances := []Balance{
		{ID: "a", Amount: 8},
		{ID: "e", Amount: 9},
		{ID: "b", Amount: -2},
		{ID: "c", Amount: -7},
		{ID: "d", Amount: -8},
	}
	g, err := Greedy(balances)
	if err != nil {
		t.Fatal(err)
	}
	wantG := []string{"d -> e: 8", "c -> a: 7", "b -> a: 1", "b -> e: 1"}
	if len(g) != len(wantG) {
		t.Fatalf("greedy: %v", g)
	}
	for i := range wantG {
		if g[i].String() != wantG[i] {
			t.Errorf("greedy %d: got %q, want %q", i, g[i].String(), wantG[i])
		}
	}
	checkSettles(t, balances, g)

	m, err := Minimal(balances)
	if err != nil {
		t.Fatal(err)
	}
	wantM := []string{"d -> a: 8", "c -> e: 7", "b -> e: 2"}
	if len(m) != len(wantM) {
		t.Fatalf("minimal: %v", m)
	}
	for i := range wantM {
		if m[i].String() != wantM[i] {
			t.Errorf("minimal %d: got %q, want %q", i, m[i].String(), wantM[i])
		}
	}
	checkSettles(t, balances, m)
}

// maxGroups is an independent brute force: the most disjoint zero-sum groups
// the values can be split into (the first value is always in the first group).
func maxGroups(vals []int64) int {
	if len(vals) == 0 {
		return 0
	}
	rest := vals[1:]
	best := 0
	n := len(rest)
	for mask := 0; mask < 1<<uint(n); mask++ {
		sum := vals[0]
		left := []int64{}
		for i := 0; i < n; i++ {
			if mask&(1<<uint(i)) != 0 {
				sum += rest[i]
			} else {
				left = append(left, rest[i])
			}
		}
		if sum == 0 {
			if g := 1 + maxGroups(left); g > best {
				best = g
			}
		}
	}
	return best
}

// Minimal always reaches the proven optimum n - maxGroups.
func TestMinimalIsOptimal(t *testing.T) {
	seed := uint64(7)
	next := func(n int64) int64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int64((seed >> 33) % uint64(n))
	}
	beaten := 0
	for round := 0; round < 150; round++ {
		n := int(next(7)) + 2 // 2..8 participants
		vals := make([]int64, 0, n)
		balances := []Balance{}
		var sum int64
		for i := 0; i < n-1; i++ {
			v := next(19) - 9 // small values make zero-sum subsets common
			if v == 0 {
				v = 1
			}
			vals = append(vals, v)
			sum += v
			balances = append(balances, Balance{ID: "p" + strconv.Itoa(i), Amount: v})
		}
		if sum == 0 {
			continue
		}
		vals = append(vals, -sum)
		balances = append(balances, Balance{ID: "p" + strconv.Itoa(n-1), Amount: -sum})

		m, err := Minimal(balances)
		if err != nil {
			t.Fatal(err)
		}
		checkSettles(t, balances, m)
		want := len(vals) - maxGroups(vals)
		if len(m) != want {
			t.Fatalf("round %d %v: Minimal gave %d transfers, optimum is %d", round, vals, len(m), want)
		}
		g, err := Greedy(balances)
		if err != nil {
			t.Fatal(err)
		}
		checkSettles(t, balances, g)
		if len(g) < len(m) {
			t.Fatalf("greedy beat minimal on %v", vals)
		}
		if len(g) > len(m) {
			beaten++
		}
	}
	if beaten == 0 {
		t.Error("expected some cases where Minimal beats Greedy")
	}
}

func TestMinimalFallback(t *testing.T) {
	// More than ExactLimit participants: Greedy, still correct and <= n-1.
	balances := []Balance{}
	for i := 0; i < ExactLimit+3; i++ {
		balances = append(balances, Balance{ID: "c" + strconv.Itoa(i), Amount: int64(i + 1)})
	}
	var sum int64
	for _, b := range balances {
		sum += b.Amount
	}
	balances = append(balances, Balance{ID: "z", Amount: -sum})
	ts, err := Minimal(balances)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, balances, ts)

	// limit 0 always uses Greedy.
	ex := []Balance{{ID: "a", Amount: 8}, {ID: "e", Amount: 9}, {ID: "b", Amount: -2}, {ID: "c", Amount: -7}, {ID: "d", Amount: -8}}
	ts, _ = MinimalN(ex, 0)
	if len(ts) != 4 {
		t.Fatalf("MinimalN(0) should be greedy: %v", ts)
	}

	// Absolute values that overflow when added: exact search is skipped.
	big := []Balance{{ID: "a", Amount: maxInt64}, {ID: "b", Amount: -maxInt64}, {ID: "c", Amount: 5}, {ID: "d", Amount: -5}}
	ts, err = Minimal(big)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, big, ts)
}

func TestSplitWeighted(t *testing.T) {
	cases := []struct {
		total   int64
		weights []int64
		want    []int64
	}{
		{100, []int64{2, 1, 1}, []int64{50, 25, 25}},
		{10, []int64{1, 1, 1}, []int64{4, 3, 3}},
		{7, []int64{3, 1}, []int64{5, 2}},
		{1, []int64{1, 1000}, []int64{0, 1}},
		{0, []int64{5}, []int64{0}},
		{84_000_000, []int64{2, 1, 1}, []int64{42_000_000, 21_000_000, 21_000_000}},
		{1_000_000_000_000_000, []int64{1000, 1}, []int64{999_000_999_000_999, 999_000_999_001}},
	}
	for _, c := range cases {
		got, err := SplitWeighted(c.total, c.weights)
		if err != nil {
			t.Fatalf("%v: %v", c, err)
		}
		var sum int64
		for i := range c.want {
			if got[i] != c.want[i] {
				t.Errorf("SplitWeighted(%d, %v) = %v, want %v", c.total, c.weights, got, c.want)
				break
			}
		}
		for _, p := range got {
			sum += p
		}
		if sum != c.total {
			t.Errorf("SplitWeighted(%d, %v) sums to %d", c.total, c.weights, sum)
		}
	}
	if _, err := SplitWeighted(1, nil); err != ErrNoParts {
		t.Error("no weights")
	}
	if _, err := SplitWeighted(1, []int64{0}); err != ErrBadWeight {
		t.Error("zero weight")
	}
	if _, err := SplitWeighted(1, []int64{MaxWeight + 1}); err != ErrWeightTooLarge {
		t.Error("weight too large")
	}
	if _, err := SplitWeighted(100, []int64{3333, 3333, 3334}); err != ErrWeightTooLarge {
		t.Errorf("basis points: got %v, want ErrWeightTooLarge", err)
	}
	if _, err := SplitWeighted(1, []int64{-1}); err != ErrBadWeight {
		t.Error("negative weight")
	}
	if _, err := SplitWeighted(-1, []int64{1}); err != ErrNegative {
		t.Error("negative total")
	}
	if _, err := SplitWeighted(MaxWeightedTotal+1, []int64{1}); err != ErrOverflow {
		t.Error("total too large")
	}
}

// Above maxInt64/2 per side the sum of |amounts| overflows, but the sum of
// the positive amounts still fits, so the search stays exact.
func TestMinimalExactWithLargeAmounts(t *testing.T) {
	h := maxInt64/2 + 1
	bs := []Balance{
		{ID: "x", Amount: h}, {ID: "y", Amount: -h},
		{ID: "a", Amount: 8}, {ID: "e", Amount: 9},
		{ID: "b", Amount: -2}, {ID: "c", Amount: -7}, {ID: "d", Amount: -8},
	}
	ts, err := Minimal(bs)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, bs, ts)
	// Optimum: {x,y}, {a,d}, {b,c,e} -> 7 - 3 = 4.
	if len(ts) != 4 {
		t.Fatalf("got %d transfers %v, want 4", len(ts), ts)
	}
}

// A huge limit is clamped to MaxExactLimit: no panic, no 2^n blow-up.
func TestMinimalNHugeLimit(t *testing.T) {
	bs := []Balance{}
	var sum int64
	for i := 0; i < 24; i++ {
		v := int64(i%7 + 1)
		if i%2 == 1 {
			v = -v * 3
		}
		bs = append(bs, Balance{ID: "p" + strconv.Itoa(i), Amount: v})
		sum += v
	}
	bs = append(bs, Balance{ID: "z", Amount: -sum})
	for _, limit := range []int{64, 1000} {
		ts, err := MinimalN(bs, limit)
		if err != nil {
			t.Fatalf("limit %d: %v", limit, err)
		}
		checkSettles(t, bs, ts)
	}
}

func TestCheck(t *testing.T) {
	bs := []Balance{{ID: "a", Amount: 10}, {ID: "b", Amount: -4}, {ID: "c", Amount: -6}}
	good := []Transfer{{From: "c", To: "a", Amount: 6}, {From: "b", To: "a", Amount: 4}}
	if err := Check(bs, good); err != nil {
		t.Fatalf("good plan rejected: %v", err)
	}
	bad := []struct {
		name string
		ts   []Transfer
		want error
	}{
		{"short", []Transfer{{From: "c", To: "a", Amount: 6}}, ErrPlanMismatch},
		{"wrong amounts", []Transfer{{From: "c", To: "a", Amount: 5}, {From: "b", To: "a", Amount: 5}}, ErrPlanMismatch},
		{"zero amount", append([]Transfer{{From: "b", To: "c", Amount: 0}}, good...), ErrPlanMismatch},
		{"negative amount", []Transfer{{From: "a", To: "c", Amount: -6}, {From: "b", To: "a", Amount: 4}}, ErrPlanMismatch},
		{"self", append([]Transfer{{From: "a", To: "a", Amount: 1}}, good...), ErrPlanMismatch},
		{"unknown id", append([]Transfer{{From: "b", To: "zed", Amount: 1}}, good...), ErrPlanMismatch},
		{"overflow", []Transfer{{From: "a", To: "b", Amount: maxInt64}}, ErrOverflow},
	}
	for _, c := range bad {
		if err := Check(bs, c.ts); err != c.want {
			t.Errorf("%s: got %v, want %v", c.name, err, c.want)
		}
	}
	if err := Check(nil, nil); err != nil {
		t.Fatalf("empty plan: %v", err)
	}
}

// The exact/greedy switch at n == ExactLimit: four zero-sum triples need
// 4*2 = 8 transfers; Greedy (and MinimalN one below the limit) needs 10.
func TestMinimalAtExactLimit(t *testing.T) {
	bs := []Balance{
		{ID: "a1", Amount: 8}, {ID: "b1", Amount: 9}, {ID: "c1", Amount: -17},
		{ID: "a2", Amount: 10}, {ID: "b2", Amount: 11}, {ID: "c2", Amount: -21},
		{ID: "a3", Amount: 30}, {ID: "b3", Amount: 1}, {ID: "c3", Amount: -31},
		{ID: "a4", Amount: 13}, {ID: "b4", Amount: 14}, {ID: "c4", Amount: -27},
	}
	if len(bs) != ExactLimit {
		t.Fatalf("test assumes ExactLimit = %d", len(bs))
	}
	m, err := Minimal(bs)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, bs, m)
	g, err := Greedy(bs)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, bs, g)
	below, err := MinimalN(bs, ExactLimit-1)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, bs, below)
	// Zero balances do not count toward the limit.
	withZero := append(append([]Balance{}, bs...), Balance{ID: "zz"})
	mz, err := Minimal(withZero)
	if err != nil {
		t.Fatal(err)
	}
	checkSettles(t, withZero, mz)
	if len(m) != 8 || len(g) != 10 || len(below) != 10 || len(mz) != 8 {
		t.Fatalf("Minimal %d, Greedy %d, MinimalN(limit-1) %d, with zero %d; want 8, 10, 10, 8",
			len(m), len(g), len(below), len(mz))
	}
}

// Minimal reaches the proven optimum for 9..ExactLimit participants too.
func TestMinimalIsOptimalLarge(t *testing.T) {
	seed := uint64(99)
	next := func(n int64) int64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int64((seed >> 33) % uint64(n))
	}
	for n := 9; n <= ExactLimit; n++ {
		for round := 0; round < 3; round++ {
			vals := make([]int64, 0, n)
			balances := []Balance{}
			var sum int64
			for i := 0; i < n-1; i++ {
				v := next(13) - 6
				if v == 0 {
					v = 1
				}
				vals = append(vals, v)
				sum += v
				balances = append(balances, Balance{ID: "p" + strconv.Itoa(i), Amount: v})
			}
			if sum == 0 {
				continue
			}
			vals = append(vals, -sum)
			balances = append(balances, Balance{ID: "p" + strconv.Itoa(n-1), Amount: -sum})
			m, err := Minimal(balances)
			if err != nil {
				t.Fatal(err)
			}
			checkSettles(t, balances, m)
			if want := len(vals) - maxGroups(vals); len(m) != want {
				t.Fatalf("n=%d %v: Minimal gave %d, optimum %d", n, vals, len(m), want)
			}
		}
	}
}
