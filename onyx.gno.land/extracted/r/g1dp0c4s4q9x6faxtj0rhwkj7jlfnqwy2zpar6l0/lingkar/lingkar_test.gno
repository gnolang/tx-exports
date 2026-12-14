package lingkar

import (
	"chain"
	"strings"
	"testing"
)

var (
	alice = chain.PackageAddress("gno.land/r/test/lingkar-alice")
	bob   = chain.PackageAddress("gno.land/r/test/lingkar-bob")
	citra = chain.PackageAddress("gno.land/r/test/lingkar-citra")
	dodi  = chain.PackageAddress("gno.land/r/test/lingkar-dodi")
)

const pkgPath = "gno.land/r/g1dp0c4s4q9x6faxtj0rhwkj7jlfnqwy2zpar6l0/lingkar"

func reset() {
	circles = nil
	reps = nil
	nextID = 1
	// Fund the realm so escrow payouts can move in the test harness.
	// (On chain, the -send coins themselves fund the escrow.)
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin(denom, 100000000000)))
}

// Helpers stage the caller and call in the same frame: testing.SetRealm
// overrides the frame that calls it, so staging must not be indirected.
func createAs(cur realm, from address, send int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denom, send)))
	return CreateCircle(cross(cur), "Warung Maju", 1000000, 3, 60)
}

func joinAs(cur realm, from address, id, send int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denom, send)))
	Join(cross(cur), id)
}

func callAs(cur realm, from address, fn func(cur realm)) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	fn(cur)
}

func contributeAs(cur realm, from address, id, send int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denom, send)))
	Contribute(cross(cur), id)
}

func replenishAs(cur realm, from address, id, send int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denom, send)))
	ReplenishBond(cross(cur), id)
}

func mustPanic(cur realm, t *testing.T, label string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected lingkar panic, got none", label)
	}
	if msg, ok := r.(string); !ok || !strings.Contains(msg, "lingkar:") {
		t.Fatalf("%s: expected lingkar panic, got %v", label, r)
	}
}

// startTrio creates a 3-member circle (alice, bob, citra), 1 GNOT rounds.
func startTrio(cur realm) int64 {
	id := createAs(cur, alice, 1000000)
	joinAs(cur, bob, id, 1000000)
	joinAs(cur, citra, id, 1000000)
	callAs(cur, alice, func(cur realm) { Start(cross(cur), id) })
	return id
}

func TestFullCycleHappyPath(cur realm, t *testing.T) {
	reset()
	id := startTrio(cur)
	c := mustCircle(id)
	if c.Status != statusActive || c.Round != 1 {
		t.Fatalf("expected active round 1, got %s round %d", c.Status, c.Round)
	}
	if got := EscrowOf(id); got != 3000000 {
		t.Fatalf("escrow after bonds = %d, want 3000000", got)
	}
	for round := int64(1); round <= 3; round++ {
		contributeAs(cur, alice, id, 1000000)
		contributeAs(cur, bob, id, 1000000)
		contributeAs(cur, citra, id, 1000000)
		if got := EscrowOf(id); got != 6000000 {
			t.Fatalf("round %d escrow = %d, want 6000000 (bonds+pot)", round, got)
		}
		callAs(cur, dodi, func(cur realm) { SettleRound(cross(cur), id) }) // anyone may settle
	}
	if c.Status != statusDone {
		t.Fatalf("expected done, got %s", c.Status)
	}
	for _, m := range c.Members {
		if !m.Received {
			t.Fatalf("member %s never received", m.Addr)
		}
		if m.Bond != 0 || m.HeldPot != 0 {
			t.Fatalf("member %s bond/held not returned: %d/%d", m.Addr, m.Bond, m.HeldPot)
		}
	}
	if got := EscrowOf(id); got != 0 {
		t.Fatalf("final escrow = %d, want 0", got)
	}
	if got := Reputation(alice); got != "1,3,0,0" {
		t.Fatalf("alice reputation = %s, want 1,3,0,0", got)
	}
}

func TestMissCoveredByBondAndHeldPot(cur realm, t *testing.T) {
	reset()
	id := startTrio(cur)
	c := mustCircle(id)

	// Round 1 (pot -> alice): bob misses. Deadline passes, settle.
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, citra, id, 1000000)
	testing.SkipHeights(13) // 65s > 60s round; wipes caller context
	callAs(cur, alice, func(cur realm) { SettleRound(cross(cur), id) })
	bobM := c.member(bob)
	if bobM.Bond != 0 || bobM.Late != 1 {
		t.Fatalf("bob bond=%d late=%d, want 0/1 (bond covered his share)", bobM.Bond, bobM.Late)
	}
	if !c.Members[0].Received {
		t.Fatalf("alice should have received the full pot")
	}

	// Round 2 (pot -> bob): everyone pays, but bob's bond is empty,
	// so his pot is held in escrow instead of paid out.
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, bob, id, 1000000)
	contributeAs(cur, citra, id, 1000000)
	callAs(cur, alice, func(cur realm) { SettleRound(cross(cur), id) })
	if bobM.HeldPot != 3000000 {
		t.Fatalf("bob held pot = %d, want 3000000", bobM.HeldPot)
	}

	// Replenishing the bond releases the held pot in the same call.
	replenishAs(cur, bob, id, 1000000)
	if bobM.Bond != 1000000 || bobM.HeldPot != 0 {
		t.Fatalf("after replenish bond=%d held=%d, want 1000000/0", bobM.Bond, bobM.HeldPot)
	}
	if got := Reputation(bob); got != "0,1,1,0" {
		t.Fatalf("bob reputation = %s, want 0,1,1,0", got)
	}
}

func TestDefaultWithEmptyBondReducesPot(cur realm, t *testing.T) {
	reset()
	id := startTrio(cur)
	c := mustCircle(id)
	// Round 1: bob misses (bond covers). Round 2: bob misses again with
	// an empty bond -> default, pot reduced by his share.
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, citra, id, 1000000)
	testing.SkipHeights(13)
	callAs(cur, alice, func(cur realm) { SettleRound(cross(cur), id) })
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, citra, id, 1000000)
	testing.SkipHeights(13)
	callAs(cur, alice, func(cur realm) { SettleRound(cross(cur), id) })
	bobM := c.member(bob)
	if bobM.HeldPot != 2000000 {
		t.Fatalf("bob held pot = %d, want 2000000 (reduced by default)", bobM.HeldPot)
	}
	if got := Reputation(bob); got != "0,0,2,1" {
		t.Fatalf("bob reputation = %s, want 0,0,2,1", got)
	}
}

func TestGuards(cur realm, t *testing.T) {
	reset()
	// Wrong bond amount on create.
	mustPanic(cur, t, "create wrong bond", func() { createAs(cur, alice, 999) })
	id := createAs(cur, alice, 1000000)
	// Double join, wrong join bond, start with too few members.
	mustPanic(cur, t, "double join", func() { joinAs(cur, alice, id, 1000000) })
	mustPanic(cur, t, "join wrong bond", func() { joinAs(cur, bob, id, 1) })
	mustPanic(cur, t, "start too few", func() {
		callAs(cur, alice, func(cur realm) { Start(cross(cur), id) })
	})
	joinAs(cur, bob, id, 1000000)
	joinAs(cur, citra, id, 1000000)
	mustPanic(cur, t, "join full circle", func() { joinAs(cur, dodi, id, 1000000) })
	mustPanic(cur, t, "non-creator start", func() {
		callAs(cur, bob, func(cur realm) { Start(cross(cur), id) })
	})
	callAs(cur, alice, func(cur realm) { Start(cross(cur), id) })
	// Non-member contribute, wrong amount, double contribute, early settle.
	mustPanic(cur, t, "non-member contribute", func() { contributeAs(cur, dodi, id, 1000000) })
	mustPanic(cur, t, "wrong contribution", func() { contributeAs(cur, alice, id, 5) })
	contributeAs(cur, alice, id, 1000000)
	mustPanic(cur, t, "double contribute", func() { contributeAs(cur, alice, id, 1000000) })
	mustPanic(cur, t, "settle too early", func() {
		callAs(cur, alice, func(cur realm) { SettleRound(cross(cur), id) })
	})
	mustPanic(cur, t, "leave after start", func() {
		callAs(cur, bob, func(cur realm) { Leave(cross(cur), id) })
	})
	mustPanic(cur, t, "cancel after start", func() {
		callAs(cur, alice, func(cur realm) { CancelCircle(cross(cur), id) })
	})
	mustPanic(cur, t, "unknown circle", func() { contributeAs(cur, alice, 999, 1000000) })
}

func TestLeaveAndCancelRefund(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, 1000000)
	joinAs(cur, bob, id, 1000000)
	callAs(cur, bob, func(cur realm) { Leave(cross(cur), id) })
	c := mustCircle(id)
	if len(c.Members) != 1 {
		t.Fatalf("members after leave = %d, want 1", len(c.Members))
	}
	if got := EscrowOf(id); got != 1000000 {
		t.Fatalf("escrow after leave = %d, want 1000000 (bob refunded)", got)
	}
	mustPanic(cur, t, "non-creator cancel", func() {
		callAs(cur, bob, func(cur realm) { CancelCircle(cross(cur), id) })
	})
	callAs(cur, alice, func(cur realm) { CancelCircle(cross(cur), id) })
	if c.Status != statusCanceled || EscrowOf(id) != 0 {
		t.Fatalf("after cancel status=%s escrow=%d, want cancelled/0", c.Status, EscrowOf(id))
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	id := startTrio(cur)
	home := Render("")
	if !strings.Contains(home, "Warung Maju") || !strings.Contains(home, "Lingkar") {
		t.Fatalf("home render missing circle:\n%s", home)
	}
	page := Render("1")
	if !strings.Contains(page, "Warung Maju") || !strings.Contains(page, "active") {
		t.Fatalf("circle render wrong:\n%s", page)
	}
	_ = id
	if got := CircleCount(); got != 1 {
		t.Fatalf("CircleCount = %d, want 1", got)
	}
}
