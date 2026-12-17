package tavern

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Test users (valid bech32 addresses; carol is the deployer address).
var (
	alice = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	carol = address("g1vpv3ax60fyk44wv92kexqg7wrfs8x4lu54v3rr")
)

const pkgPath = "gno.land/r/g1vpv3ax60fyk44wv92kexqg7wrfs8x4lu54v3rr/tavern"

func realmAddr() address { return chain.PackageAddress(pkgPath) }

// resetState gives each test a clean tavern.
func resetState() {
	patrons = make(map[address]*Patron)
	patronOrder = nil
	itemSales = make([]int, len(menu))
	ordersLog = nil
	guestbook = nil
	totalOrders = 0
	tipJar = 0
}

// NOTE on test style: the testing package's context setters
// (SetOriginCaller, SetOriginSend) act on the calling frame's
// context, so they only take effect when called directly in the test
// function body - calling them from a helper function silently does
// nothing for the test's subsequent realm calls. That is why every
// test below sets its caller and payment envelope inline, and why
// SetOriginCaller is always the last setter before a realm call (the
// testing package's GetContext does not carry CurrentRealm, so
// SetOriginSend would otherwise leave a zero realm behind; only
// SetOriginCaller restores it, to the user's realm).

// pay simulates a payment of amount ugnot from user for the next
// realm call: the coins are issued to the realm (as they would land
// there in a real transaction) and set as the origin-send envelope.
// It only builds the coin set; the context setters run inline in the
// tests (see NOTE above).
func pay(amount int64) chain.Coins {
	coins := chain.NewCoins(chain.NewCoin("ugnot", amount))
	if amount > 0 {
		testing.IssueCoins(realmAddr(), coins)
	}
	return coins
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// mustPanic asserts that fn aborts. Realm functions are invoked via
// cross(cur), so their panics cross a realm boundary and become
// aborts, which plain recover() cannot catch; gno's revive builtin
// can. All tavern validation panics fire before any state write, so
// aborted calls leave no partial state behind in these tests.
func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func TestCheckIn(cur realm, t *testing.T) {
	resetState()

	testing.SetOriginCaller(alice)
	msg := CheckIn(cross(cur), "Alice")
	if !strings.Contains(msg, "patron #1") {
		t.Fatalf("unexpected greeting: %q", msg)
	}
	if PatronCount() != 1 {
		t.Fatalf("expected 1 patron, got %d", PatronCount())
	}

	// Returning patron: rename counts as a new visit.
	msg = CheckIn(cross(cur), "Alice the Great")
	if !strings.Contains(msg, "visit #2") {
		t.Fatalf("unexpected welcome-back: %q", msg)
	}
	if PatronCount() != 1 {
		t.Fatalf("rename must not create a second patron, got %d", PatronCount())
	}
	if patrons[alice].Name != "Alice the Great" {
		t.Fatalf("name not updated: %q", patrons[alice].Name)
	}

	testing.SetOriginCaller(bob)
	CheckIn(cross(cur), "Bob")
	if PatronCount() != 2 {
		t.Fatalf("expected 2 patrons, got %d", PatronCount())
	}
}

func TestCheckInValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(alice)
	mustPanic(t, "name too short", func() { CheckIn(cross(cur), "Al") })
	mustPanic(t, "name too long", func() { CheckIn(cross(cur), "ABCDEFGHIJKLMNOPQRSTU") })
	mustPanic(t, "name with markdown", func() { CheckIn(cross(cur), "Al*ce") })
	mustPanic(t, "name with no letter or digit", func() { CheckIn(cross(cur), "___") })
	mustPanic(t, "blank name", func() { CheckIn(cross(cur), "   ") })
	if PatronCount() != 0 {
		t.Fatalf("invalid names must not register patrons, got %d", PatronCount())
	}
}

func TestOrder(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")

	// Order item 1 (Honey Mead) paying the exact effective price.
	price := effectivePrice(1)
	testing.SetOriginSend(pay(price))
	testing.SetOriginCaller(alice)
	msg := Order(cross(cur), 1)
	if !strings.Contains(msg, "Honey Mead") {
		t.Fatalf("unexpected order reply: %q", msg)
	}
	if TotalOrders() != 1 {
		t.Fatalf("expected 1 order, got %d", TotalOrders())
	}
	if patrons[alice].Orders != 1 || patrons[alice].Spent != price {
		t.Fatalf("patron accounting wrong: %+v", patrons[alice])
	}
	if itemSales[1] != 1 {
		t.Fatalf("item sales wrong: %d", itemSales[1])
	}
	if balanceOf(alice) != 0 {
		t.Fatalf("exact payment must not refund, alice has %d", balanceOf(alice))
	}
}

func TestOrderOverpayRefunds(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")

	price := effectivePrice(2) // Mushroom Stew
	over := int64(777)
	testing.SetOriginSend(pay(price + over))
	testing.SetOriginCaller(alice)
	Order(cross(cur), 2)
	if got := balanceOf(alice); got != over {
		t.Fatalf("expected refund of %d ugnot, alice balance is %d", over, got)
	}
	if patrons[alice].Spent != price {
		t.Fatalf("spent must be net of refund: %d", patrons[alice].Spent)
	}
}

func TestOrderValidation(cur realm, t *testing.T) {
	resetState()

	// Not checked in yet.
	testing.SetOriginSend(pay(10_000_000))
	testing.SetOriginCaller(alice)
	mustPanic(t, "order before check-in", func() { Order(cross(cur), 0) })

	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")

	// Underpayment.
	price := effectivePrice(0)
	testing.SetOriginSend(pay(price - 1))
	testing.SetOriginCaller(alice)
	mustPanic(t, "underpayment", func() { Order(cross(cur), 0) })

	// No payment at all.
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(alice)
	mustPanic(t, "order with no coins sent", func() { Order(cross(cur), 0) })

	// Bad item ids.
	testing.SetOriginSend(pay(10_000_000))
	testing.SetOriginCaller(alice)
	mustPanic(t, "negative item id", func() { Order(cross(cur), -1) })
	mustPanic(t, "item id out of range", func() { Order(cross(cur), len(menu)) })

	if TotalOrders() != 0 {
		t.Fatalf("failed orders must not be recorded, got %d", TotalOrders())
	}
}

func TestLeaveTip(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")

	testing.SetOriginSend(pay(500_000))
	testing.SetOriginCaller(alice)
	msg := LeaveTip(cross(cur))
	if !strings.Contains(msg, "500000") {
		t.Fatalf("unexpected tip reply: %q", msg)
	}
	testing.SetOriginSend(pay(250_000))
	testing.SetOriginCaller(alice)
	LeaveTip(cross(cur))
	if TipJarTotal() != 750_000 {
		t.Fatalf("tip jar should hold 750000, got %d", TipJarTotal())
	}
	if patrons[alice].Tipped != 750_000 {
		t.Fatalf("patron tips wrong: %d", patrons[alice].Tipped)
	}

	// A tip with no coins sent is rejected.
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(alice)
	mustPanic(t, "zero tip", func() { LeaveTip(cross(cur)) })

	// Tips require check-in.
	testing.SetOriginSend(pay(100_000))
	testing.SetOriginCaller(bob)
	mustPanic(t, "tip before check-in", func() { LeaveTip(cross(cur)) })
}

func TestGuestbook(cur realm, t *testing.T) {
	resetState()

	testing.SetOriginCaller(bob)
	mustPanic(t, "guestbook before check-in", func() {
		SignGuestbook(cross(cur), "hello?")
	})

	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")
	SignGuestbook(cross(cur), "Best ale this side of the blockchain!")
	if len(guestbook) != 1 {
		t.Fatalf("expected 1 guestbook entry, got %d", len(guestbook))
	}
	mustPanic(t, "empty message", func() { SignGuestbook(cross(cur), "   ") })
	mustPanic(t, "multi-line message", func() { SignGuestbook(cross(cur), "one\ntwo") })
	long := strings.Repeat("x", 141)
	mustPanic(t, "message too long", func() { SignGuestbook(cross(cur), long) })
}

func TestSpecialPrice(cur realm, t *testing.T) {
	// At any height exactly one item is the special, priced at 75%.
	special := specialIndex()
	if special < 0 || special >= len(menu) {
		t.Fatalf("special index out of range: %d", special)
	}
	want := menu[special].Price * 3 / 4
	if got := effectivePrice(special); got != want {
		t.Fatalf("special price: got %d, want %d", got, want)
	}
	for i := range menu {
		if i != special && effectivePrice(i) != menu[i].Price {
			t.Fatalf("non-special item %d must be full price", i)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(alice)
	CheckIn(cross(cur), "Alice")
	testing.SetOriginSend(pay(effectivePrice(0)))
	testing.SetOriginCaller(alice)
	Order(cross(cur), 0)
	testing.SetOriginSend(pay(100_000))
	testing.SetOriginCaller(alice)
	LeaveTip(cross(cur))
	testing.SetOriginCaller(alice)
	SignGuestbook(cross(cur), "Cozy place!")

	home := Render("")
	for _, want := range []string{"The Tavern", "Gnome Ale", "Alice", "Regulars", "Guestbook", "Cozy place!"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home page missing %q", want)
		}
	}
	if !strings.Contains(Render("menu"), "Roast Boar Platter") {
		t.Fatalf("menu page incomplete")
	}
	if !strings.Contains(Render("board"), "Alice") {
		t.Fatalf("board page missing patron")
	}
	if !strings.Contains(Render("guestbook"), "Cozy place!") {
		t.Fatalf("guestbook page missing entry")
	}
	card := Render("patron/" + alice.String())
	if !strings.Contains(card, "Alice") || !strings.Contains(card, "Orders: 1") {
		t.Fatalf("patron card wrong: %q", card)
	}
	if !strings.Contains(Render("patron/"+bob.String()), "Unknown patron") {
		t.Fatalf("unknown patron card wrong")
	}
	if !strings.Contains(Render("nonsense"), "No page called") {
		t.Fatalf("unknown path handling wrong")
	}
}

func TestFmtGNOT(t *testing.T) {
	cases := map[int64]string{
		0:         "0",
		200_000:   "0.2",
		750_000:   "0.75",
		1_000_000: "1",
		1_500_000: "1.5",
		3_250_000: "3.25",
		1_000_001: "1.000001",
	}
	for in, want := range cases {
		if got := fmtGNOT(in); got != want {
			t.Fatalf("fmtGNOT(%d) = %q, want %q", in, got, want)
		}
	}
}
