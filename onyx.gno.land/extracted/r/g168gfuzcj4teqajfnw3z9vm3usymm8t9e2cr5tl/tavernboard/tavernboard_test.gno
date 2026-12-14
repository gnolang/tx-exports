package tavernboard

import (
	"chain"
	"chain/banker"
	"testing"
)

const (
	testPkgPath = "gno.land/r/g168gfuzcj4teqajfnw3z9vm3usymm8t9e2cr5tl/tavernboard"
	testPoster  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testHunter  = address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
)

// resetTestState clears realm state between tests: gno test runs all tests
// in one package against shared globals.
func resetTestState() {
	bounties = nil
	claims = nil
	nextBountyID = 0
	nextClaimID = 0
}

func pkgAddr() address {
	return chain.PackageAddress(testPkgPath)
}

// TestPostBounty posts one bounty and checks the stored state.
func TestPostBounty(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000_000)))
	id := PostBounty(cross(cur), "Fix the tavern sign", "Repaint the wooden sign by the door.")
	if id != 0 {
		t.Fatalf("expected bounty id 0, got %d", id)
	}
	if BountyReward(0) != 5_000_000 {
		t.Fatalf("expected reward 5000000, got %d", BountyReward(0))
	}
	if BountyStatus(0) != StatusOpen {
		t.Fatalf("expected status open, got %s", BountyStatus(0))
	}
	if BountyPoster(0) != string(testPoster) {
		t.Fatalf("expected poster %s, got %s", testPoster, BountyPoster(0))
	}
	if BountyCount() != 1 {
		t.Fatalf("expected 1 bounty, got %d", BountyCount())
	}
}

// TestClaimAndApprove walks the full happy path: post, claim, approve.
// The realm is funded with testing.IssueCoins so the escrow payout is real
// inside the test VM; the hunter must end up with the reward.
func TestClaimAndApprove(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000_000)))
	bountyID := PostBounty(cross(cur), "Fix the tavern sign", "Repaint the wooden sign by the door.")
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin(Denom, 5_000_000)))

	testing.SetRealm(testing.NewUserRealm(testHunter))
	testing.SetOriginSend(chain.NewCoins())
	claimID := SubmitClaim(cross(cur), bountyID, "https://example.com/proof.jpg", "Repainted and varnished.")
	if claimID != 0 {
		t.Fatalf("expected claim id 0, got %d", claimID)
	}
	if ClaimStatus(0) != ClaimPending {
		t.Fatalf("expected claim pending, got %s", ClaimStatus(0))
	}

	testing.SetRealm(testing.NewUserRealm(testPoster))
	ApproveClaim(cross(cur), bountyID, claimID)
	if BountyStatus(bountyID) != StatusPaid {
		t.Fatalf("expected bounty paid, got %s", BountyStatus(bountyID))
	}
	if ClaimStatus(claimID) != ClaimApproved {
		t.Fatalf("expected claim approved, got %s", ClaimStatus(claimID))
	}
	bk := banker.NewReadonlyBanker()
	if bk.GetCoin(testHunter, Denom) != 5_000_000 {
		t.Fatalf("expected hunter balance 5000000, got %d", bk.GetCoin(testHunter, Denom))
	}
}

// TestCancelRefunds checks that cancelling returns the escrow to the poster.
func TestCancelRefunds(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 2_000_000)))
	bountyID := PostBounty(cross(cur), "Sweep the floor", "Sweep the tavern floor before Friday.")
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin(Denom, 2_000_000)))

	testing.SetRealm(testing.NewUserRealm(testPoster))
	CancelBounty(cross(cur), bountyID)
	if BountyStatus(bountyID) != StatusCancelled {
		t.Fatalf("expected bounty cancelled, got %s", BountyStatus(bountyID))
	}
	bk := banker.NewReadonlyBanker()
	if bk.GetCoin(testPoster, Denom) != 2_000_000 {
		t.Fatalf("expected poster refund 2000000, got %d", bk.GetCoin(testPoster, Denom))
	}
}

// TestRenderBoard checks the board renders without panicking, plus the
// small pure helpers.
func TestRenderBoard(cur realm, t *testing.T) {
	defer resetTestState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000_000)))
	PostBounty(cross(cur), "Fix the tavern sign", "Repaint the wooden sign by the door.")
	out := Render("")
	if len(out) == 0 {
		t.Fatalf("expected non-empty render")
	}
	out2 := Render("bounty/0")
	if len(out2) == 0 {
		t.Fatalf("expected non-empty bounty render")
	}
	if formatGNOT(5_000_000) != "5 GNOT" {
		t.Fatalf("expected '5 GNOT', got %s", formatGNOT(5_000_000))
	}
	if formatGNOT(100_000) != "0.1 GNOT" {
		t.Fatalf("expected '0.1 GNOT', got %s", formatGNOT(100_000))
	}
	if sanitize("<a href=x>hi</a>") != "&lt;a href=x&gt;hi&lt;/a&gt;" {
		t.Fatalf("sanitize failed: %s", sanitize("<a href=x>hi</a>"))
	}
}
