package vbcalls

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	vb "gno.land/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vietboard"
)

var (
	feeder = address("g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh")
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	carol  = testutils.TestAddress("carol")
)

func TestGame(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(feeder))
	vb.Define(cross(cur), "gold.sjc.bar.sell|gold|0|VND/lượng|SJC gold bar, sell|Vàng miếng SJC, bán|SJC\n"+
		"fx.vcb.usd.sell|fx|2|VND|USD Vietcombank sell|USD VCB bán|Vietcombank")
	vb.Publish(cross(cur), "gold.sjc.bar.sell=134900000@100\nfx.vcb.usd.sell=2637000@100")

	testing.SetRealm(testing.NewUserRealm(alice))
	MakeCall(cross(cur), "gold.sjc.bar.sell", "up")
	uassert.AbortsWithMessage(t, cur, "vbcalls: you already have an open call on this market; wait for the next print", func() {
		MakeCall(cross(cur), "gold.sjc.bar.sell", "down")
	})
	uassert.AbortsWithMessage(t, cur, "vbcalls: dir must be \"up\" or \"down\"", func() {
		MakeCall(cross(cur), "fx.vcb.usd.sell", "sideways")
	})
	uassert.AbortsWithMessage(t, cur, "vbcalls: not a market: pick one of the markets listed on the page", func() {
		MakeCall(cross(cur), "fuel.ron95v", "up")
	})
	uassert.AbortsWithMessage(t, cur, "vbcalls: market has no data yet", func() {
		MakeCall(cross(cur), "gold.world.usd", "up")
	})
	MakeCall(cross(cur), "fx.vcb.usd.sell", "down")

	testing.SetRealm(testing.NewUserRealm(bob))
	MakeCall(cross(cur), "gold.sjc.bar.sell", "down")

	up, down := OpenCount("gold.sjc.bar.sell")
	uassert.Equal(t, 1, up)
	uassert.Equal(t, 1, down)
	uassert.Equal(t, 0, Pending("gold.sjc.bar.sell"))

	// next print: gold up, usd unchanged
	testing.SetRealm(testing.NewUserRealm(feeder))
	vb.Publish(cross(cur), "gold.sjc.bar.sell=135400000@200\nfx.vcb.usd.sell=2637000@200")
	uassert.Equal(t, 1, Pending("fx.vcb.usd.sell"))

	testing.SetRealm(testing.NewUserRealm(carol))
	n := Settle(cross(cur))
	uassert.Equal(t, 3, n)

	a, _ := GetPlayer(alice)
	uassert.Equal(t, 1, a.Wins)
	uassert.Equal(t, 1, a.Pushes)
	uassert.Equal(t, WinPoints, a.Score)
	uassert.Equal(t, 1, a.Streak)
	bb, _ := GetPlayer(bob)
	uassert.Equal(t, 1, bb.Losses)
	uassert.Equal(t, -LossPoints, bb.Score)
	uassert.Equal(t, 0, Settle(cross(cur)))

	// alice can call again after settlement; MakeCall settles lazily too
	testing.SetRealm(testing.NewUserRealm(alice))
	MakeCall(cross(cur), "gold.sjc.bar.sell", "up")
	testing.SetRealm(testing.NewUserRealm(feeder))
	vb.Publish(cross(cur), "gold.sjc.bar.sell=135900000@300")
	testing.SetRealm(testing.NewUserRealm(bob))
	MakeCall(cross(cur), "gold.sjc.bar.sell", "up") // settles alice's call first
	a, _ = GetPlayer(alice)
	uassert.Equal(t, 2, a.Wins)
	uassert.Equal(t, 2, a.BestStreak)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# 🎯 VietBoard Calls"))
	uassert.True(t, strings.Contains(home, "$help&func=MakeCall&dir=up&key=gold.sjc.bar.sell"))
	uassert.True(t, strings.Contains(home, "✅ win"))
	uassert.True(t, strings.Contains(home, "❌ loss"))
	uassert.True(t, strings.Contains(home, "➖ push"))
	idxA := strings.Index(home, ":u/"+alice.String())
	idxB := strings.Index(home, ":u/"+bob.String())
	uassert.True(t, idxA > 0 && idxA < idxB, "alice should lead the leaderboard")

	pl := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(pl, "| **20** | 2 | 0 | 1 |"))
	uassert.True(t, strings.Contains(Render("u/notanaddress"), "Unknown player"))
}
