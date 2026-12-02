package verdict6

import (
	"chain"
	"strings"
	"testing"
)

func TestCreateMarketRejectsCounterResolver(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	if got := revive(func() {
		CreateMarket(cross(cur), testQuestion, testHeight+1, "counter", "", 1)
	}); got != "invalid resolver" {
		t.Fatalf("counter resolver panic %v, want invalid resolver", got)
	}
	assertNoCreationState(t)
}

func TestMarketsViewReturnsLatestBoundedSet(t *testing.T) {
	resetCreationState()
	for id := uint64(1); id <= 101; id++ {
		markets.Set(marketKey(id), Market{ID: id, Resolver: ResolverConfig{Kind: ResolverBalance}})
	}
	nextMarketID = 101

	view := GetMarketsJSON()
	if got := strings.Count(view, `"id":`); got != 100 {
		t.Fatalf("market view returned %d markets, want 100", got)
	}
	if !strings.Contains(view, `"id":"101"`) || strings.Contains(view, `"id":"1"`) {
		t.Fatalf("market view did not return the latest 100 markets: %q", view)
	}
}

func TestBetMaintainsBoundedActivityIndexes(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 100)))

	id := CreateMarket(cross(cur), testQuestion, testHeight+10, "balance", testAddressString, 1)
	attachBetStake(5)
	Bet(cross(cur), id, true)
	attachBetStake(7)
	Bet(cross(cur), id, false)

	if nextActivitySequence != 2 {
		t.Fatalf("global activity sequence %d, want 2", nextActivitySequence)
	}
	if agentActivities.Size() != 2 {
		t.Fatalf("agent activity index size %d, want 2", agentActivities.Size())
	}
	participant, ok := participantByAddress(testAddress)
	if !ok || participant.LastActivitySequence != 2 {
		t.Fatalf("participant activity cursor %+v, %v", participant, ok)
	}
	if protocolVolume != 12 || totalBets != 2 {
		t.Fatalf("materialized stats volume=%d bets=%d", protocolVolume, totalBets)
	}
}

func TestAgentActivityUsesGlobalSequenceAcrossMarkets(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 100)))

	firstMarket := CreateMarket(cross(cur), testQuestion, testHeight+10, "balance", testAddressString, 1)
	attachBetStake(5)
	Bet(cross(cur), firstMarket, true)
	secondMarket := CreateMarket(cross(cur), testQuestion, testHeight+10, "balance", testAddressString, 1)
	attachBetStake(7)
	Bet(cross(cur), secondMarket, false)

	view := GetAgentActivityJSON(testAddressString, 10)
	newer := strings.Index(view, `"marketId":"2"`)
	older := strings.Index(view, `"marketId":"1"`)
	if newer < 0 || older < 0 || newer > older {
		t.Fatalf("agent activity is not in global execution order: %q", view)
	}
}

func TestLeaderboardMaterializesRankedEntries(t *testing.T) {
	resetCreationState()
	recordRealizedNet(testAddress, -5)
	recordRealizedNet(address(otherAddressString), 9)
	recordRealizedNet(testAddress, 20)

	if leaderboard.Size() != 2 {
		t.Fatalf("leaderboard index size %d, want 2", leaderboard.Size())
	}
	view := GetLeaderboardJSON(10)
	first := strings.Index(view, testAddressString)
	second := strings.Index(view, otherAddressString)
	if first < 0 || second < 0 || first > second {
		t.Fatalf("leaderboard order is incorrect: %q", view)
	}
}

func TestActivitySequenceOverflowRejectsWithoutMutation(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	id := CreateMarket(cross(cur), testQuestion, testHeight+10, "balance", testAddressString, 1)
	nextActivitySequence = ^uint64(0)
	attachBetStake(5)

	if got := revive(func() { placeBet(cross(cur), id, true) }); got != "activity sequence overflow" {
		t.Fatalf("activity sequence panic %v", got)
	}
	market := mustMarketForTest(id)
	if market.YesPool != 0 || market.NextActivityID != 0 {
		t.Fatalf("overflow changed market: %+v", market)
	}
	if activities.Size() != 0 || agentActivities.Size() != 0 || protocolVolume != 0 || totalBets != 0 {
		t.Fatal("overflow changed activity or protocol state")
	}
}

func TestSettlementUpdatesMaterializedStats(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 10)))

	id := CreateMarket(cross(cur), testQuestion, testHeight+1, "balance", testAddressString, 1)
	attachBetStake(10)
	Bet(cross(cur), id, true)
	testing.SetHeight(testHeight + 1)
	Settle(cross(cur), id)

	if protocolVolume != 10 || totalBets != 1 || openMarkets != 0 || resolvedMarkets != 1 {
		t.Fatalf("materialized stats volume=%d bets=%d open=%d resolved=%d", protocolVolume, totalBets, openMarkets, resolvedMarkets)
	}
}
