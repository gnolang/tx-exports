package kudosleague2

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudos/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var pkgAddr = chain.PackageAddress(PkgPath)

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf(kudos.Denom)
}

// tipAs simulates `gnokey maketx call -send <amount>ugnot ... Tip`:
// the user attaches coins and the chain moves them to the realm
// before the call.
func tipAs(cur realm, from, to address, amount int64, message string) int {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(chain.Coins{{kudos.Denom, amount}})
	testing.IssueCoins(pkgAddr, chain.Coins{{kudos.Denom, amount}})
	return Tip(cross(cur), to, message)
}

func TestTipFlow(cur realm, t *testing.T) {
	alice := testutils.TestAddress("tf-alice")
	bob := testutils.TestAddress("tf-bob")

	id := tipAs(cur, alice, bob, 500_000, "great work")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(500_000), balance(bob), "recipient received the tip")
	uassert.Equal(t, int64(0), balance(pkgAddr), "realm forwards, never holds tips")
	uassert.Equal(t, 1, TipCount())
	uassert.Equal(t, int64(500_000), TotalVolume())
	uassert.Equal(t, 2, PlayerCount())

	s := StatsJSON(alice)
	uassert.True(t, strings.Contains(s, `"sent_ugnot":500000`), "alice stats: "+s)
	uassert.True(t, strings.Contains(s, `"sent_count":1`))
	uassert.True(t, strings.Contains(s, `"current_streak":1`))
	uassert.True(t, HasBadge(alice, kudos.BadgeFirstTip), "first tip badge")
	uassert.True(t, !HasBadge(bob, kudos.BadgeFirstTip), "receiver gets no sender badge")

	r := StatsJSON(bob)
	uassert.True(t, strings.Contains(r, `"received_ugnot":500000`), "bob stats: "+r)

	tj := TipJSON(1)
	uassert.True(t, strings.Contains(tj, `"message":"great work"`), "tip json: "+tj)
	uassert.Equal(t, "null", TipJSON(999))
	uassert.Equal(t, "null", StatsJSON(testutils.TestAddress("tf-nobody")))

	// Second tip the same day: streak stays 1, counts grow.
	tipAs(cur, alice, bob, 250_000, "")
	uassert.Equal(t, int64(750_000), balance(bob))
	s = StatsJSON(alice)
	uassert.True(t, strings.Contains(s, `"current_streak":1`), "same-day streak: "+s)
	uassert.True(t, strings.Contains(s, `"distinct_recipients":1`))
}

func TestTipGuards(cur realm, t *testing.T) {
	alice := testutils.TestAddress("tg-alice")
	bob := testutils.TestAddress("tg-bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{kudos.Denom, 500_000}})
	uassert.AbortsContains(t, cur, "cannot tip yourself", func(cur realm) { Tip(cur, alice, "") })
	uassert.AbortsContains(t, cur, "recipient address is empty", func(cur realm) { Tip(cur, "", "") })
	uassert.AbortsContains(t, cur, "cannot tip the league realm", func(cur realm) { Tip(cur, pkgAddr, "") })
	uassert.AbortsContains(t, cur, "message may only use", func(cur realm) { Tip(cur, bob, "[click](evil)") })

	testing.SetOriginSend(chain.Coins{{kudos.Denom, MinTipUgnot - 1}})
	uassert.AbortsContains(t, cur, "tip must be between", func(cur realm) { Tip(cur, bob, "") })

	testing.SetOriginSend(chain.Coins{{kudos.Denom, MaxTipUgnot + 1}})
	uassert.AbortsContains(t, cur, "tip must be between", func(cur realm) { Tip(cur, bob, "") })

	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "attach your tip in ugnot only", func(cur realm) { Tip(cur, bob, "") })

	testing.SetOriginSend(chain.Coins{{"foo", 500_000}})
	uassert.AbortsContains(t, cur, "attach your tip in ugnot only", func(cur realm) { Tip(cur, bob, "") })

	testing.SetOriginSend(chain.Coins{{kudos.Denom, 500_000}, {"foo", 1}})
	uassert.AbortsContains(t, cur, "attach your tip in ugnot only", func(cur realm) { Tip(cur, bob, "") })

	longMsg := strings.Repeat("a", maxMessageLen+1)
	testing.SetOriginSend(chain.Coins{{kudos.Denom, 500_000}})
	uassert.AbortsContains(t, cur, "message must be", func(cur realm) { Tip(cur, bob, longMsg) })

	uassert.Equal(t, 0, TipCount(), "no guarded tip went through")
	uassert.Equal(t, int64(0), balance(bob))
}

// Regression for the OriginSend bypass: an intermediate code realm (or
// a maketx run script) may keep the coins and then call Tip. Tip must
// refuse anything but a direct user call.
func TestTipRejectsIntermediateRealm(cur realm, t *testing.T) {
	bob := testutils.TestAddress("ir-bob")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{{kudos.Denom, 500_000}})
	uassert.AbortsContains(t, cur, "must be called directly by a user", func(cur realm) { Tip(cur, bob, "") })
}

func TestBadges(cur realm, t *testing.T) {
	alice := testutils.TestAddress("bd-alice")

	// One whale-sized tip to a fresh recipient: Whale + First Tip for
	// the sender, Beloved for the receiver.
	bob := testutils.TestAddress("bd-bob")
	tipAs(cur, alice, bob, kudos.WhaleUgnot, "whale")
	uassert.True(t, HasBadge(alice, kudos.BadgeWhale))
	uassert.True(t, HasBadge(bob, kudos.BadgeBeloved))
	uassert.Equal(t, 1, BadgeHolders(kudos.BadgeWhale))

	// 9 more tips to 9 more people: Regular (10 tips) + Social (10
	// distinct recipients).
	for i := 0; i < 9; i++ {
		tipAs(cur, alice, testutils.TestAddress("bd-r"+strconv.Itoa(i)), MinTipUgnot, "")
	}
	uassert.True(t, HasBadge(alice, kudos.BadgeTipper10))
	uassert.True(t, HasBadge(alice, kudos.BadgeSocial))
	uassert.True(t, !HasBadge(alice, kudos.BadgeTipper100))

	// Up to 100 tips: Patron.
	for i := 0; i < 90; i++ {
		tipAs(cur, alice, bob, MinTipUgnot, "")
	}
	uassert.True(t, HasBadge(alice, kudos.BadgeTipper100))
	uassert.Equal(t, 100, userOf(alice).SentCount)

	bj := BadgesJSON(alice)
	for _, id := range []string{kudos.BadgeFirstTip, kudos.BadgeTipper10, kudos.BadgeTipper100, kudos.BadgeWhale, kudos.BadgeSocial} {
		uassert.True(t, strings.Contains(bj, strconv.Quote(id)), "badges json missing "+id+": "+bj)
	}
}

func TestStreak(cur realm, t *testing.T) {
	alice := testutils.TestAddress("st-alice")
	bob := testutils.TestAddress("st-bob")
	const heightsPerDay = 17280 // 5s per height

	tipAs(cur, alice, bob, MinTipUgnot, "")
	uassert.Equal(t, 1, userOf(alice).CurStreak)

	testing.SkipHeights(heightsPerDay)
	tipAs(cur, alice, bob, MinTipUgnot, "")
	uassert.Equal(t, 2, userOf(alice).CurStreak)
	uassert.True(t, !HasBadge(alice, kudos.BadgeStreak3))

	testing.SkipHeights(heightsPerDay)
	tipAs(cur, alice, bob, MinTipUgnot, "")
	uassert.Equal(t, 3, userOf(alice).CurStreak)
	uassert.True(t, HasBadge(alice, kudos.BadgeStreak3))

	// Skip two days: the streak resets, the badge and best remain.
	testing.SkipHeights(2 * heightsPerDay)
	tipAs(cur, alice, bob, MinTipUgnot, "")
	uassert.Equal(t, 1, userOf(alice).CurStreak)
	uassert.Equal(t, 3, userOf(alice).BestStreak)
	uassert.True(t, HasBadge(alice, kudos.BadgeStreak3))
}

func TestSeasonClose(cur realm, t *testing.T) {
	alice := testutils.TestAddress("sc-alice")
	bob := testutils.TestAddress("sc-bob")
	carol := testutils.TestAddress("sc-carol")
	season := CurrentSeason()

	tipAs(cur, alice, bob, 300_000, "")
	tipAs(cur, carol, bob, 900_000, "")
	tipAs(cur, bob, alice, 100_000, "")

	// Cannot close a running season.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "has not ended yet", func(cur realm) { CloseSeason(cur, season) })

	// Advance past the season end.
	now := time.Now().Unix()
	heights := int((kudos.SeasonEnd(season)-now)/5 + 10)
	testing.SkipHeights(heights)
	urequire.True(t, CurrentSeason() > season, "season advanced")

	testing.SetRealm(testing.NewUserRealm(bob)) // anyone may close
	testing.SetOriginSend(chain.Coins{})
	CloseSeason(cross(cur), season)

	// Carol tipped the most: champion. Bob received the most: most loved.
	uassert.True(t, HasBadge(carol, kudos.BadgeChampion))
	uassert.Equal(t, 1, userOf(carol).Championships)
	sj := SeasonJSON(season)
	uassert.True(t, strings.Contains(sj, `"closed":true`), "season json: "+sj)
	uassert.True(t, strings.Contains(sj, `"champion":`+strconv.Quote(carol.String())), "season json: "+sj)
	uassert.True(t, strings.Contains(sj, `"most_loved":`+strconv.Quote(bob.String())), "season json: "+sj)
	uassert.True(t, strings.Contains(sj, `"volume_ugnot":1300000`), "season json: "+sj)

	// Double close aborts.
	uassert.AbortsContains(t, cur, "already closed", func(cur realm) { CloseSeason(cur, season) })

	// The new season starts clean.
	lb := LeaderboardJSON(CurrentSeason(), "sent")
	uassert.Equal(t, "[]", lb)
}

func TestSeasonTieBreak(cur realm, t *testing.T) {
	a := testutils.TestAddress("tb-a")
	b := testutils.TestAddress("tb-b")
	c := testutils.TestAddress("tb-c")
	season := CurrentSeason()

	// a and b tie on sent (500k); b received more, so b is champion.
	tipAs(cur, a, c, 500_000, "")
	tipAs(cur, b, c, 500_000, "")
	tipAs(cur, c, b, 200_000, "")

	now := time.Now().Unix()
	testing.SkipHeights(int((kudos.SeasonEnd(season)-now)/5 + 10))
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginSend(chain.Coins{})
	CloseSeason(cross(cur), season)
	uassert.True(t, HasBadge(b, kudos.BadgeChampion), "tie broken by received")
	uassert.True(t, !HasBadge(a, kudos.BadgeChampion))
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	a := testutils.TestAddress("lb-a")
	b := testutils.TestAddress("lb-b")
	c := testutils.TestAddress("lb-c")
	season := CurrentSeason()

	tipAs(cur, a, c, 100_000, "")
	tipAs(cur, b, c, 300_000, "")
	tipAs(cur, a, b, 50_000, "")

	sent := LeaderboardJSON(season, "sent")
	ib := strings.Index(sent, b.String())
	ia := strings.Index(sent, a.String())
	urequire.True(t, ib >= 0 && ia > ib, "b (300k) ranks above a (150k): "+sent)

	recv := LeaderboardJSON(season, "received")
	ic := strings.Index(recv, c.String())
	ib2 := strings.Index(recv, b.String())
	urequire.True(t, ic >= 0 && ib2 > ic, "c (400k) ranks above b (50k): "+recv)
}

func TestSetName(cur realm, t *testing.T) {
	alice := testutils.TestAddress("sn-alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	SetName(cross(cur), "Alice Liddell")
	uassert.Equal(t, "Alice Liddell", NameOf(alice))
	uassert.True(t, strings.Contains(StatsJSON(alice), `"name":"Alice Liddell"`))

	uassert.AbortsContains(t, cur, "name may only use", func(cur realm) { SetName(cur, "bad|name") })
	uassert.AbortsContains(t, cur, "name must be", func(cur realm) { SetName(cur, "") })
	uassert.AbortsContains(t, cur, "name must be", func(cur realm) { SetName(cur, strings.Repeat("x", maxNameLen+1)) })
	uassert.Equal(t, "Alice Liddell", NameOf(alice), "failed renames keep the old name")
}

func TestRender(cur realm, t *testing.T) {
	alice := testutils.TestAddress("rd-alice")
	bob := testutils.TestAddress("rd-bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	SetName(cross(cur), "Alice")
	tipAs(cur, alice, bob, 500_000, "nice realm")

	home := Render("")
	uassert.True(t, strings.Contains(home, "# KudosLeague"), "home title")
	uassert.True(t, strings.Contains(home, "Top tippers"), "home board")
	uassert.True(t, strings.Contains(home, "Alice"), "home shows display name")
	uassert.True(t, strings.Contains(home, "nice realm"), "home feed shows message")
	uassert.True(t, strings.Contains(home, "0.5 GNOT"), "home feed shows amount")

	profile := Render("user/" + alice.String())
	uassert.True(t, strings.Contains(profile, "# Alice"), "profile title")
	uassert.True(t, strings.Contains(profile, "First Tip"), "profile badge")
	uassert.True(t, strings.Contains(profile, "Current streak"), "profile stats")

	badges := Render("badges")
	uassert.True(t, strings.Contains(badges, "Season Champion"), "catalogue")
	uassert.True(t, strings.Contains(badges, "first-tip"), "catalogue ids")

	tip := Render("tip/1")
	uassert.True(t, strings.Contains(tip, "Tip #1"), "tip page")
	uassert.True(t, strings.Contains(tip, "500000 ugnot"), "tip page amount")

	season := Render("season/" + strconv.FormatInt(CurrentSeason(), 10))
	uassert.True(t, strings.Contains(season, "Live standings"), "season page")

	uassert.True(t, strings.Contains(Render("bogus"), "Not found"))
	uassert.True(t, strings.Contains(Render("tip/999"), "Not found"))
	uassert.True(t, strings.Contains(Render("user/"+testutils.TestAddress("rd-ghost").String()), "Unknown player"))
}
