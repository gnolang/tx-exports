package wasiat

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/wasiat"

var (
	owner   = testutils.TestAddress("owner")
	wife    = testutils.TestAddress("wife")
	son1    = testutils.TestAddress("son1")
	son2    = testutils.TestAddress("son2")
	dau     = testutils.TestAddress("daughter")
	mother  = testutils.TestAddress("mother")
	mosque  = testutils.TestAddress("mosque")
	visitor = testutils.TestAddress("visitor")
	owner2  = testutils.TestAddress("owner2")
	sis     = testutils.TestAddress("sister")
	husband = testutils.TestAddress("husband")
)

const unit = int64(1_000_000)

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot") }

func setSend(n int64) {
	if n > 0 {
		testing.SetOriginSend(chain.Coins{{"ugnot", n}})
		testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{"ugnot", n}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func TestFullLifecycle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	setSend(2400 * unit)
	OpenMinutes(cross(cur), 60, "Bismillah. Take care of your mother.")
	setSend(0)
	AddHeir(cross(cur), wife, "wife", "Aisyah")
	AddHeir(cross(cur), son1, "son", "")
	AddHeir(cross(cur), son2, "Son", "")
	AddHeir(cross(cur), dau, "daughter", "")
	AddHeir(cross(cur), mother, "mother", "")
	SetBequest(cross(cur), mosque, 1000, "masjid")

	e := GetEstate(owner)
	uassert.Equal(t, int64(2400*unit), e.Balance)
	uassert.Equal(t, 5, len(e.Heirs))

	// rules
	uassert.AbortsWithMessage(t, cur, "an heir cannot also receive a bequest (la wasiyyata li warith)", func() {
		SetBequest(cross(cur), son1, 100, "")
	})
	uassert.AbortsWithMessage(t, cur, "bequests cannot exceed one third of the estate (3333 basis points)", func() {
		SetBequest(cross(cur), visitor, 2400, "")
	})
	uassert.AbortsWithMessage(t, cur, "only one mother", func() {
		AddHeir(cross(cur), visitor, "mother", "")
	})
	uassert.AbortsWithMessage(t, cur, "relation must be one of: husband, wife, son, daughter, father, mother, brother, sister", func() {
		AddHeir(cross(cur), visitor, "cousin", "")
	})

	// nobody can claim while the owner is checked in
	testing.SetRealm(testing.NewUserRealm(visitor))
	uassert.AbortsWithMessage(t, cur, "the owner checked in recently; claim opens at "+stamp(e.LastPing.Add(e.PingEvery)), func() {
		Claim(cross(cur), owner)
	})

	// owner goes silent; a claim starts, then the owner checks in and cancels it
	testing.SkipHeights(721) // 60 min
	testing.SetRealm(testing.NewUserRealm(visitor))
	Claim(cross(cur), owner)
	uassert.Equal(t, "claim pending", e.Status.String())
	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur))
	uassert.Equal(t, "active", e.Status.String())

	// silent again; claim, wait out the grace period (15 min), execute
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(visitor))
	Claim(cross(cur), owner)
	uassert.AbortsWithMessage(t, cur, "grace period runs until "+stamp(e.ClaimedAt.Add(e.Grace())), func() {
		Execute(cross(cur), owner)
	})
	testing.SkipHeights(181)
	before := []int64{bal(wife), bal(son1), bal(son2), bal(dau), bal(mother), bal(mosque)}
	testing.SetRealm(testing.NewUserRealm(visitor))
	Execute(cross(cur), owner)
	after := []int64{bal(wife), bal(son1), bal(son2), bal(dau), bal(mother), bal(mosque)}

	// 2400 GNOT: 10% bequest = 240; 2160 left.
	// wife 1/8 = 270, mother 1/6 = 360, residue 1530 split 2:2:1 -> sons 612 each, daughter 306
	want := []int64{270, 612, 612, 306, 360, 240}
	for i := range want {
		uassert.Equal(t, want[i]*unit, after[i]-before[i])
	}
	uassert.Equal(t, "executed", e.Status.String())
	uassert.Equal(t, int64(0), e.Balance)
	out := Render("e/" + owner.String())
	uassert.True(t, strings.Contains(out, "Executed"))
	uassert.True(t, strings.Contains(out, "masjid"))

	// executed estate is frozen
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "estate is executed", func() {
		CheckIn(cross(cur))
	})
}

func TestOwnerControl(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner2))
	setSend(100 * unit)
	Open(cross(cur), 30, "")
	setSend(0)
	uassert.AbortsWithMessage(t, cur, "you already have an estate", func() {
		Open(cross(cur), 30, "")
	})
	AddHeir(cross(cur), husband, "husband", "")
	uassert.AbortsWithMessage(t, cur, "the deceased cannot leave both a husband and a wife", func() {
		AddHeir(cross(cur), visitor, "wife", "")
	})
	AddHeir(cross(cur), sis, "sister", "")
	AddHeir(cross(cur), testutils.TestAddress("sister2"), "sister", "")

	// husband 1/2 + two sisters 2/3 -> 'awl: 3/7 and 4/7
	plan := Plan(GetEstate(owner2))
	uassert.Equal(t, int64(42857144), plan[0].Amount) // 42857142 + 2 dust
	uassert.Equal(t, int64(28571428), plan[1].Amount)

	// a stranger cannot touch it
	testing.SetRealm(testing.NewUserRealm(visitor))
	uassert.AbortsWithMessage(t, cur, "you have no estate: call Open first", func() {
		Withdraw(cross(cur), unit)
	})

	// owner withdraws and closes
	testing.SetRealm(testing.NewUserRealm(owner2))
	b0 := bal(owner2)
	Withdraw(cross(cur), 40*unit)
	uassert.Equal(t, int64(40*unit), bal(owner2)-b0)
	RemoveHeir(cross(cur), sis)
	uassert.Equal(t, 2, len(GetEstate(owner2).Heirs))
	Close(cross(cur))
	uassert.Equal(t, int64(100*unit), bal(owner2)-b0)
	uassert.Equal(t, "closed", GetEstate(owner2).Status.String())
	// can reopen after closing
	Open(cross(cur), 7, "again")
	uassert.Equal(t, "active", GetEstate(owner2).Status.String())
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "Wasiat"))
	calc := Render("calc?wife=1&sons=2&daughters=1&father=1&mother=1&gnot=1200")
	uassert.True(t, strings.Contains(calc, "1/8 = 150 GNOT"))
	aul := Render("calc?husband=1&sisters=2")
	uassert.True(t, strings.Contains(aul, "'Awl"))
	empty := Render("calc")
	uassert.True(t, strings.Contains(empty, "Add at least one heir"))
	uassert.True(t, strings.Contains(Render("about"), "Not covered"))
	uassert.True(t, strings.Contains(Render("e/g1nobody"), "not found"))
}
