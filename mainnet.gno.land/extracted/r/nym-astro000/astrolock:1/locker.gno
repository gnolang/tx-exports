// Package astrolock implements AstroLock on Gno.land Mainnet (gnoland-1):
// a trustless, non-custodial Liquidity Pool (GRC-721 LP NFT + GRC-20 LP) & Token Locker.
//
// Core security guarantees (V2):
//   - Zero admin backdoor: even the realm admin CANNOT unlock, shorten, or withdraw user locks.
//   - Immutable write-once adapter registry & per-lock adapter binding.
//   - Strictly monotonic unlock times & perpetual lock with mandatory public cooldown.
//   - Auto-flush LP swap fees to FeeRecipient on Withdraw & SetFeeRecipient, plus
//     WithdrawWithoutFeeClaim rescue path if external DEX fee collection is halted.
//   - 2-step admin handover (ProposeAdminTransfer -> AcceptAdminTransfer).
// Mainnet release: gnoland-1 / nym-astro000 (V2).
package astrolock

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math/bits"
	"math/overflow"
	"strconv"
	"strings"
	"time"

	types "gno.land/p/nym-astro000/astrolock_types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	MaxProtocolFeeUgnot int64 = 10_000_000
	MaxPendingAdapters  int   = 32

	EventLockCreated            = "AstroLockCreated"
	EventLockExtended           = "AstroLockExtended"
	EventLockAmountAdded        = "AstroLockAmountAdded"
	EventLockSplit              = "AstroLockSplit"
	EventLockOwnershipTransfer  = "AstroLockOwnershipTransfer"
	EventLockOwnershipProposed  = "AstroLockOwnershipProposed"
	EventLockOwnershipCancelled = "AstroLockOwnershipCancelled"
	EventLockFeeRecipientSet    = "AstroLockFeeRecipientSet"
	EventLPFeesCollected        = "AstroLockLPFeesCollected"
	EventInfiniteConverted      = "AstroLockInfiniteConverted"
	EventInfiniteTriggered      = "AstroLockInfiniteTriggered"
	EventInfiniteCancelled      = "AstroLockInfiniteCancelled"
	EventLockWithdrawn          = "AstroLockWithdrawn"
	EventLockMetadataUpdated    = "AstroLockMetadataUpdated"
	EventAdapterProposed        = "AstroLockAdapterProposed"
	EventAdapterRegistered      = "AstroLockAdapterRegistered"
	EventAdapterRejected        = "AstroLockAdapterRejected"
	EventProtocolFeeUpdated     = "AstroLockProtocolFeeUpdated"
	EventAdminTransferProposed  = "AstroLockAdminTransferProposed"
	EventAdminTransferAccepted  = "AstroLockAdminTransferAccepted"
	EventAdminTransferCancelled = "AstroLockAdminTransferCancelled"
)

type pendingAdapterRecord struct {
	adapterID      string
	dexName        string
	collectionPath string
	vaultAddr      address
	proposer       address
	adapter        types.PositionAdapter
}

type Lock struct {
	ID           uint64
	Kind         types.AssetKind
	Owner        address
	Creator      address
	FeeRecipient address
	pendingOwner address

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

	grc20Token       *grc20.Token
	adapter          types.PositionAdapter
	positionSnapshot types.PositionMeta
}

var (
	admin        *ownable.Ownable
	pendingAdmin address
	feeCollector address
	lockFeeUgnot int64
	realmPkgPath string
	realmAddr    address

	nextLockID        uint64
	locks             avl.Tree
	ownerLocks        avl.Tree
	assetLocks        avl.Tree
	adapters          avl.Tree
	pendingAdapters   avl.Tree
	activeLPPositions avl.Tree
	reentrancyLocked  bool

	totalLocksCreated      uint64
	totalActiveLocks       uint64
	activeLPLocks          uint64
	activeGRC20Locks       uint64
	activeCoinLocks        uint64
	activeInfiniteLocks    uint64
	totalLPLocks           uint64
	totalGRC20Locks        uint64
	totalCoinLocks         uint64
	totalFeesClaimedCount  uint64
	totalProtocolFeesUgnot int64
)

func init(cur realm) {
	realmPkgPath = cur.PkgPath()
	realmAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		// In `gno test`, package init runs before testing.SetRealm sets an EOA caller.
		// Bind to realmAddr (no EOA private key exists) rather than any hard-coded address.
		deployer = realmAddr
	}
	require(deployer.IsValid(), "invalid deployer address")
	admin = ownable.NewWithAddress(deployer)
	feeCollector = deployer
	lockFeeUgnot = 0
}

// RegisterAdapter registers a trusted DEX PositionAdapter directly (admin-only, write-once).
func RegisterAdapter(cur realm, adapterID string, adapter types.PositionAdapter) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	registerAdapterInternal(adapterID, adapter)
}

// ProposeAdapter allows a DEX adapter realm to submit itself for activation.
func ProposeAdapter(cur realm, adapterID string, adapter types.PositionAdapter) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	require(types.ValidateAdapterID(adapterID) == nil, "invalid adapter ID")
	require(adapter != nil, "adapter cannot be nil")
	require(!adapters.Has(adapterID), "adapterID already registered; use a versioned ID")
	require(pendingAdapters.Size() < MaxPendingAdapters, "pending adapters queue is full")

	dexName := adapter.DEXName()
	coll := adapter.CollectionPath()
	vault := adapter.VaultAddress()
	require(dexName != "" && len(dexName) <= 80, "invalid adapter DEXName")
	require(coll != "" && len(coll) <= 160, "invalid adapter CollectionPath")
	require(vault.IsValid() && vault != realmAddr, "invalid adapter vault address")
	require(caller == vault || admin.OwnedBy(caller), "only adapter realm or admin can propose")

	key := pendingAdapterKey(adapterID, vault)
	require(!pendingAdapters.Has(key), "pending adapter already exists for ID and vault")

	rec := &pendingAdapterRecord{
		adapterID:      adapterID,
		dexName:        dexName,
		collectionPath: coll,
		vaultAddr:      vault,
		proposer:       caller,
		adapter:        adapter,
	}
	pendingAdapters.Set(key, rec)

	chain.Emit(
		EventAdapterProposed,
		"adapterId", adapterID,
		"dexName", dexName,
		"collection", coll,
		"vault", vault.String(),
		"proposer", caller.String(),
	)
}

// ApproveAdapter activates a proposed DEX PositionAdapter with explicit identity pinning.
func ApproveAdapter(cur realm, adapterID string, expectedVault address, expectedCollection string) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	require(expectedVault.IsValid(), "invalid expected vault address")

	key := pendingAdapterKey(adapterID, expectedVault)
	val := pendingAdapters.Get(key)
	require(val != nil, "no pending adapter found for ID and vault")
	rec := val.(*pendingAdapterRecord)
	require(rec.vaultAddr == expectedVault, "vault address mismatch")
	require(rec.collectionPath == expectedCollection, "collection path mismatch")

	pendingAdapters.Remove(key)
	registerAdapterInternal(adapterID, rec.adapter)
}

// RejectAdapter removes a pending adapter proposal (admin-only).
func RejectAdapter(cur realm, adapterID string, vaultAddr address) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	require(vaultAddr.IsValid(), "invalid vault address")

	key := pendingAdapterKey(adapterID, vaultAddr)
	val := pendingAdapters.Get(key)
	require(val != nil, "pending adapter not found")
	pendingAdapters.Remove(key)

	chain.Emit(
		EventAdapterRejected,
		"adapterId", adapterID,
		"vault", vaultAddr.String(),
	)
}

func registerAdapterInternal(adapterID string, adapter types.PositionAdapter) {
	require(types.ValidateAdapterID(adapterID) == nil, "invalid adapter ID")
	require(adapter != nil, "adapter cannot be nil")
	require(!adapters.Has(adapterID), "adapterID already registered and immutable; use a versioned ID")

	dexName := adapter.DEXName()
	coll := adapter.CollectionPath()
	vault := adapter.VaultAddress()
	require(dexName != "" && len(dexName) <= 80, "adapter DEXName invalid")
	require(coll != "" && len(coll) <= 160, "adapter CollectionPath invalid")
	require(vault.IsValid() && vault != realmAddr, "adapter vault address invalid")

	adapters.Set(adapterID, adapter)
	chain.Emit(
		EventAdapterRegistered,
		"adapterId", adapterID,
		"dexName", dexName,
		"collection", coll,
		"vault", vault.String(),
	)
}

// SetProtocolFee configures the optional flat lock creation fee in ugnot (capped at 10 GNOT).
func SetProtocolFee(cur realm, feeUgnot int64, collector address) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	require(feeUgnot >= 0 && feeUgnot <= MaxProtocolFeeUgnot, "protocol fee out of allowed bounds")
	require(collector.IsValid() && collector != realmAddr, "invalid fee collector address")
	lockFeeUgnot = feeUgnot
	feeCollector = collector

	chain.Emit(
		EventProtocolFeeUpdated,
		"feeUgnot", strconv.FormatInt(feeUgnot, 10),
		"collector", collector.String(),
	)
}

// ProposeAdminTransfer initiates a 2-step admin handover.
func ProposeAdminTransfer(cur realm, newAdmin address) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	require(newAdmin.IsValid() && newAdmin != realmAddr, "invalid proposed admin address")
	require(!admin.OwnedBy(newAdmin), "new admin must differ from current admin")
	pendingAdmin = newAdmin

	chain.Emit(
		EventAdminTransferProposed,
		"from", admin.Owner().String(),
		"to", newAdmin.String(),
	)
}

// AcceptAdminTransfer completes a 2-step admin handover (must be called by pendingAdmin).
func AcceptAdminTransfer(cur realm) {
	requireNoOriginSend()
	caller := cur.Previous().Address()
	require(pendingAdmin.IsValid() && caller == pendingAdmin, "unauthorized: caller is not pending admin")
	prev := admin.Owner()
	admin = ownable.NewWithAddress(caller)
	pendingAdmin = ""

	chain.Emit(
		EventAdminTransferAccepted,
		"from", prev.String(),
		"to", caller.String(),
	)
}

// CancelAdminTransfer cancels a pending admin handover.
func CancelAdminTransfer(cur realm) {
	requireNoOriginSend()
	admin.AssertOwnedBy(cur.Previous().Address())
	require(pendingAdmin != "", "no pending admin transfer")
	cancelled := pendingAdmin
	pendingAdmin = ""

	chain.Emit(
		EventAdminTransferCancelled,
		"cancelled", cancelled.String(),
	)
}

// LockLPPosition locks a non-empty, non-burned DEX LP Position NFT into the registered
// DEX adapter vault under AstroLock's immutable time-lock rules.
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
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(tokenID != "" && !strings.Contains(tokenID, ":"), "invalid tokenID")
	require(types.ValidateText(title, description) == nil, "invalid title or description")

	collectProtocolFeeIfRequired(cur)

	adapter := mustGetAdapter(adapterID)
	vaultAddr := adapter.VaultAddress()
	require(caller != vaultAddr && caller != realmAddr, "caller cannot be vault or locker address")

	lpKey := lpPositionKey(adapterID, tokenID)
	require(!activeLPPositions.Has(lpKey), "LP position is already actively locked")

	now := time.Now().Unix()
	validateSchedule(now, unlockTimestamp, infiniteLock, cooldownSeconds)

	if feeRecipient == "" {
		feeRecipient = caller
	}
	require(
		feeRecipient.IsValid() && feeRecipient != realmAddr && feeRecipient != vaultAddr,
		"invalid fee recipient address",
	)

	currentOwner, err := adapter.OwnerOf(tokenID)
	require(err == nil, "position NFT not found")
	require(currentOwner == caller, "caller is not the owner of this LP position NFT")

	meta := adapter.PositionInfo(tokenID)
	require(!meta.Burned, "cannot lock a burned LP position NFT")
	require(isPositiveDecimalString(meta.Liquidity), "cannot lock an empty LP position (liquidity must be > 0)")

	err = adapter.TransferIn(cross(cur), caller, tokenID)
	require(err == nil, "failed to transfer LP position NFT (ensure VaultAddress is approved)")

	escrowOwner, err := adapter.OwnerOf(tokenID)
	require(err == nil && escrowOwner == vaultAddr, "escrow custody verification failed")

	tokenName := meta.PoolName
	if tokenName == "" {
		tokenName = adapter.DEXName() + " LP #" + tokenID
	}
	if title == "" {
		title = types.TruncateTitle(tokenName + " Liquidity Lock")
	}

	effectiveUnlock := unlockTimestamp
	if infiniteLock {
		effectiveUnlock = 0
	} else {
		cooldownSeconds = 0
	}

	l := &Lock{
		ID:               allocateLockID(),
		Kind:             types.AssetLPPosition,
		Owner:            caller,
		Creator:          caller,
		FeeRecipient:     feeRecipient,
		AdapterID:        adapterID,
		AssetPath:        adapter.CollectionPath(),
		TokenID:          tokenID,
		TokenName:        tokenName,
		TokenSymbol:      "LP-NFT",
		TokenDecimals:    0,
		Amount:           1,
		WithdrawnAmount:  0,
		CreatedAt:        now,
		StartTime:        now,
		CliffTime:        0,
		UnlockAt:         effectiveUnlock,
		IsVesting:        false,
		InfiniteLock:     infiniteLock,
		CooldownSeconds:  cooldownSeconds,
		Title:            title,
		Description:      description,
		adapter:          adapter,
		positionSnapshot: meta,
	}

	storeLock(l)
	activeLPPositions.Set(lpKey, l.ID)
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

// LockGRC20 locks fungible GRC-20 tokens registered in gno.land/r/nt/grc20reg/v0.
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
	require(tokenKey != "" && !strings.Contains(tokenKey, ":"), "invalid tokenKey")
	token := grc20reg.MustGet(tokenKey)
	return lockGRC20Internal(
		cur,
		tokenKey,
		token,
		amount,
		unlockTimestamp,
		isVesting,
		cliffTimestamp,
		infiniteLock,
		cooldownSeconds,
		beneficiary,
		title,
		description,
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
	enterNonReentrant()
	defer exitNonReentrant()

	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(token != nil, "token cannot be nil")
	require(tokenKey != "" && !strings.Contains(tokenKey, ":"), "invalid tokenKey")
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
	require(beneficiary.IsValid() && beneficiary != realmAddr, "invalid beneficiary address")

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
		title = types.TruncateTitle(token.GetName() + " (" + token.GetSymbol() + ") Lock")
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

// LockCoin locks native Gno.land bank coins (ugnot or IBC denoms) sent with the transaction.
// Validates schedule, beneficiary, and sent coins BEFORE collecting protocol fees or refunding excess.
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
	enterNonReentrant()
	defer exitNonReentrant()

	require(cur.Previous().IsUserCall(), "LockCoin only accepts direct user calls (MsgCall)")
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(types.ValidateText(title, description) == nil, "invalid title or description")

	if beneficiary == "" {
		beneficiary = caller
	}
	require(beneficiary.IsValid() && beneficiary != realmAddr, "invalid beneficiary address")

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

	sent := unsafe.OriginSend()
	var coin chain.Coin
	if lockFeeUgnot > 0 {
		if len(sent) == 1 {
			c := sent[0]
			require(c.Denom == "ugnot", "protocol fee requires ugnot")
			require(c.Amount > lockFeeUgnot, "sent ugnot must exceed protocol fee")
			coin = chain.Coin{Denom: "ugnot", Amount: overflow.Sub64p(c.Amount, lockFeeUgnot)}
			require(coin.Amount > 0, "coin amount must be positive")
			require(!strings.Contains(coin.Denom, ":"), "invalid coin denom")
			sendProtocolFee(cur, lockFeeUgnot)
		} else if len(sent) == 2 {
			var feeCoin, lockCoin chain.Coin
			foundFee := false
			for _, c := range sent {
				require(c.Amount > 0, "coin amount must be positive")
				if c.Denom == "ugnot" && !foundFee {
					feeCoin = c
					foundFee = true
				} else {
					lockCoin = c
				}
			}
			require(foundFee && lockCoin.Denom != "" && lockCoin.Denom != "ugnot", "send ugnot protocol fee plus one non-ugnot coin")
			require(feeCoin.Amount >= lockFeeUgnot, "insufficient ugnot sent for protocol fee")
			coin = lockCoin
			require(coin.Amount > 0, "coin amount must be positive")
			require(!strings.Contains(coin.Denom, ":"), "invalid coin denom")
			sendProtocolFee(cur, lockFeeUgnot)
			if excess := feeCoin.Amount - lockFeeUgnot; excess > 0 {
				b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
				b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: excess}})
			}
		} else {
			panic("send 1 coin (ugnot) or 2 coins (ugnot fee + non-ugnot coin)")
		}
	} else {
		require(len(sent) == 1, "send exactly one native coin denom per LockCoin call")
		coin = sent[0]
		require(coin.Amount > 0, "coin amount must be positive")
		require(!strings.Contains(coin.Denom, ":"), "invalid coin denom")
	}

	lockedAmount := coin.Amount

	decimals := 0
	displayName := "Native Coin (" + coin.Denom + ")"
	displaySymbol := coin.Denom
	if coin.Denom == "ugnot" {
		decimals = 6
		displayName = "Gno.land Native Token"
		displaySymbol = "GNOT"
	}
	if title == "" {
		title = types.TruncateTitle(displaySymbol + " Vault Lock")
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
		if l.WithdrawnAmount > 0 {
			return l.WithdrawnAmount
		}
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
		if l.WithdrawnAmount > 0 {
			return l.WithdrawnAmount
		}
		return 0
	}
	hi, lo := bits.Mul64(uint64(l.Amount), uint64(elapsed))
	q, _ := bits.Div64(hi, lo, uint64(duration))
	vested := int64(q)
	if vested < l.WithdrawnAmount {
		return l.WithdrawnAmount
	}
	return vested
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

func (l *Lock) resolvedAdapter() types.PositionAdapter {
	if l.adapter != nil {
		return l.adapter
	}
	return mustGetAdapter(l.AdapterID)
}

func enterNonReentrant() {
	require(!reentrancyLocked, "reentrant call rejected")
	reentrancyLocked = true
}

func exitNonReentrant() {
	reentrancyLocked = false
}

func requireNoOriginSend() {
	require(len(unsafe.OriginSend()) == 0, "native coins not accepted by this function")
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
	switch l.Kind {
	case types.AssetLPPosition:
		activeLPLocks++
	case types.AssetGRC20:
		activeGRC20Locks++
	case types.AssetCoin:
		activeCoinLocks++
	}
	if l.InfiniteLock && l.CooldownTriggeredAt == 0 {
		activeInfiniteLocks++
	}
}

func decrementActiveCountersOnWithdraw(l *Lock) {
	if totalActiveLocks > 0 {
		totalActiveLocks--
	}
	if l.InfiniteLock && l.CooldownTriggeredAt == 0 && activeInfiniteLocks > 0 {
		activeInfiniteLocks--
	}
	switch l.Kind {
	case types.AssetLPPosition:
		if activeLPLocks > 0 {
			activeLPLocks--
		}
		activeLPPositions.Remove(lpPositionKey(l.AdapterID, l.TokenID))
	case types.AssetGRC20:
		if activeGRC20Locks > 0 {
			activeGRC20Locks--
		}
	case types.AssetCoin:
		if activeCoinLocks > 0 {
			activeCoinLocks--
		}
	}
}

func ownerIndexKey(owner address, id uint64) string { return owner.String() + ":" + padID(id) }
func assetIndexKey(assetPath string, id uint64) string { return assetPath + ":" + padID(id) }
func lpPositionKey(adapterID, tokenID string) string { return adapterID + ":" + tokenID }
func pendingAdapterKey(adapterID string, vault address) string {
	return adapterID + ":" + vault.String()
}

func isPositiveDecimalString(s string) bool {
	if s == "" {
		return false
	}
	nonZero := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return false
		}
		if c != '0' {
			nonZero = true
		}
	}
	return nonZero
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
	sent := unsafe.OriginSend()
	if lockFeeUgnot <= 0 {
		require(len(sent) == 0, "protocol fee is zero; do not send native coins")
		return
	}
	require(cur.Previous().IsUserCall(), "protocol fee requires direct user call")
	require(len(sent) == 1 && sent[0].Denom == "ugnot", "protocol fee requires single ugnot send")
	paid := sent[0].Amount
	require(paid >= lockFeeUgnot, "insufficient ugnot sent for protocol fee")
	sendProtocolFee(cur, lockFeeUgnot)
	if excess := paid - lockFeeUgnot; excess > 0 {
		b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		b.SendCoins(cur.Address(), cur.Previous().Address(), chain.Coins{{Denom: "ugnot", Amount: excess}})
	}
}

func sendProtocolFee(cur realm, amount int64) {
	if amount <= 0 || !feeCollector.IsValid() {
		return
	}
	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), feeCollector, chain.Coins{{Denom: "ugnot", Amount: amount}})
	totalProtocolFeesUgnot = overflow.Add64p(totalProtocolFeesUgnot, amount)
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}
