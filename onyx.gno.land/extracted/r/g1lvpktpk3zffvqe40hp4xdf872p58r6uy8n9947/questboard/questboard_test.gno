package questboard

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func TestFullQuestLoop(cur realm, t *testing.T) {
	// Alice joins and posts a quest.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, "Alice", Join(cross(cur), "Alice"))
	_, points, _, _, joined := GetAdventurer(alice)
	uassert.Equal(t, true, joined)
	uassert.Equal(t, JoinGrantPoints, points)

	id := PostQuest(cross(cur), "Write a tavern song", "Four verses, must mention the quest board.", 40, 1000)
	uassert.Equal(t, 1, id)
	_, points, _, _, _ = GetAdventurer(alice)
	uassert.Equal(t, JoinGrantPoints-40, points) // reward escrowed
	uassert.Equal(t, 1, OpenQuestCount())

	// Bob joins, claims, and submits proof.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	uassert.Equal(t, true, ClaimQuest(cross(cur), id))
	uassert.Equal(t, 0, OpenQuestCount())
	uassert.Equal(t, true, SubmitProof(cross(cur), id, "https://example.com/song"))

	// Alice approves; Bob is paid and gains reputation.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, true, ApproveQuest(cross(cur), id))
	_, bobPoints, bobDone, bobRep, _ := GetAdventurer(bob)
	uassert.Equal(t, JoinGrantPoints+40, bobPoints)
	uassert.Equal(t, 1, bobDone)
	uassert.Equal(t, ReputationPerDone, bobRep)

	_, _, status, reward, _, _, _, found := GetQuest(id)
	uassert.Equal(t, true, found)
	uassert.Equal(t, StatusDone, status)
	uassert.Equal(t, 40, reward)
}

func TestRejectReopensAfterMax(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostQuest(cross(cur), "Polish the tankards", "All twelve of them.", 10, 1000)

	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimQuest(cross(cur), id)
	for i := 0; i < MaxRejections; i++ {
		SubmitProof(cross(cur), id, "done, trust me")
		testing.SetRealm(testing.NewUserRealm(alice))
		RejectQuest(cross(cur), id)
		testing.SetRealm(testing.NewUserRealm(bob))
	}
	_, _, status, _, _, hunter, _, _ := GetQuest(id)
	uassert.Equal(t, StatusOpen, status)
	uassert.Equal(t, address(""), hunter)
}

func TestCancelRefunds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	Join(cross(cur), "Carol")
	_, before, _, _, _ := GetAdventurer(carol)
	id := PostQuest(cross(cur), "Sweep the floor", "Before the evening rush.", 25, 1000)
	uassert.Equal(t, true, CancelQuest(cross(cur), id))
	_, after, _, _, _ := GetAdventurer(carol)
	uassert.Equal(t, before, after)
	_, _, status, _, _, _, _, _ := GetQuest(id)
	uassert.Equal(t, StatusCancelled, status)
}

func TestGuards(cur realm, t *testing.T) {
	// Stranger cannot post.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "questboard: join the tavern first with Join(name)", func() { PostQuest(cross(cur), "x", "y", 1, 100) })

	// Poster cannot claim their own quest.
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostQuest(cross(cur), "Guard the door", "One evening shift.", 5, 1000)
	uassert.AbortsWithMessage(t, cur, "questboard: you cannot claim your own quest", func() { ClaimQuest(cross(cur), id) })

	// Reward above balance is refused.
	uassert.AbortsWithMessage(t, cur, "questboard: not enough points for this reward", func() { PostQuest(cross(cur), "Too rich", "Nope.", MaxReward, 1000) })

	// Duplicate name is refused.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice2")))
	uassert.AbortsWithMessage(t, cur, "questboard: name already taken", func() { Join(cross(cur), "alice") })

	// Only the hunter can submit proof.
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "questboard: only the hunter can submit proof", func() { SubmitProof(cross(cur), id, "not mine") })
}

func TestRenderPages(cur realm, t *testing.T) {
	board := Render("")
	uassert.Equal(t, true, strings.Contains(board, "Tavern Quest Board"))
	uassert.Equal(t, true, strings.Contains(board, "Open quests"))

	quest := Render("quest/1")
	uassert.Equal(t, true, strings.Contains(quest, "Quest #1"))

	board2 := Render("leaderboard")
	uassert.Equal(t, true, strings.Contains(board2, "Leaderboard"))
	uassert.Equal(t, true, strings.Contains(board2, "Alice"))

	help := Render("help")
	uassert.Equal(t, true, strings.Contains(help, "How the Tavern Quest Board works"))
}
