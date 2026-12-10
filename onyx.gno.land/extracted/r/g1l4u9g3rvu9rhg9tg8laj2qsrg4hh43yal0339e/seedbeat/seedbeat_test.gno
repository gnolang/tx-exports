package seedbeat

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

var (
	alice = address("g1alice0000000000000000000000000000000001")
	bob   = address("g1bob000000000000000000000000000000000002")
	carol = address("g1carol0000000000000000000000000000000003")
)

func resetRealm(creator address) {
	records = avl.NewTree()
	nextID = 0
	totalRemixes = 0
	totalTips = 0
	testing.SetHeight(100)
	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(nil)
	seedGenesis(creator)
}

func TestGenesisAndQueries(t *testing.T) {
	resetRealm(alice)

	if Count() != 3 {
		t.Fatalf("expected 3 genesis Patterns, got %d", Count())
	}
	jsonOne := GetPatternJSON(1)
	if !strings.Contains(jsonOne, `"title":"First Light"`) {
		t.Fatalf("unexpected GetPatternJSON(1): %s", jsonOne)
	}
	list := ListPatternsJSON(0, 10)
	if !strings.HasPrefix(list, "[") || !strings.HasSuffix(list, "]") {
		t.Fatalf("expected JSON array, got: %s", list)
	}
	stats := GetStatsJSON()
	if !strings.Contains(stats, `"totalPatterns":3`) {
		t.Fatalf("unexpected stats: %s", stats)
	}
}

func TestMintAndFoldWithRoyaltySplit(cur realm, t *testing.T) {
	resetRealm(alice)

	// Bob mints #4.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	idB := MintPatch(cross(cur), "Indigo Crane", 8, 3, 2, 1, 120, 4, -10, 0xAAAA, 0x1010, 4242)
	if idB != 4 {
		t.Fatalf("expected ID 4, got %d", idB)
	}

	// Carol folds #1 (alice) and #4 (bob) into #5, attaching 1001 ugnot tribute.
	realmAddr := chain.PackageAddress("gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat")
	foldCoins := chain.NewCoins(chain.NewCoin("ugnot", 1001))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.IssueCoins(realmAddr, foldCoins)
	testing.SetOriginSend(foldCoins)

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoin(alice, "ugnot")
	bobBefore := ro.GetCoin(bob, "ugnot")

	idChild := RemixPatterns(cross(cur), 1, idB, "Twilight Fold", 777)
	if idChild != 5 {
		t.Fatalf("expected child ID 5, got %d", idChild)
	}

	aliceAfter := ro.GetCoin(alice, "ugnot")
	bobAfter := ro.GetCoin(bob, "ugnot")
	if aliceAfter-aliceBefore != 501 || bobAfter-bobBefore != 500 {
		t.Fatalf("unexpected 50/50 split: alice +%d, bob +%d", aliceAfter-aliceBefore, bobAfter-bobBefore)
	}

	child := mustGetRecord(idChild)
	if child.Generation != 2 || child.ParentA != 1 || child.ParentB != idB {
		t.Fatalf("unexpected child lineage: %+v", child)
	}
}

func TestTipPatternSplitsRoyalties(cur realm, t *testing.T) {
	resetRealm(alice)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	idB := MintPatch(cross(cur), "Indigo Crane", 8, 3, 2, 1, 120, 4, -10, 0xAAAA, 0x1010, 4242)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	idChild := RemixPatterns(cross(cur), 1, idB, "Twilight Fold", 777)

	// Tipping the folded child (#5, created by carol) splits 70% carol, 15% alice, 15% bob.
	realmAddr := chain.PackageAddress("gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat")
	tipCoins := chain.NewCoins(chain.NewCoin("ugnot", 1000))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.IssueCoins(realmAddr, tipCoins)
	testing.SetOriginSend(tipCoins)

	ro := banker.NewReadonlyBanker()

	carolBefore := ro.GetCoin(carol, "ugnot")
	alicePreTip := ro.GetCoin(alice, "ugnot")
	bobPreTip := ro.GetCoin(bob, "ugnot")

	TipPattern(cross(cur), idChild)

	if ro.GetCoin(carol, "ugnot")-carolBefore != 700 {
		t.Fatalf("expected carol +700, got +%d", ro.GetCoin(carol, "ugnot")-carolBefore)
	}
	if ro.GetCoin(alice, "ugnot")-alicePreTip != 150 {
		t.Fatalf("expected alice +150, got +%d", ro.GetCoin(alice, "ugnot")-alicePreTip)
	}
	if ro.GetCoin(bob, "ugnot")-bobPreTip != 150 {
		t.Fatalf("expected bob +150, got +%d", ro.GetCoin(bob, "ugnot")-bobPreTip)
	}
}

func TestMintRandomAndRenderRoutes(cur realm, t *testing.T) {
	resetRealm(alice)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	id := MintRandom(cross(cur), "Paper Wind", 9001)
	if id != 4 {
		t.Fatalf("expected ID 4, got %d", id)
	}

	home := Render("")
	if !strings.Contains(home, "Seedbeat Studio") || !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing expected content")
	}
	detail := Render("k/4")
	if !strings.Contains(detail, "Paper Wind") || !strings.Contains(detail, "data:image/svg+xml;base64,") {
		t.Fatalf("detail render missing expected content")
	}
	board := Render("leaderboard")
	if !strings.Contains(board, "Hall of Folds") {
		t.Fatalf("leaderboard render missing heading")
	}
}
