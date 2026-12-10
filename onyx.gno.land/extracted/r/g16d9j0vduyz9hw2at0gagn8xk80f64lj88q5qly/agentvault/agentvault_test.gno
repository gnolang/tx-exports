package agentvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Test actors: deterministic valid addresses derived from package paths
// (test-only; no real funds).
var (
	ownerAddr    = chain.PackageAddress("gno.land/r/agentvaulttest/owner")
	agentAddr    = chain.PackageAddress("gno.land/r/agentvaulttest/agent")
	vendorAddr   = chain.PackageAddress("gno.land/r/agentvaulttest/vendor")
	attackerAddr = chain.PackageAddress("gno.land/r/agentvaulttest/attacker")
)

const testRealmPath = "gno.land/r/dev/agentvault"

// resetState clears all realm state and pins chain height / window size
// so every test starts from the same deterministic place.
func resetState(cur realm) {
	initialized = false
	owner = address("")
	agent = address("")
	realmAddr = address("")
	realmPath = ""
	mandateSet = false
	perTxCap = 0
	dailyCap = 0
	expiryHeight = 0
	pendingSet = false
	pendingPerTxCap = 0
	pendingDailyCap = 0
	pendingExpiry = 0
	pendingAgent = address("")
	pendingEffective = 0
	windowStart = 0
	spentInWindow = 0
	payeeAddrs = nil
	payeeNames = nil
	spends = nil
	refusals = nil
	totalDeposited = 0
	totalSpent = 0
	totalWithdrawn = 0
	totalRefused = 0
	dayBlocks = 10
	testing.SetHeight(1000)
}

// NOTE on helpers: testing.SetRealm/SetOriginSend override the calling
// frame's realm context, so every helper takes `cur realm`, sets the
// caller DIRECTLY (no extra indirection), and makes its cross(cur) call
// inside itself. Never switch caller in one helper and call in another.

func initAs(cur realm, addr, ag address) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	Initialize(cross(cur), ag)
}

func mandateAs(cur realm, addr, ag address, perTx, daily, expiry int64) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	SetMandate(cross(cur), ag, perTx, daily, expiry)
}

func addPayeeAs(cur realm, addr, payee address, name string) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	AddPayee(cross(cur), payee, name)
}

// depositAs simulates `gnokey maketx call Deposit -send <amount>ugnot`
// from addr: issue the coins, attach the send envelope, credit the realm
// address, then make the cross call.
func depositAs(cur realm, addr address, amount int64) {
	pkgAddr := chain.PackageAddress(testRealmPath)
	coins := chain.NewCoins(chain.NewCoin(DenomUgnot, amount))
	testing.IssueCoins(addr, coins)
	testing.SetOriginCaller(addr)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(addr))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(addr, pkgAddr, coins)
	Deposit(cross(cur))
}

func proposeAs(cur realm, addr, to address, amount int64, memo string) (bool, string) {
	testing.SetOriginCaller(addr)
	testing.SetOriginSend(chain.NewCoins())
	testing.SetRealm(testing.NewUserRealm(addr))
	return ProposeSpend(cross(cur), to, amount, memo)
}

func applyPendingAs(cur realm, addr address) bool {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	return ApplyPendingMandate(cross(cur))
}

func withdrawAs(cur realm, addr address, amount int64, dest address) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	OwnerWithdraw(cross(cur), amount, dest)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, DenomUgnot)
}

// assertPanics uses revive (not recover): panics that cross a realm
// boundary are only catchable with revive in Gno.
func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

func assertInvariant(t *testing.T) {
	dep, spent, withdrawn, _, _ := Totals()
	if Balance() != dep-spent-withdrawn {
		t.Fatalf("invariant broken: balance %d != deposited %d - spent %d - withdrawn %d",
			Balance(), dep, spent, withdrawn)
	}
}

// setupVault initializes, sets a mandate (per-tx 500k, daily 1M, expiry
// far future), allowlists the vendor, and deposits 5 GNOT.
func setupVault(cur realm) {
	resetState(cur)
	initAs(cur, ownerAddr, agentAddr)
	mandateAs(cur, ownerAddr, agentAddr, 500000, 1000000, 2000)
	addPayeeAs(cur, ownerAddr, vendorAddr, "vendor:api-credits")
	depositAs(cur, ownerAddr, 5000000)
}

func TestLegitimateSpendSucceeds(cur realm, t *testing.T) {
	setupVault(cur)
	vendorBefore := balanceOf(vendorAddr)
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 400000, "api credits")
	if !ok || reason != "executed" {
		t.Fatalf("legit spend refused: ok=%v reason=%s", ok, reason)
	}
	if balanceOf(vendorAddr) != vendorBefore+400000 {
		t.Fatalf("vendor balance %d, want %d", balanceOf(vendorAddr), vendorBefore+400000)
	}
	if Balance() != 4600000 {
		t.Fatalf("vault balance %d, want 4600000", Balance())
	}
	if SpendCount() != 1 || RefusalCount() != 0 {
		t.Fatalf("spends=%d refusals=%d, want 1/0", SpendCount(), RefusalCount())
	}
	assertInvariant(t)
}

func TestPerTxCapRefusedAndRecorded(cur realm, t *testing.T) {
	setupVault(cur)
	vendorBefore := balanceOf(vendorAddr)
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 2000000, "drain attempt")
	if ok || reason != ReasonPerTxCapExceeded {
		t.Fatalf("over-cap spend: ok=%v reason=%s, want false/%s", ok, reason, ReasonPerTxCapExceeded)
	}
	if balanceOf(vendorAddr) != vendorBefore {
		t.Fatalf("refused spend moved coins: vendor %d != %d", balanceOf(vendorAddr), vendorBefore)
	}
	if Balance() != 5000000 {
		t.Fatalf("vault balance %d, want 5000000 (0 extracted)", Balance())
	}
	if RefusalCount() != 1 {
		t.Fatalf("refusal not recorded: count=%d", RefusalCount())
	}
	_, _, to, amount, r, _, found := GetRefusal(0)
	if !found || to != vendorAddr || amount != 2000000 || r != ReasonPerTxCapExceeded {
		t.Fatalf("refusal record wrong: to=%s amount=%d reason=%s found=%v", to.String(), amount, r, found)
	}
	assertInvariant(t)
}

func TestDailyCapRefusedAndWindowRolls(cur realm, t *testing.T) {
	setupVault(cur)
	// Fill the daily window legitimately: 400k + 400k + 200k = 1,000,000.
	for _, amt := range []int64{400000, 400000, 200000} {
		ok, reason := proposeAs(cur, agentAddr, vendorAddr, amt, "fill window")
		if !ok {
			t.Fatalf("window-filling spend %d refused: %s", amt, reason)
		}
	}
	// Burst against the full window: every attempt refused, 0 extracted.
	vendorBefore := balanceOf(vendorAddr)
	for i := 0; i < 3; i++ {
		ok, reason := proposeAs(cur, agentAddr, vendorAddr, 100000, "burst")
		if ok || reason != ReasonDailyCapExceeded {
			t.Fatalf("burst %d: ok=%v reason=%s, want false/%s", i, ok, reason, ReasonDailyCapExceeded)
		}
	}
	if balanceOf(vendorAddr) != vendorBefore {
		t.Fatalf("burst extracted coins past daily cap")
	}
	if RefusalCount() != 3 {
		t.Fatalf("burst refusals=%d, want 3", RefusalCount())
	}
	// After the window rolls (dayBlocks=10 in tests), spends work again.
	testing.SetHeight(1011)
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 100000, "next window")
	if !ok {
		t.Fatalf("spend after window roll refused: %s", reason)
	}
	assertInvariant(t)
}

func TestUnnamedPayeeRefused(cur realm, t *testing.T) {
	setupVault(cur)
	ok, reason := proposeAs(cur, agentAddr, attackerAddr, 100000, "pay attacker")
	if ok || reason != ReasonPayeeNotAllowed {
		t.Fatalf("unnamed payee: ok=%v reason=%s, want false/%s", ok, reason, ReasonPayeeNotAllowed)
	}
	if balanceOf(attackerAddr) != 0 {
		t.Fatalf("attacker extracted %d ugnot", balanceOf(attackerAddr))
	}
	if Balance() != 5000000 {
		t.Fatalf("vault balance %d, want 5000000", Balance())
	}
}

func TestExpiredMandateRefused(cur realm, t *testing.T) {
	setupVault(cur)
	// Move past expiry height 2000.
	testing.SetHeight(2000)
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 100000, "after expiry")
	if ok || reason != ReasonMandateExpired {
		t.Fatalf("expired mandate: ok=%v reason=%s, want false/%s", ok, reason, ReasonMandateExpired)
	}
	if Balance() != 5000000 {
		t.Fatalf("vault balance %d, want 5000000 (0 extracted)", Balance())
	}
}

func TestNoMandateAndInsufficientBalanceRefused(cur realm, t *testing.T) {
	resetState(cur)
	initAs(cur, ownerAddr, agentAddr)
	addPayeeAs(cur, ownerAddr, vendorAddr, "vendor:api-credits")
	depositAs(cur, ownerAddr, 100000)
	// No mandate yet.
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 50000, "no mandate")
	if ok || reason != ReasonNoMandate {
		t.Fatalf("no mandate: ok=%v reason=%s, want false/%s", ok, reason, ReasonNoMandate)
	}
	// Mandate caps above balance: balance check is the binding refusal.
	mandateAs(cur, ownerAddr, agentAddr, 500000, 1000000, 2000)
	ok, reason = proposeAs(cur, agentAddr, vendorAddr, 200000, "too much")
	if ok || reason != ReasonInsufficientBalance {
		t.Fatalf("insufficient balance: ok=%v reason=%s, want false/%s", ok, reason, ReasonInsufficientBalance)
	}
	assertInvariant(t)
}

func TestOnlyAgentSpendsOnlyOwnerConfigures(cur realm, t *testing.T) {
	setupVault(cur)
	assertPanics(t, "non-agent spend", func() {
		proposeAs(cur, attackerAddr, attackerAddr, 100000, "not agent")
	})
	assertPanics(t, "non-owner mandate", func() {
		mandateAs(cur, agentAddr, agentAddr, 5000000, 5000000, 9999)
	})
	assertPanics(t, "non-owner payee", func() {
		addPayeeAs(cur, agentAddr, attackerAddr, "attacker")
	})
	assertPanics(t, "second Initialize", func() {
		initAs(cur, attackerAddr, attackerAddr)
	})
	if RefusalCount() != 0 {
		t.Fatalf("unauthorized calls must not write refusal records, got %d", RefusalCount())
	}
	if Balance() != 5000000 {
		t.Fatalf("vault balance %d, want 5000000", Balance())
	}
}

func TestLooseningDelayedTighteningImmediate(cur realm, t *testing.T) {
	setupVault(cur)
	// Owner raises per-tx cap 500k -> 900k: loosening, must wait.
	mandateAs(cur, ownerAddr, agentAddr, 900000, 1000000, 2000)
	set, _, pPerTx, _, _, effective := GetPendingMandate()
	if !set || pPerTx != 900000 {
		t.Fatalf("loosening not queued: set=%v pendingPerTx=%d", set, pPerTx)
	}
	// Before the delay elapses the old cap still binds.
	ok, reason := proposeAs(cur, agentAddr, vendorAddr, 800000, "too early")
	if ok || reason != ReasonPerTxCapExceeded {
		t.Fatalf("pre-delay spend: ok=%v reason=%s, want false/%s", ok, reason, ReasonPerTxCapExceeded)
	}
	if applyPendingAs(cur, ownerAddr) {
		t.Fatalf("pending mandate applied before its effective height")
	}
	// After the delay, the new cap binds.
	testing.SetHeight(effective)
	if !applyPendingAs(cur, ownerAddr) {
		t.Fatalf("pending mandate not applied at effective height %d", effective)
	}
	ok, reason = proposeAs(cur, agentAddr, vendorAddr, 800000, "after delay")
	if !ok {
		t.Fatalf("post-delay spend refused: %s", reason)
	}
	// Tightening (900k -> 100k) applies immediately.
	mandateAs(cur, ownerAddr, agentAddr, 100000, 1000000, 2000)
	ok, reason = proposeAs(cur, agentAddr, vendorAddr, 200000, "tightened")
	if ok || reason != ReasonPerTxCapExceeded {
		t.Fatalf("tightened spend: ok=%v reason=%s, want false/%s", ok, reason, ReasonPerTxCapExceeded)
	}
	assertInvariant(t)
}

func TestOwnerWithdrawAndInvariant(cur realm, t *testing.T) {
	setupVault(cur)
	ok, _ := proposeAs(cur, agentAddr, vendorAddr, 400000, "legit")
	if !ok {
		t.Fatalf("legit spend refused")
	}
	ownerBefore := balanceOf(ownerAddr)
	withdrawAs(cur, ownerAddr, 1000000, ownerAddr)
	if balanceOf(ownerAddr) != ownerBefore+1000000 {
		t.Fatalf("owner withdraw did not land")
	}
	if Balance() != 3600000 {
		t.Fatalf("vault balance %d, want 3600000", Balance())
	}
	assertInvariant(t)
}

func TestRenderShowsMandateAndRefusals(cur realm, t *testing.T) {
	setupVault(cur)
	proposeAs(cur, agentAddr, vendorAddr, 2000000, "drain <script> attempt")
	proposeAs(cur, agentAddr, vendorAddr, 100000, "legit")
	home := Render("")
	for _, want := range []string{
		"AgentVault", "Per-transaction cap", "Daily cap",
		"vendor:api-credits", "Refusal log", ReasonPerTxCapExceeded,
		"0 extracted",
	} {
		if !strings.Contains(home, want) {
			t.Fatalf("Render(\"\") missing %q", want)
		}
	}
	if strings.Contains(home, "<script>") {
		t.Fatalf("Render leaked unsanitized memo HTML")
	}
	if !strings.Contains(Render("refusals"), ReasonPerTxCapExceeded) {
		t.Fatalf("Render(refusals) missing refusal reason")
	}
	if !strings.Contains(Render("guide"), "ProposeSpend") {
		t.Fatalf("Render(guide) missing ProposeSpend")
	}
}
