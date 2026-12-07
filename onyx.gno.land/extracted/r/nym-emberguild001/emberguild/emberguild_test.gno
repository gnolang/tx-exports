package emberguild

import (
	"chain"
	"strings"
	"testing"
)

func TestFullEscrowLifecycleAndToast(cur realm, t *testing.T) {
	patron := address("g18qz2r9pf8e7glqtngv079eh4azkmeeulcyc9ge")
	hunter := address("g1xf4ld07yeasxy28cda8aupdfekuqeuqs3gxt69")
	realmAddr := chain.PackageAddress("gno.land/r/nym-emberguild001/emberguild")

	// 1. Enlist profiles
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginCaller(patron)
	EnlistProfile(cross(cur), "HearthMaster", "Protocol Patron", "Sponsoring core Gno tooling")

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	EnlistProfile(cross(cur), "IronSmith", "AI-MCP & Realms", "Full-stack Gno artisan")

	// 2. Patron posts a 5 GNOT escrowed quest
	reward := int64(5000000)
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginCaller(patron)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", reward)))
	qid := PostQuest(cross(cur), "Build Tavern Barkeep MCP Server", "AI-MCP",
		"Expose quest board and tx builders over stdio MCP", "Working JSON-RPC tools + tests")
	if qid != 1 {
		t.Fatalf("expected quest #1, got %d", qid)
	}

	// 3. Hunter claims and submits delivery
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginCaller(hunter)
	testing.SetOriginSend(chain.Coins{})
	ClaimQuest(cross(cur), qid, "Shipping Node/Go stdio MCP server with live ABCI qrender queries")
	SubmitDelivery(cross(cur), qid, "https://github.com/shrimpflakes/ember-guild", "All 5 MCP tools verified against Onyx")

	// 4. Patron approves settlement (5 stars -> 98% net to hunter, 2% to hearth)
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginCaller(patron)
	ApproveDelivery(cross(cur), qid, 5, "Clean ABCI integration and instant response")

	q := findQuest(qid)
	if q.Status != StatusPaid || totalSettled != 4900000 || hearthTreasury != 100000 {
		t.Fatalf("unexpected settlement state: status=%s settled=%d fee=%d", q.Status, totalSettled, hearthTreasury)
	}

	// 5. Patron sends a 0.5 GNOT tavern toast tip
	tip := int64(500000)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", tip)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", tip)))
	ToastRound(cross(cur), hunter, "Raise a mug to IronSmith!")

	home := Render("")
	jsonAPI := Render("api/state")
	if !strings.Contains(home, "Build Tavern Barkeep MCP Server") || !strings.Contains(jsonAPI, `"status":"PAID"`) {
		t.Fatalf("render output missing expected quest data")
	}
}
