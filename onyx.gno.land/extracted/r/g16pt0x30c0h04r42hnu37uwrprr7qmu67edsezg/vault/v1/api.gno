package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"
)

// OpenVault opens a vault for the caller, guarded by guardian, that lets
// the caller withdraw up to dailyLimitInUgnot in any 24 hours alone.
func OpenVault(cur realm, guardian address, dailyLimitInUgnot int64) {
	owner := callerAddress(cur)
	if vaults.Has(owner.String()) {
		panic(ErrVaultExists)
	}
	validateRules(owner, guardian, dailyLimitInUgnot)
	vaults.Set(owner.String(), &vault{
		guardian:          guardian,
		dailyLimitInUgnot: dailyLimitInUgnot,
	})
}

// Deposit adds the ugnot sent with this MsgCall to the caller's vault.
func Deposit(cur realm) {
	// OriginSend only describes coins this realm received when a user
	// called it directly; through another realm it could be a phantom.
	if !cur.IsCurrent() {
		panic(ErrRealmNotCurrent)
	}
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallRequired)
	}
	sentCoins := unsafe.OriginSend()
	if len(sentCoins) != 1 || sentCoins[0].Denom != "ugnot" || sentCoins[0].Amount <= 0 {
		panic(ErrOnlyUgnotAccepted)
	}
	ownerVault := findVault(callerAddress(cur))
	ownerVault.balanceInUgnot += sentCoins[0].Amount
}

// Withdraw sends amountInUgnot from the caller's vault to recipient at
// once, if it fits in what the daily limit has left.
func Withdraw(cur realm, recipient address, amountInUgnot int64) {
	validateWithdrawal(recipient, amountInUgnot)
	ownerVault := findVault(callerAddress(cur))
	if amountInUgnot > ownerVault.balanceInUgnot {
		panic(ErrInsufficientBalance)
	}
	now := time.Now()
	if amountInUgnot > ownerVault.remainingDailyLimitInUgnot(now) {
		panic(ErrDailyLimitExceeded)
	}
	ownerVault.forgetSpendsOutsideWindow(now)
	ownerVault.recentSpends = append(ownerVault.recentSpends, spend{
		amountInUgnot: amountInUgnot,
		spentAt:       now,
	})
	ownerVault.balanceInUgnot -= amountInUgnot
	sendUgnot(cur, recipient, amountInUgnot)
}

// RequestWithdrawal asks the guardian to approve sending amountInUgnot
// from the caller's vault to recipient, and returns the request's id.
// Approved withdrawals do not count against the daily limit.
func RequestWithdrawal(cur realm, recipient address, amountInUgnot int64) uint64 {
	validateWithdrawal(recipient, amountInUgnot)
	ownerVault := findVault(callerAddress(cur))
	if amountInUgnot > ownerVault.balanceInUgnot {
		panic(ErrInsufficientBalance)
	}
	ownerVault.nextWithdrawalID++
	ownerVault.pendingWithdrawals = append(ownerVault.pendingWithdrawals, &pendingWithdrawal{
		id:            ownerVault.nextWithdrawalID,
		recipient:     recipient,
		amountInUgnot: amountInUgnot,
		requestedAt:   time.Now(),
	})
	return ownerVault.nextWithdrawalID
}

// CancelWithdrawal drops the caller's pending withdrawal withdrawalID.
func CancelWithdrawal(cur realm, withdrawalID uint64) {
	ownerVault := findVault(callerAddress(cur))
	ownerVault.removePendingWithdrawal(ownerVault.findPendingWithdrawalIndex(withdrawalID))
}

// ApproveWithdrawal, called by the guardian of owner's vault, sends the
// pending withdrawal withdrawalID to its recipient.
func ApproveWithdrawal(cur realm, owner address, withdrawalID uint64) {
	ownerVault := findVault(owner)
	assertCallerIsGuardian(cur, ownerVault)
	index := ownerVault.findPendingWithdrawalIndex(withdrawalID)
	withdrawal := ownerVault.pendingWithdrawals[index]
	// The balance may have dropped since the request was made.
	if withdrawal.amountInUgnot > ownerVault.balanceInUgnot {
		panic(ErrInsufficientBalance)
	}
	ownerVault.removePendingWithdrawal(index)
	ownerVault.balanceInUgnot -= withdrawal.amountInUgnot
	sendUgnot(cur, withdrawal.recipient, withdrawal.amountInUgnot)
}

// ProposeRuleChange proposes a new guardian and daily limit for the
// caller's vault, replacing any earlier proposal. The current guardian
// must approve it.
func ProposeRuleChange(cur realm, guardian address, dailyLimitInUgnot int64) {
	owner := callerAddress(cur)
	ownerVault := findVault(owner)
	validateRules(owner, guardian, dailyLimitInUgnot)
	ownerVault.pendingRuleChange = &ruleChange{
		guardian:          guardian,
		dailyLimitInUgnot: dailyLimitInUgnot,
		proposedAt:        time.Now(),
	}
}

// ApproveRuleChange, called by the current guardian of owner's vault,
// applies the pending rule change. The guardian repeats its values so an
// owner key in the wrong hands cannot swap the proposal while the
// guardian's approval is on its way.
func ApproveRuleChange(cur realm, owner address, guardian address, dailyLimitInUgnot int64) {
	ownerVault := findVault(owner)
	assertCallerIsGuardian(cur, ownerVault)
	proposed := ownerVault.pendingRuleChange
	if proposed == nil {
		panic(ErrNoRuleChangePending)
	}
	if proposed.guardian != guardian || proposed.dailyLimitInUgnot != dailyLimitInUgnot {
		panic(ErrRuleChangeMismatched)
	}
	ownerVault.guardian = proposed.guardian
	ownerVault.dailyLimitInUgnot = proposed.dailyLimitInUgnot
	ownerVault.pendingRuleChange = nil
}

// BalanceInUgnot returns how much owner's vault holds.
func BalanceInUgnot(owner address) int64 {
	return findVault(owner).balanceInUgnot
}

// RemainingDailyLimitInUgnot returns how much owner can withdraw now
// without the guardian, before the vault's balance is considered.
func RemainingDailyLimitInUgnot(owner address) int64 {
	return findVault(owner).remainingDailyLimitInUgnot(time.Now())
}

// callerAddress returns who called this crossing function. A stale realm
// value still answers Previous(), but no longer for the live caller, so
// only the current one is trusted.
func callerAddress(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrRealmNotCurrent)
	}
	return cur.Previous().Address()
}

func assertCallerIsGuardian(cur realm, ownerVault *vault) {
	if callerAddress(cur) != ownerVault.guardian {
		panic(ErrNotGuardian)
	}
}

func sendUgnot(cur realm, recipient address, amountInUgnot int64) {
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), recipient, chain.Coins{{"ugnot", amountInUgnot}})
}
