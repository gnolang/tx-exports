package sightline_v3

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetState() {
	entities = avl.NewTree()
	votes = avl.NewTree()
	analysts = avl.NewTree()
	bounties = avl.NewTree()
	totalEndorsements = 0
	totalFlags = 0
	totalNotes = 0
	nextBountyID = 1
	openBountyCount = 0
	totalBountyPoolUgnot = 0
	totalBountyPaidUgnot = 0
	recentActivity = nil
}

func assertPanics(t *testing.T, desc string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic for %s, but call succeeded", desc)
	}
}

func TestRegisterUpdateAndAuth(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	target := testutils.TestAddress("faucet")

	testing.SetOriginCaller(alice)
	RegisterLabel(cross(cur), target, "Onyx Faucet", "Faucet", "Official testnet faucet")

	if !IsRegistered(target) || GetCategory(target) != "Faucet" {
		t.Fatalf("expected target registered as Faucet")
	}
	if AnalystPoints(alice) != 10 {
		t.Fatalf("expected 10 analyst points for alice, got %d", AnalystPoints(alice))
	}

	RegisterLabel(cross(cur), target, "Onyx Faucet v2", "Builder", "Updated note")
	if GetCategory(target) != "Builder" {
		t.Fatalf("expected updated category Builder")
	}

	testing.SetOriginCaller(bob)
	assertPanics(t, "unauthorized update", func() {
		RegisterLabel(cross(cur), target, "Hijack", "Risk", "Bad overwrite")
	})
}

func TestTrustScoreSparklineAndComposability(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	target := testutils.TestAddress("dex1")
	risky := testutils.TestAddress("scam1")

	testing.SetOriginCaller(alice)
	RegisterLabel(cross(cur), target, "Main DEX", "DEX", "Primary swap pool")
	RegisterLabel(cross(cur), risky, "Phishing Contract", "Risk", "Known drainer")

	if !IsRisky(risky) || TrustStatus(risky) != "High Risk" {
		t.Fatalf("expected risky address flagged High Risk")
	}

	testing.SetOriginCaller(bob)
	Endorse(cross(cur), target)
	assertPanics(t, "duplicate vote", func() {
		Flag(cross(cur), target)
	})

	testing.SetOriginCaller(carol)
	Endorse(cross(cur), target)
	if TrustScore(target) != 2 || TrustStatus(target) != "Verified" {
		t.Fatalf("expected Verified status with score 2, got %s (%d)", TrustStatus(target), TrustScore(target))
	}
	if AnalystPoints(alice) != 30 {
		t.Fatalf("expected 30 analyst points (2 labels + 2 endorsements), got %d", AnalystPoints(alice))
	}
}

func TestBountyEscrowApproveAndPayout(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator")
	hunter := testutils.TestAddress("hunter")
	mystery := testutils.TestAddress("mystery_whale")
	realmAddr := testing.NewCodeRealm("gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3").Address()

	// Reject low bounty
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 50000)))
	assertPanics(t, "bounty below minimum", func() {
		PostBounty(cross(cur), mystery, "Identify this whale", 0)
	})

	// Post valid 2 GNOT bounty
	reward := int64(2000000)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", reward)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward)))
	id := PostBounty(cross(cur), mystery, "Identify whale moving large ugnot balances", 0)
	testing.SetOriginSend(nil)

	if id != 1 || openBountyCount != 1 || totalBountyPoolUgnot != reward {
		t.Fatalf("unexpected bounty state after post")
	}

	// Creator cannot submit own bounty
	assertPanics(t, "creator self-submission", func() {
		SubmitBountyIntel(cross(cur), id, "Self", "Other", "Self claim")
	})

	// Hunter submits valid intel
	testing.SetOriginCaller(hunter)
	SubmitBountyIntel(cross(cur), id, "Onyx Treasury Ops", "DAO", "Verified multi-hop transfers from genesis DAO")

	// Non-creator cannot approve
	assertPanics(t, "non-creator approve", func() {
		ApproveBounty(cross(cur), id, 1)
	})

	// Creator approves submission #1 -> escrowed ugnot transferred to hunter & label registered
	testing.SetOriginCaller(creator)
	ApproveBounty(cross(cur), id, 1)

	hunterBal := banker.NewReadonlyBanker().GetCoins(hunter).AmountOf("ugnot")
	if hunterBal != reward {
		t.Fatalf("expected hunter to receive %d ugnot, got %d", reward, hunterBal)
	}
	if openBountyCount != 0 || totalBountyPaidUgnot != reward {
		t.Fatalf("expected bounty pool settled and paid out")
	}
	if !IsRegistered(mystery) || GetCategory(mystery) != "DAO" {
		t.Fatalf("expected mystery address auto-registered as DAO")
	}
	// Hunter gets 10 (label) + 5 (auto endorsement) + 3 (intel note) + 25 (bounty win) = 43 pts
	if AnalystPoints(hunter) != 40 {
		t.Fatalf("expected 40 analyst points for hunter, got %d", AnalystPoints(hunter))
	}
}

func TestBountyCancelRefund(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("creator2")
	hunter := testutils.TestAddress("hunter2")
	target := testutils.TestAddress("target2")
	realmAddr := testing.NewCodeRealm("gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3").Address()

	reward := int64(1500000)
	testing.SetOriginCaller(creator)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", reward)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward)))
	id := PostBounty(cross(cur), target, "Trace contract deployer", 0)
	testing.SetOriginSend(nil)

	CancelBounty(cross(cur), id)
	refunded := banker.NewReadonlyBanker().GetCoins(creator).AmountOf("ugnot")
	if refunded != reward || openBountyCount != 0 {
		t.Fatalf("expected full refund of %d ugnot, got %d", reward, refunded)
	}

	// Cannot cancel once a submission exists
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", reward)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward)))
	id2 := PostBounty(cross(cur), target, "Second trace", 0)
	testing.SetOriginSend(nil)

	testing.SetOriginCaller(hunter)
	SubmitBountyIntel(cross(cur), id2, "Deployer Bot", "Bot", "Automated deploy script")

	testing.SetOriginCaller(creator)
	assertPanics(t, "cancel bounty with submissions", func() {
		CancelBounty(cross(cur), id2)
	})
}

func TestRenderDashboardBountyProfileAndJSON(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	builder := testutils.TestAddress("builder1")
	realmAddr := testing.NewCodeRealm("gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3").Address()

	testing.SetOriginCaller(alice)
	RegisterLabel(cross(cur), builder, "Sightline Core", "Builder", "Main builder")
	AddIntelNote(cross(cur), builder, "Active on onyx-1")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	bID := PostBounty(cross(cur), bob, "Identify active liquidity provider", 0)
	testing.SetOriginSend(nil)

	home := Render("")
	if !strings.Contains(home, "Sightline On-Chain Intel & Bounty Exchange") ||
		!strings.Contains(home, "Intel Bounties") ||
		!strings.Contains(home, "Top Intel Analysts") {
		t.Fatalf("home render missing expected sections")
	}

	caseView := Render("bounty/" + "1")
	if !strings.Contains(caseView, "Bounty Case #1") || !strings.Contains(caseView, "1 GNOT") {
		t.Fatalf("bounty detail render missing expected info")
	}

	prof := Render(alice.String())
	if !strings.Contains(prof, "Analyst Reputation") || !strings.Contains(prof, "Investigator") {
		t.Fatalf("analyst profile missing reputation section")
	}

	if !strings.Contains(ListBountiesJSON("Open", 10), `"id":1`) ||
		!strings.Contains(ListAnalystsJSON(10), `"points":13`) ||
		!strings.Contains(ListActivityJSON(10), `"kind":"BOUNTY"`) {
		_ = bID
		t.Fatalf("JSON endpoints missing expected payload")
	}
}