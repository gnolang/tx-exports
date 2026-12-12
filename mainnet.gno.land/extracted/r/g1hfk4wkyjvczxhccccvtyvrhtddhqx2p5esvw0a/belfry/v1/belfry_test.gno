package belfry

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

const goodHash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"


func TestWatchAndRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Watch(cross(cur), "gno.land/r/gov/dao", "")
	urequire.Equal(t, 1, id)
	urequire.True(t, strings.Contains(Render(""), "**1** active watch on **1** page."), Render(""))
	id2 := Watch(cross(cur), "  gno.land/r/gov/dao:20 ", "Votes")
	urequire.Equal(t, 2, id2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Watch(cross(cur), "gno.land/r/gov/dao", "")

	out := Render("")
	urequire.True(t, strings.Contains(out, "**3** active watches on **2** pages"), out)
	urequire.True(t, strings.Contains(out, "| [`/r/gov/dao`](/r/gov/dao) | 2 |"), out)

	lines := strings.Split(strings.TrimSpace(WatchesAfter(0, 10)), "\n")
	urequire.Equal(t, 3, len(lines))
	urequire.True(t, strings.HasPrefix(lines[1], "2\t"+alice.String()+"\t"), lines[1])
	urequire.True(t, strings.HasSuffix(lines[1], "\tgno.land/r/gov/dao:20\tVotes"), lines[1])
	urequire.Equal(t, 1, len(strings.Split(strings.TrimSpace(WatchesAfter(2, 10)), "\n")))

	mine := Render("u/" + alice.String())
	urequire.True(t, strings.Contains(mine, "| 2 | [`/r/gov/dao:20`](/r/gov/dao:20) | `Votes` |"), mine)
	urequire.True(t, strings.Contains(mine, "No Telegram link code committed yet."), mine)
}

func TestWatchRejects(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := map[string]func(){
		"path must start with gno.land/r/":               func() { Watch(cross(cur), "gno.land/p/nt/avl/v0", "") },
		"path must name a realm":                         func() { Watch(cross(cur), "gno.land/r/", "") },
		"path contains a character that is not allowed":  func() { Watch(cross(cur), "gno.land/r/x y", "") },
		"section contains a control character":           func() { Watch(cross(cur), "gno.land/r/demo/boards", "a\nb") },
		"path is longer than 200 characters":             func() { Watch(cross(cur), "gno.land/r/"+strings.Repeat("a", 200), "") },
	}
	for want, fn := range cases {
		urequire.AbortsWithMessage(t, cur, want, fn)
	}
	Watch(cross(cur), "gno.land/r/demo/boards", "")
	urequire.AbortsWithMessage(t, cur, "already watching this page", func() { Watch(cross(cur), "gno.land/r/demo/boards", "") })
}

func TestQuota(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	for i := 0; i < MaxWatchesPerAddress; i++ {
		Watch(cross(cur), "gno.land/r/demo/q"+string(rune('a'+i)), "")
	}
	urequire.AbortsWithMessage(t, cur, "watch limit reached: 25 per address", func() { Watch(cross(cur), "gno.land/r/demo/one-more", "") })
}

func TestUnwatchOnlyOwner(cur realm, t *testing.T) {
	dave := testutils.TestAddress("dave")
	eve := testutils.TestAddress("eve")
	testing.SetRealm(testing.NewUserRealm(dave))
	id := Watch(cross(cur), "gno.land/r/demo/unwatch-me", "")
	urequire.True(t, WatchExists(id))
	testing.SetRealm(testing.NewUserRealm(eve))
	urequire.AbortsWithMessage(t, cur, "not your watch", func() { Unwatch(cross(cur), id) })
	urequire.AbortsWithMessage(t, cur, "unknown watch", func() { Unwatch(cross(cur), 99999) })
	urequire.AbortsWithMessage(t, cur, "unknown watch", func() { Unwatch(cross(cur), 0) })
	testing.SetRealm(testing.NewUserRealm(dave))
	before := Count()
	Unwatch(cross(cur), id)
	urequire.False(t, WatchExists(id))
	urequire.Equal(t, before-1, Count())
	urequire.False(t, strings.Contains(Render(""), "unwatch-me"))
}

func TestLink(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsWithMessage(t, cur, "codeHash must be a hex sha256", func() { Link(cross(cur), "nothex") })
	urequire.AbortsWithMessage(t, cur, "codeHash must be a hex sha256", func() { Link(cross(cur), "abcd") })
	Link(cross(cur), strings.ToUpper(goodHash))
	urequire.Equal(t, goodHash, LinkedHash(alice))
	urequire.Equal(t, "", LinkedHash(bob))
}

func TestRenderEscapesUntrustedText(cur realm, t *testing.T) {
	frank := testutils.TestAddress("frank")
	testing.SetRealm(testing.NewUserRealm(frank))
	Watch(cross(cur), "gno.land/r/demo/esc", "x`](javascript:alert(1)) | y")
	out := Render("u/" + frank.String())
	urequire.False(t, strings.Contains(out, "`](javascript"), out)
	urequire.True(t, strings.Contains(out, "`x'](javascript:alert(1)) ¦ y`"), out)
}
