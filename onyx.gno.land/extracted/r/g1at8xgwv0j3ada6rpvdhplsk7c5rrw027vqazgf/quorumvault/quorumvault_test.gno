package quorumvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	vaults = avl.NewTree()
	idGen = seqid.ID(0)
	totalEscrowed = 0
	totalReleased = 0
	totalRefunded = 0
	totalVaults = 0
}

func TestFullMilestoneLifecycleAndOverpaymentRefund(cur realm, t *testing.T) {
	defer resetState()

	pkgAddr := cur.Address()
	sponsor := testutils.TestAddress("sponsor")
	beneficiary := testutils.TestAddress("beneficiary")
	rev1 := testutils.TestAddress("rev1")
	rev2 := testutils.TestAddress("rev2")
	rev3 := testutils.TestAddress("rev3")

	// Fund realm balance as if sponsor attached 750_000 ugnot for 500_000 ugnot of milestones.
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 750_000)))
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 750_000)))

	reviewersCSV := rev1.String() + "," + rev2.String() + "," + rev3.String()
	vaultID := CreateVault(
		cross(cur),
		"Gno Indexer Grant",
		"Build a GraphQL event indexer for Gno.land",
		beneficiary,
		reviewersCSV,
		2,
		"Spec & Prototype|Production Deploy",
		"200000,300000",
	)
	uassert.Equal(t, uint64(1), vaultID)

	// Verify 250_000 ugnot overpayment was refunded to sponsor.
	roBanker := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(250_000), roBanker.GetCoin(sponsor, DenomUgnot))
	uassert.Equal(t, int64(500_000), roBanker.GetCoin(pkgAddr, DenomUgnot))

	// Beneficiary submits milestone 0 deliverable.
	testing.SetRealm(testing.NewUserRealm(beneficiary))
	SubmitDeliverable(cross(cur), vaultID, 0, "https://github.com/ntnfit/quorumvault", "Prototype PR merged with 100% test coverage")

	// Reviewer 1 approves -> 1/2 approvals (not yet released).
	testing.SetRealm(testing.NewUserRealm(rev1))
	released := ApproveMilestone(cross(cur), vaultID, 0)
	uassert.False(t, released)
	uassert.Equal(t, int64(0), roBanker.GetCoin(beneficiary, DenomUgnot))

	// Reviewer 2 approves -> 2/2 quorum reached -> 200_000 ugnot released atomically!
	testing.SetRealm(testing.NewUserRealm(rev2))
	released = ApproveMilestone(cross(cur), vaultID, 0)
	uassert.True(t, released)
	uassert.Equal(t, int64(200_000), roBanker.GetCoin(beneficiary, DenomUgnot))

	// Complete milestone 1 to finalize vault.
	testing.SetRealm(testing.NewUserRealm(beneficiary))
	SubmitDeliverable(cross(cur), vaultID, 1, "https://github.com/ntnfit/quorumvault/releases", "Deployed on Onyx testnet")

	testing.SetRealm(testing.NewUserRealm(rev2))
	uassert.False(t, ApproveMilestone(cross(cur), vaultID, 1))

	testing.SetRealm(testing.NewUserRealm(rev3))
	uassert.True(t, ApproveMilestone(cross(cur), vaultID, 1))
	uassert.Equal(t, int64(500_000), roBanker.GetCoin(beneficiary, DenomUgnot))

	summary := GetVaultSummary(vaultID)
	uassert.Equal(t, StatusCompleted, summary.Status)
	uassert.Equal(t, int64(500_000), summary.ReleasedAmount)
}

func TestCancelVaultRefundsUnclaimedMilestones(cur realm, t *testing.T) {
	defer resetState()

	pkgAddr := cur.Address()
	sponsor := testutils.TestAddress("sponsor_cancel")
	beneficiary := testutils.TestAddress("benef_cancel")
	rev1 := testutils.TestAddress("rev_cancel")

	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 400_000)))
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 400_000)))

	vaultID := CreateVault(
		cross(cur),
		"Docs Sprint",
		"Write tutorials",
		beneficiary,
		rev1.String(),
		1,
		"Part 1|Part 2",
		"150000,250000",
	)

	// Complete milestone 0 first.
	testing.SetRealm(testing.NewUserRealm(beneficiary))
	SubmitDeliverable(cross(cur), vaultID, 0, "https://docs.gno.land", "Part 1 done")

	testing.SetRealm(testing.NewUserRealm(rev1))
	uassert.True(t, ApproveMilestone(cross(cur), vaultID, 0))

	// Sponsor cancels remaining milestone 1 -> receives 250_000 ugnot refund.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	refunded := CancelVault(cross(cur), vaultID)
	uassert.Equal(t, int64(250_000), refunded)

	roBanker := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(150_000), roBanker.GetCoin(beneficiary, DenomUgnot))
	uassert.Equal(t, int64(250_000), roBanker.GetCoin(sponsor, DenomUgnot))

	summary := GetVaultSummary(vaultID)
	uassert.Equal(t, StatusCancelled, summary.Status)
	uassert.Equal(t, int64(250_000), summary.RefundedAmount)
}

func TestDuplicateApprovalAndUnauthorizedPanics(cur realm, t *testing.T) {
	defer resetState()

	pkgAddr := cur.Address()
	sponsor := testutils.TestAddress("sponsor_sec")
	beneficiary := testutils.TestAddress("benef_sec")
	rev1 := testutils.TestAddress("rev1_sec")
	rev2 := testutils.TestAddress("rev2_sec")
	outsider := testutils.TestAddress("outsider")

	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 100_000)))
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 100_000)))

	vaultID := CreateVault(
		cross(cur),
		"Security Test",
		"Verify strict access controls",
		beneficiary,
		rev1.String()+","+rev2.String(),
		2,
		"Audit",
		"100000",
	)

	// Outsider cannot submit deliverable.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "quorumvault: only beneficiary can submit deliverables", func() {
		SubmitDeliverable(cross(cur), vaultID, 0, "https://example.com", "fake")
	})

	// Beneficiary submits.
	testing.SetRealm(testing.NewUserRealm(beneficiary))
	SubmitDeliverable(cross(cur), vaultID, 0, "https://example.com/pr/1", "audit report")

	// Outsider cannot approve.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "quorumvault: caller is not an authorized reviewer", func() {
		ApproveMilestone(cross(cur), vaultID, 0)
	})

	// Reviewer 1 cannot approve twice.
	testing.SetRealm(testing.NewUserRealm(rev1))
	uassert.False(t, ApproveMilestone(cross(cur), vaultID, 0))
	uassert.AbortsWithMessage(t, cur, "quorumvault: reviewer already approved this milestone", func() {
		ApproveMilestone(cross(cur), vaultID, 0)
	})
}

func TestRenderSanitizesMarkdownAndShowsViews(cur realm, t *testing.T) {
	defer resetState()

	pkgAddr := cur.Address()
	sponsor := testutils.TestAddress("sponsor_render")
	beneficiary := testutils.TestAddress("benef_render")
	rev1 := testutils.TestAddress("rev_render")

	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 1_000_000)))

	CreateVault(
		cross(cur),
		"Grant [click](https://evil.test) *bold*",
		"Safe description",
		beneficiary,
		rev1.String(),
		1,
		"Ship v1",
		"1000000",
	)

	home := Render("")
	uassert.True(t, strings.Contains(home, "QuorumVault"))
	uassert.True(t, strings.Contains(home, "1 GNOT"))
	// Ensure raw markdown link syntax from title was neutralized.
	uassert.False(t, strings.Contains(home, "[click](https://evil.test)"))

	detail := Render("vault/1")
	uassert.True(t, strings.Contains(detail, "Vault #1"))
	uassert.True(t, strings.Contains(detail, "Ship v1"))

	sec := Render("security")
	uassert.True(t, strings.Contains(sec, "OriginSend EOA Guard"))
}
