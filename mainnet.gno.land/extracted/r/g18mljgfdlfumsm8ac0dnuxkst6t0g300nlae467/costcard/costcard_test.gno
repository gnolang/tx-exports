package costcard

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

const slice = "AddNote(\"hi\")|30|1717553|1795418|2685|71|7100"

func TestPublishAndRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	n := Publish(cross(cur), "gno.land/r/dev/notes", "9b8e170", slice+"\nCount()|1|90000|90000|0|0|0")
	uassert.Equal(t, 2, n)

	out := Render("gno.land/r/dev/notes")
	uassert.True(t, strings.Contains(out, "| `AddNote(\"hi\")` | 30 | 1717553 | 1795418 | +2685 | ~639 calls | 71 B | 0.0071 GNOT |"), out)
	uassert.True(t, strings.Contains(out, "| flat |"), out)
	uassert.True(t, strings.Contains(Render(""), "[gno.land/r/dev/notes](:gno.land/r/dev/notes)"))

	gas, ugnot, ok := Lookup("gno.land/r/dev/notes", "AddNote")
	uassert.True(t, ok)
	uassert.Equal(t, int64(1717553), gas)
	uassert.Equal(t, int64(7100), ugnot)
	_, _, ok = Lookup("gno.land/r/dev/notes", "Delete")
	uassert.False(t, ok)

	// bob's card sits beside alice's, it does not replace it.
	testing.SetRealm(testing.NewUserRealm(bob))
	Publish(cross(cur), "gno.land/r/dev/notes", "9b8e170", slice)
	uassert.Equal(t, 2, strings.Count(Render("gno.land/r/dev/notes"), "Published by"))

	// A realm whose path is a prefix of another stays separate.
	uassert.True(t, strings.Contains(Render("gno.land/r/dev/note"), "No card"))
}

func TestBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "target must be a package path like gno.land/r/demo/counter", func() {
		Publish(cross(cur), "r/demo/counter", "x", slice)
	})
	uassert.AbortsContains(t, cur, "bad number", func() {
		Publish(cross(cur), "gno.land/r/demo/counter", "x", "Inc()|1|abc|1|0|0|0")
	})
	uassert.AbortsContains(t, cur, "bad row", func() {
		Publish(cross(cur), "gno.land/r/demo/counter", "x", "Inc()|1|2")
	})
}

func TestGnot(t *testing.T) {
	uassert.Equal(t, "0.0071", gnot(7100))
	uassert.Equal(t, "1.0089", gnot(1008900))
	uassert.Equal(t, "0.0000", gnot(0))
}
