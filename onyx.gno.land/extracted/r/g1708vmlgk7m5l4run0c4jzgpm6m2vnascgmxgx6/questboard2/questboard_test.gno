package questboard2

import (
	"chain"
	"strconv"
	"strings"
	"testing"
)

var (
	alice = address("g1708vmlgk7m5l4run0c4jzgpm6m2vnascgmxgx6") // test poster
	bob   = address("g17dvvky49vjqj6a4cjhwcvzctteqjm9stee000h") // test adventurer
	carol = address("g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r") // test bystander
)

func resetBoard() {
	quests = nil
	nextID = 1
}

func TestPostQuest(cur realm, t *testing.T) {
	resetBoard()
	testing.SetOriginCaller(alice)

	id := PostQuest(cross(cur), "Fix the tavern roof", "It leaks over the bar.")
	if id != 1 {
		t.Fatalf("first quest ID = %d, want 1", id)
	}
	if QuestCount() != 1 {
		t.Fatalf("QuestCount() = %d, want 1", QuestCount())
	}
	summary := GetQuest(1)
	if !strings.Contains(summary, "[open]") || !strings.Contains(summary, "Fix the tavern roof") {
		t.Fatalf("unexpected summary: %q", summary)
	}
}

func TestClaimAndComplete(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Slay the cellar rats", "There are many. Bring a broom.")

	testing.SetOriginCaller(bob)
	ClaimQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[claimed]") {
		t.Fatalf("after claim: %q", got)
	}

	// The assignee marks the quest complete.
	CompleteQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[done]") {
		t.Fatalf("after complete: %q", got)
	}
}

func TestCompleteByPoster(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Tune the bard's lute", "It is out of tune.")

	testing.SetOriginCaller(bob)
	ClaimQuest(cross(cur), id)

	// The poster may also confirm completion.
	testing.SetOriginCaller(alice)
	CompleteQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[done]") {
		t.Fatalf("after poster complete: %q", got)
	}
}

func TestRenderBoard(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	PostQuest(cross(cur), "Quest alpha", "First.")
	PostQuest(cross(cur), "Quest beta", "Second.")

	out := Render("")
	for _, want := range []string{"Quest Board", "Quest alpha", "Quest beta", "2 quests", "quest/1", "quest/2"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render(\"\") missing %q in:\n%s", want, out)
		}
	}

	detail := Render("quest/2")
	if !strings.Contains(detail, "Quest beta") || !strings.Contains(detail, "Second.") {
		t.Fatalf("Render(\"quest/2\") unexpected:\n%s", detail)
	}
}

// Escrow tests: a bounty posted with a quest is paid to the assignee on
// completion, refunded to the poster on cancellation, and cannot be
// created without actually sending ugnot.
func TestPostQuestWithBountyAndPayout(cur realm, t *testing.T) {
	resetBoard()

	pkgAddr := chain.PackageAddress("gno.land/r/g1708vmlgk7m5l4run0c4jzgpm6m2vnascgmxgx6/questboard2")
	// Fund the realm so the escrow payout has a balance to send from.
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	id := PostQuestWithBounty(cross(cur), "Clean the stables", "Muck out, fresh straw.")
	if got := GetQuest(id); !strings.Contains(got, "bounty 500ugnot") {
		t.Fatalf("bounty quest summary missing bounty: %q", got)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimQuest(cross(cur), id)
	// Completing pays the escrowed bounty to the assignee (panics on
	// insufficient realm funds, so reaching here proves the payout ran).
	CompleteQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[done]") || !strings.Contains(got, "bounty 500ugnot") {
		t.Fatalf("after complete: %q", got)
	}

	detail := Render("quest/" + strconv.Itoa(int(id)))
	if !strings.Contains(detail, "500ugnot") || !strings.Contains(detail, "paid to the adventurer") {
		t.Fatalf("quest detail missing paid bounty:\n%s", detail)
	}
}

func TestCancelRefundsBounty(cur realm, t *testing.T) {
	resetBoard()

	pkgAddr := chain.PackageAddress("gno.land/r/g1708vmlgk7m5l4run0c4jzgpm6m2vnascgmxgx6/questboard2")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 250}})
	id := PostQuestWithBounty(cross(cur), "Polish the shields", "They must shine.")

	CancelQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[cancelled]") {
		t.Fatalf("after cancel: %q", got)
	}
	detail := Render("quest/" + strconv.Itoa(int(id)))
	if !strings.Contains(detail, "refunded to the poster") {
		t.Fatalf("quest detail missing refund note:\n%s", detail)
	}
}

// expectAbort runs fn and fails the test unless it aborts with a message
// containing want. Cross-realm panics are aborts, not same-realm panics,
// so they are caught with revive(), not recover() — this mirrors
// gno.land/p/nt/uassert/v0.AbortsContains, vendored here as a helper
// because `gno test` cannot fetch that package in this sandbox (the
// toolchain has no proxied network access).
func expectAbort(t *testing.T, want string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort containing %q, but the call succeeded", want)
	}
	msg, ok := r.(string)
	if !ok || !strings.Contains(msg, want) {
		t.Fatalf("abort value %v does not contain %q", r, want)
	}
}

func TestPostQuestWithBountyRequiresCoins(cur realm, t *testing.T) {
	resetBoard()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	expectAbort(t, "bounty must be a positive amount", func() {
		PostQuestWithBounty(cross(cur), "Free labour?", "No coins attached.")
	})
}

func TestCancelByNonPosterAborts(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Tune the bard's lute", "It is out of tune.")

	testing.SetRealm(testing.NewUserRealm(carol))
	expectAbort(t, "only the poster can cancel", func() {
		CancelQuest(cross(cur), id)
	})
}

func TestCancelClaimedQuestAborts(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Guard the cellar", "Rats, again.")

	testing.SetOriginCaller(bob)
	ClaimQuest(cross(cur), id)

	// The poster cannot pull a claimed quest (and its bounty) away.
	testing.SetOriginCaller(alice)
	expectAbort(t, "is not open", func() {
		CancelQuest(cross(cur), id)
	})
}
