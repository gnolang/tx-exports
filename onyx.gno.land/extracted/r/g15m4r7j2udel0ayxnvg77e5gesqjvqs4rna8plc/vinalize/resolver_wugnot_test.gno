package vinalize

import (
	"chain"
	"chain/banker"
	"testing"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
	wugnot "gno.land/r/gnoland/wugnot"
)

// undepositedNativeAddressString keeps native ugnot that never entered wugnot,
// so native total supply can be pinned strictly above wrapped supply.
const undepositedNativeAddressString = "g1m0rgan0rla00ygmdmp55f5m0unvsvknluyg2a4"

// The seeding sequence is inlined on purpose: wugnot.Deposit calls
// runtime.AssertOriginCall, and the pinned runtime counts call-boundary frames.
// A helper adds one frame and the deposit panics, so there is no seed helper.
func TestSettleWrappedResolversAgainstRealWugnot(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	// Bank state leaks across tests, so the reads that seed and gate every
	// threshold are captured before any mutation instead of assuming a clean
	// bank or a fixed 5M/7M outcome.
	target := address(otherAddressString)
	targetNativeBefore := banker.NewReadonlyBanker().GetCoin(target, "ugnot")
	targetWrappedBefore := wugnot.BalanceOf(target)
	supplyBefore := wugnot.TotalSupply()

	// The target's own native balance is drained into wugnot on top of the
	// 5M deposit, so the target ends with less native than wrapped ugnot. A
	// wrapped_balance read swapped for native GetCoin then misses the
	// at-threshold case outright.
	targetSeed := targetNativeBefore + 5_000_000
	targetCoins := chain.NewCoins(chain.NewCoin("ugnot", targetSeed))
	testing.IssueCoins(target, targetCoins)
	testing.SetOriginCaller(target)
	testing.SetOriginSend(targetCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(target, chain.PackageAddress("gno.land/r/gnoland/wugnot"), targetCoins)
	wugnot.Deposit(cross(cur))

	// Wrapping testAddress as well keeps global wrapped supply strictly above
	// the single target's wrapped balance, so swapping the wrapped_balance and
	// wrapped_supply branches cannot pass the matrix.
	testing.SetRealm(testRealm)
	testSeed := banker.NewReadonlyBanker().GetCoin(testAddress, "ugnot") + 2_000_000
	seedCoins := chain.NewCoins(chain.NewCoin("ugnot", testSeed))
	testing.IssueCoins(testAddress, seedCoins)
	testing.SetOriginCaller(testAddress)
	testing.SetOriginSend(seedCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(testAddress, chain.PackageAddress("gno.land/r/gnoland/wugnot"), seedCoins)
	wugnot.Deposit(cross(cur))

	// Each deposit ran under its holder's user realm, so the market creator
	// frame is restored before any CreateMarket, Bet, or Settle call.
	testing.SetRealm(testRealm)

	actualBalance := wugnot.BalanceOf(target)
	actualSupply := wugnot.TotalSupply()
	if actualBalance != targetWrappedBefore+targetSeed {
		t.Fatalf("target wrapped balance %d, want %d", actualBalance, targetWrappedBefore+targetSeed)
	}
	if actualSupply != supplyBefore+targetSeed+testSeed {
		t.Fatalf("wrapped supply %d, want %d", actualSupply, supplyBefore+targetSeed+testSeed)
	}

	// Native ugnot held outside wugnot is what separates a native TotalCoin
	// read from wrapped supply; issue only the positive shortfall so native
	// total lands on wrapped supply + 1 when the leaked bank does not already
	// provide that margin.
	nativeTotal := banker.NewReadonlyBanker().TotalCoin("ugnot")
	if shortfall := actualSupply + 1 - nativeTotal; shortfall > 0 {
		testing.IssueCoins(address(undepositedNativeAddressString), chain.NewCoins(chain.NewCoin("ugnot", shortfall)))
		nativeTotal = banker.NewReadonlyBanker().TotalCoin("ugnot")
	}

	targetNative := banker.NewReadonlyBanker().GetCoin(target, "ugnot")
	if actualBalance <= 0 || targetNative >= actualBalance || nativeTotal <= actualSupply || actualBalance == actualSupply {
		t.Fatalf("settlement reads are not distinguishable: targetNative=%d wrappedBalance=%d wrappedSupply=%d nativeTotal=%d targetSeed=%d undeposited=%s",
			targetNative, actualBalance, actualSupply, nativeTotal, targetSeed, undepositedNativeAddressString)
	}

	tests := []struct {
		name        string
		kind        string
		target      string
		threshold   int64
		yesStake    int64
		noStake     int64
		wantOutcome vinalize.Outcome
	}{
		{"native balance below wrapped threshold", "balance", otherAddressString, targetNative + 1, 7, 3, vinalize.OutcomeNo},
		{"wrapped balance at threshold", "wrapped_balance", otherAddressString, actualBalance, 7, 3, vinalize.OutcomeYes},
		{"wrapped balance below threshold", "wrapped_balance", otherAddressString, actualBalance + 1, 7, 3, vinalize.OutcomeNo},
		{"native supply at threshold", "supply", "", nativeTotal, 7, 3, vinalize.OutcomeYes},
		{"wrapped supply at threshold", "wrapped_supply", "", actualSupply, 7, 3, vinalize.OutcomeYes},
		{"wrapped supply below threshold", "wrapped_supply", "", actualSupply + 1, 7, 3, vinalize.OutcomeNo},
		{"wrapped balance empty winning pool", "wrapped_balance", otherAddressString, actualBalance, 0, 4, vinalize.OutcomeInvalid},
	}

	for index, tt := range tests {
		id := CreateMarket(cross(cur), testQuestion, testHeight+1, tt.kind, tt.target, tt.threshold)
		if id != uint64(index+1) {
			t.Fatalf("%s market id %d, want %d", tt.name, id, index+1)
		}
		if tt.yesStake > 0 {
			attachBetStake(tt.yesStake)
			Bet(cross(cur), id, true)
		}
		if tt.noStake > 0 {
			attachBetStake(tt.noStake)
			Bet(cross(cur), id, false)
		}
	}

	testing.SetHeight(testHeight + 1)
	for index, tt := range tests {
		id := uint64(index + 1)
		Settle(cross(cur), id)
		market := mustMarketForTest(id)
		if market.Outcome != tt.wantOutcome {
			t.Fatalf("%s outcome %d, want %d", tt.name, market.Outcome, tt.wantOutcome)
		}
		wantClaimable := tt.yesStake + tt.noStake
		if market.RemainingClaimable != wantClaimable {
			t.Fatalf("%s claimable %d, want %d", tt.name, market.RemainingClaimable, wantClaimable)
		}
		var wantShares int64
		switch tt.wantOutcome {
		case vinalize.OutcomeYes:
			wantShares = tt.yesStake
		case vinalize.OutcomeNo:
			wantShares = tt.noStake
		}
		if market.RemainingWinningShares != wantShares {
			t.Fatalf("%s winning shares %d, want %d", tt.name, market.RemainingWinningShares, wantShares)
		}
	}

	var invalidID uint64
	var invalidStake int64
	for index, tt := range tests {
		if tt.wantOutcome == vinalize.OutcomeInvalid {
			invalidID = uint64(index + 1)
			invalidStake = tt.yesStake + tt.noStake
			break
		}
	}
	if invalidID == 0 {
		t.Fatal("matrix omitted an invalid market")
	}

	participantBefore, hadParticipant := participantByAddress(testAddress)
	fundClaimRealm(invalidStake)
	realmBalanceBefore := realmClaimBalance()
	if got := claimFor(cross(cur), invalidID, testAddress); got != invalidStake {
		t.Fatalf("wrapped invalid refund %d, want %d", got, invalidStake)
	}
	invalidMarket := mustMarketForTest(invalidID)
	if invalidMarket.RemainingClaimable != 0 || invalidMarket.RemainingWinningShares != 0 {
		t.Fatalf("wrapped invalid accounting after refund %+v", invalidMarket)
	}
	if got := realmClaimBalance(); got != realmBalanceBefore-invalidStake {
		t.Fatalf("realm balance after wrapped invalid refund %d, want %d", got, realmBalanceBefore-invalidStake)
	}
	participantAfter, hasParticipant := participantByAddress(testAddress)
	if hasParticipant != hadParticipant || participantAfter.RealizedNet != participantBefore.RealizedNet {
		t.Fatalf("wrapped invalid refund changed realized net: %+v, %v", participantAfter, hasParticipant)
	}

	if got := wugnot.BalanceOf(target); got != actualBalance {
		t.Fatalf("target wrapped balance changed during settlement: %d, want %d", got, actualBalance)
	}
	if got := wugnot.TotalSupply(); got != actualSupply {
		t.Fatalf("wrapped supply changed during settlement: %d, want %d", got, actualSupply)
	}
}

func TestSettleNewResolverKindsRejectBeforeClose(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	tests := []struct {
		kind   string
		target string
	}{
		{"balance", testAddressString},
		{"wrapped_balance", otherAddressString},
		{"supply", ""},
		{"wrapped_supply", ""},
	}
	for index, tt := range tests {
		id := CreateMarket(cross(cur), testQuestion, testHeight+1, tt.kind, tt.target, 1)
		if id != uint64(index+1) {
			t.Fatalf("%s market id %d, want %d", tt.kind, id, index+1)
		}
		assertCreationPanic(t, "settlement not ready", func() { Settle(cross(cur), id) })
		market := mustMarketForTest(id)
		if market.Status != MarketOpen || market.Outcome != 0 || market.RemainingClaimable != 0 || market.RemainingWinningShares != 0 {
			t.Fatalf("%s early settlement changed market %+v", tt.kind, market)
		}
		if openMarkets != uint64(index+1) || resolvedMarkets != 0 {
			t.Fatalf("%s early settlement changed market counts: open=%d resolved=%d", tt.kind, openMarkets, resolvedMarkets)
		}
	}
}
