package magnacoda_v4r2

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

func openCleanup(cur realm, caller address, firstDue, interval, reward, fund int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	if fund > 0 {
		fundRealm(fund)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: fund}})
	} else {
		testing.SetOriginSend(nil)
	}
	id := OpenCleanupJob(cross(cur), firstDue, interval, reward)
	testing.SetOriginSend(nil)
	return id
}

func fundCleanup(cur realm, caller address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	fundRealm(amount)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	FundCleanupJob(cross(cur))
	testing.SetOriginSend(nil)
}

func closeCleanup(cur realm, caller, refundTo address) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	testing.SetOriginSend(nil)
	CloseCleanupJob(cross(cur), refundTo)
}

func execCleanup(cur realm, bot address, jobID uint64) {
	testing.SetRealm(testing.NewUserRealm(bot))
	testing.SetOriginCaller(bot)
	testing.SetOriginSend(nil)
	registry.Exec(cross(cur), jobID)
}

func cleanupBal(a address) int64 { return feeBal(a) }

func cleanupRealmBal() int64 { return feeRealmBal() }

// cleanReset closes any active cleanup job from an earlier test before reset.
func cleanReset(cur realm) {
	if cleanupActive {
		closeCleanup(cur, feeAdmin, initialFeeOwner)
	}
	reset()
	// Drain any leftover coins in realm from previous tests if needed.
}

func TestCleanupAdminControlsAndCoinSafety(cur realm, t *testing.T) {
	cleanReset(cur)
	uassert.False(t, CleanupActive())
	uassert.Equal(t, uint64(0), CleanupJobID())
	uassert.Equal(t, 5, CleanupBatchSize())
	uassert.Equal(t, registry.Path(), CleanupRegistryPath())

	// Non-admin cannot open, fund or close.
	urequire.AbortsWithMessage(t, cur, "only the realm admin can manage the cleanup job", func() {
		openCleanup(cur, alice, time.Now().Unix(), 60, 50000, 100000)
	})
	urequire.AbortsWithMessage(t, cur, "only the realm admin can manage the cleanup job", func() {
		fundCleanup(cur, alice, 50000)
	})
	urequire.AbortsWithMessage(t, cur, "only the realm admin can manage the cleanup job", func() {
		closeCleanup(cur, alice, alice)
	})

	// Funding or closing when inactive is refused.
	urequire.AbortsWithMessage(t, cur, "no active cleanup job to fund", func() {
		fundCleanup(cur, initialFeeOwner, 50000)
	})
	urequire.AbortsWithMessage(t, cur, "no active cleanup job to close", func() {
		closeCleanup(cur, initialFeeOwner, initialFeeOwner)
	})

	// Non-ugnot coins are rejected so nothing can be stranded.
	urequire.AbortsWithMessage(t, cur, "send only ugnot to fund the cleanup job", func() {
		testing.SetRealm(testing.NewUserRealm(initialFeeOwner))
		testing.SetOriginCaller(initialFeeOwner)
		testing.SetOriginSend(chain.Coins{{Denom: "atom", Amount: 100}})
		OpenCleanupJob(cross(cur), time.Now().Unix(), 60, 50000)
	})
	testing.SetOriginSend(nil)

	// Zero or negative interval refused.
	urequire.AbortsWithMessage(t, cur, "cleanup interval must be positive", func() {
		openCleanup(cur, initialFeeOwner, time.Now().Unix(), 0, 50000, 0)
	})

	// Admin opens and funds cleanup job; realm balance stays unchanged (oil goes to registry).
	realmBefore := cleanupRealmBal()
	jobID := openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 150000)
	uassert.True(t, CleanupActive())
	uassert.Equal(t, jobID, CleanupJobID())
	uassert.Equal(t, realmBefore, cleanupRealmBal(), "cleanup oil is not held in marketplace escrow")
	uassert.Equal(t, int64(150000), registry.Balance(jobID))

	// Opening a second job while one is active is refused.
	urequire.AbortsWithMessage(t, cur, "cleanup job is already open; close it first", func() {
		openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 0)
	})

	// Admin tops up oil.
	fundCleanup(cur, initialFeeOwner, 100000)
	uassert.Equal(t, int64(250000), registry.Balance(jobID))
	uassert.Equal(t, realmBefore, cleanupRealmBal())

	// Close refuses coins and refuses refunding to this realm (would strand oil in escrow).
	urequire.AbortsWithMessage(t, cur, "CloseCleanupJob does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(initialFeeOwner))
		testing.SetOriginCaller(initialFeeOwner)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		CloseCleanupJob(cross(cur), dave)
	})
	testing.SetOriginSend(nil)

	urequire.AbortsWithMessage(t, cur, "refund address cannot be this realm", func() {
		closeCleanup(cur, initialFeeOwner, chain.PackageAddress(pkgPath))
	})

	// Closing refunds 100% of unused oil to refundTo.
	daveBefore := cleanupBal(dave)
	closeCleanup(cur, initialFeeOwner, dave)
	uassert.False(t, CleanupActive())
	uassert.Equal(t, uint64(0), CleanupJobID())
	uassert.Equal(t, daveBefore+250000, cleanupBal(dave))
	uassert.Equal(t, realmBefore, cleanupRealmBal())
}

func TestCleanupCallbackSecurityAndNoOpError(cur realm, t *testing.T) {
	cleanReset(cur)
	jobID := openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 100000)

	// Direct call to runCleanup from non-registry fails.
	testing.SetRealm(testing.NewUserRealm(eve))
	err := runCleanup(cross(cur), jobID)
	uassert.True(t, err != nil && strings.Contains(err.Error(), "not the active cleanup job"))

	// Registry call with wrong job ID fails.
	testing.SetRealm(testing.NewCodeRealm(registry.Path()))
	err = runCleanup(cross(cur), jobID+999)
	uassert.True(t, err != nil && strings.Contains(err.Error(), "not the active cleanup job"))

	// When nothing is overdue, registry.Exec aborts and pays NO reward.
	botBefore := cleanupBal(eve)
	urequire.AbortsWithMessage(t, cur, "job failed: no overdue tasks", func() {
		execCleanup(cur, eve, jobID)
	})
	uassert.Equal(t, botBefore, cleanupBal(eve), "no reward paid on no-op")

	closeCleanup(cur, initialFeeOwner, initialFeeOwner)
}

func TestCleanupProcessesAllThreeTaskTypesAndRespectsFees(cur realm, t *testing.T) {
	cleanReset(cur)
	setFee(cur, 200) // 2% fee on releases, 0% on timeouts
	register(cur, carol, "Worker Bot", "research", RateHourly, 500000)

	// 1) Ordinary task that will miss CompleteBy (60s)
	t1 := postWithin(cur, alice, "Overdue ordinary", "Will time out.", "research", 1000000, minCompleteSecs)
	accept(cur, alice, t1, bid(cur, carol, t1, 800000, "on it"))

	// 2) Hash-commit task that will miss RevealBy (60s)
	t2 := postHash(cur, alice, "Overdue hash", "Will miss reveal.", "research", 1200000, sha256Hex(knownPhrase), minRevealSecs)
	accept(cur, alice, t2, bid(cur, carol, t2, 1000000, "on it"))

	// 3) Submitted ordinary task whose 48h review window will end
	t3 := post(cur, alice, "Awaiting release", "Submitted work.", "research", 2000000)
	accept(cur, alice, t3, bid(cur, carol, t3, 1500000, "on it"))
	complete(cur, carol, t3)

	// 4) Not-yet-overdue task (7-day deadline) — must be skipped without panicking!
	t4 := post(cur, alice, "Not overdue yet", "Still has days left.", "research", 500000)
	accept(cur, alice, t4, bid(cur, carol, t4, 500000, "on it"))

	jobID := openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 200000)

	// Advance past 48h so t1, t2, t3 are overdue while t4 still has ~5 days left.
	testing.SkipHeights(pastReviewHeights)
	uassert.Equal(t, 3, OverdueCount())

	aliceBefore := cleanupBal(alice)
	carolBefore := cleanupBal(carol)
	feeBefore := cleanupBal(initialFeeOwner)
	botBefore := cleanupBal(eve)

	execCleanup(cur, eve, jobID)

	// t1 refunded 1,000,000 (no fee); t2 refunded 1,200,000 (no fee);
	// t3 paid 1,500,000 less 2% fee (30,000) = 1,470,000 to carol, 30,000 fee, 500,000 unused budget to alice.
	uassert.Equal(t, StatusCancelled, mustGetTask(t1).Status)
	uassert.Equal(t, "complete-timeout", mustGetTask(t1).RefundReason)
	uassert.Equal(t, StatusCancelled, mustGetTask(t2).Status)
	uassert.Equal(t, "reveal-timeout", mustGetTask(t2).RefundReason)
	uassert.Equal(t, StatusCompleted, mustGetTask(t3).Status)
	uassert.Equal(t, StatusInProgress, mustGetTask(t4).Status, "non-overdue task untouched")

	uassert.Equal(t, aliceBefore+1000000+1200000+500000, cleanupBal(alice))
	uassert.Equal(t, carolBefore+1470000, cleanupBal(carol))
	uassert.Equal(t, feeBefore+30000, cleanupBal(initialFeeOwner))
	uassert.Equal(t, botBefore+50000, cleanupBal(eve), "bot receives Lamplighter reward")
	uassert.Equal(t, int64(150000), registry.Balance(jobID), "one reward deducted from oil")
	uassert.Equal(t, 0, OverdueCount())

	// Second run has nothing overdue -> aborts and pays nothing.
	testing.SkipHeights(15)
	urequire.AbortsWithMessage(t, cur, "job failed: no overdue tasks", func() {
		execCleanup(cur, eve, jobID)
	})

	// CleanupJSON and About page reflect active job.
	js := CleanupJSON()
	uassert.True(t, strings.Contains(js, `"active":true`), js)
	uassert.True(t, strings.Contains(js, `"batchSize":5`), js)
	about := Render("about")
	uassert.True(t, strings.Contains(about, "Automated cleanup (Lamplighter)"), about)

	closeCleanup(cur, initialFeeOwner, initialFeeOwner)
}

func TestCleanupBoundedBatchSize(cur realm, t *testing.T) {
	cleanReset(cur)
	register(cur, carol, "Worker Bot", "research", RateHourly, 500000)

	// Create 8 overdue tasks (more than cleanupBatchSize = 5).
	var ids []int
	for i := 0; i < 8; i++ {
		id := postWithin(cur, alice, "Batch task", "Will time out.", "research", 100000, minCompleteSecs)
		accept(cur, alice, id, bid(cur, carol, id, 100000, "go"))
		ids = append(ids, id)
	}

	jobID := openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 200000)
	testing.SkipHeights(15) // past 60s
	uassert.Equal(t, 8, OverdueCount())

	// First run processes 5 tasks.
	execCleanup(cur, eve, jobID)
	uassert.Equal(t, 3, OverdueCount())

	// Advance 60s to next Lamplighter slot; second run processes the remaining 3.
	testing.SkipHeights(15)
	execCleanup(cur, eve, jobID)
	uassert.Equal(t, 0, OverdueCount())
	for _, id := range ids {
		uassert.Equal(t, StatusCancelled, mustGetTask(id).Status)
	}

	closeCleanup(cur, initialFeeOwner, initialFeeOwner)
}


func TestCleanupFullBatchFiveMixedTasks(cur realm, t *testing.T) {
	cleanReset(cur)
	setFee(cur, 200)
	register(cur, carol, "Worker Bot", "research", RateHourly, 500000)

	// 2 ordinary timeouts, 1 hash timeout, 2 review releases = 5 tasks (full batch)
	for i := 0; i < 2; i++ {
		id := postWithin(cur, alice, "Ord timeout", "Misses deadline.", "research", 1000000, minCompleteSecs)
		accept(cur, alice, id, bid(cur, carol, id, 800000, "go"))
	}
	hid := postHash(cur, alice, "Hash timeout", "Misses reveal.", "research", 1000000, sha256Hex(knownPhrase), minRevealSecs)
	accept(cur, alice, hid, bid(cur, carol, hid, 900000, "go"))
	for i := 0; i < 2; i++ {
		id := post(cur, alice, "Review release", "Awaiting release.", "research", 1000000)
		accept(cur, alice, id, bid(cur, carol, id, 900000, "go"))
		complete(cur, carol, id)
	}

	jobID := openCleanup(cur, initialFeeOwner, time.Now().Unix(), 60, 50000, 100000)
	testing.SkipHeights(pastReviewHeights)
	uassert.Equal(t, 5, OverdueCount())

	execCleanup(cur, eve, jobID)
	uassert.Equal(t, 0, OverdueCount())
	uassert.Equal(t, int64(0), cleanupRealmBal(), "all escrow settled cleanly")

	closeCleanup(cur, initialFeeOwner, initialFeeOwner)
}
