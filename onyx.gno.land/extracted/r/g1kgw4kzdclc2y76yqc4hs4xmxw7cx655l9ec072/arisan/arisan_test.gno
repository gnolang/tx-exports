// Tests for the arisan realm.
//
// These test the unexported logic helpers directly with explicit caller
// addresses, so no chain state is needed. The exported wrappers (thin:
// caller = origin caller, coins = origin send, height = block height) are
// verified end-to-end on gnodev/testnet at M0/M1 instead.
//
// NOTE (M0, 29 Nov 2026): address("g1...") conversions + `testing` import
// confirmed working under gno v1.8.0 — all 6 tests pass (`gno test .`).
package arisan

import (
	"testing"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1dvqd8qgvavqayxklzfdmccd2eps263p43pu2c6")
	carol = address("g1rsk9cwv034cw3s6csjeun2jqypj0ztpecqcm3v")
	dave  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf6")
)

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	f()
}

func TestCreateCircle(t *testing.T) {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3)
	if c.ID != "ARS-1" {
		t.Fatalf("expected ARS-1, got %s", c.ID)
	}
	if c.Status != "open" || c.Round != 0 {
		t.Fatalf("new circle should be open round 0, got %s round %d", c.Status, c.Round)
	}
	if len(c.Members) != 1 || c.Members[0] != alice {
		t.Fatalf("creator should be sole member")
	}
	if c.Contribution != 1000000 || c.MaxMembers != 3 {
		t.Fatalf("fields mismatch")
	}
}

func TestJoinAndActivate(t *testing.T) {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3)
	joinCircle(c, bob)
	if c.Status != "open" {
		t.Fatalf("2/3 members: should still be open")
	}
	joinCircle(c, carol)
	if c.Status != "active" || c.Round != 1 {
		t.Fatalf("full circle should be active round 1, got %s round %d", c.Status, c.Round)
	}
	mustPanic(t, "join full circle", func() { joinCircle(c, dave) })
	mustPanic(t, "re-join", func() { joinCircle(c, alice) })
}

func TestFullLifecycleThreeMembers(t *testing.T) {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3)
	joinCircle(c, bob)
	joinCircle(c, carol)

	// 3 rounds, one winner per round, every member wins exactly once.
	seen := map[address]bool{}
	for round := 1; round <= 3; round++ {
		if c.Round != round {
			t.Fatalf("round %d: current round is %d", round, c.Round)
		}
		for _, m := range c.Members {
			contribute(c, m, 1000000)
		}
		if !c.allPaid() {
			t.Fatalf("round %d: allPaid should be true", round)
		}
		w := settleRound(c, int64(1000+round))
		if seen[w] {
			t.Fatalf("round %d: %s won twice", round, string(w))
		}
		seen[w] = true
		if !c.hasWon(w) {
			t.Fatalf("round %d: winner not recorded", round)
		}
	}
	if len(seen) != 3 {
		t.Fatalf("expected 3 distinct winners, got %d", len(seen))
	}
	if c.Status != "complete" {
		t.Fatalf("after 3 rounds circle should be complete, got %s", c.Status)
	}
}

func TestContributeRejections(t *testing.T) {
	c := newCircle(alice, "Arisan RT 05", 1000000, 3)
	joinCircle(c, bob)
	joinCircle(c, carol)

	mustPanic(t, "non-member contribute", func() { contribute(c, dave, 1000000) })
	mustPanic(t, "wrong amount", func() { contribute(c, alice, 999999) })
	mustPanic(t, "zero amount", func() { contribute(c, alice, 0) })
	contribute(c, alice, 1000000)
	mustPanic(t, "double contribute", func() { contribute(c, alice, 1000000) })
	mustPanic(t, "settle too early", func() { settleRound(c, 1001) })
}

func TestWinnerDeterminism(t *testing.T) {
	c1 := newCircle(alice, "A", 1000000, 3)
	joinCircle(c1, bob)
	joinCircle(c1, carol)
	c2 := newCircle(alice, "A", 1000000, 3)
	joinCircle(c2, bob)
	joinCircle(c2, carol)
	// Same id/round/height -> same winner. (IDs differ across the two
	// circles in this test because nextID is global, so compare a circle
	// against itself instead: settle is deterministic per inputs.)
	w1 := pickWinner(c1, 5000, c1.eligibleWinners())
	w2 := pickWinner(c1, 5000, c1.eligibleWinners())
	if w1 != w2 {
		t.Fatalf("same inputs gave different winners")
	}
	// Winner is always an eligible member.
	found := false
	for _, m := range c1.eligibleWinners() {
		if m == w1 {
			found = true
		}
	}
	if !found {
		t.Fatalf("winner is not an eligible member")
	}
	_ = c2
}

func TestEligibleShrinks(t *testing.T) {
	c := newCircle(alice, "A", 1000000, 3)
	joinCircle(c, bob)
	joinCircle(c, carol)
	if len(c.eligibleWinners()) != 3 {
		t.Fatalf("expected 3 eligible, got %d", len(c.eligibleWinners()))
	}
	for _, m := range c.Members {
		contribute(c, m, 1000000)
	}
	settleRound(c, 777)
	if len(c.eligibleWinners()) != 2 {
		t.Fatalf("after 1 win expected 2 eligible, got %d", len(c.eligibleWinners()))
	}
}
