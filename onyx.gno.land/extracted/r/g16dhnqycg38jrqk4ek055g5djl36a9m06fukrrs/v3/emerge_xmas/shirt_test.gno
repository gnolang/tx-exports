package emerge_xmas

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	ann, bob, cat = testutils.TestAddress("ann"), testutils.TestAddress("bob"), testutils.TestAddress("cat")
	played        = map[address]int{ann: 10, bob: 0}
)

func setup() {
	now = func() int64 { return opens + 3600 }
	matchesOf = func(a address) (int, bool) { n, ok := played[a]; return n, ok }
}

func TestShirt(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(ann))
	uassert.AbortsWithMessage(t, cur, ErrNoCheck.Error(), func() { Claim(cross(cur)) })
	CheckIn(cross(cur))
	uassert.AbortsWithMessage(t, cur, ErrPlay.Error(), func() { Claim(cross(cur)) })
	played[ann] = 12 // two matches is not enough
	uassert.AbortsWithMessage(t, cur, ErrPlay.Error(), func() { Claim(cross(cur)) })
	played[ann] = 13
	uassert.Equal(t, 1, Claim(cross(cur)))
	uassert.True(t, Has(ann))
	uassert.Equal(t, 1, ShirtNumber(ann))
	uassert.AbortsWithMessage(t, cur, ErrHave.Error(), func() { Claim(cross(cur)) })
	CheckIn(cross(cur)) // harmless once you have it
	uassert.True(t, strings.Contains(StatusJSON(ann.String()), `"number":1`))

	// bob checks in with no matches yet; old matches never count, only the ones after checking in
	testing.SetRealm(testing.NewUserRealm(bob))
	CheckIn(cross(cur))
	played[bob] = 3
	uassert.Equal(t, 2, Claim(cross(cur)))
	uassert.Equal(t, 2, Count())

	// no Emerge profile: no check-in
	testing.SetRealm(testing.NewUserRealm(cat))
	uassert.AbortsWithMessage(t, cur, ErrProfile.Error(), func() { CheckIn(cross(cur)) })
	uassert.True(t, strings.Contains(Render(""), "| 2 | "+bob.String()))
}

func TestOnlyDuringTheEvent(cur realm, t *testing.T) {
	setup()
	now = func() int64 { return opens - 1 }
	testing.SetRealm(testing.NewUserRealm(cat))
	uassert.AbortsWithMessage(t, cur, ErrClosed.Error(), func() { CheckIn(cross(cur)) })
	uassert.True(t, strings.Contains(Render(""), "Opens 21 December 2026"))
	now = func() int64 { return closes }
	uassert.AbortsWithMessage(t, cur, ErrClosed.Error(), func() { Claim(cross(cur)) })
	uassert.True(t, strings.Contains(Render(""), "Over"))
	uassert.True(t, strings.Contains(StatusJSON(cat.String()), `"open":false`))
}

func TestReadsEmergeProfiles(t *testing.T) {
	n, ok := parseMatches(`{"exists":true,"address":"g1x","matches":27,"wins":3}`)
	uassert.True(t, ok)
	uassert.Equal(t, 27, n)
	_, ok = parseMatches(`{"exists":false,"rating":1000}`)
	uassert.False(t, ok)
	// the real Emerge realm answers for a stranger: no profile
	_, ok = parseMatches(emergeProfile(cat))
	uassert.False(t, ok)
}
