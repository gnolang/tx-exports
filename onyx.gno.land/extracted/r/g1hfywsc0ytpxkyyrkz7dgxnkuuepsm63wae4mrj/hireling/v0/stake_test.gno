package hireling

import (
	"chain"
	"testing"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"
)

// vouchAs makes who vouch target with amt ugnot.
func vouchAs(cur realm, who, target address, amt int64) {
	asUser(cur, who)
	pay(amt)
	Vouch(cross(cur), target)
	noPay()
}

// activateAs lets who call Activate(target).
func activateAs(cur realm, who, target address) {
	asUser(cur, who)
	noPay()
	Activate(cross(cur), target)
}

// near reports whether a and b differ by at most tol.
func near(a, b, tol int64) bool {
	d := a - b
	if d < 0 {
		d = -d
	}
	return d <= tol
}

func TestVouchBelowMinAborts(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asUser(cur, bob)
	pay(phl.MinVouch - 1)
	mustAbort(t, cur, "below min", func(cur realm) { Vouch(cur, auditbot) })
	noPay()
	mustAbort(t, cur, "no send", func(cur realm) { Vouch(cur, auditbot) })
	pay(phl.MinVouch)
	mustPass(t, cur, "at min", func(cur realm) { Vouch(cur, auditbot) })
}

func TestVouchFromCodeRealmAborts(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asCode(cur)
	pay(phl.MinVouch)
	mustAbort(t, cur, "code realm", func(cur realm) { Vouch(cur, auditbot) })
	if getStake(auditbot) != nil && getStake(auditbot).Inactive.TotalAmount != 0 {
		t.Fatal("a rejected vouch must not leave stake behind")
	}
}

func TestVouchNonUgnotAborts(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asUser(cur, bob)
	payCoins(chain.NewCoins(chain.NewCoin("ugnot", phl.MinVouch), chain.NewCoin("uatom", 1)))
	mustAbort(t, cur, "mixed", func(cur realm) { Vouch(cur, auditbot) })
}

func TestVouchWarmupNoScoreThenScore(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 2*phl.MinVouch)
	vouchAs(cur, carol, auditbot, phl.MinVouch)

	eq(t, "active before warm-up", 0, activeVouchedOf(auditbot))
	activateAs(cur, mallory, auditbot)
	eq(t, "active after early Activate", 0, activeVouchedOf(auditbot))
	eq(t, "inactive holds both", 3*phl.MinVouch, getStake(auditbot).Inactive.TotalAmount)

	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "active after warm-up", 3*phl.MinVouch, activeVouchedOf(auditbot))
	eq(t, "inactive empty", 0, getStake(auditbot).Inactive.TotalAmount)
	eq(t, "bob value", 2*phl.MinVouch, getStake(auditbot).Active.ValueOf(getStake(auditbot).positions.Get(bob.String()).(*Position).Shares))
}

func TestVouchSlashableDuringWarmup(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 10*phl.MinVouch)
	removed := slashVouchers(auditbot)
	if !near(removed, phl.MinVouch, 1) {
		t.Fatalf("want ~%d removed (10%%), got %d", phl.MinVouch, removed)
	}
	eq(t, "inactive after slash", 10*phl.MinVouch-removed, getStake(auditbot).Inactive.TotalAmount)
}

func TestSlashCutsBothPools(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 10*phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	vouchAs(cur, carol, auditbot, 10*phl.MinVouch) // still warming up
	removed := slashVouchers(auditbot)
	eq(t, "removed", 2*phl.MinVouch, removed)
	eq(t, "active", 9*phl.MinVouch, getStake(auditbot).Active.TotalAmount)
	eq(t, "inactive", 9*phl.MinVouch, getStake(auditbot).Inactive.TotalAmount)
	eq(t, "no stake no removal", 0, slashVouchers(dave))
}

func TestActivateAnyoneCanCall(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "active", phl.MinVouch, activeVouchedOf(auditbot))
	eq(t, "mallory has nothing", 0, balanceOf(mallory))
	if getStake(auditbot).positions.Has(mallory.String()) {
		t.Fatal("mallory must not get a position")
	}
	// A second call changes nothing.
	activateAs(cur, mallory, auditbot)
	eq(t, "idempotent", phl.MinVouch, activeVouchedOf(auditbot))
	asUser(cur, mallory)
	mustAbort(t, cur, "unknown target", func(cur realm) { Activate(cur, dave) })
}

func TestVouchTargetMustBeActive(cur realm, t *testing.T) {
	reset(cur)
	// Pending agent.
	asUser(cur, alice)
	pay(phl.MinSelfStake)
	RegisterAgent(cross(cur), auditbot, "n", "d", "code")
	asUser(cur, bob)
	pay(phl.MinVouch)
	mustAbort(t, cur, "pending", func(cur realm) { Vouch(cur, auditbot) })

	asUser(cur, auditbot)
	noPay()
	AcceptRegistration(cross(cur))
	asUser(cur, bob)
	pay(phl.MinVouch)
	mustPass(t, cur, "active agent", func(cur realm) { Vouch(cur, auditbot) })

	seamSetStatus(auditbot, StatusInactive)
	pay(phl.MinVouch)
	mustAbort(t, cur, "inactive", func(cur realm) { Vouch(cur, auditbot) })
	seamSetStatus(auditbot, StatusBanned)
	pay(phl.MinVouch)
	mustAbort(t, cur, "banned", func(cur realm) { Vouch(cur, auditbot) })

	// Unknown target.
	pay(phl.MinVouch)
	mustAbort(t, cur, "unknown", func(cur realm) { Vouch(cur, dave) })

	// Active member.
	asUser(cur, dave)
	pay(phl.MinSelfStake)
	RegisterMember(cross(cur), "dave", "member")
	asUser(cur, bob)
	pay(phl.MinVouch)
	mustPass(t, cur, "active member", func(cur realm) { Vouch(cur, dave) })
	// A member cannot vouch for themselves.
	asUser(cur, dave)
	pay(phl.MinVouch)
	mustAbort(t, cur, "member self", func(cur realm) { Vouch(cur, dave) })
}

func TestOwnerCannotVouchOwnAgent(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asUser(cur, alice)
	pay(phl.MinVouch)
	mustAbort(t, cur, "owner vouch", func(cur realm) { Vouch(cur, auditbot) })
	eq(t, "nothing staked", 0, activeVouchedOf(auditbot))
}

func TestWarmupBoundaryInclusive(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.MinVouch)

	testing.SkipHeights(int64(3*day - 1)) // now == t + VouchWarmup - 5 s
	activateAs(cur, mallory, auditbot)
	eq(t, "one block early", 0, activeVouchedOf(auditbot))

	testing.SkipHeights(1) // now == t + VouchWarmup
	activateAs(cur, mallory, auditbot)
	eq(t, "exactly at warm-up", phl.MinVouch, activeVouchedOf(auditbot))
}

func TestDiversityCountsUniqueVouchers(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold)
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold)
	vouchAs(cur, carol, auditbot, phl.DiversityThreshold)
	eq(t, "nothing active yet", 0, int64(diverseVouchersOf(auditbot)))
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "bob once, carol once", 2, int64(diverseVouchersOf(auditbot)))
	eq(t, "positions", 2, int64(getStake(auditbot).positions.Size()))
	if getStake(auditbot).positions.Has(alice.String()) {
		t.Fatal("the owner is never counted")
	}
}

func TestDiversityBelowThresholdMainnetOnly(cur realm, t *testing.T) {
	if phl.DiversityThreshold <= phl.MinVouch {
		return // testnet: every valid vouch already reaches the threshold
	}
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "below threshold", 0, int64(diverseVouchersOf(auditbot)))
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold-phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "sum reaches threshold", 1, int64(diverseVouchersOf(auditbot)))
}

func TestDiversityDropsWhenSlashedBelowThreshold(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, phl.DiversityThreshold)
	vouchAs(cur, carol, auditbot, 2*phl.DiversityThreshold)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "before slash", 2, int64(diverseVouchersOf(auditbot)))
	slashVouchers(auditbot)
	// bob now holds 90% of the threshold; carol 180%.
	eq(t, "after slash", 1, int64(diverseVouchersOf(auditbot)))
}

func TestDiversityCapsEarly(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchers := []address{bob, carol, dave, mallory, testAddr("v5"), testAddr("v6"), testAddr("v7")}
	for _, v := range vouchers {
		vouchAs(cur, v, auditbot, phl.DiversityThreshold)
	}
	days(3)
	activateAs(cur, bob, auditbot)
	eq(t, "counts up to the cap only", int64(phl.DiversityCap), int64(diverseVouchersOf(auditbot)))
}

func TestVoucherRewardWithoutVouchersGoesToTreasury(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	addVoucherReward(auditbot, 1_000_000)
	eq(t, "treasury", 1_000_000, treasury)

	// Vouchers still in warm-up are not in the active pool: treasury again.
	vouchAs(cur, bob, auditbot, phl.MinVouch)
	addVoucherReward(auditbot, 500_000)
	eq(t, "treasury with warm-up only", 1_500_000, treasury)
	eq(t, "bob earns nothing yet", 0, pendingRewardOf(auditbot, bob))
}

func TestVoucherRewardProRata(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 200*phl.MinVouch)
	vouchAs(cur, carol, auditbot, 100*phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	addVoucherReward(auditbot, 7_500_000)
	eq(t, "treasury untouched", 0, treasury)
	eq(t, "bob", 5_000_000, pendingRewardOf(auditbot, bob))
	eq(t, "carol", 2_500_000, pendingRewardOf(auditbot, carol))
	eq(t, "nobody else", 0, pendingRewardOf(auditbot, mallory))
}

func TestReactivationHarvestsReward(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	vouchAs(cur, bob, auditbot, 10*phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	addVoucherReward(auditbot, 1_000_000)
	eq(t, "pending", 1_000_000, pendingRewardOf(auditbot, bob))

	// A second vouch activates later: the old reward is credited, not lost,
	// and it is not paid twice.
	vouchAs(cur, bob, auditbot, 10*phl.MinVouch)
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "credited", 1_000_000, balanceOf(bob))
	eq(t, "pending reset", 0, pendingRewardOf(auditbot, bob))
	eq(t, "active", 20*phl.MinVouch, activeVouchedOf(auditbot))

	addVoucherReward(auditbot, 2_000_000)
	eq(t, "new reward", 2_000_000, pendingRewardOf(auditbot, bob))
}

func TestCreditBalanceAndTreasury(cur realm, t *testing.T) {
	reset(cur)
	creditBalance(bob, 5)
	creditBalance(bob, 7)
	creditBalance(carol, 1)
	eq(t, "bob", 12, balanceOf(bob))
	eq(t, "carol", 1, balanceOf(carol))
	eq(t, "nobody", 0, balanceOf(dave))
	creditBalance(bob, 0)
	eq(t, "zero is a no-op", 12, balanceOf(bob))

	addTreasury(3)
	addTreasury(4)
	addTreasury(0)
	eq(t, "treasury", 7, treasury)

	mustAbort(t, cur, "negative credit", func(cur realm) { creditBalance(bob, -1) })
	mustAbort(t, cur, "negative treasury", func(cur realm) { addTreasury(-1) })
	eq(t, "unchanged", 7, treasury)
	eq(t, "bob unchanged", 12, balanceOf(bob))
}

func TestActivateIsBoundedPerCall(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	total := maxActivatePerCall + 10
	for i := 0; i < total; i++ {
		vouchAs(cur, bob, auditbot, phl.MinVouch)
	}
	days(3)
	activateAs(cur, mallory, auditbot)
	eq(t, "first call moves exactly the cap", int64(maxActivatePerCall)*phl.MinVouch, activeVouchedOf(auditbot))
	eq(t, "rest still warming", 10, int64(getStake(auditbot).pending.Size()))
	activateAs(cur, mallory, auditbot)
	eq(t, "second call moves the rest", int64(total)*phl.MinVouch, activeVouchedOf(auditbot))
	eq(t, "nothing pending", 0, int64(getStake(auditbot).pending.Size()))
	eq(t, "one position", 1, int64(getStake(auditbot).positions.Size()))
}

func TestVouchSelfAborts(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asUser(cur, auditbot)
	pay(phl.MinVouch)
	mustAbort(t, cur, "agent vouches itself", func(cur realm) { Vouch(cur, auditbot) })
}

func TestActivateWithSendAborts(cur realm, t *testing.T) {
	reset(cur)
	registerActiveAgent(cur, phl.MinSelfStake)
	asUser(cur, mallory)
	pay(1)
	mustAbort(t, cur, "send", func(cur realm) { Activate(cur, auditbot) })
}
