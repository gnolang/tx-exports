package continuum

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-continuum001/laws"
	"gno.land/p/nym-continuum001/walras"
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
	tok, ledger := setupTestToken(cur)

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	lp1 := testutils.TestAddress("lp1")
	lp2 := testutils.TestAddress("lp2")
	realmAddr := cur.Address()

	if err := ledger.Mint(lp1, 2000); err != nil {
		t.Fatalf("mint lp1: %v", err)
	}
	if err := ledger.Mint(lp2, 2000); err != nil {
		t.Fatalf("mint lp2: %v", err)
	}
	if err := ledger.Mint(bob, 1000); err != nil {
		t.Fatalf("mint bob: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(lp1))
	mktID := CreateMarket(cross(cur), "EMBR", tok, 20, 500_000, 5_000_000, 2_000_000)

	v1 := CreateAvellanedaVault(cross(cur), mktID, 2_000_000, 50, 400, 1000, 200, 500)
	_, subAddr1, _, _, _, _ := GetVaultSnapshot(v1)
	if subAddr1 == realmAddr || !subAddr1.IsValid() {
		t.Fatalf("expected isolated sub-realm address distinct from hub, got %s", subAddr1)
	}

	if err := ledger.Approve(lp1, subAddr1, 1000); err != nil {
		t.Fatalf("approve lp1: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(lp1))
	DepositVaultBase(cross(cur), v1, 1000)
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 3000}})
	DepositVaultQuote(cross(cur), v1)

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(subAddr1, "ugnot"); got != 3000 {
		t.Fatalf("expected subAddr1 ugnot=3000, got %d", got)
	}
	if got := tok.BalanceOf(subAddr1); got != 1000 {
		t.Fatalf("expected subAddr1 EMBR=1000, got %d", got)
	}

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

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	SubmitBuyIntent(cross(cur), mktID, 400, 2_500_000)

	if err := ledger.Approve(bob, realmAddr, 400); err != nil {
		t.Fatalf("approve bob: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitSellIntent(cross(cur), mktID, 400, 1_500_000)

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

	// Verify Base64 SVG, full gnoweb links, and compact :agent feed (< 1800 bytes, no Base64 SVG).
	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") || !strings.Contains(home, "/r/nym-continuum001/continuum:agent") {
		t.Fatalf("expected Base64 SVG and :agent link in Render home")
	}
	agentFeed := Render("agent")
	if len(agentFeed) == 0 || len(agentFeed) >= 1800 || strings.Contains(agentFeed, "data:image/svg+xml;base64,") {
		t.Fatalf("expected compact :agent feed < 1800 bytes without SVG, got len=%d", len(agentFeed))
	}
	mktPage := Render("market/1")
	if !strings.Contains(mktPage, subAddr1.String()) || !strings.Contains(mktPage, "/r/nym-continuum001/continuum:vault/1") {
		t.Fatalf("expected subAddr1 and full vault hyperlink in market page")
	}
	vPage := Render("vault/1")
	if !strings.Contains(vPage, "Avellaneda-Stoikov") {
		t.Fatalf("expected vault law description in vault page")
	}

	// Verify adminAddr can sweep accumulated protocol fees with 0 residual fee debt.
	admin := AdminAddress()
	testing.SetRealm(testing.NewUserRealm(admin))
	swept := WithdrawProtocolFees(cross(cur), admin)
	if swept != res.ProtocolFee {
		t.Fatalf("expected WithdrawProtocolFees=%d, got %d", res.ProtocolFee, swept)
	}
}

func TestSyncVaultAndCloseEmptyVault(cur realm, t *testing.T) {
	tok, ledger := setupTestToken(cur)
	owner := testutils.TestAddress("sync-owner")
	testing.SetRealm(testing.NewUserRealm(owner))

	mktID := CreateMarket(cross(cur), "SYNC", tok, 10, 500_000, 5_000_000, 2_000_000)
	vid := CreateBandVault(cross(cur), mktID, 1_000_000, 3_000_000, 500)
	_, subAddr, _, _, _, _ := GetVaultSnapshot(vid)

	// Simulate direct token and coin transfers sent straight to subAddr without Deposit* calls.
	if err := ledger.Mint(subAddr, 250); err != nil {
		t.Fatalf("mint direct to subAddr: %v", err)
	}
	testing.IssueCoins(subAddr, chain.Coins{{Denom: "ugnot", Amount: 750}})

	addBase, addQuote := SyncVault(cross(cur), vid)
	if addBase != 250 || addQuote != 750 {
		t.Fatalf("expected SyncVault +(250, 750), got +(%d, %d)", addBase, addQuote)
	}
	_, _, _, bBal, qBal, _ := GetVaultSnapshot(vid)
	if bBal != 250 || qBal != 750 {
		t.Fatalf("expected synced vault balances (250, 750), got (%d, %d)", bBal, qBal)
	}

	// Withdraw everything and close empty vault to reclaim market slot.
	WithdrawVault(cross(cur), vid, 250, 750, owner)
	CloseEmptyVault(cross(cur), vid)
	_, _, _, _, _, _, vaultCount, _ := GetMarketSnapshot(mktID)
	if vaultCount != 0 {
		t.Fatalf("expected 0 active vaults in market after CloseEmptyVault, got %d", vaultCount)
	}
}

func TestCancelIntentAndPartialFillRetention(cur realm, t *testing.T) {
	tok, ledger := setupTestToken(cur)
	alice := testutils.TestAddress("partial-alice")
	bob := testutils.TestAddress("partial-bob")
	realmAddr := cur.Address()

	if err := ledger.Mint(bob, 1_000); err != nil {
		t.Fatalf("mint bob: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	mktID := CreateMarket(cross(cur), "PART", tok, 0, 1_000_000, 3_000_000, 2_000_000)

	// 1. Dust griefing (< MinIntentQuote=100 or < MinIntentBase=10) must be rejected.
	uassert.AbortsWithMessage(t, cur, ErrInvalidAmount.Error(), func() {
		testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 20}})
		SubmitBuyIntent(cross(cur), mktID, 10, 2_000_000)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrInvalidAmount.Error(), func() {
		SubmitSellIntent(cross(cur), mktID, 5, 2_000_000)
	})

	// 2. Submit buy intent for 500 base @ 2.00 (escrow 20 + 980 = 1000 ugnot) and cancel it cleanly.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 980}})
	cancelID := SubmitBuyIntent(cross(cur), mktID, 500, 2_000_000)
	CancelIntent(cross(cur), mktID, cancelID)
	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(alice, "ugnot"); got != 1000 {
		t.Fatalf("expected CancelIntent to refund 1000 ugnot to Alice, got %d", got)
	}

	// 3. Partial fill retention: Alice bids 500 base @ 2.00 (1000 ugnot), Bob sells only 200 base @ 2.00.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	buyID := SubmitBuyIntent(cross(cur), mktID, 500, 2_000_000)

	if err := ledger.Approve(bob, realmAddr, 200); err != nil {
		t.Fatalf("approve bob: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitSellIntent(cross(cur), mktID, 200, 2_000_000)

	res := ClearBatch(cross(cur), mktID)
	if res.MatchedBase != 200 {
		t.Fatalf("expected partial fill of 200 base, got %d", res.MatchedBase)
	}
	// Verify Alice's unfilled remainder (300 base, 600 ugnot escrow) remains queued in PendingIntents!
	_, _, remBase, _, remQuote, _, exists := GetIntentSnapshot(mktID, buyID)
	if !exists || remBase != 300 || remQuote != 600 {
		t.Fatalf("expected partial remainder (300 base, 600 ugnot) retained, got exists=%v base=%d quote=%d", exists, remBase, remQuote)
	}

	// Alice can still cancel the retained remainder and recover all 600 remaining ugnot!
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelIntent(cross(cur), mktID, buyID)
	if got := ro.GetCoin(alice, "ugnot"); got != 1600 {
		t.Fatalf("expected Alice total refunded ugnot=1600, got %d", got)
	}
}

func TestConfigureSessionPolicyKeyIsolation(cur realm, t *testing.T) {
	alice := testutils.TestAddress("sess-alice")
	eve := testutils.TestAddress("sess-eve")
	sharedSessionKey := testutils.TestAddress("agent-key-1")

	// Eve attempts to squat/frontrun sharedSessionKey with a 0-spend policy before Alice configures hers.
	testing.SetRealm(testing.NewUserRealm(eve))
	ConfigureSessionPolicy(cross(cur), sharedSessionKey, 0, 50, []address{eve})

	// Alice configures her own policy on the same sessionKey -> MUST succeed without colliding with Eve!
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfigureSessionPolicy(cross(cur), sharedSessionKey, 5_000, 100, nil)

	aliceMax, aliceWin, _, aliceOk := GetSessionPolicySnapshot(alice, sharedSessionKey)
	eveMax, _, _, eveOk := GetSessionPolicySnapshot(eve, sharedSessionKey)
	if !aliceOk || aliceMax != 5_000 || aliceWin != 100 {
		t.Fatalf("expected Alice policy isolated at (5000, 100), got (%d, %d, %v)", aliceMax, aliceWin, aliceOk)
	}
	if !eveOk || eveMax != 0 {
		t.Fatalf("expected Eve policy untouched at 0, got (%d, %v)", eveMax, eveOk)
	}

	// Eve revoking her policy must NEVER delete Alice's policy.
	testing.SetRealm(testing.NewUserRealm(eve))
	RevokeSessionPolicy(cross(cur), sharedSessionKey)
	if _, _, _, stillOk := GetSessionPolicySnapshot(alice, sharedSessionKey); !stillOk {
		t.Fatalf("Eve's RevokeSessionPolicy deleted Alice's policy!")
	}
}

func TestClass3EmbeddingBypassRejectedInCreateVault(cur realm, t *testing.T) {
	legit, _ := laws.NewAvellanedaStoikov(2_000_000, 50, 400, 1000, 200, 500)
	evil := &evilEmbeddedLaw{AvellanedaStoikov: legit}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("attacker-c3")))
	uassert.AbortsWithMessage(t, cur, laws.ErrNonCanonicalLaw.Error(), func() {
		CreateVault(cross(cur), 1, evil)
	})
}

func TestFlashClosureSuccessAndDefaultRevert(cur realm, t *testing.T) {
	_, subAddr1, _, _, qBefore, _ := GetVaultSnapshot(1)
	if qBefore < 1000 {
		t.Fatalf("expected vault 1 quote >= 1000, got %d", qBefore)
	}
	ro := banker.NewReadonlyBanker()
	if ro.GetCoin(subAddr1, "ugnot") < qBefore {
		testing.IssueCoins(subAddr1, chain.Coins{{Denom: "ugnot", Amount: qBefore}})
	}

	borrower := testutils.TestAddress("arb-bot")
	testing.SetRealm(testing.NewUserRealm(borrower))

	testing.IssueCoins(borrower, chain.Coins{{Denom: "ugnot", Amount: 10}})
	gain := Flash(cross(cur), 1, 1000, func() {
		testing.IssueCoins(subAddr1, chain.Coins{{Denom: "ugnot", Amount: 1001}})
	})
	if gain < 1 {
		t.Fatalf("expected positive flash fee gain, got %d", gain)
	}

	uassert.AbortsWithMessage(t, cur, ErrFlashNotRepaid.Error(), func() {
		Flash(cross(cur), 1, 500, func() {
			// Do nothing -> fail to repay!
		})
	})
}

func TestUnauthorizedWithdrawAndAdminFeeGuard(cur realm, t *testing.T) {
	attacker := testutils.TestAddress("attacker")
	testing.SetRealm(testing.NewUserRealm(attacker))

	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		WithdrawVault(cross(cur), 1, 1, 0, attacker)
	})
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		WithdrawProtocolFees(cross(cur), attacker)
	})
	_ = walras.PriceScale
}

func TestSVGXSSSymbolRejected(cur realm, t *testing.T) {
	tok, _ := setupTestToken(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("xss-tester")))
	uassert.AbortsWithMessage(t, cur, ErrInvalidParams.Error(), func() {
		CreateMarket(cross(cur), "<script>x</script>", tok, 20, 500_000, 5_000_000, 2_000_000)
	})
}
