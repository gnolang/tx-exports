package ballot

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

const (
	saltA = "aaaaaaaaaaaaaaaa"
	saltB = "bbbbbbbbbbbbbbbb"
	saltC = "cccccccccccccccc"
	saltD = "dddddddddddddddd"
)

func sealFor(id int, who address, option, salt string) string {
	return sealwax.Commitment(RoundID(id), who, option, salt)
}

func TestFullPoll(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewPoll(cross(cur), "What should the bard play?", "Ballad; Jig ;Sea shanty", "", 10, 10)
	urequire.True(t, id > 0)
	uassert.True(t, strings.Contains(Render(""), "What should the bard play?"))
	uassert.True(t, strings.Contains(Render(itoa(id)), "Cast a sealed vote"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), id, sealFor(id, alice, "2", saltA))
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, sealFor(id, bob, "2", saltB))
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id, sealFor(id, carol, "1", saltC))
	// Carol changes her mind while sealing is open.
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id, sealFor(id, carol, "3", saltC))
	testing.SetRealm(testing.NewUserRealm(dave))
	Vote(cross(cur), id, sealFor(id, dave, "1", saltD))

	_, final := Tally(id)
	uassert.False(t, final)
	// No early reveal.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, sealwax.ErrNotRevealPhase.Error(), func() { Reveal(cross(cur), id, 2, saltA) })

	testing.SkipHeights(10)
	uassert.True(t, strings.Contains(Render(itoa(id)), "Open your vote"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, 2, saltA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, 2, saltB)
	// Carol's old opening no longer matches.
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, sealwax.ErrSealMismatch.Error(), func() { Reveal(cross(cur), id, 1, saltC) })
	testing.SetRealm(testing.NewUserRealm(carol))
	Reveal(cross(cur), id, 3, saltC)
	// Out of range option.
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsContains(t, cur, "option must be between", func() { Reveal(cross(cur), id, 4, saltD) })
	// Dave never reveals; let the reveal phase expire.
	testing.SkipHeights(10)

	counts, final := Tally(id)
	urequire.True(t, final)
	uassert.Equal(t, 0, counts[0])
	uassert.Equal(t, 2, counts[1])
	uassert.Equal(t, 1, counts[2])
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "Winner: Jig"), page)
	uassert.True(t, strings.Contains(page, "3 of 4 sealed votes were opened"), page)
	uassert.True(t, strings.Contains(page, "never opened"), page)
}

func TestEarlyCloseAndTie(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	id := NewPoll(cross(cur), "Tie?", "A;B", "", 5, 100)
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), id, sealFor(id, alice, "1", saltA))
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, sealFor(id, bob, "2", saltB))
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, 1, saltA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, 2, saltB)
	// Everybody opened: final without waiting 100 blocks.
	_, final := Tally(id)
	uassert.True(t, final)
	uassert.True(t, strings.Contains(Render(itoa(id)), "Tie between"))
}

func TestNoVotes(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewPoll(cross(cur), "Anyone?", "Yes;No", "", 2, 2)
	testing.SkipHeights(2)
	counts, final := Tally(id)
	uassert.True(t, final)
	uassert.Equal(t, 0, counts[0]+counts[1])
	uassert.True(t, strings.Contains(Render(itoa(id)), "No vote was opened"))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, sealwax.ErrNotCommitPhase.Error(), func() { Vote(cross(cur), id, sealFor(id, bob, "1", saltB)) })
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "question", func() { NewPoll(cross(cur), "  ", "A;B", "", 5, 5) })
	uassert.AbortsContains(t, cur, "options", func() { NewPoll(cross(cur), "Q", "A", "", 5, 5) })
	uassert.AbortsContains(t, cur, "options", func() { NewPoll(cross(cur), "Q", "1;2;3;4;5;6;7;8;9", "", 5, 5) })
	uassert.AbortsContains(t, cur, "duplicate", func() { NewPoll(cross(cur), "Q", "Yes;yes", "", 5, 5) })
	uassert.AbortsContains(t, cur, "each option", func() { NewPoll(cross(cur), "Q", "A;;B", "", 5, 5) })
	uassert.AbortsContains(t, cur, "phase lengths", func() { NewPoll(cross(cur), "Q", "A;B", "", 0, 5) })
	uassert.AbortsContains(t, cur, "phase lengths", func() { NewPoll(cross(cur), "Q", "A;B", "", 5, MaxWindow+1) })
	uassert.AbortsWithMessage(t, cur, "poll not found", func() { Vote(cross(cur), 9999, sealFor(1, alice, "1", saltA)) })
	uassert.AbortsWithMessage(t, cur, sealwax.ErrInvalidSeal.Error(), func() { Vote(cross(cur), 1, "nope") })
}

func TestRenderEscapesUserInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewPoll(cross(cur), "[click](javascript:alert(1)) <gno-form>", "a|b;**c**", "", 5, 5)
	page := Render(itoa(id))
	uassert.False(t, strings.Contains(page, "[click](javascript"), page)
	uassert.False(t, strings.Contains(page, "# <gno-form>"))
	home := Render("")
	uassert.True(t, strings.Contains(home, `\[click\]`), home)
}

func TestSealCalculatorPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewPoll(cross(cur), "Calc", "A;B", "", 5, 5)
	page := Render(itoa(id) + "/seal?addr=" + string(alice) + "&option=2&salt=" + saltA)
	uassert.True(t, strings.Contains(page, sealFor(id, alice, "2", saltA)), page)
	bad := Render(itoa(id) + "/seal?addr=" + string(alice) + "&option=2&salt=short")
	uassert.True(t, strings.Contains(bad, "The salt must be"), bad)
	uassert.True(t, strings.Contains(Render("nope"), "404"))
	uassert.True(t, strings.Contains(Render("424242"), "does not exist"))
}

func itoa(i int) string {
	s := ""
	if i == 0 {
		return "0"
	}
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	return s
}

func TestAllowlist(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewPoll(cross(cur), "Members only", "A;B", string(alice)+", "+string(bob), 5, 5)
	uassert.False(t, IsOpenPoll(id))
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, sealFor(id, bob, "1", saltB))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "not on this poll's voter list", func() { Vote(cross(cur), id, sealFor(id, carol, "1", saltC)) })
	uassert.True(t, strings.Contains(Render(itoa(id)), "2 eligible voters"))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid voter address", func() { NewPoll(cross(cur), "Q", "A;B", "g1notanaddress", 5, 5) })
	uassert.True(t, IsOpenPoll(NewPoll(cross(cur), "Q", "A;B", "  ", 5, 5)))
}

func TestRejectsStrayCoins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() { NewPoll(cross(cur), "Q", "A;B", "", 5, 5) })
	testing.SetOriginSend(nil)
}
