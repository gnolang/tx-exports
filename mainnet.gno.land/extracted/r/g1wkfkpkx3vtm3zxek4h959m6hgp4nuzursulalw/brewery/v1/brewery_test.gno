package brewery

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const blocksPerDay = 86400 / 5 // testing.SkipHeights moves time 5s per block

func fresh() { brews, byLetters, lastBrew = avl.Tree{}, avl.Tree{}, avl.Tree{} }

// The K hive is daily puzzle #3: 22 words, 2 pangrams (checking,
// chickening), max score 95, all counted from the real word list.
func brewK(cur realm) string {
	testing.SetRealm(testing.NewUserRealm(alice))
	return Brew(cross(cur), "k", "nihgec")
}

func TestBrewCountsTheHiveFromTheWordList(cur realm, t *testing.T) {
	fresh()
	uassert.Equal(t, "Brewed #1: center K, 22 words, 2 pangrams, max score 95.", brewK(cur))
	b := brewOf(1)
	uassert.Equal(t, "ceghin", b.puzzle.Outer, "outer letters are stored sorted")
	uassert.Equal(t, alice, b.brewer)
}

func TestBrewRefusesAThinHive(cur realm, t *testing.T) {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "a brew needs at least 10 words and a pangram", func() {
		Brew(cross(cur), "q", "xzjvwy")
	})
	uassert.Equal(t, 0, brews.Size())
}

func TestBrewRefusesBadLetters(cur realm, t *testing.T) {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, c := range []struct{ center, outer, want string }{
		{"k", "ceghi", "one center letter and six outer letters"},
		{"kk", "ceghin", "one center letter and six outer letters"},
		{"k", "ceghis", "no words with an s"},
		{"k", "ceghik", "must all be different"},
		{"k", "ceghi1", "letters must be a to z"},
	} {
		uassert.AbortsContains(t, cur, c.want, func() { Brew(cross(cur), c.center, c.outer) })
	}
	uassert.Equal(t, 0, brews.Size())
}

func TestBrewRefusesTheSameHiveTwice(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "already brewed as #1", func() { Brew(cross(cur), "K", "CEGHIN") })
}

func TestBrewOncePerPlayerPerDay(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	uassert.AbortsContains(t, cur, "already brewed a hive today", func() { Brew(cross(cur), "h", "aceimr") })
	testing.SkipHeights(blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, "Brewed #2: center H, 32 words, 1 pangram, max score 115.", Brew(cross(cur), "h", "aceimr"))
}

func TestBrewRefusesCallsFromAnotherRealm(cur realm, t *testing.T) {
	fresh()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/proxy"))
	uassert.AbortsContains(t, cur, "calls from another realm are refused", func() { Brew(cross(cur), "k", "ceghin") })
}

func TestPlayScoresByTheDailyRules(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	msg := Play(cross(cur), 1, "checking, chicken neck banana")
	uassert.Equal(t, "+23 points for 3 words. Brew #1: 3 of 22 words, 23/95 points, Regular. "+
		"Not scored: banana uses a letter that is not in the hive.", msg)

	testing.SetRealm(testing.NewUserRealm(bob))
	msg = Play(cross(cur), 1, "neck kick")
	uassert.Equal(t, "+1 point for 1 word. Brew #1: 4 of 22 words, 24/95 points, Regular. Not scored: neck was already found.", msg)
	uassert.Equal(t, 1, brewOf(1).players)
}

func TestPlayThatScoresNothingSavesNothing(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "nothing scored: kin too short (4 letters minimum)", func() { Play(cross(cur), 1, "kin") })
	uassert.Equal(t, 0, brewOf(1).players)
	uassert.Equal(t, 0, len(brewOf(1).top))
}

func TestPlayRefusesTheBrewerAndUnknownBrews(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "you brewed this hive", func() { Play(cross(cur), 1, "neck") })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "there is no brew #2", func() { Play(cross(cur), 2, "neck") })
}

func TestBoardOrdersByScoreAndSharesTies(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	Play(cross(cur), 1, "neck")
	testing.SetRealm(testing.NewUserRealm(carol))
	Play(cross(cur), 1, "chicken")
	top := brewOf(1).top
	uassert.Equal(t, carol, top[0].who)
	uassert.Equal(t, bob, top[1].who)

	testing.SetRealm(testing.NewUserRealm(bob))
	Play(cross(cur), 1, "check kick")
	top = brewOf(1).top
	uassert.Equal(t, 7, top[0].score)
	uassert.Equal(t, carol, top[0].who, "carol reached 7 first, so she keeps first place")
	uassert.Equal(t, bob, top[1].who)
	uassert.True(t, strings.Count(Render("brew/1"), "| 1 |") == 2, "tied players share first place")
}

func TestRenderPages(cur realm, t *testing.T) {
	fresh()
	uassert.True(t, strings.Contains(Render(""), "No hives brewed yet"))
	brewK(cur)
	home := Render("")
	uassert.True(t, strings.Contains(home, "| [#1]("+home_+":brew/1) | **K** C E G H I N |"), home)
	page := Render("brew/1")
	for _, want := range []string{"# Brew #1", "22 words", "max score 95", "![Hive: center letter K, outer letters CEGHIN]", "Nobody has scored yet", "[Tip the brewer]"} {
		uassert.True(t, strings.Contains(page, want), "brew page lacks "+want)
	}
	uassert.True(t, strings.HasPrefix(Render("brew/9"), "# No such brew"))
	uassert.True(t, strings.HasPrefix(Render("brew/x"), "# No such brew"))
	uassert.True(t, strings.HasPrefix(Render("nope"), "# Not found"))
}

const home_ = home

func TestGnot(t *testing.T) {
	uassert.Equal(t, "0", gnot(0))
	uassert.Equal(t, "1", gnot(1_000_000))
	uassert.Equal(t, "2.5", gnot(2_500_000))
	uassert.Equal(t, "0.000001", gnot(1))
}
