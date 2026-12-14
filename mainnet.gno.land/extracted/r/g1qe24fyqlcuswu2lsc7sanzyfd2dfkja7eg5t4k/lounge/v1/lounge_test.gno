package lounge

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

func reset() {
	guests, tables, newest, taken, atBar, full = avl.NewTree(), avl.NewTree(), nil, map[string]int{}, 0, 0
}

// seat sits a made-up guest, past Enter's check of the yearbook.
func seat(name, persona string) *guest {
	who := testutils.TestAddress(name)
	g := &guest{addr: who, line: name}
	guests.Set(who.String(), g)
	g.sit(persona)
	return g
}

func TestStrangersStayOut(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	uassert.AbortsContains(t, cur, "sign the yearbook first", func() { Enter(cross(cur), "hi") })
	uassert.Equal(t, 0, guests.Size())
}

func TestDemoSignersStandAtTheBar(cur realm, t *testing.T) {
	reset()
	who := testutils.TestAddress("visitor")
	testing.SetRealm(testing.NewUserRealm(who))
	wrapped.SignDemo(cross(cur), "gm")
	Enter(cross(cur), "one beer")
	Enter(cross(cur), "two beers | [x](https://evil)")
	uassert.Equal(t, 1, guests.Size())
	uassert.Equal(t, 1, atBar)
	uassert.Equal(t, 0, TableOf(who))
	page := Render("")
	uassert.True(t, strings.Contains(page, "two beers"))
	uassert.False(t, strings.Contains(page, "[x]("), "lines are plain text")
}

func TestEnterChecks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("loud")))
	wrapped.SignDemo(cross(cur), "")
	uassert.AbortsContains(t, cur, "140 characters", func() { Enter(cross(cur), strings.Repeat("가", 141)) })

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	uassert.AbortsContains(t, cur, "takes no coins", func() { Enter(cross(cur), "a tip") })
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/bot"))
	uassert.AbortsContains(t, cur, "for people", func() { Enter(cross(cur), "beep") })
}

func TestATableFillsWithNinePersonas(t *testing.T) {
	reset()
	ids := card.Personas()
	// a second guest with a seated persona opens the next table
	uassert.Equal(t, 1, seat("a0", ids[0]).table)
	uassert.Equal(t, 2, seat("b0", ids[0]).table)
	for i, id := range ids[1:] {
		uassert.False(t, IsFull(1))
		uassert.Equal(t, 1, seat("a"+strconv.Itoa(i+1), id).table)
	}
	uassert.True(t, IsFull(1))
	uassert.False(t, IsFull(2))
	uassert.False(t, IsFull(3))
	uassert.Equal(t, 1, FullTables())
	uassert.Equal(t, 1, TableOf(testutils.TestAddress("a8")))
	uassert.Equal(t, 2, TableOf(testutils.TestAddress("b0")))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Table 2 · 1 of 9"), "the front page has the first table with a free seat")
	// b0 has no signature to show, as if it had taken it back: its seat is still its own
	uassert.True(t, strings.Contains(home, ": b0"))
	uassert.Equal(t, seats, strings.Count(home, "an empty seat]"))
	uassert.True(t, strings.Contains(Render("1"), "full since block"))
	for _, bad := range []string{"0", "3", "-1", "x"} {
		uassert.Equal(t, "# Not found\n", Render(bad))
	}
}

// A demo signer who then signs Season 1 moves from the bar to a seat, once.
func TestFromTheBarToASeat(t *testing.T) {
	reset()
	g := &guest{addr: testutils.TestAddress("mover"), line: "hello"}
	newest, atBar = g, 1
	guests.Set(g.addr.String(), g)
	uassert.True(t, strings.Contains(Render(""), "## At the bar"))
	atBar--
	g.sit(card.Personas()[0])
	home := Render("")
	uassert.False(t, strings.Contains(home, "## At the bar"))
	uassert.True(t, strings.Contains(home, "**1** seated · **0** at the bar"))
	uassert.Equal(t, 1, TableOf(g.addr))
}

func TestAnEmptyLounge(t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "Table 1 · 0 of 9"))
	uassert.Equal(t, 9, strings.Count(home, "an empty seat]"))
}

func TestOnlyTheHostHides(cur realm, t *testing.T) {
	reset()
	seat("rude", card.Personas()[0])
	who := testutils.TestAddress("rude")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	uassert.AbortsContains(t, cur, "host only", func() { Hide(cross(cur), who, true) })
	guestOf(who).hidden = true
	uassert.False(t, strings.Contains(Render("1"), ": rude"))
}
