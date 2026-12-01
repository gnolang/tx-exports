package meridian

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1wxcmy8ngwf2mxpa2sd3le6qhfzvt0eqv3e966n/meridian"

func resetState(arb address) {
	arbiter = arb
	nextMarketID = 1
	markets = *avl.NewTree()
	positions = *avl.NewTree()
	userMarkets = *avl.NewTree()
	totalVolumeUgnot = 0
	totalCollateralUgnot = 0
	totalTrades = 0
}

func fundRealm(amt int64) {
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: DenomUgnot, Amount: amt}})
}

func TestFullLifecycleSkewedSeedSolvency(cur realm, t *testing.T) {
	arbAddr := testutils.TestAddress("arbiter")
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	proposer := testutils.TestAddress("proposer")
	resetState(arbAddr)

	realmAddr := chain.PackageAddress(testPkgPath)
	roBank := banker.NewReadonlyBanker()
	startRealmBal := roBank.GetCoin(realmAddr, DenomUgnot)

	// 1. Creator launches a skewed 70% YES market with 10 GNOT seed
	now := time.Now().Unix()
	closeTime := now + 60 // 60s in the future (12 blocks at 5s/block)
	seed := int64(10_000_000)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: seed}})
	fundRealm(seed)
	id := CreateMarket(
		cross(cur),
		"Will Gno.land onyx-1 surpass 2M blocks before January 2027?",
		"Gno",
		"Resolves YES if onyx-1 latest_block_height reaches 2,000,000 before 2027-01-01 UTC.",
		closeTime,
		300,
		7000,
	)
	uassert.Equal(t, uint64(1), id)

	// Creator must receive YES surplus shares so pool.Yes + creator.Yes == seed
	m := getMarket(id)
	cPos := getPosition(id, creator)
	if cPos == nil || cPos.YesShares <= 0 {
		t.Fatalf("expected positive creator YES surplus on 70%% seed")
	}
	uassert.Equal(t, seed, m.Pool.YesReserve+cPos.YesShares)
	uassert.Equal(t, seed, m.Pool.NoReserve+cPos.NoShares)

	// 2. Alice buys YES with 5 GNOT
	testing.SetRealm(testing.NewUserRealm(alice))
	qBuy, err := QuoteBuy(id, true, 5_000_000)
	if err != nil {
		t.Fatalf("QuoteBuy failed: %v", err)
	}
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 5_000_000}})
	fundRealm(5_000_000)
	aliceYes := Buy(cross(cur), id, true, qBuy.OutputAmount)
	uassert.Equal(t, qBuy.OutputAmount, aliceYes)

	// 3. Bob buys NO with 3 GNOT
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 3_000_000}})
	fundRealm(3_000_000)
	bobNo := Buy(cross(cur), id, false, 1)
	if bobNo <= 0 {
		t.Fatalf("expected positive NO shares for bob")
	}

	// 4. Alice sells 40% of her YES shares back to the pool
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	sellAmt := aliceYes * 4 / 10
	qSell, err := QuoteSell(id, true, sellAmt)
	if err != nil {
		t.Fatalf("QuoteSell failed: %v", err)
	}
	aliceBalBefore := roBank.GetCoin(alice, DenomUgnot)
	payout := Sell(cross(cur), id, true, sellAmt, qSell.OutputAmount)
	uassert.Equal(t, qSell.OutputAmount, payout)
	uassert.Equal(t, aliceBalBefore+payout, roBank.GetCoin(alice, DenomUgnot))

	// Check exact collateral conservation before resolution
	aPos := getPosition(id, alice)
	bPos := getPosition(id, bob)
	uassert.Equal(t, m.CollateralUgnot, m.Pool.YesReserve+cPos.YesShares+aPos.YesShares+bPos.YesShares)
	uassert.Equal(t, m.CollateralUgnot, m.Pool.NoReserve+cPos.NoShares+aPos.NoShares+bPos.NoShares)

	// 5. Advance past CloseTime -> trading must revert, proposal succeeds
	testing.SkipHeights(20) // 20 * 5s = 100s > 60s
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 100_000}})
	uassert.AbortsWithMessage(t, cur, "meridian: market trading window has closed", func() {
		Buy(cross(cur), id, true, 1)
	})

	// Proposer submits YES with 1 GNOT bond
	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: DefaultResolutionBond}})
	fundRealm(DefaultResolutionBond)
	ProposeResolution(cross(cur), id, true, "https://onyx.gno.land/status")
	uassert.Equal(t, StatusProposed, m.Status)

	// Finalizing before challenge window expires must panic
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "meridian: challenge window has not elapsed yet", func() {
		FinalizeResolution(cross(cur), id)
	})

	// Advance past 300s challenge window -> anyone can finalize
	testing.SkipHeights(70) // 70 * 5s = 350s > 300s
	propBalBefore := roBank.GetCoin(proposer, DenomUgnot)
	FinalizeResolution(cross(cur), id)
	uassert.Equal(t, StatusResolvedYes, m.Status)
	uassert.Equal(t, propBalBefore+DefaultResolutionBond, roBank.GetCoin(proposer, DenomUgnot))

	// 6. Alice & Creator claim winning YES shares; Creator withdraws LP + fees
	testing.SetRealm(testing.NewUserRealm(alice))
	aliceClaimed := Claim(cross(cur), id)
	uassert.Equal(t, aPos.YesShares, aliceClaimed)

	// Double-claim must revert
	uassert.AbortsWithMessage(t, cur, "meridian: winnings already claimed", func() {
		Claim(cross(cur), id)
	})

	// Bob held NO shares -> cannot claim on RESOLVED_YES
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "meridian: no winning shares to claim", func() {
		Claim(cross(cur), id)
	})

	// Creator claims surplus YES shares AND withdraws remaining pool liquidity + fees
	testing.SetRealm(testing.NewUserRealm(creator))
	creatorClaimed := Claim(cross(cur), id)
	uassert.Equal(t, cPos.YesShares, creatorClaimed)

	lpOut := WithdrawLiquidity(cross(cur), id)
	if lpOut <= 0 {
		t.Fatalf("expected positive LP withdrawal")
	}

	// Double LP withdraw must revert
	uassert.AbortsWithMessage(t, cur, "meridian: liquidity already withdrawn", func() {
		WithdrawLiquidity(cross(cur), id)
	})

	// EXACT SOLVENCY CHECK: zero trapped ugnot left in the realm from this market!
	uassert.Equal(t, int64(0), m.CollateralUgnot)
	uassert.Equal(t, int64(0), m.FeesAccrued)
	uassert.Equal(t, startRealmBal, roBank.GetCoin(realmAddr, DenomUgnot))
}

func TestDisputeAndArbiterResolution(cur realm, t *testing.T) {
	arbAddr := testutils.TestAddress("arbiter")
	creator := testutils.TestAddress("creator")
	proposer := testutils.TestAddress("proposer")
	challenger := testutils.TestAddress("challenger")
	resetState(arbAddr)

	roBank := banker.NewReadonlyBanker()
	closeTime := time.Now().Unix() + 30

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 2_000_000}})
	fundRealm(2_000_000)
	id := CreateMarket(
		cross(cur),
		"Will Gnome Tavern surpass 200 total BUIDL submissions?",
		"Gno",
		"Resolves YES if DoraHacks Gnome Tavern BUIDL count >= 200 at close.",
		closeTime,
		300,
		5000,
	)

	testing.SkipHeights(10) // 50s > 30s

	// Proposer wrongly proposes YES
	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: DefaultResolutionBond}})
	fundRealm(DefaultResolutionBond)
	ProposeResolution(cross(cur), id, true, "https://dorahacks.io/hackathon/gnome-tavern")

	// Proposer cannot dispute own proposal
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: DefaultResolutionBond}})
	uassert.AbortsWithMessage(t, cur, "meridian: proposer cannot dispute their own proposal", func() {
		DisputeResolution(cross(cur), id, "self-dispute")
	})

	// Challenger disputes with matching bond
	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: DefaultResolutionBond}})
	fundRealm(DefaultResolutionBond)
	DisputeResolution(cross(cur), id, "https://dorahacks.io/hackathon/gnome-tavern/buidl")
	uassert.Equal(t, StatusDisputed, getMarket(id).Status)

	// Non-arbiter cannot resolve dispute
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "meridian: only arbiter may resolve disputes", func() {
		ResolveDispute(cross(cur), id, false)
	})

	// Arbiter resolves NO -> challenger wins both bonds (2 * DefaultResolutionBond)
	chalBalBefore := roBank.GetCoin(challenger, DenomUgnot)
	testing.SetRealm(testing.NewUserRealm(arbAddr))
	ResolveDispute(cross(cur), id, false)
	uassert.Equal(t, StatusResolvedNo, getMarket(id).Status)
	uassert.Equal(t, chalBalBefore+2*DefaultResolutionBond, roBank.GetCoin(challenger, DenomUgnot))
}

func TestPaymentGuardRejectsCodeRealm(cur realm, t *testing.T) {
	arbAddr := testutils.TestAddress("arbiter")
	creator := testutils.TestAddress("creator")
	resetState(arbAddr)

	closeTime := time.Now().Unix() + 60

	// Code realm attempting CreateMarket must be rejected
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/attacker"))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 2_000_000}})
	uassert.AbortsWithMessage(t, cur, "meridian: CreateMarket requires a direct EOA MsgCall", func() {
		CreateMarket(cross(cur), "Attack market question here?", "Other", "Criteria text here.", closeTime, 300, 5000)
	})

	// Create valid market as EOA
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 2_000_000}})
	fundRealm(2_000_000)
	id := CreateMarket(cross(cur), "Legitimate market question here?", "Other", "Criteria text here.", closeTime, 300, 5000)

	// Code realm attempting Buy must be rejected
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/attacker"))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 100_000}})
	uassert.AbortsWithMessage(t, cur, "meridian: Buy requires a direct EOA MsgCall", func() {
		Buy(cross(cur), id, true, 1)
	})

	// Advance past close and ensure code realm cannot ProposeResolution
	testing.SkipHeights(20)
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: DefaultResolutionBond}})
	uassert.AbortsWithMessage(t, cur, "meridian: ProposeResolution requires a direct EOA MsgCall", func() {
		ProposeResolution(cross(cur), id, true, "https://example.com")
	})
}

func TestRingBufferCapsHistoryAt64(cur realm, t *testing.T) {
	arbAddr := testutils.TestAddress("arbiter")
	creator := testutils.TestAddress("creator")
	resetState(arbAddr)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 5_000_000}})
	fundRealm(5_000_000)
	id := CreateMarket(
		cross(cur),
		"Will history stay bounded at 64 points under heavy trading?",
		"Tech",
		"Resolves YES if len(history) never exceeds 64.",
		time.Now().Unix()+3600,
		300,
		5000,
	)

	for i := 0; i < 70; i++ {
		testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: MinTradeUgnot}})
		fundRealm(MinTradeUgnot)
		Buy(cross(cur), id, i%2 == 0, 1)
	}

	detail, err := GetMarket(id)
	if err != nil {
		t.Fatalf("GetMarket failed: %v", err)
	}
	uassert.Equal(t, MaxHistoryPoints, len(detail.History))
	uassert.Equal(t, uint64(70), detail.TradeCount)
	if !strings.Contains(detail.Question, "64 points") {
		t.Fatalf("unexpected question in detail view")
	}
}
