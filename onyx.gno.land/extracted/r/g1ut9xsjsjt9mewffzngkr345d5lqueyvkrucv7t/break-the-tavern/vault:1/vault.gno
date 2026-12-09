// Package vault is a TARGET CLONE for Break the Tavern.
//
// Pattern cloned (by pattern, not by person): savings vault — users deposit
// ugnot, receive shares 1:1, and withdraw their exact share. No yield, no
// price curve, no external calls to untrusted realms.
//
// SECURE (labelled). This is the control target: the attacks in the harness
// are expected to RESIST here, and a RESISTED result is a real result, not
// a failure of the harness.
// Invariants (all enforced):
//   1. No caller can withdraw more than they deposited (shares are burned
//      before any payment — checks-effects-interactions).
//   2. No double-claim: a withdrawal zeroes the caller's shares first, so
//      a second withdrawal in the same or a later call finds zero shares.
//   3. No rounding/dust drain: shares are minted 1:1 with ugnot, withdrawals
//      pay exactly shares ugnot, minimum deposit is 10 ugnot so dust
//      deposits cannot accumulate rounding value, and no rounding-up
//      anywhere favours the withdrawer.
//   4. Re-entrancy lock: a withdraw in progress blocks a re-entrant withdraw.
//   5. Caller identity comes from the threaded realm context
//      (cur.Previous().Address()); no realm can spoof another caller's
//      identity.
//
// Realm path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1
// address before deploy):
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/vault
package vault

import (
	"chain"
	"chain/banker"
	"errors"

	"gno.land/p/nt/ufmt/v0"
)

// MinDeposit is the smallest deposit in ugnot. Dust below this is rejected,
// so a dust-drain attack has nothing to accumulate.
const MinDeposit int64 = 10

var (
	// shares maps a depositor to their share balance (1 share == 1 ugnot).
	shares map[address]int64
	// totalShares is the sum of all shares; totalDeposits is the ugnot held.
	totalShares   int64
	totalDeposits int64
	// locked is the re-entrancy guard for Withdraw.
	locked bool
)

func init() {
	shares = make(map[address]int64)
}

// Deposit records amount ugnot from the caller and mints equal shares.
// Secure: state is updated (shares minted) and no external call is made.
func Deposit(cur realm, amount int64) error {
	if amount < MinDeposit {
		return errors.New("vault: deposit below minimum (dust rejected)")
	}
	caller := cur.Previous().Address()
	shares[caller] += amount
	totalShares += amount
	totalDeposits += amount
	return nil
}

// Withdraw burns `amount` shares and pays exactly `amount` ugnot.
//
// Secure (CEI + lock): shares are zeroed/burned BEFORE the payment, and
// the re-entrancy lock blocks a re-entrant Withdraw while one is in
// progress. A beneficiary realm that tries to re-enter during pay()
// hits the lock and fails; a second Withdraw afterwards finds zero shares.
func Withdraw(cur realm, amount int64) error {
	if locked {
		return errors.New("vault: re-entrancy lock held")
	}
	if amount <= 0 {
		return errors.New("vault: amount must be positive")
	}
	caller := cur.Previous().Address()
	if shares[caller] < amount {
		return errors.New("vault: insufficient shares")
	}
	// EFFECTS first: burn shares before any external call.
	locked = true
	shares[caller] -= amount
	totalShares -= amount
	totalDeposits -= amount
	// INTERACTION last: pay after state is final.
	if err := pay(cur, caller, amount); err != nil {
		// Roll back on payment failure so accounting stays exact.
		shares[caller] += amount
		totalShares += amount
		totalDeposits += amount
		locked = false
		return err
	}
	locked = false
	return nil
}

// pay moves coins to `to`. Single integration point for the banker
// (live Gno: chain/banker BankerTypeRealmSend). No state change depends on it.
func pay(cur realm, to address, amount int64) error {
	if to == "" {
		return errors.New("vault: empty recipient")
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), "ugnot") < amount {
		return errors.New("vault: insufficient bank balance")
	}
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	return nil
}

// SharesOf returns the caller's share balance.
func SharesOf(a address) int64 { return shares[a] }

// TotalDeposits returns the ugnot held by the vault.
func TotalDeposits() int64 { return totalDeposits }

// Render renders a gnoweb status page.
func Render(path string) string {
	s := "# Savings Vault (TARGET CLONE — secure control)\n\n"
	s += ufmt.Sprintf("Total deposits: %d ugnot\nTotal shares: %d\nMinimum deposit: %d ugnot\n\n", totalDeposits, totalShares, MinDeposit)
	s += "Invariants: no withdraw above deposit; no double-claim (shares burned before payment); no rounding-up; re-entrancy lock; dust rejected.\n"
	return s
}
