package susucircle

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// A record follows an address across circles and is never reset by
// refunds: the payment was made, on time or not.
func TestReliabilityAcrossCircles(cur realm, t *testing.T) {
	reset()
	score, _, _, _, started := Reliability(kofi)
	uassert.Equal(t, susu.NoScore, score)
	uassert.Equal(t, 0, started)

	// Circle 1 completes; Kofi pays round 1 on time and round 2 late.
	a := fullCircle(cur, t)
	for _, m := range []address{ama, kofi, esi} {
		deposit(cur, m, a)
	}
	for _, m := range []address{ama, esi} {
		deposit(cur, m, a)
	}
	testing.SkipHeights(pastDeadline)
	deposit(cur, kofi, a)
	// Round 3, all on time.
	for _, m := range []address{ama, kofi, esi} {
		deposit(cur, m, a)
	}
	_, status, _, _, _, _, _ := CircleInfo(a)
	uassert.Equal(t, "completed", status)

	// Circle 2 is cancelled after Kofi pays: still counts as on time.
	b := newFullCircle(cur, t, contribution, yaw, kofi, adjoa)
	deposit(cur, kofi, b)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(yaw))
	Cancel(cross(cur), b)

	// Circle 3 is resolved with Kofi defaulting.
	c := newFullCircle(cur, t, contribution, esi, kofi, ama)
	deposit(cur, esi, c)
	testing.SkipHeights(pastDeadline)
	resolve(cur, esi, c)

	score, onTime, late, defaulted, started := Reliability(kofi)
	uassert.Equal(t, 3, onTime)
	uassert.Equal(t, 1, late)
	uassert.Equal(t, 1, defaulted)
	uassert.Equal(t, 3, started)
	uassert.Equal(t, susu.ReliabilityScore(3, 1, 1), score)
	uassert.Equal(t, 70, score)

	page := Render("u/" + kofi.String())
	for _, w := range []string{
		"## Reliability: 🟡 70%",
		"| 3 | 1 | 1 | 3 |",
		"❌ defaulted in round 1",
	} {
		if !strings.Contains(page, w) {
			t.Errorf("member page is missing %q\n---\n%s", w, page)
		}
	}
}

// Joining is free and says nothing about reliability; only payments do.
func TestNoScoreWithoutPayments(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	CreateCircle(cross(cur), "Waiting", 4, contribution, testRoundMinutes, false)
	testing.SetRealm(testing.NewUserRealm(kofi))
	Join(cross(cur), 1)

	score, _, _, _, started := Reliability(kofi)
	uassert.Equal(t, susu.NoScore, score)
	uassert.Equal(t, 0, started, "the circle has not started")

	page := Render("u/" + kofi.String())
	uassert.True(t, strings.Contains(page, "## Reliability: 🆕 new"), page)
	uassert.True(t, strings.Contains(page, "No payments yet"), page)
	uassert.True(t, strings.Contains(Render("u/"+adjoa.String()), "🆕 new"), "strangers get a page too")
}
