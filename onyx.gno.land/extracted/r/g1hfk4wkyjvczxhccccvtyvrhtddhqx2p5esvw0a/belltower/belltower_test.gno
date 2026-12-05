package belltower

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/r/g1hfk4wkyjvczxhccccvtyvrhtddhqx2p5esvw0a/bellrope"
)

func TestRingAndRope(cur realm, t *testing.T) {
	out := Render("")
	urequire.True(t, strings.Contains(out, "Rings: 0 · read at block "), out)
	urequire.True(t, strings.Contains(out, "_The rope is slack._"), out)

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ringer")))
	Ring(cross(cur))
	Ring(cross(cur))
	urequire.True(t, strings.Contains(Render(""), "Rings: 2 · read at block "))

	// A call to another realm changes this page: no call to belltower.
	bellrope.Pull(cross(cur), "storm coming")
	urequire.True(t, strings.Contains(Render(""), "The rope reads: storm coming\n"))
}

func TestHeightMovesAlone(cur realm, t *testing.T) {
	before := Render("")
	testing.SkipHeights(3)
	after := Render("")
	urequire.True(t, before != after, "the height line should move with the chain")
	// Only the height token differs.
	urequire.Equal(t, strings.Count(before, "\n"), strings.Count(after, "\n"))
}
