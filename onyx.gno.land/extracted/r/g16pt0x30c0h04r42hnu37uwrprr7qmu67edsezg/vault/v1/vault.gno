// Package vault holds ugnot for many owners, one vault each. An owner
// withdraws up to a daily limit on their own signature; anything above it,
// and any change to the limit or the guardian, waits for the vault's
// guardian to approve.
//
// The limit counts a rolling 24 hours, so spending just before and just
// after midnight cannot double it.
package vault

import (
	"time"

	"gno.land/p/nt/avl/v0"
)

const spendLimitWindow = 24 * time.Hour

// vaults maps an owner address to its *vault.
var vaults avl.Tree

type vault struct {
	guardian           address
	dailyLimitInUgnot  int64
	balanceInUgnot     int64
	recentSpends       []spend
	pendingWithdrawals []*pendingWithdrawal
	nextWithdrawalID   uint64
	pendingRuleChange  *ruleChange
}

type spend struct {
	amountInUgnot int64
	spentAt       time.Time
}

type pendingWithdrawal struct {
	id            uint64
	recipient     address
	amountInUgnot int64
	requestedAt   time.Time
}

type ruleChange struct {
	guardian          address
	dailyLimitInUgnot int64
	proposedAt        time.Time
}

func findVault(owner address) *vault {
	found := vaults.Get(owner.String())
	if found == nil {
		panic(ErrVaultNotFound)
	}
	return found.(*vault)
}

func (v *vault) remainingDailyLimitInUgnot(now time.Time) int64 {
	windowStart := now.Add(-spendLimitWindow)
	spentInWindowInUgnot := int64(0)
	for _, recentSpend := range v.recentSpends {
		if recentSpend.spentAt.After(windowStart) {
			spentInWindowInUgnot += recentSpend.amountInUgnot
		}
	}
	// A guardian-approved lower limit can leave more spent than allowed.
	if spentInWindowInUgnot >= v.dailyLimitInUgnot {
		return 0
	}
	return v.dailyLimitInUgnot - spentInWindowInUgnot
}

// forgetSpendsOutsideWindow keeps recentSpends from outgrowing one window
// of withdrawals.
func (v *vault) forgetSpendsOutsideWindow(now time.Time) {
	windowStart := now.Add(-spendLimitWindow)
	stillRecentSpends := []spend{}
	for _, recentSpend := range v.recentSpends {
		if recentSpend.spentAt.After(windowStart) {
			stillRecentSpends = append(stillRecentSpends, recentSpend)
		}
	}
	v.recentSpends = stillRecentSpends
}

func (v *vault) findPendingWithdrawalIndex(withdrawalID uint64) int {
	for index, withdrawal := range v.pendingWithdrawals {
		if withdrawal.id == withdrawalID {
			return index
		}
	}
	panic(ErrWithdrawalNotFound)
}

func (v *vault) removePendingWithdrawal(index int) {
	v.pendingWithdrawals = append(
		v.pendingWithdrawals[:index],
		v.pendingWithdrawals[index+1:]...,
	)
}

func validateRules(owner, guardian address, dailyLimitInUgnot int64) {
	if !guardian.IsValid() || guardian == owner {
		panic(ErrInvalidGuardian)
	}
	if dailyLimitInUgnot <= 0 {
		panic(ErrInvalidDailyLimit)
	}
}

func validateWithdrawal(recipient address, amountInUgnot int64) {
	if !recipient.IsValid() {
		panic(ErrInvalidRecipient)
	}
	if amountInUgnot <= 0 {
		panic(ErrInvalidAmount)
	}
}
