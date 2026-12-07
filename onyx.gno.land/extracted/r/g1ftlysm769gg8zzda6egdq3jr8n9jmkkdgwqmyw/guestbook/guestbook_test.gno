package guestbook

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
)

func reset() {
	entries = nil
}

func TestSignAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, Sign(cross(cur), "Alice", "Hello Gno!"))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Sign(cross(cur), "Bob", "Second"))
	uassert.Equal(t, 2, EntryCount())

	out := Render("")
	uassert.True(t, strings.Contains(out, "2 message(s)"))
	uassert.True(t, strings.Contains(out, "message(s).\n\n**Bob**"), "newest first")
}

func TestLatestJSON(cur realm, t *testing.T) {
	reset()
	uassert.Equal(t, "[]", LatestJSON())
	testing.SetRealm(testing.NewUserRealm(alice))
	Sign(cross(cur), "Al", `say "hi"`)
	out := LatestJSON()
	uassert.True(t, strings.Contains(out, `"message":"say \"hi\""`))
	uassert.True(t, strings.Contains(out, `"author":"`+string(alice)+`"`))
}

func TestRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errName, func() { Sign(cross(cur), "  ", "x") })
	uassert.AbortsWithMessage(t, cur, errMessage, func() { Sign(cross(cur), "A", "") })
	uassert.AbortsWithMessage(t, cur, errMessage, func() { Sign(cross(cur), "A", strings.Repeat("a", 281)) })
	uassert.AbortsWithMessage(t, cur, errName, func() { Sign(cross(cur), "A\nB", "x") })
	uassert.Equal(t, 0, EntryCount())
}

func TestMarkdownIsEscaped(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Sign(cross(cur), "A", "[click](http://evil)")
	uassert.False(t, strings.Contains(Render(""), "[click]("))
}
