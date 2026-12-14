package gnomine

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/v2/minesmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func buildHashChain(label string) []string {
	ch := make([]string, minesmath.GridSize+1)
	ch[minesmath.GridSize] = minesmath.SHA256Hex(label)
	for i := minesmath.GridSize; i > 0; i-- {
		ch[i-1] = minesmath.SHA256Hex(ch[i])
	}
	return ch
}

func resetRealmState(oracle address) {
	houseOracle = oracle
	nextGameID = 1
	nextCommitID = 1
	usedCommitID = 1
	vaultUgnot = 0
	totalLPShares = 0
	totalVolume = 0
	totalGames = 0
	commitQueue = avl.NewTree()
	gamesByID = avl.NewTree()
	activeGame = avl.NewTree()
	lpShares = avl.NewTree()
	profiles = avl.NewTree()
}

func TestVRFCommitRevealCashOutAndRender(cur realm, t *testing.T) {
	oracleAddr := testutils.TestAddress("oracle1")
	lpAddr := testutils.TestAddress("lpprovider1")
	playerAddr := testutils.TestAddress("player1")
	refAddr := testutils.TestAddress("referrer1")
	resetRealmState(oracleAddr)

	pkgAddr := chain.PackageAddress("gno.land/r/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/v2/gnomine")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100_500_000}})

	// 1. House VRF Oracle pre-commits 2 hash-chain roots on-chain
	ch1 := buildHashChain("round-1-secret-entropy")
	ch2 := buildHashChain("round-2-secret-entropy")
	testing.SetRealm(testing.NewUserRealm(oracleAddr))
	added := RegisterCommits(cross(cur), ch1[0]+","+ch2[0])
	if added != 2 || CommitQueueSize() != 2 {
		t.Fatalf("expected 2 queued commits, got added=%d size=%d", added, CommitQueueSize())
	}

	// 2. LP seeds 100 GNOT into Community LP Vault
	testing.SetRealm(testing.NewUserRealm(lpAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000_000}})
	shares := LPDeposit(cross(cur))
	if shares != 100_000_000 {
		t.Fatalf("expected 100_000_000 LP shares, got %d", shares)
	}

	// 3. Player starts a 3-mine round with 0.5 GNOT + referral
	testing.SetRealm(testing.NewUserRealm(playerAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500_000}})
	gameID := StartGame(cross(cur), 3, "player-seed-99", refAddr.String())
	if gameID != 1 || CommitQueueSize() != 1 {
		t.Fatalf("expected gameID=1 and 1 commit left, got id=%d left=%d", gameID, CommitQueueSize())
	}

	// Find a tile index that evaluates SAFE for step 1 using ch1[1]
	safeTile := -1
	for i := 0; i < minesmath.GridSize; i++ {
		if !minesmath.EvalStepIsMine(ch1[1], "player-seed-99", gameID, i, 25, 3) {
			safeTile = i
			break
		}
	}
	if safeTile < 0 {
		t.Fatalf("failed to find safe tile for test vector")
	}

	// 4. Player requests tile reveal -> AWAITING_VRF
	testing.SetOriginSend(nil)
	status := RequestReveal(cross(cur), gameID, safeTile)
	if status != "AWAITING_VRF" {
		t.Fatalf("expected AWAITING_VRF, got %s", status)
	}

	// 5. Oracle fulfills reveal with cryptographic preimage ch1[1] (sha256(ch1[1]) == ch1[0])
	testing.SetRealm(testing.NewUserRealm(oracleAddr))
	res := FulfillReveal(cross(cur), gameID, ch1[1])
	if res != "SAFE" {
		t.Fatalf("expected SAFE on verified preimage, got %s", res)
	}

	// 6. Player cashes out and receives real ugnot payout from Vault
	testing.SetRealm(testing.NewUserRealm(playerAddr))
	payout := CashOut(cross(cur), gameID)
	if payout <= 500_000 {
		t.Fatalf("expected profitable payout > 500_000, got %d", payout)
	}
	roBanker := banker.NewReadonlyBanker()
	if gotBal := roBanker.GetCoins(playerAddr).AmountOf("ugnot"); gotBal != payout {
		t.Fatalf("expected player balance %d, got %d", payout, gotBal)
	}

	// 7. Verify gnoweb Render includes VRF commit root, verified preimage & SVG
	home := Render("")
	if !strings.Contains(home, "Commit-Reveal VRF") || !strings.Contains(home, "CASHED_OUT") {
		t.Fatalf("unexpected home render: %s", home)
	}
	proof := Render("game/" + strconv.FormatUint(gameID, 10))
	if !strings.Contains(proof, ch1[0]) || !strings.Contains(proof, ch1[1]) || !strings.Contains(proof, "<svg") {
		t.Fatalf("expected commit root, preimage, and SVG in proof render: %s", proof)
	}
}

func TestVRFTimeoutEscapeHatchAndBustLPProfit(cur realm, t *testing.T) {
	oracleAddr := testutils.TestAddress("oracle2")
	lpAddr := testutils.TestAddress("lpprovider2")
	playerAddr := testutils.TestAddress("player2")
	resetRealmState(oracleAddr)

	pkgAddr := chain.PackageAddress("gno.land/r/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/v2/gnomine")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 12_000_000}})

	ch1 := buildHashChain("timeout-round-secret")
	ch2 := buildHashChain("bust-round-secret")
	testing.SetRealm(testing.NewUserRealm(oracleAddr))
	RegisterCommits(cross(cur), ch1[0]+","+ch2[0])

	// LP deposits 10 GNOT
	testing.SetRealm(testing.NewUserRealm(lpAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_000}})
	shares := LPDeposit(cross(cur))

	// Round 1: Player requests reveal, oracle stays offline for 25 blocks -> trustless ClaimTimeoutRefund!
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(playerAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	g1 := StartGame(cross(cur), 5, "timeout-seed", "")
	testing.SetOriginSend(nil)
	RequestReveal(cross(cur), g1, 4)

	testing.SetHeight(100 + TimeoutBlocks)
	refund := ClaimTimeoutRefund(cross(cur), g1)
	if refund != 1_000_000 {
		t.Fatalf("expected full 1_000_000 ugnot timeout refund, got %d", refund)
	}

	// Round 2: Player bets 1 GNOT on 24 mines -> hits mine -> LP withdraws 11 GNOT (10 + 1 profit!)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	g2 := StartGame(cross(cur), 24, "kaboom-seed", "")
	testing.SetOriginSend(nil)
	mineTile := -1
	for i := 0; i < minesmath.GridSize; i++ {
		if minesmath.EvalStepIsMine(ch2[1], "kaboom-seed", g2, i, 25, 24) {
			mineTile = i
			break
		}
	}
	RequestReveal(cross(cur), g2, mineTile)
	testing.SetRealm(testing.NewUserRealm(oracleAddr))
	if res := FulfillReveal(cross(cur), g2, ch2[1]); res != "BUSTED" {
		t.Fatalf("expected BUSTED, got %s", res)
	}

	testing.SetRealm(testing.NewUserRealm(lpAddr))
	withdrawn := LPWithdraw(cross(cur), shares)
	if withdrawn != 11_000_000 {
		t.Fatalf("expected LP to withdraw 11_000_000 ugnot (with profit), got %d", withdrawn)
	}
}
