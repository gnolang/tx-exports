package susucircle

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

type createCase struct {
	name         string
	circleName   string
	size         int
	contribution int64
	minutes      int
	want         string // expected abort, "" for success
}

func TestCreateCircle(cur realm, t *testing.T) {
	tests := []createCase{
		{"ok", "Makola traders", 5, 1_000_000, 60, ""},
		{"smallest", "Trio", 3, susu.MinContribution, 60, ""},
		{"largest", "Big family", 12, 2_000_000, 60, ""},
		{"too small", "Pair", 2, 1_000_000, 60, susu.ErrTooFewMembers.Error()},
		{"too big", "Crowd", 13, 1_000_000, 60, susu.ErrTooManyMembers.Error()},
		{"dust", "Dust", 4, 999, 60, susu.ErrContributionTooLow.Error()},
		{"negative", "Minus", 4, -1_000_000, 60, susu.ErrContributionTooLow.Error()},
		{"empty name", "   ", 4, 1_000_000, 60, susu.ErrEmptyName.Error()},
		{"control chars", "a\nb", 4, 1_000_000, 60, susu.ErrInvalidName.Error()},
		{"one-minute rounds", "Demo", 3, 1_000, susu.MinRoundMinutes, ""},
		{"quarterly rounds", "Quarterly", 3, 1_000, susu.MaxRoundMinutes, ""},
		{"no time to pay", "Rush", 3, 1_000, 0, susu.ErrRoundTooShort.Error()},
		{"negative round", "Back", 3, 1_000, -5, susu.ErrRoundTooShort.Error()},
		{"rounds too long", "Forever", 3, 1_000, susu.MaxRoundMinutes + 1, susu.ErrRoundTooLong.Error()},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) { runCreateCase(cur, t, tc) })
	}
}

// Subtest bodies live in functions that take cur, so that
// testing.SetRealm applies to the frame making the crossing call.
func runCreateCase(cur realm, t *testing.T, tc createCase) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	if tc.want != "" {
		uassert.AbortsWithMessage(t, cur, tc.want, func() {
			CreateCircle(cross(cur), tc.circleName, tc.size, tc.contribution, tc.minutes, false)
		})
		uassert.Equal(t, 0, CircleCount())
		return
	}
	id := CreateCircle(cross(cur), tc.circleName, tc.size, tc.contribution, tc.minutes, false)
	uassert.Equal(t, uint64(1), id)
	name, status, size, contribution, round, pot, ok := CircleInfo(id)
	urequire.True(t, ok)
	uassert.Equal(t, tc.circleName, name)
	uassert.Equal(t, "open", status)
	uassert.Equal(t, tc.size, size)
	uassert.Equal(t, tc.contribution, contribution)
	uassert.Equal(t, 0, round)
	uassert.Equal(t, int64(0), pot)
	// The organiser holds seat 1.
	assertMembers(t, Members(id), ama)
}

func TestCreateRejectsCoins(cur realm, t *testing.T) {
	reset()
	withCoins(ugnot(5))
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrUnexpectedSend.Error(), func() {
		CreateCircle(cross(cur), "Gift", 3, 1_000, testRoundMinutes, false)
	})
}

func TestJoinFillsAndStarts(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	id := CreateCircle(cross(cur), "Office susu", 3, 1_000_000, testRoundMinutes, false)

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyMember.Error(), func() { Join(cross(cur), id) })

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(kofi))
	Join(cross(cur), id)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyMember.Error(), func() { Join(cross(cur), id) })

	_, status, _, _, _, _, _ := CircleInfo(id)
	uassert.Equal(t, "open", status)

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(esi))
	Join(cross(cur), id) // last seat: round 1 starts
	_, status, _, _, round, _, _ := CircleInfo(id)
	uassert.Equal(t, "active", status)
	uassert.Equal(t, 1, round)
	assertMembers(t, Members(id), ama, kofi, esi)

	to, ok := NextRecipient(id)
	uassert.True(t, ok)
	uassert.Equal(t, ama, to)

	// A fourth person cannot squeeze in.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(yaw))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotOpen.Error(), func() { Join(cross(cur), id) })
}

func TestJoinErrors(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	id := CreateCircle(cross(cur), "Errors", 3, 1_000, testRoundMinutes, false)

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, "susucircle: no circle with id 42", func() { Join(cross(cur), 42) })

	withCoins(ugnot(1_000))

	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, susu.ErrUnexpectedSend.Error(), func() { Join(cross(cur), id) })
	uassert.Equal(t, 1, len(Members(id)))
}

func TestLeave(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	id := CreateCircle(cross(cur), "Leavers", 4, 1_000, testRoundMinutes, false)
	for _, m := range []address{kofi, esi} {
		withoutCoins()
		testing.SetRealm(testing.NewUserRealm(m))
		Join(cross(cur), id)
	}

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, ErrOrganiserLeave.Error(), func() { Leave(cross(cur), id) })
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(yaw))
	uassert.AbortsWithMessage(t, cur, ErrNotMember.Error(), func() { Leave(cross(cur), id) })

	// Kofi leaves, Esi moves up to seat 2 and Yaw takes seat 3.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(kofi))
	Leave(cross(cur), id)
	assertMembers(t, Members(id), ama, esi)
	uassert.Equal(t, 0, len(circlesOf(kofi)))

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(yaw))
	Join(cross(cur), id)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(adjoa))
	Join(cross(cur), id)
	assertMembers(t, Members(id), ama, esi, yaw, adjoa)

	// Once running, nobody can walk out.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(esi))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotOpen.Error(), func() { Leave(cross(cur), id) })
}

func TestLiveCircleCap(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	for i := 0; i < MaxLiveCircles; i++ {
		CreateCircle(cross(cur), "Spam", 3, 1_000, testRoundMinutes, false)
	}
	uassert.AbortsWithMessage(t, cur, ErrTooManyCircles.Error(), func() {
		CreateCircle(cross(cur), "One too many", 3, 1_000, testRoundMinutes, false)
	})

	withoutCoins()

	testing.SetRealm(testing.NewUserRealm(kofi))
	id := CreateCircle(cross(cur), "Kofi's", 3, 1_000, testRoundMinutes, false)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, ErrTooManyCircles.Error(), func() { Join(cross(cur), id) })

	// Cancelling one frees a slot.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	Cancel(cross(cur), 1)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	Join(cross(cur), id)
}

// Only a wallet signing a direct call may act: a realm in the middle could
// spend the attached coins before calling us (Gno security guide §5.5).
func TestRejectsNonUserCallers(cur realm, t *testing.T) {
	reset()
	id := newFullCircle(cur, t, 1_000, ama, kofi, esi)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/wrapper"))
	testing.SetOriginSend(ugnot(1_000))
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Deposit(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { CreateCircle(cross(cur), "x", 3, 1_000, testRoundMinutes, false) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Join(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Cancel(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { ResolveRound(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Invite(cross(cur), id, yaw) })
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Uninvite(cross(cur), id, yaw) })
	uassert.Equal(t, int64(0), Held())
}

// Members must get copies, never a handle on stored state (§5.1).
func TestViewsReturnCopies(cur realm, t *testing.T) {
	reset()
	id := newFullCircle(cur, t, 1_000, ama, kofi, esi)
	got := Members(id)
	got[0] = yaw
	assertMembers(t, Members(id), ama, kofi, esi)
}
