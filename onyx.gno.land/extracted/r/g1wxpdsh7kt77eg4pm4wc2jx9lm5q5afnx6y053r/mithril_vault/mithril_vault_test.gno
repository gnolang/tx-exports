package mithril_vault

import (
	"testing"

	"chain"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/tests/vm/test20"
)

// test20 TST stands in for ALE in these tests.
const testTokenKey = "gno.land/r/tests/vm/test20.TST"

// testStakers records who staked in the current test so cleanup can
// unstake them: the test20 ledger (and the vault's balances) persist
// across tests, and leftover stakes would corrupt the next test's
// balance-diff fee sync.
var testStakers []address

func vaultAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/mithril_vault")
}

func resetState() {
	aleTokenKey = testTokenKey
	totalStaked = 0
	accPerShareGnot = 0
	accPerShareAle = 0
	accGnotFees = 0
	accAleFees = 0
	totalClaimedGnot = 0
	totalClaimedAle = 0
	firstFeeHeight = 0
	stake = make(map[address]int64)
	rewardDebtGnot = make(map[address]int64)
	rewardDebtAle = make(map[address]int64)
	claimedGnot = make(map[address]int64)
	claimedAle = make(map[address]int64)
	testStakers = []address{}
}

func mintTST(user address, amount int64) {
	if err := test20.PrivateLedger.Mint(user, amount); err != nil {
		panic(err.Error())
	}
}

func approveTST(cur realm, user address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	teller := test20.Token.RealmTeller(0, cur)
	if err := teller.Approve(0, cur, vaultAddr(), amount); err != nil {
		panic(err.Error())
	}
}

func stakeAs(cur realm, user address, amount int64) int64 {
	testStakers = append(testStakers, user)
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return Stake(cross(cur), amount)
}

// cleanupStakes unstakes everyone who staked in this test, returning
// their ALE and auto-claiming rewards, so the vault's balances are
// empty for the next test.
func cleanupStakes(cur realm) {
	for _, user := range testStakers {
		if StakeOf(user) > 0 {
			testing.SetRealm(testing.NewUserRealm(user))
			testing.SetOriginSend(chain.Coins{})
			Unstake(cross(cur), StakeOf(user))
		}
	}
}

// simulateFees pretends TavernSwap forwarded fee revenue: GNOT via
// the bank and ALE via the token ledger, straight to the vault.
func simulateFees(gnot, ale int64) {
	if gnot > 0 {
		testing.IssueCoins(vaultAddr(), chain.Coins{{Denom: "ugnot", Amount: gnot}})
	}
	if ale > 0 {
		mintTST(vaultAddr(), ale)
	}
}

func TestStakeNoFees(cur realm, t *testing.T) {
	resetState()
	defer cleanupStakes(cur)
	alice := testutils.TestAddress("alice")
	mintTST(alice, 10_000_000)
	approveTST(cur, alice, 10_000_000)

	staked := stakeAs(cur, alice, 10_000_000)
	uassert.Equal(t, int64(10_000_000), staked)
	uassert.Equal(t, int64(10_000_000), StakeOf(alice))

	// Zero fees in, zero rewards out — no fake yield.
	g, a := PendingRewards(alice)
	uassert.Equal(t, int64(0), g)
	uassert.Equal(t, int64(0), a)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	cg, ca := Claim(cross(cur))
	uassert.Equal(t, int64(0), cg)
	uassert.Equal(t, int64(0), ca)
	st, gf, af, _, _, fh := VaultStats()
	uassert.Equal(t, int64(10_000_000), st)
	uassert.Equal(t, int64(0), gf)
	uassert.Equal(t, int64(0), af)
	uassert.Equal(t, int64(0), fh)

	// Below the 1 ALE minimum panics.
	uassert.AbortsWithMessage(t, cur, "stake at least 1 ALE (1000000 base units)", func() {
		Stake(cross(cur), 999_999)
	})
}

func TestFeeShare(cur realm, t *testing.T) {
	resetState()
	defer cleanupStakes(cur)
	alice := testutils.TestAddress("alice2")
	bob := testutils.TestAddress("bob2")
	mintTST(alice, 10_000_000)
	mintTST(bob, 30_000_000)
	approveTST(cur, alice, 10_000_000)
	approveTST(cur, bob, 30_000_000)
	stakeAs(cur, alice, 10_000_000) // 25% of the stake
	stakeAs(cur, bob, 30_000_000)   // 75% of the stake

	// 400,000 ugnot + 800,000 TST of swap fees arrive.
	simulateFees(400_000, 800_000)
	SyncFees(cross(cur))
	st, gf, af, _, _, fh := VaultStats()
	uassert.Equal(t, int64(40_000_000), st)
	uassert.Equal(t, int64(400_000), gf)
	uassert.Equal(t, int64(800_000), af)
	uassert.Equal(t, testing.GetContext().Height, fh)

	// Exact pro-rata split: Alice 100,000 / 200,000; Bob 300,000 / 600,000.
	ga, aa := PendingRewards(alice)
	uassert.Equal(t, int64(100_000), ga)
	uassert.Equal(t, int64(200_000), aa)
	gb, ab := PendingRewards(bob)
	uassert.Equal(t, int64(300_000), gb)
	uassert.Equal(t, int64(600_000), ab)

	// Alice claims her share.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	cg, ca := Claim(cross(cur))
	uassert.Equal(t, int64(100_000), cg)
	uassert.Equal(t, int64(200_000), ca)
	ga, aa = PendingRewards(alice)
	uassert.Equal(t, int64(0), ga)
	uassert.Equal(t, int64(0), aa)
	cga, caa := ClaimedOf(alice)
	uassert.Equal(t, int64(100_000), cga)
	uassert.Equal(t, int64(200_000), caa)

	// Bob claims the rest; a second sync finds nothing new.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	cg, ca = Claim(cross(cur))
	uassert.Equal(t, int64(300_000), cg)
	uassert.Equal(t, int64(600_000), ca)
	SyncFees(cross(cur))
	_, gf, af, tcg, tca, _ := VaultStats()
	uassert.Equal(t, int64(400_000), gf)
	uassert.Equal(t, int64(800_000), af)
	uassert.Equal(t, int64(400_000), tcg)
	uassert.Equal(t, int64(800_000), tca)
	gb, ab = PendingRewards(bob)
	uassert.Equal(t, int64(0), gb)
	uassert.Equal(t, int64(0), ab)
}

func TestFeesBeforeStake(cur realm, t *testing.T) {
	resetState()
	defer cleanupStakes(cur)
	alice := testutils.TestAddress("alice3")
	bob := testutils.TestAddress("bob3")

	// Fees arrive while nobody is staked: they wait, unassigned.
	simulateFees(400_000, 0)
	SyncFees(cross(cur))
	_, gf, _, _, _, _ := VaultStats()
	uassert.Equal(t, int64(0), gf) // not synced: no stakers yet

	// Alice and Bob stake. The waiting fees are assigned at the first
	// sync with stakers present, which runs inside Alice's Stake call
	// while she is the only staker -- so she takes all 400,000 and Bob
	// (who stakes after the sync) takes none. Documented rule.
	mintTST(alice, 10_000_000)
	mintTST(bob, 30_000_000)
	approveTST(cur, alice, 10_000_000)
	approveTST(cur, bob, 30_000_000)
	stakeAs(cur, alice, 10_000_000)
	stakeAs(cur, bob, 30_000_000)
	SyncFees(cross(cur))
	ga, _ := PendingRewards(alice)
	uassert.Equal(t, int64(400_000), ga)
	gb, _ := PendingRewards(bob)
	uassert.Equal(t, int64(0), gb)
}

func TestUnstakeAutoClaim(cur realm, t *testing.T) {
	resetState()
	defer cleanupStakes(cur)
	alice := testutils.TestAddress("alice4")
	mintTST(alice, 10_000_000)
	approveTST(cur, alice, 10_000_000)
	stakeAs(cur, alice, 10_000_000)

	// Sole staker: all 100,000 ugnot of fees are hers.
	simulateFees(100_000, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	ret, g, a := Unstake(cross(cur), 4_000_000)
	uassert.Equal(t, int64(4_000_000), ret)
	uassert.Equal(t, int64(100_000), g)
	uassert.Equal(t, int64(0), a)
	uassert.Equal(t, int64(6_000_000), StakeOf(alice))
	// Her ALE: 4,000,000 returned, 6,000,000 still staked.
	uassert.Equal(t, int64(4_000_000), test20.Token.BalanceOf(alice))

	uassert.AbortsWithMessage(t, cur, "not enough staked ALE", func() {
		Unstake(cross(cur), 6_000_001)
	})
}
