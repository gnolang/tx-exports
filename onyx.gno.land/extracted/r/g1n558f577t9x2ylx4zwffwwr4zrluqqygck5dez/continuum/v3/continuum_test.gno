package continuum

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/laws"
	"gno.land/p/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/walras"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

type evilEmbeddedLaw struct {
	*laws.AvellanedaStoikov
}

func (e *evilEmbeddedLaw) Demand(price int64, ctx laws.MarketContext) int64 {
	return 1_000_000
}

func setupTestToken(cur realm) (*grc20.Token, *grc20.PrivateLedger) {
	return grc20.NewToken("Ember", "EMBR", 0, 0, cur)
}

func TestEndToEndWalrasianSubRealmVaultsAndCoW(cur realm, t *testing.T) {
	// Deployer / token issuer context (this realm in unit test).
	tok, ledger := setupTestToken(cur)

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	lp1 := testutils.TestAddress("lp1")
	lp2 := testutils.TestAddress("lp2")
	realmAddr := cur.Address()

	// Mint EMBR tokens to LPs and Bob (seller).
	if err := ledger.Mint(lp1, 2000); err != nil {
		t.Fatalf("mint lp1: %v", err)
	}
	if err := ledger.Mint(lp2, 2000); err != nil {
		t.Fatalf("mint lp2: %v", err)
	}
	if err := ledger.Mint(bob, 1000); err != nil {
		t.Fatalf("mint bob: %v", err)
	}

	// Create Market #1: EMBR / ugnot, 20 bps fee, p in [0.50, 5.00], init 2.00
	testing.SetRealm(testing.NewUserRealm(lp1))
	mktID := CreateMarket(cross(cur), "EMBR", tok, 20, 500_000, 5_000_000, 2_000_000)

	// LP1 creates Avellaneda-Stoikov vault centered at 2.00
	v1 := CreateAvellanedaVault(cross(cur), mktID, 2_000_000, 50, 400, 1000, 200, 500)
	_, subAddr1, _, _, _, _ := GetVaultSnapshot(v1)
	if subAddr1 == realmAddr || !subAddr1.IsValid() {
		t.Fatalf("expected isolated sub-realm address distinct from hub, got %s", subAddr1)
	}

	// Fund LP1 vault with 1000 EMBR + 3000 ugnot directly via sub-realm isolation.
	if err := ledger.Approve(lp1, subAddr1, 1000); err != nil {
		t.Fatalf("approve lp1: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(lp1))
	DepositVaultBase(cross(cur), v1, 1000)
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 3000}})
	DepositVaultQuote(cross(cur), v1)

	// Verify ugnot and EMBR physically reside at subAddr1!
	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(subAddr1, "ugnot"); got != 3000 {
		t.Fatalf("expected subAddr1 ugnot=3000, got %d", got)
	}
	if got := tok.BalanceOf(subAddr1); got != 1000 {
		t.Fatalf("expected subAddr1 EMBR=1000, got %d", got)
	}

	// LP2 creates ConcentratedBand vault [1.20 .. 3.00]
	testing.SetRealm(testing.NewUserRealm(lp2))
	v2 := CreateBandVault(cross(cur), mktID, 1_200_000, 3_000_000, 2000)
	_, subAddr2, _, _, _, _ := GetVaultSnapshot(v2)
	if subAddr2 == subAddr1 {
		t.Fatalf("vault sub-realm addresses must be distinct")
	}
	if err := ledger.Approve(lp2, subAddr2, 1000); err != nil {
		t.Fatalf("approve lp2: %v", err)
	}
	DepositVaultBase(cross(cur), v2, 1000)
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 3000}})
	DepositVaultQuote(cross(cur), v2)

	// Alice submits Buy Intent: 400 EMBR up to 2.50 (escrow 1000 ugnot)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	SubmitBuyIntent(cross(cur), mktID, 400, 2_500_000)

	// Bob submits Sell Intent: 400 EMBR down to 1.50
	if err := ledger.Approve(bob, realmAddr, 400); err != nil {
		t.Fatalf("approve bob: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitSellIntent(cross(cur), mktID, 400, 1_500_000)

	// Clear batch at uniform Walrasian p*!
	res := ClearBatch(cross(cur), mktID)
	if res.MatchedBase < 400 {
		t.Fatalf("expected at least 400 matched, got %d", res.MatchedBase)
	}
	if tok.BalanceOf(alice) != 400 {
		t.Fatalf("expected Alice received 400 EMBR, got %d", tok.BalanceOf(alice))
	}
	if ro.GetCoin(bob, "ugnot") <= 0 {
		t.Fatalf("expected Bob received ugnot proceeds, got %d", ro.GetCoin(bob, "ugnot"))
	}

	// Verify Base64 SVG renders cleanly across all routes.
	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("expected Base64 SVG in Render home")
	}
	mktPage := Render("market/1")
	if !strings.Contains(mktPage, subAddr1.String()) || !strings.Contains(mktPage, "data:image/svg+xml;base64,") {
		t.Fatalf("expected subAddr1 and SVG in market page")
	}
	vPage := Render("vault/1")
	if !strings.Contains(vPage, "Avellaneda-Stoikov") {
		t.Fatalf("expected vault law description in vault page")
	}
}

func TestClass3EmbeddingBypassRejectedInCreateVault(cur realm, t *testing.T) {
	legit, _ := laws.NewAvellanedaStoikov(2_000_000, 50, 400, 1000, 200, 500)
	evil := &evilEmbeddedLaw{AvellanedaStoikov: legit}

	panicked := false
	func() {
		defer func() {
			if recover() != nil {
				panicked = true
			}
		}()
		CreateVault(cur, 1, evil)
	}()
	if !panicked {
		t.Fatalf("SECURITY FAILURE: evil embedded law was accepted by CreateVault")
	}
}

func TestFlashClosureSuccessAndDefaultRevert(cur realm, t *testing.T) {
	_, subAddr1, _, _, qBefore, _ := GetVaultSnapshot(1)
	if qBefore < 1000 {
		t.Fatalf("expected vault 1 quote >= 1000, got %d", qBefore)
	}
	// Each Test* in gno test resets TestBanker coin balances; sync subAddr1's test bank balance.
	ro := banker.NewReadonlyBanker()
	if ro.GetCoin(subAddr1, "ugnot") < qBefore {
		testing.IssueCoins(subAddr1, chain.Coins{{Denom: "ugnot", Amount: qBefore}})
	}

	borrower := testutils.TestAddress("arb-bot")
	testing.SetRealm(testing.NewUserRealm(borrower))

	// 1. Successful flash loan: borrower receives 1000 ugnot, returns 1000 + 1 fee to subAddr1.
	testing.IssueCoins(borrower, chain.Coins{{Denom: "ugnot", Amount: 10}}) // profit buffer for fee
	gain := Flash(cross(cur), 1, 1000, func() {
		// Simulate MsgRun arbitrage returning principal + fee to vault's sub-realm address.
		testing.IssueCoins(subAddr1, chain.Coins{{Denom: "ugnot", Amount: 1001}})
	})
	if gain < 1 {
		t.Fatalf("expected positive flash fee gain, got %d", gain)
	}

	// 2. Defaulting flash loan MUST abort atomically with ErrFlashNotRepaid (§9 cross-realm abort).
	uassert.AbortsWithMessage(t, cur, ErrFlashNotRepaid.Error(), func() {
		Flash(cross(cur), 1, 500, func() {
			// Do nothing -> fail to repay!
		})
	})
}

func TestUnauthorizedWithdrawRejected(cur realm, t *testing.T) {
	attacker := testutils.TestAddress("attacker")
	testing.SetRealm(testing.NewUserRealm(attacker))

	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		WithdrawVault(cross(cur), 1, 1, 0, attacker)
	})
	_ = walras.PriceScale
}

func TestSVGXSSSymbolRejected(cur realm, t *testing.T) {
	tok, _ := setupTestToken(cur)
	uassert.AbortsWithMessage(t, cur, ErrInvalidParams.Error(), func() {
		CreateMarket(cross(cur), "<script>x</script>", tok, 20, 500_000, 5_000_000, 2_000_000)
	})
}
