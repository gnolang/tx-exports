package astrolock

import (
	"chain"
	"chain/banker"
	"math/overflow"
	"strconv"
	"time"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
)

func ExtendLock(cur realm, lockID uint64, newUnlockTimestamp int64) {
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

	chain.Emit(
		EventInfiniteConverted,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
		"cooldownSeconds", strconv.FormatInt(cooldownSeconds, 10),
	)
}

func TriggerInfiniteUnlock(cur realm, lockID uint64) int64 {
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
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can cancel cooldown")
	require(l.InfiniteLock, "lock is not an infinite lock")
	require(l.CooldownTriggeredAt > 0, "cooldown is not active")

	l.CooldownTriggeredAt = 0
	l.UnlockAt = 0

	chain.Emit(
		EventInfiniteCancelled,
		"lockId", strconv.FormatUint(l.ID, 10),
		"owner", caller.String(),
	)
}

func CollectLPFees(cur realm, lockID uint64) string {
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Kind == types.AssetLPPosition, "only LP position NFT locks support CollectLPFees")
	require(
		caller == l.Owner || caller == l.FeeRecipient,
		"unauthorized: only lock owner or fee recipient can collect LP fees",
	)

	adapter := mustGetAdapter(l.AdapterID)
	summary, err := adapter.CollectFees(cross(cur), l.TokenID, l.FeeRecipient)
	require(err == nil, "failed to collect LP fees from DEX adapter")

	now := time.Now().Unix()
	l.FeeClaimCount++
	l.LastFeeClaimedAt = now
	l.LastFeeSummary = summary
	totalFeesClaimedCount++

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

func SetFeeRecipient(cur realm, lockID uint64, newRecipient address) {
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can update fee recipient")
	require(newRecipient.IsValid(), "invalid fee recipient address")

	oldRecipient := l.FeeRecipient
	l.FeeRecipient = newRecipient

	chain.Emit(
		EventLockFeeRecipientSet,
		"lockId", strconv.FormatUint(l.ID, 10),
		"oldRecipient", oldRecipient.String(),
		"newRecipient", newRecipient.String(),
	)
}

func TransferLockOwnership(cur realm, lockID uint64, newOwner address) {
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can transfer ownership")
	require(newOwner.IsValid(), "invalid new owner address")
	require(newOwner != l.Owner, "new owner must differ from current owner")

	oldOwner := l.Owner
	ownerLocks.Remove(ownerIndexKey(oldOwner, l.ID))
	l.Owner = newOwner
	if l.FeeRecipient == oldOwner {
		l.FeeRecipient = newOwner
	}
	ownerLocks.Set(ownerIndexKey(newOwner, l.ID), l.ID)

	chain.Emit(
		EventLockOwnershipTransfer,
		"lockId", strconv.FormatUint(l.ID, 10),
		"from", oldOwner.String(),
		"to", newOwner.String(),
	)
}

func AddGRC20Amount(cur realm, lockID uint64, additionalAmount int64) int64 {
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)

	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Kind == types.AssetGRC20, "only GRC20 locks support AddGRC20Amount")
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
	caller := cur.Previous().Address()
	parent := mustGetLock(lockID)

	require(!parent.Withdrawn, "parent lock already withdrawn")
	require(parent.Owner == caller, "unauthorized: only lock owner can split")
	require(parent.Kind == types.AssetGRC20, "only GRC20 locks can be split")
	require(!parent.IsVesting, "cannot split a linear vesting lock")
	require(!parent.InfiniteLock, "cannot split an infinite lock")
	require(parent.WithdrawnAmount == 0, "cannot split a partially withdrawn lock")
	require(splitAmount > 0 && splitAmount < parent.Amount, "split amount must be strictly between 0 and lock amount")

	if newOwner == "" {
		newOwner = caller
	}
	require(newOwner.IsValid(), "invalid new owner address")

	if newUnlockTimestamp == 0 {
		newUnlockTimestamp = parent.UnlockAt
	}
	require(newUnlockTimestamp >= parent.UnlockAt, "child lock unlock time cannot be earlier than parent lock")

	now := time.Now().Unix()
	require(newUnlockTimestamp-now <= types.MaxDurationSecs, "child lock duration exceeds maximum")

	parent.Amount = overflow.Sub64p(parent.Amount, splitAmount)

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
		Title:         parent.Title + " (Split)",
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
	caller := cur.Previous().Address()
	l := mustGetLock(lockID)
	require(!l.Withdrawn, "lock already withdrawn")
	require(l.Owner == caller, "unauthorized: only lock owner can update metadata")
	require(types.ValidateText(title, description) == nil, "invalid title or description")
	if title != "" {
		l.Title = title
	}
	l.Description = description
}

func Withdraw(cur realm, lockID uint64) int64 {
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

	l.WithdrawnAmount = overflow.Add64p(l.WithdrawnAmount, claimable)
	fullyWithdrawn := l.WithdrawnAmount >= l.Amount
	if fullyWithdrawn {
		l.Withdrawn = true
		l.WithdrawnAt = now
		if totalActiveLocks > 0 {
			totalActiveLocks--
		}
	}

	switch l.Kind {
	case types.AssetLPPosition:
		adapter := mustGetAdapter(l.AdapterID)
		err := adapter.TransferOut(cross(cur), l.Owner, l.TokenID)
		require(err == nil, "failed to transfer LP position NFT back to owner")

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
