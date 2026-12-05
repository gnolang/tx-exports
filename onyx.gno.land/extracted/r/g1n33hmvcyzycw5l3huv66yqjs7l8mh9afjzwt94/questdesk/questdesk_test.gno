package questdesk

import (
	"chain"
	"strings"
	"testing"
)

func resetState() {
	quests = nil
	nextID = 1
}

func TestPostClaimSubmitPay(cur realm, t *testing.T) {
	resetState()
	poster := address("g1jg8mtutu9khhfwc4nxmuhcpgfkquy04wk52h6j")
	worker := address("g1w3jhxapcv7fgcqkmsvbdyj0vd5mpjh5gvbqg3p")
	pkgAddr := cur.Address()

	testing.IssueCoins(poster, chain.Coins{{"ugnot", 5_000_000}})
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 0}})

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	// Fund realm as if -send landed
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1_000_000}})

	id := PostQuest(cross(cur), "Translate FAQ", "EN to ZH, 3 pages", 48)
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	if Count() != 1 {
		t.Fatalf("expected 1 quest")
	}

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	ClaimQuest(cross(cur), 1)
	SubmitWork(cross(cur), 1, "https://example.com/proof.md")

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveAndPay(cross(cur), 1)

	sum := GetQuest(1)
	if !strings.Contains(sum, "[paid]") {
		t.Fatalf("expected paid, got %s", sum)
	}
	out := Render("")
	if !strings.Contains(out, "QuestDesk") {
		t.Fatalf("render missing title")
	}
	detail := Render("1")
	if !strings.Contains(detail, "Translate FAQ") {
		t.Fatalf("detail missing title: %s", detail)
	}
}

func TestCancelOpen(cur realm, t *testing.T) {
	resetState()
	poster := address("g1jg8mtutu9khhfwc4nxmuhcpgfkquy04wk52h6j")
	pkgAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000}})

	id := PostQuest(cross(cur), "Cancel me", "will cancel", 24)
	CancelOpen(cross(cur), id)
	sum := GetQuest(id)
	if !strings.Contains(sum, "[cancelled]") {
		t.Fatalf("expected cancelled, got %s", sum)
	}
}

func TestRejectClaimed(cur realm, t *testing.T) {
	resetState()
	poster := address("g1jg8mtutu9khhfwc4nxmuhcpgfkquy04wk52h6j")
	worker := address("g1w3jhxapcv7fgcqkmsvbdyj0vd5mpjh5gvbqg3p")
	pkgAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2000}})
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 2000}})
	id := PostQuest(cross(cur), "Reject path", "claim then reject", 24)

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(poster))
	RejectAndRefund(cross(cur), id)
	sum := GetQuest(id)
	if !strings.Contains(sum, "[refunded]") {
		t.Fatalf("expected refunded, got %s", sum)
	}
}
