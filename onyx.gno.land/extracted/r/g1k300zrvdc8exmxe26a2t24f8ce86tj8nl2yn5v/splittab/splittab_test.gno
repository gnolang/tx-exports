package splittab

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

// Test addresses (valid bech32, generated for tests only).
var (
	organizer = address("g1wdcxc6t5w3skytt0wfnkzmnf0fjhygfpz3j54p")
	alice     = address("g1wdcxc6t5w3skyttpd35kxefpyysjzgfplaw2m7")
	bob       = address("g1wdcxc6t5w3skyttzda3zzgfpyysjzgfpx684nc")
	stranger  = address("g1wdcxc6t5w3skyttnw3exzmn8v4ezzgfpf0h6c3")
)

// Staging helpers: SetRealm must happen in the same frame that crosses.
func createAs(cur realm, from address, title string, total int64) int {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	return CreateTab(cross(cur), title, total, "test note")
}

func addShareAs(cur realm, from address, tabID int, who address, name string, due int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	AddShare(cross(cur), tabID, who, name, due)
}

func splitAs(cur realm, from address, tabID int, friends, names string) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	SplitEvenly(cross(cur), tabID, friends, names)
}

func sealAs(cur realm, from address, tabID int) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	SealTab(cross(cur), tabID)
}

func cancelAs(cur realm, from address, tabID int) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	CancelTab(cross(cur), tabID)
}

func payAs(cur realm, from address, tabID int, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	coins := chain.NewCoins(chain.NewCoin(Denom, amount))
	testing.SetOriginSend(coins)
	// A real -send credits the realm before Pay runs; mirror that so the
	// forward to the organizer has coins to move.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/dev/splittab"), coins)
	left := Pay(cross(cur), tabID)
	testing.SetOriginSend(nil)
	return left
}

func balanceOf(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, Denom)
}

// try* helpers stage the caller, cross, and recover in ONE frame:
// testing.SetRealm records its override per frame, so staging inside a
// closure passed elsewhere would not take.
func tryAddShare(cur realm, from address, tabID int, who address, due int64) (panicked bool) {
	defer func() { panicked = recover() != nil }()
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	AddShare(cur, tabID, who, "X", due)
	return false
}

func trySeal(cur realm, from address, tabID int) (panicked bool) {
	defer func() { panicked = recover() != nil }()
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	SealTab(cur, tabID)
	return false
}

func tryCancel(cur realm, from address, tabID int) (panicked bool) {
	defer func() { panicked = recover() != nil }()
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(nil)
	CancelTab(cur, tabID)
	return false
}

func tryPay(cur realm, from address, tabID int, amount int64) (panicked bool) {
	defer func() {
		panicked = recover() != nil
		testing.SetOriginSend(nil)
	}()
	testing.SetRealm(testing.NewUserRealm(from))
	coins := chain.NewCoins(chain.NewCoin(Denom, amount))
	testing.SetOriginSend(coins)
	testing.IssueCoins(chain.PackageAddress("gno.land/r/dev/splittab"), coins)
	Pay(cur, tabID)
	return false
}

func expectPanic(t *testing.T, what string, panicked bool) {
	t.Helper()
	if !panicked {
		t.Fatalf("expected panic: %s", what)
	}
}

func TestFullFlow(cur realm, t *testing.T) {
	id := createAs(cur, organizer, "Dinner in Pemalang", 3000000)
	addShareAs(cur, organizer, id, alice, "Alice", 1000000)
	addShareAs(cur, organizer, id, bob, "Bob", 1000000)
	sealAs(cur, organizer, id)

	if IsSettled(id) {
		t.Fatal("tab settled before any payment")
	}
	if Owed(id, alice) != 1000000 {
		t.Fatalf("alice owes %d, want 1000000", Owed(id, alice))
	}

	before := balanceOf(organizer)
	// Partial payment first.
	if left := payAs(cur, alice, id, 400000); left != 600000 {
		t.Fatalf("alice remaining %d, want 600000", left)
	}
	if left := payAs(cur, alice, id, 600000); left != 0 {
		t.Fatalf("alice remaining %d, want 0", left)
	}
	if left := payAs(cur, bob, id, 1000000); left != 0 {
		t.Fatalf("bob remaining %d, want 0", left)
	}
	if !IsSettled(id) {
		t.Fatal("tab not settled after full payment")
	}
	// Every ugnot reached the organizer; the realm kept nothing.
	if got := balanceOf(organizer) - before; got != 2000000 {
		t.Fatalf("organizer received %d, want 2000000", got)
	}
	if got := balanceOf(chain.PackageAddress("gno.land/r/dev/splittab")); got != 0 {
		t.Fatalf("realm holds %d, want 0", got)
	}
	page := Render("1")
	if !strings.Contains(page, "settled") || !strings.Contains(page, "Alice") {
		t.Fatalf("render missing settled state:\n%s", page)
	}
}

func TestSplitEvenlyRemainder(cur realm, t *testing.T) {
	// 1,000,001 ugnot split organizer + 2 friends: each friend owes
	// 333,333 and the organizer absorbs the 2 ugnot remainder.
	id := createAs(cur, organizer, "Taxi", 1000001)
	splitAs(cur, organizer, id,
		string(alice)+","+string(bob), "Alice,Bob")
	if Owed(id, alice) != 333333 || Owed(id, bob) != 333333 {
		t.Fatalf("uneven split: alice %d bob %d", Owed(id, alice), Owed(id, bob))
	}
	sealAs(cur, organizer, id)
	payAs(cur, alice, id, 333333)
	payAs(cur, bob, id, 333333)
	if !IsSettled(id) {
		t.Fatal("even split tab not settled")
	}
}

func TestGuards(cur realm, t *testing.T) {
	id := createAs(cur, organizer, "Guards", 1000000)

	expectPanic(t, "non-organizer adds share", tryAddShare(cur, alice, id, bob, 100))
	expectPanic(t, "organizer owes themselves", tryAddShare(cur, organizer, id, organizer, 100))
	expectPanic(t, "shares exceed total", tryAddShare(cur, organizer, id, alice, 1000001))
	addShareAs(cur, organizer, id, alice, "Alice", 500000)
	expectPanic(t, "duplicate share", tryAddShare(cur, organizer, id, alice, 1))
	expectPanic(t, "pay before seal", tryPay(cur, alice, id, 1))
	expectPanic(t, "non-organizer seals", trySeal(cur, alice, id))
	sealAs(cur, organizer, id)
	expectPanic(t, "add share after seal", tryAddShare(cur, organizer, id, bob, 1))
	expectPanic(t, "cancel after seal", tryCancel(cur, organizer, id))
	expectPanic(t, "stranger pays", tryPay(cur, stranger, id, 1))
	expectPanic(t, "overpay", tryPay(cur, alice, id, 500001))
	if Owed(id, alice) != 500000 {
		t.Fatalf("alice owes %d after failed pays, want 500000", Owed(id, alice))
	}
}

func TestCancelDraft(cur realm, t *testing.T) {
	id := createAs(cur, organizer, "Cancelled plan", 500000)
	addShareAs(cur, organizer, id, alice, "Alice", 250000)
	cancelAs(cur, organizer, id)
	if IsSettled(id) {
		t.Fatal("cancelled tab reports settled")
	}
	expectPanic(t, "pay cancelled tab", tryPay(cur, alice, id, 250000))
	if !strings.Contains(Render(""), "Cancelled plan") {
		t.Fatal("list render missing tab")
	}
}
