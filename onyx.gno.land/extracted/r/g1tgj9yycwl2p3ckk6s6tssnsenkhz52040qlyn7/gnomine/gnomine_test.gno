package gnomine

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/minesmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetRealmState() {
	nextGameID = 1
	vaultUgnot = 0
	totalLPShares = 0
	totalVolume = 0
	totalGames = 0
	gamesByID = avl.NewTree()
	activeGame = avl.NewTree()
	lpShares = avl.NewTree()
	profiles = avl.NewTree()
}

func TestLPDepositPlayCashOutAndRender(cur realm, t *testing.T) {
	defer resetRealmState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/gnomine")
	lpAddr := testutils.TestAddress("lpprovider1")
	playerAddr := testutils.TestAddress("player1")
	refAddr := testutils.TestAddress("referrer1")

	// Fund realm balance to simulate coins sent via -send during tx execution
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 100_500_000}})

	// 1. Seed Community LP Vault with 100 GNOT
	testing.SetRealm(testing.NewUserRealm(lpAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000_000}})
	shares := LPDeposit(cross(cur))
	if shares != 100_000_000 {
		t.Fatalf("expected 100_000_000 shares, got %d", shares)
	}
	if vaultUgnot != 100_000_000 {
		t.Fatalf("expected vaultUgnot=100_000_000, got %d", vaultUgnot)
	}

	// 2. Start a 3-mine round with 0.5 GNOT + referral
	testing.SetRealm(testing.NewUserRealm(playerAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500_000}})
	gameID := StartGame(cross(cur), 3, "test-seed-42", refAddr.String())
	if gameID != 1 {
		t.Fatalf("expected gameID=1, got %d", gameID)
	}

	// Verify referrer earned bonus points
	refProf := getOrCreateProfile(refAddr)
	if refProf.ReferralCount != 1 || refProf.GnoPoints != 250 {
		t.Fatalf("expected referrer count=1 points=250, got count=%d points=%d", refProf.ReferralCount, refProf.GnoPoints)
	}

	// 3. Reveal 2 guaranteed safe tiles
	v := gamesByID.Get(padID(gameID))
	if v == nil {
		t.Fatalf("game not stored")
	}
	g := v.(*GameRound)
	revealed := 0
	for i := 0; i < minesmath.GridSize && revealed < 2; i++ {
		if !minesmath.IsMine(g.MineMask, i) {
			res := RevealTile(cross(cur), gameID, i)
			if res != "SAFE" {
				t.Fatalf("expected SAFE reveal on tile %d, got %s", i, res)
			}
			revealed++
		}
	}

	// 4. Cash out and verify real ugnot transfer to player
	testing.SetOriginSend(nil)
	payout := CashOut(cross(cur), gameID)
	if payout <= 500_000 {
		t.Fatalf("expected profitable payout > 500_000 ugnot for 2 gems on 3 mines, got %d", payout)
	}
	roBanker := banker.NewReadonlyBanker()
	playerBal := roBanker.GetCoins(playerAddr).AmountOf("ugnot")
	if playerBal != payout {
		t.Fatalf("expected player bank balance %d, got %d", payout, playerBal)
	}

	// 5. Verify live gnoweb home & SVG round proof render cleanly
	home := Render("")
	if !strings.Contains(home, "GnoMine") || !strings.Contains(home, "CASHED_OUT") {
		t.Fatalf("unexpected home Render output: %s", home)
	}
	proof := Render("game/" + strconv.FormatUint(gameID, 10))
	if !strings.Contains(proof, "<svg") || !strings.Contains(proof, "GnoMine Round #1") {
		t.Fatalf("expected inline SVG in Render output, got: %s", proof)
	}
}

func TestBustIncreasesLPShareValueAndWithdraw(cur realm, t *testing.T) {
	defer resetRealmState()

	pkgAddr := chain.PackageAddress("gno.land/r/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/gnomine")
	lpAddr := testutils.TestAddress("lpprovider2")
	playerAddr := testutils.TestAddress("player2")

	// Fund realm with LP deposit (10 GNOT) + player bet (1 GNOT)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 11_000_000}})

	// LP deposits 10 GNOT
	testing.SetRealm(testing.NewUserRealm(lpAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_000}})
	shares := LPDeposit(cross(cur))

	// Player bets 1 GNOT on 5 mines and hits a mine tile
	testing.SetRealm(testing.NewUserRealm(playerAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	gameID := StartGame(cross(cur), 5, "kaboom-seed", "")

	g := gamesByID.Get(padID(gameID)).(*GameRound)
	mineTile := -1
	for i := 0; i < minesmath.GridSize; i++ {
		if minesmath.IsMine(g.MineMask, i) {
			mineTile = i
			break
		}
	}
	res := RevealTile(cross(cur), gameID, mineTile)
	if res != "BUSTED" {
		t.Fatalf("expected BUSTED on mine tile %d, got %s", mineTile, res)
	}
	if vaultUgnot != 11_000_000 {
		t.Fatalf("expected vault to keep busted wager (11_000_000), got %d", vaultUgnot)
	}

	// LP withdraws all shares and receives original 10 GNOT + 1 GNOT house profit = 11 GNOT!
	testing.SetRealm(testing.NewUserRealm(lpAddr))
	testing.SetOriginSend(nil)
	withdrawn := LPWithdraw(cross(cur), shares)
	if withdrawn != 11_000_000 {
		t.Fatalf("expected LP to withdraw 11_000_000 ugnot (with profit), got %d", withdrawn)
	}
	roBanker := banker.NewReadonlyBanker()
	lpBal := roBanker.GetCoins(lpAddr).AmountOf("ugnot")
	if lpBal != 11_000_000 {
		t.Fatalf("expected LP bank balance 11_000_000, got %d", lpBal)
	}
}
