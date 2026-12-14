package kinlock

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestRemoveMember(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)

	testing.SetRealm(testing.NewUserRealm(mom))
	rid := ProposeRemove(cross(cur), id, son)

	// The member being removed can neither approve nor veto.
	testing.SetRealm(testing.NewUserRealm(son))
	uassert.AbortsWithMessage(t, cur, "you cannot approve this request", func() {
		Approve(cross(cur), id, rid)
	})
	uassert.AbortsWithMessage(t, cur, "cannot veto your own removal", func() {
		Veto(cross(cur), id, rid)
	})
	pending := RequestWithdraw(cross(cur), id, 50*gnotU, "before I'm kicked")

	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid)
	Approve(cross(cur), id, pending)
	testing.SkipHeights(37) // demo gov cool-off is 3 minutes
	Execute(cross(cur), id, rid)

	uassert.Equal(t, 2, activeMemberCount(c))
	_, ok := memberOf(c, son)
	uassert.False(t, ok)
	uassert.Equal(t, 0, len(CirclesOf(son)))
	// A removed member's pending request can no longer pay out.
	uassert.AbortsWithMessage(t, cur, "requester is no longer a member", func() {
		Execute(cross(cur), id, pending)
	})
	testing.SetRealm(testing.NewUserRealm(son))
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		RequestWithdraw(cross(cur), id, 1*gnotU, "still here?")
	})
}

// Lost phone: the son's membership moves to a new wallet, and payouts follow.
func TestChangeAddress(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	newPhone := testutils.TestAddress("son-new-phone")

	testing.SetRealm(testing.NewUserRealm(son))
	pending := RequestWithdraw(cross(cur), id, 20*gnotU, "rent")

	testing.SetRealm(testing.NewUserRealm(mom))
	rid := ProposeChangeAddress(cross(cur), id, son, newPhone)
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid)
	Approve(cross(cur), id, pending)
	testing.SkipHeights(37)
	uassert.AbortsWithMessage(t, cur, "cool-off not over", func() {
		Execute(cross(cur), id, rid)
	})
	testing.SkipHeights(25) // address change waits 5 minutes
	Execute(cross(cur), id, rid)

	_, ok := memberOf(c, son)
	uassert.False(t, ok, "old wallet is no longer a member")
	m, ok := memberOf(c, newPhone)
	uassert.True(t, ok)
	uassert.Equal(t, "son", m.Handle)

	// The pending request now pays the new wallet, never the old one.
	oldBefore := ugnotOf(son)
	Execute(cross(cur), id, pending)
	uassert.Equal(t, int64(20*gnotU), ugnotOf(newPhone))
	uassert.Equal(t, oldBefore, ugnotOf(son))
}

// A scammer talks mom into "moving son to his new wallet"; the real son vetoes.
func TestChangeAddressVetoedByOldWallet(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(mom))
	rid := ProposeChangeAddress(cross(cur), id, son, scammer)
	testing.SetRealm(testing.NewUserRealm(son))
	Veto(cross(cur), id, rid)
	testing.SkipHeights(100)
	testing.SetRealm(testing.NewUserRealm(dad))
	uassert.AbortsWithMessage(t, cur, "request is not pending", func() {
		Execute(cross(cur), id, rid)
	})
}

func TestPolicyChange(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)

	// Tightening: limit 1 GNOT, waits the 3-minute governance cool-off.
	testing.SetRealm(testing.NewUserRealm(mom))
	tight := ProposePolicy(cross(cur), id, 1*gnotU, 2*gnotU, 2, 120, 180, 300, 600, 600)
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, tight)
	testing.SetRealm(testing.NewUserRealm(son))
	Approve(cross(cur), id, tight)
	testing.SkipHeights(37)
	Execute(cross(cur), id, tight)
	uassert.Equal(t, int64(1*gnotU), c.Policy.SmallLimit)
	uassert.Equal(t, 2, c.Policy.ApprovalsRequired)

	// Loosening waits the longer 5-minute cool-off.
	testing.SetRealm(testing.NewUserRealm(mom))
	loose := ProposePolicy(cross(cur), id, 50*gnotU, 50*gnotU, 1, 120, 180, 300, 600, 600)
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, loose)
	testing.SetRealm(testing.NewUserRealm(son))
	Approve(cross(cur), id, loose)
	testing.SkipHeights(37)
	uassert.AbortsWithMessage(t, cur, "cool-off not over", func() {
		Execute(cross(cur), id, loose)
	})
	testing.SkipHeights(25)
	Execute(cross(cur), id, loose)
	uassert.Equal(t, int64(50*gnotU), c.Policy.SmallLimit)

	testing.SetRealm(testing.NewUserRealm(mom))
	uassert.AbortsWithMessage(t, cur, "daily cap must be at least the small limit", func() {
		ProposePolicy(cross(cur), id, 10, 5, 1, 120, 180, 300, 600, 600)
	})
}

func TestUnfreezeAndFrozenGovernance(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	testing.SetRealm(testing.NewUserRealm(mom))
	uassert.AbortsWithMessage(t, cur, "circle is not frozen", func() {
		ProposeUnfreeze(cross(cur), id)
	})
	change := ProposeChangeAddress(cross(cur), id, son, scammer)
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, change)
	Freeze(cross(cur), id)

	// While frozen, a wallet change can't go through even after its cool-off.
	testing.SkipHeights(61)
	uassert.AbortsWithMessage(t, cur, "circle is frozen", func() {
		Execute(cross(cur), id, change)
	})

	testing.SetRealm(testing.NewUserRealm(son))
	Veto(cross(cur), id, change)
	un := ProposeUnfreeze(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(mom))
	Approve(cross(cur), id, un)
	Execute(cross(cur), id, un)
	uassert.False(t, c.Frozen(nowForTest()))
}
