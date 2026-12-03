package tavernboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

func resetStateForTest() {
	quests = nil
	hunters = nil
	guildTreasury = 0
	totalEscrowed = 0
	totalPaidUgnot = 0
}

func TestFullQuestLifecycle_EscrowEndorseAndPayout(cur realm, t *testing.T) {
	resetStateForTest()

	patron := address("g1patron00000000000000000000000000000001")
	hunter := address("g1hunter00000000000000000000000000000002")
	voter := address("g1voter000000000000000000000000000000003")

	pkgAddr := cur.Address()
	escrow := int64(2_000_000) // 2.00 GNOT
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: escrow}})

	// 1. Patron posts a 2 GNOT quest
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrow}})
	qid := PostQuest(
		cross(cur),
		"Build Gno MCP Inspector Tool",
		"AI & DevTools",
		"Implement ABCI vm/qrender JSON gateway for Claude/Cursor agents.",
		500,
	)
	if qid != 1 {
		t.Fatalf("expected quest ID 1, got %d", qid)
	}
	if totalEscrowed != escrow {
		t.Fatalf("expected totalEscrowed=%d, got %d", escrow, totalEscrowed)
	}

	// 2. Hunter submits verifiable GitHub proof
	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	pid := SubmitProof(
		cross(cur),
		qid,
		"https://github.com/yufulove/gnopulse-tavern-realm",
		"a1b2c3d4",
		"Shipped zero-gas ABCI JSON-RPC 2.0 MCP server + Vue 3 dApp.",
	)
	if pid != 1 {
		t.Fatalf("expected proof ID 1, got %d", pid)
	}

	// 3. Community builder endorses the proof
	testing.SetRealm(testing.NewUserRealm(voter))
	endCount := EndorseProof(cross(cur), qid, pid)
	if endCount != 1 {
		t.Fatalf("expected 1 endorsement, got %d", endCount)
	}

	// 4. Patron approves proof -> 99% (1,980,000 ugnot) sent to hunter, 1% (20,000 ugnot) guild fee
	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveQuest(cross(cur), qid, pid)

	rb := banker.NewReadonlyBanker()
	gotHunterBal := rb.GetCoin(hunter, "ugnot")
	if gotHunterBal != 1_980_000 {
		t.Fatalf("expected hunter balance 1980000 ugnot, got %d", gotHunterBal)
	}
	if guildTreasury != 20_000 {
		t.Fatalf("expected guildTreasury 20000 ugnot, got %d", guildTreasury)
	}

	// 5. Verify gnoweb Markdown, quest detail, hunter resume & JSON summary rendering
	homeMD := Render("")
	if !strings.Contains(homeMD, "Build Gno MCP Inspector Tool") || !strings.Contains(homeMD, "AWARDED") {
		t.Fatalf("home Render missing expected quest status:\n%s", homeMD)
	}
	questMD := Render("quest/1")
	if !strings.Contains(questMD, "a1b2c3d4") {
		t.Fatalf("quest/1 Render missing commit SHA:\n%s", questMD)
	}
	hunterMD := Render("hunter/" + hunter.String())
	if !strings.Contains(hunterMD, "Journeyman Builder") {
		t.Fatalf("hunter Render missing expected XP tier:\n%s", hunterMD)
	}
	jsonOut := Render("json/summary")
	if !strings.Contains(jsonOut, `"totalPaidUgnot":1980000`) {
		t.Fatalf("json/summary missing payout telemetry: %s", jsonOut)
	}
}

func TestSecurityGuards_PrematureReclaimAndPhantomOriginSend(cur realm, t *testing.T) {
	resetStateForTest()

	patron := address("g1patron00000000000000000000000000000009")
	escrow := int64(500_000)

	pkgAddr := cur.Address()
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: escrow}})

	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrow}})
	qid := PostQuest(cross(cur), "Audit Crossing Realm Guard", "Security", "Check IsUserCall", 25)

	// 1. Premature reclaim before deadline must abort across realm boundary
	rPremature := revive(func() {
		ReclaimExpiredQuest(cross(cur), qid)
	})
	if rPremature == nil {
		t.Fatalf("expected premature ReclaimExpiredQuest to abort")
	}

	// 2. Advance chain height past deadline -> valid reclaim when 0 submissions exist
	testing.SkipHeights(30)
	ReclaimExpiredQuest(cross(cur), qid)

	rb := banker.NewReadonlyBanker()
	if rb.GetCoin(patron, "ugnot") != escrow {
		t.Fatalf("expected full patron refund %d, got %d", escrow, rb.GetCoin(patron, "ugnot"))
	}

	// 3. Non-EOA intermediate realm call must abort on PostQuest (phantom-envelope defense)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/exploit"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrow}})
	rCodeAttack := revive(func() {
		PostQuest(cross(cur), "Phantom Attack", "Exploit", "Spoof OriginSend", 30)
	})
	if rCodeAttack == nil {
		t.Fatalf("expected intermediate code-realm call to PostQuest to abort")
	}
}

func TestAntiRug_PatronCannotReclaimWhenHunterSubmittedProof(cur realm, t *testing.T) {
	resetStateForTest()

	patron := address("g1patron00000000000000000000000000000011")
	hunter := address("g1hunter00000000000000000000000000000022")
	escrow := int64(1_000_000)

	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: escrow}})
	testing.SetRealm(testing.NewUserRealm(patron))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: escrow}})
	qid := PostQuest(cross(cur), "Indexer Subgraph", "Tools", "Index events", 20)

	testing.SetRealm(testing.NewUserRealm(hunter))
	testing.SetOriginSend(chain.Coins{})
	SubmitProof(cross(cur), qid, "https://github.com/example/indexer", "deadbeef", "Complete")

	testing.SkipHeights(35)
	testing.SetRealm(testing.NewUserRealm(patron))
	rRug := revive(func() {
		ReclaimExpiredQuest(cross(cur), qid)
	})
	if rRug == nil {
		t.Fatalf("expected patron rug-pull reclaim to abort when hunter proof exists")
	}
}
