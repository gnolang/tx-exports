package bouncervault

import (
	"chain"
	"chain/banker"
	"fmt"
	"strings"
	"testing"

	bouncer "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncer"
)

const gnot = int64(1000000)

func resetVaultState() {
	availableBalances = make(map[address]int64)
	lockedBalances = make(map[address]int64)
	pending = make(map[string]*pendingTransfer)
	pendingOrder = nil
	history = nil
	statDeposits = 0
	statDepositedUgnot = 0
	statExecuted = 0
	statExecutedUgnot = 0
	statBlocked = 0
	statCancelled = 0
}

func assertContains(t *testing.T, value, substr string) {
	t.Helper()
	if !strings.Contains(value, substr) {
		t.Fatalf("expected %q to contain %q", value, substr)
	}
}

func expectAbort(t *testing.T, substr string, fn func()) {
	t.Helper()
	result := revive(fn)
	if result == nil {
		t.Fatalf("expected abort containing %q", substr)
	}
	message := fmt.Sprintf("%v", result)
	if !strings.Contains(message, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, message)
	}
}

func coinBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func fundVault(amount int64) {
	testing.IssueCoins(chain.PackageAddress(vaultPath), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func TestDepositCreditsLedgerAndRejectsBadDenom(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-deposit-owner")
	fundVault(1000 * gnot)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600 * gnot}})
	deposit := Deposit(cross(cur))
	assertContains(t, deposit, "\"availableUgnot\":600000000")

	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 10}})
	expectAbort(t, "deposit requires a positive ugnot amount", func() {
		Deposit(cross(cur))
	})
	testing.SetOriginSend(chain.Coins{})
	expectAbort(t, "deposit requires a positive ugnot amount", func() {
		Deposit(cross(cur))
	})
	if availableBalances[owner] != 600*gnot {
		t.Fatalf("expected ledger balance to stay at 600 GNOT")
	}
}

func TestAllowedTransferExecutesAndBlockedTransferMovesNothing(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-allow-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-allow-bob")
	carol := chain.PackageAddress("gno.land/r/test/vault-allow-carol")
	fundVault(1000 * gnot)
	bobBefore := coinBalance(bob)
	carolBefore := coinBalance(carol)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "Vault guard", "50 GNOT max", "", transferAction, 50*gnot, 0, 0, 0, "", carol.String(), vaultPath, 0, 0, "")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})

	allowed := RequestTransfer(cross(cur), "allow-1", bob, 10*gnot)
	assertContains(t, allowed, "\"decision\":\"ALLOW\"")
	if coinBalance(bob) != bobBefore+10*gnot {
		t.Fatalf("expected recipient to receive 10 GNOT")
	}
	if availableBalances[owner] != 590*gnot {
		t.Fatalf("expected available balance 590 GNOT, got %d", availableBalances[owner])
	}

	tooLarge := RequestTransfer(cross(cur), "block-1", bob, 500*gnot)
	assertContains(t, tooLarge, "\"decision\":\"BLOCK\"")
	assertContains(t, tooLarge, "amount exceeds maximum transfer amount")
	if coinBalance(bob) != bobBefore+10*gnot {
		t.Fatalf("blocked transfer moved coins")
	}

	blocklisted := RequestTransfer(cross(cur), "block-2", carol, 10*gnot)
	assertContains(t, blocklisted, "\"decision\":\"BLOCK\"")
	assertContains(t, blocklisted, "recipient is blocklisted")
	if coinBalance(carol) != carolBefore {
		t.Fatalf("blocklisted transfer moved coins")
	}
	if availableBalances[owner] != 590*gnot {
		t.Fatalf("blocked transfers changed ledger balance")
	}
}

func TestEmergencyPauseBlocksVaultTransfer(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-pause-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-pause-bob")
	fundVault(1000 * gnot)
	bobBefore := coinBalance(bob)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "Vault guard", "", "", transferAction, 50*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})

	bouncer.SetEmergencyPause(cross(cur), true)
	blocked := RequestTransfer(cross(cur), "pause-1", bob, 10*gnot)
	assertContains(t, blocked, "\"decision\":\"BLOCK\"")
	assertContains(t, blocked, "emergency pause is active")
	if coinBalance(bob) != bobBefore {
		t.Fatalf("paused transfer moved coins")
	}

	bouncer.SetEmergencyPause(cross(cur), false)
	allowed := RequestTransfer(cross(cur), "pause-2", bob, 10*gnot)
	assertContains(t, allowed, "\"decision\":\"ALLOW\"")
	if coinBalance(bob) != bobBefore+10*gnot {
		t.Fatalf("expected transfer after pause release")
	}
}

func TestApprovalFlowLocksThenExecutes(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-approval-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-approval-bob")
	approverA := chain.PackageAddress("gno.land/r/test/vault-approver-a")
	approverB := chain.PackageAddress("gno.land/r/test/vault-approver-b")
	attacker := chain.PackageAddress("gno.land/r/test/vault-approval-attacker")
	fundVault(1000 * gnot)
	bobBefore := coinBalance(bob)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "High risk guard", "", "", transferAction, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 2, approverA.String()+","+approverB.String())
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})

	pendingResult := RequestTransfer(cross(cur), "approval-1", bob, 100*gnot)
	assertContains(t, pendingResult, "\"decision\":\"REQUIRE_APPROVAL\"")
	if availableBalances[owner] != 100*gnot || lockedBalances[owner] != 100*gnot {
		t.Fatalf("expected 100 available and 100 locked")
	}
	if coinBalance(bob) != bobBefore {
		t.Fatalf("pending transfer paid early")
	}
	expectAbort(t, "duplicate pending request ID", func() {
		RequestTransfer(cross(cur), "approval-1", bob, 100*gnot)
	})

	testing.SetRealm(testing.NewUserRealm(attacker))
	expectAbort(t, "not an authorized approver", func() {
		bouncer.ApproveRequest(cross(cur), owner, vaultPath, "approval-1")
	})
	testing.SetRealm(testing.NewUserRealm(approverA))
	bouncer.ApproveRequest(cross(cur), owner, vaultPath, "approval-1")
	expectAbort(t, "duplicate approval", func() {
		bouncer.ApproveRequest(cross(cur), owner, vaultPath, "approval-1")
	})
	testing.SetRealm(testing.NewUserRealm(approverB))
	approved := bouncer.ApproveRequest(cross(cur), owner, vaultPath, "approval-1")
	assertContains(t, approved, "\"status\":\"APPROVED\"")

	testing.SetRealm(testing.NewUserRealm(attacker))
	executed := ExecuteApproved(cross(cur), owner, "approval-1")
	assertContains(t, executed, "\"status\":\"EXECUTED\"")
	if coinBalance(bob) != bobBefore+100*gnot {
		t.Fatalf("expected approved transfer to pay recipient")
	}
	if lockedBalances[owner] != 0 {
		t.Fatalf("expected locked balance cleared")
	}
	expectAbort(t, "pending transfer not found", func() {
		ExecuteApproved(cross(cur), owner, "approval-1")
	})
}

func TestRejectedPendingUnlocksThroughSync(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-reject-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-reject-bob")
	approver := chain.PackageAddress("gno.land/r/test/vault-reject-approver")
	fundVault(1000 * gnot)
	bobBefore := coinBalance(bob)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "High risk guard", "", "", transferAction, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 1, approver.String())
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})
	RequestTransfer(cross(cur), "reject-1", bob, 100*gnot)

	testing.SetRealm(testing.NewUserRealm(approver))
	rejected := bouncer.RejectRequest(cross(cur), owner, vaultPath, "reject-1")
	assertContains(t, rejected, "\"status\":\"REJECTED\"")

	testing.SetRealm(testing.NewUserRealm(owner))
	SyncPending(cross(cur), owner, "reject-1")
	if availableBalances[owner] != 200*gnot || lockedBalances[owner] != 0 {
		t.Fatalf("expected rejected funds unlocked")
	}
	if coinBalance(bob) != bobBefore {
		t.Fatalf("rejected transfer paid recipient")
	}
}

func TestCancelPendingUnlocksFunds(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-cancel-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-cancel-bob")
	approver := chain.PackageAddress("gno.land/r/test/vault-cancel-approver")
	fundVault(1000 * gnot)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "High risk guard", "", "", transferAction, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 1, approver.String())
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})
	RequestTransfer(cross(cur), "cancel-1", bob, 100*gnot)

	cancelled := CancelPending(cross(cur), "cancel-1")
	assertContains(t, cancelled, "\"status\":\"CANCELLED\"")
	if availableBalances[owner] != 200*gnot || lockedBalances[owner] != 0 {
		t.Fatalf("expected cancelled funds unlocked")
	}
}

func TestInsufficientBalanceAndInvalidTransfer(cur realm, t *testing.T) {
	resetVaultState()
	owner := chain.PackageAddress("gno.land/r/test/vault-insufficient-owner")
	bob := chain.PackageAddress("gno.land/r/test/vault-insufficient-bob")
	fundVault(1000 * gnot)

	testing.SetRealm(testing.NewUserRealm(owner))
	bouncer.CreatePolicy(cross(cur), "Vault guard", "", "", transferAction, 1000*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 20 * gnot}})
	Deposit(cross(cur))
	testing.SetOriginSend(chain.Coins{})

	expectAbort(t, "insufficient available vault balance", func() {
		RequestTransfer(cross(cur), "too-much", bob, 30*gnot)
	})
	expectAbort(t, "amount must be positive", func() {
		RequestTransfer(cross(cur), "zero", bob, 0)
	})
	expectAbort(t, "invalid recipient", func() {
		RequestTransfer(cross(cur), "bad-recipient", address("g1invalid"), 10*gnot)
	})
}
