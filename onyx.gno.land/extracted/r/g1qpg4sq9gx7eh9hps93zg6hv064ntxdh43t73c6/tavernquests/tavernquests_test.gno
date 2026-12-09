package tavernquests

import (
	"strings"
	"testing"

	"chain"
)

var (
	poster  = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	claimer = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
)

func fundRealm() {
	pkgAddr := chain.PackageAddress("gno.land/r/demo/tavernquests")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100000000)))
}

func TestFullQuestCycle(cur realm, t *testing.T) {
	quests = nil
	nextID = 1
	fundRealm()

	// Poster stakes 5 GNOT on a quest.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000000)))
	id := PostQuest(cross(cur), "Fetch a barrel of ale from the cellar")
	if id != 1 {
		t.Fatalf("expected quest id 1, got %d", id)
	}
	if OpenCount() != 1 {
		t.Fatalf("expected 1 open quest")
	}
	if EscrowTotal() != 5000000 {
		t.Fatalf("expected escrow 5000000, got %d", EscrowTotal())
	}

	// A gnome claims it.
	testing.SetRealm(testing.NewUserRealm(claimer))
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), id)
	if OpenCount() != 0 {
		t.Fatalf("expected 0 open quests after claim")
	}

	// Poster completes it: bounty leaves escrow.
	testing.SetRealm(testing.NewUserRealm(poster))
	CompleteQuest(cross(cur), id)
	if EscrowTotal() != 0 {
		t.Fatalf("expected escrow 0 after completion, got %d", EscrowTotal())
	}
	if !strings.Contains(GetQuest(id), "[done]") {
		t.Fatalf("quest should be done, got: %s", GetQuest(id))
	}
}

func TestCancelRefunds(cur realm, t *testing.T) {
	quests = nil
	nextID = 1
	fundRealm()

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	id := PostQuest(cross(cur), "Polish the tavern sign")
	CancelQuest(cross(cur), id)
	if EscrowTotal() != 0 {
		t.Fatalf("expected escrow 0 after cancel")
	}
	if !strings.Contains(GetQuest(id), "[cancelled]") {
		t.Fatalf("quest should be cancelled, got: %s", GetQuest(id))
	}
}

func TestRenderShowsBoard(cur realm, t *testing.T) {
	quests = nil
	nextID = 1
	fundRealm()

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	PostQuest(cross(cur), "Fetch a barrel of ale")

	out := Render("")
	if !strings.Contains(out, "Tavern Quests") {
		t.Fatalf("render missing title")
	}
	if !strings.Contains(out, "Fetch a barrel of ale") {
		t.Fatalf("render missing quest")
	}
}
