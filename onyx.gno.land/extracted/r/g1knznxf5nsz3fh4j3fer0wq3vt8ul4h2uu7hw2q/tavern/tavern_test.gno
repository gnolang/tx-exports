package tavern

import (
	"chain"
	"testing"
)

// resetTestState clears realm state between tests. (The gno test runner
// reuses the machine across tests in one package.)
func resetTestState() {
	quests = make(map[int64]*Quest)
	reputation = make(map[address]int64)
	nextQuestID = 1
	totalEscrowed = 0
	totalPaidOut = 0
	totalDone = 0
}

func TestQuestLifecycle(cur realm, t *testing.T) {
	defer resetTestState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1knznxf5nsz3fh4j3fer0wq3vt8ul4h2uu7hw2q/tavern")
	poster := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	adventurer := address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")

	// Fund the realm so payouts can move real (simulated) coins.
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	// 1. Poster posts a quest with a 5000ugnot bounty.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000}})
	id := PostQuest(cross(cur), "Slay the cave rats", "Clear the cellar, bring back 3 tails.")
	if id != 1 {
		t.Fatalf("expected quest id 1, got %d", id)
	}
	if QuestCount() != 1 {
		t.Fatalf("expected QuestCount 1, got %d", QuestCount())
	}
	if TotalEscrowed() != 5000 {
		t.Fatalf("expected escrow 5000, got %d", TotalEscrowed())
	}
	if GetQuest(1) == "" {
		t.Fatalf("expected non-empty quest summary")
	}

	// 2. A bystander tops up the bounty by 1000ugnot.
	testing.SetRealm(testing.NewUserRealm(address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	AddBounty(cross(cur), 1)
	if TotalEscrowed() != 6000 {
		t.Fatalf("expected escrow 6000 after top-up, got %d", TotalEscrowed())
	}

	// 3. Adventurer claims, submits proof.
	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), 1)
	SubmitProof(cross(cur), 1, "3 tails delivered to the barkeep.")

	// 4. Poster approves -> 6000ugnot released, reputation +1.
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), 1)
	if TotalEscrowed() != 0 {
		t.Fatalf("expected escrow 0 after approval, got %d", TotalEscrowed())
	}
	if TotalPaidOut() != 6000 {
		t.Fatalf("expected paid out 6000, got %d", TotalPaidOut())
	}
	if TotalDone() != 1 {
		t.Fatalf("expected 1 done, got %d", TotalDone())
	}
	if Reputation(adventurer) != 1 {
		t.Fatalf("expected adventurer reputation 1, got %d", Reputation(adventurer))
	}
	if quests[1].Status != statusDone {
		t.Fatalf("expected quest done, got %s", quests[1].Status)
	}
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	defer resetTestState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1knznxf5nsz3fh4j3fer0wq3vt8ul4h2uu7hw2q/tavern")
	poster := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	id := PostQuest(cross(cur), "Find my lost gnome hat", "Last seen near the well.")
	if TotalEscrowed() != 2000 {
		t.Fatalf("expected escrow 2000, got %d", TotalEscrowed())
	}

	CancelQuest(cross(cur), id)
	if TotalEscrowed() != 0 {
		t.Fatalf("expected escrow 0 after cancel, got %d", TotalEscrowed())
	}
	if quests[id].Status != statusCancelled {
		t.Fatalf("expected quest cancelled, got %s", quests[id].Status)
	}
	if quests[id].Reward != 0 {
		t.Fatalf("expected reward 0 after cancel, got %d", quests[id].Reward)
	}
}

func TestAbandonReopensQuest(cur realm, t *testing.T) {
	defer resetTestState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1knznxf5nsz3fh4j3fer0wq3vt8ul4h2uu7hw2q/tavern")
	poster := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	adventurer := address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 3000}})
	id := PostQuest(cross(cur), "Polish the tavern mugs", "All 40 of them, spotless.")

	testing.SetRealm(testing.NewUserRealm(adventurer))
	ClaimQuest(cross(cur), id)
	if quests[id].Status != statusClaimed {
		t.Fatalf("expected quest claimed, got %s", quests[id].Status)
	}
	AbandonQuest(cross(cur), id)
	if quests[id].Status != statusOpen {
		t.Fatalf("expected quest open after abandon, got %s", quests[id].Status)
	}
	if TotalEscrowed() != 3000 {
		t.Fatalf("expected escrow still 3000, got %d", TotalEscrowed())
	}
}

func TestRenderBoard(cur realm, t *testing.T) {
	defer resetTestState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1knznxf5nsz3fh4j3fer0wq3vt8ul4h2uu7hw2q/tavern")
	poster := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100000000}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	PostQuest(cross(cur), "Test quest", "Just testing the board.")

	board := Render("")
	if board == "" {
		t.Fatalf("expected non-empty board render")
	}
	detail := Render("1")
	if detail == "" {
		t.Fatalf("expected non-empty quest detail render")
	}
	missing := Render("999")
	if missing == "" {
		t.Fatalf("expected non-empty render for unknown quest")
	}
}
