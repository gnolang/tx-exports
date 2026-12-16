// Package storage_pool_v2 implements AstroLend's hardened Gno-native Storage Deposit
// Paymaster Pool ("Gno Storage Pool") & Expiring State Sweeper Market.
//
// Security Hardening (vs storage_pool_v1):
//   - P0-1 Zero Dust Freeze: credits full lenderAmt to totalUnclaimedYieldAusd (checked by CheckInvariants).
//   - P0-2 Anti-JIT Yield Theft & Rate Manipulation: O(1) cumRentRateWad synced BEFORE every pool mutation
//     + linear yield streaming (yieldStreamRemaining) + deposit withdrawal cooldown (15m default).
//   - P0-3 Zero-Principal & Kill-Switch Guard: 0 bounty when LeasedUgnot == 0; tenant/admin SetLeaseBounty
//     & UnbindPrunable + WithdrawExcessAusd above MinCollRatioBps.
//   - P1-1 Untrusted Prunable Isolation: approvedPrunables whitelist, no ExpiredCount() loop inside
//     ExportStoragePoolJSON, cleanup of prunables/activeLeases on close/liquidation, clamped SweepLease metrics.
//   - P1-2 Liquidation Bad-Debt Socialization: floor-rounded seize, minSeizedAusd slippage guard,
//     automatic bad-debt write-off across virtual-share spGNOT, and safe SetRiskParams bounds.
//   - P1-4 Fresh Oracle Bounty Gate + Paginated activeLeases (`ExportLeasesJSON`).
//   - P2-2 / P2-4 Emergency withdraw/claim/topup/repay remain OPEN during pause, physical ugnot checks,
//     SweepSurplusUgnot, and two-step ProposeAdmin / AcceptAdmin handover.
package storage_pool_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/ttl_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	StoragePriceUgnotPerByte uint64 = 100     // vm:p:storage_price = "100ugnot"
	MinLeaseUgnot            uint64 = 100_000 // 1,000 bytes (0.1 GNOT)

	YieldScale uint64 = fp.WAD // 1e18 WAD share reward scale

	DefaultMinCollRatioBps    uint64 = 16_000 // 160.00%
	DefaultLiqRatioBps        uint64 = 12_500 // 125.00%
	DefaultLiqBonusBps        uint64 = 500    // 5.00% (100% + 5% = 105% <= 125%)
	DefaultProtocolFeeBps     uint64 = 1_500  // 15.00%
	DefaultMaxUtilizationBps  uint64 = 9_000  // 90.00% pool utilization cap
	DefaultMaxSingleLeaseBps  uint64 = 2_500  // 25.00% single-lease concentration cap
	DefaultSingleLeaseFloorUg uint64 = 10_000_000 // 10 GNOT bootstrap floor for single-lease cap
	DefaultInsuranceResBps    uint64 = 5_000  // 50.00% of protocol fees -> insurance reserve

	DefaultYieldStreamSec      int64 = 86_400 // 24h smooth O(1) reward distribution
	DefaultWithdrawCooldownSec int64 = 900    // 15m post-deposit withdrawal delay
	MaxYieldStreamSec          int64 = 30 * 86_400
	MaxWithdrawCooldownSec     int64 = 7 * 86_400

	BaseRentAprBps uint64 = 400   // 4.00% APR at 0% util
	KinkUtilBps    uint64 = 8_500 // 85.00% kink
	KinkRentAprBps uint64 = 1_200 // 12.00% APR at 85%
	MaxRentAprBps  uint64 = 5_000 // 50.00% APR at 100%

	MaxBountyPerItemAusd  uint64 = 10_000_000 // $10.00 max per item
	MaxBountyPerSweepAusd uint64 = 50_000_000 // $50.00 max per sweep tx
	MaxFreedBytesPerItem  uint64 = 4_096

	DefaultGnotFeedID = "GNOT/USD"
	DefaultAusdFeedID = "AUSD/USD"
	maxInt64          = uint64(1<<63 - 1)
)

var (
	ErrLeaseNotFound      = errors.New("storage_pool: lease not found")
	ErrLeaseInactive      = errors.New("storage_pool: lease is inactive")
	ErrLeaseNotEmpty      = errors.New("storage_pool: leased ugnot principal still outstanding")
	ErrLeaseAlreadyRepaid = errors.New("storage_pool: lease ugnot principal already zero")
	ErrNoPrunableBound    = errors.New("storage_pool: no ttl_v2.Prunable realm bound to lease")
	ErrUnapprovedPrunable = errors.New("storage_pool: target realm path not approved for pruning")
	ErrZeroYield          = errors.New("storage_pool: no unclaimed aUSD yield")
	ErrWithdrawCooldown   = errors.New("storage_pool: withdraw cooldown active after deposit")
	ErrUnexpectedCoins    = errors.New("storage_pool: unexpected ugnot coins attached")
)

type LenderAccount struct {
	Shares        uint64
	RewardDebt    uint64
	PendingAusd   uint64
	LastDepositAt int64
}

type StorageLease struct {
	ID                  uint64
	Tenant              address
	Sponsor             address
	Label               string
	TargetRealmPath     string
	LeasedUgnot         uint64
	LeasedBytes         uint64
	AusdBalance         uint64
	BountyPerItemAusd   uint64
	MaxBountySweepAusd  uint64
	LastGnotPriceUSD8   uint64
	CreatedAt           int64
	LastRentAccrual     int64
	LastCumRentRateWad  uint64
	TotalRentPaidAusd   uint64
	TotalPruned         uint64
	TotalFreedBytes     uint64
	TotalBountyPaidAusd uint64
	Active              bool
}

var (
	selfAddr        address
	admin           address
	pendingAdmin    address
	guardian        address
	treasury        address
	ausdTokenKey    string
	paused          bool
	reentrancyDepth int

	minCollRatioBps     uint64 = DefaultMinCollRatioBps
	liqRatioBps         uint64 = DefaultLiqRatioBps
	liqBonusBps         uint64 = DefaultLiqBonusBps
	protocolFeeBps      uint64 = DefaultProtocolFeeBps
	maxUtilizationBps   uint64 = DefaultMaxUtilizationBps
	maxSingleLeaseBps   uint64 = DefaultMaxSingleLeaseBps
	insuranceReserveBps uint64 = DefaultInsuranceResBps
	yieldStreamDuration int64  = DefaultYieldStreamSec
	withdrawCooldownSec int64  = DefaultWithdrawCooldownSec

	totalGnotAssets         uint64
	totalLeasedGnot         uint64
	idleUgnot               uint64
	totalShares             uint64
	cumRentRateWad          uint64
	lastPoolSync            int64
	accAusdPerShare         uint64 // scaled by fp.WAD (1e18)
	yieldStreamRemaining    uint64
	yieldStreamLast         int64
	yieldStreamEnd          int64
	totalTenantAusd         uint64
	totalUnclaimedYieldAusd uint64
	treasuryFeeAusd         uint64
	insuranceReserveAusd    uint64
	totalRentCollectedAusd  uint64
	totalBountiesPaidAusd   uint64
	totalPrunedItems        uint64
	totalFreedBytes         uint64
	totalBadDebtUgnot       uint64

	lenders           avl.Tree // address.String() -> *LenderAccount
	leases            avl.Tree // zero-padded id -> *StorageLease
	activeLeases      avl.Tree // zero-padded id -> *StorageLease
	prunables         avl.Tree // leaseIDStr -> ttl_v2.Prunable
	approvedPrunables avl.Tree // pkgPath -> bool
	approvedSponsors  avl.Tree // address -> bool
	nextLeaseID       uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	treasury = deployer
	ausdTokenKey = ausd.RegistryKey
}

func Address() address      { return selfAddr }
func Admin() address        { return admin }
func Guardian() address     { return guardian }
func Treasury() address     { return treasury }
func IsPaused() bool        { return paused }
func TotalGnotAssets() uint64 { return totalGnotAssets }
func TotalLeasedGnot() uint64 { return totalLeasedGnot }
func IdleUgnot() uint64     { return idleUgnot }
func TotalShares() uint64   { return totalShares }

func IsPrunableApproved(pkgPath string) bool {
	v := approvedPrunables.Get(pkgPath)
	return v != nil && v.(bool)
}

func IsSponsorApproved(sponsor address) bool {
	if sponsor == admin {
		return true
	}
	v := approvedSponsors.Get(sponsor.String())
	return v != nil && v.(bool)
}

func IsLeaseActive(leaseID uint64) bool {
	l := getLease(leaseID)
	return l != nil && l.Active
}

func BalanceOfShares(user address) uint64 {
	v := lenders.Get(user.String())
	if v == nil {
		return 0
	}
	return v.(*LenderAccount).Shares
}

func enterNonReentrant() {
	if reentrancyDepth != 0 {
		panic(types.ErrReentrancy)
	}
	reentrancyDepth = 1
}

func exitNonReentrant() {
	reentrancyDepth = 0
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	c := cur.Previous().Address()
	if c != admin && c != guardian {
		panic(types.ErrUnauthorized)
	}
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

func getLease(id uint64) *StorageLease {
	v := leases.Get(padLeaseID(id))
	if v == nil {
		return nil
	}
	return v.(*StorageLease)
}

func mustGetLease(id uint64) *StorageLease {
	l := getLease(id)
	if l == nil {
		panic(ErrLeaseNotFound)
	}
	return l
}

func rewardEntitlement(shares, acc uint64) uint64 {
	if shares == 0 || acc == 0 {
		return 0
	}
	v, ok := fp.MulDivDown(shares, acc, YieldScale)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	return v
}

func settleLender(acct *LenderAccount) {
	ent := rewardEntitlement(acct.Shares, accAusdPerShare)
	if ent > acct.RewardDebt {
		delta := ent - acct.RewardDebt
		next, ok := fp.AddU64(acct.PendingAusd, delta)
		if !ok {
			panic(types.ErrInvalidAmount)
		}
		acct.PendingAusd = next
	}
	acct.RewardDebt = ent
}

func getOrCreateLender(user address) *LenderAccount {
	k := user.String()
	v := lenders.Get(k)
	if v != nil {
		return v.(*LenderAccount)
	}
	a := &LenderAccount{}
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

func creditStreamToAcc(amt uint64) {
	if amt == 0 {
		return
	}
	if totalShares > 0 {
		deltaPerShare, okD := fp.MulDivDown(amt, YieldScale, totalShares)
		if okD && deltaPerShare > 0 {
			nextAcc, okAcc := fp.AddU64(accAusdPerShare, deltaPerShare)
			if !okAcc {
				panic(types.ErrInvalidAmount)
			}
			accAusdPerShare = nextAcc
			totalUnclaimedYieldAusd += amt // credit FULL amt -> guarantees sum(entitlements) <= totalUnclaimedYieldAusd
			return
		}
	}
	treasuryFeeAusd += amt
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

// syncPoolIndices locks elapsed utilization rent rate & streams pending lender rewards in O(1)
// BEFORE any balance, lease, or share mutation (eliminating flash-deposit & utilization exploits).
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
		num := types_v2.Mul64(aprBps*dt, fp.WAD)
		if deltaRate, ok := fp.MulDivU128x64ToU64Ceil(num, 1, fp.BpsScale*fp.SecPerYear); ok {
			cumRentRateWad += deltaRate
		}
	}
	dripYield(now)
	lastPoolSync = now
}

func previewExtraDripAt(now int64) uint64 {
	if yieldStreamRemaining == 0 || totalShares == 0 || now <= yieldStreamLast {
		return 0
	}
	var rel uint64
	if yieldStreamEnd <= yieldStreamLast || now >= yieldStreamEnd {
		rel = yieldStreamRemaining
	} else {
		rel, _ = fp.MulDivDown(yieldStreamRemaining, uint64(now-yieldStreamLast), uint64(yieldStreamEnd-yieldStreamLast))
	}
	d, ok := fp.MulDivDown(rel, YieldScale, totalShares)
	if !ok {
		return 0
	}
	return d
}

func PendingYieldAusd(user address) uint64 {
	v := lenders.Get(user.String())
	if v == nil {
		return 0
	}
	acct := v.(*LenderAccount)
	effAcc := accAusdPerShare + previewExtraDripAt(time.Now().Unix())
	ent := rewardEntitlement(acct.Shares, effAcc)
	extra := uint64(0)
	if ent > acct.RewardDebt {
		extra = ent - acct.RewardDebt
	}
	return acct.PendingAusd + extra
}

func pullAusd(cur realm, from address, amount uint64) {
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	tok := grc20reg.MustGet(ausdTokenKey)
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

func checkSentUgnot(cur realm, minExpected uint64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(types.ErrUnauthorized)
	}
	sent64 := unsafe.OriginSend().AmountOf("ugnot")
	if sent64 <= 0 || uint64(sent64) < minExpected {
		panic(types.ErrInvalidAmount)
	}
	sent := uint64(sent64)
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	reqBal, okBal := fp.AddU64(idleUgnot, sent)
	if bal < 0 || !okBal || uint64(bal) < reqBal {
		panic(types.ErrInvalidAmount)
	}
	return sent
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
	ora := oracle_adapter.OracleHandle()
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

// requiredCollateralAusd computes ceil(ugnotAmt * gnotUSD8 * ratioBps / (ausdUSD8 * 10000)).
func requiredCollateralAusd(ugnotAmt, gnotUSD8, ausdUSD8, ratioBps uint64) uint64 {
	if ugnotAmt == 0 {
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

func accrueLeaseRentInternal(cur realm, lease *StorageLease, now int64, packedObs string) uint64 {
	syncPoolIndices(now)
	if !lease.Active || lease.LeasedUgnot == 0 {
		lease.LastRentAccrual = now
		lease.LastCumRentRateWad = cumRentRateWad
		return 0
	}
	if cumRentRateWad <= lease.LastCumRentRateWad {
		if now > lease.LastRentAccrual {
			lease.LastRentAccrual = now
		}
		return 0
	}

	var gnotUSD8, ausdUSD8 uint64
	var fresh bool
	if packedObs != "" {
		gnotUSD8, ausdUSD8, fresh = oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
		if !fresh || gnotUSD8 == 0 || ausdUSD8 == 0 {
			gnotUSD8, ausdUSD8, fresh = readGnotAusdPrice(lease)
		}
	}
	if !fresh {
		gnotUSD8, ausdUSD8, fresh = readGnotAusdPrice(lease)
	}
	if fresh && gnotUSD8 > 0 {
		lease.LastGnotPriceUSD8 = gnotUSD8
	}

	deltaRateWad := cumRentRateWad - lease.LastCumRentRateWad
	lease.LastCumRentRateWad = cumRentRateWad
	lease.LastRentAccrual = now

	if gnotUSD8 == 0 || ausdUSD8 == 0 || lease.AusdBalance == 0 {
		return 0
	}
	leasedValAusd, ok1 := math.CollateralValueInLoan(lease.LeasedUgnot, gnotUSD8, ausdUSD8, 6, 6)
	if !ok1 || leasedValAusd == 0 {
		return 0
	}
	rentAusd, ok2 := fp.MulDivDown(leasedValAusd, deltaRateWad, fp.WAD)
	if !ok2 {
		panic(types.ErrInvalidAmount)
	}
	if rentAusd == 0 {
		return 0
	}

	charged := fp.MinU64(rentAusd, lease.AusdBalance)
	lease.AusdBalance -= charged
	totalTenantAusd -= charged
	lease.TotalRentPaidAusd += charged
	totalRentCollectedAusd += charged

	fee, _ := fp.MulDivDown(charged, protocolFeeBps, fp.BpsScale)
	lenderAmt := charged - fee
	insAmt, _ := fp.MulDivDown(fee, insuranceReserveBps, fp.BpsScale)
	insuranceReserveAusd += insAmt
	treasuryFeeAusd += fee - insAmt

	if lenderAmt > 0 {
		if yieldStreamDuration <= 0 {
			creditStreamToAcc(lenderAmt)
		} else {
			nextRem, okR := fp.AddU64(yieldStreamRemaining, lenderAmt)
			if !okR {
				panic(types.ErrInvalidAmount)
			}
			yieldStreamRemaining = nextRem
			yieldStreamLast = now
			yieldStreamEnd = now + yieldStreamDuration
		}
	}

	chain.Emit(
		"StorageRentAccrued",
		"lease_id", leaseKey(lease.ID),
		"rent_ausd", strconv.FormatUint(charged, 10),
	)
	return charged
}

// ---------------------------------------------------------------- Governance

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("AdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func SetPaused(cur realm, p bool) {
	if !p {
		assertAdmin(cur)
	} else {
		assertAdminOrGuardian(cur)
	}
	paused = p
	chain.Emit("StoragePoolPaused", "paused", strconv.FormatBool(p))
}

func SetCapParams(cur realm, maxUtilBps, singleLeaseBps, insResBps uint64) {
	assertAdmin(cur)
	if maxUtilBps == 0 || maxUtilBps > 9_500 || singleLeaseBps == 0 || singleLeaseBps > 5_000 || insResBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	maxUtilizationBps = maxUtilBps
	maxSingleLeaseBps = singleLeaseBps
	insuranceReserveBps = insResBps
}

func ApproveSponsor(cur realm, sponsor address, allowed bool) {
	assertAdmin(cur)
	if !sponsor.IsValid() || sponsor == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		approvedSponsors.Remove(sponsor.String())
	} else {
		approvedSponsors.Set(sponsor.String(), true)
	}
	chain.Emit("StorageSponsorUpdated", "sponsor", sponsor.String(), "allowed", strconv.FormatBool(allowed))
}

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	guardian = addr
}

func SetTreasury(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	treasury = addr
}

func SetRiskParams(cur realm, minCollBps, liqBps, bonusBps, feeBps uint64) {
	assertAdmin(cur)
	if minCollBps < 11_500 || liqBps < 10_200 || liqBps >= minCollBps ||
		bonusBps > 1_500 || fp.BpsScale+bonusBps > liqBps || feeBps > types.MaxFeeBps {
		panic(types.ErrInvalidConfig)
	}
	minCollRatioBps = minCollBps
	liqRatioBps = liqBps
	liqBonusBps = bonusBps
	protocolFeeBps = feeBps
}

func SetYieldParams(cur realm, streamDurationSec, cooldownSec int64) {
	assertAdmin(cur)
	if streamDurationSec < 0 || streamDurationSec > MaxYieldStreamSec ||
		cooldownSec < 0 || cooldownSec > MaxWithdrawCooldownSec {
		panic(types.ErrInvalidConfig)
	}
	syncPoolIndices(time.Now().Unix())
	yieldStreamDuration = streamDurationSec
	withdrawCooldownSec = cooldownSec
}

func ApprovePrunableRealm(cur realm, pkgPath string, allowed bool) {
	assertAdmin(cur)
	if pkgPath == "" || len(pkgPath) > 128 {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		approvedPrunables.Remove(pkgPath)
	} else {
		approvedPrunables.Set(pkgPath, true)
	}
	chain.Emit("PrunableApprovalUpdated", "pkg_path", pkgPath, "allowed", strconv.FormatBool(allowed))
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

// SweepSurplusUgnot recovers unsolicited ugnot transfers without affecting lender accounting.
func SweepSurplusUgnot(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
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

// ---------------------------------------------------------------- Lender Functions (Deposit GNOT / Earn aUSD)

func DepositGnot(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	sent := checkSentUgnot(cur, 1)
	now := time.Now().Unix()
	syncPoolIndices(now)

	caller := cur.Previous().Address()
	acct := getOrCreateLender(caller)
	settleLender(acct)

	shares, okS := math.ToSharesDown(sent, totalGnotAssets, totalShares)
	if !okS || shares == 0 {
		panic(types.ErrZeroShares)
	}

	nextAssets, okA := fp.AddU64(totalGnotAssets, sent)
	nextShares, okSh := fp.AddU64(totalShares, shares)
	nextUserShares, okU := fp.AddU64(acct.Shares, shares)
	if !okA || !okSh || !okU {
		panic(types.ErrInvalidAmount)
	}

	totalGnotAssets = nextAssets
	idleUgnot += sent
	totalShares = nextShares
	acct.Shares = nextUserShares
	acct.LastDepositAt = now
	acct.RewardDebt = rewardEntitlement(acct.Shares, accAusdPerShare)
	saveOrPruneLender(caller, acct)

	chain.Emit("StorageGnotDeposited", "lender", caller.String(), "ugnot", strconv.FormatUint(sent, 10), "shares", strconv.FormatUint(shares, 10))
	return shares
}

// WithdrawGnot remains ALWAYS open even during paused state so lenders are never trapped.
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
	if withdrawCooldownSec > 0 && now < acct.LastDepositAt+withdrawCooldownSec {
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
	totalGnotAssets -= assets
	idleUgnot -= assets
	acct.RewardDebt = rewardEntitlement(acct.Shares, accAusdPerShare)

	yieldPaid := acct.PendingAusd
	if yieldPaid > 0 {
		if yieldPaid > totalUnclaimedYieldAusd {
			panic(types.ErrInvariantBroken)
		}
		acct.PendingAusd = 0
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

// ClaimYield remains ALWAYS open even during paused state.
func ClaimYield(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	syncPoolIndices(time.Now().Unix())

	caller := cur.Previous().Address()
	v := lenders.Get(caller.String())
	if v == nil {
		panic(ErrZeroYield)
	}
	acct := v.(*LenderAccount)
	settleLender(acct)
	payout := acct.PendingAusd
	if payout == 0 {
		panic(ErrZeroYield)
	}
	if payout > totalUnclaimedYieldAusd {
		panic(types.ErrInvariantBroken)
	}
	acct.PendingAusd = 0
	totalUnclaimedYieldAusd -= payout
	saveOrPruneLender(caller, acct)

	pushAusd(cur, caller, payout)
	chain.Emit("StorageYieldClaimed", "lender", caller.String(), "ausd", strconv.FormatUint(payout, 10))
	return payout
}

// ---------------------------------------------------------------- Lease Paymaster & Sweeper Functions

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
	if paused {
		panic(types.ErrPaused)
	}
	if label == "" || len(label) > 64 || len(targetRealmPath) > 128 || !sponsorAddr.IsValid() || sponsorAddr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if leasedUgnot < MinLeaseUgnot || ausdDeposit == 0 {
		panic(types.ErrInvalidAmount)
	}
	if bountyPerItemAusd > MaxBountyPerItemAusd || maxBountySweepAusd > MaxBountyPerSweepAusd {
		panic(types.ErrInvalidConfig)
	}

	now := time.Now().Unix()
	syncPoolIndices(now)
	caller := cur.Previous().Address()
	if caller != admin && !IsSponsorApproved(sponsorAddr) {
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

	gnotUSD8, ausdUSD8, okOra := oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	reqAusd := requiredCollateralAusd(leasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
	if ausdDeposit < reqAusd {
		panic(types.ErrInsufficientHealth)
	}

	pullAusd(cur, caller, ausdDeposit)

	nextLeaseID++
	lease := &StorageLease{
		ID:                 nextLeaseID,
		Tenant:             caller,
		Sponsor:            sponsorAddr,
		Label:              label,
		TargetRealmPath:    targetRealmPath,
		LeasedUgnot:        leasedUgnot,
		LeasedBytes:        leasedUgnot / StoragePriceUgnotPerByte,
		AusdBalance:        ausdDeposit,
		BountyPerItemAusd:  bountyPerItemAusd,
		MaxBountySweepAusd: maxBountySweepAusd,
		LastGnotPriceUSD8:  gnotUSD8,
		CreatedAt:          now,
		LastRentAccrual:    now,
		LastCumRentRateWad: cumRentRateWad,
		Active:             true,
	}

	k := padLeaseID(lease.ID)
	leases.Set(k, lease)
	activeLeases.Set(k, lease)
	totalTenantAusd += ausdDeposit
	idleUgnot -= leasedUgnot
	totalLeasedGnot += leasedUgnot

	sendUgnot(cur, sponsorAddr, leasedUgnot)

	chain.Emit(
		"StorageLeaseOpened",
		"lease_id", leaseKey(lease.ID),
		"tenant", caller.String(),
		"sponsor", sponsorAddr.String(),
		"leased_ugnot", strconv.FormatUint(leasedUgnot, 10),
		"ausd_deposit", strconv.FormatUint(ausdDeposit, 10),
	)
	return lease.ID
}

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
	allowed := caller == admin ||
		(caller == lease.Tenant && IsPrunableApproved(lease.TargetRealmPath)) ||
		prev.PkgPath() == lease.TargetRealmPath
	if !allowed {
		panic(types.ErrUnauthorized)
	}
	prunables.Set(leaseKey(leaseID), target)
	chain.Emit("StoragePrunableBound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

func UnbindPrunable(cur realm, leaseID uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	lease := mustGetLease(leaseID)
	caller := cur.Previous().Address()
	if caller != lease.Tenant && caller != admin {
		panic(types.ErrUnauthorized)
	}
	prunables.Remove(leaseKey(leaseID))
	chain.Emit("StoragePrunableUnbound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

func SetLeaseBounty(cur realm, leaseID, bountyPerItemAusd, maxSweepAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller != lease.Tenant && caller != admin {
		panic(types.ErrUnauthorized)
	}
	if bountyPerItemAusd > MaxBountyPerItemAusd || maxSweepAusd > MaxBountyPerSweepAusd {
		panic(types.ErrInvalidConfig)
	}
	lease.BountyPerItemAusd = bountyPerItemAusd
	lease.MaxBountySweepAusd = maxSweepAusd
}

func AccrueLeaseRent(cur realm, leaseID uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	return accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs)
}

// TopUpRentAusd remains ALWAYS open even during paused state so tenants can protect health.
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
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "")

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
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller != lease.Tenant {
		panic(types.ErrUnauthorized)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs)
	if amount > lease.AusdBalance {
		panic(types.ErrInsufficientLiq)
	}

	gnotUSD8, ausdUSD8, okOra := oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	reqAusd := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
	if lease.AusdBalance-amount < reqAusd {
		panic(types.ErrInsufficientHealth)
	}
	lease.AusdBalance -= amount
	totalTenantAusd -= amount
	pushAusd(cur, caller, amount)
}

// RepayStorageGnot remains ALWAYS open even during paused state.
func RepayStorageGnot(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	sent := checkSentUgnot(cur, 1)

	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "")

	if lease.LeasedUgnot == 0 {
		panic(ErrLeaseAlreadyRepaid)
	}
	repay := fp.MinU64(sent, lease.LeasedUgnot)
	lease.LeasedUgnot -= repay
	lease.LeasedBytes = lease.LeasedUgnot / StoragePriceUgnotPerByte
	totalLeasedGnot -= repay
	idleUgnot += repay

	caller := cur.Previous().Address()
	if sent > repay {
		sendUgnot(cur, caller, sent-repay)
	}
	chain.Emit("StorageGnotRepaid", "lease_id", leaseKey(leaseID), "payer", caller.String(), "repaid_ugnot", strconv.FormatUint(repay, 10))
	return repay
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
	if caller != lease.Tenant && caller != admin {
		panic(types.ErrUnauthorized)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "")
	if lease.LeasedUgnot > 0 {
		panic(ErrLeaseNotEmpty)
	}
	refund := lease.AusdBalance
	lease.AusdBalance = 0
	lease.Active = false
	activeLeases.Remove(padLeaseID(leaseID))
	prunables.Remove(leaseKey(leaseID))
	if refund > 0 {
		totalTenantAusd -= refund
		pushAusd(cur, lease.Tenant, refund)
	}
	chain.Emit("StorageLeaseClosed", "lease_id", leaseKey(leaseID), "refund_ausd", strconv.FormatUint(refund, 10))
	return refund
}

// SweepLease permissionlessly prunes expired state on the bound ttl_v2.Prunable realm.
// Bounties require: active non-zero principal (LeasedUgnot > 0), fresh/unpaused oracle
// pricing verified BEFORE invoking PruneExpired, surplus strictly above minCollRatioBps,
// minBountyAusd slippage guarantee, and clamped pruned/freedBytes bounds.
func SweepLease(cur realm, leaseID uint64, maxItems int, minBountyAusd uint64, packedObs string) (pruned uint64, freedBytes uint64, bountyAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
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
	accrueLeaseRentInternal(cur, lease, now, packedObs)

	var gnotUSD8, ausdUSD8 uint64
	var fresh bool
	if packedObs != "" {
		gnotUSD8, ausdUSD8, fresh = oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	} else {
		gnotUSD8, ausdUSD8, fresh = readGnotAusdPrice(lease)
	}
	if minBountyAusd > 0 && (!fresh || gnotUSD8 == 0 || ausdUSD8 == 0 || lease.LeasedUgnot == 0 || lease.BountyPerItemAusd == 0 || lease.MaxBountySweepAusd == 0 || lease.AusdBalance == 0) {
		panic(types.ErrStalePrice)
	}

	if maxItems <= 0 {
		maxItems = ttl_v2.DefaultPruneBatch
	}
	if maxItems > ttl_v2.MaxPruneBatch {
		maxItems = ttl_v2.MaxPruneBatch
	}

	target := vTarget.(ttl_v2.Prunable)
	pruned, freedBytes = target.PruneExpired(cross(cur), maxItems)
	if pruned > uint64(maxItems) {
		pruned = uint64(maxItems)
	}
	maxBytes := pruned * MaxFreedBytesPerItem
	if freedBytes > maxBytes {
		freedBytes = maxBytes
	}

	caller := cur.Previous().Address()
	if cur.Previous().IsUserCall() && unsafe.OriginSend().AmountOf("ugnot") > 0 {
		sent := checkSentUgnot(cur, 1)
		repay := fp.MinU64(sent, lease.LeasedUgnot)
		if repay > 0 {
			lease.LeasedUgnot -= repay
			lease.LeasedBytes = lease.LeasedUgnot / StoragePriceUgnotPerByte
			totalLeasedGnot -= repay
			idleUgnot += repay
		}
		if sent > repay {
			sendUgnot(cur, caller, sent-repay)
		}
	}

	if pruned == 0 {
		if minBountyAusd > 0 {
			panic(types.ErrSlippageExceeded)
		}
		return 0, 0, 0
	}

	// Only pay bounties while lease holds financed principal & oracle is fresh/unpaused
	if lease.LeasedUgnot > 0 && lease.BountyPerItemAusd > 0 && lease.MaxBountySweepAusd > 0 && lease.AusdBalance > 0 {
		if fresh && gnotUSD8 > 0 && ausdUSD8 > 0 {
			rawBounty, okB := fp.MulU64(pruned, lease.BountyPerItemAusd)
			if !okB || rawBounty > lease.MaxBountySweepAusd {
				rawBounty = lease.MaxBountySweepAusd
			}
			minReq := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
			surplus := fp.SatSubU64(lease.AusdBalance, minReq)
			bountyAusd = fp.MinU64(rawBounty, surplus)
		}
	}
	if bountyAusd < minBountyAusd {
		panic(types.ErrSlippageExceeded)
	}

	if bountyAusd > 0 {
		lease.AusdBalance -= bountyAusd
		totalTenantAusd -= bountyAusd
		lease.TotalBountyPaidAusd += bountyAusd
		totalBountiesPaidAusd += bountyAusd
		pushAusd(cur, caller, bountyAusd)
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
	totalLeasedGnot -= badDebt
	totalGnotAssets = fp.SatSubU64(totalGnotAssets, badDebt)
	totalBadDebtUgnot += badDebt
	chain.Emit("StorageBadDebtWrittenOff", "lease_id", leaseKey(lease.ID), "bad_debt_ugnot", strconv.FormatUint(badDebt, 10))
	return badDebt
}

// LiquidateLease repays leased ugnot on unhealthy leases (<110%) for discounted aUSD (+bonus, floor-rounded),
// enforces minSeizedAusd slippage protection, and socializes any uncovered bad debt.
func LiquidateLease(cur realm, leaseID uint64, minSeizedAusd uint64, packedObs string) (repaidUgnot uint64, seizedAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	sent := checkSentUgnot(cur, 1)

	lease := mustGetLease(leaseID)
	if !lease.Active || lease.LeasedUgnot == 0 {
		panic(ErrLeaseInactive)
	}
	caller := cur.Previous().Address()
	if caller == lease.Tenant || caller == lease.Sponsor {
		panic(types.ErrUnauthorized)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs)

	gnotUSD8, ausdUSD8, okOra := oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	lease.LastGnotPriceUSD8 = gnotUSD8

	maintAusd := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, liqRatioBps)
	if lease.AusdBalance >= maintAusd {
		panic(types.ErrPositionHealthy)
	}

	repaidUgnot = fp.MinU64(sent, lease.LeasedUgnot)

	// Floor rounding favors pool solvency during liquidation; cap repayment to equity if underwater.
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
		if !okE || maxEffAusd == 0 {
			panic(types.ErrSlippageExceeded)
		}
		maxRepayUgnot, okR := math.CollateralValueInLoan(maxEffAusd, ausdUSD8, gnotUSD8, 6, 6)
		if !okR || maxRepayUgnot == 0 {
			panic(types.ErrSlippageExceeded)
		}
		repaidUgnot = fp.MinU64(repaidUgnot, maxRepayUgnot)
		seizedAusd = lease.AusdBalance
	} else {
		seizedAusd = fp.MinU64(quoteSeize, lease.AusdBalance)
	}
	if seizedAusd == 0 || seizedAusd < minSeizedAusd {
		panic(types.ErrSlippageExceeded)
	}

	lease.LeasedUgnot -= repaidUgnot
	lease.LeasedBytes = lease.LeasedUgnot / StoragePriceUgnotPerByte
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

// WriteOffBadDebt permissionlessly cleans up zero-collateral leases whose rent drained AusdBalance to 0.
func WriteOffBadDebt(cur realm, leaseID uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs)
	return socializeLeaseBadDebt(lease)
}

// ---------------------------------------------------------------- Invariants & JSON Exports

func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("storage_pool invariant: non-zero reentrancyDepth")
	}
	if totalLeasedGnot > totalGnotAssets {
		return errors.New("storage_pool invariant: totalLeasedGnot > totalGnotAssets")
	}
	if idleUgnot != totalGnotAssets-totalLeasedGnot {
		return errors.New("storage_pool invariant: idleUgnot accounting mismatch")
	}

	ro := banker.NewReadonlyBanker()
	ugBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugBal < 0 || uint64(ugBal) < idleUgnot {
		return errors.New("storage_pool invariant: physical ugnot < idleUgnot")
	}

	var sumLeased, sumTenantAusd uint64
	activeLeases.Iterate("", "", func(_ string, val any) bool {
		l := val.(*StorageLease)
		sumLeased += l.LeasedUgnot
		sumTenantAusd += l.AusdBalance
		return false
	})
	if sumLeased != totalLeasedGnot {
		return errors.New("storage_pool invariant: active lease ugnot sum mismatch")
	}
	if sumTenantAusd != totalTenantAusd {
		return errors.New("storage_pool invariant: active tenant aUSD sum mismatch")
	}

	// Verify BOTH settled PendingAusd AND unsettled accAusdPerShare entitlements <= totalUnclaimedYieldAusd
	var sumShares, sumEntitlements uint64
	lenders.Iterate("", "", func(_ string, val any) bool {
		a := val.(*LenderAccount)
		sumShares += a.Shares
		ent := rewardEntitlement(a.Shares, accAusdPerShare)
		unsettled := uint64(0)
		if ent > a.RewardDebt {
			unsettled = ent - a.RewardDebt
		}
		sumEntitlements += a.PendingAusd + unsettled
		return false
	})
	if sumShares != totalShares {
		return errors.New("storage_pool invariant: lender shares sum mismatch")
	}
	if sumEntitlements > totalUnclaimedYieldAusd {
		return errors.New("storage_pool invariant: total lender entitlements > totalUnclaimedYieldAusd")
	}

	tok := grc20reg.Get(ausdTokenKey)
	needAusd := totalTenantAusd + totalUnclaimedYieldAusd + yieldStreamRemaining + treasuryFeeAusd + insuranceReserveAusd
	if needAusd > 0 && (tok == nil || uint64(tok.BalanceOf(selfAddr)) < needAusd) {
		return errors.New("storage_pool invariant: physical aUSD < required escrow+yield+stream+fees+insurance")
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

func formatLeaseJSON(l *StorageLease) string {
	hasPrunable := prunables.Has(leaseKey(l.ID))
	gnotUSD8, ausdUSD8, _ := readGnotAusdPrice(l)
	healthBps := uint64(0)
	if l.LeasedUgnot == 0 {
		healthBps = 99_999
	} else if gnotUSD8 > 0 && ausdUSD8 > 0 {
		if valAusd, okV := math.CollateralValueInLoan(l.LeasedUgnot, gnotUSD8, ausdUSD8, 6, 6); okV && valAusd > 0 {
			if hb, okH := fp.MulDivDown(l.AusdBalance, fp.BpsScale, valAusd); okH {
				healthBps = hb
			}
		}
	}
	return `{"lease_id":` + strconv.FormatUint(l.ID, 10) +
		`,"tenant":` + strconv.Quote(l.Tenant.String()) +
		`,"sponsor":` + strconv.Quote(l.Sponsor.String()) +
		`,"label":` + strconv.Quote(l.Label) +
		`,"target_realm_path":` + strconv.Quote(l.TargetRealmPath) +
		`,"leased_ugnot":` + strconv.FormatUint(l.LeasedUgnot, 10) +
		`,"leased_bytes":` + strconv.FormatUint(l.LeasedBytes, 10) +
		`,"ausd_balance":` + strconv.FormatUint(l.AusdBalance, 10) +
		`,"health_bps":` + strconv.FormatUint(healthBps, 10) +
		`,"bounty_per_item_ausd":` + strconv.FormatUint(l.BountyPerItemAusd, 10) +
		`,"max_bounty_sweep_ausd":` + strconv.FormatUint(l.MaxBountySweepAusd, 10) +
		`,"total_rent_paid_ausd":` + strconv.FormatUint(l.TotalRentPaidAusd, 10) +
		`,"total_pruned":` + strconv.FormatUint(l.TotalPruned, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(l.TotalFreedBytes, 10) +
		`,"total_bounty_paid_ausd":` + strconv.FormatUint(l.TotalBountyPaidAusd, 10) +
		`,"has_prunable":` + strconv.FormatBool(hasPrunable) +
		`,"expired_count":0` +
		`,"created_at":` + strconv.FormatInt(l.CreatedAt, 10) +
		`,"last_rent_accrual":` + strconv.FormatInt(l.LastRentAccrual, 10) +
		`,"active":` + strconv.FormatBool(l.Active) + `}`
}

// ExportLeasesJSON returns bounded paginated active leases without external cross-realm calls.
func ExportLeasesJSON(offset, limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	var b strings.Builder
	b.WriteString(`{"total":` + strconv.Itoa(activeLeases.Size()) + `,"leases":[`)
	written := 0
	activeLeases.IterateByOffset(offset, limit, func(_ string, val any) bool {
		if written > 0 {
			b.WriteByte(',')
		}
		written++
		b.WriteString(formatLeaseJSON(val.(*StorageLease)))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// ExportStoragePoolJSON exports pool metrics and up to 50 active leases safely (zero untrusted external calls).
func ExportStoragePoolJSON() string {
	var b strings.Builder
	b.WriteString(`{"address":` + strconv.Quote(selfAddr.String()) +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"ausd_token_key":` + strconv.Quote(ausdTokenKey) +
		`,"storage_price_ugnot":` + strconv.FormatUint(StoragePriceUgnotPerByte, 10) +
		`,"total_gnot_assets":` + strconv.FormatUint(totalGnotAssets, 10) +
		`,"total_leased_gnot":` + strconv.FormatUint(totalLeasedGnot, 10) +
		`,"idle_ugnot":` + strconv.FormatUint(idleUgnot, 10) +
		`,"total_shares":` + strconv.FormatUint(totalShares, 10) +
		`,"utilization_bps":` + strconv.FormatUint(CurrentUtilizationBps(), 10) +
		`,"rent_apr_bps":` + strconv.FormatUint(CurrentRentAprBps(), 10) +
		`,"min_coll_ratio_bps":` + strconv.FormatUint(minCollRatioBps, 10) +
		`,"liq_ratio_bps":` + strconv.FormatUint(liqRatioBps, 10) +
		`,"protocol_fee_bps":` + strconv.FormatUint(protocolFeeBps, 10) +
		`,"total_tenant_ausd":` + strconv.FormatUint(totalTenantAusd, 10) +
		`,"total_unclaimed_yield_ausd":` + strconv.FormatUint(totalUnclaimedYieldAusd, 10) +
		`,"yield_stream_remaining_ausd":` + strconv.FormatUint(yieldStreamRemaining, 10) +
		`,"treasury_fee_ausd":` + strconv.FormatUint(treasuryFeeAusd, 10) +
		`,"insurance_reserve_ausd":` + strconv.FormatUint(insuranceReserveAusd, 10) +
		`,"total_rent_collected_ausd":` + strconv.FormatUint(totalRentCollectedAusd, 10) +
		`,"total_bounties_paid_ausd":` + strconv.FormatUint(totalBountiesPaidAusd, 10) +
		`,"total_pruned_items":` + strconv.FormatUint(totalPrunedItems, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(totalFreedBytes, 10) +
		`,"active_lease_count":` + strconv.Itoa(activeLeases.Size()) +
		`,"leases":[`)

	written := 0
	activeLeases.IterateByOffset(0, 50, func(_ string, val any) bool {
		if written > 0 {
			b.WriteByte(',')
		}
		written++
		b.WriteString(formatLeaseJSON(val.(*StorageLease)))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Gno Storage Pool (`storage_pool_v2`)\n\n")
	b.WriteString("- Total GNOT Pooled: `" + strconv.FormatUint(totalGnotAssets, 10) + " ugnot`\n")
	b.WriteString("- Total GNOT Leased: `" + strconv.FormatUint(totalLeasedGnot, 10) + " ugnot`\n")
	b.WriteString("- Current Rent APR: `" + strconv.FormatUint(CurrentRentAprBps(), 10) + " bps` (paid in aUSD)\n")
	b.WriteString("- Total Pruned Items: `" + strconv.FormatUint(totalPrunedItems, 10) + "` (`" + strconv.FormatUint(totalFreedBytes, 10) + " bytes` freed)\n")
	return b.String()
}
