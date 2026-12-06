package tabzero

import "testing"

// The arithmetic is the product here, so the tests aim at the properties that
// must hold for *every* input rather than at one happy path: money conservation
// under uneven division, a settlement that actually clears every position, at
// most N−1 transfers, and a plan that does not depend on the order the balances
// happen to arrive in.

var (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1kcdd3n0d472g2p5l8svyg9t0wq6h5857nq992f"
	carol = "g1d598tyfatprdstalqutk62cnzpm3thvyy9mypg"
	dave  = "g1w4qqmxdk59xsh3x5hnp2z78s4ymyva8pnenfem"
)

// --- SplitShares: conservation ---------------------------------------------

func TestSharesAlwaysSumToAmount(t *testing.T) {
	sets := [][]string{
		{alice},
		{alice, bob},
		{alice, bob, carol},
		{alice, bob, carol, dave},
	}
	for _, among := range sets {
		for _, amount := range []int64{1, 2, 3, 7, 10, 99, 100, 101, 1000, 999983} {
			sh := SplitShares(amount, among)
			if len(sh) != len(among) {
				t.Fatalf("amount=%d among=%d: got %d shares", amount, len(among), len(sh))
			}
			var sum int64
			for _, v := range sh {
				sum += v
			}
			if sum != amount {
				t.Fatalf("amount=%d among=%d: shares sum to %d", amount, len(among), sum)
			}
		}
	}
}

func TestRemainderGoesToEarliestAddresses(t *testing.T) {
	// 10 across 3 = 3 each with ONE unit left over; that unit lands on the
	// lowest address *by string order*, not on whoever was typed first. This is
	// the property that makes the split deterministic, so the test derives the
	// expected order from the addresses themselves instead of assuming it.
	among := []string{carol, alice, bob} // deliberately unsorted input
	sh := SplitShares(10, among)
	sorted := []string{alice, bob, carol}
	for i := 0; i < len(sorted); i++ {
		for j := i + 1; j < len(sorted); j++ {
			if sorted[j] < sorted[i] {
				sorted[i], sorted[j] = sorted[j], sorted[i]
			}
		}
	}
	for i, addr := range sorted {
		want := int64(3)
		if i == 0 {
			want = 4
		}
		if sh[addr] != want {
			t.Fatalf("share of %s = %d, want %d (sorted position %d); shares=%v",
				addr, sh[addr], want, i, sh)
		}
	}
	// Same split, different input order: the result must be identical.
	sh2 := SplitShares(10, []string{bob, carol, alice})
	for addr, v := range sh {
		if sh2[addr] != v {
			t.Fatalf("split depends on input order: %s got %d then %d", addr, v, sh2[addr])
		}
	}
}

func TestAmountSmallerThanGroupStillConserves(t *testing.T) {
	// 2 units across 4 people: exactly two people owe 1 and two owe 0 — no unit
	// may be invented to make it "look" even. Which two is decided by address
	// order, so the test asserts the shape, not the names.
	sh := SplitShares(2, []string{alice, bob, carol, dave})
	var ones, zeros int
	for _, v := range sh {
		switch v {
		case 1:
			ones++
		case 0:
			zeros++
		default:
			t.Fatalf("share %d is neither 0 nor 1 for a 2-unit split", v)
		}
	}
	if ones != 2 || zeros != 2 {
		t.Fatalf("2 units over 4 members = %d ones / %d zeros, want 2/2", ones, zeros)
	}
}

func TestSharesOfNothingIsEmpty(t *testing.T) {
	if len(SplitShares(0, []string{alice})) != 0 {
		t.Fatal("a zero amount must not produce a share")
	}
	if len(SplitShares(10, nil)) != 0 {
		t.Fatal("an empty group must not produce a share")
	}
}

// --- PlanTransfers: clearance, count bound, order independence --------------

func applyPlan(bs []Balance, plan []Transfer) map[string]int64 {
	pos := map[string]int64{}
	for _, b := range bs {
		pos[b.Addr] = b.Net
	}
	for _, t := range plan {
		pos[t.From] += t.Amount
		pos[t.To] -= t.Amount
	}
	return pos
}

func TestPlanClearsEveryPosition(t *testing.T) {
	fixtures := [][]Balance{
		{{Addr: alice, Net: -300}, {Addr: bob, Net: 300}},
		{{Addr: alice, Net: -500}, {Addr: bob, Net: -500}, {Addr: carol, Net: 700}, {Addr: dave, Net: 300}},
		{{Addr: alice, Net: 0}, {Addr: bob, Net: 0}},
		{{Addr: alice, Net: -1}, {Addr: bob, Net: -1}, {Addr: carol, Net: -1}, {Addr: dave, Net: 3}},
		{{Addr: alice, Net: 5}, {Addr: bob, Net: -5}, {Addr: carol, Net: 0}},
	}
	for i, bs := range fixtures {
		plan := PlanTransfers(bs)
		for addr, v := range applyPlan(bs, plan) {
			if v != 0 {
				t.Fatalf("fixture %d: %s left at %d after the plan", i, addr, v)
			}
		}
		if len(plan) > len(bs)-1 && len(bs) > 1 {
			t.Fatalf("fixture %d: %d transfers for %d members (cap N-1)", i, len(plan), len(bs))
		}
		for _, tr := range plan {
			if tr.Amount <= 0 {
				t.Fatalf("fixture %d: non-positive transfer %d", i, tr.Amount)
			}
		}
	}
}

func TestPlanIsIndependentOfInputOrder(t *testing.T) {
	bs := []Balance{
		{Addr: alice, Net: -700}, {Addr: bob, Net: 300},
		{Addr: carol, Net: 400}, {Addr: dave, Net: 0},
	}
	shuffled := []Balance{bs[2], bs[0], bs[3], bs[1]}
	p1, p2 := PlanTransfers(bs), PlanTransfers(shuffled)
	if len(p1) != len(p2) {
		t.Fatalf("plans differ in length: %d vs %d", len(p1), len(p2))
	}
	for i := range p1 {
		if p1[i] != p2[i] {
			t.Fatalf("transfer %d differs: %+v vs %+v", i, p1[i], p2[i])
		}
	}
}

func TestPlanDoesNotMutateBalances(t *testing.T) {
	bs := []Balance{{Addr: alice, Net: -10}, {Addr: bob, Net: 10}}
	PlanTransfers(bs)
	if bs[0].Net != -10 || bs[1].Net != 10 {
		t.Fatalf("PlanTransfers mutated its input: %+v", bs)
	}
}

func TestSquareGroupNeedsNothing(t *testing.T) {
	if plan := PlanTransfers([]Balance{{Addr: alice, Net: 0}, {Addr: bob, Net: 0}}); len(plan) != 0 {
		t.Fatalf("a square group produced %d transfers", len(plan))
	}
}

// --- state machine (driven through the caller-free cores) ------------------
//
// The transaction wrappers differ from the cores only in where the caller comes
// from (cur.Previous()); everything else, including every auth check and every
// derived number, is the same code path exercised here.

var tA, tB, tC, tD = alice, bob, carol, dave

func mk(slug, title, owner string) *Group {
	newGroup(owner, slug, title)
	return groupBy[slug]
}

func TestGroupOwnerIsFirstMemberAndCaller(t *testing.T) {
	g := mk("t1-owner", "Trip to the coast", tA)
	if g.Owner != alice {
		t.Fatalf("owner = %s, want the caller %s", g.Owner, alice)
	}
	if len(g.Members) != 1 || g.Members[0] != alice {
		t.Fatalf("members = %v, want [%s]", g.Members, alice)
	}
}

func TestAddMemberIsOwnerOnlyAndRejectsDuplicates(t *testing.T) {
	g := mk("t2-members", "Flat 3B", tA)
	addMember(g, alice, bob)
	addMember(g, alice, carol)
	if len(g.Members) != 3 {
		t.Fatalf("members = %v", g.Members)
	}
	if !(g.Members[0] < g.Members[1] && g.Members[1] < g.Members[2]) {
		t.Fatalf("members not stored in address order: %v", g.Members)
	}
	expectPanic(t, "caller is not the group owner", func() { addMember(g, bob, dave) })
	expectPanic(t, "already a member", func() { addMember(g, alice, bob) })
	expectPanic(t, "valid g1 address", func() { addMember(g, alice, "not-an-address") })
	expectPanic(t, "already exists", func() { newGroup(alice, "t2-members", "dup") })
	expectPanic(t, "slug", func() { newGroup(alice, "Bad Slug", "x") })
}

func TestExpensePayerIsCallerAndBalancesSumToZero(t *testing.T) {
	g := mk("t3-ledger", "Household", tA)
	addMember(g, alice, bob)
	addMember(g, alice, carol)

	addExpense(g, alice, "100", "groceries", "")                    // 3 ways: 34/33/33
	addExpense(g, bob, "30", "taxi", "")                            // 10 each
	addExpense(g, carol, "12", "coffee", alice+","+bob)             // 6/6

	if len(g.Expenses) != 3 {
		t.Fatalf("expenses = %d, want 3", len(g.Expenses))
	}
	if g.Expenses[0].PaidBy != alice || g.Expenses[1].PaidBy != bob || g.Expenses[2].PaidBy != carol {
		t.Fatalf("payers = %s %s %s — the calling address must be stored per row",
			g.Expenses[0].PaidBy, g.Expenses[1].PaidBy, g.Expenses[2].PaidBy)
	}

	bs := NetBalances("t3-ledger")
	var net, paid, owed int64
	for _, b := range bs {
		net += b.Net
		paid += b.Paid
		owed += b.Owed
	}
	if net != 0 {
		t.Fatalf("net positions sum to %d, must be 0 (money conservation)", net)
	}
	if paid != owed || paid != SumExpenses("t3-ledger") || paid != 142 {
		t.Fatalf("paid=%d owed=%d total=%d (want 142) — three views of the same money disagree",
			paid, owed, SumExpenses("t3-ledger"))
	}
	// 100 split across 3 members: the extra unit goes to the lowest address.
	sh := SplitShares(100, g.Members)
	var sumShares, mx int64
	for _, v := range sh {
		sumShares += v
		if v > mx {
			mx = v
		}
	}
	if sumShares != 100 || mx != 34 {
		t.Fatalf("split of 100 over 3 = %v (sum %d, max %d), want sum 100 max 34", sh, sumShares, mx)
	}
	if sh[g.Members[0]] != 34 {
		t.Fatalf("the extra unit went to %s, want the lowest address %s", sh[g.Members[0]], g.Members[0])
	}
}

func TestNonMemberCannotRecordAnExpense(t *testing.T) {
	g := mk("t4-outsider", "Boat", tA)
	expectPanic(t, "not a member", func() { addExpense(g, dave, "10", "fuel", "") })
}

func TestExpenseRejectsBadInput(t *testing.T) {
	g := mk("t5-bad", "Bad input", tA)
	addMember(g, alice, bob)
	for _, amt := range []string{"0", "-5", "abc", "1.5", "1000000001", ""} {
		expectPanic(t, "amount", func() { addExpense(g, alice, amt, "x", "") })
	}
	expectPanic(t, "duplicate address in split", func() { addExpense(g, alice, "10", "x", bob+","+bob) })
	expectPanic(t, "not a member", func() { addExpense(g, alice, "10", "x", dave) })
	expectPanic(t, "note", func() { addExpense(g, alice, "10", "", "") })
	expectPanic(t, "at least one member", func() { addExpense(g, alice, "10", "x", ",") })
}

func TestSettlePlanOfARealLedgerClearsIt(t *testing.T) {
	g := mk("t6-trip", "Ski weekend", tA)
	addMember(g, alice, bob)
	addMember(g, alice, carol)
	addMember(g, alice, dave)
	addExpense(g, alice, "400", "chalet", "")                            // 100 each
	addExpense(g, bob, "120", "lift passes", alice+","+bob+","+carol)    // 40 each
	addExpense(g, carol, "90", "dinner", "")

	bs := NetBalances("t6-trip")
	plan := SettlePlan("t6-trip")
	if len(plan) > 3 {
		t.Fatalf("%d transfers for 4 members (cap N-1 = 3)", len(plan))
	}
	for addr, v := range applyPlan(bs, plan) {
		if v != 0 {
			t.Fatalf("%s still at %d after the plan", addr, v)
		}
	}
	again := SettlePlan("t6-trip")
	if len(again) != len(plan) {
		t.Fatalf("plan changed between two reads: %d vs %d transfers", len(plan), len(again))
	}
	for i := range plan {
		if plan[i] != again[i] {
			t.Fatalf("transfer %d differs between reads: %+v vs %+v", i, plan[i], again[i])
		}
	}
}

func TestRenderMentionsConservationAndPlan(t *testing.T) {
	g := mk("t7-render", "Render me", tA)
	addMember(g, alice, bob)
	addExpense(g, alice, "25", "snacks", "")
	out := Render("t7-render")
	for _, want := range []string{"Balances (derived, not stored)", "Settlement plan", "Sum of net positions: 0"} {
		if !contains(out, want) {
			t.Fatalf("render is missing %q:\n%s", want, out)
		}
	}
	if idx := Render(""); !contains(idx, "t7-render") {
		t.Fatalf("index does not list the group:\n%s", idx)
	}
	if !contains(out, "at most N−1 = 1") {
		t.Fatalf("render does not state the transfer bound:\n%s", out)
	}
}

func expectPanic(t *testing.T, substr string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected a panic containing %q, got none", substr)
		}
		s, ok := r.(string)
		if !ok {
			t.Fatalf("panic value is not a string: %v", r)
		}
		if !contains(s, substr) {
			t.Fatalf("panic %q does not contain %q", s, substr)
		}
	}()
	f()
}

func contains(s, sub string) bool {
	return indexOf(s, sub) >= 0
}

func indexOf(s, sub string) int {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return i
		}
	}
	return -1
}
