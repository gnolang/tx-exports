// Package stability_pool implements isolated per-branch Stability Pools for aUSD
// using Liquity V2 O(1) P/S/B/Epoch/Scale accounting (gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/math).
//
// Design invariants:
//   - Strict branch isolation: Branch A's pool never offsets Branch B's debt or shares its collateral.
//   - DAG cleanliness: does not import cdp_engine; engineAddr is configured by admin.
//   - No admin backdoor: no function lets admin or guardian withdraw depositor principal,
//     liquidation collateral, or yield. Only empty-pool rounding dust and zero-deposit yield
//     are forwarded to protocolReserveAddr.
//   - Physical solvency: OffsetDebt and DistributeInterest verify on-chain coin/GRC-20
//     balances before crediting accumulators; CheckInvariants enforces full conservation.
package stability_pool

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// DefaultInitialAdmin is used when the deployer address is not a valid user address.
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	// DefaultMinDepositAusd prevents first-depositor inflation & dust locking (10 aUSD).
	DefaultMinDepositAusd uint64 = 10_000_000
	// maxInt64 bounds amounts passed to int64 coin/GRC-20 APIs.
	maxInt64 uint64 = 1<<63 - 1
)

// BranchSPState holds the isolated state of a single collateral branch's Stability Pool.
type BranchSPState struct {
	BranchID               string
	Kind                   types.BranchKind
	TokenRegistryKey       string
	CollateralDecimals     uint8
	MinDepositAusd         uint64
	WithdrawCooldownSec    int64
	State                  math.SPState
	EpochScaleToS          *avl.Tree // math.EpochScaleKey(epoch,scale) -> types_v2.U128
	EpochScaleToB          *avl.Tree // math.EpochScaleKey(epoch,scale) -> types_v2.U128
	TotalCollateralHeld    uint64    // collateral held for unclaimed depositor gains
	TotalYieldReserve      uint64    // aUSD yield held for unclaimed depositor gains
	ActiveDepositors       int       // open deposits across all epochs
	CurrentEpochDepositors int       // open deposits in State.Epoch
	CumulativeCollAdded    uint64
	CumulativeYield        uint64
	CumulativeDustAusd     uint64
	CreatedAt              int64
}

// InterestSyncer is registered by cdp_engine so SP deposits/exits settle
// continuous branch-level borrow interest before P/B snapshots are taken (ECON-06).
type InterestSyncer interface {
	SyncBranchInterest(cur realm, branchID string) uint64
}

var (
	selfAddr            address
	admin               address
	pendingAdmin        address
	guardian            address
	engineAddr          address
	protocolReserveAddr address
	paused              bool
	interestSyncer      InterestSyncer
	syncingInterest     bool

	pools    avl.Tree // branchID -> *BranchSPState
	deposits avl.Tree // branchID + ":" + user.String() -> *types.SPDeposit

	totalAusdDeposits     uint64
	totalUnclaimedYield   uint64
	totalSweptReserveAusd uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	protocolReserveAddr = deployer
}

// ---------------------------------------------------------------- access & helpers

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrEngine(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && (engineAddr == "" || caller != engineAddr) {
		panic(types.ErrUnauthorized)
	}
}

func assertEngine(cur realm) {
	if engineAddr == "" {
		panic(types.ErrEngineNotSet)
	}
	if cur.Previous().Address() != engineAddr {
		panic(types.ErrUnauthorized)
	}
}

func mustGetPool(branchID string) *BranchSPState {
	v := pools.Get(branchID)
	if v == nil {
		panic(types.ErrPoolNotFound)
	}
	return v.(*BranchSPState)
}

func syncBranchInterest(cur realm, pool *BranchSPState) {
	if interestSyncer == nil || syncingInterest {
		return
	}
	syncingInterest = true
	defer func() { syncingInterest = false }()
	spShare := interestSyncer.SyncBranchInterest(cross(cur), pool.BranchID)
	if spShare > 0 {
		applyDistributedInterest(cur, pool, spShare)
	}
}

func depositKey(branchID string, user address) string {
	return branchID + ":" + user.String()
}

func getDeposit(branchID string, user address) *types.SPDeposit {
	v := deposits.Get(depositKey(branchID, user))
	if v == nil {
		return nil
	}
	return v.(*types.SPDeposit)
}

func getSum(tree *avl.Tree, epoch, scale uint64) types_v2.U128 {
	v := tree.Get(math.EpochScaleKey(epoch, scale))
	if v == nil {
		return fp.U128Zero()
	}
	return v.(types_v2.U128)
}

func addSum(tree *avl.Tree, epoch, scale uint64, delta types_v2.U128) {
	if delta.IsZero() {
		return
	}
	key := math.EpochScaleKey(epoch, scale)
	curVal := getSum(tree, epoch, scale)
	nextVal, ok := fp.AddU128(curVal, delta)
	if !ok {
		panic(types.ErrOverflow)
	}
	tree.Set(key, nextVal)
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrOverflow)
	}
	return int64(v)
}

func totalCollateralHeldForAsset(kind types.BranchKind, tokenKey string) uint64 {
	var sum uint64
	pools.Iterate("", "", func(_ string, v any) bool {
		p := v.(*BranchSPState)
		if p.Kind == kind && p.TokenRegistryKey == tokenKey {
			var ok bool
			sum, ok = fp.AddU64(sum, p.TotalCollateralHeld)
			if !ok {
				panic(types.ErrOverflow)
			}
		}
		return false
	})
	return sum
}

func sendCollateral(cur realm, pool *BranchSPState, to address, amount uint64) {
	if amount == 0 {
		return
	}
	amt64 := mustInt64(amount)
	switch pool.Kind {
	case types.BranchNativeUgnot:
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: amt64}})
	case types.BranchBridgedGRC20:
		grc20reg.Transfer(0, cur, pool.TokenRegistryKey, to, amt64)
	default:
		panic(types.ErrInvalidConfig)
	}
}

func sendAusd(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	ausd.Transfer(cross(cur), to, mustInt64(amount))
}

func calcPosition(pool *BranchSPState, dep *types.SPDeposit) (comp, collGain, yieldGain uint64) {
	if dep == nil || dep.InitialAusd == 0 {
		return 0, 0, 0
	}
	snapP, ok := fp.U128ToU64(fp.MustParseU128(dep.SnapshotP))
	if !ok {
		panic(types.ErrInvariantViolation)
	}
	comp = math.SPCompoundedDeposit(dep.InitialAusd, snapP, dep.Epoch, dep.Scale, pool.State)

	sCur := getSum(pool.EpochScaleToS, dep.Epoch, dep.Scale)
	sNext := getSum(pool.EpochScaleToS, dep.Epoch, dep.Scale+1)
	collGain, ok = math.SPGain(dep.InitialAusd, snapP, fp.MustParseU128(dep.SnapshotS), sCur, sNext)
	if !ok {
		panic(types.ErrOverflow)
	}
	if collGain > pool.TotalCollateralHeld {
		panic(types.ErrInvariantViolation)
	}

	bCur := getSum(pool.EpochScaleToB, dep.Epoch, dep.Scale)
	bNext := getSum(pool.EpochScaleToB, dep.Epoch, dep.Scale+1)
	yieldGain, ok = math.SPGain(dep.InitialAusd, snapP, fp.MustParseU128(dep.SnapshotB), bCur, bNext)
	if !ok {
		panic(types.ErrOverflow)
	}
	if yieldGain > pool.TotalYieldReserve {
		panic(types.ErrInvariantViolation)
	}
	return comp, collGain, yieldGain
}

func saveDepositSnapshot(pool *BranchSPState, user address, initial uint64, now, lastDepositTime int64) {
	e := pool.State.Epoch
	sc := pool.State.Scale
	dep := types.NewSPDeposit(
		user,
		initial,
		fp.U128String(fp.U128From64(pool.State.P)),
		fp.U128String(getSum(pool.EpochScaleToS, e, sc)),
		fp.U128String(getSum(pool.EpochScaleToB, e, sc)),
		e,
		sc,
		now,
	)
	dep.LastDepositTime = lastDepositTime
	deposits.Set(depositKey(pool.BranchID, user), &dep)
}

// sweepEmptyPool removes residual rounding dust when no depositors remain in the current
// epoch (principal dust) or in any epoch (principal + yield + collateral dust), defeating
// GNO-H4 phantom-share / dust-lockup attacks without ever touching unclaimed prior-epoch gains.
func sweepEmptyPool(cur realm, pool *BranchSPState) {
	if pool.CurrentEpochDepositors > 0 {
		return
	}
	var ausdDust uint64
	var collDust uint64

	// Principal rounding dust from the now-empty current epoch is always safe to sweep.
	if pool.State.TotalDeposits > 0 {
		principalDust := pool.State.TotalDeposits
		totalAusdDeposits = fp.SatSubU64(totalAusdDeposits, principalDust)
		ausdDust = principalDust
		pool.State.TotalDeposits = 0
		pool.State.Epoch++
		pool.State.Scale = 0
		pool.State.P = fp.AccScale
		pool.State.LastCollError = 0
		pool.State.LastDebtError = 0
		pool.State.LastYieldError = 0
	} else if pool.ActiveDepositors == 0 {
		// Reset accumulator errors & epoch cleanly once all depositors have exited.
		pool.State.Scale = 0
		pool.State.P = fp.AccScale
		pool.State.LastCollError = 0
		pool.State.LastDebtError = 0
		pool.State.LastYieldError = 0
	}

	// Only sweep unclaimed yield & collateral dust when ZERO depositors exist across all epochs.
	if pool.ActiveDepositors == 0 {
		if pool.TotalYieldReserve > 0 {
			var ok bool
			ausdDust, ok = fp.AddU64(ausdDust, pool.TotalYieldReserve)
			if !ok {
				panic(types.ErrOverflow)
			}
			totalUnclaimedYield = fp.SatSubU64(totalUnclaimedYield, pool.TotalYieldReserve)
			pool.TotalYieldReserve = 0
		}
		if pool.TotalCollateralHeld > 0 {
			collDust = pool.TotalCollateralHeld
			pool.TotalCollateralHeld = 0
		}
	}

	if ausdDust > 0 {
		var ok bool
		pool.CumulativeDustAusd, ok = fp.AddU64(pool.CumulativeDustAusd, ausdDust)
		if !ok {
			panic(types.ErrOverflow)
		}
		totalSweptReserveAusd, ok = fp.AddU64(totalSweptReserveAusd, ausdDust)
		if !ok {
			panic(types.ErrOverflow)
		}
		sendAusd(cur, protocolReserveAddr, ausdDust)
	}
	if collDust > 0 {
		sendCollateral(cur, pool, protocolReserveAddr, collDust)
	}
	if ausdDust > 0 || collDust > 0 {
		chain.Emit(
			"SPEmptyPoolSwept",
			"branch_id", pool.BranchID,
			"ausd_dust", strconv.FormatUint(ausdDust, 10),
			"coll_dust", strconv.FormatUint(collDust, 10),
			"reserve", protocolReserveAddr.String(),
		)
	}
}

// ---------------------------------------------------------------- configuration & governance

// RegisterPool creates an isolated Stability Pool for branchID (admin or engine).
func RegisterPool(
	cur realm,
	branchID string,
	kind types.BranchKind,
	tokenRegistryKey string,
	collateralDecimals uint8,
	minDepositAusd uint64,
) {
	assertAdminOrEngine(cur)
	if branchID == "" || len(branchID) > 32 || strings.Contains(branchID, ":") || !kind.IsValid() || collateralDecimals > types.MaxCollateralDecimals {
		panic(types.ErrInvalidConfig)
	}
	if pools.Has(branchID) {
		panic(types.ErrPoolExists)
	}
	switch kind {
	case types.BranchNativeUgnot:
		if tokenRegistryKey != "" {
			panic(types.ErrInvalidConfig)
		}
	case types.BranchBridgedGRC20:
		if tokenRegistryKey == "" || grc20reg.Get(tokenRegistryKey) == nil {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}
	if minDepositAusd == 0 {
		minDepositAusd = DefaultMinDepositAusd
	}
	if minDepositAusd > maxInt64 {
		panic(types.ErrInvalidConfig)
	}
	pool := &BranchSPState{
		BranchID:            branchID,
		Kind:                kind,
		TokenRegistryKey:    tokenRegistryKey,
		CollateralDecimals:  collateralDecimals,
		MinDepositAusd:      minDepositAusd,
		WithdrawCooldownSec: types.DefaultSPWithdrawCooldownSec,
		State:               math.NewSPState(),
		EpochScaleToS:       avl.NewTree(),
		EpochScaleToB:       avl.NewTree(),
		CreatedAt:           time.Now().Unix(),
	}
	pools.Set(branchID, pool)
	chain.Emit(
		"SPPoolRegistered",
		"branch_id", branchID,
		"kind", string(kind),
		"min_deposit_ausd", strconv.FormatUint(minDepositAusd, 10),
	)
}

// SetEngineAddress configures the cdp_engine realm authorized to call OffsetDebt and DistributeInterest.
func SetEngineAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	engineAddr = addr
	chain.Emit("SPEngineAddressSet", "engine", addr.String())
}

// SetInterestSyncer registers the cdp_engine continuous interest sync hook (engine-only).
func SetInterestSyncer(cur realm, s InterestSyncer) {
	assertEngine(cur)
	interestSyncer = s
}

// HasInterestSyncer reports whether an InterestSyncer is registered.
func HasInterestSyncer() bool {
	return interestSyncer != nil
}

// SetProtocolReserve configures the address receiving empty-pool yield and dust.
func SetProtocolReserve(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	protocolReserveAddr = addr
	chain.Emit("SPProtocolReserveSet", "reserve", addr.String())
}

// SetMinDeposit updates the minimum deposit floor for branchID (admin only).
func SetMinDeposit(cur realm, branchID string, minDepositAusd uint64) {
	assertAdmin(cur)
	if minDepositAusd == 0 || minDepositAusd > maxInt64 {
		panic(types.ErrInvalidConfig)
	}
	pool := mustGetPool(branchID)
	pool.MinDepositAusd = minDepositAusd
	chain.Emit("SPMinDepositSet", "branch_id", branchID, "min_deposit_ausd", strconv.FormatUint(minDepositAusd, 10))
}

// SetWithdrawCooldown updates the anti-JIT withdrawal cooldown for branchID (admin only, 0..24h).
func SetWithdrawCooldown(cur realm, branchID string, cooldownSec int64) {
	assertAdmin(cur)
	if cooldownSec < 0 || cooldownSec > types.MaxSPWithdrawCooldownSec {
		panic(types.ErrInvalidConfig)
	}
	pool := mustGetPool(branchID)
	pool.WithdrawCooldownSec = cooldownSec
	chain.Emit("SPWithdrawCooldownSet", "branch_id", branchID, "cooldown_sec", strconv.FormatInt(cooldownSec, 10))
}

// SetPaused pauses new deposits/compounding (admin or guardian) or unpauses (admin only).
// Withdraw and ClaimGains ALWAYS remain open so user funds can never be frozen.
func SetPaused(cur realm, p bool) {
	caller := cur.Previous().Address()
	if p {
		if caller != admin && caller != guardian {
			panic(types.ErrUnauthorized)
		}
	} else if caller != admin {
		panic(types.ErrUnauthorized)
	}
	paused = p
	chain.Emit("SPPausedSet", "paused", strconv.FormatBool(p), "by", caller.String())
}

// SetGuardian updates the emergency pause guardian (admin only).
func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	guardian = g
	chain.Emit("SPGuardianSet", "guardian", g.String())
}

// ProposeAdmin starts a two-step admin handover.
func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

// AcceptAdmin completes a two-step admin handover.
func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(types.ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

// CancelPendingAdmin clears a pending handover (admin only).
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
}

// ---------------------------------------------------------------- user entrypoints

// Deposit pulls `amount` aUSD (via pre-approved GRC-20 allowance, verified by balance delta),
// pays out any existing collateral & yield gains, and updates the depositor's O(1) snapshot.
func Deposit(cur realm, branchID string, amount uint64) {
	if paused {
		panic(types.ErrPaused)
	}
	if amount == 0 || amount > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	pool := mustGetPool(branchID)
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	syncBranchInterest(cur, pool)

	existing := getDeposit(branchID, caller)
	comp, collGain, yieldGain := calcPosition(pool, existing)
	now := time.Now().Unix()
	if existing != nil && !paused && collGain > 0 && pool.WithdrawCooldownSec > 0 && now-existing.LastDepositTime < pool.WithdrawCooldownSec {
		panic(types.ErrWithdrawCooldown)
	}

	newInitial, ok := fp.AddU64(comp, amount)
	if !ok || newInitial > maxInt64 {
		panic(types.ErrOverflow)
	}
	if newInitial < pool.MinDepositAusd {
		panic(types.ErrBelowMinDeposit)
	}

	// Pull aUSD using balance-delta verification.
	preBal := ausd.BalanceOf(selfAddr)
	ausd.TransferFrom(cross(cur), caller, selfAddr, int64(amount))
	postBal := ausd.BalanceOf(selfAddr)
	if postBal < preBal || uint64(postBal-preBal) != amount {
		panic(types.ErrFundsNotReceived)
	}

	// Update pool state & deposit snapshot BEFORE external gain payouts (CEI).
	newState, err := math.SPAddDeposit(pool.State, amount)
	if err != nil {
		panic(err)
	}
	newTotalAll, ok := fp.AddU64(totalAusdDeposits, amount)
	if !ok {
		panic(types.ErrOverflow)
	}
	pool.State = newState
	totalAusdDeposits = newTotalAll

	if collGain > 0 {
		pool.TotalCollateralHeld -= collGain
	}
	if yieldGain > 0 {
		pool.TotalYieldReserve -= yieldGain
		totalUnclaimedYield -= yieldGain
	}

	if existing == nil {
		pool.ActiveDepositors++
		pool.CurrentEpochDepositors++
	} else if existing.Epoch != pool.State.Epoch {
		pool.CurrentEpochDepositors++
	}

	saveDepositSnapshot(pool, caller, newInitial, now, now)

	// Settle prior gains to depositor.
	if collGain > 0 {
		sendCollateral(cur, pool, caller, collGain)
	}
	if yieldGain > 0 {
		sendAusd(cur, caller, yieldGain)
	}

	chain.Emit(
		"SPDeposited",
		"branch_id", branchID,
		"depositor", caller.String(),
		"amount", strconv.FormatUint(amount, 10),
		"new_initial", strconv.FormatUint(newInitial, 10),
		"coll_gain", strconv.FormatUint(collGain, 10),
		"yield_gain", strconv.FormatUint(yieldGain, 10),
	)
}

// Withdraw returns up to `amount` of the caller's compounded aUSD deposit (capped at
// CompoundedDeposit so same-block liquidations never trap exits) along with all accrued
// collateral and yield gains. Remaining non-zero deposits must stay >= MinDepositAusd.
func Withdraw(cur realm, branchID string, amount uint64) {
	pool := mustGetPool(branchID)
	caller := cur.Previous().Address()
	existing := getDeposit(branchID, caller)
	if existing == nil || existing.InitialAusd == 0 {
		panic(types.ErrNoDeposit)
	}
	syncBranchInterest(cur, pool)

	comp, collGain, yieldGain := calcPosition(pool, existing)
	actualWithdraw := fp.MinU64(amount, comp)
	if actualWithdraw == 0 && collGain == 0 && yieldGain == 0 && comp > 0 {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	if !paused && (actualWithdraw > 0 || collGain > 0) && pool.WithdrawCooldownSec > 0 && now-existing.LastDepositTime < pool.WithdrawCooldownSec {
		panic(types.ErrWithdrawCooldown)
	}
	remaining := comp - actualWithdraw
	if remaining > 0 && remaining < pool.MinDepositAusd {
		panic(types.ErrBelowMinDeposit)
	}

	// Update pool accounting before external transfers.
	oldTD := pool.State.TotalDeposits
	pool.State = math.SPRemoveDeposit(pool.State, actualWithdraw)
	totalAusdDeposits = fp.SatSubU64(totalAusdDeposits, oldTD-pool.State.TotalDeposits)

	if collGain > 0 {
		pool.TotalCollateralHeld -= collGain
	}
	if yieldGain > 0 {
		pool.TotalYieldReserve -= yieldGain
		totalUnclaimedYield -= yieldGain
	}

	wasCurrentEpoch := existing.Epoch == pool.State.Epoch
	if remaining == 0 {
		deposits.Remove(depositKey(branchID, caller))
		pool.ActiveDepositors--
		if wasCurrentEpoch && pool.CurrentEpochDepositors > 0 {
			pool.CurrentEpochDepositors--
		}
	} else {
		saveDepositSnapshot(pool, caller, remaining, now, existing.LastDepositTime)
	}

	// Disburse principal + yield + collateral.
	ausdPayout, ok := fp.AddU64(actualWithdraw, yieldGain)
	if !ok {
		panic(types.ErrOverflow)
	}
	if ausdPayout > 0 {
		sendAusd(cur, caller, ausdPayout)
	}
	if collGain > 0 {
		sendCollateral(cur, pool, caller, collGain)
	}

	if remaining == 0 {
		sweepEmptyPool(cur, pool)
	}

	chain.Emit(
		"SPWithdrawn",
		"branch_id", branchID,
		"depositor", caller.String(),
		"withdrawn_ausd", strconv.FormatUint(actualWithdraw, 10),
		"remaining_ausd", strconv.FormatUint(remaining, 10),
		"coll_gain", strconv.FormatUint(collGain, 10),
		"yield_gain", strconv.FormatUint(yieldGain, 10),
	)
}

// ClaimGains sends accrued liquidation collateral and aUSD interest yield to the caller
// without touching their remaining aUSD principal. If their principal was fully absorbed
// (comp == 0), the empty deposit entry is removed to reclaim storage deposit.
func ClaimGains(cur realm, branchID string) {
	pool := mustGetPool(branchID)
	caller := cur.Previous().Address()
	existing := getDeposit(branchID, caller)
	if existing == nil || existing.InitialAusd == 0 {
		panic(types.ErrNoDeposit)
	}
	syncBranchInterest(cur, pool)

	comp, collGain, yieldGain := calcPosition(pool, existing)
	now := time.Now().Unix()
	if !paused && collGain > 0 && pool.WithdrawCooldownSec > 0 && now-existing.LastDepositTime < pool.WithdrawCooldownSec {
		panic(types.ErrWithdrawCooldown)
	}

	if collGain > 0 {
		pool.TotalCollateralHeld -= collGain
	}
	if yieldGain > 0 {
		pool.TotalYieldReserve -= yieldGain
		totalUnclaimedYield -= yieldGain
	}

	wasCurrentEpoch := existing.Epoch == pool.State.Epoch
	if comp == 0 {
		deposits.Remove(depositKey(branchID, caller))
		pool.ActiveDepositors--
		if wasCurrentEpoch && pool.CurrentEpochDepositors > 0 {
			pool.CurrentEpochDepositors--
		}
	} else {
		saveDepositSnapshot(pool, caller, comp, now, existing.LastDepositTime)
	}

	if yieldGain > 0 {
		sendAusd(cur, caller, yieldGain)
	}
	if collGain > 0 {
		sendCollateral(cur, pool, caller, collGain)
	}

	if comp == 0 {
		sweepEmptyPool(cur, pool)
	}

	chain.Emit(
		"SPGainsClaimed",
		"branch_id", branchID,
		"depositor", caller.String(),
		"coll_gain", strconv.FormatUint(collGain, 10),
		"yield_gain", strconv.FormatUint(yieldGain, 10),
		"remaining_ausd", strconv.FormatUint(comp, 10),
	)
}

// CompoundYield folds the caller's accrued aUSD interest yield directly into their
// Stability Pool deposit and pays out any accrued liquidation collateral.
func CompoundYield(cur realm, branchID string) {
	if paused {
		panic(types.ErrPaused)
	}
	pool := mustGetPool(branchID)
	caller := cur.Previous().Address()
	existing := getDeposit(branchID, caller)
	if existing == nil || existing.InitialAusd == 0 {
		panic(types.ErrNoDeposit)
	}
	syncBranchInterest(cur, pool)

	comp, collGain, yieldGain := calcPosition(pool, existing)
	if yieldGain == 0 && collGain == 0 {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	if !paused && collGain > 0 && pool.WithdrawCooldownSec > 0 && now-existing.LastDepositTime < pool.WithdrawCooldownSec {
		panic(types.ErrWithdrawCooldown)
	}

	newInitial, ok := fp.AddU64(comp, yieldGain)
	if !ok || newInitial > maxInt64 {
		panic(types.ErrOverflow)
	}
	if newInitial > 0 && newInitial < pool.MinDepositAusd {
		panic(types.ErrBelowMinDeposit)
	}

	if collGain > 0 {
		pool.TotalCollateralHeld -= collGain
	}
	if yieldGain > 0 {
		pool.TotalYieldReserve -= yieldGain
		totalUnclaimedYield -= yieldGain
		newState, err := math.SPAddDeposit(pool.State, yieldGain)
		if err != nil {
			panic(err)
		}
		newTotalAll, ok := fp.AddU64(totalAusdDeposits, yieldGain)
		if !ok {
			panic(types.ErrOverflow)
		}
		pool.State = newState
		totalAusdDeposits = newTotalAll
	}

	wasCurrentEpoch := existing.Epoch == pool.State.Epoch
	if newInitial == 0 {
		deposits.Remove(depositKey(branchID, caller))
		pool.ActiveDepositors--
		if wasCurrentEpoch && pool.CurrentEpochDepositors > 0 {
			pool.CurrentEpochDepositors--
		}
	} else {
		if !wasCurrentEpoch {
			pool.CurrentEpochDepositors++
		}
		saveDepositSnapshot(pool, caller, newInitial, time.Now().Unix(), existing.LastDepositTime)
	}

	if collGain > 0 {
		sendCollateral(cur, pool, caller, collGain)
	}

	if newInitial == 0 {
		sweepEmptyPool(cur, pool)
	}

	chain.Emit(
		"SPYieldCompounded",
		"branch_id", branchID,
		"depositor", caller.String(),
		"compounded_yield", strconv.FormatUint(yieldGain, 10),
		"new_initial", strconv.FormatUint(newInitial, 10),
		"coll_gain", strconv.FormatUint(collGain, 10),
	)
}

// ---------------------------------------------------------------- engine-only entrypoints

// OffsetDebt absorbs up to debtToOffset aUSD of liquidated vault debt from branchID's
// pool, burns the offset aUSD, and credits collToAdd collateral (which cdp_engine MUST
// have transferred to stability_pool before calling) to depositors in O(1).
func OffsetDebt(cur realm, branchID string, debtToOffset, collToAdd uint64) uint64 {
	assertEngine(cur)
	pool := mustGetPool(branchID)

	if pool.State.TotalDeposits == 0 {
		if collToAdd > 0 {
			panic(types.ErrEmptyPool)
		}
		return 0
	}
	actualOffset := fp.MinU64(debtToOffset, pool.State.TotalDeposits)
	if actualOffset == 0 && collToAdd == 0 {
		return 0
	}

	// Verify physical collateral arrival before crediting S.
	if collToAdd > 0 {
		needed, ok := fp.AddU64(totalCollateralHeldForAsset(pool.Kind, pool.TokenRegistryKey), collToAdd)
		if !ok || needed > maxInt64 {
			panic(types.ErrOverflow)
		}
		var actualBal int64
		switch pool.Kind {
		case types.BranchNativeUgnot:
			ro := banker.NewReadonlyBanker()
			actualBal = ro.GetCoins(selfAddr).AmountOf("ugnot")
		case types.BranchBridgedGRC20:
			actualBal = grc20reg.MustGet(pool.TokenRegistryKey).BalanceOf(selfAddr)
		default:
			panic(types.ErrInvalidConfig)
		}
		if actualBal < 0 || uint64(actualBal) < needed {
			panic(types.ErrFundsNotReceived)
		}
	}

	oldTD := pool.State.TotalDeposits
	res, err := math.SPOffset(pool.State, actualOffset, collToAdd)
	if err != nil {
		panic(err)
	}

	addSum(pool.EpochScaleToS, res.SEpoch, res.SScale, res.SDelta)
	pool.State = res.State
	totalAusdDeposits = fp.SatSubU64(totalAusdDeposits, oldTD-pool.State.TotalDeposits)
	if res.Depleted {
		pool.CurrentEpochDepositors = 0
	}

	if collToAdd > 0 {
		var ok bool
		pool.TotalCollateralHeld, ok = fp.AddU64(pool.TotalCollateralHeld, collToAdd)
		if !ok {
			panic(types.ErrOverflow)
		}
		pool.CumulativeCollAdded, ok = fp.AddU64(pool.CumulativeCollAdded, collToAdd)
		if !ok {
			panic(types.ErrOverflow)
		}
	}

	if actualOffset > 0 {
		ausd.Burn(cross(cur), mustInt64(actualOffset))
	}
	if res.DustAusd > 0 {
		var ok bool
		pool.CumulativeDustAusd, ok = fp.AddU64(pool.CumulativeDustAusd, res.DustAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		totalSweptReserveAusd, ok = fp.AddU64(totalSweptReserveAusd, res.DustAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		sendAusd(cur, protocolReserveAddr, res.DustAusd)
	}

	chain.Emit(
		"SPOffsetDebt",
		"branch_id", branchID,
		"offset_ausd", strconv.FormatUint(actualOffset, 10),
		"coll_added", strconv.FormatUint(collToAdd, 10),
		"depleted", strconv.FormatBool(res.Depleted),
		"epoch", strconv.FormatUint(pool.State.Epoch, 10),
		"scale", strconv.FormatUint(pool.State.Scale, 10),
	)
	return actualOffset
}

// DistributeInterest credits yieldAusd (already minted/transferred to stability_pool by
// cdp_engine) to branchID's depositors via B. If the pool has zero deposits, yieldAusd is
// forwarded immediately to protocolReserveAddr.
func DistributeInterest(cur realm, branchID string, yieldAusd uint64) {
	assertEngine(cur)
	applyDistributedInterest(cur, mustGetPool(branchID), yieldAusd)
}

func applyDistributedInterest(cur realm, pool *BranchSPState, yieldAusd uint64) {
	branchID := pool.BranchID
	if yieldAusd == 0 {
		return
	}

	// Verify physical aUSD arrival before crediting B.
	baseExpected, ok := fp.AddU64(totalAusdDeposits, totalUnclaimedYield)
	if !ok {
		panic(types.ErrOverflow)
	}
	needed, ok := fp.AddU64(baseExpected, yieldAusd)
	if !ok || needed > maxInt64 {
		panic(types.ErrOverflow)
	}
	bal := ausd.BalanceOf(selfAddr)
	if bal < 0 || uint64(bal) < needed {
		panic(types.ErrFundsNotReceived)
	}

	res, err := math.SPDistributeYield(pool.State, yieldAusd)
	if err != nil {
		panic(err)
	}
	if res.ToReserve > 0 {
		var ok bool
		totalSweptReserveAusd, ok = fp.AddU64(totalSweptReserveAusd, res.ToReserve)
		if !ok {
			panic(types.ErrOverflow)
		}
		sendAusd(cur, protocolReserveAddr, res.ToReserve)
		chain.Emit(
			"SPYieldToReserve",
			"branch_id", branchID,
			"amount", strconv.FormatUint(res.ToReserve, 10),
			"reserve", protocolReserveAddr.String(),
		)
		return
	}

	addSum(pool.EpochScaleToB, res.BEpoch, res.BScale, res.BDelta)
	pool.State = res.State
	pool.TotalYieldReserve, ok = fp.AddU64(pool.TotalYieldReserve, yieldAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	totalUnclaimedYield, ok = fp.AddU64(totalUnclaimedYield, yieldAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	pool.CumulativeYield, ok = fp.AddU64(pool.CumulativeYield, yieldAusd)
	if !ok {
		panic(types.ErrOverflow)
	}

	chain.Emit(
		"SPYieldDistributed",
		"branch_id", branchID,
		"yield_ausd", strconv.FormatUint(yieldAusd, 10),
		"epoch", strconv.FormatUint(res.BEpoch, 10),
		"scale", strconv.FormatUint(res.BScale, 10),
	)
}

// ---------------------------------------------------------------- views & invariants

func Admin() address                  { return admin }
func PendingAdmin() address           { return pendingAdmin }
func Guardian() address               { return guardian }
func EngineAddress() address          { return engineAddr }
func ProtocolReserveAddress() address { return protocolReserveAddr }
func Paused() bool                    { return paused }
func HasPool(branchID string) bool    { return pools.Has(branchID) }
func TotalDepositsAll() uint64        { return totalAusdDeposits }
func TotalUnclaimedYield() uint64     { return totalUnclaimedYield }
func TotalSweptReserveAusd() uint64 { return totalSweptReserveAusd }

func GetWithdrawCooldown(branchID string) int64 {
	return mustGetPool(branchID).WithdrawCooldownSec
}

func GetTotalDeposits(branchID string) uint64 {
	v := pools.Get(branchID)
	if v == nil {
		return 0
	}
	return v.(*BranchSPState).State.TotalDeposits
}

// GetDepositorPosition returns a depositor's live compounded deposit and claimable gains.
func GetDepositorPosition(branchID string, user address) types.SPPositionView {
	pool := mustGetPool(branchID)
	dep := getDeposit(branchID, user)
	if dep == nil {
		return types.SPPositionView{BranchID: branchID, Depositor: user}
	}
	comp, collGain, yieldGain := calcPosition(pool, dep)
	return types.SPPositionView{
		BranchID:       branchID,
		Depositor:      user,
		InitialAusd:    dep.InitialAusd,
		CompoundedAusd: comp,
		CollateralGain: collGain,
		YieldGainAusd:  yieldGain,
		Epoch:          dep.Epoch,
		Scale:          dep.Scale,
		UpdatedAt:      dep.UpdatedAt,
	}
}

// ExportPoolJSON serializes a branch pool's state for RPC / @ausd/sdk clients.
func ExportPoolJSON(branchID string) string {
	pool := mustGetPool(branchID)
	var b strings.Builder
	b.WriteString(`{"branch_id":"`)
	b.WriteString(types_v2.EscapeJSON(pool.BranchID))
	b.WriteString(`","total_deposits":`)
	b.WriteString(strconv.FormatUint(pool.State.TotalDeposits, 10))
	b.WriteString(`,"p":"`)
	b.WriteString(strconv.FormatUint(pool.State.P, 10))
	b.WriteString(`","epoch":`)
	b.WriteString(strconv.FormatUint(pool.State.Epoch, 10))
	b.WriteString(`,"scale":`)
	b.WriteString(strconv.FormatUint(pool.State.Scale, 10))
	b.WriteString(`,"total_collateral_held":`)
	b.WriteString(strconv.FormatUint(pool.TotalCollateralHeld, 10))
	b.WriteString(`,"total_yield_reserve":`)
	b.WriteString(strconv.FormatUint(pool.TotalYieldReserve, 10))
	b.WriteString(`,"min_deposit_ausd":`)
	b.WriteString(strconv.FormatUint(pool.MinDepositAusd, 10))
	b.WriteString(`,"withdraw_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(pool.WithdrawCooldownSec, 10))
	b.WriteString(`,"interest_apr_bps":0,"liquidation_apr_bps":0}`)
	return b.String()
}

// GetDepositorPositionJSON serializes a depositor's live position for RPC / @ausd/sdk clients.
func GetDepositorPositionJSON(branchID string, user address) string {
	pos := GetDepositorPosition(branchID, user)
	var b strings.Builder
	b.WriteString(`{"branch_id":"`)
	b.WriteString(types_v2.EscapeJSON(pos.BranchID))
	b.WriteString(`","depositor":"`)
	b.WriteString(types_v2.EscapeJSON(pos.Depositor.String()))
	b.WriteString(`","initial_ausd":`)
	b.WriteString(strconv.FormatUint(pos.InitialAusd, 10))
	b.WriteString(`,"compounded_ausd":`)
	b.WriteString(strconv.FormatUint(pos.CompoundedAusd, 10))
	b.WriteString(`,"collateral_gain":`)
	b.WriteString(strconv.FormatUint(pos.CollateralGain, 10))
	b.WriteString(`,"yield_gain_ausd":`)
	b.WriteString(strconv.FormatUint(pos.YieldGainAusd, 10))
	b.WriteString(`,"epoch":`)
	b.WriteString(strconv.FormatUint(pos.Epoch, 10))
	b.WriteString(`,"scale":`)
	b.WriteString(strconv.FormatUint(pos.Scale, 10))
	b.WriteString(`,"updated_at":`)
	b.WriteString(strconv.FormatInt(pos.UpdatedAt, 10))
	var lastDep int64
	if dep := getDeposit(branchID, user); dep != nil {
		lastDep = dep.LastDepositTime
	}
	b.WriteString(`,"last_deposit_time":`)
	b.WriteString(strconv.FormatInt(lastDep, 10))
	b.WriteByte('}')
	return b.String()
}

// CheckInvariants verifies accumulator bounds, depositor claim conservation, and physical
// bank & GRC-20 solvency across every isolated branch pool.
func CheckInvariants() error {
	var sumDeposits uint64
	var sumYield uint64
	var ugnotNeeded uint64
	grc20Needed := make(map[string]uint64)

	var invErr error
	pools.Iterate("", "", func(_ string, v any) bool {
		p := v.(*BranchSPState)
		if err := p.State.Validate(); err != nil {
			invErr = types.ErrInvariantViolation
			return true
		}
		var ok bool
		sumDeposits, ok = fp.AddU64(sumDeposits, p.State.TotalDeposits)
		if !ok {
			invErr = types.ErrInvariantViolation
			return true
		}
		sumYield, ok = fp.AddU64(sumYield, p.TotalYieldReserve)
		if !ok {
			invErr = types.ErrInvariantViolation
			return true
		}
		switch p.Kind {
		case types.BranchNativeUgnot:
			ugnotNeeded, ok = fp.AddU64(ugnotNeeded, p.TotalCollateralHeld)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
		case types.BranchBridgedGRC20:
			prev := grc20Needed[p.TokenRegistryKey]
			grc20Needed[p.TokenRegistryKey], ok = fp.AddU64(prev, p.TotalCollateralHeld)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
		}

		// Verify per-branch depositor claim conservation & counts.
		var sumComp, sumColl, sumY uint64
		activeCount := 0
		curEpochCount := 0
		prefix := p.BranchID + ":"
		deposits.Iterate(prefix, prefix+"\xff", func(_ string, dv any) bool {
			dep := dv.(*types.SPDeposit)
			activeCount++
			if dep.Epoch == p.State.Epoch {
				curEpochCount++
			}
			snapP, okP := fp.U128ToU64(fp.MustParseU128(dep.SnapshotP))
			if !okP {
				invErr = types.ErrInvariantViolation
				return true
			}
			c := math.SPCompoundedDeposit(dep.InitialAusd, snapP, dep.Epoch, dep.Scale, p.State)
			cg, okC := math.SPGain(dep.InitialAusd, snapP, fp.MustParseU128(dep.SnapshotS), getSum(p.EpochScaleToS, dep.Epoch, dep.Scale), getSum(p.EpochScaleToS, dep.Epoch, dep.Scale+1))
			yg, okY := math.SPGain(dep.InitialAusd, snapP, fp.MustParseU128(dep.SnapshotB), getSum(p.EpochScaleToB, dep.Epoch, dep.Scale), getSum(p.EpochScaleToB, dep.Epoch, dep.Scale+1))
			if !okC || !okY {
				invErr = types.ErrInvariantViolation
				return true
			}
			var okSum bool
			sumComp, okSum = fp.AddU64(sumComp, c)
			if !okSum {
				invErr = types.ErrInvariantViolation
				return true
			}
			sumColl, okSum = fp.AddU64(sumColl, cg)
			if !okSum {
				invErr = types.ErrInvariantViolation
				return true
			}
			sumY, okSum = fp.AddU64(sumY, yg)
			if !okSum {
				invErr = types.ErrInvariantViolation
				return true
			}
			return false
		})
		if invErr != nil {
			return true
		}
		if activeCount != p.ActiveDepositors || curEpochCount != p.CurrentEpochDepositors {
			invErr = types.ErrInvariantViolation
			return true
		}
		if sumComp > p.State.TotalDeposits || sumColl > p.TotalCollateralHeld || sumY > p.TotalYieldReserve {
			invErr = types.ErrInvariantViolation
			return true
		}
		return false
	})
	if invErr != nil {
		return invErr
	}
	if sumDeposits != totalAusdDeposits || sumYield != totalUnclaimedYield {
		return types.ErrInvariantViolation
	}

	// Physical aUSD solvency.
	ausdNeeded, ok := fp.AddU64(sumDeposits, sumYield)
	if !ok {
		return types.ErrInvariantViolation
	}
	ausdBal := ausd.BalanceOf(selfAddr)
	if ausdBal < 0 || uint64(ausdBal) < ausdNeeded {
		return types.ErrInvariantViolation
	}

	// Physical ugnot solvency.
	ro := banker.NewReadonlyBanker()
	ugnotBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugnotBal < 0 || uint64(ugnotBal) < ugnotNeeded {
		return types.ErrInvariantViolation
	}

	// Physical GRC-20 solvency.
	for tokKey, need := range grc20Needed {
		tok := grc20reg.Get(tokKey)
		if tok == nil {
			return types.ErrInvariantViolation
		}
		bal := tok.BalanceOf(selfAddr)
		if bal < 0 || uint64(bal) < need {
			return types.ErrInvariantViolation
		}
	}
	return nil
}

// Render presents a GnoWeb overview of all isolated Stability Pools.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# aUSD Stability Pool\n\n")
	b.WriteString("- **Paused (deposits):** " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- **Total Deposits:** " + types_v2.FormatFixed(totalAusdDeposits, 6) + " aUSD\n")
	b.WriteString("- **Unclaimed Yield:** " + types_v2.FormatFixed(totalUnclaimedYield, 6) + " aUSD\n")
	b.WriteString("- **Engine:** `" + engineAddr.String() + "`\n")
	b.WriteString("- **Protocol Reserve:** `" + protocolReserveAddr.String() + "`\n\n")
	b.WriteString("| Branch | Kind | Total Deposits (aUSD) | Coll Held | Yield Reserve | Epoch | Scale | P | Depositors |\n")
	b.WriteString("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n")
	if pools.Size() == 0 {
		b.WriteString("| _none_ | - | - | - | - | - | - | - | - |\n")
		return b.String()
	}
	pools.Iterate("", "", func(_ string, v any) bool {
		p := v.(*BranchSPState)
		b.WriteString("| " + p.BranchID + " | " + string(p.Kind) + " | " +
			types_v2.FormatFixed(p.State.TotalDeposits, 6) + " | " +
			types_v2.FormatFixed(p.TotalCollateralHeld, p.CollateralDecimals) + " | " +
			types_v2.FormatFixed(p.TotalYieldReserve, 6) + " | " +
			strconv.FormatUint(p.State.Epoch, 10) + " | " +
			strconv.FormatUint(p.State.Scale, 10) + " | " +
			strconv.FormatUint(p.State.P, 10) + " | " +
			strconv.Itoa(p.ActiveDepositors) + " |\n")
		return false
	})
	return b.String()
}
