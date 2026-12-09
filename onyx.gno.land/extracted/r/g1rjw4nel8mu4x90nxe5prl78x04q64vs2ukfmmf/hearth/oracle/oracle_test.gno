package oracle

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	admin  = address("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")
	feeder = testutils.TestAddress("feeder")
	rando  = testutils.TestAddress("rando")
)

func TestFeeders(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsContains(t, cur, "unauthorized", func() { SetPrice(cross(cur), "ugnot", 1) })

	testing.SetRealm(testing.NewUserRealm(admin))
	SetPrice(cross(cur), "ugnot", 3_800_000)
	AddFeeder(cross(cur), feeder)

	testing.SetRealm(testing.NewUserRealm(feeder))
	SetPrices(cross(cur), "a=100000000, b=250000000")
	p, _, ok := GetPrice("b")
	uassert.True(t, ok)
	uassert.Equal(t, int64(250_000_000), p)
	uassert.AbortsContains(t, cur, "positive", func() { SetPrice(cross(cur), "a", 0) })
	uassert.AbortsContains(t, cur, "malformed", func() { SetPrices(cross(cur), "a100") })

	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveFeeder(cross(cur), feeder)
	testing.SetRealm(testing.NewUserRealm(feeder))
	uassert.AbortsContains(t, cur, "unauthorized", func() { SetPrice(cross(cur), "a", 1) })
}

func TestHistoryAndStaleness(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	for i := 1; i <= historySize+5; i++ {
		SetPrice(cross(cur), "h", int64(i))
	}
	h := HistoryJSON("h")
	uassert.Equal(t, historySize, strings.Count(h, "],[")+1)
	uassert.Equal(t, int64(historySize+5), MustGetFresh("h", 0))

	testing.SkipHeights(1000) // ~5000s
	uassert.PanicsContains(t, cur, "stale", func() { MustGetFresh("h", 60) })
	uassert.PanicsContains(t, cur, "no price", func() { MustGetFresh("missing", 0) })
	uassert.True(t, strings.Contains(Render(""), "Hearth price oracle"))
	uassert.Equal(t, "$1.2345", FormatPrice(123_450_000))
}
