package vinalize

import (
	"testing"

	testutils "gno.land/p/nt/testutils/v0"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
	feed "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/feed"
)

// Feed state is machine-global and persists across package tests, so the
// admin seat and submitter are seeded once under their own user realms.
var (
	feedAdmin     = testutils.TestAddress("feedadmin")
	feedSubmitter = testutils.TestAddress("feedsubmitter")
)

func claimFeedAdmin(cur realm) {
	testing.SetOriginCaller(feedAdmin)
	testing.SetRealm(testing.NewUserRealm(feedAdmin))
	feed.ClaimAdmin(cross(cur))
	feed.AddSubmitter(cross(cur), feedSubmitter)
}

func submitFeedPrice(cur realm, symbol string, value int64, decimals uint8) {
	testing.SetOriginCaller(feedSubmitter)
	testing.SetRealm(testing.NewUserRealm(feedSubmitter))
	feed.SubmitPrice(cross(cur), symbol, value, decimals)
}

func submitFeedResult(cur realm, matchID string, outcome string) {
	testing.SetOriginCaller(feedSubmitter)
	testing.SetRealm(testing.NewUserRealm(feedSubmitter))
	feed.SubmitResult(cross(cur), matchID, outcome)
}

func TestSettleFeedResolvers(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	claimFeedAdmin(cur)
	// 9_000_00 at decimals 2 is the scaled form of a 9000.00 price.
	submitFeedPrice(cur, "BTC", 9_000_00, 2)
	submitFeedResult(cur, "epl-2026-12-01-ars-che", "home")
	submitFeedResult(cur, "epl-2026-12-02-tot-mun", "away")

	// Feed frames above ran under the feed submitter's user realm, so the
	// market creator frame is restored before any CreateMarket, Bet, or
	// Settle call.
	testing.SetRealm(testRealm)

	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "price_above", "btc", 1) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "price_above", "", 1) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "price_above", "BTC WITH SPACE", 1) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "price_above", "BTC", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "match_win", "epl-2026-12-01-ars-che", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "match_win", "epl-2026-12-01-ars-che:HOME", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "match_win", "epl:home", 0) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "match_win", "epl-2026-12-01-ars-che:home", 1) })

	tests := []resolverSettlementCase{
		{"feed price at threshold", "price_above", "BTC", 9_000_00, 7, 3, vinalize.OutcomeYes},
		{"feed price below threshold", "price_above", "BTC", 9_000_00 + 1, 7, 3, vinalize.OutcomeNo},
		{"feed price unknown symbol", "price_above", "SOL", 1, 7, 3, vinalize.OutcomeInvalid},
		{"feed match expected outcome", "match_win", "epl-2026-12-01-ars-che:home", 0, 7, 3, vinalize.OutcomeYes},
		{"feed match different outcome", "match_win", "epl-2026-12-02-tot-mun:home", 0, 7, 3, vinalize.OutcomeNo},
		{"feed match missing result", "match_win", "epl-2026-12-03-liv-mci:home", 0, 7, 3, vinalize.OutcomeInvalid},
		{"feed match empty winning pool", "match_win", "epl-2026-12-01-ars-che:home", 0, 0, 4, vinalize.OutcomeInvalid},
	}

	// Create, Bet, and Settle run inline because the pinned runtime counts
	// helper frames around AssertOriginCall; a helper adds one frame.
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

	// The price observation ages out past the staleness bound, so a market
	// refunds instead of settling on data the feed stopped refreshing. The
	// close height runs one past the matrix settlement height, which is the
	// current chain height here.
	staleID := CreateMarket(cross(cur), testQuestion, testHeight+2, "price_above", "BTC", 9_000_00)
	attachBetStake(3)
	Bet(cross(cur), staleID, true)
	testing.SetHeight(testHeight + 1 + priceStalenessBlocks)
	Settle(cross(cur), staleID)
	staleMarket := mustMarketForTest(staleID)
	if staleMarket.Outcome != vinalize.OutcomeInvalid {
		t.Fatalf("stale price outcome %d, want %d", staleMarket.Outcome, vinalize.OutcomeInvalid)
	}
	if staleMarket.RemainingClaimable != 3 || staleMarket.RemainingWinningShares != 0 {
		t.Fatalf("stale price accounting: claimable %d shares %d", staleMarket.RemainingClaimable, staleMarket.RemainingWinningShares)
	}
}
