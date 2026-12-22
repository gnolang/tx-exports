// Package adp_stgnot_v2 adapts transferable stGNOT shares from storage_vault_v2
// as hardened AstroLend core_v1 collateral ("stgnot_v2") with a utilization-tiered
// discounted NAV oracle ("stgnot_nav_v2") and flash-loan-immune self-repaying yield.
//
// Security Hardening Over v1:
//   - P0-1: Deferred core_v1 post-check pendingSync + TransferOut activeHolders reconciliation
//     eliminates phantom-share yield theft (Vector A & B) and preserves honest yield on liquidation.
//   - P0-3 / P1-2: 1e18 U128 accYieldPerShare accumulator + exact remainder carry (0 precision bleed).
//   - P1-3: 10% protocol harvest fee taken directly inside syncGlobalYield (flash-repay immune).
//   - P1-5: Utilization-tiered haircut ramp (300 -> 1200 bps); TransferOut stays live if vault paused.
//   - P1-6: MinCollateralShares (0.1 stGNOT) + pruned activeHolders + O(1) totalPendingAusd invariant.
//   - P2-2: HarvestAndRepay handles sole-borrower full-share repay (BorrowShares == TotalBorrowShares).
package adp_stgnot_v3

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
	"gno.land/r/nym-astro000/astrolend_beta/oracle_adapter_v3"
	"gno.land/r/nym-astro000/astrolend_beta/storage_vault_v3"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"

	AdapterID      = "stgnot_v3"
	OracleID       = "stgnot_nav_v3"
	FeedStGnotUSD  = "STGNOT/USD"
	FeedGnotUSD    = "GNOT/USD"
	FeedAusdUSD    = "AUSD/USD"
	StGnotDecimals uint8 = 9

	MinCollateralShares uint64 = 100_000_000 // 0.1 stGNOT minimum per collateral lot

	DefaultHaircutBps         uint64 = 300   // 3.00% base haircut (<= 80% util)
	DefaultStressHaircutBps   uint64 = 1_200 // 12.00% stressed haircut (at MaxSafeUtilBps)
	StressRampStartUtilBps    uint64 = 8_000 // 80.00% utilization ramp start
	DefaultMaxSafeUtilBps     uint64 = 9_500 // 95.00% circuit breaker
	DefaultHarvestFeeBps      uint64 = 1_000 // 10.00% protocol fee taken on vault claim
	DefaultKeeperBountyBps    uint64 = 100   // 1.00% keeper bounty on HarvestAndRepay
	DefaultHarvestCooldownSec int64  = 900   // 15m per-(market, borrower) harvest cooldown
	DefaultRiskTimelockSec    int64  = 86_400

	MaxHaircutBps      uint64 = 2_500
	MaxHarvestFeeBps   uint64 = 2_500
	MaxKeeperBountyBps uint64 = 500
	MaxCooldownSec     int64  = 86_400

	yieldScale uint64 = fp.WAD // 1e18 fixed-point precision
	maxInt64   uint64 = uint64(9223372036854775807)
)

var (
	ErrVaultPaused          = errors.New("adp_stgnot_v3: storage vault paused")
	ErrHarvestCooldown      = errors.New("adp_stgnot_v3: harvest cooldown active")
	ErrNothingToHarvest     = errors.New("adp_stgnot_v3: no claimable collateral yield")
	ErrNoActiveDebt         = errors.New("adp_stgnot_v3: borrower has no active debt")
	ErrActiveDebtUseHarvest = errors.New("adp_stgnot_v3: active debt exists, call HarvestAndRepay first")
	ErrSubDustHarvest       = errors.New("adp_stgnot_v3: harvest below 1 borrow share")
)

type BorrowerYieldAccount struct {
	User                 address
	KnownShares          uint64
	LastAccYieldPerShare types_v2.U128
	PendingAusd          uint64
	TotalRepaidAusd      uint64
	TotalClaimedAusd     uint64
	LastHarvestAt        int64
	HarvestCount         uint64
}

type pendingSupply struct {
	active          bool
	beneficiary     address
	from            address
	amount          uint64
	expectedBenMin  uint64
	expectedFromMin uint64
	accAtSupply     types_v2.U128
}

type stGnotAdapter struct{}
type stGnotOracle struct{}

var (
	adapterSingleton = &stGnotAdapter{}
	oracleSingleton  = &stGnotOracle{}

	admin        address
	pendingAdmin address
	guardian     address
	feeRecipient address
	selfAddr     address
	coreAddr     address
	paused       bool

	haircutBps         uint64 = DefaultHaircutBps
	stressHaircutBps   uint64 = DefaultStressHaircutBps
	maxSafeUtilBps     uint64 = DefaultMaxSafeUtilBps
	harvestFeeBps      uint64 = DefaultHarvestFeeBps
	keeperBountyBps    uint64 = DefaultKeeperBountyBps
	harvestCooldownSec int64  = DefaultHarvestCooldownSec

	hasPendingRisk         bool
	pendingRiskValidAt     int64
	pendingHaircutBps      uint64
	pendingStressHaircut   uint64
	pendingMaxSafeUtilBps  uint64
	pendingHarvestFeeBps   uint64
	pendingKeeperBountyBps uint64
	pendingCooldownSec     int64

	reentrancyDepth int
	accYieldPerShare types_v2.U128
	yieldRemainder   uint64 // unallocated dividend remainder < escrowShares (P1-2 carry)
	pending          pendingSupply

	totalKnownShares          uint64
	totalPendingAusd          uint64
	totalClaimedFromVaultAusd uint64
	totalCreditedToUsersAusd  uint64
	totalHarvestedAusd        uint64
	totalRepaidAusd           uint64
	totalUserClaimedAusd      uint64
	totalTreasuryFeesAusd     uint64
	totalKeeperBountiesAusd   uint64
	treasuryFeeAusd           uint64
	totalHarvests             uint64

	userAccts     avl.Tree // address string -> *BorrowerYieldAccount
	activeHolders avl.Tree // address string -> address (strictly KnownShares > 0)
	harvestTimes  avl.Tree // marketID + ":" + borrower -> int64
	knownMarkets  avl.Tree // marketID -> bool
	marketIDs     []string
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() || deployer == selfAddr {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
	feeRecipient = deployer
	coreAddr = core_v1.Address()
}

func enterNonReentrant() {
	if reentrancyDepth > 0 {
		panic(types.ErrReentrancy)
	}
	reentrancyDepth = 1
}

func exitNonReentrant() {
	reentrancyDepth = 0
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func mustInt64(v uint64) int64 {
	if v == 0 || v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func safeAusdBalance(addr address) uint64 {
	tok := grc20reg.Get(ausd.RegistryKey)
	if tok == nil {
		return 0
	}
	bal := tok.BalanceOf(addr)
	if bal <= 0 {
		return 0
	}
	return uint64(bal)
}

func rewardDelta(shares uint64, fromAcc, toAcc types_v2.U128) uint64 {
	if shares == 0 {
		return 0
	}
	diff, underflow := toAcc.Sub(fromAcc)
	if underflow || diff.IsZero() {
		return 0
	}
	v, ok := fp.MulDivU128x64ToU64Floor(diff, shares, yieldScale)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	return v
}

func getOrCreateYieldAcct(user address) *BorrowerYieldAccount {
	key := user.String()
	if v := userAccts.Get(key); v != nil {
		return v.(*BorrowerYieldAccount)
	}
	acct := &BorrowerYieldAccount{
		User:                 user,
		LastAccYieldPerShare: accYieldPerShare,
	}
	userAccts.Set(key, acct)
	return acct
}

func saveHolderMembership(acct *BorrowerYieldAccount) {
	k := acct.User.String()
	if acct.KnownShares > 0 {
		activeHolders.Set(k, acct.User)
	} else {
		activeHolders.Remove(k)
	}
}

func setUserKnownShares(acct *BorrowerYieldAccount, next uint64, acc types_v2.U128) {
	if next > acct.KnownShares {
		totalKnownShares += next - acct.KnownShares
	} else if acct.KnownShares > next {
		totalKnownShares -= acct.KnownShares - next
	}
	acct.KnownShares = next
	acct.LastAccYieldPerShare = acc
	saveHolderMembership(acct)
}

func settleAcctKnown(acct *BorrowerYieldAccount, effectiveShares uint64, acc types_v2.U128) {
	if acct == nil {
		return
	}
	if effectiveShares > 0 {
		delta := rewardDelta(effectiveShares, acct.LastAccYieldPerShare, acc)
		if delta > 0 {
			acct.PendingAusd += delta
			totalPendingAusd += delta
			totalCreditedToUsersAusd += delta
		}
	}
	acct.LastAccYieldPerShare = acc
}

func flushPendingSync() {
	flushPendingSyncWithWithdraw(0)
}

// flushPendingSyncWithWithdraw commits any queued SupplyCollateral only if core_v1
// actually incremented the recipient's collateral position (P0-1 Vector B protection).
// During an immediate TransferOut(withdrawAmt), allows matching the post-decrement position
// using unsafe.OriginCaller() so honest depositors never forfeit yield on single-hop withdraw.
func flushPendingSyncWithWithdraw(withdrawAmt uint64) {
	if !pending.active {
		return
	}
	p := pending
	pending = pendingSupply{}
	if len(marketIDs) == 0 {
		return
	}
	var target address
	actualBen := totalCoreCollateralAcrossTrackedMarkets(p.beneficiary)
	if actualBen >= p.expectedBenMin {
		target = p.beneficiary
	} else if p.from != p.beneficiary {
		actualFrom := totalCoreCollateralAcrossTrackedMarkets(p.from)
		if actualFrom >= p.expectedFromMin {
			target = p.from
		}
	}
	if !target.IsValid() && withdrawAmt > 0 {
		actualFrom := actualBen
		if p.from != p.beneficiary {
			actualFrom = totalCoreCollateralAcrossTrackedMarkets(p.from)
		}
		orig := unsafe.OriginCaller()
		if p.beneficiary == p.from {
			if actualBen+withdrawAmt >= p.expectedBenMin {
				target = p.beneficiary
			}
		} else if orig == p.from && actualFrom+withdrawAmt >= p.expectedFromMin {
			target = p.from
		} else if orig == p.beneficiary && actualBen+withdrawAmt >= p.expectedBenMin {
			target = p.beneficiary
		} else if actualFrom+withdrawAmt >= p.expectedFromMin && actualBen+withdrawAmt < p.expectedBenMin {
			target = p.from
		} else if actualBen+withdrawAmt >= p.expectedBenMin && actualFrom+withdrawAmt < p.expectedFromMin {
			target = p.beneficiary
		}
	}
	if !target.IsValid() {
		return
	}
	acct := getOrCreateYieldAcct(target)
	actualTotal := totalCoreCollateralAcrossTrackedMarkets(target)
	// First settle any pre-existing KnownShares up to current accYieldPerShare,
	// then credit the newly supplied p.amount starting strictly from p.accAtSupply.
	if acct.KnownShares > 0 {
		settleAcctKnown(acct, acct.KnownShares, accYieldPerShare)
	}
	deltaNew := rewardDelta(p.amount, p.accAtSupply, accYieldPerShare)
	if deltaNew > 0 {
		acct.PendingAusd += deltaNew
		totalPendingAusd += deltaNew
		totalCreditedToUsersAusd += deltaNew
	}
	nextKnown := fp.MinU64(actualTotal, acct.KnownShares+p.amount)
	if withdrawAmt > 0 && actualTotal < acct.KnownShares+p.amount {
		nextKnown = actualTotal
	}
	setUserKnownShares(acct, nextKnown, accYieldPerShare)
}

// syncGlobalYield claims vault aUSD yield, charges the protocol harvest fee at claim
// time (P1-3), and adds the 1e18-scaled net yield over tracked activeEscrow with remainder carry.
func syncGlobalYield(cur realm) uint64 {
	if storage_vault_v3.IsPaused() {
		return 0
	}
	activeEscrow := totalKnownShares
	if pending.active {
		activeEscrow += pending.amount
	}
	claimed := storage_vault_v3.TryClaimYield(cross(cur))
	if claimed == 0 {
		return 0
	}
	totalClaimedFromVaultAusd += claimed

	// P1-3 fix: collect HarvestFeeBps directly upon vault claim so FlashLoan repay cannot bypass it.
	var protoFee uint64
	if harvestFeeBps > 0 {
		protoFee, _ = fp.MulDivDown(claimed, harvestFeeBps, fp.BpsScale)
	}
	netForHolders := claimed - protoFee
	if protoFee > 0 {
		treasuryFeeAusd += protoFee
		totalTreasuryFeesAusd += protoFee
	}

	if activeEscrow > 0 && netForHolders > 0 {
		prod := types_v2.Mul64(netForHolders, yieldScale)
		if yieldRemainder > 0 {
			if withRem, ov := prod.Add(fp.U128From64(yieldRemainder)); !ov {
				prod = withRem
			}
		}
		inc, rem := prod.Div64(activeEscrow)
		yieldRemainder = rem
		if !inc.IsZero() {
			if nextAcc, ov := accYieldPerShare.Add(inc); !ov {
				accYieldPerShare = nextAcc
			} else {
				// Extreme unreachable overflow safety: redirect instead of wrapping.
				treasuryFeeAusd += netForHolders
				totalTreasuryFeesAusd += netForHolders
			}
		}
	} else if netForHolders > 0 {
		treasuryFeeAusd += netForHolders
		totalTreasuryFeesAusd += netForHolders
	}
	return claimed
}

func registerMarketSeen(marketID string) {
	if marketID == "" {
		return
	}
	if !knownMarkets.Has(marketID) {
		knownMarkets.Set(marketID, true)
		marketIDs = append(marketIDs, marketID)
	}
}

func totalCoreCollateralAcrossTrackedMarkets(user address) uint64 {
	var sum uint64
	for _, mID := range marketIDs {
		pos := core_v1.GetPosition(mID, user)
		sum += pos.Collateral
	}
	return sum
}

func reconcileUserAccount(acct *BorrowerYieldAccount) {
	if acct == nil {
		return
	}
	actualTotal := totalCoreCollateralAcrossTrackedMarkets(acct.User)
	eff := fp.MinU64(acct.KnownShares, actualTotal)
	settleAcctKnown(acct, eff, accYieldPerShare)
	setUserKnownShares(acct, actualTotal, accYieldPerShare)
}

func reconcileUserCollateral(user address) *BorrowerYieldAccount {
	acct := getOrCreateYieldAcct(user)
	reconcileUserAccount(acct)
	return acct
}

// reconcileDecreasedHolders settles & trims active holders whose core_v1 collateral
// decreased before/during TransferOut (P0-1 Vector A + honest liquidation protection).
func reconcileDecreasedHolders(fastCheck address, amount uint64) {
	if amount == 0 || len(marketIDs) == 0 {
		return
	}
	var reconciled uint64
	if fastCheck.IsValid() && userAccts.Has(fastCheck.String()) {
		acct := userAccts.Get(fastCheck.String()).(*BorrowerYieldAccount)
		actual := totalCoreCollateralAcrossTrackedMarkets(fastCheck)
		if actual < acct.KnownShares {
			diff := acct.KnownShares - actual
			settleAcctKnown(acct, acct.KnownShares, accYieldPerShare)
			setUserKnownShares(acct, actual, accYieldPerShare)
			reconciled += diff
		}
	}
	if reconciled >= amount {
		return
	}
	var decreased []*BorrowerYieldAccount
	activeHolders.Iterate("", "", func(_ string, val any) bool {
		u := val.(address)
		if u == fastCheck {
			return false
		}
		vA := userAccts.Get(u.String())
		if vA == nil {
			return false
		}
		acct := vA.(*BorrowerYieldAccount)
		actual := totalCoreCollateralAcrossTrackedMarkets(u)
		if actual < acct.KnownShares {
			decreased = append(decreased, acct)
			reconciled += acct.KnownShares - actual
			if reconciled >= amount {
				return true
			}
		}
		return false
	})
	for _, acct := range decreased {
		actual := totalCoreCollateralAcrossTrackedMarkets(acct.User)
		settleAcctKnown(acct, acct.KnownShares, accYieldPerShare)
		setUserKnownShares(acct, actual, accYieldPerShare)
	}
}

// ---------------------------------------------------------------- Handles & Read API

func Address() address                       { return selfAddr }
func Admin() address                         { return admin }
func PendingAdmin() address                  { return pendingAdmin }
func Guardian() address                      { return guardian }
func FeeRecipient() address                  { return feeRecipient }
func IsPaused() bool                         { return paused }
func AdapterHandle() interfaces.AssetAdapter { return adapterSingleton }
func OracleHandle() interfaces.PriceOracle   { return oracleSingleton }
func HaircutBps() uint64                { return haircutBps }
func StressHaircutBps() uint64          { return stressHaircutBps }
func MaxSafeUtilBps() uint64            { return maxSafeUtilBps }
func HarvestFeeBps() uint64             { return harvestFeeBps }
func KeeperBountyBps() uint64           { return keeperBountyBps }
func HarvestCooldownSec() int64         { return harvestCooldownSec }

func EffectiveHaircutBps() uint64 {
	u := storage_vault_v3.UtilizationBps()
	if u <= StressRampStartUtilBps || stressHaircutBps <= haircutBps || maxSafeUtilBps <= StressRampStartUtilBps {
		return haircutBps
	}
	if u >= maxSafeUtilBps {
		return stressHaircutBps
	}
	add, ok := fp.MulDivDown(stressHaircutBps-haircutBps, u-StressRampStartUtilBps, maxSafeUtilBps-StressRampStartUtilBps)
	if !ok {
		return haircutBps
	}
	return haircutBps + add
}

func PendingYieldAusd(user address) uint64 {
	v := userAccts.Get(user.String())
	if v == nil {
		return 0
	}
	acct := v.(*BorrowerYieldAccount)
	known := acct.KnownShares
	if pending.active && pending.beneficiary == user && len(marketIDs) > 0 {
		if totalCoreCollateralAcrossTrackedMarkets(user) >= pending.expectedBenMin {
			known += pending.amount
		}
	}
	eff := known
	if len(marketIDs) > 0 {
		eff = fp.MinU64(known, totalCoreCollateralAcrossTrackedMarkets(user))
	}
	if eff == 0 {
		return acct.PendingAusd
	}
	return acct.PendingAusd + rewardDelta(eff, acct.LastAccYieldPerShare, accYieldPerShare)
}

// ---------------------------------------------------------------- Governance & Core Registration

func ProposeAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin || newAdmin == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
	chain.Emit("StGnotAdapterAdminProposed", "candidate", newAdmin.String())
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("StGnotAdapterAdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = ""
}

func SetFeeRecipient(cur realm, recipient address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !recipient.IsValid() || recipient == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	feeRecipient = recipient
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !g.IsValid() || g == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetPaused(cur realm, p bool) {
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	if caller != admin && !(p && caller == guardian) {
		panic(types.ErrUnauthorized)
	}
	paused = p
	chain.Emit("StGnotAdapterPaused", "paused", strconv.FormatBool(p))
}

func validateRiskParams(newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	if newHaircutBps > MaxHaircutBps || newStressHaircutBps > MaxHaircutBps || newStressHaircutBps < newHaircutBps ||
		newMaxSafeUtilBps < 5_000 || newMaxSafeUtilBps > 9_800 ||
		newHarvestFeeBps > MaxHarvestFeeBps || newKeeperBountyBps > MaxKeeperBountyBps ||
		newHarvestFeeBps+newKeeperBountyBps > 3_000 || newCooldownSec < 0 || newCooldownSec > MaxCooldownSec {
		panic(types.ErrInvalidConfig)
	}
}

func setRiskParamsInternal(newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	haircutBps = newHaircutBps
	stressHaircutBps = newStressHaircutBps
	maxSafeUtilBps = newMaxSafeUtilBps
	harvestFeeBps = newHarvestFeeBps
	keeperBountyBps = newKeeperBountyBps
	harvestCooldownSec = newCooldownSec
}

func SetRiskParams(cur realm, newHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if totalKnownShares > 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRiskParams(newHaircutBps, stressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps, newCooldownSec)
	setRiskParamsInternal(newHaircutBps, stressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps, newCooldownSec)
}

func SetRiskParamsFull(cur realm, newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if totalKnownShares > 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRiskParams(newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps, newCooldownSec)
	setRiskParamsInternal(newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps, newCooldownSec)
}

func ProposeRiskParams(cur realm, newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	validateRiskParams(newHaircutBps, newStressHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps, newCooldownSec)
	hasPendingRisk = true
	pendingRiskValidAt = time.Now().Unix() + DefaultRiskTimelockSec
	pendingHaircutBps = newHaircutBps
	pendingStressHaircut = newStressHaircutBps
	pendingMaxSafeUtilBps = newMaxSafeUtilBps
	pendingHarvestFeeBps = newHarvestFeeBps
	pendingKeeperBountyBps = newKeeperBountyBps
	pendingCooldownSec = newCooldownSec
	chain.Emit("StGnotRiskParamsProposed", "valid_at", strconv.FormatInt(pendingRiskValidAt, 10))
}

func AcceptRiskParams(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !hasPendingRisk || time.Now().Unix() < pendingRiskValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	setRiskParamsInternal(pendingHaircutBps, pendingStressHaircut, pendingMaxSafeUtilBps, pendingHarvestFeeBps, pendingKeeperBountyBps, pendingCooldownSec)
	hasPendingRisk = false
	chain.Emit("StGnotRiskParamsAccepted", "haircut_bps", strconv.FormatUint(haircutBps, 10))
}

func CancelPendingRiskParams(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	hasPendingRisk = false
}

func isValidAdapterMarket(mp types.MarketParams) bool {
	return mp.CollKind == types.AssetCustomAdapter && mp.CollTokenKey == AdapterID
}

func TrackMarket(cur realm, marketID string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	mp, _, okM := core_v1.GetMarket(marketID)
	if !okM || !isValidAdapterMarket(mp) {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)
}

func RegisterInCore(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !core_v1.HasAssetAdapter(AdapterID) {
		core_v1.RegisterAssetAdapter(cross(cur), AdapterID, adapterSingleton)
	}
	if !core_v1.HasOracle(OracleID) {
		core_v1.RegisterOracle(cross(cur), OracleID, oracleSingleton)
	}
}

func SweepUnallocatedDust(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	var totalUnsettled uint64
	activeHolders.Iterate("", "", func(_ string, val any) bool {
		u := val.(address)
		if v := userAccts.Get(u.String()); v != nil {
			a := v.(*BorrowerYieldAccount)
			totalUnsettled += rewardDelta(a.KnownShares, a.LastAccYieldPerShare, accYieldPerShare)
		}
		return false
	})
	remReserve := uint64(0)
	if yieldRemainder > 0 {
		remReserve = 1
	}
	reserved := totalPendingAusd + totalUnsettled + treasuryFeeAusd + remReserve
	bal := safeAusdBalance(selfAddr)
	if bal <= reserved {
		return 0
	}
	dust := bal - reserved
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(dust))
	return dust
}

func WithdrawTreasuryFees(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	amt := treasuryFeeAusd
	if amt == 0 {
		return 0
	}
	treasuryFeeAusd = 0
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(amt))
	chain.Emit("StGnotTreasuryWithdrawn", "to", to.String(), "amount", strconv.FormatUint(amt, 10))
	return amt
}

// ---------------------------------------------------------------- AssetAdapter ("stgnot_v2")

func (a *stGnotAdapter) AssetID() string { return AdapterID }
func (a *stGnotAdapter) Decimals() uint8 { return StGnotDecimals }

func (a *stGnotAdapter) BalanceOf(owner address) uint64 {
	target := owner
	if owner == coreAddr {
		target = selfAddr
	}
	return storage_vault_v3.BalanceOfShares(target)
}

func (a *stGnotAdapter) ValidateTransferable(owner address, amount uint64) error {
	if paused || storage_vault_v3.IsPaused() {
		return ErrVaultPaused
	}
	if amount < MinCollateralShares || !owner.IsValid() {
		return types.ErrInvalidAmount
	}
	return storage_vault_v3.CanTransferShares(owner, amount)
}

func parseBeneficiary(fallback address, auxData string) address {
	if strings.HasPrefix(auxData, "behalf:") {
		candidate := address(strings.TrimPrefix(auxData, "behalf:"))
		if candidate.IsValid() && candidate != selfAddr && candidate != coreAddr {
			return candidate
		}
	}
	return fallback
}

func (a *stGnotAdapter) TransferIn(cur realm, from address, amount uint64, auxData string) error {
	if cur.Previous().Address() != coreAddr {
		return types.ErrUnauthorized
	}
	if err := a.ValidateTransferable(from, amount); err != nil {
		return err
	}

	flushPendingSync()
	syncGlobalYield(cur)

	beneficiary := parseBeneficiary(from, auxData)
	if beneficiary.IsValid() && beneficiary != coreAddr && beneficiary != selfAddr {
		if len(marketIDs) > 0 {
			reconcileUserCollateral(beneficiary)
			curBen := totalCoreCollateralAcrossTrackedMarkets(beneficiary)
			curFrom := curBen
			if from != beneficiary {
				curFrom = totalCoreCollateralAcrossTrackedMarkets(from)
			}
			pending = pendingSupply{
				active:          true,
				beneficiary:     beneficiary,
				from:            from,
				amount:          amount,
				expectedBenMin:  curBen + amount,
				expectedFromMin: curFrom + amount,
				accAtSupply:     accYieldPerShare,
			}
		} else {
			acct := getOrCreateYieldAcct(beneficiary)
			settleAcctKnown(acct, acct.KnownShares, accYieldPerShare)
			nextShares, ok := fp.AddU64(acct.KnownShares, amount)
			if !ok {
				return types.ErrInvalidAmount
			}
			setUserKnownShares(acct, nextShares, accYieldPerShare)
		}
	}

	storage_vault_v3.TransferSharesFrom(cross(cur), from, selfAddr, amount)
	return nil
}

// TransferOut stays unblocked even when paused or storage_vault_v2 is paused so liquidations & withdrawals never freeze.
func (a *stGnotAdapter) TransferOut(cur realm, to address, amount uint64, _ string) error {
	if cur.Previous().Address() != coreAddr {
		return types.ErrUnauthorized
	}
	if amount == 0 || !to.IsValid() || to == selfAddr {
		return types.ErrInvalidAmount
	}

	syncGlobalYield(cur)
	flushPendingSyncWithWithdraw(amount)
	reconcileDecreasedHolders(to, amount)

	storage_vault_v3.TransferShares(cross(cur), to, amount)
	return nil
}

// ---------------------------------------------------------------- NAV PriceOracle ("stgnot_nav_v2")

func isStGnotFeed(feedID string) bool {
	return feedID == FeedStGnotUSD
}

func splitObsPair(packedObs string) (string, string) {
	idx := strings.Index(packedObs, "||")
	if idx < 0 {
		return packedObs, ""
	}
	return packedObs[:idx], packedObs[idx+2:]
}

func computeRawNavUSD8(gnotUSD8 uint64) (uint64, bool) {
	if gnotUSD8 == 0 {
		return 0, false
	}
	sharePriceWad := storage_vault_v3.SharePriceWad()
	if sharePriceWad == 0 {
		return 0, false
	}
	rawNav, ok := fp.MulDivDown(gnotUSD8, sharePriceWad, fp.WAD)
	if !ok {
		return 0, false
	}
	if rawNav == 0 {
		rawNav = 1
	}
	return rawNav, true
}

func computeDiscountedNavUSD8(gnotUSD8 uint64) (uint64, bool) {
	rawNav, ok := computeRawNavUSD8(gnotUSD8)
	if !ok {
		return 0, false
	}
	effHaircut := EffectiveHaircutBps()
	discNav, okD := fp.MulDivDown(rawNav, fp.BpsScale-effHaircut, fp.BpsScale)
	if !okD {
		return 0, false
	}
	if discNav == 0 && fp.BpsScale > effHaircut {
		discNav = 1
	}
	if discNav == 0 {
		return 0, false
	}
	return discNav, true
}

// GetPriceUSD8 stays unblocked during adapter/vault pause so core_v1 liquidations never freeze.
func (o *stGnotOracle) GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (uint64, uint64, bool) {
	if !isStGnotFeed(collFeedID) && !isStGnotFeed(loanFeedID) {
		return oracle_adapter_v3.OracleHandle().GetPriceUSD8(cross(cur), collFeedID, loanFeedID, packedObs)
	}
	collObs, loanObs := splitObsPair(packedObs)

	var collUSD8, loanUSD8 uint64
	if isStGnotFeed(collFeedID) {
		gnotPx, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), FeedGnotUSD, collObs, 0)
		if !ok {
			return 0, 0, false
		}
		nav, okN := computeDiscountedNavUSD8(gnotPx)
		if !okN {
			return 0, 0, false
		}
		collUSD8 = nav
	} else {
		p, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), collFeedID, collObs, 0)
		if !ok || p == 0 {
			return 0, 0, false
		}
		collUSD8 = p
	}

	if isStGnotFeed(loanFeedID) {
		gnotPx, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), FeedGnotUSD, loanObs, 0)
		if !ok {
			return 0, 0, false
		}
		nav, okN := computeRawNavUSD8(gnotPx)
		if !okN {
			return 0, 0, false
		}
		loanUSD8 = nav
	} else {
		p, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), loanFeedID, loanObs, 0)
		if !ok || p == 0 {
			return 0, 0, false
		}
		loanUSD8 = p
	}

	return collUSD8, loanUSD8, true
}

func (o *stGnotOracle) GetPriceReadOnly(collFeedID, loanFeedID string) (uint64, uint64, bool) {
	base := oracle_adapter_v3.OracleHandle()
	if !isStGnotFeed(collFeedID) && !isStGnotFeed(loanFeedID) {
		return base.GetPriceReadOnly(collFeedID, loanFeedID)
	}
	gnotPx, _, gStale := base.GetPriceReadOnly(FeedGnotUSD, FeedGnotUSD)

	var cUSD8, lUSD8 uint64
	var cStale, lStale bool

	if isStGnotFeed(collFeedID) {
		nav, ok := computeDiscountedNavUSD8(gnotPx)
		cUSD8 = nav
		cStale = paused || storage_vault_v3.IsPaused() || gStale || !ok
	} else {
		c, _, st := base.GetPriceReadOnly(collFeedID, collFeedID)
		cUSD8 = c
		cStale = st
	}

	if isStGnotFeed(loanFeedID) {
		nav, ok := computeRawNavUSD8(gnotPx)
		lUSD8 = nav
		lStale = paused || storage_vault_v3.IsPaused() || gStale || !ok
	} else {
		_, l, st := base.GetPriceReadOnly(loanFeedID, loanFeedID)
		lUSD8 = l
		lStale = st
	}

	return cUSD8, lUSD8, cStale || lStale
}

func (o *stGnotOracle) AssertBridgeHealthy(reserveID string) {
	oracle_adapter_v3.OracleHandle().AssertBridgeHealthy(reserveID)
}

func (o *stGnotOracle) IsSafeMode(feedID string) bool {
	if paused {
		return true
	}
	base := oracle_adapter_v3.OracleHandle()
	if !isStGnotFeed(feedID) {
		return base.IsSafeMode(feedID)
	}
	if storage_vault_v3.IsPaused() || base.IsSafeMode(FeedGnotUSD) {
		return true
	}
	if storage_vault_v3.UtilizationBps() >= maxSafeUtilBps {
		return true
	}
	return false
}

// ---------------------------------------------------------------- Self-Repaying Yield Harvest & Claim

func SyncBorrowerPosition(cur realm, marketID string, borrower address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if !borrower.IsValid() || borrower == selfAddr || borrower == coreAddr {
		panic(types.ErrInvalidConfig)
	}
	mp, _, okM := core_v1.GetMarket(marketID)
	if !okM || !isValidAdapterMarket(mp) {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)
	flushPendingSync()
	syncGlobalYield(cur)
	acct := reconcileUserCollateral(borrower)
	return acct.PendingAusd
}

// HarvestAndRepay repays borrower debt in core_v1 using already-net-of-protocol-fee
// yield from storage_vault_v2 (10% fee collected inside syncGlobalYield; P1-3 fix).
func HarvestAndRepay(cur realm, marketID string, borrower address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if !borrower.IsValid() || borrower == selfAddr || borrower == coreAddr {
		panic(types.ErrInvalidConfig)
	}
	mp, _, okM := core_v1.GetMarket(marketID)
	if !okM || !isValidAdapterMarket(mp) || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != ausd.RegistryKey {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)

	caller := cur.Previous().Address()
	now := time.Now().Unix()
	hk := marketID + ":" + borrower.String()
	if harvestCooldownSec > 0 {
		if lv := harvestTimes.Get(hk); lv != nil {
			if now < lv.(int64)+harvestCooldownSec {
				panic(ErrHarvestCooldown)
			}
		}
	}

	flushPendingSync()
	syncGlobalYield(cur)
	acct := reconcileUserCollateral(borrower)
	if acct.PendingAusd == 0 {
		panic(ErrNothingToHarvest)
	}

	core_v1.AccrueInterest(cross(cur), marketID)
	_, mState, _ := core_v1.GetMarket(marketID)
	pos := core_v1.GetPosition(marketID, borrower)
	if pos.BorrowShares == 0 || mState.TotalBorrowShares == 0 {
		panic(ErrNoActiveDebt)
	}

	// P2-2 fix: mirror core_v1.Repay full-share exact payoff when sole/last borrower.
	var curDebt uint64
	if pos.BorrowShares == mState.TotalBorrowShares {
		curDebt = mState.TotalBorrowAssets
	} else {
		var okD bool
		curDebt, okD = math.ToAssetsUp(pos.BorrowShares, mState.TotalBorrowAssets, mState.TotalBorrowShares)
		if !okD {
			panic(types.ErrInvalidAmount)
		}
	}
	if curDebt == 0 {
		panic(ErrNoActiveDebt)
	}

	avail := acct.PendingAusd
	billable := fp.MinU64(avail, curDebt)
	var keeperCut uint64
	if keeperBountyBps > 0 && caller != borrower && caller.IsValid() && caller != selfAddr {
		keeperCut, _ = fp.MulDivDown(billable, keeperBountyBps, fp.BpsScale)
	}
	repayBudget := fp.SatSubU64(avail, keeperCut)
	if repayBudget == 0 {
		panic(ErrSubDustHarvest)
	}

	var repaid uint64
	if repayBudget >= curDebt {
		approveCap := curDebt + 1
		if approveCap > repayBudget {
			approveCap = repayBudget
		}
		grc20reg.Approve(0, cur, ausd.RegistryKey, coreAddr, mustInt64(approveCap))
		rAssets, _ := core_v1.Repay(cross(cur), marketID, 0, pos.BorrowShares, borrower)
		repaid = rAssets
	} else {
		repayShares, okSh := math.ToSharesDown(repayBudget, mState.TotalBorrowAssets, mState.TotalBorrowShares)
		if !okSh || repayShares == 0 {
			panic(ErrSubDustHarvest)
		}
		grc20reg.Approve(0, cur, ausd.RegistryKey, coreAddr, mustInt64(repayBudget))
		rAssets, _ := core_v1.Repay(cross(cur), marketID, repayBudget, 0, borrower)
		repaid = rAssets
	}
	// Reset zero residual allowance cleanly after BOTH full and partial repay branches.
	grc20reg.Approve(0, cur, ausd.RegistryKey, coreAddr, 0)

	consumed := keeperCut + repaid
	if consumed > acct.PendingAusd || consumed > totalPendingAusd {
		panic(types.ErrInvariantBroken)
	}
	acct.PendingAusd -= consumed
	totalPendingAusd -= consumed
	acct.TotalRepaidAusd += repaid
	acct.LastHarvestAt = now
	acct.HarvestCount++
	harvestTimes.Set(hk, now)

	if keeperCut > 0 {
		totalKeeperBountiesAusd += keeperCut
		grc20reg.Transfer(0, cur, ausd.RegistryKey, caller, mustInt64(keeperCut))
	}

	totalHarvestedAusd += consumed
	totalRepaidAusd += repaid
	totalHarvests++

	chain.Emit(
		"StGnotYieldHarvested",
		"market_id", marketID,
		"borrower", borrower.String(),
		"caller", caller.String(),
		"repaid_ausd", strconv.FormatUint(repaid, 10),
		"keeper_bounty_ausd", strconv.FormatUint(keeperCut, 10),
	)
	return repaid
}

func ClaimCollateralYield(cur realm, marketID string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() || caller == selfAddr || caller == coreAddr {
		panic(types.ErrInvalidConfig)
	}
	if marketID != "" {
		mp, _, okM := core_v1.GetMarket(marketID)
		if !okM || mp.CollAssetID != AdapterID {
			panic(types.ErrInvalidConfig)
		}
		registerMarketSeen(marketID)
	}

	flushPendingSync()
	syncGlobalYield(cur)
	acct := reconcileUserCollateral(caller)
	for _, mID := range marketIDs {
		if core_v1.GetPosition(mID, caller).BorrowShares > 0 {
			panic(ErrActiveDebtUseHarvest)
		}
	}
	if acct.PendingAusd == 0 {
		return 0
	}
	amt := acct.PendingAusd
	if amt > totalPendingAusd {
		panic(types.ErrInvariantBroken)
	}
	acct.PendingAusd = 0
	totalPendingAusd -= amt
	acct.TotalClaimedAusd += amt
	totalUserClaimedAusd += amt
	grc20reg.Transfer(0, cur, ausd.RegistryKey, caller, mustInt64(amt))

	chain.Emit("StGnotYieldClaimed", "user", caller.String(), "amount_ausd", strconv.FormatUint(amt, 10))
	return amt
}

// ---------------------------------------------------------------- Invariants & Observability

// CheckInvariants verifies aUSD backing & holder escrow parity read-only in O(1) (no state mutation).
func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("adp_stgnot_v3 invariant: non-zero reentrancyDepth")
	}
	escrow := storage_vault_v3.BalanceOfShares(selfAddr)
	effectiveKnown := totalKnownShares
	if pending.active && len(marketIDs) > 0 {
		if totalCoreCollateralAcrossTrackedMarkets(pending.beneficiary) >= pending.expectedBenMin ||
			(pending.from != pending.beneficiary && totalCoreCollateralAcrossTrackedMarkets(pending.from) >= pending.expectedFromMin) {
			effectiveKnown += pending.amount
		}
	}
	if effectiveKnown > escrow {
		return errors.New("adp_stgnot_v3 invariant: effectiveKnown > escrowShares")
	}
	required := totalPendingAusd + treasuryFeeAusd
	bal := safeAusdBalance(selfAddr)
	if bal < required {
		return errors.New("adp_stgnot_v3 invariant: ausd balance < pending + treasury fees")
	}
	return nil
}

func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func ExportStGnotAdapterJSON() string {
	escrow := storage_vault_v3.BalanceOfShares(selfAddr)
	gnotPx, _, stale := oracle_adapter_v3.OracleHandle().GetPriceReadOnly(FeedGnotUSD, FeedGnotUSD)
	navUSD8, okNav := computeDiscountedNavUSD8(gnotPx)
	if !okNav {
		navUSD8 = 0
	}
	return `{"adapter_id":"` + AdapterID + `"` +
		`,"oracle_id":"` + OracleID + `"` +
		`,"address":"` + selfAddr.String() + `"` +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"safe_mode":` + strconv.FormatBool(oracleSingleton.IsSafeMode(FeedStGnotUSD)) +
		`,"oracle_stale":` + strconv.FormatBool(stale) +
		`,"escrow_shares":` + strconv.FormatUint(escrow, 10) +
		`,"share_price_wad":` + strconv.FormatUint(storage_vault_v3.SharePriceWad(), 10) +
		`,"discounted_nav_usd8":` + strconv.FormatUint(navUSD8, 10) +
		`,"haircut_bps":` + strconv.FormatUint(EffectiveHaircutBps(), 10) +
		`,"max_safe_util_bps":` + strconv.FormatUint(maxSafeUtilBps, 10) +
		`,"harvest_fee_bps":` + strconv.FormatUint(harvestFeeBps, 10) +
		`,"keeper_bounty_bps":` + strconv.FormatUint(keeperBountyBps, 10) +
		`,"total_claimed_vault_ausd":` + strconv.FormatUint(totalClaimedFromVaultAusd, 10) +
		`,"total_repaid_ausd":` + strconv.FormatUint(totalRepaidAusd, 10) +
		`,"total_treasury_fees_ausd":` + strconv.FormatUint(totalTreasuryFeesAusd, 10) +
		`,"treasury_fee_ausd":` + strconv.FormatUint(treasuryFeeAusd, 10) +
		`,"total_harvests":` + strconv.FormatUint(totalHarvests, 10) + `}`
}

func Render(path string) string {
	_ = path
	return "# AstroLend stGNOT Adapter v2 (`adp_stgnot_v2`)\n\n" +
		"- Adapter ID: `" + AdapterID + "` (Decimals: `9`)\n" +
		"- Oracle ID: `" + OracleID + "`\n" +
		"- Escrowed Shares: `" + strconv.FormatUint(storage_vault_v3.BalanceOfShares(selfAddr), 10) + "`\n" +
		"- Effective Haircut: `" + strconv.FormatUint(EffectiveHaircutBps(), 10) + " bps`\n" +
		"- Self-Repaid Debt (uaUSD): `" + strconv.FormatUint(totalRepaidAusd, 10) + "`\n" +
		"- Harvests Executed: `" + strconv.FormatUint(totalHarvests, 10) + "`\n"
}
