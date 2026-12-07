package vault

import (
	"chain"
	"strings"
	"testing"
)

const (
	alice    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	aliceNew = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	bob      = address("g1f4v282mwyhu29afke4vq5r2xzcm6z3ftnugcnv")
	carol    = address("g127jydsh6cms3lrtdenydxsckh23a8d6emqcvfa")
	dave     = address("g1q6jrp203fq0239pv38sdq3y3urvd6vt5azacpv")
)

func resetState() {
	vaults = nil
	totalLocked = 0
	totalRecoveries = 0
}

func TestVaultCreateDepositRecoveryAndWithdraw(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(50)

	// Fund realm and Alice with ugnot for testing
	realmAddr := cur.Address()
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))

	// 1. Alice creates a 2-of-3 vault with 1_000_000 ugnot and 5-block timelock
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	guardiansCSV := bob.String() + "," + carol.String() + "," + dave.String()

	vaultID := CreateVault(cross(cur), "Alice Main Savings", guardiansCSV, 2, 5)
	if vaultID != 1 {
		t.Fatalf("expected vaultID=1, got %d", vaultID)
	}

	// 2. Anyone (Bob) deposits 500_000 ugnot into Alice's vault
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	newBal := Deposit(cross(cur), vaultID)
	if newBal != 1_500_000 {
		t.Fatalf("expected balance 1_500_000, got %d", newBal)
	}

	// 3. Alice loses her key! Bob initiates recovery to aliceNew (1/2)
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	InitiateRecovery(cross(cur), vaultID, aliceNew)

	// 4. Carol approves recovery (2/2 -> quorum met at height 50, execute after 55)
	testing.SetOriginCaller(carol)
	ApproveRecovery(cross(cur), vaultID)

	// Verify Render shows timelock active
	rendered := Render("vault/1")
	if !strings.Contains(rendered, "TIMELOCK ACTIVE") {
		t.Fatalf("expected TIMELOCK ACTIVE in Render, got:\n%s", rendered)
	}

	// 5. Advance past timelock and execute recovery
	testing.SetHeight(55)
	testing.SetOriginCaller(aliceNew)
	recoveredOwner := ExecuteRecovery(cross(cur), vaultID)
	if recoveredOwner != aliceNew {
		t.Fatalf("expected new owner %s, got %s", aliceNew, recoveredOwner)
	}

	// 6. New owner withdraws 1_000_000 ugnot
	testing.SetOriginCaller(aliceNew)
	remBal := Withdraw(cross(cur), vaultID, aliceNew, 1_000_000)
	if remBal != 500_000 {
		t.Fatalf("expected remaining balance 500_000, got %d", remBal)
	}

	// Verify JSON query helpers work
	jsonList := GetVaultsForAddressJSON(aliceNew)
	if !strings.Contains(jsonList, `"owner":"`+aliceNew.String()+`"`) {
		t.Fatalf("unexpected GetVaultsForAddressJSON output: %s", jsonList)
	}
}

func TestVaultOwnerCancelsMaliciousRecovery(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	guardiansCSV := bob.String() + "," + carol.String()
	vaultID := CreateVault(cross(cur), "Emergency Vault", guardiansCSV, 2, 10)

	// Bob & Carol attempt recovery
	testing.SetOriginCaller(bob)
	InitiateRecovery(cross(cur), vaultID, aliceNew)
	testing.SetOriginCaller(carol)
	ApproveRecovery(cross(cur), vaultID)

	// Alice notices during timelock and cancels!
	testing.SetHeight(105)
	testing.SetOriginCaller(alice)
	CancelRecovery(cross(cur), vaultID)

	summary := GetVaultSummaryJSON(vaultID)
	if !strings.Contains(summary, `"activeProposal":null`) {
		t.Fatalf("expected activeProposal to be null after cancel, got: %s", summary)
	}
}
