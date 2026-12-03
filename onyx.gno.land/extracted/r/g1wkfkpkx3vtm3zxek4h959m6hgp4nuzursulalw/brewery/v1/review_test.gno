package brewery

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Moves split like the daily game: on spaces and punctuation only, so
// "neck1kick" is one token, and it is refused.
func TestPlaySplitsLikeTheDailyGame(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "nothing scored: neck1kick uses a letter that is not in the hive", func() {
		Play(cross(cur), 1, "neck1kick")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "+2 points for 2 words. Brew #1: 2 of 22 words, 2/95 points, Stranger.",
		Play(cross(cur), 1, "neck,kick"))
}

func TestTipRefusesBadEnvelopes(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	for _, c := range []struct {
		send chain.Coins
		want string
	}{
		{nil, "attach some ugnot"},
		{chain.Coins{{"foo", 5}}, "attach some ugnot"},
		{chain.Coins{{"foo", 5}, {"ugnot", 5}}, "attach some ugnot"},
	} {
		testing.SetOriginSend(c.send)
		testing.SetRealm(testing.NewUserRealm(bob))
		uassert.AbortsContains(t, cur, c.want, func() { Tip(cross(cur), 1) })
	}
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "cannot tip your own brew", func() { Tip(cross(cur), 1) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/proxy"))
	uassert.AbortsContains(t, cur, "realms are refused", func() { Tip(cross(cur), 1) })
}

// Eleven players: the board keeps ten, a late climber takes first, and the
// player pushed off is the lowest.
func TestBoardCapsAtTen(cur realm, t *testing.T) {
	fresh()
	brewK(cur)
	words := []string{"neck", "kick", "check", "chick", "hike", "nick", "kink", "cheek", "keen", "king", "eking"}
	var last address
	for i, w := range words {
		last = testutils.TestAddress("p" + string(rune('a'+i)))
		testing.SetRealm(testing.NewUserRealm(last))
		Play(cross(cur), 1, w)
	}
	b := brewOf(1)
	uassert.Equal(t, 10, len(b.top))
	uassert.Equal(t, 11, b.players)
	testing.SetRealm(testing.NewUserRealm(last))
	Play(cross(cur), 1, "checking chickening")
	uassert.Equal(t, last, b.top[0].who)
	for i := 1; i < len(b.top); i++ {
		uassert.True(t, b.top[i-1].score >= b.top[i].score, "board sorted")
	}
}
