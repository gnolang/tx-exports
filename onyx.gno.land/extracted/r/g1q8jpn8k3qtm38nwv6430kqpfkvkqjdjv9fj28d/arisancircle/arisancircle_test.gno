package arisancircle

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Test actors: deterministic derived addresses, no real funds.
var (
	alice = chain.PackageAddress("gno.land/r/test/arisan/alice") // organizer
	bob   = chain.PackageAddress("gno.land/r/test/arisan/bob")
	carol = chain.PackageAddress("gno.land/r/test/arisan/carol")
	dave  = chain.PackageAddress("gno.land/r/test/arisan/dave")
	eve   = chain.PackageAddress("gno.land/r/test/arisan/eve") // outsider
)

func reset() {
	circles = nil
	nextID = 0
	testing.SetOriginSend(nil)
}

func realmAddr() address { return chain.PackageAddress(RealmPath) }

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// NOTE: testing.SetRealm/SetOriginSend must be staged in the same frame
// that makes the cross(cur) call, so every helper below stages the caller
// (and coins) and calls the entry point itself. pay simulates a real
// `maketx call -send`: it sets the origin envelope AND credits the realm,
// which is what the chain does with attached coins.
func stage(cur realm, addr address, send int64) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	if send > 0 {
		coins := chain.Coins{chain.NewCoin(Denom, send)}
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr(), coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func createAs(cur realm, addr address, name string, contribution int64, maxMembers int) int {
	stage(cur, addr, 0)
	id := CreateCircle(cross(cur), name, contribution, maxMembers)
	testing.SetOriginSend(nil)
	return id
}

func joinAs(cur realm, addr address, id int) {
	stage(cur, addr, 0)
	JoinCircle(cross(cur), id)
	testing.SetOriginSend(nil)
}

func startAs(cur realm, addr address, id int) {
	stage(cur, addr, 0)
	StartCircle(cross(cur), id)
	testing.SetOriginSend(nil)
}

func contributeAs(cur realm, addr address, id int, send int64) {
	stage(cur, addr, send)
	Contribute(cross(cur), id)
	testing.SetOriginSend(nil)
}

func drawAs(cur realm, addr address, id int) address {
	stage(cur, addr, 0)
	w := DrawWinner(cross(cur), id)
	testing.SetOriginSend(nil)
	return w
}

func cancelAs(cur realm, addr address, id int) {
	stage(cur, addr, 0)
	CancelCircle(cross(cur), id)
	testing.SetOriginSend(nil)
}

// assertPanics checks fn aborts. Panics inside a crossing call cannot be
// caught with defer/recover (interrealm semantics); revive() is the
// mechanism that captures a cross-realm abort.
func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	r := revive(fn)
	testing.SetOriginSend(nil)
	if r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

// setupActive builds a started 3-member circle, 1 GNOT/round, pot 3 GNOT.
func setupActive(cur realm) int {
	id := createAs(cur, alice, "Keluarga", 1000000, 5)
	joinAs(cur, bob, id)
	joinAs(cur, carol, id)
	startAs(cur, alice, id)
	return id
}

func payRound(cur realm, id int, contribution int64) {
	contributeAs(cur, alice, id, contribution)
	contributeAs(cur, bob, id, contribution)
	contributeAs(cur, carol, id, contribution)
}

func TestFullCircleLifecycle(cur realm, t *testing.T) {
	reset()
	id := setupActive(cur)
	if CircleStatus(id) != StatusActive || CircleRound(id) != 1 {
		t.Fatalf("want active round 1, got status %d round %d", CircleStatus(id), CircleRound(id))
	}
	if PotUgnot(id) != 3000000 {
		t.Fatalf("pot want 3000000 got %d", PotUgnot(id))
	}
	startBal := map[address]int64{alice: balance(alice), bob: balance(bob), carol: balance(carol)}
	seen := map[address]bool{}
	for round := 1; round <= 3; round++ {
		payRound(cur, id, 1000000)
		if PaidCount(id) != 3 {
			t.Fatalf("round %d: paid count want 3 got %d", round, PaidCount(id))
		}
		if RealmBalance() != 3000000 {
			t.Fatalf("round %d: realm should hold pot 3000000, holds %d", round, RealmBalance())
		}
		// Anyone can draw, even an outsider; outcome is seed-fixed.
		winner := drawAs(cur, eve, id)
		if seen[winner] {
			t.Fatalf("round %d: %s won twice", round, winner)
		}
		seen[winner] = true
		if WinnerOf(id, round) != winner || PayoutOf(id, round) != 3000000 {
			t.Fatalf("round %d: recorded winner/payout mismatch", round)
		}
		if balance(winner)-startBal[winner] != 3000000 {
			t.Fatalf("round %d: winner balance delta want 3000000 got %d",
				round, balance(winner)-startBal[winner])
		}
		startBal[winner] = balance(winner)
		if RealmBalance() != 0 {
			t.Fatalf("round %d: realm should be empty after payout, holds %d", round, RealmBalance())
		}
	}
	if CircleStatus(id) != StatusFinished {
		t.Fatalf("want finished, got %d", CircleStatus(id))
	}
	if len(seen) != 3 {
		t.Fatalf("every member must win exactly once, saw %d winners", len(seen))
	}
	// No further play on a finished circle.
	assertPanics(t, "contribute after finish", func() { contributeAs(cur, alice, id, 1000000) })
	assertPanics(t, "draw after finish", func() { drawAs(cur, alice, id) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	assertPanics(t, "empty name", func() { createAs(cur, alice, "  ", 1000000, 5) })
	assertPanics(t, "contribution too small", func() { createAs(cur, alice, "x", 999, 5) })
	assertPanics(t, "contribution too big", func() { createAs(cur, alice, "x", 1000000000001, 5) })
	assertPanics(t, "maxMembers too small", func() { createAs(cur, alice, "x", 1000000, 1) })
	assertPanics(t, "maxMembers too big", func() { createAs(cur, alice, "x", 1000000, 51) })
	id := createAs(cur, alice, "RT 05", 500000, 3)
	if id != 1 || CircleCount() != 1 || MemberCount(id) != 1 || !IsMember(id, alice) {
		t.Fatalf("creator should be first member of circle 1")
	}
	if CircleCreator(id) != alice || CircleContribution(id) != 500000 {
		t.Fatalf("creator/contribution mismatch")
	}
}

func TestJoinRules(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "Kantor", 1000000, 2)
	assertPanics(t, "double join", func() { joinAs(cur, alice, id) })
	joinAs(cur, bob, id)
	assertPanics(t, "join full circle", func() { joinAs(cur, carol, id) })
	assertPanics(t, "join missing circle", func() { joinAs(cur, carol, 99) })
	startAs(cur, alice, id)
	assertPanics(t, "join after start", func() { joinAs(cur, carol, id) })
}

func TestStartRules(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "Solo", 1000000, 5)
	assertPanics(t, "start with 1 member", func() { startAs(cur, alice, id) })
	joinAs(cur, bob, id)
	assertPanics(t, "start by non-organizer", func() { startAs(cur, bob, id) })
	startAs(cur, alice, id)
	assertPanics(t, "start twice", func() { startAs(cur, alice, id) })
}

func TestContributeRules(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "Arisan", 1000000, 5)
	joinAs(cur, bob, id)
	assertPanics(t, "contribute before start", func() { contributeAs(cur, alice, id, 1000000) })
	startAs(cur, alice, id)
	assertPanics(t, "outsider contributes", func() { contributeAs(cur, eve, id, 1000000) })
	assertPanics(t, "wrong amount (under)", func() { contributeAs(cur, alice, id, 999999) })
	assertPanics(t, "wrong amount (over)", func() { contributeAs(cur, alice, id, 1000001) })
	assertPanics(t, "no coins attached", func() { contributeAs(cur, alice, id, 0) })
	contributeAs(cur, alice, id, 1000000)
	if !HasPaid(id, alice) || HasPaid(id, bob) || PaidCount(id) != 1 {
		t.Fatalf("paid tracking wrong")
	}
	assertPanics(t, "double contribute", func() { contributeAs(cur, alice, id, 1000000) })
}

func TestDrawRules(cur realm, t *testing.T) {
	reset()
	id := setupActive(cur)
	assertPanics(t, "draw before anyone paid", func() { drawAs(cur, alice, id) })
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, bob, id, 1000000)
	assertPanics(t, "draw with 2/3 paid", func() { drawAs(cur, alice, id) })
	contributeAs(cur, carol, id, 1000000)
	w := drawAs(cur, bob, id)
	if !IsMember(id, w) {
		t.Fatalf("winner %s is not a member", w)
	}
	if CircleRound(id) != 2 || PaidCount(id) != 0 {
		t.Fatalf("should advance to round 2 with paid reset")
	}
}

func TestDeterministicDraw(cur realm, t *testing.T) {
	// Same setup twice (same name/members/contribution; height may differ
	// between tests but is equal within this test's two circles only if
	// started at same height — so instead verify the winner is a pure
	// function of stored state: recomputing drawWinner on the same
	// circle state yields the same winner, and the recorded order has
	// no repeats across a full run.)
	reset()
	id := setupActive(cur)
	c := getCircle(id)
	first := c.drawWinner()
	if first != c.drawWinner() {
		t.Fatalf("draw must be deterministic for fixed state")
	}
	payRound(cur, id, 1000000)
	if w := drawAs(cur, alice, id); w != first {
		t.Fatalf("drawn winner %s != precomputed %s", w, first)
	}
}

func TestCancelBeforeStart(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "Batal", 1000000, 5)
	joinAs(cur, bob, id)
	assertPanics(t, "cancel by non-organizer", func() { cancelAs(cur, bob, id) })
	cancelAs(cur, alice, id)
	if CircleStatus(id) != StatusCancelled {
		t.Fatalf("want cancelled")
	}
	assertPanics(t, "join cancelled", func() { joinAs(cur, carol, id) })
	assertPanics(t, "cancel twice", func() { cancelAs(cur, alice, id) })
}

func TestCancelActiveRefundsCurrentRound(cur realm, t *testing.T) {
	reset()
	id := setupActive(cur)
	// Round 1 completes normally.
	payRound(cur, id, 1000000)
	w1 := drawAs(cur, alice, id)
	// Round 2: alice and bob pay, carol defaults. Organizer cancels.
	contributeAs(cur, alice, id, 1000000)
	contributeAs(cur, bob, id, 1000000)
	a0, b0, c0 := balance(alice), balance(bob), balance(carol)
	cancelAs(cur, alice, id)
	if CircleStatus(id) != StatusCancelled {
		t.Fatalf("want cancelled")
	}
	if balance(alice)-a0 != 1000000 || balance(bob)-b0 != 1000000 {
		t.Fatalf("current-round payers must be refunded in full")
	}
	if balance(carol) != c0 {
		t.Fatalf("non-payer must not receive a refund")
	}
	if RealmBalance() != 0 {
		t.Fatalf("realm must be empty after refunds, holds %d", RealmBalance())
	}
	// Past payout stands.
	if WinnerOf(id, 1) != w1 || PayoutOf(id, 1) != 3000000 {
		t.Fatalf("round 1 record must stand after cancel")
	}
}

func TestCancelFullyPaidRoundRejected(cur realm, t *testing.T) {
	reset()
	id := setupActive(cur)
	payRound(cur, id, 1000000)
	assertPanics(t, "cancel fully paid round", func() { cancelAs(cur, alice, id) })
	// Drawing still works after the rejected cancel.
	drawAs(cur, alice, id)
}

func TestNonPayableRejectsCoins(cur realm, t *testing.T) {
	reset()
	// CreateCircle with coins attached must panic (nothing stranded).
	assertPanics(t, "create with coins", func() {
		stage(cur, alice, 1000000)
		CreateCircle(cross(cur), "X", 1000000, 5)
	})
	id := setupActive(cur)
	assertPanics(t, "draw with coins", func() {
		stage(cur, alice, 1000000)
		DrawWinner(cross(cur), id)
	})
}

func TestMultipleCirclesIndependent(cur realm, t *testing.T) {
	reset()
	id1 := setupActive(cur)
	id2 := createAs(cur, dave, "Tetangga", 2000000, 4)
	joinAs(cur, eve, id2)
	startAs(cur, dave, id2)
	if CircleCount() != 2 || MemberCount(id1) != 3 || MemberCount(id2) != 2 {
		t.Fatalf("circles must be independent")
	}
	// Finish circle 2 (2 members x 2 rounds, pot 4 GNOT).
	for r := 0; r < 2; r++ {
		contributeAs(cur, dave, id2, 2000000)
		contributeAs(cur, eve, id2, 2000000)
		drawAs(cur, dave, id2)
	}
	if CircleStatus(id2) != StatusFinished || CircleStatus(id1) != StatusActive {
		t.Fatalf("circle2 finished, circle1 still active expected")
	}
	if PayoutOf(id2, 1) != 4000000 {
		t.Fatalf("circle2 pot want 4000000 got %d", PayoutOf(id2, 1))
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	home := Render("")
	if !strings.Contains(home, "Arisan Circle") || !strings.Contains(home, "No circles yet") {
		t.Fatalf("empty home render wrong:\n%s", home)
	}
	id := setupActive(cur)
	payRound(cur, id, 1000000)
	w := drawAs(cur, alice, id)
	home = Render("")
	if !strings.Contains(home, "Keluarga") || !strings.Contains(home, "active") {
		t.Fatalf("home should list the circle:\n%s", home)
	}
	page := Render("circle/1")
	for _, want := range []string{"Keluarga", string(alice), string(bob), string(w), "3 GNOT", "Rounds"} {
		if !strings.Contains(page, want) {
			t.Fatalf("circle page missing %q:\n%s", want, page)
		}
	}
	if !strings.Contains(Render("circle/99"), "not found") {
		t.Fatalf("missing circle page should say not found")
	}
}

func TestFormatGnot(cur realm, t *testing.T) {
	cases := map[int64]string{0: "0", 1000000: "1", 1500000: "1.5", 1: "0.000001", 1234567: "1.234567"}
	for in, want := range cases {
		if got := formatGnot(in); got != want {
			t.Fatalf("formatGnot(%d) = %s, want %s", in, got, want)
		}
	}
}
