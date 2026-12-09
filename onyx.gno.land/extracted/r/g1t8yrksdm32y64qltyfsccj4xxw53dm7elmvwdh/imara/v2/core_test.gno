package imara

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
)

const alice = address("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
const bob = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

var carol = chain.PackageAddress("gno.land/r/test/carol")

// A test-only source. No public entry point accepts a caller-provided source.
type testFeed struct {
	price     uint64
	available bool
}

func (f testFeed) Price() (uint64, bool, string) { return f.price, f.available, "test fixture" }

func fixture(cur realm) {
	balance := banker.NewReadonlyBanker().GetCoin(realmAddress, "ugnot")
	if balance > 0 {
		sendGNOT(cur, alice, uint64(balance))
	}
	troves, troveIndex = avl.Tree{}, avl.Tree{}
	rewardSnapshots = avl.Tree{}
	totalStakes, totalStakesSnapshot, totalCollateralSnapshot = 0, 0, 0
	lGNOT, lIMD = spSum128{}, spSum128{}
	redistributedCollateral, redistributedDebt = 0, 0
	spP, spEpoch, spScale = spPrecision, 0, 0
	spTotal, spCollateral, unallocatedRedemptionFees = 0, 0, 0
	spSums, spDepositors = avl.Tree{}, avl.Tree{}
	surplusBalances, totalSurplus = avl.Tree{}, 0
	savingsShares, totalSavingsShares = avl.Tree{}, 0
	totalCollateral, totalDebt = 0, 0
	token, ledger = grc20.NewToken("Imara Dollar", "IMD", 6, 0, cur)
	priceSource = testFeed{100000000, true}
	demoPrice, demoHeight, demoSet = 0, 0, false
	testing.SetHeight(100)
	savingsLaunchHeight, totalSavingsFees = 100, 0
}

func fundNative(amount uint64) {
	testing.SetOriginSend(chain.Coins{{"ugnot", int64(amount)}})
	testing.IssueCoins(realmAddress, chain.Coins{{"ugnot", int64(amount)}})
}

func expect(t *testing.T, code string, f func()) {
	r := revive(f)
	if r != code {
		t.Fatalf("wanted %s, got %v", code, r)
	}
}

func assertCore(t *testing.T) {
	var debt, coll uint64
	for i := 0; i < troves.Size(); i++ {
		key, value := troves.GetByIndex(i)
		tr := value.(Trove)
		debt += tr.Debt
		coll += tr.Collateral
		if !troveIndex.Has(indexKey(tr.Collateral, tr.Debt, address(key))) {
			t.Fatal("missing index key")
		}
		if tr.Debt-LiquidationReserve < MinNetDebt {
			t.Fatal("dust trove")
		}
	}
	debt += redistributedDebt
	coll += redistributedCollateral
	if debt != TotalSupply() || debt != totalDebt || coll != totalCollateral || troveIndex.Size() != troves.Size() {
		t.Fatal("INV-1 debt/supply/index mismatch")
	}
	if uint64(banker.NewReadonlyBanker().GetCoin(realmAddress, "ugnot")) < coll {
		t.Fatal("custody deficit")
	}
}

func nextRandom(seed *uint64) uint64 {
	*seed = (*seed*1664525 + 1013904223) % 4294967296
	return *seed ^ (*seed >> 16)
}

func coreSequence(cur realm, t *testing.T, checkSafety bool) {
	fixture(cross(cur))
	users := []address{alice, bob}
	for _, who := range users {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		fundNative(200000000)
		OpenTrove(cross(cur), 50000000)
		testing.SetOriginSend(chain.Coins{})
	}
	seed := uint64(81173)
	for step := 0; step < 100; step++ {
		who := users[nextRandom(&seed)%2]
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{})
		switch nextRandom(&seed) % 4 {
		case 0:
			fundNative(1000000)
			AddColl(cross(cur))
		case 1:
			Borrow(cross(cur), 10000)
		case 2:
			Repay(cross(cur), 1000)
		case 3:
			WithdrawColl(cross(cur), 1000)
		}
		assertCore(t)
		if checkSafety && icr(GetTrove(who).Collateral, GetTrove(who).Debt, 100000000) < MCRBps {
			t.Fatal("INV-3 unsafe adjustment")
		}
	}
}

func TestINV1_supply_equals_trove_debt_after_seeded_adjustments(cur realm, t *testing.T) {
	coreSequence(cross(cur), t, false)
}
func TestINV3_risk_increasing_operations_preserve_MCR(cur realm, t *testing.T) {
	coreSequence(cross(cur), t, true)
}

func TestT01_open_adjust_close_burns_debt_and_returns_collateral(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	Transfer(cross(cur), alice, 1000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(1000000)
	AddColl(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Borrow(cross(cur), 1000000)
	Repay(cross(cur), 1000000)
	WithdrawColl(cross(cur), 1000000)
	before := banker.NewReadonlyBanker().GetCoin(alice, "ugnot")
	CloseTrove(cross(cur))
	if GetTrove(alice).Debt != 0 || banker.NewReadonlyBanker().GetCoin(alice, "ugnot")-before != 100000000 {
		t.Fatal("close collateral payout")
	}
	assertCore(t)
}

func TestT06_native_deposit_refuses_non_user_wrong_denom_two_coins_and_zero(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/indirect"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000000}})
	expect(t, ErrNotUserCall, func() { OpenTrove(cross(cur), 20000000); testing.SetOriginSend(chain.Coins{}) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	for _, sent := range []chain.Coins{{}, {{"other", 1}}, {{"other", 1}, {"ugnot", 1}}, {{"ugnot", 0}}, {{"ugnot", -1}}} {
		testing.SetOriginSend(sent)
		expect(t, ErrBadSend, func() { OpenTrove(cross(cur), 20000000); testing.SetOriginSend(chain.Coins{}) })
	}
	if totalDebt != 0 || TotalSupply() != 0 {
		t.Fatal("invalid send mutated state")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/indirect"))
	expect(t, ErrNotUserCall, func() { AddColl(cross(cur)) })
}

func TestT06_dust_minimum_debt_MCR_and_overflow_refused(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginSend(chain.Coins{{"ugnot", 100000000}})
	expect(t, ErrBelowMinDebt, func() { OpenTrove(cross(cur), 1); testing.SetOriginSend(chain.Coins{}) })
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	expect(t, ErrBelowMCR, func() { OpenTrove(cross(cur), 20000000); testing.SetOriginSend(chain.Coins{}) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	expect(t, ErrBelowMinDebt, func() { Repay(cross(cur), 18100001) })
	expect(t, ErrMath, func() { Borrow(cross(cur), maxAmount) })
	expect(t, ErrBelowMCR, func() { WithdrawColl(cross(cur), 99999999) })
	assertCore(t)
}

func TestINV7_other_callers_cannot_adjust_an_owners_trove(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	old := GetTrove(alice)
	seed := uint64(778)
	for step := 0; step < 40; step++ {
		testing.SetRealm(testing.NewUserRealm(bob))
		testing.SetOriginSend(chain.Coins{})
		switch nextRandom(&seed) % 5 {
		case 0:
			expect(t, ErrNoTrove, func() { Borrow(cross(cur), 1) })
		case 1:
			expect(t, ErrNoTrove, func() { Repay(cross(cur), 1) })
		case 2:
			expect(t, ErrNoTrove, func() { WithdrawColl(cross(cur), 1) })
		case 3:
			expect(t, ErrNoTrove, func() { CloseTrove(cross(cur)) })
		case 4:
			testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
			expect(t, ErrNoTrove, func() { AddColl(cross(cur)) })
		}
		if GetTrove(alice) != old {
			t.Fatal("INV-7 another caller changed trove")
		}
		assertCore(t)
	}
}

func TestINV6_T05_frozen_calls_leave_state_and_risk_reduction_works(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	Transfer(cross(cur), alice, 1000000)
	priceSource = testFeed{0, false}
	seed := uint64(77812)
	for step := 0; step < 40; step++ {
		oldDebt, oldColl, oldSupply := totalDebt, totalCollateral, TotalSupply()
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(chain.Coins{})
		switch nextRandom(&seed) % 5 {
		case 0:
			expect(t, ErrOracleUnavailable, func() { Borrow(cross(cur), 1) })
		case 1:
			expect(t, ErrOracleUnavailable, func() { WithdrawColl(cross(cur), 1) })
		case 2:
			testing.SetOriginSend(chain.Coins{{"ugnot", 100000000}})
			expect(t, ErrOracleUnavailable, func() { OpenTrove(cross(cur), 20000000); testing.SetOriginSend(chain.Coins{}) })
		case 3:
			expect(t, ErrOracleUnavailable, func() { Liquidate(cross(cur), bob) })
		case 4:
			expect(t, ErrOracleUnavailable, func() { Redeem(cross(cur), 1, 50) })
		}
		if totalDebt != oldDebt || totalCollateral != oldColl || TotalSupply() != oldSupply {
			t.Fatal("INV-6 frozen call mutated state")
		}
		assertCore(t)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(1000000)
	AddColl(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Repay(cross(cur), 1000000)
	CloseTrove(cross(cur))
	assertCore(t)
	if !strings.Contains(Render(""), "Frozen: price unavailable") {
		t.Fatal("missing frozen reason")
	}
}

func TestOracle_quorum_range_staleness_and_live_admin_refused(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	if !validClarion(int64(OracleMinPrice), 3, true) || !validClarion(int64(OracleMaxPrice), 3, true) {
		t.Fatal("valid endpoint rejected")
	}
	if validClarion(100000000, 2, true) || validClarion(100000000, 3, false) || validClarion(-1, 3, true) || validClarion(9999, 3, true) || validClarion(int64(OracleMaxPrice+1), 3, true) {
		t.Fatal("unsafe Clarion accepted")
	}
	if !demoAvailable(100000000, true, 100, 1000) || demoAvailable(100000000, true, 100, 1001) || demoAvailable(100000000, true, 100, 99) || demoAvailable(100000000, false, 100, 100) || demoAvailable(1, true, 100, 100) {
		t.Fatal("demo freshness/range")
	}
	if InstanceKind == "live" {
		expect(t, ErrDemoOnly, func() { SetDemoPrice(cross(cur), 100000000) })
	}
	if InstanceKind == "demo" {
		deployer = alice
		SetDemoPrice(cross(cur), 100000000)
		testing.SetRealm(testing.NewUserRealm(bob))
		testing.SetOriginSend(chain.Coins{})
		expect(t, ErrNotDeployer, func() { SetDemoPrice(cross(cur), 100000000) })
	}
	priceSource = DemoFeed{}
	demoPrice = 100000000
	demoHeight = 100
	demoSet = true
	testing.SetHeight(1001)
	expect(t, ErrOracleUnavailable, func() { Borrow(cross(cur), 1) })
	demoHeight = 1001
	demoPrice = OracleMaxPrice + 1
	expect(t, ErrOracleUnavailable, func() { Borrow(cross(cur), 1) })
	assertCore(t)
}

func TestIndex_zero_padded_numeric_order_ties_and_rekey(t *testing.T) {
	a := indexKey(1, 2, alice)
	b := indexKey(1, 1, alice)
	if a >= b || len(a) != 21+len(string(alice)) || indexOwner(a) != alice {
		t.Fatal("numeric key order/roundtrip")
	}
	if (indexKey(1, 1, alice) < indexKey(1, 1, bob)) != (string(alice) < string(bob)) {
		t.Fatal("tie breaker must be address")
	}
	if indexKey(1, 0, alice) <= b {
		t.Fatal("max uint key")
	}
}

func registryPath(cur realm) string { return cur.PkgPath() + ".IMD" }

func TestToken_registry_key_and_authenticated_allowances(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	if RegistryKey() != registryPath(cross(cur)) {
		t.Fatal("registry key must omit sequence suffix")
	}
	Approve(cross(cur), bob, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	TransferFrom(cross(cur), alice, bob, 100)
	if BalanceOf(bob) != 100 || Allowance(alice, bob) != 0 {
		t.Fatal("allowance not authenticated")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	expect(t, ErrInsufficientIMD, func() { TransferFrom(cross(cur), alice, bob, 1) })
	assertCore(t)
}

func TestRender_all_pages_disclose_frozen_and_demo_modes(cur realm, t *testing.T) {
	fixture(cross(cur))
	priceSource = testFeed{0, false}
	for _, path := range []string{"", ":trove/" + string(alice), ":troves", ":params", ":sp", ":savings"} {
		page := Render(path)
		if !strings.Contains(page, "Frozen: price unavailable") || !strings.Contains(page, "Testnet only. Unaudited.") {
			t.Fatal("missing health disclosure")
		}
		if InstanceKind == "demo" && !strings.Contains(page, "DEMO —") {
			t.Fatal("missing DEMO banner")
		}
	}
	if !strings.Contains(Render("savings"), "func=DepositSavings") || !strings.Contains(Render("sp"), "func=DepositSP") {
		t.Fatal("missing transaction links")
	}
}
