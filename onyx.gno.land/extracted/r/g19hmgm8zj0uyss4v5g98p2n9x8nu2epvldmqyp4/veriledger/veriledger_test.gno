package veriledger

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/escrowmath"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/veriledger"

func resetTestState(tAdmin address) {
	admin = tAdmin
	protocolFeeBps = DefaultFeeBps
	treasuryUgnot = 0
	totalEscrowed = 0
	totalPaidUgnot = 0
	totalBounties = 0
	totalVerified = 0
	bountySeq = 0
	submissionSeq = 0
	initState()
}

func TestFullCommitRevealPayoutLifecycle(cur realm, t *testing.T) {
	realmAdmin := testutils.TestAddress("admin")
	issuer := testutils.TestAddress("issuer1")
	researcher := testutils.TestAddress("researcher1")
	frontrunner := testutils.TestAddress("mallory")
	resetTestState(realmAdmin)

	pkgAddr := chain.PackageAddress(testPkgPath)
	// Fund realm address in mocked GnoVM bank to mirror inbound -send escrow
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 10_000_000)))

	// 1. Issuer creates a 5 GNOT critical bounty for 200 blocks
	testing.SetRealm(testing.NewUserRealm(issuer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	bID := CreateBounty(cross(cur), "Audit Vault Reentrancy", "https://github.com/alpharail/vault", "critical", 200)
	uassert.Equal(t, uint64(1), bID)

	b, ok := GetBountySnapshot(bID)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5_000_000), b.EscrowUgnot)
	uassert.Equal(t, BountyOpen, b.Status)

	// 2. Issuer cannot self-commit on their own bounty
	digestIssuer, _ := escrowmath.ComputeCommitDigest(bID, issuer, "s1", "ipfs://QmSelf")
	uassert.AbortsWithMessage(t, cur, "veriledger: bounty issuer cannot submit findings", func() {
		CommitFinding(cross(cur), bID, digestIssuer)
	})

	// 3. Researcher computes domain-separated commit digest & commits
	salt := "secret-salt-2026"
	reportURI := "ipfs://bafybeifindingreport001"
	digest, err := escrowmath.ComputeCommitDigest(bID, researcher, salt, reportURI)
	uassert.NoError(t, err)

	testing.SetRealm(testing.NewUserRealm(researcher))
	testing.SetOriginSend(chain.Coins{})
	subID := CommitFinding(cross(cur), bID, digest)
	uassert.Equal(t, uint64(1), subID)

	// Duplicate commit from same researcher must abort
	uassert.AbortsWithMessage(t, cur, "veriledger: researcher already committed to this bounty", func() {
		CommitFinding(cross(cur), bID, digest)
	})

	// 4. Frontrunner cannot reveal researcher's submission
	testing.SetRealm(testing.NewUserRealm(frontrunner))
	uassert.AbortsWithMessage(t, cur, "veriledger: only original committer can reveal", func() {
		RevealFinding(cross(cur), bID, subID, salt, reportURI)
	})

	// 5. Researcher cannot reveal with wrong salt or reportURI
	testing.SetRealm(testing.NewUserRealm(researcher))
	uassert.AbortsWithMessage(t, cur, "veriledger: commit-reveal digest mismatch", func() {
		RevealFinding(cross(cur), bID, subID, "wrong-salt", reportURI)
	})

	// Valid reveal succeeds
	RevealFinding(cross(cur), bID, subID, salt, reportURI)
	sub, okSub := GetSubmissionSnapshot(subID)
	uassert.True(t, okSub)
	uassert.Equal(t, SubRevealed, sub.Status)
	uassert.Equal(t, reportURI, sub.ReportURI)

	// 6. Non-issuer cannot approve payout
	uassert.AbortsWithMessage(t, cur, "veriledger: only bounty issuer can approve payout", func() {
		ApprovePayout(cross(cur), bID, subID, 10000)
	})

	// 7. Issuer approves 100% (10000 bps) payout -> 97.5% to researcher, 2.5% protocol fee
	testing.SetRealm(testing.NewUserRealm(issuer))
	netUgnot, feeUgnot := ApprovePayout(cross(cur), bID, subID, 10000)
	uassert.Equal(t, int64(4_875_000), netUgnot)
	uassert.Equal(t, int64(125_000), feeUgnot)

	rb := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(4_875_000), rb.GetCoin(researcher, "ugnot"))

	bAfter, _ := GetBountySnapshot(bID)
	uassert.Equal(t, int64(0), bAfter.EscrowUgnot)
	uassert.Equal(t, BountyAwarded, bAfter.Status)

	// 8. Admin withdraws accrued protocol fee
	treasuryReceiver := testutils.TestAddress("treasury")
	testing.SetRealm(testing.NewUserRealm(realmAdmin))
	withdrawn := WithdrawTreasuryFees(cross(cur), treasuryReceiver)
	uassert.Equal(t, int64(125_000), withdrawn)
	uassert.Equal(t, int64(125_000), rb.GetCoin(treasuryReceiver, "ugnot"))

	// 9. Verify JSON queries & Multi-route Render
	uassert.True(t, strings.Contains(GetStatsJSON(), `"total_verified_findings":1`))
	uassert.True(t, strings.Contains(GetBountyJSON(bID), `"Audit Vault Reentrancy"`))
	uassert.True(t, strings.Contains(Render(""), "Audit Vault Reentrancy"))
	uassert.True(t, strings.Contains(Render("bounty/1"), "bafybeifindingreport001"))
	uassert.True(t, strings.Contains(Render("leaderboard"), researcher.String()))
	uassert.True(t, strings.Contains(Render("verify"), "VERILEDGER_V1"))
}

func TestSecurityGuards_WrapperBypassAndGraceRefund(cur realm, t *testing.T) {
	realmAdmin := testutils.TestAddress("admin")
	issuer := testutils.TestAddress("issuer2")
	researcher := testutils.TestAddress("researcher2")
	resetTestState(realmAdmin)

	pkgAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))

	// Intermediate code realm bypass attempt (wrapper realm) must panic
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	uassert.AbortsWithMessage(t, cur, "veriledger: direct user call (maketx call) required for deposits", func() {
		CreateBounty(cross(cur), "Wrapper Exploit", "https://example.com", "high", 50)
	})

	// Valid EOA creates bounty with 100-block deadline
	testing.SetRealm(testing.NewUserRealm(issuer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))
	bID := CreateBounty(cross(cur), "Bridge Proof Audit | [xss](http://bad)", "https://example.com/bridge", "high", 100)

	// TopUp increases escrow
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	newEscrow := TopUpBounty(cross(cur), bID)
	uassert.Equal(t, int64(2_500_000), newEscrow)

	// Researcher commits & reveals before deadline
	digest, _ := escrowmath.ComputeCommitDigest(bID, researcher, "salt-x", "https://example.com/poc")
	testing.SetRealm(testing.NewUserRealm(researcher))
	testing.SetOriginSend(chain.Coins{})
	subID := CommitFinding(cross(cur), bID, digest)
	RevealFinding(cross(cur), bID, subID, "salt-x", "https://example.com/poc")

	// Advance past deadline, but inside ReviewGraceBlocks (100 blocks)
	testing.SkipHeights(105)
	testing.SetRealm(testing.NewUserRealm(issuer))
	uassert.AbortsWithMessage(t, cur, "veriledger: review grace period active for revealed findings", func() {
		CancelOrRefundExpired(cross(cur), bID)
	})

	// Advance past grace period -> issuer can now reclaim unspent escrow
	testing.SkipHeights(100)
	refunded := CancelOrRefundExpired(cross(cur), bID)
	uassert.Equal(t, int64(2_500_000), refunded)
	rb := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(2_500_000), rb.GetCoin(issuer, "ugnot"))

	// Render sanitizes Markdown table pipe / link characters in Title
	renderedHome := Render("")
	uassert.True(t, strings.Contains(renderedHome, `\|`))
}
