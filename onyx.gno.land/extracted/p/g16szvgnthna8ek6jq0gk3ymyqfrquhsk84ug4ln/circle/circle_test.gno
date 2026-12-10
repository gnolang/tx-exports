package circle

import "testing"

func newFull(t *testing.T) *Circle {
	c, err := New("Test", 100, 3)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	for _, a := range []string{"alice", "bob", "carol"} {
		if err := c.Join(a); err != nil {
			t.Fatalf("Join %s: %v", a, err)
		}
	}
	return c
}

func TestNewRejectsBadInput(t *testing.T) {
	if _, err := New("x", 0, 3); err != ErrBadAmount {
		t.Errorf("amount 0: got %v", err)
	}
	if _, err := New("x", 100, 1); err != ErrBadSize {
		t.Errorf("size 1: got %v", err)
	}
	if _, err := New("x", 100, 21); err != ErrBadSize {
		t.Errorf("size 21: got %v", err)
	}
}

func TestJoinRules(t *testing.T) {
	c, _ := New("x", 100, 2)
	c.Join("alice")
	if err := c.Join("alice"); err != ErrAlreadyMember {
		t.Errorf("double join: got %v", err)
	}
	c.Join("bob")
	if err := c.Join("carol"); err != ErrFull {
		t.Errorf("join full: got %v", err)
	}
}

func TestPayBeforeFull(t *testing.T) {
	c, _ := New("x", 100, 3)
	c.Join("alice")
	if _, _, err := c.Pay("alice", 100); err != ErrNotStarted {
		t.Errorf("got %v", err)
	}
}

func TestPayRejects(t *testing.T) {
	c := newFull(t)
	if _, _, err := c.Pay("mallory", 100); err != ErrNotMember {
		t.Errorf("non-member: got %v", err)
	}
	if _, _, err := c.Pay("alice", 50); err != ErrWrongAmount {
		t.Errorf("wrong amount: got %v", err)
	}
	c.Pay("alice", 100)
	if _, _, err := c.Pay("alice", 100); err != ErrAlreadyPaid {
		t.Errorf("double pay: got %v", err)
	}
}

func TestRoundPayout(t *testing.T) {
	c := newFull(t)
	if c.Turn() != "alice" {
		t.Fatalf("first turn: got %s", c.Turn())
	}
	c.Pay("alice", 100)
	w, _, _ := c.Pay("bob", 100)
	if w != "" || c.PaidCount() != 2 {
		t.Fatalf("payout too early")
	}
	w, pot, err := c.Pay("carol", 100)
	if err != nil || w != "alice" || pot != 300 {
		t.Fatalf("payout: w=%s pot=%d err=%v", w, pot, err)
	}
	if c.Round() != 1 || c.PaidCount() != 0 || c.HasPaid("alice") {
		t.Errorf("round did not reset")
	}
	if c.Turn() != "bob" {
		t.Errorf("next turn: got %s", c.Turn())
	}
}

func TestFullCycle(t *testing.T) {
	c := newFull(t)
	people := []string{"alice", "bob", "carol"}
	for r, want := range people {
		var w string
		for _, p := range people {
			w, _, _ = c.Pay(p, 100)
		}
		if w != want {
			t.Fatalf("round %d: winner %s, want %s", r, w, want)
		}
	}
	if !c.Done() || c.Turn() != "" {
		t.Errorf("circle should be done")
	}
	if _, _, err := c.Pay("alice", 100); err != ErrFinished {
		t.Errorf("pay after done: got %v", err)
	}
}

func TestMembersIsCopy(t *testing.T) {
	c := newFull(t)
	m := c.Members()
	m[0] = "mallory"
	if c.Members()[0] != "alice" {
		t.Errorf("members list was changed from outside")
	}
}
