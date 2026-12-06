package coppermug

import (
	"strings"
	"testing"
)

var (
	alice = address("g1ej0qca5ptsw9kfr64ey8jvfy9eacga6mpj2z0y")
	bob   = address("g1kjsl2ungmc95mgluq96w8dqlep8d4n8cxdfthk")
)

func resetState() {
	patrons = map[string]*Patron{}
	names = map[string]string{}
	logEntries = nil
	logSeq = 0
	totalRounds = 0
	totalPatrons = 0
	housePurse = 0
	biggestPot = 0
	biggestName = ""
}

func mustPanic(t *testing.T, fn func()) {
	t.Helper()
	// revive catches both local panics and aborts raised when a call crosses
	// into another realm, which is how the exported tavern functions fail.
	if r := revive(fn); r == nil {
		t.Fatal("expected an abort, got none")
	}
}

func TestEnterTavern(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))

	msg := EnterTavern(cross(cur), "Alice")
	if !strings.Contains(msg, "Welcome, Alice") {
		t.Fatalf("unexpected welcome: %q", msg)
	}
	p := patrons[alice.String()]
	if p == nil {
		t.Fatal("patron was not created")
	}
	if p.Purse != WelcomePurse {
		t.Fatalf("purse = %d, want %d", p.Purse, WelcomePurse)
	}
	if p.Joined != 100 {
		t.Fatalf("joined = %d, want 100", p.Joined)
	}

	// Entering again must not mint a second welcome purse.
	EnterTavern(cross(cur), "Alice")
	if totalPatrons != 1 {
		t.Fatalf("totalPatrons = %d, want 1", totalPatrons)
	}
	if p.Purse != WelcomePurse {
		t.Fatalf("purse after re-entry = %d, want %d", p.Purse, WelcomePurse)
	}

	// A second wallet cannot take the same name.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, func() {
		EnterTavern(cross(cur), "alice")
	})
}

func TestNameRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	mustPanic(t, func() { EnterTavern(cross(cur), "   ") })
	mustPanic(t, func() { EnterTavern(cross(cur), "Bad|Name") })
	mustPanic(t, func() { EnterTavern(cross(cur), "Bad*Name") })
	mustPanic(t, func() { EnterTavern(cross(cur), "ThisNameIsWayTooLongForTheMug") })

	// CJK names are welcome.
	msg := EnterTavern(cross(cur), "阿铜")
	if !strings.Contains(msg, "阿铜") {
		t.Fatalf("unexpected welcome: %q", msg)
	}
}

func TestBuyAle(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")

	BuyAle(cross(cur))
	p := patrons[alice.String()]
	if p.Purse != WelcomePurse-AlePrice {
		t.Fatalf("purse = %d, want %d", p.Purse, WelcomePurse-AlePrice)
	}
	if p.Merriness != 1 || p.Drinks != 1 {
		t.Fatalf("merriness/drinks = %d/%d, want 1/1", p.Merriness, p.Drinks)
	}

	BuyAle(cross(cur))
	BuyAle(cross(cur))
	if p.Merriness != MaxMerriness {
		t.Fatalf("merriness = %d, want %d", p.Merriness, MaxMerriness)
	}
	mustPanic(t, func() { BuyAle(cross(cur)) })
}

func TestWorkShift(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")

	before := patrons[alice.String()].Purse
	WorkShift(cross(cur))
	after := patrons[alice.String()].Purse
	pay := after - before
	if pay < ShiftBase || pay >= ShiftBase+ShiftVariance {
		t.Fatalf("shift pay = %d, out of range", pay)
	}

	testing.SetHeight(105)
	mustPanic(t, func() { WorkShift(cross(cur)) })

	testing.SetHeight(110)
	WorkShift(cross(cur))
}

func TestPlayBones(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")
	p := patrons[alice.String()]

	p.Merriness = 1
	before := p.Purse
	msg := PlayBones(cross(cur), 50)
	if p.Rounds != 1 || totalRounds != 1 {
		t.Fatalf("rounds = %d/%d, want 1/1", p.Rounds, totalRounds)
	}
	if p.Merriness != 0 {
		t.Fatalf("merriness = %d, want 0 after a merry roll", p.Merriness)
	}
	delta := p.Purse - before
	if delta != 50 && delta != 0 && delta != -50 {
		t.Fatalf("purse delta = %d, want -50, 0 or +50", delta)
	}
	if !strings.Contains(msg, "You roll") || !strings.Contains(msg, "the house rolls") {
		t.Fatalf("unexpected roll message: %q", msg)
	}

	// Wager bounds.
	mustPanic(t, func() { PlayBones(cross(cur), MinWager-1) })
	mustPanic(t, func() { PlayBones(cross(cur), MaxWager+1) })
	// Cannot wager more than the purse.
	p.Purse = 10
	mustPanic(t, func() { PlayBones(cross(cur), 50) })
}

func TestGiftAle(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	EnterTavern(cross(cur), "Bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	msg := GiftAle(cross(cur), "bob")
	if !strings.Contains(msg, "Bob") {
		t.Fatalf("unexpected gift message: %q", msg)
	}
	if patrons[alice.String()].Purse != WelcomePurse-GiftPrice {
		t.Fatalf("alice purse = %d, want %d", patrons[alice.String()].Purse, WelcomePurse-GiftPrice)
	}
	if patrons[bob.String()].Merriness != 1 {
		t.Fatalf("bob merriness = %d, want 1", patrons[bob.String()].Merriness)
	}
	if patrons[alice.String()].Gifts != 1 {
		t.Fatalf("alice gifts = %d, want 1", patrons[alice.String()].Gifts)
	}

	mustPanic(t, func() { GiftAle(cross(cur), "Nobody") })
	mustPanic(t, func() { GiftAle(cross(cur), "Alice") })
}

func TestCharity(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")
	p := patrons[alice.String()]
	p.Purse = 5

	ClaimCharity(cross(cur))
	if p.Purse != 5+CharityAmount {
		t.Fatalf("purse = %d, want %d", p.Purse, 5+CharityAmount)
	}
	mustPanic(t, func() { ClaimCharity(cross(cur)) })

	testing.SetHeight(100 + CharityCooldown)
	p.Purse = 0
	ClaimCharity(cross(cur))
	if p.Purse != CharityAmount {
		t.Fatalf("purse = %d, want %d", p.Purse, CharityAmount)
	}

	p.Purse = 50
	mustPanic(t, func() { ClaimCharity(cross(cur)) })
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(700)
	testing.SetRealm(testing.NewUserRealm(alice))
	EnterTavern(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	EnterTavern(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayBones(cross(cur), 20)
	BuyAle(cross(cur))

	home := Render("")
	for _, want := range []string{"The Copper Mug", "Tonight at the Mug", "EnterTavern", "Alice", "Bob"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q:\n%s", want, home)
		}
	}

	patron := Render("patron/" + alice.String())
	for _, want := range []string{"Alice", "The ledger", "Purse"} {
		if !strings.Contains(patron, want) {
			t.Fatalf("patron render missing %q:\n%s", want, patron)
		}
	}

	for _, page := range []string{"rules", "hall", "log"} {
		if out := Render(page); out == "" {
			t.Fatalf("%s render is empty", page)
		}
	}
	if out := Render("patron/nobody"); !strings.Contains(out, "Empty stool") {
		t.Fatalf("missing-patron render: %q", out)
	}
	if out := Render("nonsense"); !strings.Contains(out, "Lost in the cellar") {
		t.Fatalf("404 render: %q", out)
	}
}

func TestComma(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0"},
		{7, "7"},
		{100, "100"},
		{1000, "1,000"},
		{1234567, "1,234,567"},
		{-2500, "-2,500"},
	}
	for _, c := range cases {
		if got := comma(c.in); got != c.want {
			t.Fatalf("comma(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}
