package imara

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

func TestT03_redemption_partial_full_surplus_and_SP_fee(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 300000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 100000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(100000000)
	OpenTrove(cross(cur), 50000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	before := banker.NewReadonlyBanker().GetCoin(alice, "ugnot")
	if Redeem(cross(cur), 20000000, 50) != 20000000 {
		t.Fatal("partial amount")
	}
	if GetTrove(bob).Debt != 32250000 || GetTrove(bob).Collateral != 80000000 || SPGainOf(alice) != 100000 {
		t.Fatal("partial debt, collateral or fee")
	}
	if banker.NewReadonlyBanker().GetCoin(alice, "ugnot")-before != 19900000 {
		t.Fatal("redemption payout")
	}
	expect(t, ErrNothingToRedeem, func() { Redeem(cross(cur), 25000000, 50) })
	if GetTrove(bob).Debt != 32250000 {
		t.Fatal("Q2 budget changed a dust-blocking trove")
	}
	if Redeem(cross(cur), 30250000, 50) != 30250000 || GetTrove(bob).Debt != 0 || SurplusOf(bob) != 49750000 {
		t.Fatal("full redemption and surplus")
	}
	expect(t, ErrAmountZero, func() { ClaimSurplus(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(bob))
	priceSource = testFeed{0, false}
	if ClaimSurplus(cross(cur)) != 49750000 || totalSurplus != 0 {
		t.Fatal("owner must recover surplus while frozen")
	}
	assertCustody(t)
}

func TestR3_redemption_skips_ICR_below_MCR_and_enforces_fee_balance_and_freeze(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 200000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(50000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	fundNative(70000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	oldBob := GetTrove(bob)
	expect(t, ErrFeeTooHigh, func() { Redeem(cross(cur), 20100000, 49) })
	if Redeem(cross(cur), 20100000, 50) != 20100000 || GetTrove(bob) != oldBob || GetTrove(carol).Debt != 0 {
		t.Fatal("skip below MCR including 100–150%")
	}
	if unallocatedRedemptionFees != 201000 {
		t.Fatal("empty SP fee must remain unallocated")
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	expect(t, ErrInsufficientIMD, func() { Redeem(cross(cur), 30000000, 50) })
	priceSource = testFeed{0, false}
	oldDebt, oldColl := totalDebt, totalCollateral
	expect(t, ErrOracleUnavailable, func() { Redeem(cross(cur), 1, 50) })
	if totalDebt != oldDebt || totalCollateral != oldColl {
		t.Fatal("frozen redemption changed state")
	}
	assertCustody(t)
}

func redemptionSequence(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(2000000000)
	OpenTrove(cross(cur), 500000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	fundNative(3000000000)
	OpenTrove(cross(cur), 500000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 100000000)
	seed := uint64(923187)
	for step := 0; step < 80; step++ {
		price := uint64(50000000 + (nextRandom(&seed)%65536)*1000)
		priceSource = testFeed{price, true}
		amount := uint64(100000 + (nextRandom(&seed)%65536)*10)
		before := banker.NewReadonlyBanker().GetCoin(alice, "ugnot")
		supply := TotalSupply()
		actual := Redeem(cross(cur), amount, 50)
		received := uint64(banker.NewReadonlyBanker().GetCoin(alice, "ugnot") - before)
		// ceil(value) <= actual proves the unrounded value cannot exceed $1.
		if mulDivUp(received, price, 100000000) > actual || actual > amount {
			t.Fatal("INV-8 redemption pays above dollar value or budget")
		}
		if TotalSupply() != supply-actual {
			t.Fatal("partial redemption burn path")
		}
		assertCustody(t)
	}
}

func TestINV8_T03_redeemer_never_gets_above_dollar_value_after_seeded_redemptions(cur realm, t *testing.T) {
	redemptionSequence(cross(cur), t)
}

func TestRedemption_walk_counts_skipped_troves_and_stops_after_twenty(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	for i := 0; i < 21; i++ {
		who := chain.PackageAddress("gno.land/r/test/redeem/" + u(uint64(i)))
		testing.SetRealm(testing.NewUserRealm(who))
		fundNative(40000000)
		OpenTrove(cross(cur), 20000000)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	if Redeem(cross(cur), 500000000, 50) != 402000000 || troves.Size() != 2 {
		t.Fatal("20 trove redemption bound")
	}
	assertCustody(t)
}

func TestT03_empty_SP_fees_are_unallocated_visible_and_unclaimable_by_later_depositors(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetOriginSend(chain.Coins{})
	Redeem(cross(cur), 10000000, 50)
	if UnallocatedRedemptionFees() != 50000 || !strings.Contains(Render(":params"), "UnallocatedRedemptionFees (ugnot): 50000") {
		t.Fatal("empty-SP fee must be named and visible on params")
	}
	bank, assigned, dust := NativeCustody()
	if bank != assigned || dust != 0 {
		t.Fatal("unallocated fees must remain explicitly assigned custody")
	}
	DepositSP(cross(cur), 10000000)
	if SPGainOf(alice) != 0 {
		t.Fatal("later depositor inherited past redemption fees")
	}
	Redeem(cross(cur), 10000000, 50)
	if SPGainOf(alice) != 50000 || UnallocatedRedemptionFees() != 50000 {
		t.Fatal("new fees go to SP without reallocating past fees")
	}
	ClaimSPGains(cross(cur))
	assertCustody(t)
}

func TestR3_TCR_below_MCR_refuses_redemption_without_changes(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	before, supply, balance := GetTrove(alice), TotalSupply(), BalanceOf(alice)
	expect(t, ErrTCRBelowMCR, func() { Redeem(cross(cur), 1000000, 50) })
	if GetTrove(alice) != before || TotalSupply() != supply || BalanceOf(alice) != balance {
		t.Fatal("low TCR redemption changed state")
	}
	assertCustody(t)
}

func TestR3_exact_MCR_is_eligible(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(33150000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	if icr(totalCollateral, totalDebt, 100000000) != MCRBps {
		t.Fatal("boundary fixture")
	}
	if Redeem(cross(cur), 1000000, 50) != 1000000 {
		t.Fatal("MCR boundary refused")
	}
	assertCustody(t)
}
