// Package astrolock implements AstroLock on Gno.land Onyx testnet (onyx-1):
// a trustless, non-custodial Liquidity Pool (GRC-721 LP NFT + GRC-20 LP) & Token Locker.
package astrolock

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math/bits"
	"math/overflow"
	"strconv"
	"time"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	MaxProtocolFeeUgnot int64 = 10_000_000

	EventLockCreated           = "AstroLockCreated"
	EventLockExtended          = "AstroLockExtended"
	EventLockAmountAdded       = "AstroLockAmountAdded"
	EventLockSplit             = "AstroLockSplit"
	EventLockOwnershipTransfer = "AstroLockOwnershipTransfer"
	EventLockFeeRecipientSet   = "AstroLockFeeRecipientSet"
	EventLPFeesCollected       = "AstroLockLPFeesCollected"
	EventInfiniteConverted     = "AstroLockInfiniteConverted"
	EventInfiniteTriggered     = "AstroLockInfiniteTriggered"
	EventInfiniteCancelled     = "AstroLockInfiniteCancelled"
	EventLockWithdrawn         = "AstroLockWithdrawn"
	EventAdapterRegistered     = "AstroLockAdapterRegistered"
)

type Lock struct {
	ID           uint64
	Kind         types.AssetKind
	Owner        address
	Creator      address
	FeeRecipient address

	AdapterID     string
	AssetPath     string
	TokenID       string
	TokenName     string
	TokenSymbol   string
	TokenDecimals int

	Amount          int64
	WithdrawnAmount int64

	CreatedAt int64
	StartTime int64
	CliffTime int64
	UnlockAt  int64
	IsVesting bool

	InfiniteLock        bool
	CooldownSeconds     int64
	CooldownTriggeredAt int64

	Withdrawn        bool
	WithdrawnAt      int64
	FeeClaimCount    uint64
	LastFeeClaimedAt int64
	LastFeeSummary   string

	Title        string
	Description  string
	ParentLockID uint64

	grc20Token *grc20.Token
}

var (
	admin        *ownable.Ownable
	feeCollector address
	lockFeeUgnot int64
	realmPkgPath string
	realmAddr    address

	nextLockID      uint64
	locks           avl.Tree
	ownerLocks      avl.Tree
	assetLocks      avl.Tree
	adapters        avl.Tree
	pendingAdapters avl.Tree

	totalLocksCreated      uint64
	totalActiveLocks       uint64
	totalLPLocks           uint64
	totalGRC20Locks        uint64
	totalCoinLocks         uint64
	totalFeesClaimedCount  uint64
	totalProtocolFeesUgnot int64
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	admin = ownable.NewWithAddress(deployer)
	feeCollector = deployer
	lockFeeUgnot = 0
	realmPkgPath = cur.PkgPath()
	realmAddr = cur.Address()
}

func RegisterAdapter(cur realm, adapterID string, adapter types.PositionAdapter) {
	admin.AssertOwnedBy(cur.Previous().Address())
	registerAdapterInternal(adapterID, adapter)
}

func ProposeAdapter(cur realm, adapterID string, adapter types.PositionAdapter) {
	require(types.ValidateAdapterID(adapterID) == nil, "invalid adapter ID")
	require(adapter != nil, "adapter cannot be nil")
	require(adapter.DEXName() != "", "adapter DEXName cannot be empty")
	require(adapter.VaultAddress().IsValid(), "adapter vault address invalid")
	pendingAdapters.Set(adapterID, adapter)
}

func ApproveAdapter(cur realm, adapterID string) {
	admin.AssertOwnedBy(cur.Previous().Address())
	val := pendingAdapters.Get(adapterID)
	require(val != nil, "no pending adapter found for ID: "+adapterID)
	adapter := val.(types.PositionAdapter)
	pendingAdapters.Remove(adapterID)
	registerAdapterInternal(adapterID, adapter)
}

func registerAdapterInternal(adapterID string, adapter types.PositionAdapter) {
	require(types.ValidateAdapterID(adapterID) == nil, "invalid adapter ID")
	require(adapter != nil, "adapter cannot be nil")
	require(adapter.DEXName() != "", "adapter DEXName cannot be empty")
	require(adapter.VaultAddress().IsValid(), "adapter vault address invalid")

	adapters.Set(adapterID, adapter)
	chain.Emit(
		EventAdapterRegistered,
		"adapterId", adapterID,
		"dexName", adapter.DEXName(),
		"collection", adapter.CollectionPath(),
		"vault", adapter.VaultAddress().String(),
	)
}

func SetProtocolFee(cur realm, feeUgnot int64, collector address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	require(feeUgnot >= 0 && feeUgnot <= MaxProtocolFeeUgnot, "protocol fee out of allowed bounds")
	require(collector.IsValid(), "invalid fee collector address")
	lockFeeUgnot = feeUgnot
	feeCollector = collector
}

func TransferAdmin(cur realm, newAdmin address) {
	err := admin.TransferOwnership(0, cur, newAdmin)
	require(err == nil, "failed to transfer admin")
}

func LockLPPosition(
	cur realm,
	adapterID string,
	tokenID string,
	unlockTimestamp int64,
	infiniteLock bool,
	cooldownSeconds int64,
	feeRecipient address,
	title string,
	description string,
) uint64 {
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(tokenID != "", "tokenID cannot be empty")
	require(types.ValidateText(title, description) == nil, "invalid title or description")

	collectProtocolFeeIfRequired(cur)

	adapter := mustGetAdapter(adapterID)
	now := time.Now().Unix()
	validateSchedule(now, unlockTimestamp, infiniteLock, cooldownSeconds)

	currentOwner, err := adapter.OwnerOf(tokenID)
	require(err == nil, "position NFT not found")
	require(currentOwner == caller, "caller is not the owner of this LP position NFT")

	err = adapter.TransferIn(cross(cur), caller, tokenID)
	require(err == nil, "failed to transfer LP position NFT (ensure VaultAddress is approved)")

	escrowOwner, err := adapter.OwnerOf(tokenID)
	require(err == nil && escrowOwner == adapter.VaultAddress(), "escrow custody verification failed")

	if feeRecipient == "" {
		feeRecipient = caller
	}
	require(feeRecipient.IsValid(), "invalid fee recipient address")

	meta := adapter.PositionInfo(tokenID)
	tokenName := meta.PoolName
	if tokenName == "" {
		tokenName = adapter.DEXName() + " LP #" + tokenID
	}
	if title == "" {
		title = tokenName + " Liquidity Lock"
	}

	effectiveUnlock := unlockTimestamp
	if infiniteLock {
		effectiveUnlock = 0
	} else {
		cooldownSeconds = 0
	}

	l := &Lock{
		ID:              allocateLockID(),
		Kind:            types.AssetLPPosition,
		Owner:           caller,
		Creator:         caller,
		FeeRecipient:    feeRecipient,
		AdapterID:       adapterID,
		AssetPath:       adapter.CollectionPath(),
		TokenID:         tokenID,
		TokenName:       tokenName,
		TokenSymbol:     "LP-NFT",
		TokenDecimals:   0,
		Amount:          1,
		WithdrawnAmount: 0,
		CreatedAt:       now,
		StartTime:       now,
		CliffTime:       0,
		UnlockAt:        effectiveUnlock,
		IsVesting:       false,
		InfiniteLock:    infiniteLock,
		CooldownSeconds: cooldownSeconds,
		Title:           title,
		Description:     description,
	}

	storeLock(l)
	totalLPLocks++

	chain.Emit(
		EventLockCreated,
		"lockId", strconv.FormatUint(l.ID, 10),
		"kind", string(l.Kind),
		"owner", l.Owner.String(),
		"adapter", adapterID,
		"asset", l.AssetPath,
		"tokenId", tokenID,
		"amount", "1",
		"unlockAt", strconv.FormatInt(l.UnlockAt, 10),
		"infinite", strconv.FormatBool(l.InfiniteLock),
	)

	return l.ID
}

func LockGRC20(
	cur realm,
	tokenKey string,
	amount int64,
	unlockTimestamp int64,
	isVesting bool,
	cliffTimestamp int64,
	infiniteLock bool,
	cooldownSeconds int64,
	beneficiary address,
	title string,
	description string,
) uint64 {
	token := grc20reg.MustGet(tokenKey)
	return lockGRC20Internal(
		cur, tokenKey, token, amount, unlockTimestamp, isVesting, cliffTimestamp,
		infiniteLock, cooldownSeconds, beneficiary, title, description,
	)
}

func lockGRC20Internal(
	cur realm,
	tokenKey string,
	token *grc20.Token,
	amount int64,
	unlockTimestamp int64,
	isVesting bool,
	cliffTimestamp int64,
	infiniteLock bool,
	cooldownSeconds int64,
	beneficiary address,
	title string,
	description string,
) uint64 {
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(amount > 0, "amount must be positive")
	require(types.ValidateText(title, description) == nil, "invalid title or description")

	collectProtocolFeeIfRequired(cur)

	now := time.Now().Unix()
	validateSchedule(now, unlockTimestamp, infiniteLock, cooldownSeconds)

	if infiniteLock {
		require(!isVesting, "infinite lock cannot be combined with linear vesting")
		cliffTimestamp = 0
		unlockTimestamp = 0
	} else {
		cooldownSeconds = 0
		if isVesting {
			if cliffTimestamp == 0 {
				cliffTimestamp = now
			}
			require(cliffTimestamp >= now && cliffTimestamp <= unlockTimestamp, "cliff must be between now and unlock time")
		} else {
			cliffTimestamp = 0
		}
	}

	if beneficiary == "" {
		beneficiary = caller
	}
	require(beneficiary.IsValid(), "invalid beneficiary address")

	curAddr := cur.Address()
	allowance := token.Allowance(caller, curAddr)
	require(allowance >= amount, "insufficient GRC20 allowance for AstroLock realm")

	teller := token.RealmTeller(0, cur)
	beforeBal := token.BalanceOf(curAddr)
	err := teller.TransferFrom(0, cur, caller, curAddr, amount)
	require(err == nil, "GRC20 TransferFrom failed")
	afterBal := token.BalanceOf(curAddr)
	received := overflow.Sub64p(afterBal, beforeBal)
	require(received > 0, "zero tokens received")

	if title == "" {
		title = token.GetName() + " (" + token.GetSymbol() + ") Lock"
	}

	l := &Lock{
		ID:              allocateLockID(),
		Kind:            types.AssetGRC20,
		Owner:           beneficiary,
		Creator:         caller,
		FeeRecipient:    beneficiary,
		AssetPath:       tokenKey,
		TokenName:       token.GetName(),
		TokenSymbol:     token.GetSymbol(),
		TokenDecimals:   token.GetDecimals(),
		Amount:          received,
		WithdrawnAmount: 0,
		CreatedAt:       now,
		StartTime:       now,
		CliffTime:       cliffTimestamp,
		UnlockAt:        unlockTimestamp,
		IsVesting:       isVesting,
		InfiniteLock:    infiniteLock,
		CooldownSeconds: cooldownSeconds,
		Title:           title,
		Description:     description,
		grc20Token:      token,
	}

	storeLock(l)
	totalGRC20Locks++

	chain.Emit(
		EventLockCreated,
		"lockId", strconv.FormatUint(l.ID, 10),
		"kind", string(l.Kind),
		"owner", l.Owner.String(),
		"asset", l.AssetPath,
		"symbol", l.TokenSymbol,
		"amount", strconv.FormatInt(l.Amount, 10),
		"unlockAt", strconv.FormatInt(l.UnlockAt, 10),
		"vesting", strconv.FormatBool(l.IsVesting),
		"infinite", strconv.FormatBool(l.InfiniteLock),
	)

	return l.ID
}

func LockCoin(
	cur realm,
	unlockTimestamp int64,
	isVesting bool,
	cliffTimestamp int64,
	infiniteLock bool,
	cooldownSeconds int64,
	beneficiary address,
	title string,
	description string,
) uint64 {
	require(cur.Previous().IsUserCall(), "LockCoin only accepts direct user calls (MsgCall)")
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(types.ValidateText(title, description) == nil, "invalid title or description")

	sent := unsafe.OriginSend()
	require(len(sent) == 1, "send exactly one native coin denom per LockCoin call")
	coin := sent[0]
	require(coin.Amount > 0, "coin amount must be positive")

	lockedAmount := coin.Amount
	if lockFeeUgnot > 0 {
		require(coin.Denom == "ugnot", "protocol fee requires ugnot")
		require(coin.Amount > lockFeeUgnot, "sent ugnot must exceed protocol fee")
		lockedAmount = overflow.Sub64p(coin.Amount, lockFeeUgnot)
		sendProtocolFee(cur, lockFeeUgnot)
	}

	now := time.Now().Unix()
	validateSchedule(now, unlockTimestamp, infiniteLock, cooldownSeconds)

	if infiniteLock {
		require(!isVesting, "infinite lock cannot be combined with linear vesting")
		cliffTimestamp = 0
		unlockTimestamp = 0
	} else {
		cooldownSeconds = 0
		if isVesting {
			if cliffTimestamp == 0 {
				cliffTimestamp = now
			}
			require(cliffTimestamp >= now && cliffTimestamp <= unlockTimestamp, "cliff must be between now and unlock time")
		} else {
			cliffTimestamp = 0
		}
	}

	if beneficiary == "" {
		beneficiary = caller
	}
	require(beneficiary.IsValid(), "invalid beneficiary address")

	decimals := 6
	displayName := "Native Coin (" + coin.Denom + ")"
	displaySymbol := coin.Denom
	if coin.Denom == "ugnot" {
		displayName = "Gno.land Native Token"
		displaySymbol = "GNOT"
	}
	if title == "" {
		title = displaySymbol + " Vault Lock"
	}

	l := &Lock{
		ID:              allocateLockID(),
		Kind:            types.AssetCoin,
		Owner:           beneficiary,
		Creator:         caller,
		FeeRecipient:    beneficiary,
		AssetPath:       coin.Denom,
		TokenName:       displayName,
		TokenSymbol:     displaySymbol,
		TokenDecimals:   decimals,
		Amount:          lockedAmount,
		WithdrawnAmount: 0,
		CreatedAt:       now,
		StartTime:       now,
		CliffTime:       cliffTimestamp,
		UnlockAt:        unlockTimestamp,
		IsVesting:       isVesting,
		InfiniteLock:    infiniteLock,
		CooldownSeconds: cooldownSeconds,
		Title:           title,
		Description:     description,
	}

	storeLock(l)
	totalCoinLocks++

	chain.Emit(
		EventLockCreated,
		"lockId", strconv.FormatUint(l.ID, 10),
		"kind", string(l.Kind),
		"owner", l.Owner.String(),
		"asset", l.AssetPath,
		"amount", strconv.FormatInt(l.Amount, 10),
		"unlockAt", strconv.FormatInt(l.UnlockAt, 10),
		"infinite", strconv.FormatBool(l.InfiniteLock),
	)

	return l.ID
}

func (l *Lock) StatusAt(now int64) types.LockStatus {
	if l.Withdrawn {
		return types.StatusWithdrawn
	}
	if l.InfiniteLock {
		if l.CooldownTriggeredAt == 0 {
			return types.StatusInfinite
		}
		if now < l.UnlockAt {
			return types.StatusCooldown
		}
		return types.StatusUnlockable
	}
	if now >= l.UnlockAt {
		return types.StatusUnlockable
	}
	return types.StatusLocked
}

func (l *Lock) VestedAmountAt(now int64) int64 {
	if l.Withdrawn {
		return l.Amount
	}
	if l.InfiniteLock {
		if l.CooldownTriggeredAt == 0 || now < l.UnlockAt {
			return 0
		}
		return l.Amount
	}
	if !l.IsVesting {
		if now >= l.UnlockAt {
			return l.Amount
		}
		return 0
	}
	if now < l.CliffTime {
		return 0
	}
	if now >= l.UnlockAt {
		return l.Amount
	}
	duration := l.UnlockAt - l.StartTime
	if duration <= 0 {
		return l.Amount
	}
	elapsed := now - l.StartTime
	if elapsed <= 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(l.Amount), uint64(elapsed))
	q, _ := bits.Div64(hi, lo, uint64(duration))
	return int64(q)
}

func (l *Lock) ClaimableAmountAt(now int64) int64 {
	if l.Withdrawn {
		return 0
	}
	vested := l.VestedAmountAt(now)
	if vested <= l.WithdrawnAmount {
		return 0
	}
	return vested - l.WithdrawnAmount
}

func (l *Lock) RemainingAmount() int64 {
	if l.Withdrawn || l.WithdrawnAmount >= l.Amount {
		return 0
	}
	return l.Amount - l.WithdrawnAmount
}

func allocateLockID() uint64 {
	nextLockID++
	return nextLockID
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	const zeros = "00000000000000000000"
	return zeros[:20-len(s)] + s
}

func storeLock(l *Lock) {
	key := padID(l.ID)
	locks.Set(key, l)
	ownerLocks.Set(ownerIndexKey(l.Owner, l.ID), l.ID)
	assetLocks.Set(assetIndexKey(l.AssetPath, l.ID), l.ID)
	totalLocksCreated++
	totalActiveLocks++
}

func ownerIndexKey(owner address, id uint64) string {
	return owner.String() + ":" + padID(id)
}

func assetIndexKey(assetPath string, id uint64) string {
	return assetPath + ":" + padID(id)
}

func mustGetLock(id uint64) *Lock {
	val := locks.Get(padID(id))
	if val == nil {
		panic(ufmt.Sprintf("lock #%d not found", id))
	}
	return val.(*Lock)
}

func mustGetAdapter(adapterID string) types.PositionAdapter {
	val := adapters.Get(adapterID)
	if val == nil {
		panic("DEX adapter not registered: " + adapterID)
	}
	return val.(types.PositionAdapter)
}

func validateSchedule(now, unlockTimestamp int64, infiniteLock bool, cooldownSeconds int64) {
	if infiniteLock {
		require(
			cooldownSeconds >= types.MinCooldownSecs && cooldownSeconds <= types.MaxCooldownSecs,
			"cooldown must be between 1 hour and 365 days",
		)
		return
	}
	require(unlockTimestamp > now, "unlock timestamp must be in the future")
	require(unlockTimestamp-now <= types.MaxDurationSecs, "lock duration exceeds maximum (100 years)")
}

func collectProtocolFeeIfRequired(cur realm) {
	if lockFeeUgnot <= 0 {
		return
	}
	require(cur.Previous().IsUserCall(), "protocol fee requires direct user call")
	sent := unsafe.OriginSend()
	paid := sent.AmountOf("ugnot")
	require(paid >= lockFeeUgnot, "insufficient ugnot sent for protocol fee")
	sendProtocolFee(cur, lockFeeUgnot)
}

func sendProtocolFee(cur realm, amount int64) {
	if amount <= 0 || !feeCollector.IsValid() {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), feeCollector, chain.Coins{{Denom: "ugnot", Amount: amount}})
	totalProtocolFeesUgnot = overflow.Add64p(totalProtocolFeesUgnot, amount)
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}
