package vaults

import (
	"chain"
	"chain/banker"
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
)

var (
	leaderAddr    = testutils.TestAddress("leader")
	follower1Addr = testutils.TestAddress("follower1")
	follower2Addr = testutils.TestAddress("follower2")
	attackerAddr  = testutils.TestAddress("attacker")
	botRealmAddr  = testutils.TestAddress("gridbot_realm")

	testTokensReady bool
	testWugnotTok   *grc20.Token
	testWugnotLedg  *grc20.PrivateLedger
	testGNSTok      *grc20.Token
	testGNSLedg     *grc20.PrivateLedger
	testBaseKey     string
	testQuoteKey    string
	testVenue       *mockVenue
)

func ensureTestEnv(cur realm, t *testing.T) {
	t.Helper()
	if !testTokensReady {
		testWugnotTok, testWugnotLedg = grc20.NewToken("wrapped GNOT", "wugnot", 0, 0, cur)
		testGNSTok, testGNSLedg = grc20.NewToken("Gnoswap", "GNS", 6, 1, cur)
		testBaseKey = grc20reg.Register(cross(cur), testWugnotTok, "")
		testQuoteKey = grc20reg.Register(cross(cur), testGNSTok, "")

		testVenue = &mockVenue{
			quotePerBaseE6: 4_000_000, // 1 wugnot == 4 GNS
			baseKey:        testBaseKey,
			quoteKey:       testQuoteKey,
			baseLedger:     testWugnotLedg,
			quoteLedger:    testGNSLedg,
		}
		admin = leaderAddr
		defaultBaseToken = testBaseKey
		defaultQuoteToken = testQuoteKey
		activeVenue = testVenue
		activeVenueAddr = realmAddr
		testTokensReady = true
	}

	// Reset venue dynamics for each test case.
	testVenue.quotePerBaseE6 = 4_000_000
	testVenue.swapSlippageBps = 0
	testVenue.skipMinOutCheck = false
	activeVenue = testVenue
	activeVenueAddr = realmAddr
}

// testApproveWugnot mimics wugnot.Approve(cur realm, spender, amount) on-chain:
// a crossing call into the token's home realm so CallerTeller debits/authorizes
// cur.Previous().Address().
func testApproveWugnot(cur realm, spender address, amount int64) {
	if err := testWugnotLedg.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

// testTransferWugnot mimics wugnot.Transfer(cur realm, to, amount) on-chain.
func testTransferWugnot(cur realm, to address, amount int64) {
	if err := testWugnotLedg.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

func assertPanics(t *testing.T, label string, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected abort/panic (%s), but succeeded", label, substr)
	}
	if substr != "" {
		msg := ""
		if s, ok := r.(string); ok {
			msg = s
		} else if err, ok := r.(error); ok {
			msg = err.Error()
		}
		if !strings.Contains(msg, substr) {
			t.Fatalf("%s: expected panic containing %q, got %v", label, substr, r)
		}
	}
}

func TestVaultFullLifecycleAndHWMFees(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	// Fund leader, follower1, and follower2 with test wugnot
	if err := testWugnotLedg.Mint(leaderAddr, 2_000_000); err != nil {
		t.Fatal(err)
	}
	if err := testWugnotLedg.Mint(follower1Addr, 2_000_000); err != nil {
		t.Fatal(err)
	}
	if err := testWugnotLedg.Mint(follower2Addr, 1_000_000); err != nil {
		t.Fatal(err)
	}

	// Leader approves & creates Vault #1:
	// maxTrade 40% (4000 bps), maxSlippage 2% (200 bps), maxDrawdown 20% (2000 bps),
	// perfFee 20% (2000 bps), minLeaderDeposit 500_000, initialDeposit 1_000_000
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	vaultID := CreateVault(cross(cur), "Alpha Momentum", 4_000, 200, 2_000, 2_000, 500_000, 1_000_000)
	if vaultID != 1 {
		t.Fatalf("expected vaultID=1, got %d", vaultID)
	}

	// Verify per-vault cur.Sub treasury address holds exact 1_000_000 wugnot
	treasury := GetVaultAddress(vaultID)
	if got := testWugnotTok.BalanceOf(treasury); got != 1_000_000 {
		t.Fatalf("expected treasury balance 1000000, got %d", got)
	}

	// Follower1 deposits 1_000_000 wugnot (vault TVL becomes 2_000_000)
	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	f1Shares := Deposit(cross(cur), vaultID, 1_000_000)
	if f1Shares != 1_000_000_000 {
		t.Fatalf("expected 1_000_000_000 shares for follower1, got %d", f1Shares)
	}

	// Leader swaps 800_000 wugnot (40% of 2M NAV = exact cap) -> GNS @ 4 GNS/wugnot = 3_200_000 GNS
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	gnsOut := ExecuteTrade(cross(cur), vaultID, true, 800_000)
	if gnsOut != 3_200_000 {
		t.Fatalf("expected 3_200_000 GNS out, got %d", gnsOut)
	}

	// GNS rallies 2x: 1 wugnot now buys only 2 GNS (3_200_000 GNS worth 1_600_000 wugnot)
	// Vault NAV rises from 2_000_000 -> 1_200_000 + 1_600_000 = 2_800_000 (+40% ROI)
	testVenue.quotePerBaseE6 = 2_000_000

	// Leader takes profit on half of GNS (1_600_000 GNS -> 800_000 wugnot)
	wugnotOut := ExecuteTrade(cross(cur), vaultID, false, 1_600_000)
	if wugnotOut != 800_000 {
		t.Fatalf("expected 800_000 wugnot out, got %d", wugnotOut)
	}

	// Follower1 withdraws half of their shares (500_000_000 shares, gross = 700_000 wugnot).
	// Entry NAV = 1.0x, Current NAV = 1.4x -> cost basis = 500_000, profit = 200_000.
	// At 20% HWM fee -> fee = 40_000 to leader, net = 660_000 to follower1.
	leaderBeforeFee := testWugnotTok.BalanceOf(leaderAddr)
	f1Before := testWugnotTok.BalanceOf(follower1Addr)

	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	netPaid := Withdraw(cross(cur), vaultID, 500_000_000)
	if netPaid < 659_990 || netPaid > 660_010 {
		t.Fatalf("expected ~660000 net payout, got %d", netPaid)
	}
	leaderFeeEarned := testWugnotTok.BalanceOf(leaderAddr) - leaderBeforeFee
	if leaderFeeEarned < 39_990 || leaderFeeEarned > 40_010 {
		t.Fatalf("expected ~40000 HWM fee to leader, got %d", leaderFeeEarned)
	}
	if got := testWugnotTok.BalanceOf(follower1Addr) - f1Before; got != netPaid {
		t.Fatalf("follower1 balance delta mismatch: got %d, netPaid %d", got, netPaid)
	}

	// Follower1 makes a second deposit of 700_000 at NAV 1.4x (weighted HWM = 1.2x).
	testApproveWugnot(cross(cur), realmAddr, 700_000)
	f1MoreShares := Deposit(cross(cur), vaultID, 700_000)
	if f1MoreShares <= 0 {
		t.Fatal("expected positive shares on second deposit")
	}

	// Follower2 deposits 1_000_000 at 1.4x and immediately withdraws: fee MUST be 0.
	testing.SetRealm(testing.NewUserRealm(follower2Addr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	f2Shares := Deposit(cross(cur), vaultID, 1_000_000)
	leaderBeforeF2 := testWugnotTok.BalanceOf(leaderAddr)
	f2Out := Withdraw(cross(cur), vaultID, f2Shares)
	if testWugnotTok.BalanceOf(leaderAddr) != leaderBeforeF2 {
		t.Fatalf("expected 0 perf fee when withdrawing with zero gain")
	}
	if f2Out < 999_990 || f2Out > 1_000_000 {
		t.Fatalf("expected follower2 round-trip ~1000000, got %d", f2Out)
	}
}

func TestAttackVector1ShareInflationBlocked(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(attackerAddr, 60_000_000); err != nil {
		t.Fatal(err)
	}
	if err := testWugnotLedg.Mint(follower1Addr, 1_000_000); err != nil {
		t.Fatal(err)
	}

	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	testApproveWugnot(cross(cur), realmAddr, 10_000)
	vID := CreateVault(cross(cur), "Inflation Target", 3_000, 100, 2_000, 1_000, 10_000, 10_000)
	treasury := GetVaultAddress(vID)

	// Direct donation to treasury bypassing Deposit
	testTransferWugnot(cross(cur), treasury, 50_000_000)

	// Victim deposits 1_000_000
	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	victimShares := Deposit(cross(cur), vID, 1_000_000)
	if victimShares <= 0 {
		t.Fatal("inflation attack robbed victim of shares")
	}
	victimOut := Withdraw(cross(cur), vID, victimShares)
	if victimOut < 990_000 {
		t.Fatalf("victim lost value to inflation rounding: deposited 1000000, withdrew %d", victimOut)
	}
}

func TestAttackVector2UnauthorizedOperatorAndPhase2BotHook(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(leaderAddr, 1_000_000); err != nil {
		t.Fatal(err)
	}
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	vID := CreateVault(cross(cur), "Operator Guard", 3_000, 100, 2_000, 1_000, 100_000, 1_000_000)

	// Attacker tries to execute trade -> must panic
	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	assertPanics(t, "non-operator ExecuteTrade", "unauthorized operator", func() {
		ExecuteTrade(cross(cur), vID, true, 100_000)
	})

	// Attacker tries to hijack operator -> must panic
	assertPanics(t, "non-leader SetOperator", "leader only", func() {
		SetOperator(cross(cur), vID, attackerAddr, venue.OperatorKindHuman, "")
	})

	// Phase 2 extensibility: Leader delegates trading to an approved Grid Bot realm
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	SetOperator(cross(cur), vID, botRealmAddr, venue.OperatorKindBot, "gno.land/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/grid_bot")

	// Old leader can no longer execute trades while delegated to the bot
	assertPanics(t, "old leader after delegation", "unauthorized operator", func() {
		ExecuteTrade(cross(cur), vID, true, 100_000)
	})

	// Approved Bot operator CAN execute trades within vault guardrails
	testing.SetRealm(testing.NewUserRealm(botRealmAddr))
	out := ExecuteTrade(cross(cur), vID, true, 100_000)
	if out != 400_000 {
		t.Fatalf("expected bot trade 400000 GNS out, got %d", out)
	}
}

func TestAttackVector3TradeCapAndSlippageBlocked(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(leaderAddr, 1_000_000); err != nil {
		t.Fatal(err)
	}
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	// maxTradeBps = 2000 (20% = 200_000), maxSlippageBps = 100 (1%)
	vID := CreateVault(cross(cur), "Risk Cap Vault", 2_000, 100, 2_000, 1_000, 100_000, 1_000_000)

	// Exceeding maxTradeBps (250_000 > 200_000) must panic
	assertPanics(t, "over maxTradeBps", "maxTradeBps", func() {
		ExecuteTrade(cross(cur), vID, true, 250_000)
	})

	// Slippage spike beyond 100 bps (300 bps adverse execution) must panic
	testVenue.swapSlippageBps = 300
	assertPanics(t, "venue slippage rejected", "slippage", func() {
		ExecuteTrade(cross(cur), vID, true, 100_000)
	})

	// Even if a faulty venue skips minOut enforcement, vaults' defense-in-depth panics
	testVenue.skipMinOutCheck = true
	assertPanics(t, "vault defense-in-depth slippage rejected", "slippage exceeded", func() {
		ExecuteTrade(cross(cur), vID, true, 100_000)
	})
}

func TestAttackVector4And5DrawdownGuardAndSafeWithdraw(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(leaderAddr, 1_000_000); err != nil {
		t.Fatal(err)
	}
	if err := testWugnotLedg.Mint(follower1Addr, 1_000_000); err != nil {
		t.Fatal(err)
	}

	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	// maxTrade 50%, maxDrawdown 20% (2000 bps)
	vID := CreateVault(cross(cur), "StopLoss Vault", 5_000, 100, 2_000, 1_500, 100_000, 1_000_000)

	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	f1Shares := Deposit(cross(cur), vID, 1_000_000)

	// Leader buys 1_000_000 wugnot -> 4_000_000 GNS (50% of 2M NAV)
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	ExecuteTrade(cross(cur), vID, true, 1_000_000)

	// Attack vector 4: Spoofed TriggerDrawdownGuard before any crash -> MUST panic!
	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	assertPanics(t, "spoofed TriggerDrawdownGuard", "below limit", func() {
		TriggerDrawdownGuard(cross(cur), vID)
	})

	// Simulate -50% GNS crash -> total NAV drops -25% (2500 bps >= 2000 bps limit)
	testVenue.quotePerBaseE6 = 8_000_000

	// Attack vector 5: Permissionless Keeper / user triggers stop-loss on-chain -> succeeds & unwinds
	TriggerDrawdownGuard(cross(cur), vID)

	v := mustGetVault(vID)
	if v.Status != StatusStoppedDrawdown {
		t.Fatalf("expected StatusStoppedDrawdown, got %s", v.Status)
	}
	if got := testGNSTok.BalanceOf(v.Treasury); got != 0 {
		t.Fatalf("expected GNS unwound to 0 on stop-loss, got %d", got)
	}

	// Leader cannot trade or unpause after drawdown stop
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	assertPanics(t, "trade after drawdown stop", "not active", func() {
		ExecuteTrade(cross(cur), vID, true, 100_000)
	})
	assertPanics(t, "unpause after drawdown stop", "cannot be resumed", func() {
		SetPaused(cross(cur), vID, false)
	})

	// Follower MUST still be able to withdraw safely in STOPPED_DRAWDOWN!
	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	out := Withdraw(cross(cur), vID, f1Shares)
	if out < 749_990 || out > 750_010 {
		t.Fatalf("expected ~750000 wugnot safe withdrawal after -25%% crash, got %d", out)
	}
}

func TestRenderMarkdownSVGAndJSONQueries(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(leaderAddr, 1_000_000); err != nil {
		t.Fatal(err)
	}
	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	vID := CreateVault(cross(cur), "Render Chart Vault", 3_000, 100, 2_000, 1_000, 100_000, 1_000_000)
	ExecuteTrade(cross(cur), vID, true, 200_000)

	home := Render("")
	if !strings.Contains(home, "Anthesis") || !strings.Contains(home, "Vault Leaderboard") {
		t.Fatalf("unexpected home Render output: %s", home)
	}

	detailPath := "vault/1"
	detail := Render(detailPath)
	const prefix = "data:image/svg+xml;base64,"
	idx := strings.Index(detail, prefix)
	if idx < 0 {
		t.Fatalf("expected inline base64 SVG data URI in Render(\"vault/1\"), got:\n%s", detail)
	}
	rest := detail[idx+len(prefix):]
	endIdx := strings.Index(rest, ")")
	if endIdx < 0 {
		t.Fatal("unterminated markdown image URI")
	}
	decoded, err := base64.StdEncoding.DecodeString(rest[:endIdx])
	if err != nil {
		t.Fatalf("invalid base64 SVG: %v", err)
	}
	svgStr := string(decoded)
	if !strings.Contains(svgStr, "<svg") || !strings.Contains(svgStr, "</svg>") {
		t.Fatalf("decoded image is not valid SVG: %s", svgStr)
	}

	rawSVG := RenderEquitySVG(1)
	if !strings.Contains(rawSVG, "<svg") || !strings.Contains(rawSVG, "<polyline") {
		t.Fatalf("unexpected RenderEquitySVG output: %s", rawSVG)
	}

	vaultsJSON := GetVaultsJSON()
	if !strings.HasPrefix(vaultsJSON, "[{") || !strings.Contains(vaultsJSON, `"name":"Render Chart Vault"`) {
		t.Fatalf("unexpected GetVaultsJSON: %s", vaultsJSON)
	}
	vaultJSON := GetVaultJSON(vID)
	if !strings.Contains(vaultJSON, `"navHistory":[`) {
		t.Fatalf("expected navHistory in GetVaultJSON: %s", vaultJSON)
	}
	tradesJSON := GetTradesJSON(vID)
	if !strings.HasPrefix(tradesJSON, "[{") {
		t.Fatalf("expected non-empty GetTradesJSON: %s", tradesJSON)
	}
	followerJSON := GetFollowerJSON(vID, leaderAddr)
	if !strings.Contains(followerJSON, `"shares":`) {
		t.Fatalf("unexpected GetFollowerJSON: %s", followerJSON)
	}
}

func TestDepositGNOTAndReserveConversion(cur realm, t *testing.T) {
	ensureTestEnv(cur, t)

	if err := testWugnotLedg.Mint(leaderAddr, 1_000_000); err != nil {
		t.Fatal(err)
	}
	if err := testWugnotLedg.Mint(follower2Addr, 500_000); err != nil {
		t.Fatal(err)
	}

	testing.SetRealm(testing.NewUserRealm(leaderAddr))
	testApproveWugnot(cross(cur), realmAddr, 1_000_000)
	vID := CreateVault(cross(cur), "Native GNOT Vault", 3_000, 100, 2_000, 1_000, 100_000, 1_000_000)

	if got := mustGetVault(vID).InitialNAVPerShare; got != vaultmath.InitialNAVPerShare {
		t.Fatalf("expected InitialNAVPerShare=%d, got %d", vaultmath.InitialNAVPerShare, got)
	}

	// Simulate native ugnot deposit from follower1 via DepositGNOT
	sendAmt := chain.Coins{{"ugnot", 500_000}}
	testing.IssueCoins(follower1Addr, sendAmt)
	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	testing.SetOriginSend(sendAmt)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(follower1Addr, realmAddr, sendAmt)

	shares := DepositGNOT(cross(cur), vID)
	if shares <= 0 {
		t.Fatalf("expected positive shares from DepositGNOT, got %d", shares)
	}
	testing.SetOriginSend(nil)

	// Verify native ugnot sits isolated inside v.Treasury (cur.Sub address)
	treasury := GetVaultAddress(vID)
	if got := banker.NewReadonlyBanker().GetCoin(treasury, "ugnot"); got != 500_000 {
		t.Fatalf("expected 500000 native ugnot in treasury, got %d", got)
	}

	// Follower2 converts 500_000 wugnot -> 500_000 native ugnot 1:1 via WrapReserveWithWugnot
	testing.SetRealm(testing.NewUserRealm(follower2Addr))
	testApproveWugnot(cross(cur), realmAddr, 500_000)
	f2NativeBefore := banker.NewReadonlyBanker().GetCoin(follower2Addr, "ugnot")
	WrapReserveWithWugnot(cross(cur), vID, 500_000)
	f2NativeAfter := banker.NewReadonlyBanker().GetCoin(follower2Addr, "ugnot")
	if f2NativeAfter-f2NativeBefore != 500_000 {
		t.Fatalf("expected +500000 native ugnot to converter, got %d", f2NativeAfter-f2NativeBefore)
	}
	if got := testWugnotTok.BalanceOf(treasury); got != 1_500_000 {
		t.Fatalf("expected 1500000 wugnot in treasury after conversion, got %d", got)
	}

	// Follower1 withdraws in full and receives 500_000 wugnot cleanly
	testing.SetRealm(testing.NewUserRealm(follower1Addr))
	out := Withdraw(cross(cur), vID, shares)
	if out < 499_990 || out > 500_000 {
		t.Fatalf("expected ~500000 wugnot withdrawal, got %d", out)
	}
}
