package example

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/v5"
)

const hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

func TestRenderWithoutData(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "# Footfall example realm"))
	uassert.True(t, strings.Contains(out, "Footfall: no data yet"))
}

func TestRenderWithData(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(footfall.Admin))
	p := "gno.land/r/gnoland/wugnot"
	footfall.Register(cross(cur), "onyx", p)
	for i, mau := range []int64{20, 35, 30} {
		h := int64(i*10 + 1)
		footfall.Attest(cross(cur), "onyx", p, h, h+5, "2026-12-15", 100, 50, 10, mau, 40, mau-1, 800, 300, 90,
			"Deposit:60:40", "footfall/0.2.0", hash)
	}
	out := Render("")
	uassert.True(t, strings.Contains(out, "Footfall: **30** monthly active (**29** organic)"))
	uassert.True(t, strings.Contains(out, "`▁█▅ 30`"))
}

func TestVisit(cur realm, t *testing.T) {
	before := visits
	Visit(cross(cur))
	Visit(cross(cur))
	uassert.Equal(t, before+2, visits)
	want := "Visits recorded by `Visit`: " + strconv.FormatInt(before+2, 10)
	uassert.True(t, strings.Contains(Render(""), want))
}

// wugnot and this realm are read on the network the page runs on, so the page
// has data on mainnet as well as on the testnet.
func TestTracksTheHomeNetwork(t *testing.T) {
	uassert.Equal(t, footfall.HomeNetwork, tracked[0][0])
	uassert.Equal(t, footfall.HomeNetwork, tracked[3][0])
	uassert.Equal(t, self, tracked[3][1])
}

func TestSparkline(t *testing.T) {
	uassert.Equal(t, "", sparkline(nil))
	uassert.Equal(t, "▁▆▃█ 24", sparkline([]int64{10, 20, 15, 24}))
}
