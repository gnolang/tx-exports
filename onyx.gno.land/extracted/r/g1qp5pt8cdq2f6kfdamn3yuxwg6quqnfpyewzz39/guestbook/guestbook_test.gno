package guestbook

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func reset() { entries = avl.Tree{} }

func TestSignStoresSignerMessageAndHeight(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, Sign(cross(cur), "  hello  "))
	testing.SkipHeights(5)
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Sign(cross(cur), "hi"))
	uassert.Equal(t, 2, Count())

	signer, message, height := EntryAt(1)
	uassert.Equal(t, alice.String(), signer.String())
	uassert.Equal(t, "hello", message)
	signer2, _, height2 := EntryAt(2)
	uassert.Equal(t, bob.String(), signer2.String())
	uassert.Equal(t, height+5, height2)
}

func TestARealmCanSignAsItself(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/friend"))
	Sign(cross(cur), "from a realm")
	signer, _, _ := EntryAt(1)
	uassert.Equal(t, testing.NewCodeRealm("gno.land/r/demo/friend").Address().String(), signer.String())
}

func TestSignRefusesEmptyAndLongMessages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	uassert.AbortsWithMessage(t, cur, "guestbook: the message is empty", func() { Sign(cross(cur), "   ") })
	uassert.AbortsWithMessage(t, cur, "guestbook: the message is longer than 280 characters", func() { Sign(cross(cur), strings.Repeat("a", 281)) })
	// 280 characters is allowed, counted as characters, not bytes.
	uassert.Equal(t, 1, Sign(cross(cur), strings.Repeat("é", 280)))
	uassert.Equal(t, 1, Count())
}

func TestEntryAtRefusesAMissingEntry(cur realm, t *testing.T) {
	reset()
	uassert.PanicsWithMessage(t, cur, "guestbook: no entry 1", func() { EntryAt(1) })
}

func TestRenderShowsTheNewest20NewestFirst(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No entries yet"))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("dave")))
	for i := 1; i <= 25; i++ {
		Sign(cross(cur), "message "+strconv.Itoa(i)+".")
	}
	out := Render("")
	uassert.True(t, strings.Contains(out, "25 entries"))
	uassert.True(t, strings.Contains(out, "message 25\\."))
	uassert.True(t, strings.Contains(out, "message 6\\."))
	uassert.False(t, strings.Contains(out, "message 5\\."))
	uassert.True(t, strings.Index(out, "message 25\\.") < strings.Index(out, "message 24\\."))
}

func TestRenderEscapesMarkdown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("eve")))
	Sign(cross(cur), "[click](javascript:alert(1)) **bold**\n# heading")
	out := Render("")
	uassert.False(t, strings.Contains(out, "[click]("))
	uassert.False(t, strings.Contains(out, "\n# heading"))
	uassert.True(t, strings.Contains(out, "\\[click\\]"))
}
