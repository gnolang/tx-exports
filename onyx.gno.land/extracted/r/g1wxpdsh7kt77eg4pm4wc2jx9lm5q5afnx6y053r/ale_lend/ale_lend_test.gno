package ale_lend

import (
	"testing"

	"chain"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/tests/vm/test20"
)

// test20 TST stands in for ALE in these tests.
const testTokenKey = "gno.land/r/tests/vm/test20.TST"

func lendAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_lend")
}

func resetState() {
	aleTokenKey = testTokenKey
	alePrice = defaultAlePrice
	totalSupplied = 0
	totalBorrowed = 0
	totalSupplyShares = 0
	totalBorrowShares = 0
	reserve = 0
	lastAccrualHeight = testing.GetContext().Height
	supplyShares = make(map[address]int64)
	borrowShares = make(map[address]int64)
	collateral = make(map[address]int64)
}

func mintTST(user address, amount int64) {
	if err := test20.PrivateLedger.Mint(user, amount); err != nil {
		panic(err.Error())
	}
}

func approveTST(cur realm, user address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	teller := test20.Token.RealmTeller(0, cur)
	if err := teller.Approve(0, cur, lendAddr(), amount); err != nil {
		panic(err.Error())
	}
}

// supplyAs supplies GNOT as user. IssueCoins mirrors the on-chain
// receipt so later GNOT payouts have a balance to draw on.
func supplyAs(cur realm, user address, amount int64) int64 {
	testing.IssueCoins(lendAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	return Supply(cross(cur), amount)
}

func withdrawAs(cur realm, user address, shares int64) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return Withdraw(cross(cur), shares)
}

func addCollAs(cur realm, user address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return AddCollateral(cross(cur), amount)
}

func borrowAs(cur realm, user address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return Borrow(cross(cur), amount)
}

func repayAs(cur realm, user address, amount int64) int64 {
	testing.IssueCoins(lendAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	return Repay(cross(cur), amount)
}

func TestSupplyWithdraw(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")

	shares := supplyAs(cur, alice, 2_000_000)
	uassert.Equal(t, int64(2_000_000), shares)
	uassert.Equal(t, int64(2_000_000), SupplyBalance(alice))
	sup, bor, res, csh, _, _ := PoolStats()
	uassert.Equal(t, int64(2_000_000), sup)
	uassert.Equal(t, int64(0), bor)
	uassert.Equal(t, int64(0), res)
	uassert.Equal(t, int64(2_000_000), csh)

	out := withdrawAs(cur, alice, 500_000)
	uassert.Equal(t, int64(500_000), out)
	uassert.Equal(t, int64(1_500_000), SupplyBalance(alice))

	uassert.AbortsWithMessage(t, cur, "not enough supply shares", func() {
		Withdraw(cross(cur), 1_500_001)
	})
}

func TestBorrowAndInterest(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")

	supplyAs(cur, alice, 10_000_000)
	mintTST(bob, 100_000_000)
	approveTST(cur, bob, 20_000_000)
	addCollAs(cur, bob, 20_000_000) // 20 ALE, value 2,000,000 ugnot
	uassert.Equal(t, int64(20_000_000), CollateralOf(bob))

	// 50% factor: max borrow 1,000,000. Borrow 800,000 -> HF 1.25.
	borrowAs(cur, bob, 800_000)
	uassert.Equal(t, int64(800_000), BorrowBalance(bob))
	uassert.Equal(t, int64(125), HealthFactor(bob))
	sup, bor, res, csh, _, _ := PoolStats()
	uassert.Equal(t, int64(10_000_000), sup)
	uassert.Equal(t, int64(800_000), bor)
	uassert.Equal(t, int64(9_200_000), csh)

	// One more ugnot past the limit panics.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "borrow exceeds the 50% collateral limit", func() {
		Borrow(cross(cur), 200_001)
	})

	// 1000 blocks pass. Utilization 800,000/10,000,000 = 8% ->
	// rate = 100 + 80,000*400/1,000,000 = 132 per 1e9 per block.
	// Interest = 800,000*132*1000/1e9 = 105 (integer division).
	// Suppliers +94 (90%), reserve +10 (10%).
	testing.SkipHeights(1000)
	remaining := repayAs(cur, bob, 1_000)
	uassert.Equal(t, int64(799_106), remaining)
	uassert.Equal(t, int64(799_106), BorrowBalance(bob))
	sup, bor, res, _, _, _ = PoolStats()
	uassert.Equal(t, int64(10_000_094), sup)
	uassert.Equal(t, int64(799_106), bor)
	uassert.Equal(t, int64(11), res)
	// Alice owns all supply shares: her balance grew by the interest.
	uassert.Equal(t, int64(10_000_094), SupplyBalance(alice))
	// Health factor improved as debt shrank: 2,000,000*50/100/799,106 = 125.
	uassert.Equal(t, int64(125), HealthFactor(bob))
}

func TestRepayFullWithRefund(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice3")
	bob := testutils.TestAddress("bob3")

	supplyAs(cur, alice, 5_000_000)
	mintTST(bob, 50_000_000)
	approveTST(cur, bob, 10_000_000)
	addCollAs(cur, bob, 10_000_000) // 10 ALE, value 1,000,000 ugnot
	borrowAs(cur, bob, 400_000)

	// 100 blocks: rate 132, interest = 400,000*132*100/1e9 = 5.
	// Suppliers +4, reserve +0 (5*10/100 rounds to 0).
	testing.SkipHeights(100)
	remaining := repayAs(cur, bob, 500_000) // overpay: debt 400,005, refund 99,995
	uassert.Equal(t, int64(0), remaining)
	uassert.Equal(t, int64(0), BorrowBalance(bob))
	sup, bor, res, csh, _, bsh := PoolStats()
	uassert.Equal(t, int64(5_000_004), sup)
	uassert.Equal(t, int64(0), bor)
	uassert.Equal(t, int64(0), res)
	uassert.Equal(t, int64(5_000_004), csh)
	uassert.Equal(t, int64(0), bsh)

	// Nothing left to repay.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	uassert.AbortsWithMessage(t, cur, "nothing to repay", func() {
		Repay(cross(cur), 1)
	})
}

func TestRemoveCollateralGuard(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice4")
	bob := testutils.TestAddress("bob4")

	supplyAs(cur, alice, 5_000_000)
	mintTST(bob, 50_000_000)
	approveTST(cur, bob, 10_000_000)
	addCollAs(cur, bob, 10_000_000) // 10 ALE, value 1,000,000 ugnot
	borrowAs(cur, bob, 400_000)     // HF 1.25

	// Removing 3 ALE leaves 7 ALE (700,000 value, max 350,000 < 400,000).
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "removal would drop the health factor below 1.00", func() {
		RemoveCollateral(cross(cur), 3_000_000)
	})
	// Removing 1 ALE leaves 9 ALE (900,000 value, max 450,000): fine.
	remaining := RemoveCollateral(cross(cur), 1_000_000)
	uassert.Equal(t, int64(9_000_000), remaining)
	uassert.Equal(t, int64(9_000_000), CollateralOf(bob))
}

func TestSetAlePrice(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice5")
	bob := testutils.TestAddress("bob5")
	owner = alice

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the owner can set the price", func() {
		SetAlePrice(cross(cur), 200_000)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	SetAlePrice(cross(cur), 200_000)
	uassert.Equal(t, int64(200_000), AlePrice())
	uassert.AbortsWithMessage(t, cur, "price must be between 1 and 10000000 ugnot per ALE", func() {
		SetAlePrice(cross(cur), 0)
	})
}

func TestWithdrawLiquidityLimit(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice6")
	bob := testutils.TestAddress("bob6")

	supplyAs(cur, alice, 1_000_000)
	mintTST(bob, 50_000_000)
	approveTST(cur, bob, 18_000_000)
	addCollAs(cur, bob, 18_000_000) // 18 ALE, value 1,800,000 ugnot
	borrowAs(cur, bob, 900_000)     // cash left: 100,000

	// Alice cannot withdraw more than the 100,000 cash.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "not enough liquidity: try a smaller withdrawal", func() {
		Withdraw(cross(cur), 1_000_000)
	})
	// A 100,000 withdrawal fits exactly.
	out := Withdraw(cross(cur), 100_000)
	uassert.Equal(t, int64(100_000), out)
}
