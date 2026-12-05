package bellboard

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestPostNewestFirst(cur realm, t *testing.T) {
	urequire.True(t, strings.Contains(Render(""), "_Nothing pinned yet._"))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("poster")))
	Post(cross(cur), "Market day moved to Saturday")
	Post(cross(cur), "  Found: a brass key by the well  ")
	out := Render("")
	urequire.True(t, strings.Index(out, "- Found: a brass key by the well\n") < strings.Index(out, "- Market day moved to Saturday\n"), out)
}

func TestPostRejects(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("poster")))
	for _, bad := range []string{"", "   ", strings.Repeat("x", 141), "two\nlines"} {
		urequire.AbortsWithMessage(t, cur, "a notice is one line of 1-140 characters", func() { Post(cross(cur), bad) })
	}
}

func TestHeightMovesAlone(cur realm, t *testing.T) {
	before := Render("")
	testing.SkipHeights(2)
	after := Render("")
	urequire.True(t, before != after, "the height line should move with the chain")
	urequire.Equal(t, strings.Count(before, "\n"), strings.Count(after, "\n"))
}
