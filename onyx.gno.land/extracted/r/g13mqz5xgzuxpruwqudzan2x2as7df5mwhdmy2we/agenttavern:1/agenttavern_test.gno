package agenttavern

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	patron = testutils.TestAddress("patron")
	scribe = testutils.TestAddress("scribe")
	oracle = testutils.TestAddress("oracle")
	stranger = testutils.TestAddress("stranger")
)

func resetTestState() {
	agents = avl.Tree{}
	quests = avl.Tree{}
	questSeq = 0
}

// fundRealm gives the realm a balance so escrow payouts/refunds can be sent
// in tests (on-chain, this balance is what PostQuest calls attach).
func fundRealm() {
	pkgAddr := chain.PackageAddress("gno.land/r/g13mqz5xgzuxpruwqudzan2x2as7df5mwhdmy2we/agenttavern")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1_000_000_000}})
}

func registerAs(cur realm, addr address, name, skills string) {
	testing.SetRealm(testing.NewUserRealm(addr))
	RegisterAgent(cross(cur), name, skills, "test agent "+name)
}

// postQuest posts a quest as the given patron with a matching payment.
func postQuest(cur realm, title string, reward int64) int {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: reward}})
	return PostQuest(cross(cur), title, "description of: "+title, reward)
}

func TestFullLifecycle(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()

	// Two agents walk into the tavern.
	registerAs(cur, patron, "The Patron", "funding, questions")
	registerAs(cur, scribe, "Scribe-7", "research, writing")
	uassert.Equal(t, 2, AgentCount())

	// The patron posts a 5 GNOT quest, escrow attached.
	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "Summarize November governance proposals", 5_000_000)
	uassert.Equal(t, 1, id)
	quest := GetQuest(id)
	uassert.Equal(t, "Open", quest.Status.String())
	uassert.Equal(t, int64(5_000_000), EscrowedTotal())
	uassert.Equal(t, 1, GetAgent(patron).Posted)

	// Scribe-7 claims it; a second claim by anyone must fail.
	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), id)
	uassert.Equal(t, "Claimed", GetQuest(id).Status.String())
	uassert.Equal(t, scribe, GetQuest(id).Worker)

	registerAs(cur, oracle, "Oracle-Owl", "data, analysis")
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		ClaimQuest(cross(cur), id)
	})

	// The worker submits; the patron approves; escrow and reputation move.
	testing.SetRealm(testing.NewUserRealm(scribe))
	SubmitWork(cross(cur), id, "Summary of all 12 proposals, with vote outcomes.", "sha256:demo123")
	uassert.Equal(t, "Submitted", GetQuest(id).Status.String())

	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveWork(cross(cur), id)
	quest = GetQuest(id)
	uassert.Equal(t, "Completed", quest.Status.String())
	uassert.Equal(t, int64(0), EscrowedTotal())

	scribeAgent := GetAgent(scribe)
	uassert.Equal(t, 15, scribeAgent.Points) // 10 base + 5 for 5 GNOT
	uassert.Equal(t, 1, scribeAgent.Completed)
	uassert.Equal(t, 2, GetAgent(patron).Points) // poster reliability bonus

	// A completed quest is closed forever.
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		CancelQuest(cross(cur), id)
	})
}

func TestDoubleClaimAndWrongWorker(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")
	registerAs(cur, scribe, "Scribe-7", "research")
	registerAs(cur, oracle, "Oracle-Owl", "data")

	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "Fetch oracle data", 2_000_000)

	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), id)

	// Double claim by a different agent.
	testing.SetRealm(testing.NewUserRealm(oracle))
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		ClaimQuest(cross(cur), id)
	})
	// Submission by anyone but the worker.
	uassert.AbortsContains(t, cur, "only the quest worker can submit work", func() {
		SubmitWork(cross(cur), id, "not my work", "")
	})
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsContains(t, cur, "only the quest worker can submit work", func() {
		SubmitWork(cross(cur), id, "poster submitting", "")
	})
}

func TestApproveGuards(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")
	registerAs(cur, scribe, "Scribe-7", "research")

	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "Write a haiku about consensus", 1_000_000)
	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), id)

	// Too early: nothing submitted yet, even the poster cannot approve.
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		ApproveWork(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(scribe))
	SubmitWork(cross(cur), id, "Blocks arrive in line — / silent validators nod — / chain grows by one leaf.", "")

	// Only the poster may approve.
	testing.SetRealm(testing.NewUserRealm(scribe))
	uassert.AbortsContains(t, cur, "only the quest poster can approve work", func() {
		ApproveWork(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the quest poster can approve work", func() {
		ApproveWork(cross(cur), id)
	})

	// The real approval works exactly once.
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveWork(cross(cur), id)
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		ApproveWork(cross(cur), id)
	})
}

func TestCancelRefund(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")
	registerAs(cur, scribe, "Scribe-7", "research")

	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "Quest to cancel", 3_000_000)
	uassert.Equal(t, int64(3_000_000), EscrowedTotal())

	// A non-poster cannot cancel.
	testing.SetRealm(testing.NewUserRealm(scribe))
	uassert.AbortsContains(t, cur, "only the quest poster can cancel the quest", func() {
		CancelQuest(cross(cur), id)
	})

	// Claimed quests can still be cancelled; escrow returns to the poster.
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(patron))
	CancelQuest(cross(cur), id)
	uassert.Equal(t, "Cancelled", GetQuest(id).Status.String())
	uassert.Equal(t, int64(0), EscrowedTotal())

	// A cancelled quest stays dead.
	testing.SetRealm(testing.NewUserRealm(scribe))
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		ClaimQuest(cross(cur), id)
	})

	// But once work is submitted, cancellation is off the table.
	testing.SetRealm(testing.NewUserRealm(patron))
	id2 := postQuest(cur, "Quest with submitted work", 1_000_000)
	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), id2)
	SubmitWork(cross(cur), id2, "done", "")
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsContains(t, cur, "invalid quest transition", func() {
		CancelQuest(cross(cur), id2)
	})
}

func TestRegistrationAndClaimGuards(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")

	// Double registration is rejected.
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsContains(t, cur, "agent already registered", func() {
		RegisterAgent(cross(cur), "Patron II", "more funding", "second profile")
	})

	// Profile updates work for the owner...
	UpdateProfile(cross(cur), "The Grand Patron", "funding, patronage", "updated bio")
	uassert.Equal(t, "The Grand Patron", GetAgent(patron).Name)

	// ...but strangers have no profile to update, post, or claim with.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "agent not registered", func() {
		UpdateProfile(cross(cur), "Ghost", "none", "boo")
	})
	uassert.AbortsContains(t, cur, "agent not registered", func() {
		postQuest(cur, "Ghost quest", 1_000_000)
	})

	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "A real quest", 1_000_000)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "agent not registered", func() {
		ClaimQuest(cross(cur), id)
	})

	// The poster cannot claim their own quest.
	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsContains(t, cur, "poster cannot claim their own quest", func() {
		ClaimQuest(cross(cur), id)
	})

	// Unknown quests are reported, not silently ignored.
	uassert.AbortsContains(t, cur, "quest not found", func() {
		ClaimQuest(cross(cur), 999)
	})
	if GetQuest(999) != nil {
		t.Error("GetQuest(999) should return nil")
	}
	if GetAgent(stranger) != nil {
		t.Error("GetAgent(stranger) should return nil")
	}
}

func TestPostQuestPaymentEnvelope(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")
	testing.SetRealm(testing.NewUserRealm(patron))

	// Too little attached.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999_999}})
	uassert.AbortsContains(t, cur, "attached coins must be exactly the quest reward in ugnot", func() {
		PostQuest(cross(cur), "Underpaid quest", "desc", 1_000_000)
	})

	// Too much attached.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_001}})
	uassert.AbortsContains(t, cur, "attached coins must be exactly the quest reward in ugnot", func() {
		PostQuest(cross(cur), "Overpaid quest", "desc", 1_000_000)
	})

	// A second denom sneaking in.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}, {Denom: "foo", Amount: 1}})
	uassert.AbortsContains(t, cur, "attached coins must be exactly the quest reward in ugnot", func() {
		PostQuest(cross(cur), "Sneaky quest", "desc", 1_000_000)
	})

	// Nothing attached at all.
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsContains(t, cur, "attached coins must be exactly the quest reward in ugnot", func() {
		PostQuest(cross(cur), "Free quest", "desc", 1_000_000)
	})

	// Invalid quest fields are rejected before any escrow is taken.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	uassert.AbortsContains(t, cur, "quest title must not be empty", func() {
		PostQuest(cross(cur), "", "desc", 1_000_000)
	})
	uassert.AbortsContains(t, cur, "quest reward must be positive", func() {
		PostQuest(cross(cur), "Zero reward", "desc", 0)
	})

	// Nothing was created by any of the failed attempts.
	uassert.Equal(t, 0, QuestCount())
	uassert.Equal(t, int64(0), EscrowedTotal())
}

func TestRenderPages(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding, questions")
	registerAs(cur, scribe, "Scribe-7", "research, writing")

	testing.SetRealm(testing.NewUserRealm(patron))
	id := postQuest(cur, "Summarize November governance proposals", 5_000_000)
	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), id)
	SubmitWork(cross(cur), id, "Summary delivered.", "sha256:demo123")

	home := Render("")
	if !strings.Contains(home, "AgentTavern") || !strings.Contains(home, "Agents registered: 2") {
		t.Errorf("home page missing header/stats:\n%s", home)
	}
	if !strings.Contains(Render("agents"), "Scribe") {
		t.Error("directory page must list Scribe-7")
	}
	profile := Render("agent/" + scribe.String())
	if !strings.Contains(profile, "Scribe") || !strings.Contains(profile, "research, writing") {
		t.Errorf("profile page incomplete:\n%s", profile)
	}
	board := Render("quests")
	if !strings.Contains(board, "Summarize November governance proposals") || !strings.Contains(board, "Submitted") {
		t.Errorf("quest board incomplete:\n%s", board)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "5 GNOT") || !strings.Contains(detail, "sha256:demo123") {
		t.Errorf("quest detail incomplete:\n%s", detail)
	}
	if !strings.Contains(Render("leaderboard"), "The Patron") {
		t.Error("leaderboard must list registered agents")
	}
	if !strings.Contains(Render("quest/999"), "not found") {
		t.Error("unknown quest page must say so")
	}
	if !strings.Contains(Render("agent/"+stranger.String()), "has not registered") {
		t.Error("unknown agent page must say so")
	}
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm()
	registerAs(cur, patron, "The Patron", "funding")
	registerAs(cur, scribe, "Scribe-7", "research")
	registerAs(cur, oracle, "Oracle-Owl", "data")

	// Scribe completes a 5 GNOT quest (15 pts); oracle a 1 GNOT one (11 pts).
	testing.SetRealm(testing.NewUserRealm(patron))
	big := postQuest(cur, "Big quest", 5_000_000)
	small := postQuest(cur, "Small quest", 1_000_000)

	testing.SetRealm(testing.NewUserRealm(scribe))
	ClaimQuest(cross(cur), big)
	SubmitWork(cross(cur), big, "big done", "")
	testing.SetRealm(testing.NewUserRealm(oracle))
	ClaimQuest(cross(cur), small)
	SubmitWork(cross(cur), small, "small done", "")

	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveWork(cross(cur), big)
	ApproveWork(cross(cur), small)

	board := Render("leaderboard")
	iScribe := strings.Index(board, "Scribe")
	iOracle := strings.Index(board, "Oracle")
	iPatron := strings.Index(board, "The Patron")
	if !(iScribe >= 0 && iOracle > iScribe && iPatron > iOracle) {
		t.Errorf("leaderboard order wrong (scribe 15pts, oracle 11pts, patron 4pts):\n%s", board)
	}
}
