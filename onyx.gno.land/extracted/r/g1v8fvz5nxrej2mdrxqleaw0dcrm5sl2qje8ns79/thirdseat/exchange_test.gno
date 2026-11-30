package thirdseat

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestWithdrawRestoreAndSettle(cur realm, t *testing.T) {
	a := testutils.TestAddress("studio-a")
	b := testutils.TestAddress("studio-b")
	c := testutils.TestAddress("studio-c")
	host := testutils.TestAddress("organizer")
	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateBoard(cross(cur), "Open Studios")
	AddSeat(cross(cur), id, "Clay", a)
	AddSeat(cross(cur), id, "Ink", b)
	AddSeat(cross(cur), id, "Sound", c)
	OpenBoard(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(a))
	Offer(cross(cur), id, 1, 2)
	testing.SetRealm(testing.NewUserRealm(b))
	Offer(cross(cur), id, 2, 3)
	testing.SetRealm(testing.NewUserRealm(c))
	Offer(cross(cur), id, 3, 1)
	Withdraw(cross(cur), id, 3)
	Offer(cross(cur), id, 3, 1)
	testing.SetRealm(testing.NewUserRealm(host))
	before := Snapshot(id)
	uassert.AbortsWithMessage(t, cur, "stale approval", func() { Settle(cross(cur), id, "1,2,3", "1,1,1") })
	if Snapshot(id) != before { t.Fatal("rejected ring changed board state") }
	Settle(cross(cur), id, "1,2,3", "1,1,3")
	if Owner(id, 1) != c || Owner(id, 2) != a || Owner(id, 3) != b { t.Fatal("incorrect rotation") }
	if Wanted(id, 1) != 0 || Wanted(id, 2) != 0 || Wanted(id, 3) != 0 { t.Fatal("offers must be consumed") }
	if Revision(id, 1) != 2 || Revision(id, 2) != 2 || Revision(id, 3) != 4 { t.Fatal("revision mismatch") }
	uassert.AbortsWithMessage(t, cur, "stale approval", func() { Settle(cross(cur), id, "1,2,3", "1,1,3") })
	if !strings.Contains(Snapshot(id), "\"settlements\":1") { t.Fatal("missing settlement receipt") }
}

func TestRosterAuthorityAndRedemption(cur realm, t *testing.T) {
	host := testutils.TestAddress("host")
	a := testutils.TestAddress("first")
	b := testutils.TestAddress("second")
	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateBoard(cross(cur), "Evening")
	AddSeat(cross(cur), id, "Sound", a)
	uassert.AbortsWithMessage(t, cur, "holder already has a seat", func() { AddSeat(cross(cur), id, "Drawing", a) })
	AddSeat(cross(cur), id, "Metal", b)
	testing.SetRealm(testing.NewUserRealm(b))
	uassert.AbortsWithMessage(t, cur, "organizer required", func() { OpenBoard(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "roster has not opened", func() { Redeem(cross(cur), id, 2) })
	testing.SetRealm(testing.NewUserRealm(host))
	OpenBoard(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "roster is sealed", func() { AddSeat(cross(cur), id, "Drawing", host) })
	uassert.AbortsWithMessage(t, cur, "current seat holder required", func() { Offer(cross(cur), id, 1, 2) })
	testing.SetRealm(testing.NewUserRealm(a))
	Offer(cross(cur), id, 1, 2)
	testing.SetRealm(testing.NewUserRealm(b))
	Offer(cross(cur), id, 2, 1)
	Settle(cross(cur), id, "1,2", "1,1")
	uassert.AbortsWithMessage(t, cur, "current seat holder required", func() { Redeem(cross(cur), id, 2) })
	Redeem(cross(cur), id, 1)
	uassert.AbortsWithMessage(t, cur, "seat already checked in", func() { Redeem(cross(cur), id, 1) })
	uassert.AbortsWithMessage(t, cur, "seat already checked in", func() { Offer(cross(cur), id, 1, 2) })
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "destination unavailable", func() { Offer(cross(cur), id, 2, 1) })
	testing.SetRealm(testing.NewUserRealm(host))
	CloseBoard(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "board must be open", func() { Offer(cross(cur), id, 2, 1) })
	Redeem(cross(cur), id, 2)
	if !IsRedeemed(id, 1) || !IsRedeemed(id, 2) { t.Fatal("redemptions missing") }
}
