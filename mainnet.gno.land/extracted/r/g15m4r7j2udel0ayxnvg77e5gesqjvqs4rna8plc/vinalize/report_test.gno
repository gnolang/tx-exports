package vinalize

import (
	"chain"
	"strings"
	"testing"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

const externalResolverPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/resolver_counter"

func createExternalMarket(cur realm) uint64 {
	return CreateMarket(cross(cur), testQuestion, testHeight+1, "external_report", externalResolverPath, 0)
}

func TestCreateMarketStoresExternalReport(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	id := createExternalMarket(cur)
	market := mustMarketForTest(id)
	if market.Resolver.Kind != ResolverExternalReport || market.Resolver.Target != externalResolverPath || market.Resolver.TargetAmount != 0 {
		t.Fatalf("external resolver %+v", market.Resolver)
	}
	if market.ReportedOutcome != "" || market.ReportedHeight != 0 {
		t.Fatalf("fresh external market already reported: %+v", market)
	}
}

func TestCreateMarketRejectsInvalidExternalReport(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	tests := []struct {
		name   string
		target string
		amount int64
		want   string
	}{
		{"missing package segment", "gno.land/r/resolver-counter", 0, "invalid resolver target"},
		{"pure package path", "gno.land/p/demo/counter", 0, "invalid resolver target"},
		{"wrong host", "gno.example/r/demo/counter", 0, "invalid resolver target"},
		{"empty segment", "gno.land/r/demo//counter", 0, "invalid resolver target"},
		{"bad characters", "gno.land/r/demo/counter two", 0, "invalid resolver target"},
		{"overlong path", "gno.land/r/demo/counter/" + strings.Repeat("a", 90), 0, "invalid resolver target"},
		{"nonzero threshold", externalResolverPath, 1, "invalid resolver threshold"},
	}
	for _, tt := range tests {
		if got := revive(func() {
			CreateMarket(cross(cur), testQuestion, testHeight+1, "external_report", tt.target, tt.amount)
		}); got != tt.want {
			t.Fatalf("%s: panic %v, want %q", tt.name, got, tt.want)
		}
	}
	assertNoCreationState(t)
}

func TestReportRejectsForeignAndUserCallers(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	id := createExternalMarket(cur)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize_host"))
	testing.SetHeight(testHeight + 1)
	if got := revive(func() { Report(cross(cur), id, "yes") }); got != "unregistered resolver" {
		t.Fatalf("foreign realm panic %v, want unregistered resolver", got)
	}

	testing.SetRealm(testRealm)
	if got := revive(func() { Report(cross(cur), id, "yes") }); got != "unregistered resolver" {
		t.Fatalf("user call panic %v, want unregistered resolver", got)
	}
	if market := mustMarketForTest(id); market.ReportedOutcome != "" || market.ReportedHeight != 0 {
		t.Fatalf("rejected report changed market: %+v", market)
	}
}

func TestReportRejectsEarlyBadAndRepeatedReports(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	id := createExternalMarket(cur)

	testing.SetRealm(testing.NewCodeRealm(externalResolverPath))
	if got := revive(func() { Report(cross(cur), id, "yes") }); got != "settlement not ready" {
		t.Fatalf("early report panic %v, want settlement not ready", got)
	}
	if got := revive(func() { Report(cross(cur), 99, "yes") }); got != "market not found" {
		t.Fatalf("unknown market panic %v, want market not found", got)
	}

	testing.SetHeight(testHeight + 1)
	if got := revive(func() { Report(cross(cur), id, "maybe") }); got != "invalid outcome" {
		t.Fatalf("bad outcome panic %v, want invalid outcome", got)
	}
	Report(cross(cur), id, "no")
	if got := revive(func() { Report(cross(cur), id, "yes") }); got != "outcome already reported" {
		t.Fatalf("repeat report panic %v, want outcome already reported", got)
	}

	market := mustMarketForTest(id)
	if market.ReportedOutcome != "no" || market.ReportedHeight != testHeight+1 {
		t.Fatalf("stored report %+v", market)
	}
}

func TestSettleUsesNoReport(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	id := createExternalMarket(cur)
	attachBetStake(5)
	Bet(cross(cur), id, true)
	attachBetStake(3)
	Bet(cross(cur), id, false)

	testing.SetRealm(testing.NewCodeRealm(externalResolverPath))
	testing.SetHeight(testHeight + 1)
	Report(cross(cur), id, "no")
	Settle(cross(cur), id)

	market := mustMarketForTest(id)
	if market.Status != MarketResolved || market.Outcome != vinalize.OutcomeNo || market.RemainingClaimable != 8 || market.RemainingWinningShares != 3 {
		t.Fatalf("settled external market %+v", market)
	}
	if got := revive(func() { Report(cross(cur), id, "yes") }); got != "market already settled" {
		t.Fatalf("post-settlement report panic %v, want market already settled", got)
	}
}

func TestSettleUsesYesReport(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	id := createExternalMarket(cur)
	attachBetStake(5)
	Bet(cross(cur), id, true)
	attachBetStake(3)
	Bet(cross(cur), id, false)

	testing.SetRealm(testing.NewCodeRealm(externalResolverPath))
	testing.SetHeight(testHeight + 1)
	Report(cross(cur), id, "yes")
	Settle(cross(cur), id)

	market := mustMarketForTest(id)
	if market.Status != MarketResolved || market.Outcome != vinalize.OutcomeYes || market.RemainingClaimable != 8 || market.RemainingWinningShares != 5 {
		t.Fatalf("settled external market %+v", market)
	}
}

func TestSettleWithoutReportRefunds(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	id := createExternalMarket(cur)
	attachBetStake(5)
	Bet(cross(cur), id, true)
	attachBetStake(3)
	Bet(cross(cur), id, false)

	testing.SetHeight(testHeight + 1)
	Settle(cross(cur), id)

	market := mustMarketForTest(id)
	if market.Status != MarketResolved || market.Outcome != vinalize.OutcomeInvalid {
		t.Fatalf("unreported market %+v", market)
	}
	if market.ReportedOutcome != "" || market.RemainingWinningShares != 0 || market.RemainingClaimable != 8 {
		t.Fatalf("refund accounting %+v", market)
	}
}

func TestSettleExternalYesReportWithEmptyYesPoolRefunds(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	testing.IssueCoins(testAddress, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	id := createExternalMarket(cur)
	attachBetStake(4)
	Bet(cross(cur), id, false)

	testing.SetRealm(testing.NewCodeRealm(externalResolverPath))
	testing.SetHeight(testHeight + 1)
	Report(cross(cur), id, "yes")
	Settle(cross(cur), id)

	market := mustMarketForTest(id)
	if market.Outcome != vinalize.OutcomeInvalid || market.RemainingClaimable != 4 || market.RemainingWinningShares != 0 {
		t.Fatalf("empty yes pool accounting %+v", market)
	}
}

func TestExternalMarketViewJSON(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)
	id := createExternalMarket(cur)

	view := GetMarketJSON(id)
	if !strings.Contains(view, `"kind":"external_report"`) || !strings.Contains(view, `"unit":"report"`) {
		t.Fatalf("resolver fields missing in %s", view)
	}
	if !strings.Contains(view, `"external":{"resolver":"gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/resolver_counter","reported":"pending"}`) {
		t.Fatalf("external object missing in %s", view)
	}
	if !strings.Contains(view, "the linked resolver realm reports yes") {
		t.Fatalf("description missing in %s", view)
	}

	testing.SetRealm(testing.NewCodeRealm(externalResolverPath))
	testing.SetHeight(testHeight + 1)
	Report(cross(cur), id, "no")

	if got := GetMarketJSON(id); !strings.Contains(got, `"reported":"no"`) {
		t.Fatalf("reported state missing in %s", got)
	}
}
