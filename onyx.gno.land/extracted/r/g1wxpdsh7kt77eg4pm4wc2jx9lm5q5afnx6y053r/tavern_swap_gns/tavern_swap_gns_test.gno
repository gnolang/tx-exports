package tavern_swap_gns

import (
	"testing"

	"chain"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/tests/vm/test20"
)

// test20 TST stands in for GNS in these tests: the swap resolves its
// token through the registry by key, exactly as on chain.
const testTokenKey = "gno.land/r/tests/vm/test20.TST"

func swapAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/tavern_swap_gns")
}

func resetState() {
	gnsTokenKey = testTokenKey
	reserveGnot = 0
	reserveGns = 0
	totalShares = 0
	lpShares = make(map[address]int64)
	totalFeesGnot = 0
	totalFeesGns = 0
	feesToVaultGnot = 0
	feesToVaultGns = 0
	totalSwaps = 0
	totalVolumeGnot = 0
	totalVolumeGns = 0
}

// mintTST gives a user test tokens.
func mintTST(user address, amount int64) {
	if err := test20.PrivateLedger.Mint(user, amount); err != nil {
		panic(err.Error())
	}
}

// approveTST approves the swap realm to pull a user's test tokens.
func approveTST(cur realm, user address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	teller := test20.Token.RealmTeller(0, cur)
	if err := teller.Approve(0, cur, swapAddr(), amount); err != nil {
		panic(err.Error())
	}
}

// addLiq deposits GNOT + approved GNS as user, returns shares minted.
// It also issues the same GNOT to the realm so later GNOT payouts
// have a balance to draw on (mirroring the on-chain receipt).
func addLiq(cur realm, user address, gnot, gns int64) int64 {
	testing.IssueCoins(swapAddr(), chain.Coins{{Denom: "ugnot", Amount: gnot}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: gnot}})
	return AddLiquidity(cross(cur), gns)
}

// seedPool builds the standard 5 GNOT / 50 TST pool (10 TST per GNOT)
// with a fresh first LP named `name` (a fresh address per test keeps
// the shared test20 ledger balances independent).
func seedPool(cur realm, t *testing.T, name string) address {
	alice := testutils.TestAddress(name)
	mintTST(alice, 100_000_000)
	approveTST(cur, alice, 50_000_000)
	shares := addLiq(cur, alice, 5_000_000, 50_000_000)
	uassert.Equal(t, int64(5_000_000), shares)
	g, a := Reserves()
	uassert.Equal(t, int64(5_000_000), g)
	uassert.Equal(t, int64(50_000_000), a)
	return alice
}

func TestAddLiquidity(cur realm, t *testing.T) {
	resetState()
	seedPool(cur, t, "alice")

	// Bob adds at the pool ratio: 1 GNOT + 10 TST -> 1,000,000 shares.
	bob := testutils.TestAddress("bob")
	mintTST(bob, 20_000_000)
	approveTST(cur, bob, 10_000_000)
	shares := addLiq(cur, bob, 1_000_000, 10_000_000)
	uassert.Equal(t, int64(1_000_000), shares)
	uassert.Equal(t, int64(6_000_000), TotalShares())
	g, a := Reserves()
	uassert.Equal(t, int64(6_000_000), g)
	uassert.Equal(t, int64(60_000_000), a)

	// Off-ratio deposit panics instead of donating the excess.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "add liquidity at the pool ratio (within 1%)", func() {
		AddLiquidity(cross(cur), 20_000_000)
	})
}

func TestSwapGnotForGns(cur realm, t *testing.T) {
	resetState()
	alice := seedPool(cur, t, "alice-gnot")

	// Quote first: 100,000 ugnot in against (5,000,000, 50,000,000).
	// inWithFee = 99,700,000; out = 99,700,000*50,000,000 /
	// (5,000,000*1000 + 99,700,000) = 977,508 (integer division).
	uassert.Equal(t, int64(977_508), QuoteGnotToGns(100_000))

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000}})
	out := SwapGnotForGns(cross(cur), 0)
	uassert.Equal(t, int64(977_508), out)

	// Reserves: GNOT +100,000 - 50 vault cut; GNS -977,508.
	g, a := Reserves()
	uassert.Equal(t, int64(5_099_950), g)
	uassert.Equal(t, int64(49_022_492), a)

	// Fees: 0.3% of 100,000 = 300 ugnot; vault cut 100,000/2000 = 50.
	gf, af, vg, va := Fees()
	uassert.Equal(t, int64(300), gf)
	uassert.Equal(t, int64(0), af)
	uassert.Equal(t, int64(50), vg)
	uassert.Equal(t, int64(0), va)

	// Stats and balances.
	swaps, vgnot, vgns := SwapStats()
	uassert.Equal(t, int64(1), swaps)
	uassert.Equal(t, int64(100_000), vgnot)
	uassert.Equal(t, int64(0), vgns)
	uassert.Equal(t, int64(50_000_000+977_508), test20.Token.BalanceOf(alice))

	// Slippage protection: minOut above the quote panics.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000}})
	uassert.AbortsWithMessage(t, cur, "slippage: output below minOut", func() {
		SwapGnotForGns(cross(cur), 977_509)
	})
}

func TestSwapGnsForGnot(cur realm, t *testing.T) {
	resetState()
	alice := seedPool(cur, t, "alice-gns")

	// Quote: 1,000,000 TST in against (50,000,000, 5,000,000).
	// inWithFee = 997,000,000; out = 997,000,000*5,000,000 /
	// (50,000,000*1000 + 997,000,000) = 97,750 (integer division).
	uassert.Equal(t, int64(97_750), QuoteGnsToGnot(1_000_000))

	approveTST(cur, alice, 1_000_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	out := SwapGnsForGnot(cross(cur), 1_000_000, 0)
	uassert.Equal(t, int64(97_750), out)

	// Reserves: GNS +1,000,000 (the whole 0.3% fee stays in the pool —
	// no GNS vault cut, by design); GNOT -97,750.
	g, a := Reserves()
	uassert.Equal(t, int64(4_902_250), g)
	uassert.Equal(t, int64(51_000_000), a)

	// Fees: 0.3% of 1,000,000 = 3,000 TST, all kept in the pool;
	// vault cuts are 0 on the GNS side (only GNOT-side swaps forward
	// a cut to the vault).
	gf, af, vg, va := Fees()
	uassert.Equal(t, int64(0), gf)
	uassert.Equal(t, int64(3_000), af)
	uassert.Equal(t, int64(0), vg)
	uassert.Equal(t, int64(0), va)

	// Alice's TST: 100,000,000 minted - 50,000,000 pooled - 1,000,000 swapped.
	uassert.Equal(t, int64(49_000_000), test20.Token.BalanceOf(alice))
	// Vault received no TST: GNS fee cuts are never forwarded.
	uassert.Equal(t, int64(0), test20.Token.BalanceOf(vaultAddr()))

	// Slippage protection.
	approveTST(cur, alice, 1_000_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "slippage: output below minOut", func() {
		SwapGnsForGnot(cross(cur), 1_000_000, 97_751)
	})
}

func TestRemoveLiquidity(cur realm, t *testing.T) {
	resetState()
	alice := seedPool(cur, t, "alice-rm")
	bob := testutils.TestAddress("bob2")
	mintTST(bob, 20_000_000)
	approveTST(cur, bob, 10_000_000)
	addLiq(cur, bob, 1_000_000, 10_000_000)
	// Pool: (6,000,000, 60,000,000), shares 6,000,000 (Alice 5M, Bob 1M).

	// Alice removes half her shares: 2,500,000 of 6,000,000.
	testing.SetRealm(testing.NewUserRealm(alice))
	gout, aout := RemoveLiquidity(cross(cur), 2_500_000)
	uassert.Equal(t, int64(2_500_000), gout)
	uassert.Equal(t, int64(25_000_000), aout)
	g, a := Reserves()
	uassert.Equal(t, int64(3_500_000), g)
	uassert.Equal(t, int64(35_000_000), a)
	uassert.Equal(t, int64(3_500_000), TotalShares())
	uassert.Equal(t, int64(2_500_000), LPShares(alice))
	// Alice's TST: 50,000,000 left after seeding + 25,000,000 returned.
	uassert.Equal(t, int64(75_000_000), test20.Token.BalanceOf(alice))

	// Removing more than owned panics.
	uassert.AbortsWithMessage(t, cur, "not enough LP shares", func() {
		RemoveLiquidity(cross(cur), 2_500_001)
	})
}

func TestSwapEmptyPool(cur realm, t *testing.T) {
	resetState()
	uassert.PanicsWithMessage(t, cur, "pool is empty", func() {
		QuoteGnotToGns(100_000)
	})
}
