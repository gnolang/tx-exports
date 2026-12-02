package questhall

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	resetBoardVars()
}

func fundRealm(realmAddr address, ugnot int64) {
	if ugnot > 0 {
		coins := chain.Coins{chain.NewCoin("ugnot", ugnot)}
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr, coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func TestQuestLifecycleHappyPathAndBalances(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor1")
	hunter := testutils.TestAddress("hunter1")
	realmAddr := cur.Address()
	roBanker := banker.NewReadonlyBanker()
	startRealmBal := roBanker.GetCoins(realmAddr).AmountOf("ugnot")
	startHunterBal := roBanker.GetCoins(hunter).AmountOf("ugnot")

	// 1. Sponsor creates funded quest (5 GNOT)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 5_000_000)
	id := CreateQuest(cross(cur), "Build Onyx Indexer CLI", "Implement fast tx scanner for Onyx testnet.", "DevTool", 48)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, 1, GetQuestCount())
	uassert.Equal(t, startRealmBal+5_000_000, roBanker.GetCoins(realmAddr).AmountOf("ugnot"))

	// 2. Hunter claims quest and submits deliverable proof
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	fundRealm(realmAddr, 0)
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://github.com/example/onyx-indexer/pull/1")

	// 3. Sponsor approves and releases escrowed funds
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	ApproveAndPayout(cross(cur), id)

	uassert.Equal(t, startRealmBal, roBanker.GetCoins(realmAddr).AmountOf("ugnot"))
	uassert.Equal(t, startHunterBal+5_000_000, roBanker.GetCoins(hunter).AmountOf("ugnot"))
	uassert.True(t, strings.Contains(GetQuestJSON(id), `"status":"COMPLETED"`))
	uassert.True(t, strings.Contains(Render(""), "5 GNOT"))
	uassert.True(t, strings.Contains(Render("stats"), hunter.String()))
}

func TestCrowdfundTopUpQuest(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor_cf")
	backer := testutils.TestAddress("backer_cf")
	hunter := testutils.TestAddress("hunter_cf")
	realmAddr := cur.Address()
	roBanker := banker.NewReadonlyBanker()
	startHunterBal := roBanker.GetCoins(hunter).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 4_000_000)
	id := CreateQuest(cross(cur), "Improve gnoweb UX", "Add responsive dark mode styles.", "Frontend", 24)

	// Community member tops up +3 GNOT
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginCaller(backer)
	fundRealm(realmAddr, 3_000_000)
	newTotal := TopUpQuest(cross(cur), id)
	uassert.Equal(t, int64(7_000_000), newTotal)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	fundRealm(realmAddr, 0)
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://github.com/example/gnoweb-ux/pull/9")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	ApproveAndPayout(cross(cur), id)

	uassert.Equal(t, startHunterBal+7_000_000, roBanker.GetCoins(hunter).AmountOf("ugnot"))
	uassert.True(t, strings.Contains(GetQuestJSON(id), `"contributors":2`))
}

func TestUnauthorizedApproveAborts(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor2")
	hunter := testutils.TestAddress("hunter2")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 2_000_000)
	id := CreateQuest(cross(cur), "Write Realm Docs", "Document AVL tree patterns.", "Docs", 24)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	fundRealm(realmAddr, 0)
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://github.com/example/docs")

	uassert.AbortsWithMessage(t, cur, "only sponsor can approve payout", func() {
		ApproveAndPayout(cross(cur), id)
	})
}

func TestSponsorCannotSelfClaim(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor_self")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 2_000_000)
	id := CreateQuest(cross(cur), "Self Claim Guard", "Ensure sponsor cannot snipe own quest.", "SmartContract", 24)

	fundRealm(realmAddr, 0)
	uassert.AbortsWithMessage(t, cur, "sponsor cannot claim own quest", func() {
		ClaimQuest(cross(cur), id)
	})
}

func TestCancelOpenQuestRefundsSponsor(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor3")
	realmAddr := cur.Address()
	roBanker := banker.NewReadonlyBanker()
	startRealmBal := roBanker.GetCoins(realmAddr).AmountOf("ugnot")
	startSponsorBal := roBanker.GetCoins(sponsor).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 3_000_000)
	id := CreateQuest(cross(cur), "Design Quest Icons", "Create 8 SVG badges.", "Design", 72)

	fundRealm(realmAddr, 0)
	CancelAndRefund(cross(cur), id)

	uassert.Equal(t, startRealmBal, roBanker.GetCoins(realmAddr).AmountOf("ugnot"))
	uassert.Equal(t, startSponsorBal+3_000_000, roBanker.GetCoins(sponsor).AmountOf("ugnot"))
	uassert.True(t, strings.Contains(GetQuestJSON(id), `"status":"CANCELLED"`))
	uassert.True(t, strings.Contains(Render("quest/1"), "CANCELLED"))
}

func TestPrematureCancelAfterClaimAborts(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor4")
	hunter := testutils.TestAddress("hunter4")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 3_000_000)
	id := CreateQuest(cross(cur), "Build SDK Wrapper", "TypeScript RPC client.", "DevTool", 48)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	fundRealm(realmAddr, 0)
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	uassert.AbortsWithMessage(t, cur, "cannot cancel active claimed/submitted quest before deadline", func() {
		CancelAndRefund(cross(cur), id)
	})
}

func TestReleaseClaimAllowsSecondHunter(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor5")
	hunterA := testutils.TestAddress("hunter5a")
	hunterB := testutils.TestAddress("hunter5b")
	realmAddr := cur.Address()
	roBanker := banker.NewReadonlyBanker()
	startHunterABal := roBanker.GetCoins(hunterA).AmountOf("ugnot")
	startHunterBBal := roBanker.GetCoins(hunterB).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 2_500_000)
	id := CreateQuest(cross(cur), "Audit Escrow Logic", "Check CEI ordering.", "SmartContract", 24)

	testing.SetRealm(testing.NewUserRealm(hunterA))
	testing.SetOriginCaller(hunterA)
	fundRealm(realmAddr, 0)
	ClaimQuest(cross(cur), id)
	ReleaseClaim(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(hunterB))
	testing.SetOriginCaller(hunterB)
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://github.com/example/audit/1")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	ApproveAndPayout(cross(cur), id)

	uassert.Equal(t, startHunterBBal+2_500_000, roBanker.GetCoins(hunterB).AmountOf("ugnot"))
	uassert.Equal(t, startHunterABal, roBanker.GetCoins(hunterA).AmountOf("ugnot"))
}

func TestValidationAndJSONRoutes(cur realm, t *testing.T) {
	resetState()

	sponsor := testutils.TestAddress("sponsor6")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginCaller(sponsor)
	fundRealm(realmAddr, 500_000)
	uassert.AbortsWithMessage(t, cur, "must attach at least 1000000 ugnot (1 GNOT) and only ugnot", func() {
		CreateQuest(cross(cur), "Underfunded", "Should fail minimum.", "DevTool", 10)
	})

	fundRealm(realmAddr, 2_000_000)
	CreateQuest(cross(cur), "Valid Quest", "Valid spec.", "DevTool", 10)

	uassert.True(t, strings.Contains(GetBoardJSON(), `"total_quests":1`))
	uassert.True(t, strings.Contains(GetStatsJSON(), `"total_escrow_ugnot":2000000`))
	uassert.True(t, strings.Contains(Render("help"), "TopUpQuest"))
}
