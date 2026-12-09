package questboard

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	poster = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	hunter = address("g1ackfgr8h9wj9uw3fp96uf9q2tq9at3w4gdd7ec")
	backer = address("g1nl5s2pvsrtvpw4ze6hy47dy7ncaewn9r7kk2ml")
	rival  = address("g1m0y4r4m80h56x3a6lza6mnn7q8skpp6g6v44w5")
)

func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

func bal(a address) int64 {
	return bankerBalance(a)
}

func resetState() {
	quests = newTree()
	records = newTree()
	nextID = 1
	escrowed = 0
	paidOut = 0
	feed = nil
}

func TestPostBoostSubmitAward(cur realm, t *testing.T) {
	resetState()
	rAddr := realmAddr()

	// poster pins a 5 GNOT quest
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginCaller(poster)
	testing.SetOriginSend(ugnot(5_000_000))
	testing.IssueCoins(rAddr, ugnot(5_000_000))
	id := Post(cross(cur), "Write a Gno CLI guide", "Markdown, 1 page.", 100)
	urequire.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(5_000_000), Escrowed())

	// a backer boosts it by 2 GNOT
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginCaller(backer)
	testing.SetOriginSend(ugnot(2_000_000))
	testing.IssueCoins(rAddr, ugnot(2_000_000))
	Boost(cross(cur), id)
	r, st := QuestReward(id)
	uassert.Equal(t, int64(7_000_000), r)
	uassert.Equal(t, "open", st)

	// hunters enter; the poster can't
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunter))
	Submit(cross(cur), id, "https://github.com/example/guide", "done!")
	testing.SetRealm(testing.NewUserRealm(rival))
	Submit(cross(cur), id, "https://example.com/rival", "")
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "own quest", func() {
		Submit(cross(cur), id, "https://x", "")
	})
	// can't cancel once there are entries
	uassert.AbortsContains(t, cur, "already submitted", func() {
		Cancel(cross(cur), id)
	})

	// only the poster awards, and only to an entrant
	testing.SetRealm(testing.NewUserRealm(rival))
	uassert.AbortsContains(t, cur, "only the poster", func() {
		Award(cross(cur), id, rival)
	})
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "no submission", func() {
		Award(cross(cur), id, backer)
	})

	before := bal(hunter)
	Award(cross(cur), id, hunter)
	uassert.Equal(t, before+7_000_000, bal(hunter))
	uassert.Equal(t, int64(0), Escrowed())
	uassert.Equal(t, 1, GetRecord(hunter).Wins)
	uassert.Equal(t, int64(7_000_000), GetRecord(poster).PaidUgnot)
	uassert.AbortsContains(t, cur, "already settled", func() {
		Award(cross(cur), id, rival)
	})

	home := Render("")
	uassert.True(t, strings.Contains(home, "Fully backed"))
	uassert.True(t, strings.Contains(Render("quest/1"), "winner"))
	uassert.True(t, strings.Contains(Render("archive"), "Write a Gno CLI guide"))
}

func TestExpireRefundsEveryBacker(cur realm, t *testing.T) {
	resetState()
	rAddr := realmAddr()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginCaller(poster)
	testing.SetOriginSend(ugnot(3_000_000))
	testing.IssueCoins(rAddr, ugnot(3_000_000))
	id := Post(cross(cur), "Refund me", "", 20)

	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginCaller(backer)
	testing.SetOriginSend(ugnot(500_000))
	testing.IssueCoins(rAddr, ugnot(500_000))
	Boost(cross(cur), id)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(hunter))
	Submit(cross(cur), id, "https://work", "")

	testing.SkipHeights(21)
	uassert.AbortsContains(t, cur, "not accepting", func() {
		Submit(cross(cur), id, "https://late", "")
	})
	uassert.AbortsContains(t, cur, "review window open", func() {
		Expire(cross(cur), id)
	})
	testing.SkipHeights(ReviewBlocks)
	pb, bb := bal(poster), bal(backer)
	Expire(cross(cur), id)
	uassert.Equal(t, pb+3_000_000, bal(poster))
	uassert.Equal(t, bb+500_000, bal(backer))
	uassert.Equal(t, 1, GetRecord(poster).ExpiredUnpaid)
	uassert.True(t, strings.Contains(Render("u/"+poster.String()), "Heads up"))
	_, st := QuestReward(id)
	uassert.Equal(t, "expired", st)
}

func TestCancelBeforeEntries(cur realm, t *testing.T) {
	resetState()
	rAddr := realmAddr()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginCaller(poster)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.IssueCoins(rAddr, ugnot(1_000_000))
	id := Post(cross(cur), "Changed my mind", "", 50)
	testing.SetOriginSend(nil)
	pb := bal(poster)
	Cancel(cross(cur), id)
	uassert.Equal(t, pb+1_000_000, bal(poster))
	_, st := QuestReward(id)
	uassert.Equal(t, "cancelled", st)
}

func TestPaymentValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginCaller(poster)
	testing.SetOriginSend(ugnot(10))
	uassert.AbortsContains(t, cur, "at least 1 GNOT", func() {
		Post(cross(cur), "cheap", "", 50)
	})
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 5_000_000)))
	uassert.AbortsContains(t, cur, "ugnot only", func() {
		Post(cross(cur), "wrong coin", "", 50)
	})
	testing.SetOriginSend(ugnot(1_000_000))
	uassert.AbortsContains(t, cur, "openBlocks", func() {
		Post(cross(cur), "too short", "", 1)
	})
	uassert.AbortsContains(t, cur, "title", func() {
		Post(cross(cur), "  ", "", 50)
	})
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "2.5 GNOT", gnot(2_500_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	uassert.Equal(t, "0 GNOT", gnot(0))
}
