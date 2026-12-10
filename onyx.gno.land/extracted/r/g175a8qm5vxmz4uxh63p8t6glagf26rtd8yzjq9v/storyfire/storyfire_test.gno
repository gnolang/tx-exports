package storyfire

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

// Test addresses (valid bech32, harvested from the gno codebase's own
// example/test suites).
var (
	alice = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	bob   = address("g1r0mlnkc05z0fv49km99z60qnp95tengyqfdr02")
	carol = address("g17rgsdnfxzza0sdfsdma37sdwxagsz378833ca4")
)

func resetState() {
	patrons = map[string]*Patron{}
	patronSeq = nil
	chapters = []*Chapter{{Number: 1, LegendID: -1}}
	lineCount = 0
}

// aborts asserts that f aborts (a crossing panic) with a message
// containing substr. It uses the gno `revive` builtin — the same
// mechanism uassert.AbortsContains is built on — so this suite needs
// no external test dependencies.
func aborts(t *testing.T, substr string, f func()) {
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort containing %q, but the call succeeded", substr)
	}
	msg, _ := r.(string)
	if msg == "" {
		msg = "non-string abort"
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, msg)
	}
}

func eqInt(t *testing.T, want, got int, what string) {
	if want != got {
		t.Fatalf("%s = %d, want %d", what, got, want)
	}
}

func eqInt64(t *testing.T, want, got int64, what string) {
	if want != got {
		t.Fatalf("%s = %d, want %d", what, got, want)
	}
}

// NOTE on the harness (all three facts verified empirically against
// gno v1.8.1, and matching the atomicswap test suite's pattern):
//   - testing.SetRealm / SetOriginSend mutate the CURRENT frame's
//     context, so they only take effect when called directly in the
//     test function body, immediately before the realm call they set
//     up — never from a helper or closure.
//   - A realm function must be entered with cross(cur); the value
//     crossed determines cur.Previous() inside the call, and SetRealm
//     is what makes that previous realm the simulated user.
//   - Crossing panics are caught with revive(), not recover().

func TestJoinAndGuards(cur realm, t *testing.T) {
	resetState()

	// Writing before joining must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	aborts(t, "join the tavern first", func() {
		AddLine(cross(cur), "once upon a time")
	})

	// Empty and over-long names must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	aborts(t, "must not be empty", func() { Join(cross(cur), "   ") })
	aborts(t, "name too long", func() {
		Join(cross(cur), strings.Repeat("x", MaxNameLen+1))
	})

	Join(cross(cur), "Alice")
	eqInt(t, 1, PatronCount(), "PatronCount")

	// Double join must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	aborts(t, "already joined", func() { Join(cross(cur), "Alice Again") })
}

func TestAddLineRules(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Bob")

	// Wrong ink fee must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee-1)))
	aborts(t, "exactly the ink fee", func() {
		AddLine(cross(cur), "a first line")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	AddLine(cross(cur), "The fire was lit on the last night of autumn.")
	eqInt(t, 1, patronOf(alice).Lines, "alice Lines")

	// Same patron twice in a row must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	aborts(t, "no two lines in a row", func() {
		AddLine(cross(cur), "alice again")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	AddLine(cross(cur), "A stranger pushed open the tavern door.")
	eqInt(t, 2, len(curChapter().Lines), "chapter lines")
}

func TestTipAndToast(cur realm, t *testing.T) {
	resetState()
	pkgAddr := chain.PackageAddress("gno.land/r/demo/storyfire")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	AddLine(cross(cur), "Line one, by Alice.")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	AddLine(cross(cur), "Line two, by Bob.")

	// Fund the realm so banker payouts (tip forwarding) can settle:
	// in a real deployment these coins are the ones patrons sent in.
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(Denom, 1_000_000)))

	// Self-tip must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000)))
	aborts(t, "cannot tip your own line", func() { TipLine(cross(cur), 1) })

	// Bob tips Alice's line 1 with 5000: forwarded and accounted.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000)))
	TipLine(cross(cur), 1)
	eqInt64(t, 5_000, findLine(curChapter(), 1).Tips, "line 1 Tips")
	eqInt64(t, 5_000, patronOf(alice).TipsRecv, "alice TipsRecv")
	ro := banker.NewReadonlyBanker()
	eqInt64(t, 5_000, ro.GetCoin(alice, Denom), "alice balance (tip forwarded)")

	// Tipping a line that does not exist must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1_000)))
	aborts(t, "no such line", func() { TipLine(cross(cur), 999) })

	// Toasts fill the pot.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 7_000)))
	Toast(cross(cur))
	eqInt64(t, 7_000, CurrentPool(), "pool")
}

func TestChapterSettlement(cur realm, t *testing.T) {
	resetState()
	pkgAddr := chain.PackageAddress("gno.land/r/demo/storyfire")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Carol")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(Denom, 10_000_000)))

	// Toasts: pot = 7_000 + 3_000 = 10_000.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 7_000)))
	Toast(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 3_000)))
	Toast(cross(cur))

	// Write the chapter: 20 lines rotating alice, bob, carol.
	// (SetRealm/SetOriginSend stay in this function body — the loop
	// does not change frames, closures would.)
	authors := []address{alice, bob, carol}
	for i := 0; i < ChapterSize; i++ {
		testing.SetRealm(testing.NewUserRealm(authors[i%3]))
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
		AddLine(cross(cur), "Saga line number "+strings.Repeat(".", i%5+1))
		if i == 0 {
			// Bob tips Alice's opening line: 4_000.
			testing.SetRealm(testing.NewUserRealm(bob))
			testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 4_000)))
			TipLine(cross(cur), 1)
		}
		if i == 1 {
			// Alice tips Bob's line with more: 9_000 — Bob leads.
			testing.SetRealm(testing.NewUserRealm(alice))
			testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 9_000)))
			TipLine(cross(cur), 2)
		}
		if i == 2 {
			// Carol's line is tipped 9_000 too — a tie with line 2,
			// but line 2 reached the top first, so line 2 must win.
			testing.SetRealm(testing.NewUserRealm(alice))
			testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 9_000)))
			TipLine(cross(cur), 3)
		}
	}

	// Chapter 1 must be closed; chapter 2 open and empty.
	eqInt(t, 2, CurrentChapter(), "CurrentChapter")
	ch1 := chapters[0]
	if !ch1.Closed {
		t.Fatalf("chapter 1 not closed")
	}
	eqInt(t, 2, ch1.LegendID, "LegendID (earliest line at the top tip total)")
	eqInt64(t, 10_000, ch1.PotPaid, "PotPaid")
	eqInt(t, 1, patronOf(bob).Legends, "bob Legends")
	eqInt64(t, 10_000, patronOf(bob).PotsWon, "bob PotsWon")
	ro := banker.NewReadonlyBanker()
	// Bob's balance = 9_000 tip forwarded for line 2 + 10_000 pot.
	eqInt64(t, 19_000, ro.GetCoin(bob, Denom), "bob balance (forwarded tip + pot)")
	eqInt64(t, 0, CurrentPool(), "new chapter pool")
}

func TestPickLegendTieBreak(t *testing.T) {
	ch := &Chapter{Number: 1, LegendID: -1}
	ch.Lines = []*Line{
		{ID: 1, Tips: 100},
		{ID: 2, Tips: 250},
		{ID: 3, Tips: 250},
		{ID: 4, Tips: 0},
	}
	eqInt(t, 2, pickLegend(ch).ID, "pickLegend (earliest at top)")
}

func TestRender(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, InkFee)))
	AddLine(cross(cur), "The fire was lit.")

	home := Render("")
	for _, want := range []string{"Storyfire Tavern", "Chapter 1", "The fire was lit.", "Alice"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q:\n%s", want, home)
		}
	}
	if got := Render("chapter/1"); !strings.Contains(got, "The fire was lit.") {
		t.Fatalf("chapter render missing the line:\n%s", got)
	}
	if got := Render("chapter/99"); !strings.Contains(got, "No such chapter") {
		t.Fatalf("chapter/99 render = %q", got)
	}
	if got := Render("patron/" + string(alice)); !strings.Contains(got, "Alice") {
		t.Fatalf("patron render missing name:\n%s", got)
	}
}
