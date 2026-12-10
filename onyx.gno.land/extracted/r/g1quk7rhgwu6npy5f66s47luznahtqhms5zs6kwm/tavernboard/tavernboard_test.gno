package tavernboard

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var pkgAddr = chain.PackageAddress("gno.land/r/g1quk7rhgwu6npy5f66s47luznahtqhms5zs6kwm/tavernboard")

func resetTestState() {
	quests = avl.Tree{}
	questCounter = 0
}

func TestCreateQuest(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster1")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := CreateQuest(cross(cur), "Fix the tavern sign", "Repaint the hanging sign by the door.")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, QuestCount())

	q := GetQuest(id)
	uassert.Equal(t, poster, q.poster)
	uassert.Equal(t, int64(1000), q.reward)
	uassert.Equal(t, StatusOpen, q.status)
	uassert.Equal(t, "Fix the tavern sign", q.title)
	uassert.Equal(t, "Repaint the hanging sign by the door.", q.description)
	uassert.Equal(t, "", q.proof)

	// Second quest gets the next id.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	id2 := CreateQuest(cross(cur), "Sweep the floor", "Sweep before opening time.")
	uassert.Equal(t, 2, id2)
	uassert.Equal(t, 2, QuestCount())
}

func TestCreateQuest_BadInput(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster2")
	testing.SetRealm(testing.NewUserRealm(poster))

	// No payment sent.
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "quest reward must be sent as ugnot only", func() {
		CreateQuest(cross(cur), "Title", "Desc")
	})

	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot2", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "quest reward must be sent as ugnot only", func() {
		CreateQuest(cross(cur), "Title", "Desc")
	})

	// Zero reward.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 0}})
	uassert.AbortsWithMessage(t, cur, "reward must be between 1 and 1000000000000 ugnot", func() {
		CreateQuest(cross(cur), "Title", "Desc")
	})

	// Empty title.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "title must be 1-120 characters", func() {
		CreateQuest(cross(cur), "", "Desc")
	})

	// Empty description.
	uassert.AbortsWithMessage(t, cur, "description must be 1-1000 characters", func() {
		CreateQuest(cross(cur), "Title", "")
	})

	// Unknown quest id: GetQuest is a local (non-crossing) call, so the
	// panic is asserted with PanicsWithMessage, not AbortsWithMessage.
	uassert.PanicsWithMessage(t, cur, "unknown quest id", func() { GetQuest(99) })

	uassert.Equal(t, 0, QuestCount())
}

func TestClaimQuest(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster3")
	hunter := testutils.TestAddress("hunter3")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	id := CreateQuest(cross(cur), "Carry the barrels", "Move 10 barrels to the cellar.")

	// Poster cannot claim own quest.
	uassert.AbortsWithMessage(t, cur, "poster cannot claim own quest", func() {
		ClaimQuest(cross(cur), id)
	})

	// Hunter claims.
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.Equal(t, StatusClaimed, q.status)
	uassert.Equal(t, hunter, q.hunter)

	// Double claim aborts.
	other := testutils.TestAddress("other3")
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "quest is not open", func() {
		ClaimQuest(cross(cur), id)
	})
}

func TestFullFlow_ReleaseReward(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster4")
	hunter := testutils.TestAddress("hunter4")
	// Fund the realm so the escrow payout can move real (mocked) coins.
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 3000}})
	id := CreateQuest(cross(cur), "Brew a new ale", "Invent a house ale for the weekend.")

	// Release before claim aborts.
	uassert.AbortsWithMessage(t, cur, "quest is not claimed", func() {
		ReleaseReward(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)

	// Release before proof aborts.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "hunter has not submitted proof yet", func() {
		ReleaseReward(cross(cur), id)
	})

	// Hunter submits proof; only the hunter can.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only the hunter can submit proof", func() {
		SubmitProof(cross(cur), id, "Done, see the cellar.")
	})
	testing.SetRealm(testing.NewUserRealm(hunter))
	SubmitProof(cross(cur), id, "Done, see the cellar.")
	uassert.Equal(t, "Done, see the cellar.", GetQuest(id).proof)

	// Only the poster can release.
	uassert.AbortsWithMessage(t, cur, "only the poster can release the reward", func() {
		ReleaseReward(cross(cur), id)
	})

	// Hunter balance before release is zero; poster releases.
	banker_ := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(0), banker_.GetCoin(hunter, "ugnot"))
	testing.SetRealm(testing.NewUserRealm(poster))
	ReleaseReward(cross(cur), id)
	uassert.Equal(t, StatusDone, GetQuest(id).status)
	uassert.Equal(t, int64(3000), banker_.GetCoin(hunter, "ugnot"))

	// Release twice aborts.
	uassert.AbortsWithMessage(t, cur, "quest is not claimed", func() {
		ReleaseReward(cross(cur), id)
	})
}

func TestCancelQuest_RefundsPoster(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster5")
	hunter := testutils.TestAddress("hunter5")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 4000}})
	id := CreateQuest(cross(cur), "Mend the roof", "Patch the leak above table 3.")

	// Non-poster cannot cancel.
	testing.SetRealm(testing.NewUserRealm(hunter))
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel the quest", func() {
		CancelQuest(cross(cur), id)
	})

	// Poster cancels: escrow refunded.
	banker_ := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(0), banker_.GetCoin(poster, "ugnot"))
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelQuest(cross(cur), id)
	uassert.Equal(t, StatusCancelled, GetQuest(id).status)
	uassert.Equal(t, int64(4000), banker_.GetCoin(poster, "ugnot"))

	// Cancel twice aborts.
	uassert.AbortsWithMessage(t, cur, "only an open quest can be cancelled", func() {
		CancelQuest(cross(cur), id)
	})
}

func TestCancelAfterClaim_Aborts(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster6")
	hunter := testutils.TestAddress("hunter6")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := CreateQuest(cross(cur), "Polish the mugs", "Polish all 40 mugs.")
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only an open quest can be cancelled", func() {
		CancelQuest(cross(cur), id)
	})
}

func TestDisputeAndResolve(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster7")
	hunter := testutils.TestAddress("hunter7")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000}})
	id := CreateQuest(cross(cur), "Write the tavern song", "Compose a song for Friday night.")
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "Song attached.")

	// A stranger cannot dispute.
	stranger := testutils.TestAddress("stranger7")
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the poster or the hunter can dispute", func() {
		DisputeQuest(cross(cur), id)
	})

	// Hunter disputes; resolve in hunter's favour pays the hunter.
	testing.SetRealm(testing.NewUserRealm(hunter))
	DisputeQuest(cross(cur), id)
	uassert.Equal(t, StatusDisputed, GetQuest(id).status)
	banker_ := banker.NewReadonlyBanker()
	testing.SetRealm(testing.NewUserRealm(poster))
	ResolveDispute(cross(cur), id, true)
	uassert.Equal(t, StatusDone, GetQuest(id).status)
	uassert.Equal(t, int64(5000), banker_.GetCoin(hunter, "ugnot"))
}

func TestDisputeResolve_RefundPoster(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster8")
	hunter := testutils.TestAddress("hunter8")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 6000}})
	id := CreateQuest(cross(cur), "Tune the piano", "Tune the old piano in the corner.")
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)

	// Resolve without a dispute aborts.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "quest is not disputed", func() {
		ResolveDispute(cross(cur), id, true)
	})

	// Poster disputes, then resolves in own favour: refund.
	DisputeQuest(cross(cur), id)
	banker_ := banker.NewReadonlyBanker()
	ResolveDispute(cross(cur), id, false)
	uassert.Equal(t, StatusCancelled, GetQuest(id).status)
	uassert.Equal(t, int64(6000), banker_.GetCoin(poster, "ugnot"))
	uassert.Equal(t, int64(0), banker_.GetCoin(hunter, "ugnot"))
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()

	poster := testutils.TestAddress("poster9")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := CreateQuest(cross(cur), "Light the lanterns", "Light all lanterns at dusk.")

	home := Render("")
	uassert.True(t, len(home) > 0)
	uassert.Equal(t, "404 — quest not found", Render("99"))
	detail := Render("1")
	uassert.True(t, len(detail) > 0)
	uassert.Equal(t, 1, id)
}
