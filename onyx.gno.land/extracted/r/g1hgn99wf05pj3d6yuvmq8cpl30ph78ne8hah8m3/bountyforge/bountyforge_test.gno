package bountyforge

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/bountymath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	baseUnix int64 = 1_800_000_000
	specH1         = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
	proofH1        = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
	proofH2        = "486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7"
	proofH3        = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
)

func resetRealmState() {
	nextID = 0
	bountiesByID = avl.Tree{}
	sponsorIndex = avl.Tree{}
	contributorIndex = avl.Tree{}
	proofIndex = avl.Tree{}

	totalBounties = 0
	activeBounties = 0
	totalMilestonesCount = 0
	totalProofsAnchored = 0
	totalDisputesOpened = 0
	activeDisputes = 0
	totalDisputesResolved = 0
	totalVolumeUgnot = 0
	totalEscrowLiability = 0
	totalPaidContributor = 0
	totalRefundedSponsor = 0
	totalArbiterFeesPaid = 0
}

func setTime(unixSec int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unixSec, 0)
	testing.SetContext(ctx)
}

func creditDeposit(ugnot int64) {
	pkgAddr := chain.PackageAddress(realmPath)
	coins := chain.NewCoins(chain.NewCoin(Denom, ugnot))
	testing.IssueCoins(pkgAddr, coins)
	testing.SetOriginSend(coins)
}

func balOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// 1. Happy-path full lifecycle: Create -> Claim -> Submit M0 -> Approve M0 -> Submit M1 -> Approve M1 -> Settled.
func TestFullHappyPathTwoMilestones(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_sponsor_1")
	contrib := testutils.TestAddress("bf_contrib_1")
	arb1 := testutils.TestAddress("bf_arb1_1")
	arb2 := testutils.TestAddress("bf_arb2_1")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(2_000_000)
	id := CreateBounty(
		cross(cur),
		"Build Gno Indexer CLI",
		specH1,
		"800000,1200000",
		baseUnix+86400,
		string(arb1)+","+string(arb2),
		2,
		500,
	)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, uint64(1), TotalBounties())
	uassert.Equal(t, uint64(1), ActiveBounties())
	uassert.Equal(t, int64(2_000_000), TotalEscrowLiability())

	// Claim by contributor.
	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)

	// Submit M0 with SHA-256 proof.
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://github.com/ngominhtam1998/bountyforge/commit/abc123")
	uassert.Equal(t, uint64(1), TotalProofsAnchored())
	uassert.True(t, strings.Contains(LookupProofJSON(proofH1), `"found":true`))

	// Approve M0 -> atomic 800,000 ugnot release.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	paid0 := ApproveMilestone(cross(cur), id, 0)
	uassert.Equal(t, int64(800_000), paid0)
	uassert.Equal(t, int64(800_000), balOf(contrib))
	uassert.Equal(t, int64(1_200_000), TotalEscrowLiability())
	uassert.Equal(t, uint64(1), ActiveBounties())

	// Submit & Approve M1 -> bounty transitions to settled, liability == 0.
	testing.SetRealm(testing.NewUserRealm(contrib))
	SubmitMilestone(cross(cur), id, 1, proofH2, "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	paid1 := ApproveMilestone(cross(cur), id, 1)
	uassert.Equal(t, int64(1_200_000), paid1)
	uassert.Equal(t, int64(2_000_000), balOf(contrib))
	uassert.Equal(t, int64(0), TotalEscrowLiability())
	uassert.Equal(t, uint64(0), ActiveBounties())
	uassert.True(t, strings.Contains(GetBountyJSON(id), `"status":"settled"`))
}

// 2. Full 2-of-3 M-of-N arbiter dispute quorum settlement with zero-dust conservation.
func TestDisputeQuorumZeroDustSettlement(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_sponsor_disp")
	contrib := testutils.TestAddress("bf_contrib_disp")
	arb1 := testutils.TestAddress("bf_arb1_disp")
	arb2 := testutils.TestAddress("bf_arb2_disp")
	arb3 := testutils.TestAddress("bf_arb3_disp")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_003) // awkward non-round amount to prove zero dust
	id := CreateBounty(
		cross(cur),
		"Audit Escrow Realm",
		specH1,
		"1000003",
		baseUnix+86400,
		string(arb1)+","+string(arb2)+","+string(arb3),
		2,
		500, // 5% arbiter fee
	)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://github.com/ngominhtam1998/bountyforge/pull/1")

	// Sponsor opens dispute.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	OpenDispute(cross(cur), id, 0, "Missing benchmark appendix")

	// Arbiter 1 votes 8000 bps (80%) -> threshold is 2, not yet reached.
	testing.SetRealm(testing.NewUserRealm(arb1))
	settled1 := VoteDispute(cross(cur), id, 0, 8000, "Core audit complete, minor docs gap")
	uassert.False(t, settled1)
	uassert.Equal(t, uint64(0), TotalDisputesResolved())

	// Arbiter 2 votes 6000 bps (60%) -> quorum 2/3 reached! Median = 7000 bps!
	testing.SetRealm(testing.NewUserRealm(arb2))
	settled2 := VoteDispute(cross(cur), id, 0, 6000, "Substantial work done, 60% fair")
	uassert.True(t, settled2)
	uassert.Equal(t, uint64(1), TotalDisputesResolved())
	uassert.Equal(t, int64(0), TotalEscrowLiability())
	uassert.Equal(t, uint64(0), ActiveBounties())

	// Verify exact conservation across all actual on-chain balances!
	cBal := balOf(contrib)
	sBal := balOf(sponsor)
	a1Bal := balOf(arb1)
	a2Bal := balOf(arb2)
	uassert.Equal(t, int64(1_000_003), cBal+sBal+a1Bal+a2Bal)

	expC, expS, expF := bountymath.SplitBps(1_000_003, 7000, 500)
	uassert.Equal(t, expC, cBal)
	uassert.Equal(t, expS, sBal)
	uassert.Equal(t, expF, a1Bal+a2Bal)
}

// 3. Contributor can also open dispute if sponsor stalls approval.
func TestContributorInitiatesDispute(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_s_cdisp")
	contrib := testutils.TestAddress("bf_c_cdisp")
	arb1 := testutils.TestAddress("bf_a_cdisp")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(500_000)
	id := CreateBounty(cross(cur), "CLI Docs", specH1, "500000", baseUnix+3600, string(arb1), 1, 200)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "gno.land/r/demo/docs")
	OpenDispute(cross(cur), id, 0, "Sponsor unresponsive for 72h")

	testing.SetRealm(testing.NewUserRealm(arb1))
	settled := VoteDispute(cross(cur), id, 0, 10000, "Deliverable meets full spec")
	uassert.True(t, settled)
	// fee = 10,000; contributor = 490,000; sponsor = 0.
	uassert.Equal(t, int64(490_000), balOf(contrib))
	uassert.Equal(t, int64(10_000), balOf(arb1))
	uassert.Equal(t, int64(0), balOf(sponsor))
}

// 4. Security: Anti-phishing / indirect code realm call rejected on CreateBounty.
func TestRejectIndirectCodeRealmCreateBounty(cur realm, t *testing.T) {
	defer resetRealmState()
	evilRealm := testing.NewCodeRealm("gno.land/r/attacker/phish")
	setTime(baseUnix)
	testing.SetRealm(evilRealm)
	creditDeposit(1_000_000)

	arb := testutils.TestAddress("bf_arb_phish")
	uassert.AbortsWithMessage(t, cur, "BountyForge: only direct user call (maketx call) accepted", func() {
		CreateBounty(cross(cur), "Phish", specH1, "1000000", baseUnix+3600, string(arb), 1, 500)
	})
}

// 5. Security: Phantom deposit rejected if vault does not hold backing ugnot.
func TestRejectPhantomDepositSolvencyCheck(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_phantom_s")
	arb := testutils.TestAddress("bf_phantom_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	// Simulate OriginSend WITHOUT issuing coins to realm vault!
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 5_000_000)))
	uassert.AbortsWithMessage(t, cur, "BountyForge: vault solvency check failed (deposit not credited)", func() {
		CreateBounty(cross(cur), "Phantom", specH1, "5000000", baseUnix+3600, string(arb), 1, 500)
	})
}

// 6. Security: Underfunded and overfunded sends rejected.
func TestRejectUnderfundedAndOverfundedCreation(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_fund_s")
	arb := testutils.TestAddress("bf_fund_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))

	// Underfunded (999,999 vs 1,000,000)
	creditDeposit(999_999)
	uassert.AbortsWithMessage(t, cur, "BountyForge: sent ugnot must exactly equal sum of milestone amounts", func() {
		CreateBounty(cross(cur), "Under", specH1, "500000,500000", baseUnix+3600, string(arb), 1, 500)
	})

	// Overfunded (1,000,001 vs 1,000,000)
	creditDeposit(1_000_001)
	uassert.AbortsWithMessage(t, cur, "BountyForge: sent ugnot must exactly equal sum of milestone amounts", func() {
		CreateBounty(cross(cur), "Over", specH1, "500000,500000", baseUnix+3600, string(arb), 1, 500)
	})
}

// 7. Security: Non-ugnot or multi-denom send rejected.
func TestRejectWrongDenomDeposit(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_denom_s")
	arb := testutils.TestAddress("bf_denom_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 1_000_000)))

	uassert.AbortsWithMessage(t, cur, "BountyForge: must send strictly positive ugnot (single denom)", func() {
		CreateBounty(cross(cur), "Bad Denom", specH1, "1000000", baseUnix+3600, string(arb), 1, 500)
	})
}

// 8. Security: Invalid specHash rejected.
func TestRejectInvalidSpecHash(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_spec_s")
	arb := testutils.TestAddress("bf_spec_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)

	uassert.AbortsWithMessage(t, cur, "BountyForge: specHash must be a valid non-zero 64-char lowercase SHA-256 hex digest", func() {
		CreateBounty(cross(cur), "Bad Spec", "not-a-sha256", "1000000", baseUnix+3600, string(arb), 1, 500)
	})
}

// 9. Security: Sponsor cannot be arbiter, duplicate arbiters rejected, excessive fee rejected.
func TestRejectCollusiveAndInvalidArbiters(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_col_s")
	arb := testutils.TestAddress("bf_col_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)

	uassert.AbortsWithMessage(t, cur, "BountyForge: sponsor cannot be an arbiter on own bounty", func() {
		CreateBounty(cross(cur), "Self Arb", specH1, "1000000", baseUnix+3600, string(sponsor), 1, 500)
	})

	uassert.AbortsWithMessage(t, cur, "BountyForge: duplicate arbiter address", func() {
		CreateBounty(cross(cur), "Dup Arb", specH1, "1000000", baseUnix+3600, string(arb)+","+string(arb), 2, 500)
	})

	uassert.AbortsWithMessage(t, cur, "BountyForge: arbiter fee bps must be between 0 and 2000", func() {
		CreateBounty(cross(cur), "High Fee", specH1, "1000000", baseUnix+3600, string(arb), 1, 2500)
	})
}

// 10. Security: Anti-collusion on ClaimBounty — sponsor and arbiters cannot claim.
func TestRejectSponsorAndArbiterClaiming(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_clm_s")
	arb := testutils.TestAddress("bf_clm_a")
	contrib := testutils.TestAddress("bf_clm_c")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id := CreateBounty(cross(cur), "Claim Guard", specH1, "1000000", baseUnix+3600, string(arb), 1, 500)

	uassert.AbortsWithMessage(t, cur, "BountyForge: sponsor cannot claim own bounty", func() {
		ClaimBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(arb))
	uassert.AbortsWithMessage(t, cur, "BountyForge: arbiter cannot claim bounty they arbitrate", func() {
		ClaimBounty(cross(cur), id)
	})

	// Legitimate claim succeeds; second claim fails.
	testing.SetRealm(testing.NewUserRealm(contrib))
	ClaimBounty(cross(cur), id)
	other := testutils.TestAddress("bf_clm_other")
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "BountyForge: bounty is not open for claiming", func() {
		ClaimBounty(cross(cur), id)
	})
}

// 11. Security: Unauthorized submit, bad SHA-256 proof, XSS URI, and duplicate proof replay rejected.
func TestSubmitMilestoneValidationAndAntiReplay(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_sub_s")
	contrib := testutils.TestAddress("bf_sub_c")
	attacker := testutils.TestAddress("bf_sub_x")
	arb := testutils.TestAddress("bf_sub_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(2_000_000)
	id := CreateBounty(cross(cur), "Proof Checks", specH1, "1000000,1000000", baseUnix+3600, string(arb), 1, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)

	// Attacker cannot submit.
	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsWithMessage(t, cur, "BountyForge: only assigned contributor may submit milestone", func() {
		SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/p1")
	})

	// Bad proof hash (all zeros).
	testing.SetRealm(testing.NewUserRealm(contrib))
	uassert.AbortsWithMessage(t, cur, "BountyForge: proofSHA256 must be a valid non-zero 64-char lowercase SHA-256 hex digest", func() {
		SubmitMilestone(cross(cur), id, 0, "0000000000000000000000000000000000000000000000000000000000000000", "https://example.com/p1")
	})

	// XSS javascript: URI blocked.
	uassert.AbortsWithMessage(t, cur, "BountyForge: deliverableURI must be 1..256 bytes starting with https://, ipfs://, git://, or gno.land/", func() {
		SubmitMilestone(cross(cur), id, 0, proofH1, "javascript:alert(1)")
	})

	// Valid submission on M0 succeeds.
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://github.com/ngominhtam1998/bountyforge/releases/tag/v1")

	// Replaying the exact same proofH1 on M1 is rejected!
	uassert.AbortsWithMessage(t, cur, "BountyForge: proofSHA256 already anchored in proof registry", func() {
		SubmitMilestone(cross(cur), id, 1, proofH1, "https://github.com/ngominhtam1998/bountyforge/releases/tag/v2")
	})
}

// 12. Security: Unauthorized approve and double-approve rejected.
func TestRejectUnauthorizedAndDoubleApprove(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_app_s")
	contrib := testutils.TestAddress("bf_app_c")
	arb := testutils.TestAddress("bf_app_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id := CreateBounty(cross(cur), "Approve Guard", specH1, "1000000", baseUnix+3600, string(arb), 1, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/deliverable")

	// Contributor cannot self-approve.
	uassert.AbortsWithMessage(t, cur, "BountyForge: only sponsor may approve milestone", func() {
		ApproveMilestone(cross(cur), id, 0)
	})

	// Sponsor approves once -> succeeds.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	ApproveMilestone(cross(cur), id, 0)

	// Double-approve fails.
	uassert.AbortsWithMessage(t, cur, "BountyForge: milestone must be submitted before approval", func() {
		ApproveMilestone(cross(cur), id, 0)
	})
}

// 13. Security: Non-arbiter vote and double-vote by arbiter rejected.
func TestRejectUnauthorizedAndDoubleVote(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_vote_s")
	contrib := testutils.TestAddress("bf_vote_c")
	arb1 := testutils.TestAddress("bf_vote_a1")
	arb2 := testutils.TestAddress("bf_vote_a2")
	outsider := testutils.TestAddress("bf_vote_out")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id := CreateBounty(cross(cur), "Vote Guard", specH1, "1000000", baseUnix+3600, string(arb1)+","+string(arb2), 2, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/d")
	OpenDispute(cross(cur), id, 0, "Disagreement on test coverage")

	// Outsider cannot vote.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "BountyForge: caller is not a registered arbiter for this bounty", func() {
		VoteDispute(cross(cur), id, 0, 5000, "Spoof")
	})

	// Arbiter 1 votes once.
	testing.SetRealm(testing.NewUserRealm(arb1))
	uassert.False(t, VoteDispute(cross(cur), id, 0, 7500, "First vote"))

	// Arbiter 1 cannot vote a second time to hijack 2-of-2 quorum!
	uassert.AbortsWithMessage(t, cur, "BountyForge: arbiter already voted on this milestone", func() {
		VoteDispute(cross(cur), id, 0, 7500, "Sybil repeat")
	})

	// Out-of-range BPS rejected.
	testing.SetRealm(testing.NewUserRealm(arb2))
	uassert.AbortsWithMessage(t, cur, "BountyForge: contributorBps must be between 0 and 10000", func() {
		VoteDispute(cross(cur), id, 0, 10001, "Too high")
	})
}

// 14. Security: Outsider cannot open dispute; pending milestone cannot be disputed.
func TestOpenDisputeGuards(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_od_s")
	contrib := testutils.TestAddress("bf_od_c")
	arb := testutils.TestAddress("bf_od_a")
	outsider := testutils.TestAddress("bf_od_o")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id := CreateBounty(cross(cur), "Dispute Guard", specH1, "1000000", baseUnix+3600, string(arb), 1, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)

	// Pending milestone cannot enter dispute yet.
	uassert.AbortsWithMessage(t, cur, "BountyForge: only submitted milestone can enter dispute", func() {
		OpenDispute(cross(cur), id, 0, "Too early")
	})

	SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/work")

	// Outsider cannot open dispute.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "BountyForge: only sponsor or contributor may open dispute", func() {
		OpenDispute(cross(cur), id, 0, "Meddling")
	})

	// Empty reason rejected.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.AbortsWithMessage(t, cur, "BountyForge: dispute reason must be 1..240 bytes", func() {
		OpenDispute(cross(cur), id, 0, "   ")
	})
}

// 15. Expired Clawback: Sponsor reclaims unapproved escrow after deadline; blocked before deadline.
func TestClawbackExpiredLifecycle(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_cb_s")
	contrib := testutils.TestAddress("bf_cb_c")
	arb := testutils.TestAddress("bf_cb_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_500_000)
	id := CreateBounty(cross(cur), "Timed Task", specH1, "500000,1000000", baseUnix+3600, string(arb), 1, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/m0")

	// Approve M0 before deadline.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	ApproveMilestone(cross(cur), id, 0)

	// Clawback before deadline aborts.
	setTime(baseUnix + 3599)
	uassert.AbortsWithMessage(t, cur, "BountyForge: bounty deadline has not elapsed yet", func() {
		ClawbackExpired(cross(cur), id)
	})

	// Non-sponsor cannot claw back even after deadline.
	setTime(baseUnix + 3600)
	testing.SetRealm(testing.NewUserRealm(contrib))
	uassert.AbortsWithMessage(t, cur, "BountyForge: only sponsor may claw back expired bounty", func() {
		ClawbackExpired(cross(cur), id)
	})

	// Sponsor reclaims remaining M1 (1,000,000 ugnot).
	testing.SetRealm(testing.NewUserRealm(sponsor))
	refunded := ClawbackExpired(cross(cur), id)
	uassert.Equal(t, int64(1_000_000), refunded)
	uassert.Equal(t, int64(1_000_000), balOf(sponsor))
	uassert.Equal(t, int64(500_000), balOf(contrib))
	uassert.Equal(t, int64(0), TotalEscrowLiability())
	uassert.Equal(t, uint64(0), ActiveBounties())
	uassert.True(t, strings.Contains(GetBountyJSON(id), `"status":"expired"`))
}

// 16. Security: Disputed milestone is SHIELDED from sponsor clawback after deadline!
func TestDisputedMilestoneShieldedFromClawback(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_sh_s")
	contrib := testutils.TestAddress("bf_sh_c")
	arb := testutils.TestAddress("bf_sh_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(2_000_000)
	id := CreateBounty(cross(cur), "Shielded Escrow", specH1, "1000000,1000000", baseUnix+1000, string(arb), 1, 500)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/disputed")
	OpenDispute(cross(cur), id, 0, "Sponsor ghosting before deadline")

	// Deadline passes. Sponsor tries to claw back.
	// M1 (pending) is clawed back, but M0 (disputed) stays LOCKED for arbiter!
	setTime(baseUnix + 1500)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	refunded := ClawbackExpired(cross(cur), id)
	uassert.Equal(t, int64(1_000_000), refunded)
	uassert.Equal(t, int64(1_000_000), TotalEscrowLiability())
	uassert.Equal(t, uint64(1), ActiveBounties())

	// Second clawback attempt must abort since only disputed milestone remains.
	uassert.AbortsWithMessage(t, cur, "BountyForge: no eligible expired milestones to claw back", func() {
		ClawbackExpired(cross(cur), id)
	})

	// Arbiter still resolves M0 even after deadline!
	testing.SetRealm(testing.NewUserRealm(arb))
	uassert.True(t, VoteDispute(cross(cur), id, 0, 10000, "Contributor delivered before deadline"))
	uassert.Equal(t, int64(0), TotalEscrowLiability())
	uassert.Equal(t, uint64(0), ActiveBounties())
	uassert.Equal(t, int64(950_000), balOf(contrib))
	uassert.Equal(t, int64(50_000), balOf(arb))
}

// 17. Unclaimed bounty can be clawed back in full after deadline; cannot be claimed after deadline.
func TestUnclaimedExpiredClawbackAndClaimBlock(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_unc_s")
	contrib := testutils.TestAddress("bf_unc_c")
	arb := testutils.TestAddress("bf_unc_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(750_000)
	id := CreateBounty(cross(cur), "Unclaimed", specH1, "750000", baseUnix+100, string(arb), 1, 0)

	setTime(baseUnix + 100)
	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "BountyForge: cannot claim expired bounty", func() {
		ClaimBounty(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.Equal(t, int64(750_000), ClawbackExpired(cross(cur), id))
	uassert.Equal(t, int64(750_000), balOf(sponsor))
}

// 18. Cannot submit milestone after deadline.
func TestRejectLateSubmission(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_late_s")
	contrib := testutils.TestAddress("bf_late_c")
	arb := testutils.TestAddress("bf_late_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(500_000)
	id := CreateBounty(cross(cur), "Strict Deadline", specH1, "500000", baseUnix+100, string(arb), 1, 0)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)

	setTime(baseUnix + 100)
	uassert.AbortsWithMessage(t, cur, "BountyForge: cannot submit milestone after deadline", func() {
		SubmitMilestone(cross(cur), id, 0, proofH1, "https://example.com/late")
	})
}

// 19. Past deadline rejected on CreateBounty.
func TestRejectPastDeadlineOnCreate(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_pd_s")
	arb := testutils.TestAddress("bf_pd_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(500_000)

	uassert.AbortsWithMessage(t, cur, "BountyForge: deadlineUnix must be strictly in the future", func() {
		CreateBounty(cross(cur), "Past", specH1, "500000", baseUnix, string(arb), 1, 0)
	})
}

// 20. 3-of-5 arbiter panel median resilience against 1 extreme malicious vote + zero-dust fee split.
func TestThreeOfFiveArbiterOutlierResistance(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_35_s")
	contrib := testutils.TestAddress("bf_35_c")
	a1 := testutils.TestAddress("bf_35_a1")
	a2 := testutils.TestAddress("bf_35_a2")
	a3 := testutils.TestAddress("bf_35_a3")
	a4 := testutils.TestAddress("bf_35_a4")
	a5 := testutils.TestAddress("bf_35_a5")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id := CreateBounty(
		cross(cur),
		"ZK Verifier",
		specH1,
		"1000000",
		baseUnix+86400,
		string(a1)+","+string(a2)+","+string(a3)+","+string(a4)+","+string(a5),
		3,
		100, // 1% fee = 10,000 ugnot across 3 voters -> [3334, 3333, 3333]
	)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id)
	SubmitMilestone(cross(cur), id, 0, proofH3, "git://github.com/ngominhtam1998/bountyforge.git")
	OpenDispute(cross(cur), id, 0, "Benchmark disagreement")

	// Arbiter 1 maliciously votes 0 bps; Arbiter 2 votes 8000; Arbiter 3 votes 9000 -> median = 8000!
	testing.SetRealm(testing.NewUserRealm(a1))
	uassert.False(t, VoteDispute(cross(cur), id, 0, 0, "Reject all"))
	testing.SetRealm(testing.NewUserRealm(a2))
	uassert.False(t, VoteDispute(cross(cur), id, 0, 8000, "Mostly done"))
	testing.SetRealm(testing.NewUserRealm(a3))
	uassert.True(t, VoteDispute(cross(cur), id, 0, 9000, "Nearly complete"))

	// fee = 10,000; distributable = 990,000; contributor = 792,000; sponsor = 198,000.
	uassert.Equal(t, int64(792_000), balOf(contrib))
	uassert.Equal(t, int64(198_000), balOf(sponsor))
	uassert.Equal(t, int64(3_334), balOf(a1))
	uassert.Equal(t, int64(3_333), balOf(a2))
	uassert.Equal(t, int64(3_333), balOf(a3))
	uassert.Equal(t, int64(1_000_000), balOf(contrib)+balOf(sponsor)+balOf(a1)+balOf(a2)+balOf(a3))
}

// 21. JSON getters, Pagination, Proof Registry miss, and gnoweb Render routes.
func TestJSONGettersAndRenderRoutes(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_rnd_s")
	contrib := testutils.TestAddress("bf_rnd_c")
	arb := testutils.TestAddress("bf_rnd_a")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(1_000_000)
	id1 := CreateBounty(cross(cur), `Quote "Safe" Title`, specH1, "1000000", baseUnix+86400, string(arb), 1, 300)

	testing.SetRealm(testing.NewUserRealm(contrib))
	testing.SetOriginSend(nil)
	ClaimBounty(cross(cur), id1)
	SubmitMilestone(cross(cur), id1, 0, proofH1, "https://github.com/ngominhtam1998/bountyforge")

	stats := GetStatsJSON()
	uassert.True(t, strings.Contains(stats, `"totalBounties":1`))
	uassert.True(t, strings.Contains(stats, `"solvent":true`))

	list := ListBountiesJSON(0, 10)
	uassert.True(t, strings.Contains(list, `Quote \"Safe\" Title`))

	// Proof lookup hit vs miss.
	uassert.True(t, strings.Contains(LookupProofJSON(proofH1), `"found":true`))
	uassert.Equal(t, `{"found":false}`, LookupProofJSON(proofH2))

	// Render routes: dashboard, detail, json, invalid id.
	dash := Render("")
	uassert.True(t, strings.Contains(dash, "BountyForge"))
	uassert.True(t, strings.Contains(dash, "SOLVENT (100% Backed)"))

	detail := Render("bounty/1")
	uassert.True(t, strings.Contains(detail, "Bounty #1"))
	uassert.True(t, strings.Contains(detail, proofH1[:16]))

	jsonView := Render("json")
	uassert.True(t, strings.Contains(jsonView, `"realm":"`))
	uassert.True(t, strings.Contains(jsonView, `"stats":{`))
	uassert.True(t, strings.Contains(jsonView, `"bounties":[`))

	missing := Render("bounty/999")
	uassert.True(t, strings.Contains(missing, "not found"))
}

// 22. Boundary & invalid ID / milestone index errors.
func TestInvalidIDsAndIndices(cur realm, t *testing.T) {
	defer resetRealmState()
	sponsor := testutils.TestAddress("bf_idx_s")
	arb := testutils.TestAddress("bf_idx_a")
	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	creditDeposit(500_000)
	id := CreateBounty(cross(cur), "Bounds", specH1, "500000", baseUnix+3600, string(arb), 1, 0)

	uassert.PanicsWithMessage(t, cur, "BountyForge: bounty not found", func() {
		GetBountyJSON(0)
	})
	uassert.PanicsWithMessage(t, cur, "BountyForge: bounty not found", func() {
		GetBountyJSON(99)
	})
	uassert.AbortsWithMessage(t, cur, "BountyForge: milestone index out of range", func() {
		ApproveMilestone(cross(cur), id, 5)
	})
	uassert.AbortsWithMessage(t, cur, "BountyForge: milestone index out of range", func() {
		ApproveMilestone(cross(cur), id, -1)
	})
}
