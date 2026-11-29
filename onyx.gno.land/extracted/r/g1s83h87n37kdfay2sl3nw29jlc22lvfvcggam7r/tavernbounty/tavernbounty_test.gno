package tavernbounty

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1s83h87n37kdfay2sl3nw29jlc22lvfvcggam7r/tavernbounty"

func resetState() {
	questSeq = 0
	quests = avl.NewTree()
	profiles = avl.NewTree()
	totalEscrow = 0
	totalVolumePaid = 0
	totalQuestsCount = 0
}

func fundRealmForTest(amt int64) {
	pkgAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUGNOT, Amount: amt}})
}

func TestFullMilestoneLifecycleAndCrowdSponsor(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("patron")
	sponsor := testutils.TestAddress("sponsor")
	hunter := testutils.TestAddress("hunter")
	arbiter := testutils.TestAddress("arbiter")
	pkgAddr := chain.PackageAddress(testPkgPath)
	ro := banker.NewReadonlyBanker()

	// Seed realm bank balance to mirror incoming tx -send envelopes in unit tests.
	fundRealmForTest(1_500_000)

	// 1. Patron posts a 2-milestone quest for 1,000,000 ugnot (400k + 600k).
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_000}})
	qID := PostQuest(
		cross(cur),
		"Build Gno Indexer",
		"Create a real-time indexer for TavernBounty QuestPosted events.",
		"Infrastructure",
		"Schema & Parser:400000;Indexer & Tests:600000",
		48,
		arbiter,
	)
	uassert.Equal(t, 1, QuestCount())
	uassert.Equal(t, int64(1_000_000), TotalEscrowLocked())

	// 2. Community sponsor adds +500,000 ugnot (split 40/60 => +200k / +300k).
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500_000}})
	SponsorQuest(cross(cur), qID, "Boosting for faster delivery")

	q := mustGetQuest(qID)
	uassert.Equal(t, int64(1_500_000), q.TotalEscrow)
	uassert.Equal(t, int64(600_000), q.Milestones[0].Reward)
	uassert.Equal(t, int64(900_000), q.Milestones[1].Reward)

	// 3. Patron cannot self-claim.
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsWithMessage(t, cur, "patron cannot claim their own quest", func() {
		ClaimQuest(cross(cur), qID)
	})

	// 4. Adventurer claims and submits Milestone 0.
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), qID)
	uassert.Equal(t, string(StatusActive), string(q.Status))

	SubmitMilestone(cross(cur), qID, 0, "https://github.com/teylerboal-dev/tavern-bounty", "Schema implemented")
	uassert.Equal(t, string(MilestoneSubmitted), string(q.Milestones[0].Status))

	// 5. Unauthorized caller cannot approve.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.AbortsWithMessage(t, cur, "only the quest patron can approve milestones", func() {
		ApproveMilestone(cross(cur), qID, 0)
	})

	// 6. Patron approves Milestone 0 => 600,000 ugnot paid to hunter.
	hunterBefore := ro.GetCoin(hunter, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), qID, 0)
	uassert.Equal(t, hunterBefore+600_000, ro.GetCoin(hunter, DenomUGNOT))
	uassert.Equal(t, int64(900_000), q.RemainingEscrow)
	uassert.Equal(t, string(StatusActive), string(q.Status))

	// 7. Adventurer submits Milestone 1 and Patron approves => Quest COMPLETED + Guild Rank upgrade!
	testing.SetRealm(testing.NewUserRealm(hunter))
	SubmitMilestone(cross(cur), qID, 1, "https://github.com/teylerboal-dev/tavern-bounty/releases", "Indexer & 100% tests green")
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), qID, 1)

	uassert.Equal(t, string(StatusCompleted), string(q.Status))
	uassert.Equal(t, int64(0), q.RemainingEscrow)
	uassert.Equal(t, int64(0), TotalEscrowLocked())
	uassert.Equal(t, int64(1_500_000), TotalVolumePaid())
	uassert.Equal(t, hunterBefore+1_500_000, ro.GetCoin(hunter, DenomUGNOT))
	uassert.Equal(t, int64(0), ro.GetCoin(pkgAddr, DenomUGNOT))

	// Adventurer earned 25 + 25 + 50 = 100 XP => Journeyman rank!
	prof := getOrCreateProfile(hunter)
	uassert.Equal(t, int64(100), prof.XP)
	uassert.Equal(t, string(RankJourneyman), string(prof.Rank()))
	uassert.Equal(t, 1, prof.QuestsCompleted)

	// Verify Render routes work cleanly and contain expected data.
	home := Render("")
	uassert.True(t, strings.Contains(home, "Build Gno Indexer"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))

	detail := Render("quest/" + qID)
	uassert.True(t, strings.Contains(detail, "1.5 GNOT"))
	uassert.True(t, strings.Contains(detail, "APPROVED"))

	guild := Render("guild/" + hunter.String())
	uassert.True(t, strings.Contains(guild, "Journeyman"))

	lb := Render("leaderboard")
	uassert.True(t, strings.Contains(lb, "Hall of Fame"))

	api := Render("api/state")
	uassert.True(t, strings.Contains(api, `"totalPaidUgnot":1500000`))
}

func TestDisputeResolutionBothBranches(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("disp_patron")
	hunter := testutils.TestAddress("disp_hunter")
	arbiter := testutils.TestAddress("disp_arbiter")
	stranger := testutils.TestAddress("disp_stranger")
	ro := banker.NewReadonlyBanker()
	fundRealmForTest(500_000)

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500_000}})
	qID := PostQuest(cross(cur), "Audit Realm", "Review escrow math", "Security", "Report:500000", 24, arbiter)

	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), qID)
	SubmitMilestone(cross(cur), qID, 0, "https://example.com/report-v1", "Draft audit")

	// Patron disputes quality.
	testing.SetRealm(testing.NewUserRealm(patron))
	OpenDispute(cross(cur), qID, 0, "Missing PoC test case")

	// Stranger cannot resolve dispute.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the designated quest arbiter can resolve disputes", func() {
		ResolveDispute(cross(cur), qID, 0, true, "unauthorized")
	})

	// Arbiter requests revision => returns to PENDING without moving funds.
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), qID, 0, false, "Please add runnable test")
	q := mustGetQuest(qID)
	uassert.Equal(t, string(MilestonePending), string(q.Milestones[0].Status))
	uassert.Equal(t, int64(500_000), q.RemainingEscrow)

	// Hunter resubmits, opens dispute when patron stalls, arbiter rules in favor of hunter.
	testing.SetRealm(testing.NewUserRealm(hunter))
	SubmitMilestone(cross(cur), qID, 0, "https://example.com/report-v2", "Added runnable PoC")
	OpenDispute(cross(cur), qID, 0, "Deliverable meets full spec")

	before := ro.GetCoin(hunter, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), qID, 0, true, "Verified complete")
	uassert.Equal(t, string(StatusCompleted), string(q.Status))
	uassert.Equal(t, before+500_000, ro.GetCoin(hunter, DenomUGNOT))
}

func TestCancelAndRefundMultiSponsor(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("ref_patron")
	sponsor := testutils.TestAddress("ref_sponsor")
	ro := banker.NewReadonlyBanker()
	fundRealmForTest(800_000)

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500_000}})
	qID := PostQuest(cross(cur), "Draft Spec", "Draft spec doc", "Docs", "Spec:500000", 24, "")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 300_000}})
	SponsorQuest(cross(cur), qID, "Co-funding")

	patronBefore := ro.GetCoin(patron, DenomUGNOT)
	sponsorBefore := ro.GetCoin(sponsor, DenomUGNOT)

	testing.SetRealm(testing.NewUserRealm(patron))
	CancelAndRefundQuest(cross(cur), qID)

	q := mustGetQuest(qID)
	uassert.Equal(t, string(StatusCancelled), string(q.Status))
	uassert.Equal(t, int64(0), TotalEscrowLocked())
	uassert.Equal(t, patronBefore+500_000, ro.GetCoin(patron, DenomUGNOT))
	uassert.Equal(t, sponsorBefore+300_000, ro.GetCoin(sponsor, DenomUGNOT))
}

func TestAntiSquattingReclaimAndAbandon(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("sq_patron")
	squatter := testutils.TestAddress("sq_hunter1")
	builder := testutils.TestAddress("sq_hunter2")

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 250_000}})
	qID := PostQuest(cross(cur), "Fix Parser", "Fix edge case", "Core", "Patch:250000", 1, "")

	testing.SetRealm(testing.NewUserRealm(squatter))
	ClaimQuest(cross(cur), qID)

	// Cannot reclaim before deadline expires.
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "claim deadline has not expired yet", func() {
		ReclaimStaleQuest(cross(cur), qID)
	})

	// Simulate deadline expiration.
	q := mustGetQuest(qID)
	q.ClaimedAt = time.Now().Add(-2 * time.Hour)

	ReclaimStaleQuest(cross(cur), qID)
	uassert.Equal(t, string(StatusOpen), string(q.Status))
	uassert.Equal(t, address(""), q.Adventurer)

	// Builder claims and voluntarily abandons.
	ClaimQuest(cross(cur), qID)
	uassert.Equal(t, builder, q.Adventurer)
	AbandonQuest(cross(cur), qID)
	uassert.Equal(t, string(StatusOpen), string(q.Status))
}

func TestSecurityGuardsAndSanitization(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("sec_patron")
	hunter := testutils.TestAddress("sec_hunter")

	// 1. Reject non-user CodeRealm call on payable PostQuest (phantom payment protection).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/proxy"))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 100_000}})
	uassert.AbortsWithMessage(t, cur, "payable action requires direct user call (maketx call)", func() {
		PostQuest(cross(cur), "Attack", "Phantom send", "Sec", "M1:100000", 24, "")
	})

	// 2. Reject escrow mismatch.
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 100_000}})
	uassert.AbortsWithMessage(t, cur, "sent 100000ugnot does not match milestone sum 200000ugnot", func() {
		PostQuest(cross(cur), "Mismatch", "Bad math", "Sec", "M1:200000", 24, "")
	})

	// 3. Reject javascript: URL in deliverable & verify markdown injection is sanitized.
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 100_000}})
	qID := PostQuest(cross(cur), "Test | [xss](javascript:alert(1))", "Normal body", "Sec", "M1:100000", 24, "")

	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), qID)
	uassert.AbortsWithMessage(t, cur, "deliverableURL must be a valid http(s) URL", func() {
		SubmitMilestone(cross(cur), qID, 0, "javascript:alert(1)", "bad url")
	})

	home := Render("")
	// Pipe and brackets inside title must be escaped in table cell.
	uassert.True(t, strings.Contains(home, `\|`))
	uassert.False(t, strings.Contains(home, `[xss](javascript:`))
}

func TestStatusFilterLeaderboardAndEdgeCases(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("flt_patron")
	hunterA := testutils.TestAddress("flt_hunterA")
	hunterB := testutils.TestAddress("flt_hunterB")
	fundRealmForTest(900_000)

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 300_000}})
	q1 := PostQuest(cross(cur), "Alpha Quest", "First quest", "Core", "Step 1:300000", 24, "")

	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 600_000}})
	q2 := PostQuest(cross(cur), "Beta Quest", "Second quest", "UI", "Part A:200000;Part B:400000", 48, "")

	// Complete q2 with hunterB so hunterB ranks #1 (100 XP) over patron (0 XP) and hunterA (0 XP).
	testing.SetRealm(testing.NewUserRealm(hunterB))
	ClaimQuest(cross(cur), q2)
	SubmitMilestone(cross(cur), q2, 0, "https://github.com/example/a", "Part A done")
	SubmitMilestone(cross(cur), q2, 1, "https://github.com/example/b", "Part B done")
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveMilestone(cross(cur), q2, 0)
	ApproveMilestone(cross(cur), q2, 1)

	// hunterA claims q1 (ACTIVE).
	testing.SetRealm(testing.NewUserRealm(hunterA))
	ClaimQuest(cross(cur), q1)

	// Verify filtered home renders.
	activeView := Render("?status=active")
	uassert.True(t, strings.Contains(activeView, "Alpha Quest"))
	uassert.False(t, strings.Contains(activeView, "Beta Quest"))

	completedView := Render("?status=completed")
	uassert.True(t, strings.Contains(completedView, "Beta Quest"))
	uassert.False(t, strings.Contains(completedView, "Alpha Quest"))

	// Verify leaderboard ranks hunterB ahead of hunterA.
	lb := Render("leaderboard")
	idxB := strings.Index(lb, hunterB.String())
	idxA := strings.Index(lb, hunterA.String())
	uassert.True(t, idxB > 0 && idxA > 0 && idxB < idxA)

	// Verify 404 render paths do not panic.
	uassert.True(t, strings.Contains(Render("quest/nonexistent!"), "404"))
	uassert.True(t, strings.Contains(Render("guild/g1unknown"), "Not Found"))
}

func TestSponsorProRataRoundingConservation(cur realm, t *testing.T) {
	defer resetState()

	patron := testutils.TestAddress("rnd_patron")
	sponsor := testutils.TestAddress("rnd_sponsor")
	hunter := testutils.TestAddress("rnd_hunter")
	fundRealmForTest(1_000_000)

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 300_000}})
	qID := PostQuest(cross(cur), "Three Way Split", "Test odd remainder", "Math", "M1:100000;M2:100000;M3:100000", 24, "")

	// Add 100,000 ugnot across 3 equal milestones: 33333 + 33333 + 33334 = 100,000 (zero dust lost!).
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 100_000}})
	SponsorQuest(cross(cur), qID, "Odd division test")

	q := mustGetQuest(qID)
	uassert.Equal(t, int64(133_333), q.Milestones[0].Reward)
	uassert.Equal(t, int64(133_333), q.Milestones[1].Reward)
	uassert.Equal(t, int64(133_334), q.Milestones[2].Reward)
	uassert.Equal(t, int64(400_000), q.Milestones[0].Reward+q.Milestones[1].Reward+q.Milestones[2].Reward)

	// Complete all 3 milestones and assert exact conservation to 0 remaining escrow.
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), qID)
	for i := 0; i < 3; i++ {
		SubmitMilestone(cross(cur), qID, i, "https://example.com/m", "delivered")
	}
	testing.SetRealm(testing.NewUserRealm(patron))
	for i := 0; i < 3; i++ {
		ApproveMilestone(cross(cur), qID, i)
	}
	uassert.Equal(t, int64(0), q.RemainingEscrow)
	uassert.Equal(t, int64(400_000), q.PaidOut)
}
