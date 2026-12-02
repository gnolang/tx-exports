package tavernquest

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

var pkgAddr = chain.PackageAddress("gno.land/r/demo/tavernquest")

const bounty int64 = 50_000_000 // 50 GNOT in ugnot

func TestPostQuest(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster")

	// No coins sent -> rejected.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "bounty must be a positive amount of ugnot",
		func() { PostQuest(cross(cur), "Quest", "desc", 24) })

	// Wrong denomination -> rejected.
	testing.SetOriginSend(chain.Coins{{Denom: "testcoin", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "bounty must be a positive amount of ugnot",
		func() { PostQuest(cross(cur), "Quest", "desc", 24) })

	// Empty title -> rejected.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	uassert.AbortsWithMessage(t, cur, "title must not be empty",
		func() { PostQuest(cross(cur), "", "desc", 24) })

	// Non-positive deadline -> rejected.
	uassert.AbortsWithMessage(t, cur, "deadline must be in the future",
		func() { PostQuest(cross(cur), "Quest", "desc", 0) })

	// Failed attempts must not consume quest IDs.
	uassert.Equal(t, 0, QuestCount())

	// Valid post.
	id := PostQuest(cross(cur), "Paint the tavern sign", "Gold letters, no glitter.", 24)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, QuestCount())

	q := GetQuest(id)
	uassert.Equal(t, poster, q.poster)
	uassert.Equal(t, "Paint the tavern sign", q.title)
	uassert.Equal(t, bounty, q.bounty[0].Amount)
	uassert.Equal(t, "ugnot", q.bounty[0].Denom)
	uassert.Equal(t, "open", q.status.String())
	uassert.Equal(t, "", q.proofURI)
	uassert.True(t, q.deadline.After(q.createdAt), "deadline must be after creation")

	// Render: detail view matches String(), unknown id is a 404.
	uassert.Equal(t, q.String(), Render("1"))
	uassert.Equal(t, "404", Render("99"))
}

func TestLifecyclePay(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster")
	claimer := testutils.TestAddress("claimer")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: bounty}})

	// Poster posts the quest with the bounty attached.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	id := PostQuest(cross(cur), "Fix the tavern roof", "It leaks on the bard.", 48)

	// Approve before delivery is impossible.
	uassert.AbortsWithMessage(t, cur, "quest has no delivered work to approve",
		func() { ApproveAndPay(cross(cur), id) })

	// Claimer takes the quest.
	testing.SetRealm(testing.NewUserRealm(claimer))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.Equal(t, "claimed", q.status.String())
	uassert.Equal(t, claimer, q.claimer)

	// Only the claimer can submit proof; empty proof is rejected.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only the claimer can submit proof",
		func() { SubmitProof(cross(cur), id, "https://example.com/roof.jpg") })
	testing.SetRealm(testing.NewUserRealm(claimer))
	uassert.AbortsWithMessage(t, cur, "proof URI must not be empty",
		func() { SubmitProof(cross(cur), id, "") })
	SubmitProof(cross(cur), id, "https://example.com/roof.jpg")
	uassert.Equal(t, "delivered", GetQuest(id).status.String())

	// Only the poster can approve.
	uassert.AbortsWithMessage(t, cur, "only the poster can approve",
		func() { ApproveAndPay(cross(cur), id) })

	// Poster approves: escrow pays the claimer in full.
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveAndPay(cross(cur), id)
	uassert.Equal(t, "paid", GetQuest(id).status.String())
	uassert.Equal(t, bounty, ugnotBalance(claimer))
	uassert.Equal(t, int64(0), ugnotBalance(pkgAddr))

	// A paid quest is final.
	uassert.AbortsWithMessage(t, cur, "quest has no delivered work to approve",
		func() { ApproveAndPay(cross(cur), id) })
}

func TestClaimGuards(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster")
	claimer := testutils.TestAddress("claimer")
	other := testutils.TestAddress("other")

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	id := PostQuest(cross(cur), "Tune the tavern piano", "It scares the gnomes.", 24)
	testing.SetOriginSend(chain.Coins{})

	// Proof before any claim is rejected.
	uassert.AbortsWithMessage(t, cur, "quest is not claimed",
		func() { SubmitProof(cross(cur), id, "https://example.com/piano.jpg") })

	// The poster cannot claim their own quest.
	uassert.AbortsWithMessage(t, cur, "poster cannot claim their own quest",
		func() { ClaimQuest(cross(cur), id) })

	// First claim wins; a second claim is rejected.
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "quest is not open",
		func() { ClaimQuest(cross(cur), id) })

	// Unknown quest IDs are rejected everywhere.
	uassert.AbortsWithMessage(t, cur, "unknown quest ID",
		func() { ClaimQuest(cross(cur), 999) })
}

func TestCancelQuest(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster")
	claimer := testutils.TestAddress("claimer")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: bounty}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	id := PostQuest(cross(cur), "Stock the cellar", "More ale.", 24)
	testing.SetOriginSend(chain.Coins{})

	// Only the poster can cancel.
	testing.SetRealm(testing.NewUserRealm(claimer))
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel",
		func() { CancelQuest(cross(cur), id) })

	// Poster cancels: the escrow goes back to the poster.
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelQuest(cross(cur), id)
	uassert.Equal(t, "refunded", GetQuest(id).status.String())
	uassert.Equal(t, bounty, ugnotBalance(poster))
	uassert.Equal(t, int64(0), ugnotBalance(pkgAddr))

	// A refunded quest can no longer be claimed.
	testing.SetRealm(testing.NewUserRealm(claimer))
	uassert.AbortsWithMessage(t, cur, "quest is not open",
		func() { ClaimQuest(cross(cur), id) })
}

func TestReclaimExpired(cur realm, t *testing.T) {
	defer resetTestState()
	poster := testutils.TestAddress("poster")
	claimer := testutils.TestAddress("claimer")
	bystander := testutils.TestAddress("bystander")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 2 * bounty}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	id := PostQuest(cross(cur), "Sharpen the tavern knives", "Carefully.", 1)
	testing.SetOriginSend(chain.Coins{})

	// Too early to reclaim.
	uassert.AbortsWithMessage(t, cur, "quest deadline has not passed",
		func() { ReclaimExpired(cross(cur), id) })

	// Claimer takes it but never delivers; deadline passes.
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimQuest(cross(cur), id)
	q := GetQuest(id)
	q.deadline = time.Now().Add(-1 * time.Hour) // simulate the deadline passing

	// Late proof is rejected.
	uassert.AbortsWithMessage(t, cur, "quest deadline has passed",
		func() { SubmitProof(cross(cur), id, "https://example.com/knives.jpg") })

	// Anyone may trigger the reclaim; the money goes to the poster.
	testing.SetRealm(testing.NewUserRealm(bystander))
	ReclaimExpired(cross(cur), id)
	uassert.Equal(t, "refunded", GetQuest(id).status.String())
	uassert.Equal(t, bounty, ugnotBalance(poster))
	uassert.Equal(t, bounty, ugnotBalance(pkgAddr)) // second quest's escrow untouched below

	// An expired open quest can no longer be claimed.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	id2 := PostQuest(cross(cur), "Mop the tavern floor", "Twice.", 1)
	testing.SetOriginSend(chain.Coins{})
	GetQuest(id2).deadline = time.Now().Add(-1 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(claimer))
	uassert.AbortsWithMessage(t, cur, "quest deadline has passed",
		func() { ClaimQuest(cross(cur), id2) })
}

func TestRenderBoard(cur realm, t *testing.T) {
	defer resetTestState()

	// Empty board.
	uassert.True(t, strings.Contains(Render(""), "No quests yet"),
		"empty board should say so")

	poster := testutils.TestAddress("poster")
	claimer := testutils.TestAddress("claimer")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bounty}})
	PostQuest(cross(cur), "Quest alpha", "First.", 24)
	PostQuest(cross(cur), "Quest beta", "Second.", 24)
	testing.SetOriginSend(chain.Coins{})

	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimQuest(cross(cur), 2)

	board := Render("")
	uassert.True(t, strings.Contains(board, "Quest alpha"), "board lists first quest")
	uassert.True(t, strings.Contains(board, "Quest beta"), "board lists second quest")
	uassert.True(t, strings.Contains(board, "open"), "board shows open status")
	uassert.True(t, strings.Contains(board, "claimed"), "board shows claimed status")
}

func ugnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func resetTestState() {
	quests = avl.Tree{}
	counter = 0
}
