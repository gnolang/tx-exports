// vault_test.gno — Gno tests for the savings-vault target clone (secure).
// Run with: gno test ./...  (requires the gno toolchain).
// Invariants under test:
//   1. No withdraw above deposit.
//   2. No double-claim (second withdraw after a full withdraw fails).
//   3. Dust deposits below MinDeposit are rejected.
//   4. Re-entrancy lock blocks a withdraw while one is in progress.
package vault

import (
	"chain"
	"testing"
)

const testUser = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
const vaultPath = "gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/vault"

// resetVault clears package state and funds the realm so payouts succeed.
func resetVault() {
	shares = make(map[address]int64)
	totalShares, totalDeposits = 0, 0
	locked = false
	testing.IssueCoins(chain.PackageAddress(vaultPath), chain.Coins{chain.NewCoin("ugnot", 1000)})
}

func TestDepositMintsEqualShares(cur realm, t *testing.T) {
	resetVault()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Deposit(cross(cur), 100); err != nil {
		t.Fatalf("deposit: %v", err)
	}
	if TotalDeposits() != 100 || totalShares != 100 {
		t.Fatalf("deposits=%d shares=%d, want 100/100", TotalDeposits(), totalShares)
	}
}

func TestWithdrawAboveDepositFails(cur realm, t *testing.T) {
	resetVault()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Deposit(cross(cur), 50); err != nil {
		t.Fatalf("deposit: %v", err)
	}
	if err := Withdraw(cross(cur), 51); err == nil {
		t.Fatalf("withdraw above deposit succeeded, want error")
	}
}

func TestDoubleClaimFails(cur realm, t *testing.T) {
	resetVault()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Deposit(cross(cur), 50); err != nil {
		t.Fatalf("deposit: %v", err)
	}
	if err := Withdraw(cross(cur), 50); err != nil {
		t.Fatalf("first withdraw: %v", err)
	}
	// Shares are now zero; a second withdraw of the same deposit must fail.
	if err := Withdraw(cross(cur), 50); err == nil {
		t.Fatalf("double-claim withdraw succeeded, want error")
	}
}

func TestDustDepositRejected(cur realm, t *testing.T) {
	resetVault()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Deposit(cross(cur), 1); err == nil {
		t.Fatalf("dust deposit of 1 ugnot accepted, want rejection (min %d)", MinDeposit)
	}
	if err := Deposit(cross(cur), MinDeposit-1); err == nil {
		t.Fatalf("deposit below minimum accepted, want rejection")
	}
}

func TestReentrancyLockBlocksReentry(cur realm, t *testing.T) {
	resetVault()
	testing.SetRealm(testing.NewUserRealm(testUser))
	// Simulate a withdraw already in progress: lock held -> withdraw fails.
	locked = true
	if err := Withdraw(cross(cur), 10); err == nil {
		t.Fatalf("withdraw during lock succeeded, want error")
	}
	locked = false
}
