package tavernboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard"

func resetTestState() {
	quests = avl.Tree{}
	nextID = 0
	// init() sets these on deploy; tests reset them explicitly so no
	// test depends on init having run in the test VM.
	boardName = "Tavern Board"
	boardDesc = "Quests and bounties posted by travellers, paid in GNOT held in escrow by this realm."
}

// postQuestAs posts a quest as `name` with `reward` ugnot attached,
// funding the realm escrow first so RealmSend payouts work in tests.
func postQuestAs(cur realm, t *testing.T, name, title, description string, reward int64) int {
	poster := testutils.TestAddress(name)
	pkgAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: reward}})
	id := PostQuest(cross(cur), title, description, reward)
	if id <= 0 {
		t.Fatalf("expected positive quest id, got %d", id)
	}
	return id
}

func TestPostQuest(cur realm, t *testing.T) {
	resetTestState()

	id := postQuestAs(cur, t, "alice", "Fix the tavern sign", "Repaint the wooden sign by the door.", 1000000)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, QuestCount())

	q := GetQuest(id)
	uassert.Equal(t, "Fix the tavern sign", q.Title())
	uassert.Equal(t, "Repaint the wooden sign by the door.", q.Description())
	uassert.Equal(t, testutils.TestAddress("alice"), q.Poster())
	uassert.Equal(t, int64(1000000), q.Reward())
	uassert.True(t, q.Status() == StatusOpen, "expected status open")
	uassert.True(t, q.Claimer() == emptyAddr, "claimer should be empty")

	got := Render("")
	uassert.True(t, strings.Contains(got, "Fix the tavern sign"), "render should contain the title")
	uassert.True(t, strings.Contains(got, "1000000 ugnot"), "render should contain the reward")
	uassert.True(t, strings.Contains(got, "1 open"), "render should count the open quest")
}

func TestPostQuestValidation(cur realm, t *testing.T) {
	resetTestState()

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// No coins sent at all.
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "must send exactly the reward amount in ugnot", func() {
		PostQuest(cross(cur), "Title", "Desc", 1000)
	})

	// Wrong amount sent.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	uassert.AbortsWithMessage(t, cur, "must send exactly the reward amount in ugnot", func() {
		PostQuest(cross(cur), "Title", "Desc", 1000)
	})

	// Wrong denom sent.
	testing.SetOriginSend(chain.Coins{{Denom: "other", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "must send exactly the reward amount in ugnot", func() {
		PostQuest(cross(cur), "Title", "Desc", 1000)
	})

	// Empty title.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "title must be 1-120 characters", func() {
		PostQuest(cross(cur), "", "Desc", 1000)
	})

	// Zero reward.
	uassert.AbortsWithMessage(t, cur, "reward must be positive", func() {
		PostQuest(cross(cur), "Title", "Desc", 0)
	})

	uassert.Equal(t, 0, QuestCount())
}

func TestClaimCompleteFlow(cur realm, t *testing.T) {
	resetTestState()

	id := postQuestAs(cur, t, "alice", "Brew a new ale", "Invent a honey ale for the winter menu.", 2000000)

	bob := testutils.TestAddress("bob")
	banker_ := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(0), banker_.GetCoin(bob, "ugnot"))

	// Bob claims the quest.
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.True(t, q.Status() == StatusClaimed, "expected status claimed")
	uassert.Equal(t, bob, q.Claimer())

	// Alice completes it: the reward moves to Bob.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	CompleteQuest(cross(cur), id)
	q = GetQuest(id)
	uassert.True(t, q.Status() == StatusDone, "expected status done")
	uassert.Equal(t, int64(2000000), banker_.GetCoin(bob, "ugnot"))

	got := Render("")
	uassert.True(t, strings.Contains(got, "1 done"), "render should count the done quest")
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	resetTestState()

	id := postQuestAs(cur, t, "alice", "Sweep the floor", "Sweep the common room before dusk.", 750000)

	alice := testutils.TestAddress("alice")
	banker_ := banker.NewReadonlyBanker()
	before := banker_.GetCoin(alice, "ugnot")

	testing.SetRealm(testing.NewUserRealm(alice))
	CancelQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.True(t, q.Status() == StatusCancelled, "expected status cancelled")
	uassert.Equal(t, before+750000, banker_.GetCoin(alice, "ugnot"))
}

func TestReleaseQuest(cur realm, t *testing.T) {
	resetTestState()

	id := postQuestAs(cur, t, "alice", "Tune the lute", "The bard's lute is out of tune.", 500000)

	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimQuest(cross(cur), id)

	// Bob changes his mind and releases the quest.
	ReleaseQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.True(t, q.Status() == StatusOpen, "expected status open")
	uassert.True(t, q.Claimer() == emptyAddr, "claimer should be cleared")

	// Someone else can now claim it.
	charlie := testutils.TestAddress("charlie")
	testing.SetRealm(testing.NewUserRealm(charlie))
	ClaimQuest(cross(cur), id)
	uassert.Equal(t, charlie, GetQuest(id).Claimer())
}

func TestAccessControl(cur realm, t *testing.T) {
	resetTestState()

	id := postQuestAs(cur, t, "alice", "Guard the cellar", "Watch the cellar during the festival.", 300000)
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Poster cannot claim their own quest.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "poster cannot claim their own quest", func() {
		ClaimQuest(cross(cur), id)
	})

	// Non-poster cannot complete an open quest.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "quest is not claimed", func() {
		CompleteQuest(cross(cur), id)
	})

	// Bob claims; Alice (poster) cannot release Bob's claim.
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the claimer can release a quest", func() {
		ReleaseQuest(cross(cur), id)
	})

	// Bob cannot complete it (only the poster can).
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the poster can complete a quest", func() {
		CompleteQuest(cross(cur), id)
	})

	// A claimed quest cannot be cancelled.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only an open quest can be cancelled", func() {
		CancelQuest(cross(cur), id)
	})

	// Double claim fails.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("charlie")))
	uassert.AbortsWithMessage(t, cur, "quest is not open", func() {
		ClaimQuest(cross(cur), id)
	})

	// Unknown quest id fails everywhere.
	uassert.AbortsWithMessage(t, cur, "quest not found", func() {
		ClaimQuest(cross(cur), 999)
	})
}

func TestListQuestsOrder(cur realm, t *testing.T) {
	resetTestState()

	postQuestAs(cur, t, "alice", "First quest", "One.", 1000)
	postQuestAs(cur, t, "alice", "Second quest", "Two.", 2000)
	postQuestAs(cur, t, "bob", "Third quest", "Three.", 3000)

	list := ListQuests()
	uassert.Equal(t, 3, len(list))
	uassert.Equal(t, 1, list[0].ID())
	uassert.Equal(t, 2, list[1].ID())
	uassert.Equal(t, 3, list[2].ID())
	uassert.Equal(t, "Second quest", list[1].Title())
	uassert.Equal(t, testutils.TestAddress("bob"), list[2].Poster())
}

func TestSetBoardInfoAccessControl(cur realm, t *testing.T) {
	resetTestState()

	// A random user is not the board keeper (the deployer is).
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "only the board keeper can change board info", func() {
		SetBoardInfo(cross(cur), "New name", "New description")
	})
	uassert.Equal(t, "Tavern Board", BoardName())
}
