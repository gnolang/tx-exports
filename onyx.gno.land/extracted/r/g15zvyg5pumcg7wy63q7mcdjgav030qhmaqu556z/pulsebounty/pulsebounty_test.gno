package pulsebounty

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const (
	sponsorAddr  address = "g1sponsor0000000000000000000000000000000"
	builderAAddr address = "g1builderA000000000000000000000000000000"
	builderBAddr address = "g1builderB000000000000000000000000000000"
	coFunderAddr address = "g1cofunder000000000000000000000000000000"
	realmPkgPath         = "gno.land/r/g15zvyg5pumcg7wy63q7mcdjgav030qhmaqu556z/pulsebounty"
)

func resetState() {
	nextBountyID = 1
	nextSubmissionID = 1
	bounties = make(map[uint64]*Bounty)
	bountyOrder = nil
	submissions = make(map[uint64]*Submission)
	profiles = make(map[address]*BuilderProfile)
	builderOrder = nil
	totalEscrowedUGNOT = 0
	totalPaidUGNOT = 0
	openCount = 0
	awardedCount = 0
}

func TestFullBountyEscrowLifecycle(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	realmAddr := chain.PackageAddress(realmPkgPath)

	// 1. Sponsor creates bounty with 1 GNOT escrow
	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1_000_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 1_000_000)))

	bountyID := CreateBounty(
		cross(cur),
		"Build Gno Escrow Unit Tests",
		"Deliver deterministic unit tests for PulseBounty escrow flows.",
		"realm",
		500,
	)
	if bountyID != 1 {
		t.Fatalf("expected bountyID=1, got %d", bountyID)
	}

	// 2. Co-funder tops up bounty by 0.5 GNOT
	testing.SetOriginCaller(coFunderAddr)
	testing.SetRealm(testing.NewUserRealm(coFunderAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 500_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 500_000)))
	TopUpBounty(cross(cur), bountyID)

	b, ok := GetBounty(bountyID)
	if !ok || b.RewardUGNOT != 1_500_000 || b.CoFunderCount != 1 {
		t.Fatalf("unexpected bounty after top-up: %+v", b)
	}

	// 3. Builder A and Builder B submit work
	testing.SetOriginCaller(builderAAddr)
	testing.SetRealm(testing.NewUserRealm(builderAAddr))
	testing.SetOriginSend(nil)
	subA := SubmitWork(cross(cur), bountyID, "https://github.com/AIsuyue/pulsebounty/pull/1", "Full escrow test suite")
	if subA != 1 {
		t.Fatalf("expected subA=1, got %d", subA)
	}

	testing.SetOriginCaller(builderBAddr)
	testing.SetRealm(testing.NewUserRealm(builderBAddr))
	subB := SubmitWork(cross(cur), bountyID, "gno.land/r/demo/proof", "Alternative implementation")
	if subB != 2 {
		t.Fatalf("expected subB=2, got %d", subB)
	}

	// 4. Sponsor awards Builder A
	beforeBal := banker.NewReadonlyBanker().GetCoin(builderAAddr, Denom)
	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	AwardBounty(cross(cur), bountyID, subA)

	afterBal := banker.NewReadonlyBanker().GetCoin(builderAAddr, Denom)
	if afterBal-beforeBal != 1_500_000 {
		t.Fatalf("expected builderA payout of 1500000 ugnot, got delta %d", afterBal-beforeBal)
	}

	escrowed, paid, open, awarded, builders := GetProtocolStats()
	if escrowed != 0 || paid != 1_500_000 || open != 0 || awarded != 1 || builders != 2 {
		t.Fatalf("unexpected stats: escrowed=%d paid=%d open=%d awarded=%d builders=%d", escrowed, paid, open, awarded, builders)
	}

	scoreA, tierA := GetBuilderScore(builderAAddr)
	// 1 win (100) + 1 sub (10) + 1.5 GNOT (37) = 147 => Builder
	if scoreA != 147 || tierA != "Builder" {
		t.Fatalf("expected builderA score=147 Builder, got %d %s", scoreA, tierA)
	}

	// 5. Render routes return expected Markdown
	home := Render("")
	if !strings.Contains(home, "Build Gno Escrow Unit Tests") || !strings.Contains(home, "1.5 GNOT") {
		t.Fatalf("home render missing expected content:\n%s", home)
	}
	detail := Render("bounty/1")
	if !strings.Contains(detail, "**WINNER**") || !strings.Contains(detail, "Full escrow test suite") {
		t.Fatalf("detail render missing winner:\n%s", detail)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, builderAAddr.String()) || !strings.Contains(lb, "**Builder**") {
		t.Fatalf("leaderboard render missing builderA:\n%s", lb)
	}
	guide := Render("guide")
	if !strings.Contains(guide, "CreateBounty") {
		t.Fatalf("guide render missing CLI instructions")
	}
}

func TestCancelExpiredBountyRefundsSponsor(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(200)
	realmAddr := chain.PackageAddress(realmPkgPath)

	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 250_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 250_000)))

	id := CreateBounty(cross(cur), "Expired Task Test", "Verify sponsor refund after deadline", "audit", 20)

	// Advance past deadline (200 + 20 = 220)
	testing.SkipHeights(25)
	beforeSponsor := banker.NewReadonlyBanker().GetCoin(sponsorAddr, Denom)
	CancelExpiredBounty(cross(cur), id)
	afterSponsor := banker.NewReadonlyBanker().GetCoin(sponsorAddr, Denom)

	if afterSponsor-beforeSponsor != 250_000 {
		t.Fatalf("expected sponsor refund of 250000 ugnot, got %d", afterSponsor-beforeSponsor)
	}

	b, _ := GetBounty(id)
	if b.Status != StatusCancelled {
		t.Fatalf("expected CANCELLED, got %s", b.Status)
	}
}

func TestUnauthorizedAwardPanics(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(300)
	realmAddr := chain.PackageAddress(realmPkgPath)

	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	id := CreateBounty(cross(cur), "Security Guard Test", "Only sponsor may award", "tooling", 100)

	testing.SetOriginCaller(builderAAddr)
	testing.SetRealm(testing.NewUserRealm(builderAAddr))
	testing.SetOriginSend(nil)
	subID := SubmitWork(cross(cur), id, "https://github.com/AIsuyue/pulsebounty", "Attempted self-award")

	r := revive(func() {
		AwardBounty(cross(cur), id, subID)
	})
	if r == nil {
		t.Fatal("expected panic when non-sponsor calls AwardBounty")
	}
}

func TestSponsorCannotSubmitOwnBounty(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(400)
	realmAddr := chain.PackageAddress(realmPkgPath)

	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	id := CreateBounty(cross(cur), "Self Submit Guard", "Sponsor cannot self-submit", "docs", 100)

	testing.SetOriginSend(nil)
	r := revive(func() {
		SubmitWork(cross(cur), id, "https://github.com/AIsuyue/pulsebounty", "Self submission")
	})
	if r == nil {
		t.Fatal("expected panic when sponsor submits to own bounty")
	}
}

func TestEarlyCancelPanics(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(500)
	realmAddr := chain.PackageAddress(realmPkgPath)

	testing.SetOriginCaller(sponsorAddr)
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 100_000)))
	id := CreateBounty(cross(cur), "Deadline Lock Guard", "Sponsor cannot cancel before deadline", "frontend", 100)

	testing.SetOriginSend(nil)
	r := revive(func() {
		CancelExpiredBounty(cross(cur), id)
	})
	if r == nil {
		t.Fatal("expected panic when cancelling before deadline")
	}
}
