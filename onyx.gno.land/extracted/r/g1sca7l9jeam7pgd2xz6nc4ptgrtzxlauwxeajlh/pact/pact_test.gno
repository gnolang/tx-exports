package pact

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	testClient  = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testDev     = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	testDesign  = address("g1manfred47kzduec920z88wfr64ylksmdcedlf5")
	testArbiter = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func resetState() {
	pacts = avl.NewTree()
	nextPactID = 1
	totalLockedUgnot = 0
	totalReleasedUgnot = 0
	totalRefundedUgnot = 0
	completedCount = 0
}

func TestPactLifecycleAndSplitPayout(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Fund realm with 1,200,000 ugnot (overpayment of 200,000 ugnot for a 1,000,000 ugnot pact).
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 1_200_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_200_000)))
	testing.SetRealm(testing.NewUserRealm(testClient))

	clientBefore := banker_.GetCoin(testClient, "ugnot")
	devBefore := banker_.GetCoin(testDev, "ugnot")
	designBefore := banker_.GetCoin(testDesign, "ugnot")

	splits := testDev.String() + ":6000:Core Dev," + testDesign.String() + ":4000:Design"
	milestones := "Smart Contract:600000,Web App:400000"

	id := CreatePact(cross(cur), "Gno Launch Sprint", "Build and ship full-stack realm", testArbiter.String(), splits, milestones, time.Now().Unix()+3600)
	if id != 1 {
		t.Fatalf("expected pact id 1, got %d", id)
	}

	// Verify exact overpayment (200,000 ugnot) was refunded to client.
	if got := banker_.GetCoin(testClient, "ugnot") - clientBefore; got != 200_000 {
		t.Fatalf("expected 200000 ugnot excess refund, got %d", got)
	}

	// Dev submits milestone 0.
	testing.SetRealm(testing.NewUserRealm(testDev))
	SubmitMilestone(cross(cur), id, 0, "https://github.com/erpal/pact/pull/1")

	// Client approves milestone 0 -> 600,000 split 60/40 (360k / 240k).
	testing.SetRealm(testing.NewUserRealm(testClient))
	ApproveMilestone(cross(cur), id, 0)

	if got := banker_.GetCoin(testDev, "ugnot") - devBefore; got != 360_000 {
		t.Fatalf("expected dev +360000 ugnot, got %d", got)
	}
	if got := banker_.GetCoin(testDesign, "ugnot") - designBefore; got != 240_000 {
		t.Fatalf("expected design +240000 ugnot, got %d", got)
	}

	// Designer submits milestone 1, client opens dispute, arbiter resolves in favor of team.
	testing.SetRealm(testing.NewUserRealm(testDesign))
	SubmitMilestone(cross(cur), id, 1, "https://pact.app/demo")

	testing.SetRealm(testing.NewUserRealm(testClient))
	OpenDispute(cross(cur), id, 1, "Need responsive polish")

	testing.SetRealm(testing.NewUserRealm(testArbiter))
	ResolveDispute(cross(cur), id, 1, true)

	if got := banker_.GetCoin(testDev, "ugnot") - devBefore; got != 600_000 {
		t.Fatalf("expected dev total +600000 ugnot, got %d", got)
	}
	if got := banker_.GetCoin(testDesign, "ugnot") - designBefore; got != 400_000 {
		t.Fatalf("expected design total +400000 ugnot, got %d", got)
	}

	count, locked, released, refunded, completed := GetStats()
	if count != 1 || locked != 0 || released != 1_000_000 || refunded != 0 || completed != 1 {
		t.Fatalf("unexpected stats: count=%d locked=%d released=%d refunded=%d completed=%d", count, locked, released, refunded, completed)
	}

	// Verify Render outputs.
	home := Render("")
	if !strings.Contains(home, "Gno Launch Sprint") || !strings.Contains(home, "COMPLETED") {
		t.Fatalf("unexpected home render: %s", home)
	}
	detail := Render("p/1")
	if !strings.Contains(detail, "Core Dev") || !strings.Contains(detail, "60%") {
		t.Fatalf("unexpected detail render: %s", detail)
	}
	apiJSON := Render("api/pacts")
	if !strings.Contains(apiJSON, `"totalPacts":1`) || !strings.Contains(apiJSON, `"releasedUgnot":1000000`) {
		t.Fatalf("unexpected api/pacts json: %s", apiJSON)
	}
}

func TestTimeoutRefund(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	testing.SetRealm(testing.NewUserRealm(testClient))

	clientBefore := banker_.GetCoin(testClient, "ugnot")
	splits := testDev.String() + ":10000:Solo"
	// Set deadline already in the past (1 unix second).
	id := CreatePact(cross(cur), "Expired Sprint", "Testing timeout refund", "", splits, "Deliverable:500000", 1)

	ClaimTimeoutRefund(cross(cur), id, 0)

	if got := banker_.GetCoin(testClient, "ugnot") - clientBefore; got != 500_000 {
		t.Fatalf("expected full 500000 ugnot refund, got %d", got)
	}
	if got := Render("p/1"); !strings.Contains(got, "REFUNDED") {
		t.Fatalf("expected REFUNDED in detail render, got: %s", got)
	}
}
