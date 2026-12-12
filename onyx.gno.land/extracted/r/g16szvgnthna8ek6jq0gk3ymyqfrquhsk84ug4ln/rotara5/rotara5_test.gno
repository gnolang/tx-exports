package rotara5

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmPath = "gno.land/r/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/rotara5"
const M = int64(1000000)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	eve   = testutils.TestAddress("eve")
)

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, denom) }
func realmBal() int64          { return balance(chain.PackageAddress(realmPath)) }

// send simulates coins attached to the next wallet call.
// Call testing.SetRealm in the test body itself: it only affects that frame.
func send(amt int64) {
	if amt > 0 {
		testing.IssueCoins(chain.PackageAddress(realmPath), chain.Coins{{denom, amt}})
		testing.SetOriginSend(chain.Coins{{denom, amt}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected %q, but nothing went wrong", want)
	}
	msg := ufmt.Sprintf("%v", r)
	if !strings.Contains(msg, want) {
		t.Fatalf("got %q, want it to contain %q", msg, want)
	}
}

func reset() {
	circles = nil
	froms = map[int]int{}
	records = map[string]*record{}
}

func fund(a address, amt int64) { testing.IssueCoins(a, chain.Coins{{denom, amt}}) }

// A circle of alice, bob, carol: share 1 GNOT, deposit `dep`, 120 second rounds.
func setup(cur realm, dep int64, clean bool) int {
	testing.SetRealm(testing.NewUserRealm(alice)); send(dep)
	id := CreateCircle(cross(cur), "Friends", M, 3, dep, 120, 120, clean)
	join(cur, bob, id, dep)
	join(cur, carol, id, dep)
	return id
}

func pay(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who)); send(M)
	Pay(cross(cur), id)
}

func offer(cur realm, who address, id int, d int64) {
	testing.SetRealm(testing.NewUserRealm(who)); send(0)
	Offer(cross(cur), id, d)
}

// join: ask to join, then every current member says yes.
func join(cur realm, who address, id int, dep int64) {
	testing.SetRealm(testing.NewUserRealm(who)); send(dep)
	AskToJoin(cross(cur), id)
	for _, m := range circles[id].Members() {
		vote(cur, address(m), id, who, true)
	}
}

func vote(cur realm, voter address, id int, who address, yes bool) {
	testing.SetRealm(testing.NewUserRealm(voter)); send(0)
	Vote(cross(cur), id, who.String(), yes)
}

func ask(cur realm, who address, id int, dep int64) {
	testing.SetRealm(testing.NewUserRealm(who)); send(dep)
	AskToJoin(cross(cur), id)
}

// joinBad attaches coins without crediting the realm (a refused call moves no coins).
func joinBad(cur realm, who address, id int, dep int64, direct ...bool) {
	testing.SetRealm(testing.NewUserRealm(who))
	if dep > 0 {
		testing.SetOriginSend(chain.Coins{{denom, dep}})
	} else {
		testing.SetOriginSend(nil)
	}
	if len(direct) > 0 {
		Join(cross(cur), id)
		return
	}
	AskToJoin(cross(cur), id)
}

func settle(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who)); send(0)
	Settle(cross(cur), id)
}

func TestDepositTakenAndReturned(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	id := CreateCircle(cross(cur), "Friends", M, 3, M, 120, 120, false)
	mustPanic(t, "wrong deposit", func() { joinBad(cur, bob, id, M/2) })
	mustPanic(t, "right amount", func() { joinBad(cur, bob, id, 0) })
	join(cur, bob, id, M)
	join(cur, carol, id, M)
	if realmBal() != 3*M {
		t.Fatalf("realm should hold 3 deposits, has %d", realmBal())
	}
	people := []address{alice, bob, carol}
	for round, winner := range people {
		before := balance(winner)
		for _, p := range people {
			pay(cur, p, id)
		}
		got := balance(winner) - before
		if round < 2 && got != 3*M {
			t.Fatalf("round %d: winner got %d", round, got)
		}
		if round == 2 && got != 4*M { // pot + own deposit back
			t.Fatalf("last round: winner got %d, want pot plus deposit", got)
		}
	}
	if realmBal() != 0 {
		t.Fatalf("realm should be empty, holds %d", realmBal())
	}
	for _, p := range people {
		r := records[p.String()]
		if r.finished != 1 || r.onTime != 3 || r.missed != 0 {
			t.Fatalf("record wrong: %+v", *r)
		}
	}
	mustPanic(t, "finished", func() { pay(cur, alice, id) })
}

func TestMissedPaymentCoveredByDeposit(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false)
	pay(cur, alice, id)
	pay(cur, carol, id)
	// before the deadline nobody can settle
	mustPanic(t, "deadline", func() { settle(cur, eve, id) })
	testing.SkipHeights(30) // 150 seconds
	before := balance(alice)
	settle(cur, eve, id) // a stranger can close the round
	if got := balance(alice) - before; got != 3*M {
		t.Fatalf("alice should still get the full pot, got %d", got)
	}
	r := records[bob.String()]
	if r.missed != 1 || r.defaulted != 0 {
		t.Fatalf("bob should be missed, not defaulted: %+v", *r)
	}
	if records[alice.String()].missed != 0 || records[carol.String()].missed != 0 {
		t.Fatal("payers must stay clean")
	}
	if records[eve.String()] != nil {
		t.Fatal("the person who settled gets no record")
	}
	// realm holds alice's and carol's deposits only
	if realmBal() != 2*M {
		t.Fatalf("realm should hold 2 deposits, has %d", realmBal())
	}
	// cannot settle the same round again
	mustPanic(t, "deadline", func() { settle(cur, eve, id) })
}

func TestDefaultedWhenNoDepositLeft(cur realm, t *testing.T) {
	reset()
	id := setup(cur, 0, false)
	pay(cur, alice, id)
	testing.SkipHeights(30)
	before := balance(alice)
	settle(cur, bob, id)
	if got := balance(alice) - before; got != M {
		t.Fatalf("smaller pot expected (1 GNOT), got %d", got)
	}
	if r := records[bob.String()]; r.missed != 1 || r.defaulted != 1 {
		t.Fatalf("bob should be defaulted: %+v", *r)
	}
	if r := records[carol.String()]; r.missed != 1 || r.defaulted != 1 {
		t.Fatalf("carol should be defaulted: %+v", *r)
	}
}

func TestBidWinsAndDiscountSplit(cur realm, t *testing.T) {
	reset()
	id := setup(cur, 0, false)
	// carol offers to take 0.4 GNOT less; bob offers 0.2
	offer(cur, bob, id, M/5)
	offer(cur, carol, id, 2*M/5)
	mustPanic(t, "half", func() { offer(cur, carol, id, 2*M) })
	mustPanic(t, "not in this circle", func() { offer(cur, eve, id, 1) })
	a0, b0, c0 := balance(alice), balance(bob), balance(carol)
	for _, p := range []address{alice, bob, carol} {
		pay(cur, p, id)
	}
	// they each paid 1 GNOT (the test does not debit wallets), so compare gains only
	if got := balance(carol) - c0; got != 3*M-2*M/5 {
		t.Fatalf("carol should get the pot minus her discount, got %d", got)
	}
	if got := balance(alice) - a0; got != M/5 {
		t.Fatalf("alice should get half the discount (0.2), got %d", got)
	}
	if got := balance(bob) - b0; got != M/5 {
		t.Fatalf("bob should get half the discount (0.2), got %d", got)
	}
	if realmBal() != 0 {
		t.Fatalf("realm must be empty, holds %d", realmBal())
	}
	// offers reset; no offers: next in line is alice
	mustPanic(t, "already had your turn", func() { offer(cur, carol, id, 1) })
}

func TestDefaultOrderTiesAndNoDoublePayout(cur realm, t *testing.T) {
	reset()
	id := setup(cur, 0, false)
	// tie between bob and carol -> bob (earlier in line)
	offer(cur, bob, id, M/2)
	offer(cur, carol, id, M/2)
	b0 := balance(bob)
	for _, p := range []address{alice, bob, carol} {
		pay(cur, p, id)
	}
	if got := balance(bob) - b0; got != 3*M-M/2 {
		t.Fatalf("bob should win the tie, got %d", got)
	}
	// round 2, no offers: alice (first still waiting) takes it
	a0 := balance(alice)
	for _, p := range []address{alice, bob, carol} {
		pay(cur, p, id)
	}
	if got := balance(alice) - a0; got < 3*M {
		t.Fatalf("alice should get the default turn, got %d", got)
	}
	// a second payment by the same person in a new round is fine, but a duplicate is refused
	pay(cur, alice, id)
	mustPanic(t, "already paid", func() { pay(cur, alice, id) })
}

func TestCleanRecordOnly(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false)
	pay(cur, alice, id)
	pay(cur, carol, id)
	testing.SkipHeights(30)
	settle(cur, eve, id) // bob misses once
	// bob (missed once) tries to join a clean-only circle
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	cid := CreateCircle(cross(cur), "Clean", M, 3, M, 120, 120, true)
	mustPanic(t, "no missed payments", func() { joinBad(cur, bob, cid, M) })
	join(cur, carol, cid, M) // clean record
	join(cur, eve, cid, M)   // brand new
	if !circles[cid].IsFull() {
		t.Fatal("clean circle should be full")
	}
}

func TestNonMemberCannotPayOrBidAndOnlyUserCalls(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false)
	mustPanic(t, "not in this circle", func() { pay(cur, eve, id) })
	mustPanic(t, "circle not found", func() { pay(cur, alice, 9) })
	// coins must not be attached where none are needed
	mustPanic(t, "send nothing", func() {
		testing.SetRealm(testing.NewUserRealm(alice)); send(1)
		Offer(cross(cur), id, 0)
	})
	_ = id
}

func TestRenderAndBadges(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false)
	out := Render("")
	if !strings.Contains(out, "Friends") {
		t.Fatal("list should show circle")
	}
	page := Render(ufmt.Sprintf("%d", id))
	if !strings.Contains(page, "Member 1 (New saver)") || strings.Contains(page, "g1") {
		t.Fatalf("circle page must hide addresses and show badges:\n%s", page)
	}
	data := Render("data/0")
	for _, want := range []string{`"deposit":1000000`, `"period":120`, `"deadline":`, `"cleanOnly":false`, `"offer":0`, `"done":0`} {
		if !strings.Contains(data, want) {
			t.Fatalf("data missing %s: %s", want, data)
		}
	}
	if Render("data/9") != "null" {
		t.Fatal("unknown circle should be null")
	}
}

func TestBadgeNewSaverAfterOnlyOnTimePayments(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false)
	pay(cur, alice, id) // alice has paid on time once, but finished nothing
	page := Render(ufmt.Sprintf("%d", id))
	if !strings.Contains(page, "Member 1 (New saver)") || strings.Contains(page, "0 done") {
		t.Fatalf("a saver with nothing finished and nothing missed is a New saver:\n%s", page)
	}
}

// ---- joining by vote ----

func TestAllYesAdmitsAndHoldsDeposit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	id := CreateCircle(cross(cur), "Friends", M, 3, M, 120, 120, false)
	ask(cur, bob, id, M)
	if realmBal() != 2*M || circles[id].IsMember(bob.String()) {
		t.Fatal("deposit is held and bob is not in yet")
	}
	vote(cur, alice, id, bob, true) // creator alone is the only voter
	if !circles[id].IsMember(bob.String()) {
		t.Fatal("bob should be in")
	}
	ask(cur, carol, id, M)
	vote(cur, alice, id, carol, true)
	if circles[id].IsMember(carol.String()) {
		t.Fatal("carol also needs bob's yes")
	}
	vote(cur, bob, id, carol, true)
	if !circles[id].IsFull() || realmBal() != 3*M {
		t.Fatal("circle should start with 3 deposits held")
	}
	mustPanic(t, "no open request", func() { vote(cur, bob, id, carol, true) }) // already admitted: no double admit
	if len(circles[id].Members()) != 3 {
		t.Fatal("carol must be a member once")
	}
}

func TestOneNoRejectsAndRefunds(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false) // alice, bob, carol; but make a bigger circle
	_ = id
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	cid := CreateCircle(cross(cur), "Big", M, 4, M, 120, 120, false)
	join(cur, bob, cid, M)
	before := balance(eve)
	ask(cur, eve, cid, M)
	vote(cur, alice, cid, eve, true)
	vote(cur, bob, cid, eve, false)
	if circles[cid].IsMember(eve.String()) {
		t.Fatal("one no rejects")
	}
	if balance(eve)-before != M {
		t.Fatalf("eve's deposit should be back, got %d", balance(eve)-before)
	}
	mustPanic(t, "no open request", func() { vote(cur, alice, cid, eve, true) })
}

func TestTimeoutRefundsWithSweep(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	id := CreateCircle(cross(cur), "Friends", M, 3, M, 120, 120, false)
	ask(cur, bob, id, M)
	before := balance(bob)
	testing.SetRealm(testing.NewUserRealm(eve)); send(0)
	Sweep(cross(cur), id)
	if balance(bob) != before {
		t.Fatal("still open, nothing refunded yet")
	}
	testing.SkipHeights(30) // 150 seconds
	testing.SetRealm(testing.NewUserRealm(eve)); send(0)
	Sweep(cross(cur), id)
	if balance(bob)-before != M {
		t.Fatal("expired request must be refunded")
	}
	testing.SetRealm(testing.NewUserRealm(eve)); send(0)
	Sweep(cross(cur), id)
	if balance(bob)-before != M {
		t.Fatal("no double refund")
	}
	if realmBal() != M {
		t.Fatalf("realm keeps only alice's deposit, has %d", realmBal())
	}
}

func TestLateYesRefundsInsteadOfAdmitting(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	id := CreateCircle(cross(cur), "Friends", M, 3, M, 120, 120, false)
	ask(cur, bob, id, M)
	testing.SkipHeights(30)
	before := balance(bob)
	vote(cur, alice, id, bob, true)
	if circles[id].IsMember(bob.String()) || balance(bob)-before != M {
		t.Fatal("late yes must refund, not admit")
	}
}

func TestNoJoiningAfterStartAndCancel(cur realm, t *testing.T) {
	reset()
	id := setup(cur, M, false) // full: started
	mustPanic(t, "already started", func() { joinBad(cur, eve, id, M) })
	testing.SetRealm(testing.NewUserRealm(alice)); send(M)
	cid := CreateCircle(cross(cur), "Open", M, 3, M, 120, 120, false)
	ask(cur, eve, cid, M)
	before := balance(eve)
	testing.SetRealm(testing.NewUserRealm(eve)); send(0)
	CancelRequest(cross(cur), cid)
	if balance(eve)-before != M {
		t.Fatal("cancel refunds")
	}
}

func TestNextCircleCarriesMembers(cur realm, t *testing.T) {
	reset()
	// a finished circle of three
	testing.SetRealm(testing.NewUserRealm(alice)); send(0)
	id := setup(cur, 0, false)
	for r := 0; r < 3; r++ {
		for _, p := range []address{alice, bob, carol} {
			pay(cur, p, id)
		}
	}
	if !circles[id].Done() {
		t.Fatal("should be finished")
	}
	mustPanic(t, "not in this circle", func() { next(cur, eve, id, 4) })
	mustPanic(t, "at least as many", func() { next(cur, alice, id, 2) })
	nid := next(cur, alice, id, 4)
	// bob and carol confirm; no vote needed
	testing.SetRealm(testing.NewUserRealm(bob)); send(0)
	Join(cross(cur), nid)
	testing.SetRealm(testing.NewUserRealm(carol)); send(0)
	Join(cross(cur), nid)
	// a stranger cannot take the carry shortcut, but can ask: all 3 must agree
	mustPanic(t, "only members of the finished circle", func() { joinBad(cur, eve, nid, 0, true) })
	ask(cur, eve, nid, 0)
	vote(cur, alice, nid, eve, true)
	vote(cur, bob, nid, eve, true)
	if circles[nid].IsMember(eve.String()) {
		t.Fatal("carol has not said yes")
	}
	vote(cur, carol, nid, eve, true)
	if !circles[nid].IsFull() || len(circles[nid].Members()) != 4 {
		t.Fatal("the next circle has 4 members")
	}
	data := Render("data/" + itoa(nid))
	for _, want := range []string{`"from":` + itoa(id), `"voteWindow":120`, `"status":"admitted"`} {
		if !strings.Contains(data, want) {
			t.Fatalf("data missing %s: %s", want, data)
		}
	}
}

func next(cur realm, who address, id int, size int) int {
	testing.SetRealm(testing.NewUserRealm(who)); send(0)
	return NextCircle(cross(cur), id, "Friends 2", size)
}
