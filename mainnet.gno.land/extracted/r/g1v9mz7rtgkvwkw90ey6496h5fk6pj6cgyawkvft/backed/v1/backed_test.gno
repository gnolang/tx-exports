package backed

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	registry "gno.land/r/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// reset clears the board. The registry is another realm and keeps its
// experiments, so the tests use the ids that Register returns.
func reset() {
	claims = avl.NewTree()
	lastID = 0
}

// Note: testing.SetRealm applies to the frame that calls it, so the tests call
// it directly instead of through a helper.

// A plan with a 15% target and 3,800 exposures per arm.
func plan(cur realm) uint64 {
	return registry.Register(cross(cur), "Short signup page vs current page", "A shorter signup page gets more visitors to finish signing up.", "signup_completed", "Current page", "Short page", "increase", "15", 3800)
}

func TestOnlyTheExperimentOwnerCanPost(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	exp := plan(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the owner of experiment", func() {
		Post(cross(cur), exp, "The short page wins")
	})
	uassert.Equal(t, 0, Count())

	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), exp, "The short page wins")
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, exp, ExperimentOf(id))
	uassert.Equal(t, 1, Count())
}

func TestUnknownExperimentIsRefused(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not found", func() {
		Post(cross(cur), 999999, "A claim about nothing")
	})
	uassert.Equal(t, 0, Count())
}

func TestStandingFollowsTheRegistry(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	// met: +20% against a 15% target, full sample
	met := plan(cur)
	c1 := Post(cross(cur), met, "The short page lifts signups by at least 15%")
	uassert.Equal(t, Waiting, Standing(c1), "no verdict before the experiment is closed")
	uassert.False(t, IsBacked(c1))
	registry.AddReport(cross(cur), met, 4000, 700, 4000, 840, "dashboard")
	uassert.Equal(t, Waiting, Standing(c1), "a good-looking report is not a verdict")
	registry.Close(cross(cur), met)
	uassert.Equal(t, Backed, Standing(c1))
	uassert.True(t, IsBacked(c1))

	// missed: +12% against a 15% target
	missed := plan(cur)
	c2 := Post(cross(cur), missed, "Same claim, weaker result")
	registry.AddReport(cross(cur), missed, 4000, 700, 4000, 784, "dashboard")
	registry.Close(cross(cur), missed)
	uassert.Equal(t, Unbacked, Standing(c2))

	// inconclusive: a large lift on too small a sample
	short := plan(cur)
	c3 := Post(cross(cur), short, "Same claim, stopped early")
	registry.AddReport(cross(cur), short, 1500, 150, 1500, 300, "dashboard")
	registry.Close(cross(cur), short)
	uassert.Equal(t, Unbacked, Standing(c3), "a big lift on a short sample backs nothing")
	uassert.False(t, IsBacked(c3))
}

func TestPostRejectsBadText(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	exp := plan(cur)
	uassert.AbortsWithMessage(t, cur, "the claim is empty", func() {
		Post(cross(cur), exp, "")
	})
	uassert.AbortsContains(t, cur, "longer than 200 bytes", func() {
		Post(cross(cur), exp, strings.Repeat("x", 201))
	})
	uassert.AbortsContains(t, cur, "single line", func() {
		Post(cross(cur), exp, "line one\nline two")
	})
	uassert.Equal(t, 0, Count())
	Post(cross(cur), exp, strings.Repeat("x", 200))
	uassert.Equal(t, 1, Count())
}

func TestUnknownClaim(cur realm, t *testing.T) {
	reset()
	uassert.PanicsWithMessage(t, cur, "claim 7 not found", func() {
		Standing(7)
	})
}

func TestBoardLimit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	exp := plan(cur)
	for i := 0; i < MaxClaims; i++ {
		Post(cross(cur), exp, "claim")
	}
	uassert.AbortsWithMessage(t, cur, "the board is full", func() {
		Post(cross(cur), exp, "one too many")
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "None yet."))

	testing.SetRealm(testing.NewUserRealm(alice))
	met := plan(cur)
	Post(cross(cur), met, "The short page lifts signups by at least 15%")
	open := plan(cur)
	Post(cross(cur), open, "Bad | cell <b>x</b> [link](https://example.com)")
	registry.AddReport(cross(cur), met, 4000, 700, 4000, 840, "dashboard")
	registry.Close(cross(cur), met)

	page := Render("")
	uassert.True(t, strings.Contains(page, "| +20.00% | Target met | **Backed** |"), "the met experiment backs its claim")
	uassert.True(t, strings.Contains(page, "| n/a | Still open | Waiting |"), "an open experiment backs nothing yet")
	uassert.True(t, strings.Contains(page, "/dokimi/v1:"+itoa(met)+")"), "links to the Dokimi experiment")
	uassert.False(t, strings.Contains(page, "<b>x</b>"), "raw HTML is escaped")
	uassert.False(t, strings.Contains(page, "Bad | cell"), "a pipe cannot break the table")
	uassert.False(t, strings.Contains(page, "[link](https://example.com)"), "a link cannot be injected")
	uassert.True(t, strings.Contains(page, "<gno-form exec=\"Post\">"))
	uassert.False(t, strings.Contains(page, "type=\"number\""), "forms use text inputs")
}

func itoa(n uint64) string {
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
