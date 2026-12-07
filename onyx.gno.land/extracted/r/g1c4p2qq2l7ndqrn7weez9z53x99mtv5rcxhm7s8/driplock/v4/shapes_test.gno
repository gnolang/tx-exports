package driplock

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Ease-in is slow first: a quarter of the way in, one sixteenth has vested.
func TestEaseInStream(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1600)
	id := CreateCoinStreamShaped(cross(cur), bob, "ease-in", 0, 400, 0, 0)
	testing.SetOriginSend(nil)

	info, _ := GetStream(id)
	uassert.Equal(t, "ease-in", info.Shape)
	uassert.True(t, strings.Contains(Render("1"), "slowly at first"))

	sec(100)
	info, _ = GetStream(id)
	uassert.Equal(t, int64(100), info.Vested) // 1600 * (100/400)^2

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(100), Withdraw(cross(cur), id))
	sec(300) // past the end
	uassert.Equal(t, int64(1500), Withdraw(cross(cur), id))
	info, _ = GetStream(id)
	uassert.Equal(t, int64(1600), info.Withdrawn)
}

// Ease-out is fast first: a quarter of the way in, seven sixteenths have vested.
func TestEaseOutStream(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1600)
	id := CreateCoinStreamShaped(cross(cur), bob, "ease-out", 0, 400, 0, 0)
	testing.SetOriginSend(nil)
	uassert.True(t, strings.Contains(Render("1"), "fast at first"))
	sec(100)
	info, _ := GetStream(id)
	uassert.Equal(t, int64(700), info.Vested) // 1600 - 1600 * (300/400)^2
	uassert.Equal(t, "ease-out", info.Shape)
}

// Cancelling an ease-in stream refunds more than a linear one would: the
// sender gets back whatever the curve has not yet vested.
func TestCancelFollowsTheCurve(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1600)
	id := CreateCoinStreamShaped(cross(cur), bob, "ease-in", 0, 400, 0, 400)
	testing.SetOriginSend(nil)
	sec(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(1500), Cancel(cross(cur), id)) // 1600 - 100 vested
	info, _ := GetStream(id)
	uassert.Equal(t, int64(100), info.Vested)
	uassert.Equal(t, int64(1500), info.Refunded)
}

func TestShapedStepsReadTheCurveAtSteps(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1600)
	id := CreateCoinStreamShaped(cross(cur), bob, "ease-in", 0, 400, 200, 0)
	testing.SetOriginSend(nil)
	sec(195) // before the first step: nothing yet
	info, _ := GetStream(id)
	uassert.Equal(t, int64(0), info.Vested)
	sec(10) // the first step: half the time, a quarter of the amount
	info, _ = GetStream(id)
	uassert.Equal(t, int64(400), info.Vested)
}

func TestTrancheStream(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	// 10% after 100 s, 30% after 200 s, the last 70% after 300 s.
	id := CreateCoinStreamTranches(cross(cur), bob, "100,200,300", "1000,2000,7000", 0, 0)
	testing.SetOriginSend(nil)

	info, _ := GetStream(id)
	uassert.Equal(t, "tranches", info.Shape)
	uassert.Equal(t, int64(0), info.Vested)
	page := Render("1")
	uassert.True(t, strings.Contains(page, "3 tranches"))

	sec(100)
	info, _ = GetStream(id)
	uassert.Equal(t, int64(100), info.Vested)
	sec(100)
	info, _ = GetStream(id)
	uassert.Equal(t, int64(300), info.Vested)

	testing.SetRealm(testing.NewUserRealm(bob))
	sec(100)
	uassert.Equal(t, int64(1000), Withdraw(cross(cur), id))
}

func TestTrancheRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	uassert.AbortsWithMessage(t, cur, "driplock: offsets and shares must be non-empty lists of the same length",
		func() { CreateCoinStreamTranches(cross(cur), bob, "100,200", "10000", 0, 0) })
	uassert.AbortsWithMessage(t, cur, "driplock: offsets #1 must be a positive integer",
		func() { CreateCoinStreamTranches(cross(cur), bob, "x,200", "5000,5000", 0, 0) })
	uassert.AbortsWithMessage(t, cur, "driplock: schedule: tranches need 1 to 24 entries, offsets rising and ending at the duration, shares positive and adding up to 10000",
		func() { CreateCoinStreamTranches(cross(cur), bob, "100,200", "5000,4000", 0, 0) })
	uassert.AbortsWithMessage(t, cur, "driplock: schedule: tranches need 1 to 24 entries, offsets rising and ending at the duration, shares positive and adding up to 10000",
		func() { CreateCoinStreamTranches(cross(cur), bob, "200,100", "5000,5000", 0, 0) })
	uassert.AbortsWithMessage(t, cur, "driplock: cliff must be between 0 and the duration",
		func() { CreateCoinStreamTranches(cross(cur), bob, "100,200", "5000,5000", 300, 0) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, 0, StreamCount())
}

func TestShapeNameValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	msg := "driplock: shape must be linear, ease-in or ease-out (use the Tranches functions for tranches)"
	uassert.AbortsWithMessage(t, cur, msg, func() { CreateCoinStreamShaped(cross(cur), bob, "tranches", 0, 100, 0, 0) })
	uassert.AbortsWithMessage(t, cur, msg, func() { CreateCoinStreamShaped(cross(cur), bob, "zigzag", 0, 100, 0, 0) })
	testing.SetOriginSend(nil)
	// "" and "linear" are the ordinary stream.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	id := CreateCoinStreamShaped(cross(cur), bob, "", 0, 100, 0, 0)
	testing.SetOriginSend(nil)
	info, _ := GetStream(id)
	uassert.Equal(t, "linear", info.Shape)
}

func TestDashboardJSONCarriesShape(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	CreateCoinStreamTranches(cross(cur), bob, "100,300", "2500,7500", 0, 0)
	testing.SetOriginSend(nil)
	j := DashboardJSON(bob.String())
	uassert.True(t, strings.Contains(j, `"shape":"tranches"`))
	uassert.True(t, strings.Contains(j, `"tranches":[[100,2500],[300,10000]]`))
}

// Every shape draws a chart with no failures, before, during and after.
func TestShapedPagesRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(3000)
	CreateCoinStreamShaped(cross(cur), bob, "ease-in", 100, 1000, 0, 100)
	testing.SetOriginSend(nil)
	fund(1000)
	CreateCoinStreamShaped(cross(cur), bob, "ease-out", 0, 1000, 250, 0)
	testing.SetOriginSend(nil)
	fund(1000)
	CreateCoinStreamTranches(cross(cur), bob, "300,600,900", "3000,3000,4000", 0, 0)
	testing.SetOriginSend(nil)
	for _, secs := range []int64{0, 150, 400, 2000} {
		sec(secs)
		for _, id := range []string{"1", "2", "3"} {
			svg := chartOf(t, Render(id), "unlock schedule")
			uassert.True(t, strings.HasPrefix(svg, "<svg"))
		}
	}
}

// Curved and tranche streams draw their real shape: many points for a curve,
// a jump at every tranche.
func TestShapedChartsDrawTheShape(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	CreateCoinStreamShaped(cross(cur), bob, "ease-in", 0, 1000, 0, 0)
	testing.SetOriginSend(nil)
	fund(1000)
	CreateCoinStreamTranches(cross(cur), bob, "500,1000", "5000,5000", 0, 0)
	testing.SetOriginSend(nil)

	curve := curveOf(chartOf(t, Render("1"), "unlock schedule"))
	uassert.True(t, len(curve) > 60, "a smooth curve has many points")
	steps := curveOf(chartOf(t, Render("2"), "unlock schedule"))
	// start, the two sides of tranche 1, the two sides of tranche 2, end
	// (the last tranche sits on the end, so its far side collapses).
	uassert.True(t, len(steps) >= 5 && len(steps) <= 7, "tranches draw as steps")
}

// The "now" label steps below "sender can cancel" instead of printing on it.
func TestNowLabelClearsCancelLabel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(1000)
	CreateCoinStreamFor(cross(cur), bob, 0, 1000*day, 0, 500*day)
	testing.SetOriginSend(nil)
	sec(10 * day) // very early: the now line sits inside the cancel label
	svg := chartOf(t, Render("1"), "unlock schedule")
	i := strings.Index(svg, ">now<")
	uassert.True(t, i > 0)
	tag := svg[strings.LastIndex(svg[:i], "<text"):i]
	uassert.True(t, strings.Contains(tag, `y="64"`), "now moved to the third row: "+tag)
}
