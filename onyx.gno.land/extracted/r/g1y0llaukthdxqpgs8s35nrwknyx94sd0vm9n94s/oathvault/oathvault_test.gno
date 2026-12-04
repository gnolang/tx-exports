package oathvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetRealmForTest() {
	initState()
}

func fundAndCreateEscrow(
	cur realm,
	buyer address,
	contractor address,
	arbiter address,
	title string,
	summary string,
	durationBlocks int64,
	specs string,
	deposit int64,
) int {
	pkgAddr := chain.PackageAddress(realmPkgPath)
	coins := chain.NewCoins(chain.NewCoin(DenomUGNOT, deposit))
	testing.IssueCoins(pkgAddr, coins)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(coins)
	return CreateEscrow(cross(cur), contractor, arbiter, title, summary, durationBlocks, specs)
}

func TestMilestoneDeliveryAndReleaseFlow(cur realm, t *testing.T) {
	defer resetRealmForTest()

	buyer := testutils.TestAddress("ov_buyer_1")
	contractor := testutils.TestAddress("ov_contractor_1")
	arbiter := testutils.TestAddress("ov_arbiter_1")
	ro := banker.NewReadonlyBanker()
	contractorBefore := ro.GetCoin(contractor, DenomUGNOT)

	id := fundAndCreateEscrow(
		cur, buyer, contractor, arbiter,
		"Smart Contract Audit",
		"Two-stage review with proof hashes",
		500,
		"Threat Model:1500000|Final Report:2500000",
		4_000_000,
	)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(4_000_000), TotalLocked())
	uassert.True(t, IsSolvent())

	// Contractor submits deliverable proof for milestone 0.
	testing.SetRealm(testing.NewUserRealm(contractor))
	testing.SetOriginSend(chain.Coins{})
	SubmitDeliverable(
		cross(cur),
		id,
		0,
		"https://github.com/khalifdarma/oathvault-gno/releases/tag/m1",
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
		"Signed threat model PDF",
	)

	// Buyer releases milestone 0.
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	ReleaseMilestone(cross(cur), id, 0)

	uassert.Equal(t, contractorBefore+1_500_000, ro.GetCoin(contractor, DenomUGNOT))
	uassert.Equal(t, int64(2_500_000), TotalLocked())
	uassert.True(t, IsSolvent())

	// Buyer releases milestone 1 and escrow auto-completes.
	ReleaseMilestone(cross(cur), id, 1)
	e, ok := GetEscrow(id)
	uassert.True(t, ok)
	uassert.Equal(t, StatusCompleted, e.Status)
	uassert.Equal(t, int64(0), e.Remaining())
	uassert.Equal(t, contractorBefore+4_000_000, ro.GetCoin(contractor, DenomUGNOT))
}

func TestDisputeAndZeroDustArbiterSplit(cur realm, t *testing.T) {
	defer resetRealmForTest()

	buyer := testutils.TestAddress("ov_buyer_2")
	contractor := testutils.TestAddress("ov_contractor_2")
	arbiter := testutils.TestAddress("ov_arbiter_2")
	ro := banker.NewReadonlyBanker()
	buyerBefore := ro.GetCoin(buyer, DenomUGNOT)
	contractorBefore := ro.GetCoin(contractor, DenomUGNOT)

	id := fundAndCreateEscrow(
		cur, buyer, contractor, arbiter,
		"Indexer Build",
		"Custom event indexer",
		1000,
		"Schema:1000000|Pipeline:1000001",
		2_000_001,
	)

	// Buyer raises dispute before any release.
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	RaiseDispute(cross(cur), id, "Pipeline latency above agreed SLA")

	// Unauthorized caller cannot resolve dispute.
	uassert.AbortsWithMessage(t, cur, ErrNotArbiter.Error(), func() {
		ResolveDispute(cross(cur), id, 5000, "self ruling")
	})

	// Arbiter resolves with 7000 bps (70% contractor / 30% buyer), zero dust.
	testing.SetRealm(testing.NewUserRealm(arbiter))
	testing.SetOriginSend(chain.Coins{})
	ResolveDispute(cross(cur), id, 7000, "Core schema delivered; partial pipeline refund")

	e, _ := GetEscrow(id)
	uassert.Equal(t, StatusResolved, e.Status)
	uassert.Equal(t, int64(0), e.Remaining())
	uassert.Equal(t, contractorBefore+1_400_000, ro.GetCoin(contractor, DenomUGNOT))
	uassert.Equal(t, buyerBefore+600_001, ro.GetCoin(buyer, DenomUGNOT))
	uassert.Equal(t, int64(0), TotalLocked())
	uassert.True(t, IsSolvent())
}

func TestTimeoutRefundEnforcesDeadline(cur realm, t *testing.T) {
	defer resetRealmForTest()

	buyer := testutils.TestAddress("ov_buyer_3")
	contractor := testutils.TestAddress("ov_contractor_3")
	arbiter := testutils.TestAddress("ov_arbiter_3")
	ro := banker.NewReadonlyBanker()
	buyerBefore := ro.GetCoin(buyer, DenomUGNOT)

	id := fundAndCreateEscrow(
		cur, buyer, contractor, arbiter,
		"SDK Docs",
		"Documentation sprint",
		25,
		"Draft:1000000|Examples:1000000",
		2_000_000,
	)

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, ErrDeadlineNotReached.Error(), func() {
		ClaimTimeoutRefund(cross(cur), id)
	})

	testing.SkipHeights(25)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	ClaimTimeoutRefund(cross(cur), id)

	e, _ := GetEscrow(id)
	uassert.Equal(t, StatusRefunded, e.Status)
	uassert.Equal(t, buyerBefore+2_000_000, ro.GetCoin(buyer, DenomUGNOT))
	uassert.Equal(t, int64(0), TotalLocked())
}

func TestRenderRoutesAndJSON(cur realm, t *testing.T) {
	defer resetRealmForTest()

	buyer := testutils.TestAddress("ov_buyer_4")
	contractor := testutils.TestAddress("ov_contractor_4")
	arbiter := testutils.TestAddress("ov_arbiter_4")

	id := fundAndCreateEscrow(
		cur, buyer, contractor, arbiter,
		"UI Polish",
		"Design system pass",
		200,
		"Audit:500000|Build:500000",
		1_000_000,
	)
	uassert.Equal(t, 1, id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# OathVault"))
	uassert.True(t, strings.Contains(home, "SOLVENT"))
	uassert.True(t, strings.Contains(home, "UI Polish"))

	detail := Render("escrow/1")
	uassert.True(t, strings.Contains(detail, "Escrow #1: UI Polish"))
	uassert.True(t, strings.Contains(detail, "ReleaseMilestone"))

	jsonOut := Render("api/state.json")
	uassert.True(t, strings.Contains(jsonOut, `"solvent":true`))
	uassert.True(t, strings.Contains(jsonOut, `"totalLocked":1000000`))
}

