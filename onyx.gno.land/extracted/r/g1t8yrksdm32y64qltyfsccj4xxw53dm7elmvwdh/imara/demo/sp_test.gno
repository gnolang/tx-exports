package demo

import (
	"chain"
	"chain/banker"
	"testing"
)

func assertCustody(t *testing.T) {
	bank := uint64(banker.NewReadonlyBanker().GetCoin(realmAddress, "ugnot"))
	if bank != totalCollateral+spCollateral+unallocatedRedemptionFees+totalSurplus {
		t.Fatalf("INV-2 custody: bank %d coll %d SP %d dust %d", bank, totalCollateral, spCollateral, unallocatedRedemptionFees)
	}
	if BalanceOf(spAddress) != spTotal {
		t.Fatal("SP IMD custody mismatch")
	}
	var deposits, gains uint64
	for i := 0; i < spDepositors.Size(); i++ {
		key, _ := spDepositors.GetByIndex(i)
		deposits += SPDepositOf(address(key))
		gains += SPGainOf(address(key))
	}
	if deposits > spTotal || gains > spCollateral {
		t.Fatal("depositor entitlements exceed pool custody")
	}
	assertCore(t)
}

func TestT02_liquidation_offsets_full_debt_and_pays_IMD_reserve_plus_GNOT_bonus(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	Transfer(cross(cur), carol, 50000000)
	DepositSP(cross(cur), 50000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	DepositSP(cross(cur), 50000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	before := banker.NewReadonlyBanker().GetCoin(bob, "ugnot")
	supply := TotalSupply()
	liquidatorIMD := BalanceOf(bob)
	pool := spTotal
	Liquidate(cross(cur), bob)
	if banker.NewReadonlyBanker().GetCoin(bob, "ugnot")-before != 200000 {
		t.Fatal("liquidator GNOT bonus")
	}
	if TotalSupply() != supply-22100000 || BalanceOf(reserveAddress) != LiquidationReserve {
		t.Fatal("full debt must burn from SP and reserve must leave reserve account")
	}
	if BalanceOf(bob) != liquidatorIMD+LiquidationReserve || spTotal != pool-22100000 {
		t.Fatal("liquidator must receive existing reserve while SP offsets full debt")
	}
	if SPGainOf(alice) != 19900000 || SPGainOf(carol) != 19900000 || SPDepositOf(alice) != 38950000 {
		t.Fatal("T02 payout")
	}
	expect(t, ErrAmountZero, func() { WithdrawSP(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	before = banker.NewReadonlyBanker().GetCoin(carol, "ugnot")
	if WithdrawSP(cross(cur), 50000000) != 38950000 {
		t.Fatal("withdraw exceeds compounded deposit")
	}
	if banker.NewReadonlyBanker().GetCoin(carol, "ugnot")-before != 19900000 {
		t.Fatal("withdraw did not pay GNOT gain first")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimSPGains(cross(cur))
	assertCustody(t)
}

func TestSP_epoch_depletion_preserves_gains_and_new_deposits_get_no_past_gain(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 22100000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	Liquidate(cross(cur), bob)
	if spEpoch != 1 || spTotal != 0 || SPDepositOf(alice) != 0 || SPGainOf(alice) > 39800000 || SPGainOf(alice) < 39799999 {
		t.Fatal("epoch depletion")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositSP(cross(cur), 10000000)
	if SPGainOf(alice) != 0 || SPDepositOf(alice) != 10000000 {
		t.Fatal("new snapshot inherited past gains")
	}
	priceSource = testFeed{0, false}
	WithdrawSP(cross(cur), 10000000)
	assertCustody(t)
}

func TestLiquidation_batch_preflights_coverage_is_bounded_and_frozen(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 30000000)
	for _, who := range []address{bob, carol} {
		testing.SetRealm(testing.NewUserRealm(who))
		fundNative(40000000)
		OpenTrove(cross(cur), 20000000)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	oldDebt, oldColl, oldP := totalDebt, totalCollateral, spP
	expect(t, ErrSPInsufficient, func() { LiquidateBatch(cross(cur), 2) })
	if totalDebt != oldDebt || totalCollateral != oldColl || spP != oldP {
		t.Fatal("insufficient batch mutated state")
	}
	DepositSP(cross(cur), 30000000)
	priceSource = testFeed{0, false}
	expect(t, ErrOracleUnavailable, func() { Liquidate(cross(cur), bob) })
	expect(t, ErrOracleUnavailable, func() { LiquidateBatch(cross(cur), 10) })
	priceSource = testFeed{50000000, true}
	if LiquidateBatch(cross(cur), 1000) != 2 {
		t.Fatal("batch must stop at healthy trove")
	}
	expect(t, ErrNotLiquidatable, func() { Liquidate(cross(cur), alice) })
	assertCustody(t)
}

func TestSP_pure_scale_rescaling_keeps_remainders_and_old_epoch_is_zero(t *testing.T) {
	p, scales := offsetProduct(spPrecision, 1000000000000, 999999999999)
	if scales != 1 || p != 1000000000000000 {
		t.Fatal("scale rescale")
	}
	s := spSnapshot{1000000000000, spPrecision, spSum128{}, 0, 0}
	if compounded(s, p, 0, 1) != 1 || compounded(s, p, 1, 0) != 0 {
		t.Fatal("scaled principal or epoch")
	}
	p, scales = offsetProduct(1000000001, 9000000000000000000, 8999999999999999999)
	if scales != 3 || p != 111111111222222222 {
		t.Fatalf("extreme exact scale: %d %d", p, scales)
	}
	// Intermediate a*b/d is larger than uint64; final result is representable.
	if mulDivScaled(9000000000000000000, spPrecision, 1000000000, spPrecision) != 9000000000 {
		t.Fatal("scaled division overflow")
	}
}

// Reference state recomputes each user's exact pro-rata balance independently
// after each offset. It has no product, epoch, scale, or snapshot accounting.
func poolSequence(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	Transfer(cross(cur), carol, 300000000)
	users := []address{alice, carol}
	deposits := [2]uint64{0, 0}
	gains := [2]uint64{0, 0}
	paid := [2]uint64{0, 0}
	seed := uint64(73981)
	liquidations := uint64(0)
	for step := 0; step < 100; step++ {
		idx := nextRandom(&seed) % 2
		who := users[idx]
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		switch nextRandom(&seed) % 3 {
		case 0:
			amount := uint64(1000000 + nextRandom(&seed)%10000000)
			before := banker.NewReadonlyBanker().GetCoin(who, "ugnot")
			DepositSP(cross(cur), amount)
			paid[idx] += uint64(banker.NewReadonlyBanker().GetCoin(who, "ugnot") - before)
			deposits[idx] += amount
		case 1:
			if SPDepositOf(who) > 1000000 {
				before := banker.NewReadonlyBanker().GetCoin(who, "ugnot")
				WithdrawSP(cross(cur), 1000000)
				paid[idx] += uint64(banker.NewReadonlyBanker().GetCoin(who, "ugnot") - before)
				deposits[idx] -= 1000000
			}
		case 2:
			if spTotal >= 12050000 {
				priceSource = testFeed{100000000, true}
				testing.SetRealm(testing.NewUserRealm(bob))
				fundNative(20000000)
				OpenTrove(cross(cur), 10000000)
				testing.SetOriginSend(chain.Coins{})
				priceSource = testFeed{50000000, true}
				pool := spTotal
				for j := 0; j < 2; j++ {
					gains[j] += mulDiv(deposits[j], 19900000, pool)
					deposits[j] = mulDiv(deposits[j], pool-12050000, pool)
				}
				Liquidate(cross(cur), bob)
				liquidations++
			}
		}
		for j := 0; j < 2; j++ {
			d := SPDepositOf(users[j])
			g := SPGainOf(users[j]) + paid[j]
			if distance(d, deposits[j]) > uint64(step+1) || distance(g, gains[j]) > uint64(step+1) {
				t.Fatalf("T04 step %d user %d: principal %d/%d gain %d/%d offsets %d", step, j, d, deposits[j], g, gains[j], liquidations)
			}
		}
		assertCustody(t)
	}
	t.Logf("T04: seed 73981, 100 operations, %d liquidations; tolerance <= one base unit per operation, entitlements <= custody", liquidations)
	if liquidations < 5 {
		t.Fatal("seed did not exercise offsets")
	}
}

func distance(a, b uint64) uint64 {
	if a > b {
		return a - b
	}
	return b - a
}
func TestT04_product_sum_matches_naive_seeded_model(cur realm, t *testing.T) {
	poolSequence(cross(cur), t)
}
func TestINV2_custody_after_every_seeded_pool_operation(cur realm, t *testing.T) {
	poolSequence(cross(cur), t)
}

func TestSP_real_offset_crosses_scale_and_keeps_claims_bounded(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000000)
	OpenTrove(cross(cur), 2000000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 1005002000001)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(2000000000000)
	OpenTrove(cross(cur), 1000000000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	Liquidate(cross(cur), bob)
	if spScale != 1 || spTotal != 1 || SPDepositOf(alice) > 1 {
		t.Fatal("real scale offset")
	}
	assertCustody(t)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimSPGains(cross(cur))
	assertCustody(t)
}

func TestLiquidateBatch_never_touches_more_than_ten_troves(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 500000000)
	for i := 0; i < 11; i++ {
		who := chain.PackageAddress("gno.land/r/test/batch/" + u(uint64(i)))
		testing.SetRealm(testing.NewUserRealm(who))
		fundNative(40000000)
		OpenTrove(cross(cur), 20000000)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	if LiquidateBatch(cross(cur), 100) != 10 || troves.Size() != 2 {
		t.Fatal("batch bound")
	}
	assertCustody(t)
}

func TestSP_low_oracle_price_liquidation_handles_GNOT_sum_above_uint64(cur realm, t *testing.T) {
	fixture(cross(cur))
	priceSource = testFeed{20000, true}
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(100000000000000)
	OpenTrove(cross(cur), 1000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 50000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(200000000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{OracleMinPrice, true}
	Liquidate(cross(cur), bob)
	if spSum(spEpoch, spScale).hi == 0 || SPGainOf(alice) != 199000000000 || SPDepositOf(alice) != 27900000 {
		t.Fatal("128-bit S at minimum sane price")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimSPGains(cross(cur))
	assertCustody(t)
}

func TestSP_fixed_width_sum_division_and_gain_are_exact(t *testing.T) {
	// (2^128-1)/3, independently known repeating hexadecimal digits.
	q := divide192([3]uint64{1<<64 - 1, 1<<64 - 1, 0}, 3)
	if q[0] != 0x5555555555555555 || q[1] != 0x5555555555555555 || q[2] != 0 {
		t.Fatal("wide division")
	}
	sum := weightedSum(199000000000, spPrecision, 50000000)
	if sum.hi == 0 || sumEntitlement(50000000, sum, spPrecision, 0) != 199000000000 {
		t.Fatal("wide gain")
	}
	if sumEntitlement(50000000, sum, spPrecision, 1) != 199 || sumEntitlement(50000000, sum, spPrecision, 2) != 0 {
		t.Fatal("wide scaled gain")
	}
	if sumSubtract(sumAdd(sum, sum), sum) != sum {
		t.Fatal("wide add/subtract")
	}
}

func TestSP_precision_guard_refuses_oversized_new_snapshot_without_touching_existing_funds(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000000000)
	OpenTrove(cross(cur), 1000000000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 102500002)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(200000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	Liquidate(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	before, balance := SPDepositOf(alice), BalanceOf(alice)
	expect(t, ErrMath, func() { DepositSP(cross(cur), spP+1) })
	if SPDepositOf(alice) != before || BalanceOf(alice) != balance {
		t.Fatal("precision rejection mutated funds")
	}
	ClaimSPGains(cross(cur))
	assertCustody(t)
}

// Quotients generated independently with Python integers (seed 941).
func TestSP_wide_division_matches_independent_integer_vectors(cur realm, t *testing.T) {
	cases := []struct {
		words    [3]uint64
		divisor  uint64
		expected [3]uint64
	}{
		{[3]uint64{18446744073709551615, 18446744073709551615, 18446744073709551615}, 9000000000000000000, [3]uint64{2817447943960817945, 915663732685170486, 2}},
		{[3]uint64{18446744073709551615, 18446744073709551615, 0}, 3, [3]uint64{6148914691236517205, 6148914691236517205, 0}},
		{[3]uint64{9760576725185134088, 7324334124454692498, 15748457686650692901}, 6089129546837557331, [3]uint64{9986284751589653358, 10815756050245742584, 2}},
		{[3]uint64{7724270991597091148, 14332920389048447574, 14773820515674629139}, 2946284347024374599, [3]uint64{6974398869149002657, 265459596485985651, 5}},
		{[3]uint64{697082090446020033, 13659133123253772184, 17767419373272549675}, 3082820044914154680, [3]uint64{15244087087376365555, 14081612104306444867, 5}},
		{[3]uint64{18236113020154967114, 17516381643739383938, 15285933409060895838}, 6159633438259360108, [3]uint64{17567575328555050254, 8884512175339703191, 2}},
		{[3]uint64{17824482842824829362, 258371339240378316, 16066425794491703134}, 8419747302321583815, [3]uint64{14372751038463158600, 16753034989554599061, 1}},
		{[3]uint64{4918026045147334870, 16531000667111932622, 11020970173697602620}, 6607579663255729794, [3]uint64{621912379253175582, 12321105365734690320, 1}},
		{[3]uint64{9201668816081380073, 3741738699736285444, 16833445624253372282}, 7495768969932544495, [3]uint64{15103114102737337657, 4532850438374091689, 2}},
		{[3]uint64{2006055168453162551, 1780216650466621417, 5624705188507859393}, 1112294071215591638, [3]uint64{573259935201411808, 1048712566725713423, 5}},
		{[3]uint64{1440749532821236618, 17207897924932878184, 9750341273480671617}, 5653843425548288294, [3]uint64{1835439465611506914, 13365606669941061973, 1}},
		{[3]uint64{14064794476309893106, 5488034801227258286, 3085791117635410839}, 4669432251081790755, [3]uint64{11528036020530820122, 12190518236721177145, 0}},
	}
	for _, c := range cases {
		if divide192(c.words, c.divisor) != c.expected {
			t.Fatal("wide quotient differs from independent reference")
		}
	}
	if sumEntitlement(maxAmount, spSum128{1<<64 - 1, 1<<64 - 1}, spScaleFactor, 5) != 3138 {
		t.Fatal("fifth-scale gain was lost")
	}
	expect(t, ErrMath, func() { failSum(cross(cur), false) })
	expect(t, ErrMath, func() { failSum(cross(cur), true) })
}

// Overflow panics must cross a test boundary for revive to observe them.
func failSum(cur realm, subtract bool) {
	if subtract {
		sumSubtract(spSum128{}, spSum128{1, 0})
	} else {
		sumAdd(spSum128{1<<64 - 1, 1<<64 - 1}, spSum128{1, 0})
	}
}

func TestT02_liquidation_refuses_net_only_coverage_and_exact_full_debt_depletes_SP(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(1000000000)
	OpenTrove(cross(cur), 100000000)
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 20100000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	old := GetTrove(bob)
	supply, reserve, reward := TotalSupply(), BalanceOf(reserveAddress), BalanceOf(bob)
	expect(t, ErrSPInsufficient, func() { Liquidate(cross(cur), bob) })
	expect(t, ErrSPInsufficient, func() { LiquidateBatch(cross(cur), 1) })
	if GetTrove(bob) != old || TotalSupply() != supply || BalanceOf(reserveAddress) != reserve || BalanceOf(bob) != reward || spTotal != 20100000 {
		t.Fatal("net-only SP coverage must fail before any state change or reward")
	}
	assertCustody(t)
	testing.SetRealm(testing.NewUserRealm(alice))
	DepositSP(cross(cur), LiquidationReserve)
	Liquidate(cross(cur), bob)
	if spTotal != 0 || spEpoch != 1 || TotalSupply() != supply-old.Debt || BalanceOf(alice) != 79900000 {
		t.Fatal("full-debt burn and reserve reward on exact depletion")
	}
	assertCustody(t)
}

func TestINV1_supply_equals_debt_after_every_seeded_full_debt_liquidation(cur realm, t *testing.T) {
	poolSequence(cross(cur), t)
}
