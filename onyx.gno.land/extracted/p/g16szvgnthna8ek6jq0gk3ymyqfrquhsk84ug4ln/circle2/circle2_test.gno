package circle2

import "testing"

const (
	A = "g1aaa"
	B = "g1bbb"
	C = "g1ccc"
	D = "g1ddd"
)

func mk(t *testing.T, size int, deposit int64) *Circle {
	c, err := New("T", 100, size, deposit, 120, false)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func join(t *testing.T, c *Circle, deposit int64, now int64, who ...string) {
	for _, w := range who {
		if err := c.Join(w, deposit, now); err != nil {
			t.Fatal(err)
		}
	}
}

func sum(r Result, to string) int64 {
	var n int64
	for _, t := range r.Transfers {
		if t.To == to {
			n += t.Amount
		}
	}
	return n
}

func has(r Result, addr, kind string) bool {
	for _, e := range r.Events {
		if e.Addr == addr && e.Kind == kind {
			return true
		}
	}
	return false
}

func wantErr(t *testing.T, got, want error) {
	t.Helper()
	if got != want {
		t.Fatalf("want %v, got %v", want, got)
	}
}

func TestNewChecks(t *testing.T) {
	_, e := New("x", 0, 3, 0, 60, false)
	wantErr(t, e, ErrBadAmount)
	_, e = New("x", 1, 1, 0, 60, false)
	wantErr(t, e, ErrBadSize)
	_, e = New("x", 1, 3, -1, 60, false)
	wantErr(t, e, ErrBadDeposit)
	_, e = New("x", 1, 3, 0, 5, false)
	wantErr(t, e, ErrBadPeriod)
}

func TestDepositTakenAndReturned(t *testing.T) {
	c := mk(t, 3, 100)
	wantErr(t, c.Join(A, 99, 0), ErrWrongDeposit)
	wantErr(t, c.Join(A, 0, 0), ErrWrongDeposit)
	join(t, c, 100, 0, A, B)
	if c.IsFull() || c.Deadline() != 0 {
		t.Fatal("deadline must start only when full")
	}
	join(t, c, 100, 1000, C)
	if c.Deadline() != 1120 {
		t.Fatalf("deadline %d", c.Deadline())
	}
	if c.DepositLeft(A) != 100 {
		t.Fatal("deposit should be held")
	}
	var last Result
	for round := 0; round < 3; round++ {
		now := int64(1000 + round*10)
		for _, m := range []string{A, B, C} {
			r, err := c.Pay(m, 100, now)
			if err != nil {
				t.Fatal(err)
			}
			last = r
		}
	}
	if !c.Done() {
		t.Fatal("should be finished")
	}
	for _, m := range []string{A, B, C} {
		if sum(last, m) < 100 {
			t.Fatal("deposit not returned to", m)
		}
		if !has(last, m, "finished") {
			t.Fatal("finished event missing")
		}
		if c.DepositLeft(m) != 0 {
			t.Fatal("deposit should be cleared")
		}
	}
	// last round: winner C gets pot 300 + deposit 100; A and B get deposit 100
	if sum(last, C) != 400 || sum(last, A) != 100 || sum(last, B) != 100 {
		t.Fatalf("unexpected last payouts %v", last.Transfers)
	}
}

func TestNormalOrderAndNoDoublePayout(t *testing.T) {
	c := mk(t, 3, 0)
	join(t, c, 0, 0, A, B, C)
	r, _ := c.Pay(A, 100, 1)
	if len(r.Transfers) != 0 {
		t.Fatal("no payout yet")
	}
	_, e := c.Pay(A, 100, 2)
	wantErr(t, e, ErrAlreadyPaid)
	c.Pay(B, 100, 3)
	r, _ = c.Pay(C, 100, 4)
	if r.Winner != A || sum(r, A) != 300 {
		t.Fatalf("A should get the pot, got %v", r)
	}
	if c.Round() != 1 || c.PaidCount() != 0 {
		t.Fatal("round should advance")
	}
	// settle right after payout must not pay again (deadline moved)
	_, e = c.Settle(5)
	wantErr(t, e, ErrTooEarly)
	// paying with nobody else paid pays nothing out
	r, _ = c.Pay(A, 100, 6)
	if len(r.Transfers) != 0 {
		t.Fatal("double payout")
	}
	if c.Turn() != B {
		t.Fatal("next in line should be B")
	}
}

func TestRefusals(t *testing.T) {
	c := mk(t, 2, 0)
	_, e := c.Pay(A, 100, 0)
	wantErr(t, e, ErrNotStarted)
	_, e = c.Settle(1000)
	wantErr(t, e, ErrNotStarted)
	join(t, c, 0, 0, A)
	wantErr(t, c.Join(A, 0, 0), ErrAlreadyMember)
	join(t, c, 0, 0, B)
	wantErr(t, c.Join(C, 0, 0), ErrFull)
	_, e = c.Pay(C, 100, 1)
	wantErr(t, e, ErrNotMember)
	_, e = c.Pay(A, 99, 1)
	wantErr(t, e, ErrWrongAmount)
	wantErr(t, c.Offer(C, 5), ErrNotMember)
	_, e = c.Settle(10) // before the deadline
	wantErr(t, e, ErrTooEarly)
}

func TestMissedCoveredByDeposit(t *testing.T) {
	c := mk(t, 3, 100)
	join(t, c, 100, 0, A, B, C)
	c.Pay(A, 100, 10)
	c.Pay(C, 100, 10)
	_, e := c.Settle(119)
	wantErr(t, e, ErrTooEarly)
	r, e := c.Settle(500) // a stranger could call this: no caller needed
	if e != nil {
		t.Fatal(e)
	}
	if r.Winner != A || sum(r, A) != 300 {
		t.Fatalf("pot should still pay A in full, got %v", r.Transfers)
	}
	if !has(r, B, "missed") || has(r, B, "defaulted") {
		t.Fatal("B should be missed, not defaulted")
	}
	if has(r, A, "missed") || has(r, C, "missed") {
		t.Fatal("payers must not be marked")
	}
	if c.DepositLeft(B) != 0 || c.Missed(B) != 1 || c.Defaulted(B) {
		t.Fatal("deposit used up for B")
	}
	if c.Deadline() != 620 {
		t.Fatal("next deadline starts from settle time")
	}
	_, e = c.Settle(501) // cannot settle the same round twice
	wantErr(t, e, ErrTooEarly)
}

func TestDefaultedNoDeposit(t *testing.T) {
	c := mk(t, 3, 0)
	join(t, c, 0, 0, A, B, C)
	c.Pay(A, 100, 10)
	r, e := c.Settle(500)
	if e != nil {
		t.Fatal(e)
	}
	// B and C missed with no deposit: pot is only A's share
	if r.Winner != A || sum(r, A) != 100 {
		t.Fatalf("smaller pot expected, got %v", r.Transfers)
	}
	if !has(r, B, "defaulted") || !has(r, C, "defaulted") || !has(r, B, "missed") {
		t.Fatal("B and C should be defaulted")
	}
	if !c.Defaulted(B) {
		t.Fatal("defaulted flag")
	}
}

func TestPartialDepositThenDefault(t *testing.T) {
	c := mk(t, 2, 40) // deposit smaller than a share
	join(t, c, 40, 0, A, B)
	c.Pay(A, 100, 1)
	r, _ := c.Settle(500)
	if sum(r, A) != 140 || !has(r, B, "defaulted") {
		t.Fatalf("partial cover expected, got %v", r.Transfers)
	}
}

func TestBidWinsAndDiscountSplit(t *testing.T) {
	c := mk(t, 4, 0)
	join(t, c, 0, 0, A, B, C, D)
	wantErr(t, c.Offer(A, 201), ErrBadOffer) // pot 400, max 200
	wantErr(t, c.Offer(A, -1), ErrBadOffer)
	if e := c.Offer(C, 30); e != nil {
		t.Fatal(e)
	}
	if e := c.Offer(D, 60); e != nil {
		t.Fatal(e)
	}
	if c.Turn() != D {
		t.Fatal("highest offer should lead")
	}
	c.Pay(A, 100, 1)
	c.Pay(B, 100, 1)
	c.Pay(C, 100, 1)
	r, _ := c.Pay(D, 100, 1)
	if r.Winner != D {
		t.Fatalf("D should win, got %s", r.Winner)
	}
	// pot 400, discount 60 split over 3 others = 20 each, D gets 340
	if sum(r, D) != 340 || sum(r, A) != 20 || sum(r, B) != 20 || sum(r, C) != 20 {
		t.Fatalf("bad split %v", r.Transfers)
	}
	if c.Earned(A) != 20 || c.Earned(D) != 0 {
		t.Fatal("earned not tracked")
	}
	if c.OfferOf(C) != 0 {
		t.Fatal("offers reset after a round")
	}
	wantErr(t, c.Offer(D, 10), ErrAlreadyTaken)
	// next round with no offers: join order among those not yet paid (A)
	if c.Turn() != A {
		t.Fatalf("A is next in line, got %s", c.Turn())
	}
}

func TestBidRemainderGoesToWinner(t *testing.T) {
	c := mk(t, 4, 0)
	join(t, c, 0, 0, A, B, C, D)
	c.Offer(B, 10) // 10 / 3 others = 3 each, remainder 1 stays with winner
	for _, m := range []string{A, B, C} {
		c.Pay(m, 100, 1)
	}
	r, _ := c.Pay(D, 100, 1)
	if r.Winner != B || sum(r, A) != 3 || sum(r, C) != 3 || sum(r, D) != 3 || sum(r, B) != 391 {
		t.Fatalf("bad remainder split %v", r.Transfers)
	}
}

func TestTieGoesToEarlierInLine(t *testing.T) {
	c := mk(t, 3, 0)
	join(t, c, 0, 0, A, B, C)
	c.Offer(C, 30)
	c.Offer(B, 30)
	if c.Turn() != B {
		t.Fatal("tie should go to the earlier member")
	}
	c.Offer(C, 31)
	if c.Turn() != C {
		t.Fatal("higher offer should win")
	}
	c.Offer(C, 0) // withdraw
	if c.Turn() != B {
		t.Fatal("after withdrawing, B leads again")
	}
}

func TestBidWithDefaultedPot(t *testing.T) {
	c := mk(t, 3, 0)
	join(t, c, 0, 0, A, B, C)
	c.Offer(C, 150) // pot would be 300 at most 150
	c.Pay(A, 100, 1)
	r, _ := c.Settle(500) // only 100 in the pot
	// discount capped to the pot: 100 / 2 others = 50 each, winner gets 0
	if r.Winner != C || sum(r, A) != 50 || sum(r, B) != 50 || sum(r, C) != 0 {
		t.Fatalf("capped discount expected, got %v", r.Transfers)
	}
}

func TestScoreEvents(t *testing.T) {
	c := mk(t, 2, 100)
	join(t, c, 100, 0, A, B)
	r, _ := c.Pay(A, 100, 50)
	if !has(r, A, "ontime") {
		t.Fatal("on-time event")
	}
	r, _ = c.Pay(B, 100, 121) // after the deadline (120), before anyone settles
	if !has(r, B, "late") || has(r, B, "ontime") {
		t.Fatal("late event")
	}
	// round 2: only A pays, B misses and is covered, circle ends
	c.Pay(A, 100, 130)
	r, _ = c.Settle(400)
	if !c.Done() || !has(r, B, "missed") || !has(r, A, "finished") || !has(r, B, "finished") {
		t.Fatalf("end events wrong %v", r.Events)
	}
	if sum(r, A) != 100 {
		t.Fatal("A deposit back") 
	}
}

func TestFinishedRefusals(t *testing.T) {
	c := mk(t, 2, 0)
	join(t, c, 0, 0, A, B)
	for i := 0; i < 2; i++ {
		c.Pay(A, 100, 1)
		c.Pay(B, 100, 1)
	}
	_, e := c.Pay(A, 100, 2)
	wantErr(t, e, ErrFinished)
	_, e = c.Settle(9999)
	wantErr(t, e, ErrFinished)
	wantErr(t, c.Offer(A, 1), ErrFinished)
}
