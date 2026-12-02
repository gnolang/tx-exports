package vietboard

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

const spec = `gold.sjc.bar.buy|gold|0|VND/lượng|SJC gold bar 1L, buy|Vàng miếng SJC 1L, mua vào|SJC
gold.sjc.bar.sell|gold|0|VND/lượng|SJC gold bar 1L, sell|Vàng miếng SJC 1L, bán ra|SJC
gold.world.vnd|gold|0|VND/lượng|World gold in VND|Vàng thế giới quy đổi|World spot
fx.vcb.usd.sell|fx|2|VND|USD, Vietcombank sell|USD Vietcombank bán ra|Vietcombank
fx.bidv.usd.sell|fx|2|VND|USD, BIDV sell|USD BIDV bán ra|BIDV
fuel.ron95v|fuel|0|VND/liter|RON 95-V|Xăng RON 95-V|Petrolimex
rates.vcb.vnd.12m|rates|2|%/yr|VCB 12-month|VCB 12 tháng|Vietcombank
rates.bidv.vnd.12m|rates|2|%/yr|BIDV 12-month|BIDV 12 tháng|BIDV`

// day is a fixed reference time (2026-12-01 00:00 UTC); test block time is far later? use small values.
const day = int64(86400)

func TestDefineAndPublish(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	n := Define(cross(cur), spec)
	uassert.Equal(t, 8, n)
	uassert.True(t, Has("gold.sjc.bar.sell"))
	uassert.Equal(t, 2, Decimals("fx.vcb.usd.sell"))
	uassert.Equal(t, 3, len(Keys("gold")))
	uassert.Equal(t, 8, len(Keys("")))

	res := Publish(cross(cur), "gold.sjc.bar.sell=144300000@"+itoa64(1*day)+"\n"+
		"gold.sjc.bar.sell=134900000@"+itoa64(2*day)+"\n"+
		"gold.sjc.bar.buy=130400000@"+itoa64(2*day)+"\n"+
		"gold.world.vnd=113900000@"+itoa64(2*day)+"\n"+
		"fx.vcb.usd.sell=2637000@"+itoa64(2*day)+"\n"+
		"fx.bidv.usd.sell=2635000@"+itoa64(2*day)+"\n"+
		"fuel.ron95v=21050@"+itoa64(2*day)+"\n"+
		"rates.vcb.vnd.12m=470@"+itoa64(2*day)+"\n"+
		"rates.bidv.vnd.12m=480@"+itoa64(2*day))
	uassert.Equal(t, "9/0", res)

	v, at, ok := Latest("gold.sjc.bar.sell")
	uassert.True(t, ok)
	uassert.Equal(t, int64(134900000), v)
	uassert.Equal(t, 2*day, at)
	uassert.Equal(t, 2, Seq("gold.sjc.bar.sell"))

	v1, _, ok1 := ValueAt("gold.sjc.bar.sell", 1)
	uassert.True(t, ok1)
	uassert.Equal(t, int64(144300000), v1)
	_, _, ok3 := ValueAt("gold.sjc.bar.sell", 3)
	uassert.False(t, ok3)
	_, _, ok0 := ValueAt("gold.sjc.bar.sell", 0)
	uassert.False(t, ok0)

	// stale and duplicate points are skipped, not errors
	res = Publish(cross(cur), "gold.sjc.bar.sell=1@"+itoa64(2*day)+"\ngold.sjc.bar.sell=2@"+itoa64(day))
	uassert.Equal(t, "0/2", res)
	uassert.Equal(t, 2, Seq("gold.sjc.bar.sell"))

	bps, okp := PremiumBps()
	uassert.True(t, okp)
	uassert.Equal(t, int64(1843), bps) // (134.9-113.9)/113.9 = 18.43%

	snap := Snapshot()
	uassert.True(t, strings.Contains(snap, "gold.sjc.bar.sell=134900000@"+itoa64(2*day)+"\n"))
	uassert.Equal(t, "144300000@"+itoa64(day)+"\n134900000@"+itoa64(2*day)+"\n", HistoryText("gold.sjc.bar.sell", 0))
	uassert.Equal(t, "134900000@"+itoa64(2*day)+"\n", HistoryText("gold.sjc.bar.sell", 1))
	uassert.True(t, strings.HasPrefix(Meta(), "gold.sjc.bar.buy|gold|0|VND/lượng|SJC gold bar 1L, buy|Vàng miếng SJC 1L, mua vào|SJC\n"))
	h := History("gold.sjc.bar.sell", 0)
	uassert.Equal(t, 2, len(h))
	h[0].Value = 1 // a copy: must not change state
	v1, _, _ = ValueAt("gold.sjc.bar.sell", 1)
	uassert.Equal(t, int64(144300000), v1)
}

func TestPublishValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	Define(cross(cur), "fuel.test|fuel|0|VND/liter|Test|Thử|X")
	uassert.AbortsWithMessage(t, cur, "vietboard: unknown series \"nope\"", func() {
		Publish(cross(cur), "nope=1@1")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: bad value for fuel.test", func() {
		Publish(cross(cur), "fuel.test=-5@1")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: bad value for fuel.test", func() {
		Publish(cross(cur), "fuel.test=abc@1")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: bad point line \"garbage\"", func() {
		Publish(cross(cur), "garbage")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: point is in the future for fuel.test", func() {
		Publish(cross(cur), "fuel.test=5@99999999999")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: invalid key \"Bad Key\"", func() {
		Define(cross(cur), "Bad Key|fuel|0|u|l|l|s")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: invalid category \"food\"", func() {
		Define(cross(cur), "a.b|food|0|u|l|l|s")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: define line needs 7 fields: a.b|fuel", func() {
		Define(cross(cur), "a.b|fuel")
	})
	Publish(cross(cur), "fuel.test=5@10")
	uassert.AbortsWithMessage(t, cur, "vietboard: cannot change decimals of fuel.test", func() {
		Define(cross(cur), "fuel.test|fuel|2|VND/liter|Test|Thử|X")
	})
}

func TestAccessControl(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "vietboard: caller is not a publisher", func() {
		Publish(cross(cur), "fuel.ron95v=1@1")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: caller is not a publisher", func() {
		Define(cross(cur), "x.y|fuel|0|u|l|l|s")
	})
	uassert.AbortsWithMessage(t, cur, "vietboard: caller is not the admin", func() {
		AddPublisher(cross(cur), alice)
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	AddPublisher(cross(cur), alice)
	uassert.True(t, IsPublisher(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	res := Publish(cross(cur), "fuel.ron95v=21500@"+itoa64(3*day))
	uassert.Equal(t, "1/0", res)
	uassert.AbortsWithMessage(t, cur, "vietboard: caller is not the admin", func() {
		RemovePublisher(cross(cur), bob)
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	RemovePublisher(cross(cur), alice)
	uassert.False(t, IsPublisher(alice))
	uassert.AbortsWithMessage(t, cur, "vietboard: cannot remove the admin", func() {
		RemovePublisher(cross(cur), admin)
	})
}

func TestWindowRotation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	Define(cross(cur), "fx.rot|fx|0|VND|Rot|Rot|X")
	var b strings.Builder
	total := MaxPoints + 15
	for i := 1; i <= total; i++ {
		b.WriteString("fx.rot=" + itoa64(int64(1000+i)) + "@" + itoa64(int64(i)) + "\n")
	}
	Publish(cross(cur), b.String())
	uassert.Equal(t, total, Seq("fx.rot"))
	info, _ := GetInfo("fx.rot")
	uassert.Equal(t, MaxPoints, info.Kept)
	_, _, gone := ValueAt("fx.rot", 15)
	uassert.False(t, gone)
	v, _, ok := ValueAt("fx.rot", 16)
	uassert.True(t, ok)
	uassert.Equal(t, int64(1016), v)
	v, _, _ = Latest("fx.rot")
	uassert.Equal(t, int64(1000+total), v)
}

func TestRender(t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "# 🇻🇳 VietBoard"))
	uassert.True(t, strings.Contains(home, "Gold premium"))
	uassert.True(t, strings.Contains(home, "+18.43%"))
	uassert.True(t, strings.Contains(home, "Cheapest USD"))
	uassert.True(t, strings.Contains(home, "**BIDV**"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))

	s := Render("s/gold.sjc.bar.sell")
	uassert.True(t, strings.Contains(s, "# 134,900,000 VND/lượng"))
	uassert.True(t, strings.Contains(s, "▼ -6.51%"))

	uassert.True(t, strings.Contains(Render("s/<script>"), "Unknown series"))
	uassert.False(t, strings.Contains(Render("s/<script>"), "<script>"))
	uassert.True(t, strings.Contains(Render("c/gold"), "Gold · Vàng"))
	uassert.True(t, strings.Contains(Render("c/food"), "Unknown category"))
	uassert.True(t, strings.Contains(Render("api"), "`gold.sjc.bar.sell`"))
	uassert.True(t, strings.Contains(Render("about"), "Publishers"))
}

func itoa64(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	if v == 0 {
		return "0"
	}
	s := ""
	for v > 0 {
		s = string(rune('0'+v%10)) + s
		v /= 10
	}
	if neg {
		return "-" + s
	}
	return s
}
