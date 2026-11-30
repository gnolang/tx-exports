package pact

import (
	"chain"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestCreateAcceptCancel(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner1")
	buddy := testutils.TestAddress("buddy1")
	stake := int64(2000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "meditate", 3, buddy)
	uassert.Equal(t, uint64(1), id)

	p := mustPact(id)
	uassert.True(t, p.Status == StatusPending, "status pending")
	uassert.True(t, owner == p.Owner, "owner set")
	uassert.True(t, buddy == p.Buddy, "buddy set")
	uassert.Equal(t, stake, p.Stake)
	uassert.Equal(t, stake, totalStaked)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "only buddy can accept", func() {
		AcceptPact(cross(cur), id)
		skipToStart(id)
	})

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	uassert.True(t, p.Status == StatusActive, "status active")
	uassert.True(t, p.StartDay > 0, "start day set")
	uassert.Equal(t, 1, activeCount)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "pact not pending", func() {
		CancelPact(cross(cur), id)
	})
}

func TestCancelPendingRefund(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner2")
	buddy := testutils.TestAddress("buddy2")
	stake := int64(3000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "run", 5, buddy)
	CancelPact(cross(cur), id)

	p := mustPact(id)
	uassert.True(t, p.Status == StatusCancelled, "status cancelled")
	uassert.Equal(t, int64(0), totalStaked)
	uassert.Equal(t, 0, pendingCount)
	uassert.Equal(t, 1, cancelledCount)
}

func TestCheckInAndDispute(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner3")
	buddy := testutils.TestAddress("buddy3")
	stake := int64(2000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "write", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)
	p := mustPact(id)
	today := currentDay()

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "first")
	uassert.True(t, p.Tracker.HasCheckedIn(today), "check-in recorded")
	uassert.AbortsWithMessage(t, cur, "duplicate check-in", func() {
		CheckIn(cross(cur), id, "again")
	})

	uassert.AbortsWithMessage(t, cur, "only buddy can dispute", func() {
		Dispute(cross(cur), id, today)
	})

	testing.SetRealm(testing.NewUserRealm(buddy))
	Dispute(cross(cur), id, today)
	uassert.False(t, p.Tracker.HasCheckedIn(today), "check-in revoked")
	uassert.Equal(t, 1, p.Disputes)
	uassert.AbortsWithMessage(t, cur, "dispute limit reached", func() {
		Dispute(cross(cur), id, today)
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "second")
	uassert.True(t, p.Tracker.HasCheckedIn(today), "re-check-in recorded")
}

func TestSettleFailed(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner4")
	buddy := testutils.TestAddress("buddy4")
	stake := int64(4000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "stretch", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SkipHeights(17280) // one day at 5 seconds per height

	testing.SetRealm(testing.NewUserRealm(owner))
	Settle(cross(cur), id)

	p := mustPact(id)
	uassert.True(t, p.Status == StatusFailed, "status failed")
	uassert.Equal(t, stake, pool)
	uassert.Equal(t, int64(0), totalStaked)
	uassert.Equal(t, 0, activeCount)
	uassert.Equal(t, 1, failedCount)
}

func TestSettleCompleted(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner5")
	buddy := testutils.TestAddress("buddy5")
	stake := int64(10000000)
	bonusPool := int64(500000)
	fundRealm(stake + bonusPool)
	pool = bonusPool

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "code", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "day0")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day1")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day2")
	testing.SkipHeights(17280)

	testing.SetRealm(testing.NewUserRealm(buddy))
	Settle(cross(cur), id)

	p := mustPact(id)
	uassert.True(t, p.Status == StatusCompleted, "status completed")

	ownerBonus := stake / 10
	buddyReward := stake * 2 / 100
	if ownerBonus > bonusPool {
		ownerBonus = bonusPool
	}
	remaining := bonusPool - ownerBonus
	if buddyReward > remaining {
		buddyReward = remaining
	}
	expectedPool := bonusPool - ownerBonus - buddyReward

	uassert.Equal(t, expectedPool, pool)
	uassert.Equal(t, int64(0), totalStaked)
	uassert.Equal(t, 1, completedCount)
}

func TestFailurePaths(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("owner6")
	buddy := testutils.TestAddress("buddy6")
	stranger := testutils.TestAddress("stranger6")
	stake := int64(2000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})

	uassert.AbortsWithMessage(t, cur, "buddy must be different from owner", func() {
		CreatePact(cross(cur), "x", 3, owner)
	})
	uassert.AbortsWithMessage(t, cur, "duration must be between 3 and 90 days", func() {
		CreatePact(cross(cur), "x", 2, buddy)
	})

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	uassert.AbortsWithMessage(t, cur, "stake must be between 1000000 and 1000000000 ugnot", func() {
		CreatePact(cross(cur), "x", 3, buddy)
	})

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only buddy can accept", func() {
		AcceptPact(cross(cur), id)
		skipToStart(id)
	})

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)

	uassert.AbortsWithMessage(t, cur, "pact not ended", func() {
		Settle(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "only owner can check in", func() {
		CheckIn(cross(cur), id, "x")
	})
	uassert.AbortsWithMessage(t, cur, "unknown pact", func() {
		AcceptPact(cross(cur), 99)
		skipToStart(99)
	})
}

func TestPauseBlocksCreateOnly(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	ownerA := testutils.TestAddress("pauseOwnerA")
	buddyA := testutils.TestAddress("pauseBuddyA")
	ownerB := testutils.TestAddress("pauseOwnerB")
	buddyB := testutils.TestAddress("pauseBuddyB")
	ownerC := testutils.TestAddress("pauseOwnerC")
	buddyC := testutils.TestAddress("pauseBuddyC")
	ownerD := testutils.TestAddress("pauseOwnerD")
	buddyD := testutils.TestAddress("pauseBuddyD")
	stake := int64(1000000)
	fundRealm(stake * 4)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	idCancel := CreatePact(cross(cur), "a", 3, buddyA)

	testing.SetRealm(testing.NewUserRealm(ownerB))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	idAccept := CreatePact(cross(cur), "b", 3, buddyB)

	testing.SetRealm(testing.NewUserRealm(ownerC))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	idActive := CreatePact(cross(cur), "c", 3, buddyC)
	testing.SetRealm(testing.NewUserRealm(buddyC))
	AcceptPact(cross(cur), idActive)
	skipToStart(idActive)

	testing.SetRealm(testing.NewUserRealm(ownerD))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	idFail := CreatePact(cross(cur), "d", 3, buddyD)
	testing.SetRealm(testing.NewUserRealm(buddyD))
	AcceptPact(cross(cur), idFail)
	skipToStart(idFail)

	testing.SkipHeights(17280)

	testing.SetRealm(testing.NewUserRealm(pauseOwner))
	SetPaused(cross(cur), true)
	uassert.True(t, Paused(), "paused")

	testing.SetRealm(testing.NewUserRealm(ownerA))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	uassert.AbortsWithMessage(t, cur, "pact creation paused", func() {
		CreatePact(cross(cur), "e", 3, buddyA)
	})

	testing.SetRealm(testing.NewUserRealm(ownerA))
	CancelPact(cross(cur), idCancel)
	uassert.True(t, mustPact(idCancel).Status == StatusCancelled, "cancel works while paused")

	testing.SetRealm(testing.NewUserRealm(buddyB))
	AcceptPact(cross(cur), idAccept)
	uassert.True(t, mustPact(idAccept).Status == StatusActive, "accept works while paused")

	testing.SetRealm(testing.NewUserRealm(ownerC))
	CheckIn(cross(cur), idActive, "still works")
	uassert.True(t, mustPact(idActive).Tracker.HasCheckedIn(currentDay()), "check-in works while paused")

	testing.SetRealm(testing.NewUserRealm(buddyC))
	Dispute(cross(cur), idActive, currentDay())
	uassert.False(t, mustPact(idActive).Tracker.HasCheckedIn(currentDay()), "dispute works while paused")

	testing.SetRealm(testing.NewUserRealm(ownerD))
	Settle(cross(cur), idFail)
	uassert.True(t, mustPact(idFail).Status == StatusFailed, "settle works while paused")
}

func TestDisputeAllowedAt24h(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("disputeOwner24")
	buddy := testutils.TestAddress("disputeBuddy24")
	stake := int64(1000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "day0")
	day := currentDay()
	testing.SkipHeights(17280)

	testing.SetRealm(testing.NewUserRealm(buddy))
	Dispute(cross(cur), id, day)
	p := mustPact(id)
	uassert.False(t, p.Tracker.HasCheckedIn(day), "dispute at 24h allowed")
	uassert.Equal(t, 1, p.Disputes)
}

func TestDisputeExpiredAfter24h(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("disputeOwnerExp")
	buddy := testutils.TestAddress("disputeBuddyExp")
	stake := int64(1000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "day0")
	day := currentDay()
	testing.SkipHeights(17281)

	testing.SetRealm(testing.NewUserRealm(buddy))
	uassert.AbortsWithMessage(t, cur, "dispute window expired", func() {
		Dispute(cross(cur), id, day)
	})
	p := mustPact(id)
	uassert.True(t, p.Tracker.HasCheckedIn(day), "expired dispute did not revoke")
}

func TestSettleTwiceFails(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("settle2Owner")
	buddy := testutils.TestAddress("settle2Buddy")
	stake := int64(1000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "day0")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day1")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day2")
	testing.SkipHeights(17280)

	testing.SetRealm(testing.NewUserRealm(buddy))
	Settle(cross(cur), id)
	uassert.True(t, mustPact(id).Status == StatusCompleted, "first settle completed")

	uassert.AbortsWithMessage(t, cur, "pact not active", func() {
		Settle(cross(cur), id)
	})
}

func TestSettlePoolBonusClamped(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("clampOwner")
	buddy := testutils.TestAddress("clampBuddy")
	stake := int64(10000000)
	pool = 1
	fundRealm(stake + 1)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)
	skipToStart(id)

	testing.SetRealm(testing.NewUserRealm(owner))
	CheckIn(cross(cur), id, "day0")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day1")
	testing.SkipHeights(17280)
	CheckIn(cross(cur), id, "day2")
	testing.SkipHeights(17280)

	testing.SetRealm(testing.NewUserRealm(buddy))
	Settle(cross(cur), id)
	uassert.True(t, mustPact(id).Status == StatusCompleted, "status completed")
	uassert.Equal(t, int64(0), pool)
}

func TestCreatePactCounterOverflow(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("overflowOwnerCounter")
	buddy := testutils.TestAddress("overflowBuddyCounter")
	stake := int64(1000000)
	counter = ^uint64(0)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	uassert.AbortsWithMessage(t, cur, "id overflow", func() {
		CreatePact(cross(cur), "x", 3, buddy)
	})
}

func TestCreatePactTotalStakedOverflow(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("overflowOwnerStaked")
	buddy := testutils.TestAddress("overflowBuddyStaked")
	stake := int64(1000000)
	totalStaked = maxInt64Val

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	uassert.AbortsWithMessage(t, cur, "total staked overflow", func() {
		CreatePact(cross(cur), "x", 3, buddy)
	})
}

func fundRealm(amount int64) {
	pkgAddr := chain.PackageAddress(realmPath)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func resetTestState() {
	pacts = make(map[uint64]*Pact)
	userPacts = make(map[address][]uint64)
	counter = 0
	pool = 0
	totalStaked = 0
	pendingCount = 0
	activeCount = 0
	completedCount = 0
	failedCount = 0
	cancelledCount = 0
	pauseOwner = testutils.TestAddress("deployer")
	pauseFlag = false
}

// skipToStart advances the mocked chain clock to the pact's first day
// (pacts start at the next UTC midnight after acceptance).
func skipToStart(id uint64) {
	p := mustPact(id)
	delta := p.StartDay*86400 - time.Now().Unix()
	if delta > 0 {
		testing.SkipHeights(delta/5 + 1)
	}
}

func TestPactStartsNextDay(cur realm, t *testing.T) {
	resetTestState()
	defer resetTestState()

	owner := testutils.TestAddress("startOwner")
	buddy := testutils.TestAddress("startBuddy")
	stake := int64(1000000)
	fundRealm(stake)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stake}})
	id := CreatePact(cross(cur), "x", 3, buddy)

	testing.SetRealm(testing.NewUserRealm(buddy))
	AcceptPact(cross(cur), id)

	p := mustPact(id)
	uassert.Equal(t, currentDay()+1, p.StartDay)

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "outside pact window", func() {
		CheckIn(cross(cur), id, "too early")
	})
}
