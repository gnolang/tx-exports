package astrolock

import (
	"chain"
	"chain/banker"
	"math/overflow"
	"strconv"
	"strings"
	"time"

	types "gno.land/p/nym-astro000/astrolock_types"
)

func ExtendLock(cur realm, lockID uint64, newUnlockTimestamp int64) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can extend")
	require(!l.InfiniteLock, "infinite lock cannot be extended via timestamp; cancel cooldown instead")

	now := time.Now().Unix()
	require(newUnlockTimestamp > l.UnlockAt, "new unlock time must be strictly greater than current unlock time")
	require(newUnlockTimestamp > now, "new unlock time must be in the future")
	require(newUnlockTimestamp-now <= types.MaxDurationSecs, "new unlock time exceeds maximum duration")

	oldUnlock := l.UnlockAt
	l.UnlockAt = newUnlockTimestamp

	chain.Emit(
		EventLockExtended,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
		"oldUnlockAt", strconv.FormatInt(oldUnlock, 10),
		"newUnlockAt", strconv.FormatInt(newUnlockTimestamp, 10),
	)
}

func ConvertToInfiniteLock(cur realm, lockID uint64, cooldownSeconds int64) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can convert to infinite lock")
	require(!l.InfiniteLock, "lock is already an infinite lock")
	require(!l.IsVesting, "vesting locks cannot be converted to infinite lock")
	require(
		cooldownSeconds >= types.MinCooldownSecs && cooldownSeconds <= types.MaxCooldownSecs,
		"cooldown must be between 1 hour and 365 days",
	)

	now := time.Now().Unix()
	if l.UnlockAt > now {
		remaining := l.UnlockAt - now
		require(cooldownSeconds >= remaining, "cooldown must be at least remaining lock duration")
	}

	l.InfiniteLock = true
	l.CooldownSeconds = cooldownSeconds
	l.CooldownTriggeredAt = 0
	l.UnlockAt = 0
	activeInfiniteLocks++

	chain.Emit(
		EventInfiniteConverted,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
		"cooldownSeconds", strconv.FormatInt(cooldownSeconds, 10),
	)
}

func TriggerInfiniteUnlock(cur realm, lockID uint64) int64 {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can trigger infinite unlock")
	require(l.InfiniteLock, "lock is not an infinite lock")
	require(l.CooldownTriggeredAt == 0, "cooldown already triggered")

	now := time.Now().Unix()
	unlockAt := overflow.Add64p(now, l.CooldownSeconds)
	l.CooldownTriggeredAt = now
	l.UnlockAt = unlockAt
	if activeInfiniteLocks > 0 {
		activeInfiniteLocks--
	}

	chain.Emit(
		EventInfiniteTriggered,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
		"triggeredAt", strconv.FormatInt(now, 10),
		"unlockAt", strconv.FormatInt(unlockAt, 10),
	)

	return unlockAt
}

func CancelInfiniteUnlock(cur realm, lockID uint64) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can cancel cooldown")
	require(l.InfiniteLock, "lock is not an infinite lock")
	require(l.CooldownTriggeredAt > 0, "cooldown is not active")

	l.CooldownTriggeredAt = 0
	l.UnlockAt = 0
	activeInfiniteLocks++

	chain.Emit(
		EventInfiniteCancelled,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
	)
}

func CollectLPFees(cur realm, lockID uint64) string {
	requireNoOriginSend()
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Kind == types.AssetLPPosition, "only LP position NFT locks support CollectLPFees")
	require(
		caller == l.Owner || caller == l.FeeRecipient,
		"unauthorized: only lock owner or fee recipient can collect LP fees",
	)

	return collectLPFeesInternal(cur, l)
}

func collectLPFeesInternal(cur realm, l *Lock) string {
	adapter := l.resolvedAdapter()
	vaultAddr := adapter.VaultAddress()
	require(
		l.FeeRecipient.IsValid() && l.FeeRecipient != realmAddr && l.FeeRecipient != vaultAddr,
		"invalid fee recipient address",
	)

	summary, err := adapter.CollectFees(cross(cur), l.TokenID, l.FeeRecipient)
	require(err == nil, "failed to collect LP fees from DEX adapter")

	now := time.Now().Unix()
	if hasNonZeroSummary(summary) {
		l.FeeClaimCount++
		l.LastFeeClaimedAt = now
		l.LastFeeSummary = summary
		totalFeesClaimedCount++
	}

	chain.Emit(
		EventLPFeesCollected,
		"lockId", strconv.FormatUint(l.ID, 10),
		"adapter", l.AdapterID,
		"tokenId", l.TokenID,
		"recipient", l.FeeRecipient.String(),
		"summary", summary,
	)

	return summary
}

func hasNonZeroSummary(summary string) bool {
	trimmed := strings.TrimSpace(summary)
	return trimmed != "" && trimmed != "0" && trimmed != "no fees"
}

func SetFeeRecipient(cur realm, lockID uint64, newRecipient address) {
	requireNoOriginSend()
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Kind == types.AssetLPPosition, "only LP position NFT locks use FeeRecipient")
	require(l.Owner == caller, "unauthorized: only lock owner can update fee recipient")

	adapter := l.resolvedAdapter()
	require(
		newRecipient.IsValid() && newRecipient != realmAddr && newRecipient != adapter.VaultAddress(),
		"invalid fee recipient address",
	)

	oldRecipient := l.FeeRecipient
	if oldRecipient != newRecipient && oldRecipient.IsValid() && oldRecipient != realmAddr && oldRecipient != adapter.VaultAddress() {
		collectLPFeesInternal(cur, l)
	}

	l.FeeRecipient = newRecipient

	chain.Emit(
		EventLockFeeRecipientSet,
		"lockId", strconv.FormatUint(l.ID, 10),
		"oldRecipient", oldRecipient.String(),
		"newRecipient", newRecipient.String(),
	)
}

func ProposeLockOwnershipTransfer(cur realm, lockID uint64, newOwner address) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can propose transfer")
	validateTransferTarget(l, newOwner)

	l.pendingOwner = newOwner
	chain.Emit(
		EventLockOwnershipProposed,
		"lockId", strconv.FormatUint(l.ID, 10),
		"from", caller.String(),
		"to", newOwner.String(),
	)
}

func AcceptLockOwnership(cur realm, lockID uint64) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.pendingOwner.IsValid() && caller == l.pendingOwner, "unauthorized: caller is not pending owner")

	applyOwnershipTransfer(l, caller)
}

func CancelLockOwnershipTransfer(cur realm, lockID uint64) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can cancel transfer")
	require(l.pendingOwner != "", "no pending ownership transfer")

	cancelled := l.pendingOwner
	l.pendingOwner = ""
	chain.Emit(
		EventLockOwnershipCancelled,
		"lockId", strconv.FormatUint(l.ID, 10),
		"cancelled", cancelled.String(),
	)
}

func TransferLockOwnership(cur realm, lockID uint64, newOwner address) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can transfer ownership")
	validateTransferTarget(l, newOwner)

	applyOwnershipTransfer(l, newOwner)
}

func validateTransferTarget(l *Lock, newOwner address) {
	require(newOwner.IsValid() && newOwner != realmAddr, "invalid new owner address")
	require(newOwner != l.Owner, "new owner must differ from current owner")
	if l.Kind == types.AssetLPPosition {
		require(newOwner != l.resolvedAdapter().VaultAddress(), "new owner cannot be adapter vault")
	}
}

func applyOwnershipTransfer(l *Lock, newOwner address) {
	oldOwner := l.Owner
	oldRecipient := l.FeeRecipient

	ownerLocks.Remove(ownerIndexKey(oldOwner, l.ID))
	l.Owner = newOwner
	l.pendingOwner = ""
	l.FeeRecipient = newOwner
	ownerLocks.Set(ownerIndexKey(newOwner, l.ID), l.ID)

	if oldRecipient != newOwner {
		chain.Emit(
			EventLockFeeRecipientSet,
			"lockId", strconv.FormatUint(l.ID, 10),
			"oldRecipient", oldRecipient.String(),
			"newRecipient", newOwner.String(),
		)
	}
	chain.Emit(
		EventLockOwnershipTransfer,
		"lockId", strconv.FormatUint(l.ID, 10),
		"from", oldOwner.String(),
		"to", newOwner.String(),
	)
}

func AddGRC20Amount(cur realm, lockID uint64, additionalAmount int64) int64 {
	requireNoOriginSend()
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Kind == types.AssetGRC20, "only GRC20 locks support AddGRC20Amount")
	require(!l.IsVesting, "cannot add amount to a linear vesting lock")
	require(l.WithdrawnAmount == 0, "cannot add amount to a partially withdrawn lock")

	st := l.StatusAt(time.Now().Unix())
	require(st == types.StatusLocked || st == types.StatusInfinite, "lock must be actively locked or infinite to top up")

	require(additionalAmount > 0, "additional amount must be positive")
	require(l.grc20Token != nil, "GRC20 token reference unavailable")

	curAddr := cur.Address()
	require(l.grc20Token.Allowance(caller, curAddr) >= additionalAmount, "insufficient GRC20 allowance")

	teller := l.grc20Token.RealmTeller(0, cur)
	beforeBal := l.grc20Token.BalanceOf(curAddr)
	err := teller.TransferFrom(0, cur, caller, curAddr, additionalAmount)
	require(err == nil, "GRC20 TransferFrom failed")
	afterBal := l.grc20Token.BalanceOf(curAddr)
	received := overflow.Sub64p(afterBal, beforeBal)
	require(received > 0, "zero tokens received")

	l.Amount = overflow.Add64p(l.Amount, received)

	chain.Emit(
		EventLockAmountAdded,
		"lockId", strconv.FormatUint(l.ID, 10),
		"depositor", caller.String(),
		"added", strconv.FormatInt(received, 10),
		"newTotal", strconv.FormatInt(l.Amount, 10),
	)

	return l.Amount
}

func SplitGRC20Lock(
	cur realm,
	lockID uint64,
	splitAmount int64,
	newOwner address,
	newUnlockTimestamp int64,
) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	parent := mustGetLock(lockID)

	require(!parent.Withdrawn, "parent lock already withdrawn")
	require(parent.Owner == caller, "unauthorized: only lock owner can split")
	require(parent.Kind == types.AssetGRC20, "only GRC20 locks can be split")
	require(!parent.IsVesting, "cannot split a linear vesting lock")
	require(!parent.InfiniteLock, "cannot split an infinite lock")
	require(parent.WithdrawnAmount == 0, "cannot split a partially withdrawn lock")

	now := time.Now().Unix()
	require(parent.UnlockAt > now, "cannot split an expired lock")
	require(splitAmount > 0 && splitAmount < parent.Amount, "split amount must be strictly between 0 and lock amount")

	if newOwner == "" {
		newOwner = caller
	}
	require(newOwner.IsValid() && newOwner != realmAddr, "invalid new owner address")

	if newUnlockTimestamp == 0 {
		newUnlockTimestamp = parent.UnlockAt
	}
	require(newUnlockTimestamp >= parent.UnlockAt, "child lock unlock time cannot be earlier than parent lock")
	require(newUnlockTimestamp-now <= types.MaxDurationSecs, "child lock duration exceeds maximum")

	collectProtocolFeeIfRequired(cur)

	parent.Amount = overflow.Sub64p(parent.Amount, splitAmount)

	childTitle := parent.Title
	if !strings.HasSuffix(childTitle, " (Split)") {
		childTitle = types.TruncateTitle(childTitle + " (Split)")
	} else {
		childTitle = types.TruncateTitle(childTitle)
	}

	child := &Lock{
		ID:            allocateLockID(),
		Kind:          types.AssetGRC20,
		Owner:         newOwner,
		Creator:       caller,
		FeeRecipient:  newOwner,
		AssetPath:     parent.AssetPath,
		TokenName:     parent.TokenName,
		TokenSymbol:   parent.TokenSymbol,
		TokenDecimals: parent.TokenDecimals,
		Amount:        splitAmount,
		CreatedAt:     now,
		StartTime:     now,
		UnlockAt:      newUnlockTimestamp,
		Title:         childTitle,
		Description:   parent.Description,
		ParentLockID:  parent.ID,
		grc20Token:    parent.grc20Token,
	}

	storeLock(child)
	totalGRC20Locks++

	chain.Emit(
		EventLockSplit,
		"parentLockId", strconv.FormatUint(parent.ID, 10),
		"childLockId", strconv.FormatUint(child.ID, 10),
		"newOwner", newOwner.String(),
		"splitAmount", strconv.FormatInt(splitAmount, 10),
		"unlockAt", strconv.FormatInt(newUnlockTimestamp, 10),
	)

	return child.ID
}

func UpdateLockMetadata(cur realm, lockID uint64, title string, description string) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)
	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can update metadata")
	require(types.ValidateText(title, description) == nil, "invalid title or description")
	if title != "" {
		l.Title = title
	}
	l.Description = description

	chain.Emit(
		EventLockMetadataUpdated,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
	)
}

func Withdraw(cur realm, lockID uint64) int64 {
	return withdrawInternal(cur, lockID, true)
}

func WithdrawWithoutFeeClaim(cur realm, lockID uint64) int64 {
	return withdrawInternal(cur, lockID, false)
}

func withdrawInternal(cur realm, lockID uint64, flushLPFees bool) int64 {
	requireNoOriginSend()
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can withdraw")

	now := time.Now().Unix()

	if l.InfiniteLock {
		require(l.CooldownTriggeredAt > 0, "infinite lock: trigger cooldown first")
		require(now >= l.UnlockAt, "infinite lock cooldown has not elapsed yet")
	}

	claimable := l.ClaimableAmountAt(now)
	require(claimable > 0, "timelock has not expired or no vested balance claimable yet")

	if l.Kind == types.AssetLPPosition && flushLPFees {
		collectLPFeesInternal(cur, l)
	}

	l.WithdrawnAmount = overflow.Add64p(l.WithdrawnAmount, claimable)
	fullyWithdrawn := l.WithdrawnAmount >= l.Amount
	if fullyWithdrawn {
		l.Withdrawn = true
		l.WithdrawnAt = now
		decrementActiveCountersOnWithdraw(l)
	}

	switch l.Kind {
	case types.AssetLPPosition:
		adapter := l.resolvedAdapter()
		err := adapter.TransferOut(cross(cur), l.Owner, l.TokenID)
		require(err == nil, "failed to transfer LP position NFT back to owner")
		newOwner, ownerErr := adapter.OwnerOf(l.TokenID)
		require(ownerErr == nil && newOwner == l.Owner, "LP NFT transfer post-check failed")

	case types.AssetGRC20:
		require(l.grc20Token != nil, "GRC20 token reference unavailable")
		teller := l.grc20Token.RealmTeller(0, cur)
		err := teller.Transfer(0, cur, l.Owner, claimable)
		require(err == nil, "GRC20 Transfer back to owner failed")

	case types.AssetCoin:
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), l.Owner, chain.Coins{{Denom: l.AssetPath, Amount: claimable}})

	default:
		panic("unsupported lock asset kind")
	}

	chain.Emit(
		EventLockWithdrawn,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", l.Owner.String(),
		"kind", string(l.Kind),
		"amount", strconv.FormatInt(claimable, 10),
		"fullyWithdrawn", strconv.FormatBool(fullyWithdrawn),
	)

	return claimable
}
