package continuum

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-continuum418/laws"
	"gno.land/p/nym-continuum418/walras"
)

var testTokenSeq seqid.ID

type evilEmbeddedLaw struct {
	*laws.AvellanedaStoikov
}

func (e *evilEmbeddedLaw) Demand(price int64, ctx laws.MarketContext) int64 {
	return 1_000_000
}

func setupTestToken(cur realm) (*grc20.Token, *grc20.PrivateLedger) {
	id := testTokenSeq.Next()
	return grc20.NewToken("Ember", "EMBR"+id.String(), 6, id, cur)
}

func setupNamedToken(cur realm, name, sym string) (*grc20.Token, *grc20.PrivateLedger) {
	return grc20.NewToken(name, sym, 6, testTokenSeq.Next(), cur)
}

func TestEndToEndWalrasianSubRealmVaultsAndCoW(cur realm, t *testing.T) {
	tok, ledger := setupNamedToken(cur, "Continuum Ember", "EMBR")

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
	if !strings.Contains(home, "data:image/svg+xml;base64,") || !strings.Contains(home, "/r/nym-continuum418/continuum:agent") {
		t.Fatalf("expected Base64 SVG and :agent link in Render home")
	}
	agentFeed := Render("agent")
	if len(agentFeed) == 0 || len(agentFeed) >= 1800 || strings.Contains(agentFeed, "data:image/svg+xml;base64,") {
		t.Fatalf("expected compact :agent feed < 1800 bytes without SVG, got len=%d", len(agentFeed))
	}
	mktPage := Render("market/1")
	if !strings.Contains(mktPage, subAddr1.String()) || !strings.Contains(mktPage, "/r/nym-continuum418/continuum:vault/1") {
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

func TestPriorityEvictionDefeatsQueueStuffingDoS(cur realm, t *testing.T) {
	tok, ledger := setupTestToken(cur)
	spammer := testutils.TestAddress("queue-spammer")
	honestBuyer := testutils.TestAddress("honest-buyer")
	honestSeller := testutils.TestAddress("honest-seller")
	realmAddr := cur.Address()
	ro := banker.NewReadonlyBanker()

	if err := ledger.Mint(honestSeller, 5_000); err != nil {
		t.Fatalf("mint honestSeller: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(spammer))
	mktID := CreateMarket(cross(cur), "EVICT", tok, 10, 1_000_000, 5_000_000, 2_000_000)

	// 1. Spammer stuffs all 64 queue slots with minimum-cost dust Buy intents (100 base @ 1.00 = 100 ugnot each).
	spamIDs := make([]uint64, MaxPendingIntents)
	for i := 0; i < MaxPendingIntents; i++ {
		testing.SetRealm(testing.NewUserRealm(spammer))
		testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 100}})
		spamIDs[i] = SubmitBuyIntent(cross(cur), mktID, 100, 1_000_000)
	}
	firstSpamID := spamIDs[0]

	qDenom, isGRC20, pendingCnt, evictedCnt := GetMarketQuoteInfo(mktID)
	if qDenom != "ugnot" || isGRC20 || pendingCnt != MaxPendingIntents || evictedCnt != 0 {
		t.Fatalf("unexpected initial quote info: denom=%s grc20=%v pending=%d evicted=%d", qDenom, isGRC20, pendingCnt, evictedCnt)
	}

	// 2. Uncompetitive Buy intent at the same worst price (1.00 <= 1.00) must be rejected with ErrIntentCapReached.
	uncompBuyer := testutils.TestAddress("uncomp-buyer")
	testing.SetRealm(testing.NewUserRealm(uncompBuyer))
	uassert.AbortsWithMessage(t, cur, ErrIntentCapReached.Error(), func() {
		testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 100}})
		SubmitBuyIntent(cross(cur), mktID, 100, 1_000_000)
	})

	// 3. Same-side price-priority eviction: honestBuyer bids 2.40 (> 1.00), evicting firstSpamID and refunding 100% (100 ugnot) to spammer!
	// Note: testing.IssueCoins inside revive() above left 100 ugnot in mock banker, so issue +380 -> 480 total unassigned.
	spamBalBefore := ro.GetCoin(spammer, "ugnot")
	testing.SetRealm(testing.NewUserRealm(honestBuyer))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 380}})
	honestBuyID := SubmitBuyIntent(cross(cur), mktID, 200, 2_400_000)
	if honestBuyID == 0 {
		t.Fatalf("expected valid honestBuyID")
	}
	if _, _, _, _, _, _, exists := GetIntentSnapshot(mktID, firstSpamID); exists {
		t.Fatalf("expected lowest-ID worst buy intent #%d to be evicted", firstSpamID)
	}
	if got := ro.GetCoin(spammer, "ugnot") - spamBalBefore; got != 100 {
		t.Fatalf("expected 100 ugnot refunded to evicted spammer, got %d", got)
	}

	// 4. Cross-side >32 anti-starvation parity rule: Buy side still holds 64 (> 32) slots while Sell has 0.
	// honestSeller submits a Sell intent (even at 4.80 ask) -> unconditionally evicts next worst Buy intent!
	if err := ledger.Approve(honestSeller, realmAddr, 100); err != nil {
		t.Fatalf("approve honestSeller: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(honestSeller))
	sellID := SubmitSellIntent(cross(cur), mktID, 100, 4_800_000)
	if sellID == 0 {
		t.Fatalf("expected valid sellID under anti-starvation parity rule")
	}
	if got := ro.GetCoin(spammer, "ugnot") - spamBalBefore; got != 200 {
		t.Fatalf("expected cumulative 200 ugnot refunded after 2 evictions, got %d", got)
	}
	_, _, pendingAfter, evictedAfter := GetMarketQuoteInfo(mktID)
	if pendingAfter != MaxPendingIntents || evictedAfter != 2 {
		t.Fatalf("expected pending=64 evicted=2, got pending=%d evicted=%d", pendingAfter, evictedAfter)
	}

	// 5. Symmetric Sell-side stuffing test: 64 high-ask Sell intents (10 base @ 5.00) defeated by both better Sell and cross-side Buy!
	sellSpammer := testutils.TestAddress("sell-spammer")
	if err := ledger.Mint(sellSpammer, 1_000); err != nil {
		t.Fatalf("mint sellSpammer: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(sellSpammer))
	mktSellID := CreateMarket(cross(cur), "EVICTS", tok, 10, 1_000_000, 5_000_000, 2_000_000)
	if err := ledger.Approve(sellSpammer, realmAddr, 640); err != nil {
		t.Fatalf("approve sellSpammer: %v", err)
	}
	for i := 0; i < MaxPendingIntents; i++ {
		SubmitSellIntent(cross(cur), mktSellID, 10, 5_000_000)
	}
	sellSpamBefore := tok.BalanceOf(sellSpammer)

	// Uncompetitive Sell at 5.00 (>= 5.00) must panic with ErrIntentCapReached.
	if err := ledger.Approve(honestSeller, realmAddr, 20); err != nil {
		t.Fatalf("approve honestSeller2: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(honestSeller))
	uassert.AbortsWithMessage(t, cur, ErrIntentCapReached.Error(), func() {
		SubmitSellIntent(cross(cur), mktSellID, 20, 5_000_000)
	})

	// Competitive Sell at 2.10 (< 5.00) evicts worst Sell and refunds 10 base to sellSpammer.
	SubmitSellIntent(cross(cur), mktSellID, 20, 2_100_000)
	if tok.BalanceOf(sellSpammer)-sellSpamBefore != 10 {
		t.Fatalf("expected 10 base refunded to sellSpammer, got %d", tok.BalanceOf(sellSpammer)-sellSpamBefore)
	}

	// Cross-side Buy (since sellCount == 64 > 32) unconditionally evicts another worst Sell and refunds 10 base.
	testing.SetRealm(testing.NewUserRealm(honestBuyer))
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 120}})
	mktSellBuyID := SubmitBuyIntent(cross(cur), mktSellID, 100, 1_200_000)
	if tok.BalanceOf(sellSpammer)-sellSpamBefore != 20 {
		t.Fatalf("expected 20 total base refunded to sellSpammer, got %d", tok.BalanceOf(sellSpammer)-sellSpamBefore)
	}

	// Drain ugnot buy escrows back to 0 so subsequent tests start with zero ugnot escrow accounting across mock banker resets.
	testing.SetRealm(testing.NewUserRealm(spammer))
	for i := 2; i < MaxPendingIntents; i++ {
		CancelIntent(cross(cur), mktID, spamIDs[i])
	}
	testing.SetRealm(testing.NewUserRealm(honestBuyer))
	CancelIntent(cross(cur), mktID, honestBuyID)
	CancelIntent(cross(cur), mktSellID, mktSellBuyID)
}

func TestPureGRC20QuoteMarketEndToEndZeroDust(cur realm, t *testing.T) {
	baseTok, baseLedger := setupNamedToken(cur, "Continuum Ember", "EMBRG")
	quoteTok, quoteLedger := setupNamedToken(cur, "Continuum Synthetic USD", "gnUSDC")

	lp := testutils.TestAddress("grc20-lp")
	alice := testutils.TestAddress("grc20-alice")
	bob := testutils.TestAddress("grc20-bob")
	realmAddr := cur.Address()

	if err := baseLedger.Mint(lp, 10_000); err != nil {
		t.Fatalf("mint lp base: %v", err)
	}
	if err := quoteLedger.Mint(lp, 30_000); err != nil {
		t.Fatalf("mint lp quote: %v", err)
	}
	if err := quoteLedger.Mint(alice, 5_000); err != nil {
		t.Fatalf("mint alice quote: %v", err)
	}
	if err := baseLedger.Mint(bob, 2_000); err != nil {
		t.Fatalf("mint bob base: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(lp))

	// Reject baseToken == quoteToken.
	uassert.AbortsWithMessage(t, cur, ErrInvalidParams.Error(), func() {
		CreateGRC20Market(cross(cur), "SELF", baseTok, baseTok, 20, 500_000, 5_000_000, 2_000_000)
	})

	mktID := CreateGRC20Market(cross(cur), "EMBRG", baseTok, quoteTok, 25, 500_000, 5_000_000, 2_000_000)
	qDenom, isGRC20, _, _ := GetMarketQuoteInfo(mktID)
	if qDenom != "gnUSDC" || !isGRC20 {
		t.Fatalf("expected gnUSDC GRC20 quote market, got denom=%s isGRC20=%v", qDenom, isGRC20)
	}

	v1 := CreateAvellanedaVault(cross(cur), mktID, 2_000_000, 50, 400, 2_000, 300, 1_000)
	v2 := CreateBandVault(cross(cur), mktID, 1_200_000, 3_200_000, 4_000)
	_, sub1, _, _, _, _ := GetVaultSnapshot(v1)
	_, sub2, _, _, _, _ := GetVaultSnapshot(v2)

	// Native DepositVaultQuote and SubmitBuyIntent must reject GRC20 quote markets.
	uassert.AbortsWithMessage(t, cur, ErrGRC20QuoteMarket.Error(), func() {
		DepositVaultQuote(cross(cur), v1)
	})
	uassert.AbortsWithMessage(t, cur, ErrGRC20QuoteMarket.Error(), func() {
		SubmitBuyIntent(cross(cur), mktID, 100, 2_000_000)
	})

	// Seed vaults with EMBRG + gnUSDC.
	_ = baseLedger.Approve(lp, sub1, 2_000)
	_ = quoteLedger.Approve(lp, sub1, 6_000)
	DepositVaultBase(cross(cur), v1, 2_000)
	DepositVaultQuoteGRC20(cross(cur), v1, 6_000)

	_ = baseLedger.Approve(lp, sub2, 2_000)
	_ = quoteLedger.Approve(lp, sub2, 6_000)
	DepositVaultBase(cross(cur), v2, 2_000)
	DepositVaultQuoteGRC20(cross(cur), v2, 6_000)

	// Flash must reject GRC20 quote markets cleanly.
	uassert.AbortsWithMessage(t, cur, "continuum: flash requires native ugnot market", func() {
		Flash(cross(cur), v1, 500, func() {})
	})

	// Alice submits a temporary GRC20 buy intent and cancels it -> full gnUSDC refund.
	_ = quoteLedger.Approve(alice, realmAddr, 2_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	tmpID := SubmitBuyIntentGRC20(cross(cur), mktID, 200, 2_000_000)
	CancelIntent(cross(cur), mktID, tmpID)
	if quoteTok.BalanceOf(alice) != 5_000 {
		t.Fatalf("expected full gnUSDC refund after CancelIntent, got %d", quoteTok.BalanceOf(alice))
	}

	// Alice buys 500 base up to 2.50 (escrows 1,250 gnUSDC); Bob sells 500 base down to 1.50.
	_ = quoteLedger.Approve(alice, realmAddr, 1_250)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitBuyIntentGRC20(cross(cur), mktID, 500, 2_500_000)

	_ = baseLedger.Approve(bob, realmAddr, 500)
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitSellIntent(cross(cur), mktID, 500, 1_500_000)

	res := ClearBatch(cross(cur), mktID)
	if res.MatchedBase < 500 {
		t.Fatalf("expected >= 500 matched base on GRC20/GRC20 market, got %d", res.MatchedBase)
	}
	if baseTok.BalanceOf(alice) != 500 {
		t.Fatalf("expected Alice received 500 base, got %d", baseTok.BalanceOf(alice))
	}
	// Price cleared near 2.00 (< 2.50 limit), so Alice must have > 3,750 gnUSDC remaining (price improvement refunded!).
	if quoteTok.BalanceOf(alice) <= 3_750 {
		t.Fatalf("expected Alice price-improvement gnUSDC refund, got %d", quoteTok.BalanceOf(alice))
	}
	if quoteTok.BalanceOf(bob) <= 0 {
		t.Fatalf("expected Bob received gnUSDC proceeds, got %d", quoteTok.BalanceOf(bob))
	}

	// Verify SyncVault reconciles direct GRC20 quote transfers to sub1.
	_ = quoteLedger.Mint(sub1, 333)
	_, addedQ := SyncVault(cross(cur), v1)
	if addedQ != 333 {
		t.Fatalf("expected SyncVault +333 gnUSDC on GRC20 vault, got %d", addedQ)
	}

	// Sweep GRC20 protocol fees via WithdrawMarketQuoteFees and verify 0 base dust and 0 quote dust at hub!
	admin := AdminAddress()
	testing.SetRealm(testing.NewUserRealm(admin))
	sweptQuoteFee := WithdrawMarketQuoteFees(cross(cur), mktID, admin)
	if sweptQuoteFee != res.ProtocolFee {
		t.Fatalf("expected WithdrawMarketQuoteFees=%d, got %d", res.ProtocolFee, sweptQuoteFee)
	}
	if baseTok.BalanceOf(realmAddr) != 0 {
		t.Fatalf("expected 0 base dust at Continuum hub, got %d", baseTok.BalanceOf(realmAddr))
	}
	if quoteTok.BalanceOf(realmAddr) != 0 {
		t.Fatalf("expected 0 gnUSDC quote dust at Continuum hub, got %d", quoteTok.BalanceOf(realmAddr))
	}

	mktRender := Render("market/" + strconv.FormatUint(mktID, 10))
	if !strings.Contains(mktRender, "gnUSDC") {
		t.Fatalf("expected gnUSDC unit in market render")
	}
	agentOut := Render("agent")
	if len(agentOut) >= 1800 {
		t.Fatalf("expected :agent feed < 1800 bytes, got %d", len(agentOut))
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
