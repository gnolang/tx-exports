// Package storage_vault_v2 implements AstroLend's hardened, zero-redeploy v2 Gno Storage
// Deposit Custody Core & Commercial Revenue Ledger.
//
// Security Hardening Over v1:
//   - P0-2: BindPrunable restricted strictly to target realm PkgPath or admin; sponsored tenants cannot UnbindPrunable.
//   - P0-3: U128 accAusdPerShare accumulator + permanent dead-share floor (never bricks at low shares).
//   - P0-4: Explicit per-lease ClosedLeaseRefund(leaseID) tracking (no shared balance guessing).
//   - P1-4 / K-5: Never advances LastCumRentRateWad when rentAusd==0; eliminates duplicate Ed25519 verifications.
//   - P1-5 / P2-4: LiquidateLease & authorized share transfers work when paused; handles dust collateral cleanly.
//   - P1-6: O(1) lender accounting (totalLenderShares + totalLenderPendingAusd) so CheckInvariants scales O(1) in lenders.
//   - P2-1: Weighted linear yield stream end time avoids exponential stream starvation.
//   - P2-3: Propagates withdrawCooldownSec across share transfers; SharePriceWad fails closed to 0 on 100% bad debt.
//   - P3-3: Cross-realm DepositGnotExact / RepayStorageGnotExact support for storage_bonds_v1.
package storage_vault_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/storage_if"
	"gno.land/p/nym-astro000/astrolend_beta/ttl_v2"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astrolend_beta/bounty_dutch_v2"
	"gno.land/r/nym-astro000/astrolend_beta/oracle_adapter_v3"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"

	DefaultStoragePriceUgnotPerByte uint64 = 100     // vm:p:storage_price = "100ugnot"
	MinStoragePriceUgnotPerByte     uint64 = 1
	MaxStoragePriceUgnotPerByte     uint64 = 1_000_000
	MinLeaseUgnot                   uint64 = 100_000 // 1,000 bytes (0.1 GNOT)
	MinFirstDepositUgnot            uint64 = 10_000  // 0.01 GNOT minimum initial deposit for dead-share floor
	DeadSharesFloor                 uint64 = 1_000   // 1 ugnot worth of initial shares permanently locked

	YieldScale uint64 = fp.WAD // 1e18 WAD share reward scale

	DefaultMinCollRatioBps    uint64 = 16_000 // 160.00%
	DefaultLiqRatioBps        uint64 = 12_500 // 125.00%
	DefaultLiqBonusBps        uint64 = 500    // 5.00%
	DefaultProtocolFeeBps     uint64 = 1_500  // 15.00% on storage rent
	DefaultOriginationFeeBps  uint64 = 50     // 0.50% on newly leased principal value
	DefaultSweeperProtoFeeBps uint64 = 1_000  // 10.00% protocol rake on gross sweeper bounty
	DefaultMaxUtilizationBps  uint64 = 8_500  // 85.00% pool utilization cap (leaves 15% withdrawal buffer)
	DefaultMaxSingleLeaseBps  uint64 = 2_500  // 25.00% single-lease cap
	DefaultSingleLeaseFloorUg uint64 = 10_000_000
	DefaultMaxSponsorShareBps uint64 = 4_000 // 40.00% cumulative per-sponsor cap
	DefaultSponsorLeaseFloorUg uint64 = 10_000_000
	DefaultInsuranceResBps    uint64 = 5_000 // 50.00% of fees -> insurance reserve

	MaxOriginationFeeBps  uint64 = 200   // 2.00% hard ceiling
	MaxProtocolFeeBps     uint64 = 3_000 // 30.00% hard ceiling
	MaxSweeperProtoFeeBps uint64 = 2_000 // 20.00% hard ceiling

	DefaultYieldStreamSec      int64 = 86_400
	DefaultWithdrawCooldownSec int64 = 900
	DefaultMinSweepIntervalSec int64 = 60
	MaxYieldStreamSec          int64 = 30 * 86_400
	MaxWithdrawCooldownSec     int64 = 7 * 86_400
	MaxMinSweepIntervalSec     int64 = 3_600

	BaseRentAprBps uint64 = 400
	KinkUtilBps    uint64 = 8_500
	KinkRentAprBps uint64 = 1_200
	MaxRentAprBps  uint64 = 15_000 // 150.00% max utilization APR

	MaxBountyPerItemAusd  uint64 = 10_000_000
	MaxBountyPerSweepAusd uint64 = 50_000_000
	MaxFreedBytesPerItem  uint64 = 4_096

	DefaultGnotFeedID = "GNOT/USD"
	DefaultAusdFeedID = "AUSD/USD"
	maxInt64          = uint64(1<<63 - 1)
)

var (
	ErrLeaseNotFound      = errors.New("storage_vault_v3: lease not found")
	ErrLeaseInactive      = errors.New("storage_vault_v3: lease is inactive")
	ErrLeaseNotEmpty      = errors.New("storage_vault_v3: leased ugnot principal still outstanding")
	ErrLeaseAlreadyRepaid = errors.New("storage_vault_v3: lease ugnot principal already zero")
	ErrNoPrunableBound    = errors.New("storage_vault_v3: no ttl_v2.Prunable realm bound to lease")
	ErrUnapprovedPrunable = errors.New("storage_vault_v3: target realm path not approved for pruning")
	ErrZeroYield          = errors.New("storage_vault_v3: no unclaimed aUSD yield")
	ErrWithdrawCooldown   = errors.New("storage_vault_v3: withdraw/transfer cooldown active after deposit")
	ErrUnexpectedCoins    = errors.New("storage_vault_v3: unexpected ugnot coins attached")
	ErrInsufficientAllow  = errors.New("storage_vault_v3: insufficient share allowance")
)

type LenderAccount struct {
	Shares              uint64
	LastAccAusdPerShare types_v2.U128
	PendingAusd         uint64
	LastDepositAt       int64
}

type StorageLease struct {
	ID                  uint64
	Tenant              address
	Sponsor             address
	RefundRecipient     address
	IsSponsored         bool
	Label               string
	TargetRealmPath     string
	LeasedUgnot         uint64
	LeasedBytes         uint64
	AusdBalance         uint64
	BountyPerItemAusd   uint64
	MaxBountyPerItem    uint64
	MaxBountySweepAusd  uint64
	LastGnotPriceUSD8   uint64
	CreatedAt           int64
	LastRentAccrual     int64
	LastCumRentRateWad  types_v2.U128
	LastSweepAt         int64
	TotalRentPaidAusd   uint64
	TotalOriginationFee uint64
	TotalPruned         uint64
	TotalFreedBytes     uint64
	TotalBountyPaidAusd uint64
	Active              bool
}

type vaultHandle struct{}

var (
	selfAddr        address
	admin           address
	pendingAdmin    address
	guardian        address
	treasury        address
	ausdTokenKey    string
	paused          bool
	reentrancyDepth int

	rentCurve    storage_if.RentCurve
	bountyPolicy storage_if.BountyPolicy

	minCollRatioBps     uint64 = DefaultMinCollRatioBps
	liqRatioBps         uint64 = DefaultLiqRatioBps
	liqBonusBps         uint64 = DefaultLiqBonusBps
	originationFeeBps   uint64 = DefaultOriginationFeeBps
	protocolFeeBps      uint64 = DefaultProtocolFeeBps
	sweeperProtoFeeBps  uint64 = DefaultSweeperProtoFeeBps
	maxUtilizationBps       uint64 = DefaultMaxUtilizationBps
	maxSingleLeaseBps       uint64 = DefaultMaxSingleLeaseBps
	maxSponsorShareBps      uint64 = DefaultMaxSponsorShareBps
	storagePriceUgnotPerByte uint64 = DefaultStoragePriceUgnotPerByte
	insuranceReserveBps     uint64 = DefaultInsuranceResBps
	yieldStreamDuration     int64  = DefaultYieldStreamSec
	withdrawCooldownSec     int64  = DefaultWithdrawCooldownSec
	minSweepIntervalSec     int64  = DefaultMinSweepIntervalSec

	totalGnotAssets         uint64
	totalLeasedGnot         uint64
	idleUgnot               uint64
	totalShares             uint64
	deadShares              uint64
	totalLenderShares       uint64
	totalLenderPendingAusd  uint64
	cumRentRateWad          types_v2.U128
	lastPoolSync            int64
	accAusdPerShare         types_v2.U128
	yieldStreamRemaining    uint64
	yieldStreamLast         int64
	yieldStreamEnd          int64
	totalTenantAusd         uint64
	totalUnclaimedYieldAusd uint64
	treasuryFeeAusd         uint64
	insuranceReserveAusd    uint64
	totalRentCollectedAusd  uint64
	totalOriginationFees    uint64
	totalSweeperFees        uint64
	totalBountiesPaidAusd   uint64
	totalPrunedItems        uint64
	totalFreedBytes         uint64
	totalBadDebtUgnot       uint64

	lenders              avl.Tree // address -> *LenderAccount
	shareAllowances      avl.Tree // "owner:spender" -> uint64
	leases               avl.Tree // zero-padded id -> *StorageLease
	activeLeases         avl.Tree // zero-padded id -> *StorageLease
	sponsorLeasedUgnot   avl.Tree // sponsor address -> uint64
	closedLeaseRefunds   avl.Tree // zero-padded id -> uint64
	prunables            avl.Tree // leaseIDStr -> ttl_v2.Prunable
	approvedPrunables    avl.Tree // pkgPath -> bool
	approvedSponsors     avl.Tree // address -> bool
	authorizedPaymasters avl.Tree // address -> bool
	authorizedShareOps   avl.Tree // address -> bool
	nextLeaseID          uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() || deployer == selfAddr {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
	treasury = deployer
	ausdTokenKey = ausd.RegistryKey
	bountyPolicy = bounty_dutch_v2.PolicyHandle()
}

func VaultHandle() storage_if.StorageVault { return &vaultHandle{} }

func Address() address                  { return selfAddr }
func Admin() address                    { return admin }
func PendingAdmin() address             { return pendingAdmin }
func Guardian() address                 { return guardian }
func Treasury() address                 { return treasury }
func IsPaused() bool                    { return paused }
func StoragePriceUgnotPerByte() uint64  { return storagePriceUgnotPerByte }
func MinSweepIntervalSec() int64        { return minSweepIntervalSec }
func TotalGnotAssets() uint64           { return totalGnotAssets }
func TotalLeasedGnot() uint64      { return totalLeasedGnot }
func IdleUgnot() uint64            { return idleUgnot }
func TotalShares() uint64          { return totalShares }
func DeadShares() uint64           { return deadShares }
func TotalTenantAusd() uint64      { return totalTenantAusd }
func TreasuryFeeAusd() uint64      { return treasuryFeeAusd }
func InsuranceReserveAusd() uint64 { return insuranceReserveAusd }
func UtilizationBps() uint64       { return CurrentUtilizationBps() }

func (v *vaultHandle) Address() address               { return Address() }
func (v *vaultHandle) IsPaused() bool                 { return IsPaused() }
func (v *vaultHandle) TotalGnotAssets() uint64        { return TotalGnotAssets() }
func (v *vaultHandle) TotalShares() uint64            { return TotalShares() }
func (v *vaultHandle) UtilizationBps() uint64         { return UtilizationBps() }
func (v *vaultHandle) SharePriceWad() uint64            { return SharePriceWad() }
func (v *vaultHandle) BalanceOfShares(o address) uint64 { return BalanceOfShares(o) }
func (v *vaultHandle) PendingYieldAusd(u address) uint64 {
	return PendingYieldAusd(u)
}
func (v *vaultHandle) CanTransferShares(owner address, shares uint64) error {
	return CanTransferShares(owner, shares)
}
func (v *vaultHandle) TransferSharesFrom(cur realm, from address, to address, shares uint64) {
	TransferSharesFrom(cur, from, to, shares)
}
func (v *vaultHandle) ClaimYield(cur realm) uint64    { return ClaimYield(cur) }
func (v *vaultHandle) TryClaimYield(cur realm) uint64 { return TryClaimYield(cur) }
func (v *vaultHandle) OpenSponsoredLease(
	cur realm,
	label, targetRealmPath string,
	tenant, sponsorAddr, refundRecipient address,
	leasedUgnot, ausdDeposit, baseBountyPerItemAusd, maxBountyPerItemAusd, maxBountySweepAusd uint64,
	packedObs string,
) uint64 {
	return OpenSponsoredLease(
		cur, label, targetRealmPath, tenant, sponsorAddr, refundRecipient,
		leasedUgnot, ausdDeposit, baseBountyPerItemAusd, maxBountyPerItemAusd, maxBountySweepAusd, packedObs,
	)
}
func (v *vaultHandle) TopUpRentAusd(cur realm, leaseID uint64, ausdAmount uint64) {
	TopUpRentAusd(cur, leaseID, ausdAmount)
}
func (v *vaultHandle) IsLeaseActive(leaseID uint64) bool { return IsLeaseActive(leaseID) }
func (v *vaultHandle) CheckInvariants() error            { return CheckInvariants() }

func IsPrunableApproved(pkgPath string) bool {
	if pkgPath == "" {
		return false
	}
	v := approvedPrunables.Get(pkgPath)
	return v != nil && v.(bool)
}

func IsSponsorApproved(sponsor address) bool {
	if !sponsor.IsValid() {
		return false
	}
	if sponsor == admin {
		return true
	}
	v := approvedSponsors.Get(sponsor.String())
	return v != nil && v.(bool)
}

func IsPaymasterAuthorized(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	v := authorizedPaymasters.Get(addr.String())
	return v != nil && v.(bool)
}

func IsShareOperatorAuthorized(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	v := authorizedShareOps.Get(addr.String())
	return v != nil && v.(bool)
}

func IsLeaseActive(leaseID uint64) bool {
	if leaseID == 0 {
		return false
	}
	v := activeLeases.Get(padLeaseID(leaseID))
	return v != nil && v.(*StorageLease).Active
}

func ClosedLeaseRefund(leaseID uint64) uint64 {
	if leaseID == 0 {
		return 0
	}
	v := closedLeaseRefunds.Get(padLeaseID(leaseID))
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func BalanceOfShares(user address) uint64 {
	v := lenders.Get(user.String())
	if v == nil {
		return 0
	}
	return v.(*LenderAccount).Shares
}

func AllowanceShares(owner, spender address) uint64 {
	v := shareAllowances.Get(owner.String() + ":" + spender.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

// P2-3 fix: fail closed to 0 on 100% bad debt (totalGnotAssets == 0 && totalShares > 0).
func SharePriceWad() uint64 {
	if totalShares == 0 {
		return fp.WAD
	}
	if totalGnotAssets == 0 {
		return 0
	}
	vAssets, okA := fp.AddU64(totalGnotAssets, fp.VirtualAssets)
	vShares, okS := fp.AddU64(totalShares, fp.VirtualShares)
	if !okA || !okS || vShares == 0 {
		return 0
	}
	sp, ok := fp.MulDivU128x64ToU64Floor(types_v2.Mul64(fp.WAD, fp.VirtualShares), vAssets, vShares)
	if !ok {
		return 0
	}
	return sp
}

// ---------------------------------------------------------------- Internal Helpers

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(types.ErrUnauthorized)
	}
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
		panic(ErrUnexpectedCoins)
	}
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func padLeaseID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 12 {
		return s
	}
	return strings.Repeat("0", 12-len(s)) + s
}

func leaseKey(id uint64) string {
	return strconv.FormatUint(id, 10)
}

func mustGetLease(id uint64) *StorageLease {
	v := leases.Get(padLeaseID(id))
	if v == nil {
		panic(ErrLeaseNotFound)
	}
	return v.(*StorageLease)
}

func LeaseSummary(leaseID uint64) (leasedUgnot uint64, ausdBalance uint64, active bool) {
	if leaseID == 0 {
		return 0, 0, false
	}
	v := leases.Get(padLeaseID(leaseID))
	if v == nil {
		return 0, 0, false
	}
	l := v.(*StorageLease)
	return l.LeasedUgnot, l.AusdBalance, l.Active
}

func getSponsorLeased(sponsor address) uint64 {
	v := sponsorLeasedUgnot.Get(sponsor.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func addSponsorLeased(sponsor address, amt uint64) {
	if amt == 0 {
		return
	}
	next, ok := fp.AddU64(getSponsorLeased(sponsor), amt)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	sponsorLeasedUgnot.Set(sponsor.String(), next)
}

func subSponsorLeased(sponsor address, amt uint64) {
	if amt == 0 {
		return
	}
	curVal := getSponsorLeased(sponsor)
	if amt >= curVal {
		sponsorLeasedUgnot.Remove(sponsor.String())
		return
	}
	sponsorLeasedUgnot.Set(sponsor.String(), curVal-amt)
}

func getOrCreateLender(user address) *LenderAccount {
	k := user.String()
	if v := lenders.Get(k); v != nil {
		return v.(*LenderAccount)
	}
	a := &LenderAccount{
		LastAccAusdPerShare: accAusdPerShare,
	}
	lenders.Set(k, a)
	return a
}

func saveOrPruneLender(user address, acct *LenderAccount) {
	k := user.String()
	if acct.Shares == 0 && acct.PendingAusd == 0 {
		lenders.Remove(k)
		return
	}
	lenders.Set(k, acct)
}

func rewardDelta(shares uint64, fromAcc, toAcc types_v2.U128) uint64 {
	if shares == 0 {
		return 0
	}
	diff, underflow := toAcc.Sub(fromAcc)
	if underflow || diff.IsZero() {
		return 0
	}
	delta, okM := fp.MulDivU128x64ToU64Floor(diff, shares, YieldScale)
	if !okM {
		panic(types.ErrInvalidAmount)
	}
	return delta
}

func settleLender(acct *LenderAccount) {
	delta := rewardDelta(acct.Shares, acct.LastAccAusdPerShare, accAusdPerShare)
	if delta > 0 {
		nextPend, okP := fp.AddU64(acct.PendingAusd, delta)
		nextTotP, okT := fp.AddU64(totalLenderPendingAusd, delta)
		if !okP || !okT {
			panic(types.ErrInvalidAmount)
		}
		acct.PendingAusd = nextPend
		totalLenderPendingAusd = nextTotP
	}
	acct.LastAccAusdPerShare = accAusdPerShare
}

// STR-C2 / P0-3 fix: divides only over live totalLenderShares (excluding deadShares), using U128 accAusdPerShare.
func creditStreamToAcc(amt uint64) {
	if amt == 0 {
		return
	}
	if totalLenderShares > 0 {
		deltaPerShare, okD := fp.MulDivU128x64Down(types_v2.Mul64(amt, YieldScale), 1, totalLenderShares)
		if okD && !deltaPerShare.IsZero() {
			nextAcc, ov := accAusdPerShare.Add(deltaPerShare)
			if !ov {
				nextUncl, okU := fp.AddU64(totalUnclaimedYieldAusd, amt)
				if okU {
					accAusdPerShare = nextAcc
					totalUnclaimedYieldAusd = nextUncl
					return
				}
			}
		}
	}
	treasuryFeeAusd += amt
}

// STR-H13 / P2-1 fix: U128 weighted end-time extension + checked stream addition.
func enqueueYieldStream(now int64, lenderAmt uint64) {
	if lenderAmt == 0 {
		return
	}
	if yieldStreamDuration <= 0 {
		creditStreamToAcc(lenderAmt)
		return
	}
	if yieldStreamRemaining == 0 || now >= yieldStreamEnd {
		nextRem, okS := fp.AddU64(yieldStreamRemaining, lenderAmt)
		if !okS {
			panic(types.ErrInvalidAmount)
		}
		yieldStreamRemaining = nextRem
		yieldStreamLast = now
		yieldStreamEnd = now + yieldStreamDuration
		return
	}
	oldRem := yieldStreamRemaining
	remSec := uint64(yieldStreamEnd - now)
	newTotal, okSum := fp.AddU64(oldRem, lenderAmt)
	if !okSum || newTotal == 0 {
		panic(types.ErrInvalidAmount)
	}
	weightedA := types_v2.Mul64(oldRem, remSec)
	weightedB := types_v2.Mul64(lenderAmt, uint64(yieldStreamDuration))
	weightedNum, ovW := weightedA.Add(weightedB)
	var effDur int64 = yieldStreamDuration
	if !ovW {
		if avg64, okAvg := fp.MulDivU128x64ToU64Floor(weightedNum, 1, newTotal); okAvg {
			avg := int64(avg64)
			if avg64 > maxInt64 {
				avg = yieldStreamDuration
			}
			if avg < 1 {
				avg = 1
			}
			if avg < yieldStreamDuration {
				effDur = avg
			}
		}
	}
	yieldStreamRemaining = newTotal
	yieldStreamLast = now
	yieldStreamEnd = now + effDur
}

func dripYield(now int64) {
	if yieldStreamRemaining == 0 {
		yieldStreamLast = now
		return
	}
	if now <= yieldStreamLast {
		return
	}
	var released uint64
	if yieldStreamEnd <= yieldStreamLast || now >= yieldStreamEnd {
		released = yieldStreamRemaining
		yieldStreamRemaining = 0
		yieldStreamLast = now
	} else {
		elapsed := uint64(now - yieldStreamLast)
		remDur := uint64(yieldStreamEnd - yieldStreamLast)
		r, ok := fp.MulDivDown(yieldStreamRemaining, elapsed, remDur)
		if ok {
			released = r
		}
		if released > yieldStreamRemaining {
			released = yieldStreamRemaining
		}
		yieldStreamRemaining -= released
		yieldStreamLast = now
	}
	creditStreamToAcc(released)
}

func syncPoolIndices(now int64) {
	if lastPoolSync == 0 {
		lastPoolSync = now
		yieldStreamLast = now
		return
	}
	if now <= lastPoolSync {
		return
	}
	dt := uint64(now - lastPoolSync)
	if totalLeasedGnot > 0 {
		aprBps := CurrentRentAprBps()
		if aprBps > 0 {
			deltaRate, ok := fp.MulDivU128x64Down(types_v2.Mul64(aprBps, dt), fp.WAD, fp.BpsScale*fp.SecPerYear)
			if ok {
				if deltaRate.IsZero() {
					deltaRate = types_v2.Mul64(1, 1)
				}
				if nextCum, ov := cumRentRateWad.Add(deltaRate); !ov {
					cumRentRateWad = nextCum
				}
			}
		}
	}
	dripYield(now)
	lastPoolSync = now
}

func previewExtraDripAt(now int64) uint64 {
	if yieldStreamRemaining == 0 || totalLenderShares == 0 || now <= yieldStreamLast {
		return 0
	}
	if yieldStreamEnd <= yieldStreamLast || now >= yieldStreamEnd {
		return yieldStreamRemaining
	}
	rel, ok := fp.MulDivDown(yieldStreamRemaining, uint64(now-yieldStreamLast), uint64(yieldStreamEnd-yieldStreamLast))
	if !ok {
		return 0
	}
	if rel > yieldStreamRemaining {
		return yieldStreamRemaining
	}
	return rel
}

func PendingYieldAusd(user address) uint64 {
	v := lenders.Get(user.String())
	if v == nil {
		return 0
	}
	acct := v.(*LenderAccount)
	effAcc := accAusdPerShare
	if extra := previewExtraDripAt(time.Now().Unix()); extra > 0 && totalLenderShares > 0 {
		if delta, okD := fp.MulDivU128x64Down(types_v2.Mul64(extra, YieldScale), 1, totalLenderShares); okD {
			if nextAcc, ov := effAcc.Add(delta); !ov {
				effAcc = nextAcc
			}
		}
	}
	unsettled := rewardDelta(acct.Shares, acct.LastAccAusdPerShare, effAcc)
	return acct.PendingAusd + unsettled
}

func pullAusd(cur realm, from address, amount uint64) {
	if amount == 0 {
		return
	}
	if !from.IsValid() || from == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	tok := grc20reg.Get(ausdTokenKey)
	if tok == nil {
		panic(types.ErrInvalidConfig)
	}
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, ausdTokenKey, from, selfAddr, mustInt64(amount))
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != amount {
		panic(types.ErrInvalidAmount)
	}
}

func pushAusd(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	grc20reg.Transfer(0, cur, ausdTokenKey, to, mustInt64(amount))
}

func sendUgnot(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: mustInt64(amount)}})
}

// checkSentUgnot supports EOA OriginSend as well as authorized cross-realm coin forwards.
func checkSentUgnot(cur realm, minExpected uint64, exactRealmAmt uint64) uint64 {
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if bal < 0 {
		panic(types.ErrInvalidAmount)
	}
	var sent uint64
	if cur.Previous().IsUserCall() {
		send := unsafe.OriginSend()
		if len(send) != 1 || send[0].Denom != "ugnot" || send[0].Amount <= 0 {
			panic(types.ErrInvalidAmount)
		}
		sent64 := send[0].Amount
		if uint64(sent64) < minExpected {
			panic(types.ErrInvalidAmount)
		}
		if exactRealmAmt > 0 && uint64(sent64) != exactRealmAmt {
			panic(types.ErrInvalidAmount)
		}
		sent = uint64(sent64)
	} else {
		caller := cur.Previous().Address()
		if !IsPaymasterAuthorized(caller) && !IsShareOperatorAuthorized(caller) && caller != admin {
			panic(types.ErrUnauthorized)
		}
		if exactRealmAmt < minExpected || exactRealmAmt == 0 {
			panic(types.ErrInvalidAmount)
		}
		sent = exactRealmAmt
	}
	reqBal, okBal := fp.AddU64(idleUgnot, sent)
	if !okBal || uint64(bal) < reqBal {
		panic(types.ErrInvalidAmount)
	}
	return sent
}

func splitProtocolFee(fee uint64) {
	if fee == 0 {
		return
	}
	insAmt, _ := fp.MulDivDown(fee, insuranceReserveBps, fp.BpsScale)
	insuranceReserveAusd += insAmt
	treasuryFeeAusd += fee - insAmt
}

// ---------------------------------------------------------------- Utilization & Rent Rate Model

func CurrentUtilizationBps() uint64 {
	if totalGnotAssets == 0 || totalLeasedGnot == 0 {
		return 0
	}
	if totalLeasedGnot >= totalGnotAssets {
		return fp.BpsScale
	}
	u, ok := fp.MulDivDown(totalLeasedGnot, fp.BpsScale, totalGnotAssets)
	if !ok {
		return fp.BpsScale
	}
	return u
}

func CurrentRentAprBps() uint64 {
	u := CurrentUtilizationBps()
	if rentCurve != nil {
		apr := rentCurve.RentAprBps(u)
		if apr > MaxRentAprBps {
			return MaxRentAprBps
		}
		return apr
	}
	if u <= KinkUtilBps {
		add, _ := fp.MulDivDown(u, KinkRentAprBps-BaseRentAprBps, KinkUtilBps)
		return BaseRentAprBps + add
	}
	excess := u - KinkUtilBps
	denom := fp.BpsScale - KinkUtilBps
	add, _ := fp.MulDivDown(excess, MaxRentAprBps-KinkRentAprBps, denom)
	return KinkRentAprBps + add
}

func readGnotAusdPrice(lease *StorageLease) (gnotUSD8 uint64, ausdUSD8 uint64, fresh bool) {
	ora := oracle_adapter_v3.OracleHandle()
	if ora != nil {
		gp, ap, stale := ora.GetPriceReadOnly(DefaultGnotFeedID, DefaultAusdFeedID)
		if !stale && !ora.IsSafeMode(DefaultGnotFeedID) && !ora.IsSafeMode(DefaultAusdFeedID) && gp > 0 && ap > 0 {
			return gp, ap, true
		}
		if gp > 0 {
			if ap == 0 {
				ap = fp.PriceScale
			}
			return gp, ap, false
		}
	}
	if lease.LastGnotPriceUSD8 > 0 {
		return lease.LastGnotPriceUSD8, fp.PriceScale, false
	}
	return 0, 0, false
}

func requiredCollateralAusd(ugnotAmt, gnotUSD8, ausdUSD8, ratioBps uint64) uint64 {
	if ugnotAmt == 0 || ratioBps == 0 {
		return 0
	}
	numUSD := types_v2.Mul64(ugnotAmt, gnotUSD8)
	valUp, ok1 := fp.MulDivU128x64ToU64Ceil(numUSD, 1, ausdUSD8)
	if !ok1 {
		panic(types.ErrInvalidAmount)
	}
	req, ok2 := fp.MulDivUp(valUp, ratioBps, fp.BpsScale)
	if !ok2 {
		panic(types.ErrInvalidAmount)
	}
	return req
}

// STR-H9 / P1-4 / K-5: requireStrictFresh disables fallback to stale read-only prices; M-4 uses U128 cumRentRateWad.
func accrueLeaseRentInternal(cur realm, lease *StorageLease, now int64, packedObs string, requireStrictFresh bool) (uint64, uint64, uint64, bool) {
	syncPoolIndices(now)
	var gnotUSD8, ausdUSD8 uint64
	var fresh bool
	if requireStrictFresh {
		gnotUSD8, ausdUSD8, fresh = oracle_adapter_v3.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	} else if packedObs != "" {
		gnotUSD8, ausdUSD8, fresh = oracle_adapter_v3.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
		if !fresh || gnotUSD8 == 0 || ausdUSD8 == 0 {
			gnotUSD8, ausdUSD8, fresh = readGnotAusdPrice(lease)
		}
	} else {
		gnotUSD8, ausdUSD8, fresh = readGnotAusdPrice(lease)
	}
	if fresh && gnotUSD8 > 0 {
		lease.LastGnotPriceUSD8 = gnotUSD8
	}

	if !lease.Active || lease.LeasedUgnot == 0 {
		lease.LastRentAccrual = now
		lease.LastCumRentRateWad = cumRentRateWad
		return 0, gnotUSD8, ausdUSD8, fresh
	}
	if cumRentRateWad.Cmp(lease.LastCumRentRateWad) <= 0 {
		if now > lease.LastRentAccrual {
			lease.LastRentAccrual = now
		}
		return 0, gnotUSD8, ausdUSD8, fresh
	}
	if gnotUSD8 == 0 || ausdUSD8 == 0 {
		return 0, gnotUSD8, ausdUSD8, fresh
	}
	if lease.AusdBalance == 0 {
		lease.LastCumRentRateWad = cumRentRateWad
		lease.LastRentAccrual = now
		return 0, gnotUSD8, ausdUSD8, fresh
	}

	deltaRateWad, underflow := cumRentRateWad.Sub(lease.LastCumRentRateWad)
	if underflow || deltaRateWad.IsZero() {
		return 0, gnotUSD8, ausdUSD8, fresh
	}
	leasedValAusd, ok1 := math.CollateralValueInLoan(lease.LeasedUgnot, gnotUSD8, ausdUSD8, 6, 6)
	if !ok1 || leasedValAusd == 0 {
		return 0, gnotUSD8, ausdUSD8, fresh
	}
	rentAusd, ok2 := fp.MulDivU128x64ToU64Floor(deltaRateWad, leasedValAusd, fp.WAD)
	if !ok2 {
		panic(types.ErrInvalidAmount)
	}
	if rentAusd == 0 {
		// P1-4: keep LastCumRentRateWad unadvanced so repeated 1s calls cannot erase accrued rent.
		return 0, gnotUSD8, ausdUSD8, fresh
	}

	lease.LastCumRentRateWad = cumRentRateWad
	lease.LastRentAccrual = now

	charged := fp.MinU64(rentAusd, lease.AusdBalance)
	lease.AusdBalance -= charged
	totalTenantAusd -= charged
	lease.TotalRentPaidAusd += charged
	totalRentCollectedAusd += charged

	fee, _ := fp.MulDivDown(charged, protocolFeeBps, fp.BpsScale)
	lenderAmt := charged - fee
	splitProtocolFee(fee)
	enqueueYieldStream(now, lenderAmt)

	chain.Emit(
		"StorageRentAccrued",
		"lease_id", leaseKey(lease.ID),
		"rent_ausd", strconv.FormatUint(charged, 10),
	)
	return charged, gnotUSD8, ausdUSD8, fresh
}

// ---------------------------------------------------------------- Governance & Zero-Redeploy Module Wiring

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("StorageVaultAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("StorageVaultAdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = address("")
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !g.IsValid() || g == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetTreasury(cur realm, t address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !t.IsValid() || t == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	treasury = t
}

func SetPaused(cur realm, p bool) {
	assertAdminOrGuardian(cur)
	rejectUnexpectedSend(cur)
	if !p && paused && cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
	paused = p
	chain.Emit("StorageVaultPaused", "paused", strconv.FormatBool(p))
}

func SetRentCurve(cur realm, curve storage_if.RentCurve) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	syncPoolIndices(time.Now().Unix())
	rentCurve = curve
	chain.Emit("StorageRentCurveUpdated", "custom", strconv.FormatBool(curve != nil))
}

func SetBountyPolicy(cur realm, policy storage_if.BountyPolicy) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	bountyPolicy = policy
	pid := "fixed"
	if policy != nil {
		pid = policy.PolicyID()
	}
	chain.Emit("StorageBountyPolicyUpdated", "policy_id", pid)
}

func UseDefaultDutchBounty(cur realm) {
	SetBountyPolicy(cur, bounty_dutch_v2.PolicyHandle())
}

func AuthorizePaymaster(cur realm, paymaster address, allowed bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !paymaster.IsValid() || paymaster == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		authorizedPaymasters.Remove(paymaster.String())
	} else {
		authorizedPaymasters.Set(paymaster.String(), true)
	}
	chain.Emit("StoragePaymasterAuthorized", "paymaster", paymaster.String(), "allowed", strconv.FormatBool(allowed))
}

func AuthorizeShareOperator(cur realm, operator address, allowed bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !operator.IsValid() || operator == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		authorizedShareOps.Remove(operator.String())
	} else {
		authorizedShareOps.Set(operator.String(), true)
	}
	chain.Emit("StorageShareOperatorAuthorized", "operator", operator.String(), "allowed", strconv.FormatBool(allowed))
}

func ApproveSponsor(cur realm, sponsor address, allowed bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !sponsor.IsValid() || sponsor == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		approvedSponsors.Remove(sponsor.String())
	} else {
		approvedSponsors.Set(sponsor.String(), true)
	}
	chain.Emit("StorageSponsorApproved", "sponsor", sponsor.String(), "allowed", strconv.FormatBool(allowed))
}

func ApprovePrunableRealm(cur realm, pkgPath string, allowed bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if pkgPath == "" {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		approvedPrunables.Remove(pkgPath)
	} else {
		approvedPrunables.Set(pkgPath, true)
	}
	chain.Emit("StoragePrunableApproved", "pkg_path", pkgPath, "allowed", strconv.FormatBool(allowed))
}

func SetRiskParams(cur realm, minCollBps, newLiqRatioBps, newLiqBonusBps, newProtFeeBps uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if minCollBps < 11_000 || minCollBps > 50_000 || newLiqRatioBps < 10_200 || newLiqRatioBps >= minCollBps {
		panic(types.ErrInvalidConfig)
	}
	if newLiqBonusBps > 1_000 || newProtFeeBps > MaxProtocolFeeBps || fp.BpsScale+newLiqBonusBps > newLiqRatioBps {
		panic(types.ErrInvalidConfig)
	}
	minCollRatioBps = minCollBps
	liqRatioBps = newLiqRatioBps
	liqBonusBps = newLiqBonusBps
	protocolFeeBps = newProtFeeBps
}

func SetFeeParams(cur realm, newOrigFeeBps, newProtFeeBps, newSweeperFeeBps, newInsResBps uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if newOrigFeeBps > MaxOriginationFeeBps ||
		newProtFeeBps > MaxProtocolFeeBps ||
		newSweeperFeeBps > MaxSweeperProtoFeeBps ||
		newInsResBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	originationFeeBps = newOrigFeeBps
	protocolFeeBps = newProtFeeBps
	sweeperProtoFeeBps = newSweeperFeeBps
	insuranceReserveBps = newInsResBps
	chain.Emit(
		"StorageFeeParamsSet",
		"orig_bps", strconv.FormatUint(newOrigFeeBps, 10),
		"rent_bps", strconv.FormatUint(newProtFeeBps, 10),
		"sweeper_bps", strconv.FormatUint(newSweeperFeeBps, 10),
		"insurance_bps", strconv.FormatUint(newInsResBps, 10),
	)
}

func SetCapParams(cur realm, newMaxUtilBps, newMaxSingleBps, newInsResBps uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if newMaxUtilBps < 2_000 || newMaxUtilBps > fp.BpsScale || newMaxSingleBps < 500 || newMaxSingleBps > fp.BpsScale || newInsResBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	maxUtilizationBps = newMaxUtilBps
	maxSingleLeaseBps = newMaxSingleBps
	insuranceReserveBps = newInsResBps
}

func SetMaxSponsorShareBps(cur realm, bps uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if bps < 500 || bps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	maxSponsorShareBps = bps
	chain.Emit("StorageMaxSponsorShareSet", "bps", strconv.FormatUint(bps, 10))
}

func SetStoragePriceUgnotPerByte(cur realm, price uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if price < MinStoragePriceUgnotPerByte || price > MaxStoragePriceUgnotPerByte {
		panic(types.ErrInvalidConfig)
	}
	storagePriceUgnotPerByte = price
	chain.Emit("StoragePricePerByteSet", "ugnot", strconv.FormatUint(price, 10))
}

func SetMinSweepIntervalSec(cur realm, sec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sec < 0 || sec > MaxMinSweepIntervalSec {
		panic(types.ErrInvalidConfig)
	}
	minSweepIntervalSec = sec
	chain.Emit("StorageMinSweepIntervalSet", "sec", strconv.FormatInt(sec, 10))
}

func SetTimingParams(cur realm, streamSec, cooldownSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if streamSec < 0 || streamSec > MaxYieldStreamSec || cooldownSec < 0 || cooldownSec > MaxWithdrawCooldownSec {
		panic(types.ErrInvalidConfig)
	}
	syncPoolIndices(time.Now().Unix())
	yieldStreamDuration = streamSec
	withdrawCooldownSec = cooldownSec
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
	pushAusd(cur, to, amt)
	chain.Emit("StorageTreasuryWithdrawn", "to", to.String(), "amount", strconv.FormatUint(amt, 10))
	return amt
}

func WithdrawInsuranceReserve(cur realm, to address, amount uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr || amount == 0 {
		panic(types.ErrInvalidConfig)
	}
	if amount > insuranceReserveAusd {
		panic(types.ErrInsufficientLiq)
	}
	insuranceReserveAusd -= amount
	pushAusd(cur, to, amount)
	chain.Emit("StorageInsuranceWithdrawn", "to", to.String(), "amount", strconv.FormatUint(amount, 10))
	return amount
}

func SweepSurplusUgnot(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if bal <= 0 || uint64(bal) <= idleUgnot {
		return 0
	}
	surplus := uint64(bal) - idleUgnot
	sendUgnot(cur, to, surplus)
	return surplus
}

// ---------------------------------------------------------------- Lender Functions (Deposit / Transferable stGNOT / Yield)

func depositGnotInternal(cur realm, sent uint64) uint64 {
	if paused {
		panic(types.ErrPaused)
	}
	if totalShares == 0 && sent < MinFirstDepositUgnot {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	syncPoolIndices(now)

	caller := cur.Previous().Address()
	acct := getOrCreateLender(caller)
	settleLender(acct)

	shares, okS := math.ToSharesDown(sent, totalGnotAssets, totalShares)
	if !okS || shares == 0 {
		panic(types.ErrZeroShares)
	}
	userShares := shares
	if deadShares == 0 {
		if shares <= DeadSharesFloor {
			panic(types.ErrZeroShares)
		}
		deadShares = DeadSharesFloor
		userShares = shares - DeadSharesFloor
	}

	nextAssets, okA := fp.AddU64(totalGnotAssets, sent)
	nextShares, okSh := fp.AddU64(totalShares, shares)
	nextUserShares, okU := fp.AddU64(acct.Shares, userShares)
	if !okA || !okSh || !okU {
		panic(types.ErrInvalidAmount)
	}

	totalGnotAssets = nextAssets
	idleUgnot += sent
	totalShares = nextShares
	totalLenderShares += userShares
	acct.Shares = nextUserShares
	acct.LastDepositAt = now
	acct.LastAccAusdPerShare = accAusdPerShare
	saveOrPruneLender(caller, acct)

	chain.Emit("StorageGnotDeposited", "lender", caller.String(), "ugnot", strconv.FormatUint(sent, 10), "shares", strconv.FormatUint(userShares, 10))
	return userShares
}

func DepositGnot(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1, 0)
	return depositGnotInternal(cur, sent)
}

func DepositGnotExact(cur realm, expectedUgnot uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1, expectedUgnot)
	return depositGnotInternal(cur, sent)
}

func ApproveShares(cur realm, spender address, amount uint64) {
	rejectUnexpectedSend(cur)
	if !spender.IsValid() || spender == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	owner := cur.Previous().Address()
	if !owner.IsValid() {
		panic(types.ErrUnauthorized)
	}
	key := owner.String() + ":" + spender.String()
	if amount == 0 {
		shareAllowances.Remove(key)
	} else {
		shareAllowances.Set(key, amount)
	}
	chain.Emit("StorageShareApproval", "owner", owner.String(), "spender", spender.String(), "shares", strconv.FormatUint(amount, 10))
}

func CanTransferShares(owner address, shares uint64) error {
	if paused && !IsShareOperatorAuthorized(owner) {
		return types.ErrPaused
	}
	if !owner.IsValid() || shares == 0 {
		return types.ErrInvalidAmount
	}
	v := lenders.Get(owner.String())
	if v == nil {
		return types.ErrInvalidAmount
	}
	acct := v.(*LenderAccount)
	if acct.Shares < shares {
		return types.ErrInvalidAmount
	}
	if withdrawCooldownSec > 0 && acct.LastDepositAt > 0 && time.Now().Unix() < acct.LastDepositAt+withdrawCooldownSec {
		return ErrWithdrawCooldown
	}
	return nil
}

// P1-5 & P2-3: authorized share operators can settle/unwind when paused; cooldown propagates on transfer.
func transferSharesInternal(from, to address, shares uint64, callerIsOp bool) {
	if paused && !callerIsOp {
		panic(types.ErrPaused)
	}
	if !from.IsValid() || !to.IsValid() || from == to || to == selfAddr || shares == 0 {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	syncPoolIndices(now)

	fv := lenders.Get(from.String())
	if fv == nil {
		panic(types.ErrInvalidAmount)
	}
	fromAcct := fv.(*LenderAccount)
	if fromAcct.Shares < shares {
		panic(types.ErrInvalidAmount)
	}
	if !callerIsOp && withdrawCooldownSec > 0 && fromAcct.LastDepositAt > 0 && now < fromAcct.LastDepositAt+withdrawCooldownSec {
		panic(ErrWithdrawCooldown)
	}

	toAcct := getOrCreateLender(to)
	settleLender(fromAcct)
	settleLender(toAcct)

	nextTo, okT := fp.AddU64(toAcct.Shares, shares)
	if !okT {
		panic(types.ErrInvalidAmount)
	}
	fromAcct.Shares -= shares
	toAcct.Shares = nextTo
	// L-1 / P2-3 fix: when an authorized share operator transfers newly deposited shares, propagate cooldown.
	if withdrawCooldownSec > 0 && fromAcct.LastDepositAt > 0 && now < fromAcct.LastDepositAt+withdrawCooldownSec {
		if fromAcct.LastDepositAt > toAcct.LastDepositAt {
			toAcct.LastDepositAt = fromAcct.LastDepositAt
		}
	}
	fromAcct.LastAccAusdPerShare = accAusdPerShare
	toAcct.LastAccAusdPerShare = accAusdPerShare

	saveOrPruneLender(from, fromAcct)
	saveOrPruneLender(to, toAcct)

	chain.Emit("StorageSharesTransferred", "from", from.String(), "to", to.String(), "shares", strconv.FormatUint(shares, 10))
}

func TransferShares(cur realm, to address, shares uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	transferSharesInternal(caller, to, shares, IsShareOperatorAuthorized(caller))
}

func TransferSharesFrom(cur realm, from address, to address, shares uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	if caller != from {
		key := from.String() + ":" + caller.String()
		av := shareAllowances.Get(key)
		if av == nil || av.(uint64) < shares {
			panic(ErrInsufficientAllow)
		}
		allow := av.(uint64)
		if allow != fp.MaxUint64 {
			rem := allow - shares
			if rem == 0 {
				shareAllowances.Remove(key)
			} else {
				shareAllowances.Set(key, rem)
			}
		}
	}
	transferSharesInternal(from, to, shares, IsShareOperatorAuthorized(caller))
}

func WithdrawGnot(cur realm, assets uint64, shares uint64) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if (assets == 0) == (shares == 0) {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	syncPoolIndices(now)

	caller := cur.Previous().Address()
	v := lenders.Get(caller.String())
	if v == nil {
		panic(types.ErrInvalidAmount)
	}
	acct := v.(*LenderAccount)
	if withdrawCooldownSec > 0 && acct.LastDepositAt > 0 && now < acct.LastDepositAt+withdrawCooldownSec {
		panic(ErrWithdrawCooldown)
	}
	settleLender(acct)

	if assets > 0 {
		s, ok := math.ToSharesUp(assets, totalGnotAssets, totalShares)
		if totalGnotAssets < totalShares && totalGnotAssets > 0 {
			if p, okP := fp.MulDivUp(assets, totalShares, totalGnotAssets); okP && (!ok || p > s) {
				s, ok = p, true
			}
		}
		if !ok || s == 0 {
			panic(types.ErrZeroShares)
		}
		shares = s
	} else {
		var a uint64
		var ok bool
		if shares == totalShares {
			a, ok = totalGnotAssets, totalGnotAssets > 0
		} else {
			a, ok = math.ToAssetsDown(shares, totalGnotAssets, totalShares)
			if totalGnotAssets < totalShares && totalShares > 0 {
				if p, okP := fp.MulDivDown(shares, totalGnotAssets, totalShares); okP && (!ok || p < a) {
					a, ok = p, true
				}
			}
		}
		if !ok || a == 0 {
			panic(types.ErrZeroAssets)
		}
		assets = a
	}

	if shares > acct.Shares {
		panic(types.ErrInvalidAmount)
	}
	if assets > idleUgnot {
		panic(types.ErrInsufficientLiq)
	}

	acct.Shares -= shares
	totalShares -= shares
	totalLenderShares -= shares
	totalGnotAssets -= assets
	idleUgnot -= assets
	acct.LastAccAusdPerShare = accAusdPerShare

	yieldPaid := acct.PendingAusd
	if yieldPaid > 0 {
		if yieldPaid > totalUnclaimedYieldAusd || yieldPaid > totalLenderPendingAusd {
			panic(types.ErrInvariantBroken)
		}
		acct.PendingAusd = 0
		totalLenderPendingAusd -= yieldPaid
		totalUnclaimedYieldAusd -= yieldPaid
	}
	saveOrPruneLender(caller, acct)

	if yieldPaid > 0 {
		pushAusd(cur, caller, yieldPaid)
	}
	sendUgnot(cur, caller, assets)

	chain.Emit("StorageGnotWithdrawn", "lender", caller.String(), "ugnot", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10), "yield_ausd", strconv.FormatUint(yieldPaid, 10))
	return assets, shares
}

func claimYieldInternal(cur realm, caller address, allowZero bool) uint64 {
	syncPoolIndices(time.Now().Unix())
	v := lenders.Get(caller.String())
	if v == nil {
		if allowZero {
			return 0
		}
		panic(ErrZeroYield)
	}
	acct := v.(*LenderAccount)
	settleLender(acct)
	payout := acct.PendingAusd
	if payout == 0 {
		if allowZero {
			return 0
		}
		panic(ErrZeroYield)
	}
	if payout > totalUnclaimedYieldAusd || payout > totalLenderPendingAusd {
		panic(types.ErrInvariantBroken)
	}
	acct.PendingAusd = 0
	totalLenderPendingAusd -= payout
	totalUnclaimedYieldAusd -= payout
	saveOrPruneLender(caller, acct)

	pushAusd(cur, caller, payout)
	chain.Emit("StorageYieldClaimed", "lender", caller.String(), "ausd", strconv.FormatUint(payout, 10))
	return payout
}

func ClaimYield(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	return claimYieldInternal(cur, cur.Previous().Address(), false)
}

func TryClaimYield(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	return claimYieldInternal(cur, cur.Previous().Address(), true)
}

// ---------------------------------------------------------------- Lease Paymaster & Dutch-Auction Sweeper

func openLeaseInternal(
	cur realm,
	payer address,
	tenant address,
	sponsorAddr address,
	refundRecipient address,
	isSponsored bool,
	label string,
	targetRealmPath string,
	leasedUgnot uint64,
	ausdDeposit uint64,
	baseBountyPerItemAusd uint64,
	maxBountyPerItemAusd uint64,
	maxBountySweepAusd uint64,
	packedObs string,
) uint64 {
	if paused {
		panic(types.ErrPaused)
	}
	if label == "" || len(label) > 64 || len(targetRealmPath) > 128 ||
		!tenant.IsValid() || tenant == selfAddr ||
		!sponsorAddr.IsValid() || sponsorAddr == selfAddr ||
		!refundRecipient.IsValid() || refundRecipient == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if leasedUgnot < MinLeaseUgnot || ausdDeposit == 0 {
		panic(types.ErrInvalidAmount)
	}
	if maxBountyPerItemAusd < baseBountyPerItemAusd {
		maxBountyPerItemAusd = baseBountyPerItemAusd
	}
	if baseBountyPerItemAusd > MaxBountyPerItemAusd || maxBountyPerItemAusd > MaxBountyPerItemAusd || maxBountySweepAusd > MaxBountyPerSweepAusd {
		panic(types.ErrInvalidConfig)
	}

	now := time.Now().Unix()
	syncPoolIndices(now)
	if !IsSponsorApproved(sponsorAddr) {
		panic(types.ErrUnauthorized)
	}
	if leasedUgnot > idleUgnot {
		panic(types.ErrInsufficientLiq)
	}
	if maxUtilCap, okU := fp.MulDivDown(totalGnotAssets, maxUtilizationBps, fp.BpsScale); okU {
		if totalLeasedGnot+leasedUgnot > maxUtilCap {
			panic(types.ErrBorrowCapExceeded)
		}
	}
	if singleCapPct, okS := fp.MulDivDown(totalGnotAssets, maxSingleLeaseBps, fp.BpsScale); okS {
		singleCap := fp.MaxU64(DefaultSingleLeaseFloorUg, singleCapPct)
		if leasedUgnot > singleCap {
			panic(types.ErrBorrowCapExceeded)
		}
	}
	if sponsorCapPct, okSp := fp.MulDivDown(totalGnotAssets, maxSponsorShareBps, fp.BpsScale); okSp {
		sponsorCap := fp.MaxU64(DefaultSponsorLeaseFloorUg, sponsorCapPct)
		if getSponsorLeased(sponsorAddr)+leasedUgnot > sponsorCap {
			panic(types.ErrBorrowCapExceeded)
		}
	}

	ora := oracle_adapter_v3.OracleHandle()
	if ora.IsSafeMode(DefaultGnotFeedID) || ora.IsSafeMode(DefaultAusdFeedID) {
		panic(types.ErrStalePrice)
	}
	gnotUSD8, ausdUSD8, okOra := ora.GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	origFee := requiredCollateralAusd(leasedUgnot, gnotUSD8, ausdUSD8, originationFeeBps)
	if ausdDeposit <= origFee {
		panic(types.ErrInsufficientHealth)
	}
	netEscrow := ausdDeposit - origFee
	reqAusd := requiredCollateralAusd(leasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
	if netEscrow < reqAusd {
		panic(types.ErrInsufficientHealth)
	}

	pullAusd(cur, payer, ausdDeposit)
	splitProtocolFee(origFee)
	totalOriginationFees += origFee

	nextLeaseID++
	lease := &StorageLease{
		ID:                  nextLeaseID,
		Tenant:              tenant,
		Sponsor:             sponsorAddr,
		RefundRecipient:     refundRecipient,
		IsSponsored:         isSponsored,
		Label:               label,
		TargetRealmPath:     targetRealmPath,
		LeasedUgnot:         leasedUgnot,
		LeasedBytes:         leasedUgnot / storagePriceUgnotPerByte,
		AusdBalance:         netEscrow,
		BountyPerItemAusd:   baseBountyPerItemAusd,
		MaxBountyPerItem:    maxBountyPerItemAusd,
		MaxBountySweepAusd:  maxBountySweepAusd,
		LastGnotPriceUSD8:   gnotUSD8,
		CreatedAt:           now,
		LastRentAccrual:     now,
		LastCumRentRateWad:  cumRentRateWad,
		TotalOriginationFee: origFee,
		Active:              true,
	}

	k := padLeaseID(lease.ID)
	leases.Set(k, lease)
	activeLeases.Set(k, lease)
	addSponsorLeased(sponsorAddr, leasedUgnot)
	totalTenantAusd += netEscrow
	idleUgnot -= leasedUgnot
	totalLeasedGnot += leasedUgnot

	sendUgnot(cur, sponsorAddr, leasedUgnot)

	chain.Emit(
		"StorageLeaseOpened",
		"lease_id", leaseKey(lease.ID),
		"tenant", tenant.String(),
		"sponsor", sponsorAddr.String(),
		"refund_recipient", refundRecipient.String(),
		"leased_ugnot", strconv.FormatUint(leasedUgnot, 10),
		"ausd_escrow", strconv.FormatUint(netEscrow, 10),
		"origination_fee_ausd", strconv.FormatUint(origFee, 10),
	)
	return lease.ID
}

func OpenLease(
	cur realm,
	label string,
	targetRealmPath string,
	sponsorAddr address,
	leasedUgnot uint64,
	ausdDeposit uint64,
	bountyPerItemAusd uint64,
	maxBountySweepAusd uint64,
	packedObs string,
) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	maxItem := fp.MinU64(MaxBountyPerItemAusd, bountyPerItemAusd*3)
	if maxItem < bountyPerItemAusd {
		maxItem = bountyPerItemAusd
	}
	return openLeaseInternal(
		cur, caller, caller, sponsorAddr, caller, false,
		label, targetRealmPath, leasedUgnot, ausdDeposit,
		bountyPerItemAusd, maxItem, maxBountySweepAusd, packedObs,
	)
}

func OpenSponsoredLease(
	cur realm,
	label string,
	targetRealmPath string,
	tenant address,
	sponsorAddr address,
	refundRecipient address,
	leasedUgnot uint64,
	ausdDeposit uint64,
	baseBountyPerItemAusd uint64,
	maxBountyPerItemAusd uint64,
	maxBountySweepAusd uint64,
	packedObs string,
) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	if !IsPaymasterAuthorized(caller) {
		panic(types.ErrUnauthorized)
	}
	if refundRecipient != caller {
		panic(types.ErrInvalidConfig)
	}
	return openLeaseInternal(
		cur, caller, tenant, sponsorAddr, refundRecipient, true,
		label, targetRealmPath, leasedUgnot, ausdDeposit,
		baseBountyPerItemAusd, maxBountyPerItemAusd, maxBountySweepAusd, packedObs,
	)
}

// P0-2 fix: only targetRealmPath itself or admin may bind a Prunable implementation.
func BindPrunable(cur realm, leaseID uint64, target ttl_v2.Prunable) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if target == nil {
		panic(types.ErrInvalidConfig)
	}
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	if lease.TargetRealmPath == "" || !IsPrunableApproved(lease.TargetRealmPath) {
		panic(ErrUnapprovedPrunable)
	}
	prev := cur.Previous()
	caller := prev.Address()
	if caller != admin && prev.PkgPath() != lease.TargetRealmPath {
		panic(types.ErrUnauthorized)
	}
	prunables.Set(leaseKey(leaseID), target)
	chain.Emit("StoragePrunableBound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

// P0-2 fix: sponsored tenants cannot unbind their own Prunable.
func UnbindPrunable(cur realm, leaseID uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	caller := cur.Previous().Address()
	allowed := caller == admin || caller == lease.RefundRecipient || (!lease.IsSponsored && caller == lease.Tenant)
	if !allowed {
		panic(types.ErrUnauthorized)
	}
	prunables.Remove(leaseKey(leaseID))
	chain.Emit("StoragePrunableUnbound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

func SetLeaseBountyRange(cur realm, leaseID, basePerItemAusd, maxPerItemAusd, maxSweepAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller != admin && caller != lease.RefundRecipient {
		panic(types.ErrUnauthorized)
	}
	if maxPerItemAusd < basePerItemAusd {
		maxPerItemAusd = basePerItemAusd
	}
	if basePerItemAusd > MaxBountyPerItemAusd || maxPerItemAusd > MaxBountyPerItemAusd || maxSweepAusd > MaxBountyPerSweepAusd {
		panic(types.ErrInvalidConfig)
	}
	lease.BountyPerItemAusd = basePerItemAusd
	lease.MaxBountyPerItem = maxPerItemAusd
	lease.MaxBountySweepAusd = maxSweepAusd
}

func SetLeaseBounty(cur realm, leaseID, bountyPerItemAusd, maxSweepAusd uint64) {
	SetLeaseBountyRange(cur, leaseID, bountyPerItemAusd, bountyPerItemAusd, maxSweepAusd)
}

func AccrueLeaseRent(cur realm, leaseID uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	charged, _, _, _ := accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs, false)
	return charged
}

func TopUpRentAusd(cur realm, leaseID uint64, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "", false)

	caller := cur.Previous().Address()
	pullAusd(cur, caller, amount)
	lease.AusdBalance += amount
	totalTenantAusd += amount

	chain.Emit("StorageRentToppedUp", "lease_id", leaseKey(leaseID), "from", caller.String(), "ausd", strconv.FormatUint(amount, 10))
}

func WithdrawExcessAusd(cur realm, leaseID, amount uint64, packedObs string) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	ora := oracle_adapter_v3.OracleHandle()
	if ora.IsSafeMode(DefaultGnotFeedID) || ora.IsSafeMode(DefaultAusdFeedID) {
		panic(types.ErrStalePrice)
	}
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller != lease.RefundRecipient {
		panic(types.ErrUnauthorized)
	}
	_, gnotUSD8, ausdUSD8, fresh := accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs, true)
	if amount > lease.AusdBalance {
		panic(types.ErrInsufficientLiq)
	}
	if !fresh || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	reqAusd := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
	if lease.AusdBalance-amount < reqAusd {
		panic(types.ErrInsufficientHealth)
	}
	lease.AusdBalance -= amount
	totalTenantAusd -= amount
	pushAusd(cur, lease.RefundRecipient, amount)
}

func repayStorageGnotInternal(cur realm, leaseID uint64, sent uint64) uint64 {
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "", false)

	if lease.LeasedUgnot == 0 {
		panic(ErrLeaseAlreadyRepaid)
	}
	repay := fp.MinU64(sent, lease.LeasedUgnot)
	lease.LeasedUgnot -= repay
	lease.LeasedBytes = lease.LeasedUgnot / storagePriceUgnotPerByte
	subSponsorLeased(lease.Sponsor, repay)
	totalLeasedGnot -= repay
	idleUgnot += repay

	caller := cur.Previous().Address()
	if sent > repay {
		sendUgnot(cur, caller, sent-repay)
	}
	chain.Emit("StorageGnotRepaid", "lease_id", leaseKey(leaseID), "payer", caller.String(), "repaid_ugnot", strconv.FormatUint(repay, 10))
	return repay
}

func RepayStorageGnot(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1, 0)
	return repayStorageGnotInternal(cur, leaseID, sent)
}

func RepayStorageGnotExact(cur realm, leaseID, expectedUgnot uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	lease := mustGetLease(leaseID)
	if expectedUgnot == 0 || expectedUgnot > lease.LeasedUgnot {
		panic(types.ErrInvalidAmount)
	}
	sent := checkSentUgnot(cur, 1, expectedUgnot)
	return repayStorageGnotInternal(cur, leaseID, sent)
}

func CloseLease(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller != lease.Tenant && caller != lease.RefundRecipient && caller != admin {
		panic(types.ErrUnauthorized)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "", false)
	if lease.LeasedUgnot > 0 {
		panic(ErrLeaseNotEmpty)
	}
	refund := lease.AusdBalance
	lease.AusdBalance = 0
	lease.Active = false
	activeLeases.Remove(padLeaseID(leaseID))
	prunables.Remove(leaseKey(leaseID))
	closedLeaseRefunds.Set(padLeaseID(leaseID), refund)
	if refund > 0 {
		totalTenantAusd -= refund
		pushAusd(cur, lease.RefundRecipient, refund)
	}
	chain.Emit("StorageLeaseClosed", "lease_id", leaseKey(leaseID), "refund_to", lease.RefundRecipient.String(), "refund_ausd", strconv.FormatUint(refund, 10))
	return refund
}

func SweepLease(cur realm, leaseID uint64, maxItems int, minBountyAusd uint64, packedObs string) (pruned uint64, freedBytes uint64, bountyAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	vTarget := prunables.Get(leaseKey(leaseID))
	if vTarget == nil {
		panic(ErrNoPrunableBound)
	}

	now := time.Now().Unix()
	// STR-H9 / K-5 fix: require strict fresh oracle prices (no silent stale fallback).
	_, gnotUSD8, ausdUSD8, fresh := accrueLeaseRentInternal(cur, lease, now, packedObs, true)
	if minBountyAusd > 0 {
		if lease.LeasedUgnot == 0 || lease.BountyPerItemAusd == 0 || lease.MaxBountySweepAusd == 0 || lease.AusdBalance == 0 {
			panic(types.ErrInvalidConfig)
		}
		if !fresh || gnotUSD8 == 0 || ausdUSD8 == 0 {
			panic(types.ErrStalePrice)
		}
	}

	if maxItems <= 0 {
		maxItems = ttl_v2.DefaultPruneBatch
	}
	if maxItems > ttl_v2.MaxPruneBatch {
		maxItems = ttl_v2.MaxPruneBatch
	}

	target := vTarget.(ttl_v2.Prunable)
	var oldestExpiredAt int64
	if aged, okA := vTarget.(storage_if.AgedPrunable); okA {
		if ts, okOld := aged.OldestExpiredAt(now); okOld {
			oldestExpiredAt = ts
		}
	}
	// STR-H12 fix: suppress Dutch escalation during minSweepIntervalSec cooldown.
	if minSweepIntervalSec > 0 && lease.LastSweepAt > 0 && now < lease.LastSweepAt+minSweepIntervalSec {
		oldestExpiredAt = 0
	}

	pruned, freedBytes = target.PruneExpired(cross(cur), maxItems)
	if pruned > uint64(maxItems) {
		pruned = uint64(maxItems)
	}
	maxBytes := pruned * MaxFreedBytesPerItem
	if freedBytes > maxBytes {
		freedBytes = maxBytes
	}

	if pruned == 0 {
		if minBountyAusd > 0 {
			panic(types.ErrSlippageExceeded)
		}
		return 0, 0, 0
	}
	lease.LastSweepAt = now

	caller := cur.Previous().Address()
	var grossBounty uint64
	if lease.LeasedUgnot > 0 && lease.BountyPerItemAusd > 0 && lease.MaxBountySweepAusd > 0 && lease.AusdBalance > 0 {
		if fresh && gnotUSD8 > 0 && ausdUSD8 > 0 {
			var quoted uint64
			if bountyPolicy != nil {
				cfg := storage_if.BountyConfig{
					BaseBountyPerItemAusd: lease.BountyPerItemAusd,
					MaxBountyPerItemAusd:  lease.MaxBountyPerItem,
					MaxBountySweepAusd:    lease.MaxBountySweepAusd,
				}
				quoted = bountyPolicy.QuoteSweepBounty(cfg, pruned, freedBytes, oldestExpiredAt, now)
			} else {
				var okB bool
				quoted, okB = fp.MulU64(pruned, lease.BountyPerItemAusd)
				if !okB {
					quoted = lease.MaxBountySweepAusd
				}
			}
			if quoted > lease.MaxBountySweepAusd {
				quoted = lease.MaxBountySweepAusd
			}
			minReq := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
			surplus := fp.SatSubU64(lease.AusdBalance, minReq)
			grossBounty = fp.MinU64(quoted, surplus)
		}
	}

	var rake uint64
	if grossBounty > 0 && sweeperProtoFeeBps > 0 {
		rake, _ = fp.MulDivDown(grossBounty, sweeperProtoFeeBps, fp.BpsScale)
	}
	bountyAusd = grossBounty - rake
	if bountyAusd < minBountyAusd {
		panic(types.ErrSlippageExceeded)
	}

	if grossBounty > 0 {
		lease.AusdBalance -= grossBounty
		totalTenantAusd -= grossBounty
		lease.TotalBountyPaidAusd += grossBounty
		totalBountiesPaidAusd += grossBounty
		if rake > 0 {
			splitProtocolFee(rake)
			totalSweeperFees += rake
		}
		if bountyAusd > 0 {
			pushAusd(cur, caller, bountyAusd)
		}
	}

	if np, ok := fp.AddU64(lease.TotalPruned, pruned); ok {
		lease.TotalPruned = np
	}
	if nf, ok := fp.AddU64(lease.TotalFreedBytes, freedBytes); ok {
		lease.TotalFreedBytes = nf
	}
	if gnp, ok := fp.AddU64(totalPrunedItems, pruned); ok {
		totalPrunedItems = gnp
	}
	if gnf, ok := fp.AddU64(totalFreedBytes, freedBytes); ok {
		totalFreedBytes = gnf
	}

	chain.Emit(
		"StorageLeaseSwept",
		"lease_id", leaseKey(leaseID),
		"sweeper", caller.String(),
		"pruned", strconv.FormatUint(pruned, 10),
		"freed_bytes", strconv.FormatUint(freedBytes, 10),
		"bounty_ausd", strconv.FormatUint(bountyAusd, 10),
		"rake_ausd", strconv.FormatUint(rake, 10),
	)
	return pruned, freedBytes, bountyAusd
}

func socializeLeaseBadDebt(lease *StorageLease) uint64 {
	if lease.AusdBalance > 0 || lease.LeasedUgnot == 0 {
		return 0
	}
	badDebt := lease.LeasedUgnot
	lease.LeasedUgnot = 0
	lease.LeasedBytes = 0
	lease.Active = false
	activeLeases.Remove(padLeaseID(lease.ID))
	prunables.Remove(leaseKey(lease.ID))
	closedLeaseRefunds.Set(padLeaseID(lease.ID), uint64(0))
	subSponsorLeased(lease.Sponsor, badDebt)
	totalLeasedGnot -= badDebt
	totalGnotAssets = fp.SatSubU64(totalGnotAssets, badDebt)
	totalBadDebtUgnot += badDebt
	if totalShares > 0 && (totalGnotAssets == 0 || SharePriceWad() < fp.WAD/100) {
		paused = true
	}
	chain.Emit("StorageBadDebtWrittenOff", "lease_id", leaseKey(lease.ID), "bad_debt_ugnot", strconv.FormatUint(badDebt, 10))
	return badDebt
}

func liquidateLeaseInternal(cur realm, leaseID, minSeizedAusd, sent uint64, packedObs string) (repaidUgnot uint64, seizedAusd uint64) {
	lease := mustGetLease(leaseID)
	if !lease.Active || lease.LeasedUgnot == 0 {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller == lease.Tenant || caller == lease.Sponsor || caller == lease.RefundRecipient {
		panic(types.ErrUnauthorized)
	}
	_, gnotUSD8, ausdUSD8, okOra := accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs, true)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}

	maintAusd := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, liqRatioBps)
	if lease.AusdBalance >= maintAusd {
		panic(types.ErrPositionHealthy)
	}

	repaidUgnot = fp.MinU64(sent, lease.LeasedUgnot)

	repaidValAusd, okV := math.CollateralValueInLoan(repaidUgnot, gnotUSD8, ausdUSD8, 6, 6)
	if !okV {
		panic(types.ErrInvalidAmount)
	}
	quoteSeize, okS := fp.MulDivDown(repaidValAusd, fp.BpsScale+liqBonusBps, fp.BpsScale)
	if !okS {
		panic(types.ErrInvalidAmount)
	}
	if quoteSeize > lease.AusdBalance && lease.AusdBalance > 0 {
		maxEffAusd, okE := fp.MulDivDown(lease.AusdBalance, fp.BpsScale, fp.BpsScale+liqBonusBps)
		var maxRepayUgnot uint64
		if okE && maxEffAusd > 0 {
			maxRepayUgnot, _ = math.CollateralValueInLoan(maxEffAusd, ausdUSD8, gnotUSD8, 6, 6)
		}
		if maxRepayUgnot == 0 {
			// P2-4 fix: dust-collateral cleanup without reverting.
			repaidUgnot = fp.MinU64(repaidUgnot, 1)
		} else {
			repaidUgnot = fp.MinU64(repaidUgnot, maxRepayUgnot)
		}
		seizedAusd = lease.AusdBalance
	} else {
		seizedAusd = fp.MinU64(quoteSeize, lease.AusdBalance)
	}
	if seizedAusd == 0 || seizedAusd < minSeizedAusd {
		panic(types.ErrSlippageExceeded)
	}

	lease.LeasedUgnot -= repaidUgnot
	lease.LeasedBytes = lease.LeasedUgnot / storagePriceUgnotPerByte
	subSponsorLeased(lease.Sponsor, repaidUgnot)
	totalLeasedGnot -= repaidUgnot
	idleUgnot += repaidUgnot
	lease.AusdBalance -= seizedAusd
	totalTenantAusd -= seizedAusd

	socializeLeaseBadDebt(lease)

	if sent > repaidUgnot {
		sendUgnot(cur, caller, sent-repaidUgnot)
	}
	pushAusd(cur, caller, seizedAusd)

	chain.Emit(
		"StorageLeaseLiquidated",
		"lease_id", leaseKey(leaseID),
		"liquidator", caller.String(),
		"repaid_ugnot", strconv.FormatUint(repaidUgnot, 10),
		"seized_ausd", strconv.FormatUint(seizedAusd, 10),
	)
	return repaidUgnot, seizedAusd
}

// P1-5 / P2-4: LiquidateLease stays live even when paused and clears dust collateral cleanly.
func LiquidateLease(cur realm, leaseID uint64, minSeizedAusd uint64, packedObs string) (repaidUgnot uint64, seizedAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1, 0)
	return liquidateLeaseInternal(cur, leaseID, minSeizedAusd, sent, packedObs)
}

func LiquidateLeaseExact(cur realm, leaseID uint64, minSeizedAusd uint64, expectedUgnot uint64, packedObs string) (repaidUgnot uint64, seizedAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1, expectedUgnot)
	return liquidateLeaseInternal(cur, leaseID, minSeizedAusd, sent, packedObs)
}

func WriteOffBadDebt(cur realm, leaseID uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs, false)
	return socializeLeaseBadDebt(lease)
}

// ---------------------------------------------------------------- Invariants & JSON Exports

// CheckInvariants verifies vault solvency strictly in O(1) wrt both lenders and leases (M-2 fix).
func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("storage_vault_v3 invariant: non-zero reentrancyDepth")
	}
	if totalLeasedGnot > totalGnotAssets {
		return errors.New("storage_vault_v3 invariant: totalLeasedGnot > totalGnotAssets")
	}
	if idleUgnot != totalGnotAssets-totalLeasedGnot {
		return errors.New("storage_vault_v3 invariant: idleUgnot accounting mismatch")
	}
	if deadShares+totalLenderShares != totalShares {
		return errors.New("storage_vault_v3 invariant: totalShares != deadShares + totalLenderShares")
	}
	if totalLenderPendingAusd > totalUnclaimedYieldAusd {
		return errors.New("storage_vault_v3 invariant: totalLenderPendingAusd > totalUnclaimedYieldAusd")
	}

	ro := banker.NewReadonlyBanker()
	ugBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugBal < 0 || uint64(ugBal) < idleUgnot {
		return errors.New("storage_vault_v3 invariant: physical ugnot < idleUgnot")
	}

	tok := grc20reg.Get(ausdTokenKey)
	s1, ok1 := fp.AddU64(totalTenantAusd, totalUnclaimedYieldAusd)
	s2, ok2 := fp.AddU64(yieldStreamRemaining, treasuryFeeAusd)
	s3, ok3 := fp.AddU64(s1, s2)
	needAusd, ok4 := fp.AddU64(s3, insuranceReserveAusd)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return errors.New("storage_vault_v3 invariant: needAusd overflow")
	}
	if needAusd > 0 {
		if tok == nil {
			return errors.New("storage_vault_v3 invariant: missing aUSD token")
		}
		ausdBal := tok.BalanceOf(selfAddr)
		if ausdBal < 0 || uint64(ausdBal) < needAusd {
			return errors.New("storage_vault_v3 invariant: physical aUSD < required escrow+yield+stream+fees+insurance")
		}
	}
	return nil
}

// CheckLeasesExact reconciles activeLeases sums against totalLeasedGnot and totalTenantAusd.
func CheckLeasesExact() error {
	if err := CheckInvariants(); err != nil {
		return err
	}
	var sumLeased, sumTenantAusd uint64
	activeLeases.Iterate("", "", func(_ string, val any) bool {
		l := val.(*StorageLease)
		sumLeased += l.LeasedUgnot
		sumTenantAusd += l.AusdBalance
		return false
	})
	if sumLeased != totalLeasedGnot {
		return errors.New("storage_vault_v3 invariant: active lease ugnot sum mismatch")
	}
	if sumTenantAusd != totalTenantAusd {
		return errors.New("storage_vault_v3 invariant: active tenant aUSD sum mismatch")
	}
	return nil
}

// CheckLendersExact performs full lender + lease reconciliation for tests & offline audits.
func CheckLendersExact() error {
	if err := CheckLeasesExact(); err != nil {
		return err
	}
	var sumShares, sumPending, sumEntitlements uint64
	lenders.Iterate("", "", func(_ string, val any) bool {
		a := val.(*LenderAccount)
		sumShares += a.Shares
		sumPending += a.PendingAusd
		unsettled := rewardDelta(a.Shares, a.LastAccAusdPerShare, accAusdPerShare)
		sumEntitlements += a.PendingAusd + unsettled
		return false
	})
	if sumShares != totalLenderShares || sumShares+deadShares != totalShares {
		return errors.New("storage_vault_v3 invariant: exact lender shares sum mismatch")
	}
	if sumPending != totalLenderPendingAusd {
		return errors.New("storage_vault_v3 invariant: exact lender pending sum mismatch")
	}
	if sumEntitlements > totalUnclaimedYieldAusd {
		return errors.New("storage_vault_v3 invariant: exact lender entitlements > totalUnclaimedYieldAusd")
	}
	return nil
}

func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func ExportLenderJSON(user address) string {
	shares := BalanceOfShares(user)
	gnotVal := uint64(0)
	if shares > 0 {
		if v, ok := math.ToAssetsDown(shares, totalGnotAssets, totalShares); ok {
			gnotVal = v
		}
	}
	return `{"user":` + strconv.Quote(user.String()) +
		`,"shares":` + strconv.FormatUint(shares, 10) +
		`,"gnot_value":` + strconv.FormatUint(gnotVal, 10) +
		`,"pending_yield_ausd":` + strconv.FormatUint(PendingYieldAusd(user), 10) + `}`
}

func formatLeaseJSON(l *StorageLease, now int64, includePrunable bool) string {
	gnotUSD8, ausdUSD8, _ := readGnotAusdPrice(l)
	healthBps := uint64(100_000)
	if l.LeasedUgnot > 0 && gnotUSD8 > 0 && ausdUSD8 > 0 {
		if val, ok := math.CollateralValueInLoan(l.LeasedUgnot, gnotUSD8, ausdUSD8, 6, 6); ok && val > 0 {
			if hb, okH := fp.MulDivDown(l.AusdBalance, fp.BpsScale, val); okH {
				healthBps = hb
			}
		}
	}
	expCount := uint64(0)
	hasPrunable := prunables.Get(leaseKey(l.ID)) != nil
	oldestAt := int64(0)
	hasOldest := false
	liveItemBounty := l.BountyPerItemAusd
	if includePrunable {
		if vT := prunables.Get(leaseKey(l.ID)); vT != nil {
			expCount = vT.(ttl_v2.Prunable).ExpiredCount(now)
			if ap, ok := vT.(storage_if.AgedPrunable); ok {
				oldestAt, hasOldest = ap.OldestExpiredAt(now)
			}
			if expCount > 0 && hasOldest {
				cfg := storage_if.BountyConfig{
					BaseBountyPerItemAusd: l.BountyPerItemAusd,
					MaxBountyPerItemAusd:  l.MaxBountyPerItem,
					MaxBountySweepAusd:    l.MaxBountySweepAusd,
				}
				q := bounty_dutch_v2.QuoteLiveItemBounty(cfg, oldestAt, now)
				if minSweepIntervalSec > 0 && l.LastSweepAt > 0 && now < l.LastSweepAt+minSweepIntervalSec {
					q = l.BountyPerItemAusd
				}
				if q > liveItemBounty {
					liveItemBounty = q
				}
				if l.MaxBountyPerItem > 0 && liveItemBounty > l.MaxBountyPerItem {
					liveItemBounty = l.MaxBountyPerItem
				}
			}
		}
	}
	return `{"lease_id":` + leaseKey(l.ID) +
		`,"tenant":` + strconv.Quote(l.Tenant.String()) +
		`,"sponsor":` + strconv.Quote(l.Sponsor.String()) +
		`,"refund_recipient":` + strconv.Quote(l.RefundRecipient.String()) +
		`,"is_sponsored":` + strconv.FormatBool(l.IsSponsored) +
		`,"label":` + strconv.Quote(l.Label) +
		`,"target_realm_path":` + strconv.Quote(l.TargetRealmPath) +
		`,"leased_ugnot":` + strconv.FormatUint(l.LeasedUgnot, 10) +
		`,"leased_bytes":` + strconv.FormatUint(l.LeasedBytes, 10) +
		`,"ausd_balance":` + strconv.FormatUint(l.AusdBalance, 10) +
		`,"health_bps":` + strconv.FormatUint(healthBps, 10) +
		`,"bounty_per_item_ausd":` + strconv.FormatUint(l.BountyPerItemAusd, 10) +
		`,"max_bounty_per_item_ausd":` + strconv.FormatUint(l.MaxBountyPerItem, 10) +
		`,"live_bounty_per_item_ausd":` + strconv.FormatUint(liveItemBounty, 10) +
		`,"max_bounty_sweep_ausd":` + strconv.FormatUint(l.MaxBountySweepAusd, 10) +
		`,"total_rent_paid_ausd":` + strconv.FormatUint(l.TotalRentPaidAusd, 10) +
		`,"total_origination_fee_ausd":` + strconv.FormatUint(l.TotalOriginationFee, 10) +
		`,"total_pruned":` + strconv.FormatUint(l.TotalPruned, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(l.TotalFreedBytes, 10) +
		`,"total_bounty_paid_ausd":` + strconv.FormatUint(l.TotalBountyPaidAusd, 10) +
		`,"has_prunable":` + strconv.FormatBool(hasPrunable) +
		`,"expired_count":` + strconv.FormatUint(expCount, 10) +
		`,"oldest_expired_at":` + strconv.FormatInt(oldestAt, 10) +
		`,"created_at":` + strconv.FormatInt(l.CreatedAt, 10) +
		`,"last_rent_accrual":` + strconv.FormatInt(l.LastRentAccrual, 10) +
		`,"active":` + strconv.FormatBool(l.Active) + `}`
}

func ExportLeaseDetailJSON(leaseID uint64) string {
	l := mustGetLease(leaseID)
	return formatLeaseJSON(l, time.Now().Unix(), true)
}

func ExportLeasesJSON(offset, limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	if offset < 0 {
		offset = 0
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"total":` + strconv.Itoa(activeLeases.Size()) + `,"leases":[`)
	first := true
	activeLeases.IterateByOffset(offset, limit, func(_ string, val any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(formatLeaseJSON(val.(*StorageLease), now, false))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func ExportStoragePoolJSON() string {
	now := time.Now().Unix()
	effStream := yieldStreamRemaining
	if yieldStreamRemaining > 0 && now > yieldStreamLast {
		if yieldStreamEnd <= yieldStreamLast || now >= yieldStreamEnd {
			effStream = 0
		} else {
			rel, _ := fp.MulDivDown(yieldStreamRemaining, uint64(now-yieldStreamLast), uint64(yieldStreamEnd-yieldStreamLast))
			if rel >= effStream {
				effStream = 0
			} else {
				effStream -= rel
			}
		}
	}
	pid := "fixed"
	if bountyPolicy != nil {
		pid = bountyPolicy.PolicyID()
	}

	var b strings.Builder
	b.WriteString(`{"address":` + strconv.Quote(selfAddr.String()) +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"ausd_token_key":` + strconv.Quote(ausdTokenKey) +
		`,"bounty_policy_id":` + strconv.Quote(pid) +
		`,"storage_price_ugnot":` + strconv.FormatUint(storagePriceUgnotPerByte, 10) +
		`,"total_gnot_assets":` + strconv.FormatUint(totalGnotAssets, 10) +
		`,"total_leased_gnot":` + strconv.FormatUint(totalLeasedGnot, 10) +
		`,"idle_ugnot":` + strconv.FormatUint(idleUgnot, 10) +
		`,"total_shares":` + strconv.FormatUint(totalShares, 10) +
		`,"share_price_wad":` + strconv.FormatUint(SharePriceWad(), 10) +
		`,"utilization_bps":` + strconv.FormatUint(CurrentUtilizationBps(), 10) +
		`,"rent_apr_bps":` + strconv.FormatUint(CurrentRentAprBps(), 10) +
		`,"min_coll_ratio_bps":` + strconv.FormatUint(minCollRatioBps, 10) +
		`,"liq_ratio_bps":` + strconv.FormatUint(liqRatioBps, 10) +
		`,"origination_fee_bps":` + strconv.FormatUint(originationFeeBps, 10) +
		`,"protocol_fee_bps":` + strconv.FormatUint(protocolFeeBps, 10) +
		`,"sweeper_proto_fee_bps":` + strconv.FormatUint(sweeperProtoFeeBps, 10) +
		`,"insurance_reserve_bps":` + strconv.FormatUint(insuranceReserveBps, 10) +
		`,"total_tenant_ausd":` + strconv.FormatUint(totalTenantAusd, 10) +
		`,"total_unclaimed_yield_ausd":` + strconv.FormatUint(totalUnclaimedYieldAusd, 10) +
		`,"yield_stream_remaining_ausd":` + strconv.FormatUint(effStream, 10) +
		`,"treasury_fee_ausd":` + strconv.FormatUint(treasuryFeeAusd, 10) +
		`,"insurance_reserve_ausd":` + strconv.FormatUint(insuranceReserveAusd, 10) +
		`,"total_rent_collected_ausd":` + strconv.FormatUint(totalRentCollectedAusd, 10) +
		`,"total_origination_fees_ausd":` + strconv.FormatUint(totalOriginationFees, 10) +
		`,"total_sweeper_fees_ausd":` + strconv.FormatUint(totalSweeperFees, 10) +
		`,"total_bounties_paid_ausd":` + strconv.FormatUint(totalBountiesPaidAusd, 10) +
		`,"total_pruned_items":` + strconv.FormatUint(totalPrunedItems, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(totalFreedBytes, 10) +
		`,"total_bad_debt_ugnot":` + strconv.FormatUint(totalBadDebtUgnot, 10) +
		`,"active_lease_count":` + strconv.Itoa(activeLeases.Size()) +
		`,"leases":[`)

	first := true
	count := 0
	activeLeases.Iterate("", "", func(_ string, val any) bool {
		if count >= 20 {
			return true
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(formatLeaseJSON(val.(*StorageLease), now, false))
		count++
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	pid := "fixed"
	if bountyPolicy != nil {
		pid = bountyPolicy.PolicyID()
	}
	return "# AstroLend Storage Custody Vault v2 (`storage_vault_v2`)\n\n" +
		"- Policy: `" + pid + "`\n" +
		"- Pooled GNOT: `" + strconv.FormatUint(totalGnotAssets, 10) + " ugnot`\n" +
		"- Leased GNOT: `" + strconv.FormatUint(totalLeasedGnot, 10) + " ugnot`\n" +
		"- Total `stGNOT` Shares: `" + strconv.FormatUint(totalShares, 10) + "`\n" +
		"- Active Leases: `" + strconv.Itoa(activeLeases.Size()) + "`\n" +
		"- Treasury Fees: `" + strconv.FormatUint(treasuryFeeAusd, 10) + " uaUSD`\n" +
		"- Insurance Reserve: `" + strconv.FormatUint(insuranceReserveAusd, 10) + " uaUSD`\n"
}
