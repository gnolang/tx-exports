package circle3

import "testing"

const (
	A = "g1aaa"
	B = "g1bbb"
	C = "g1ccc"
	D = "g1ddd"
	E = "g1eee"
)

const dep = int64(100)

// a circle of `size` seats whose creator is A, 60 second vote window.
func mk(t *testing.T, size int) *Circle {
	c, err := New("T", 100, size, dep, 120, 60, false)
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Found(A, dep, 0); err != nil {
		t.Fatal(err)
	}
	return c
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func wantErr(t *testing.T, want error, err error) {
	t.Helper()
	if err != want {
		t.Fatalf("want %v, got %v", want, err)
	}
}

func vote(t *testing.T, c *Circle, voter, who string, yes bool, now int64) Result {
	t.Helper()
	r, err := c.Vote(voter, who, yes, now)
	must(t, err)
	return r
}

func refunded(r Result, to string) int64 {
	var n int64
	for _, x := range r.Transfers {
		if x.To == to {
			n += x.Amount
		}
	}
	return n
}

func status(c *Circle, who string) string {
	rs := c.Requests()
	for i := len(rs) - 1; i >= 0; i-- {
		if rs[i].Addr == who {
			return rs[i].Status
		}
	}
	return ""
}

func TestFirstJoinerAdmittedByCreatorAlone(t *testing.T) {
	c := mk(t, 3)
	must(t, c.Request(B, dep, 1))
	if status(c, B) != Pending || c.IsMember(B) {
		t.Fatal("B should wait for the vote")
	}
	vote(t, c, A, B, true, 2)
	if status(c, B) != Admitted || !c.IsMember(B) {
		t.Fatal("creator's yes alone admits the first joiner")
	}
}

func TestAllYesAdmits(t *testing.T) {
	c := mk(t, 4)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	must(t, c.Request(C, dep, 3))
	vote(t, c, A, C, true, 4)
	if c.IsMember(C) {
		t.Fatal("C needs B's yes too")
	}
	vote(t, c, B, C, true, 5)
	if !c.IsMember(C) || status(c, C) != Admitted {
		t.Fatal("C should be in once everyone said yes")
	}
}

func TestOneNoRejectsAndRefunds(t *testing.T) {
	c := mk(t, 4)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	must(t, c.Request(C, dep, 3))
	vote(t, c, A, C, true, 4)
	r := vote(t, c, B, C, false, 5)
	if status(c, C) != Rejected || c.IsMember(C) {
		t.Fatal("one no must reject")
	}
	if refunded(r, C) != dep {
		t.Fatal("deposit must come back")
	}
}

func TestTimeoutRejectsAndRefunds(t *testing.T) {
	c := mk(t, 3)
	must(t, c.Request(B, dep, 10))
	r := c.Sweep(10 + 60) // exactly at the deadline: still open
	if len(r.Transfers) != 0 || status(c, B) != Pending {
		t.Fatal("still open at the deadline")
	}
	r = c.Sweep(10 + 61)
	if refunded(r, B) != dep || status(c, B) != Expired {
		t.Fatal("expired request must be refunded")
	}
	if len(c.Sweep(500).Transfers) != 0 {
		t.Fatal("refund must not happen twice")
	}
}

func TestLateVoteRefundsInsteadOfAdmitting(t *testing.T) {
	c := mk(t, 3)
	must(t, c.Request(B, dep, 10))
	r := vote(t, c, A, B, true, 200)
	if c.IsMember(B) || refunded(r, B) != dep || status(c, B) != Expired {
		t.Fatal("a late yes must not admit")
	}
}

func TestNoJoiningAfterStart(t *testing.T) {
	c := mk(t, 2)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2) // now full: round 1 begins
	wantErr(t, ErrStarted, c.Request(C, dep, 3))
	wantErr(t, ErrStarted, c.JoinCarried(C, dep, 3))
}

func TestStartRefundsOtherWaitingRequests(t *testing.T) {
	c := mk(t, 2)
	must(t, c.Request(B, dep, 1))
	must(t, c.Request(C, dep, 1))
	r := vote(t, c, A, B, true, 2)
	if !c.IsFull() || status(c, C) != Closed || refunded(r, C) != dep {
		t.Fatal("C should be refunded when the circle fills")
	}
	if _, err := c.Vote(A, C, true, 3); err != ErrNoRequest {
		t.Fatal("closed request cannot be voted on")
	}
}

func TestCreatorHasNoExtraWeight(t *testing.T) {
	c := mk(t, 4)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	must(t, c.Request(C, dep, 3))
	vote(t, c, A, C, true, 4) // creator yes is not enough
	if c.IsMember(C) {
		t.Fatal("creator's yes must not admit alone once there are other members")
	}
	// creator's no rejects, just like anyone else's
	must(t, c.Request(D, dep, 5))
	vote(t, c, A, D, false, 6)
	if status(c, D) != Rejected {
		t.Fatal("creator no rejects")
	}
	// a member's no also rejects even if the creator said yes
	r := vote(t, c, B, C, false, 7)
	if status(c, C) != Rejected || refunded(r, C) != dep {
		t.Fatal("B's no must reject C")
	}
}

func TestNewMemberMustAlsoApproveLaterRequests(t *testing.T) {
	c := mk(t, 4)
	must(t, c.Request(B, dep, 1))
	must(t, c.Request(C, dep, 1))
	vote(t, c, A, B, true, 2)
	vote(t, c, A, C, true, 3)
	if c.IsMember(C) {
		t.Fatal("B joined meanwhile, so C needs B's yes")
	}
	vote(t, c, B, C, true, 4)
	if !c.IsMember(C) {
		t.Fatal("C should be in")
	}
}

func TestNoDoubleAdmitOrDoubleVote(t *testing.T) {
	c := mk(t, 4)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	if _, err := c.Vote(A, B, true, 3); err != ErrNoRequest {
		t.Fatal("already admitted: no request left")
	}
	wantErr(t, ErrAlreadyMember, c.Request(B, dep, 4))
	if len(c.Members()) != 2 {
		t.Fatal("B must be a member once")
	}
	must(t, c.Request(C, dep, 5))
	must(t, c.Request(D, dep, 5))
	vote(t, c, A, C, true, 6)
	if _, err := c.Vote(A, C, true, 7); err != ErrAlreadyVoted {
		t.Fatal("a member votes once")
	}
	wantErr(t, ErrAlreadyAsked, c.Request(C, dep, 8))
}

func TestRequestRules(t *testing.T) {
	c := mk(t, 3)
	wantErr(t, ErrWrongDeposit, c.Request(B, dep-1, 1))
	wantErr(t, ErrAlreadyMember, c.Request(A, dep, 1))
	must(t, c.Request(B, dep, 1))
	if _, err := c.Vote(E, B, true, 2); err != ErrNotMember {
		t.Fatal("only members vote")
	}
	if _, err := c.Vote(A, D, true, 2); err != ErrNoRequest {
		t.Fatal("no request from D")
	}
	r, err := c.Cancel(B)
	must(t, err)
	if refunded(r, B) != dep || status(c, B) != Cancelled {
		t.Fatal("cancel refunds")
	}
	must(t, c.Request(B, dep, 3)) // can ask again
	wantErr(t, ErrFounder(), c.Found(C, dep, 1))
}

// ErrFounder: the first member can only be set once.
func ErrFounder() error { return ErrHasMembers }

func TestVoteTimeLimits(t *testing.T) {
	if _, err := New("T", 100, 3, dep, 120, 5, false); err != ErrBadVoteTime {
		t.Fatal("too short")
	}
	if _, err := New("T", 100, 3, dep, 120, 31*24*3600, false); err != ErrBadVoteTime {
		t.Fatal("too long")
	}
}

// play a circle of A, B to the end.
func finish(t *testing.T, c *Circle) {
	now := int64(10)
	for r := 0; r < 2; r++ {
		for _, m := range c.Members() {
			_, err := c.Pay(m, 100, now)
			must(t, err)
		}
		now += 5
	}
	if !c.Done() {
		t.Fatal("should be done")
	}
}

func TestNextCircleCarriesMembers(t *testing.T) {
	c := mk(t, 2)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	finish(t, c)
	if _, err := NewNext(c, D, "T2", 3, 100); err != ErrNotMember {
		t.Fatal("outsiders cannot start the next circle")
	}
	if _, err := NewNext(c, A, "T2", 1, 100); err != ErrBadNextSize {
		t.Fatal("the next circle cannot shrink")
	}
	n, err := NewNext(c, A, "T2", 3, 100)
	must(t, err)
	must(t, n.Found(A, dep, 100))
	// a seat is held for B, so a newcomer can ask for the third seat only
	must(t, n.Request(C, dep, 101))
	vote(t, n, A, C, true, 102)
	if !n.IsMember(C) {
		t.Fatal("C admitted by A alone (only member)")
	}
	// the seat is now taken by C; B is held a seat? A, C members + B reserved = 3
	wantErr(t, ErrNoSeat, n.Request(D, dep, 103))
	wantErr(t, ErrNotCarried, n.JoinCarried(D, dep, 103))
	wantErr(t, ErrNotCarried, n.Request(B, dep, 103)) // B rejoins directly
	must(t, n.JoinCarried(B, dep, 104))
	if !n.IsFull() || n.Size() != 3 {
		t.Fatal("A, B and C make the next circle")
	}
	if c2 := n.Members(); c2[0] != A || c2[1] != C || c2[2] != B {
		t.Fatalf("unexpected members %v", c2)
	}
}

func TestNextCircleNeedsFinishedCircle(t *testing.T) {
	c := mk(t, 3)
	if _, err := NewNext(c, A, "T2", 3, 1); err != ErrNotFinished {
		t.Fatal("must be finished")
	}
}

func TestHeldSeatsReleaseAfterWindow(t *testing.T) {
	c := mk(t, 2)
	must(t, c.Request(B, dep, 1))
	vote(t, c, A, B, true, 2)
	finish(t, c)
	n, err := NewNext(c, A, "T2", 2, 100)
	must(t, err)
	must(t, n.Found(A, dep, 100))
	wantErr(t, ErrNoSeat, n.Request(D, dep, 120)) // seat held for B
	must(t, n.Request(D, dep, 100+60))            // window over: seat free
}
