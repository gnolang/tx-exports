package kinlock

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	mom     = testutils.TestAddress("mom")
	dad     = testutils.TestAddress("dad")
	son     = testutils.TestAddress("son")
	scammer = testutils.TestAddress("scammer")
)

const gnotU = 1_000_000

func ugnotOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

// fund credits a circle as if a deposit happened. Deposit itself requires a
// direct user transaction, which only filetests can simulate; see
// filetests/z1_deposit_filetest.gno.
func fund(circleID uint64, amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", amount}})
	c := mustCircle(circleID)
	c.Balance += amount
	totalBalance += amount
}

// family creates a demo circle with mom (admin), dad and son, funded with 100 GNOT.
func family(cur realm) uint64 {
	testing.SetRealm(testing.NewUserRealm(mom))
	id := CreateCircle(cross(cur), "Sharma family", "mom", "demo")
	InviteMember(cross(cur), id, dad, "dad")
	InviteMember(cross(cur), id, son, "son")
	testing.SetRealm(testing.NewUserRealm(dad))
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(son))
	Join(cross(cur), id)
	fund(id, 100*gnotU)
	return id
}

func TestCreateAndJoin(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	uassert.Equal(t, 3, activeMemberCount(c))
	uassert.Equal(t, int64(100*gnotU), c.Balance)
	m, ok := memberOf(c, mom)
	uassert.True(t, ok)
	uassert.Equal(t, "admin", m.Role.String())
	uassert.True(t, auditSumsMatch())
	uassert.True(t, strings.Contains(Render("c/"+idStr(id)), "@son"))
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mom))
	uassert.AbortsWithMessage(t, cur, "invalid handle: use 1-32 of a-z 0-9 - _", func() {
		CreateCircle(cross(cur), "Fam", "Mom*", "demo")
	})
	uassert.AbortsWithMessage(t, cur, "invalid circle name", func() {
		CreateCircle(cross(cur), "[click](evil)", "mom", "demo")
	})
	uassert.AbortsWithMessage(t, cur, "unknown preset: use default or demo", func() {
		CreateCircle(cross(cur), "Fam", "mom", "yolo")
	})
	uassert.AbortsWithMessage(t, cur, "daily cap must be at least the small limit", func() {
		CreateCircleCustom(cross(cur), "Fam", "mom", 10, 5, 1, 60, 60, 60, 600, 600)
	})
}

// Story 2: a scammer with only a cloned voice can't take money or join.
func TestScammerCannotAct(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(scammer))
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		RequestWithdraw(cross(cur), id, 50*gnotU, "urgent, don't tell dad")
	})
	uassert.AbortsWithMessage(t, cur, "no invite for this address", func() {
		Join(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		InviteMember(cross(cur), id, scammer, "son2")
	})
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		StartCheck(cross(cur), id, son)
	})
	uassert.Equal(t, int64(0), ugnotOf(scammer))
}

func TestFastPath(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	before := ugnotOf(son)
	testing.SetRealm(testing.NewUserRealm(son))
	r1 := RequestWithdraw(cross(cur), id, 5*gnotU, "books")
	uassert.Equal(t, StatusExecuted.String(), mustRequest(c, r1).Status.String())
	uassert.Equal(t, before+5*gnotU, ugnotOf(son))

	RequestWithdraw(cross(cur), id, 5*gnotU, "bus pass") // reaches daily cap exactly
	r3 := RequestWithdraw(cross(cur), id, 1*gnotU, "snacks")
	uassert.Equal(t, StatusPending.String(), mustRequest(c, r3).Status.String(), "over the cap must wait")
	uassert.Equal(t, int64(90*gnotU), c.Balance)

	// A new window opens after 24h.
	testing.SkipHeights(24 * 60 * 12)
	r4 := RequestWithdraw(cross(cur), id, 1*gnotU, "snacks")
	uassert.Equal(t, StatusExecuted.String(), mustRequest(c, r4).Status.String())
	uassert.True(t, auditSumsMatch(), "circle balances must add up to the tracked total")
}

// Story 3: a real emergency is paid after co-approval and cool-off.
func TestRealEmergency(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	before := ugnotOf(son)

	testing.SetRealm(testing.NewUserRealm(son))
	rid := RequestWithdraw(cross(cur), id, 50*gnotU, "hospital deposit")
	uassert.AbortsWithMessage(t, cur, "cannot approve your own request", func() {
		Approve(cross(cur), id, rid)
	})
	uassert.AbortsWithMessage(t, cur, "cool-off not over", func() {
		Execute(cross(cur), id, rid)
	})

	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid)
	uassert.AbortsWithMessage(t, cur, "already approved", func() {
		Approve(cross(cur), id, rid)
	})
	uassert.AbortsWithMessage(t, cur, "cool-off not over", func() {
		Execute(cross(cur), id, rid)
	})

	testing.SkipHeights(25)                     // demo cool-off is 2 minutes
	testing.SetRealm(testing.NewUserRealm(mom)) // anyone may execute; payee is still the son
	Execute(cross(cur), id, rid)
	uassert.Equal(t, before+50*gnotU, ugnotOf(son))
	uassert.Equal(t, int64(0), ugnotOf(mom))
	uassert.Equal(t, int64(50*gnotU), c.Balance)
	uassert.AbortsWithMessage(t, cur, "request is not pending", func() {
		Execute(cross(cur), id, rid)
	})
}

func TestNeedsApproval(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(son))
	rid := RequestWithdraw(cross(cur), id, 50*gnotU, "laptop")
	testing.SkipHeights(25)
	uassert.AbortsWithMessage(t, cur, "not enough approvals", func() {
		Execute(cross(cur), id, rid)
	})
}

func TestVetoAndCancel(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(son))
	r1 := RequestWithdraw(cross(cur), id, 50*gnotU, "crypto opportunity")
	r2 := RequestWithdraw(cross(cur), id, 40*gnotU, "oops")
	testing.SetRealm(testing.NewUserRealm(dad))
	Veto(cross(cur), id, r1)
	uassert.AbortsWithMessage(t, cur, "only the requester can cancel", func() {
		Cancel(cross(cur), id, r2)
	})
	testing.SetRealm(testing.NewUserRealm(mom))
	uassert.AbortsWithMessage(t, cur, "request is not pending", func() {
		Approve(cross(cur), id, r1)
	})
	testing.SetRealm(testing.NewUserRealm(son))
	Cancel(cross(cur), id, r2)
	testing.SkipHeights(25)
	uassert.AbortsWithMessage(t, cur, "request is not pending", func() {
		Execute(cross(cur), id, r1)
	})
	uassert.Equal(t, int64(100*gnotU), mustCircle(id).Balance)
}

func TestRequestExpires(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(son))
	rid := RequestWithdraw(cross(cur), id, 50*gnotU, "late")
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid)
	testing.SkipHeights(8 * 24 * 60 * 12) // 8 days
	uassert.AbortsWithMessage(t, cur, "request expired", func() {
		Execute(cross(cur), id, rid)
	})
}

// Story 4: any member can freeze all payouts, including fast ones.
func TestFreeze(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	testing.SetRealm(testing.NewUserRealm(son))
	rid := RequestWithdraw(cross(cur), id, 50*gnotU, "stolen key?")
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid)
	testing.SetRealm(testing.NewUserRealm(mom))
	Freeze(cross(cur), id)
	testing.SkipHeights(25)
	uassert.AbortsWithMessage(t, cur, "circle is frozen", func() {
		Execute(cross(cur), id, rid)
	})
	testing.SetRealm(testing.NewUserRealm(son))
	small := RequestWithdraw(cross(cur), id, 1*gnotU, "small")
	uassert.Equal(t, StatusPending.String(), mustRequest(c, small).Status.String(), "fast path is off while frozen")
	uassert.True(t, strings.Contains(Render("c/"+idStr(id)), "FROZEN"))

	testing.SkipHeights(10 * 12) // demo freeze lasts 10 minutes
	Execute(cross(cur), id, rid)
	uassert.Equal(t, int64(50*gnotU), c.Balance)
}

// Story 1: "prove it's you".
func TestCheck(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	testing.SetRealm(testing.NewUserRealm(mom))
	chk := StartCheck(cross(cur), id, son)
	uassert.Equal(t, CheckPending.String(), mustCheck(c, chk).StatusAt(nowForTest()).String())

	testing.SetRealm(testing.NewUserRealm(scammer))
	uassert.AbortsWithMessage(t, cur, "only the person being checked can confirm", func() {
		ConfirmCheck(cross(cur), id, chk)
	})
	testing.SetRealm(testing.NewUserRealm(dad))
	uassert.AbortsWithMessage(t, cur, "only the person being checked can confirm", func() {
		ConfirmCheck(cross(cur), id, chk)
	})
	testing.SetRealm(testing.NewUserRealm(son))
	ConfirmCheck(cross(cur), id, chk)
	uassert.Equal(t, CheckConfirmed.String(), mustCheck(c, chk).StatusAt(nowForTest()).String())

	// A check nobody answers expires: the caller was not the son.
	testing.SetRealm(testing.NewUserRealm(mom))
	chk2 := StartCheck(cross(cur), id, son)
	testing.SkipHeights(11 * 12)
	uassert.Equal(t, CheckExpired.String(), mustCheck(c, chk2).StatusAt(nowForTest()).String())
	testing.SetRealm(testing.NewUserRealm(son))
	uassert.AbortsWithMessage(t, cur, "check expired", func() {
		ConfirmCheck(cross(cur), id, chk2)
	})
}

// After setup, adding a member needs approval and a cool-off, and can be vetoed.
func TestAddMemberAfterSetup(cur realm, t *testing.T) {
	id := family(cur)
	c := mustCircle(id)
	testing.SetRealm(testing.NewUserRealm(mom))
	EndSetup(cross(cur), id)

	// The scammer convinced mom to add "son's new wallet".
	rid := InviteMember(cross(cur), id, scammer, "son-new")
	testing.SetRealm(testing.NewUserRealm(scammer))
	uassert.AbortsWithMessage(t, cur, "invite is waiting for approval", func() {
		Join(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(dad))
	Veto(cross(cur), id, rid)
	testing.SetRealm(testing.NewUserRealm(scammer))
	uassert.AbortsWithMessage(t, cur, "no invite for this address", func() {
		Join(cross(cur), id)
	})

	// A legitimate new member: approved, waits the governance cool-off, joins.
	aunt := testutils.TestAddress("aunt")
	testing.SetRealm(testing.NewUserRealm(mom))
	rid2 := InviteMember(cross(cur), id, aunt, "aunt")
	testing.SetRealm(testing.NewUserRealm(dad))
	Approve(cross(cur), id, rid2)
	testing.SkipHeights(25)
	uassert.AbortsWithMessage(t, cur, "cool-off not over", func() {
		Execute(cross(cur), id, rid2)
	})
	testing.SkipHeights(12)
	Execute(cross(cur), id, rid2)
	testing.SetRealm(testing.NewUserRealm(aunt))
	Join(cross(cur), id)
	uassert.Equal(t, 4, activeMemberCount(c))
}

func TestDepositRules(cur realm, t *testing.T) {
	id := family(cur)
	testing.SetRealm(testing.NewUserRealm(son))
	uassert.AbortsWithMessage(t, cur, "send ugnot only", func() {
		Deposit(cross(cur), id) // nothing attached
	})
	testing.SetRealm(testing.NewUserRealm(scammer))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	uassert.AbortsWithMessage(t, cur, "not a member of this circle", func() {
		Deposit(cross(cur), id)
	})
	testing.SetOriginSend(nil)
}

// auditSumsMatch checks the bookkeeping half of Audit. Coin balances are not
// carried between unit tests, so the "held" half is checked in filetests.
func auditSumsMatch() bool {
	sum := int64(0)
	circles.Iterate("", "", func(_ string, v any) bool {
		sum += v.(*Circle).Balance
		return false
	})
	return sum == totalBalance
}
