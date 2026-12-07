package tavernboard

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func TestSignCheerFlow(cur realm, t *testing.T) {
	// Alice signs the board: entry #1, +1 reputation.
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "First round is on me!")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, EntryCount())
	uassert.Equal(t, "First round is on me!", EntryText(1))
	uassert.Equal(t, 0, CheersOf(1))
	uassert.Equal(t, signPoints, Reputation(alice))

	// Bob signs too: entry #2.
	testing.SetRealm(testing.NewUserRealm(bob))
	id = Sign(cross(cur), "Best tavern on this chain.")
	uassert.Equal(t, 2, id)
	uassert.Equal(t, 2, EntryCount())

	// Bob cheers Alice's entry: Alice gains cheerPoints.
	n := Cheer(cross(cur), 1)
	uassert.Equal(t, 1, n)
	uassert.Equal(t, 1, CheersOf(1))
	uassert.Equal(t, signPoints+cheerPoints, Reputation(alice))
	uassert.Equal(t, signPoints, Reputation(bob))

	// Carol cheers Alice's entry as well.
	testing.SetRealm(testing.NewUserRealm(carol))
	n = Cheer(cross(cur), 1)
	uassert.Equal(t, 2, n)
	uassert.Equal(t, signPoints+2*cheerPoints, Reputation(alice))

	// Unknown entries read as absent.
	uassert.Equal(t, -1, CheersOf(999))
	uassert.Equal(t, "", EntryText(999))
	uassert.Equal(t, 0, Reputation(carol))
}

func TestSignEmptyPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := EntryCount()
	uassert.AbortsContains(t, cur,
		"tavernboard: message cannot be empty",
		func() { Sign(cross(cur), "   ") })
	uassert.Equal(t, before, EntryCount())
}

func TestSignTooLongPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := EntryCount()
	uassert.AbortsContains(t, cur,
		"tavernboard: message too long (max 280 characters)",
		func() { Sign(cross(cur), strings.Repeat("x", maxTextLen+1)) })
	uassert.Equal(t, before, EntryCount())
}

func TestCheerOwnPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "No self-cheering allowed.")
	uassert.AbortsContains(t, cur,
		"tavernboard: you cannot cheer your own entry",
		func() { Cheer(cross(cur), id) })
	uassert.Equal(t, 0, CheersOf(id))
}

func TestCheerMissingPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur,
		"tavernboard: entry not found",
		func() { Cheer(cross(cur), 424242) })
}

func TestCheerTwicePanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "Cheer me once, shame on you.")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 1, Cheer(cross(cur), id))
	uassert.AbortsContains(t, cur,
		"tavernboard: you already cheered this entry",
		func() { Cheer(cross(cur), id) })
	uassert.Equal(t, 1, CheersOf(id))
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "Render me, the latest signature.")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Board"))
	uassert.True(t, strings.Contains(home, "Render me, the latest signature."))
	uassert.True(t, strings.Contains(home, "leaderboard"))

	one := Render("e/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(one, "Render me, the latest signature."))

	uassert.Equal(t, "No such entry.", Render("e/999999"))
	uassert.True(t, strings.Contains(Render("about"), "guestbook"))
}
