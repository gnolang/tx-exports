// Package storage_vault_v1 implements AstroLend's modular, zero-redeploy Gno Storage
// Deposit Custody Core & Commercial 4-Stream Revenue Ledger.
//
// Architectural Separation:
//   - Immutable Custody Core: holds GNOT escrow, transferable 9-dec stGNOT shares
//     (with anti-JIT withdrawal/transfer cooldown & automatic PendingAusd settlement),
//     tenant/sponsored lease accounting (Tenant != RefundRecipient), and CheckInvariants().
//   - Pluggable Extension Slots: hot-swappable RentCurve & Dutch-Auction BountyPolicy,
//     multi-paymaster AuthorizePaymaster (DAO Grants / Zero-Upfront Rev-Share),
//     multi-operator AuthorizeShareOperator (adp_stgnot_v1 / future Fixed Bonds).
//   - Commercial Revenue Streams (hard-capped, Admin-tunable):
//       1) Origination Fee (default 0.50%, max 2.00%)
//       2) Rent Protocol Fee (default 15.00%, max 30.00%)
//       3) Sweeper Protocol Rake (default 10.00%, max 20.00%)
//       Split 50/50 between Treasury and in-vault InsuranceReserveAusd.
package storage_vault_v1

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
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_if"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/ttl_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/bounty_dutch_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	StoragePriceUgnotPerByte uint64 = 100     // vm:p:storage_price = "100ugnot"
	MinLeaseUgnot            uint64 = 100_000 // 1,000 bytes (0.1 GNOT)

	YieldScale uint64 = fp.WAD // 1e18 WAD share reward scale

	DefaultMinCollRatioBps     uint64 = 16_000 // 160.00%
	DefaultLiqRatioBps         uint64 = 12_500 // 125.00%
	DefaultLiqBonusBps         uint64 = 500    // 5.00%
	DefaultProtocolFeeBps      uint64 = 1_500  // 15.00% on storage rent
	DefaultOriginationFeeBps   uint64 = 50     // 0.50% on newly leased principal value
	DefaultSweeperProtoFeeBps  uint64 = 1_000  // 10.00% protocol rake on gross sweeper bounty
	DefaultMaxUtilizationBps   uint64 = 9_000  // 90.00% pool utilization cap
	DefaultMaxSingleLeaseBps   uint64 = 2_500  // 25.00% single-lease cap
	DefaultSingleLeaseFloorUg  uint64 = 10_000_000
	DefaultInsuranceResBps     uint64 = 5_000 // 50.00% of fees -> insurance reserve

	MaxOriginationFeeBps  uint64 = 200   // 2.00% hard ceiling
	MaxProtocolFeeBps     uint64 = 3_000 // 30.00% hard ceiling
	MaxSweeperProtoFeeBps uint64 = 2_000 // 20.00% hard ceiling

	DefaultYieldStreamSec      int64 = 86_400
	DefaultWithdrawCooldownSec int64 = 900
	MaxYieldStreamSec          int64 = 30 * 86_400
	MaxWithdrawCooldownSec     int64 = 7 * 86_400

	BaseRentAprBps uint64 = 400
	KinkUtilBps    uint64 = 8_500
	KinkRentAprBps uint64 = 1_200
	MaxRentAprBps  uint64 = 5_000

	MaxBountyPerItemAusd  uint64 = 10_000_000
	MaxBountyPerSweepAusd uint64 = 50_000_000
	MaxFreedBytesPerItem  uint64 = 4_096

	DefaultGnotFeedID = "GNOT/USD"
	DefaultAusdFeedID = "AUSD/USD"
	maxInt64          = uint64(1<<63 - 1)
)

var (
	ErrLeaseNotFound      = errors.New("storage_vault: lease not found")
	ErrLeaseInactive      = errors.New("storage_vault: lease is inactive")
	ErrLeaseNotEmpty      = errors.New("storage_vault: leased ugnot principal still outstanding")
	ErrLeaseAlreadyRepaid = errors.New("storage_vault: lease ugnot principal already zero")
	ErrNoPrunableBound    = errors.New("storage_vault: no ttl_v2.Prunable realm bound to lease")
	ErrUnapprovedPrunable = errors.New("storage_vault: target realm path not approved for pruning")
	ErrZeroYield          = errors.New("storage_vault: no unclaimed aUSD yield")
	ErrWithdrawCooldown   = errors.New("storage_vault: withdraw/transfer cooldown active after deposit")
	ErrUnexpectedCoins    = errors.New("storage_vault: unexpected ugnot coins attached")
	ErrInsufficientAllow  = errors.New("storage_vault: insufficient share allowance")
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
	LastCumRentRateWad  uint64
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

	minCollRatioBps      uint64 = DefaultMinCollRatioBps
	liqRatioBps          uint64 = DefaultLiqRatioBps
	liqBonusBps          uint64 = DefaultLiqBonusBps
	originationFeeBps    uint64 = DefaultOriginationFeeBps
	protocolFeeBps       uint64 = DefaultProtocolFeeBps
	sweeperProtoFeeBps   uint64 = DefaultSweeperProtoFeeBps
	maxUtilizationBps    uint64 = DefaultMaxUtilizationBps
	maxSingleLeaseBps    uint64 = DefaultMaxSingleLeaseBps
	insuranceReserveBps  uint64 = DefaultInsuranceResBps
	yieldStreamDuration  int64  = DefaultYieldStreamSec
	withdrawCooldownSec  int64  = DefaultWithdrawCooldownSec

	totalGnotAssets         uint64
	totalLeasedGnot         uint64
	idleUgnot               uint64
	totalShares             uint64
	cumRentRateWad          uint64
	lastPoolSync            int64
	accAusdPerShare         uint64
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

	lenders                avl.Tree // address -> *LenderAccount
	shareAllowances        avl.Tree // "owner:spender" -> uint64
	leases                 avl.Tree // zero-padded id -> *StorageLease
	activeLeases           avl.Tree // zero-padded id -> *StorageLease
	prunables              avl.Tree // leaseIDStr -> ttl_v2.Prunable
	approvedPrunables      avl.Tree // pkgPath -> bool
	approvedSponsors       avl.Tree // address -> bool
	authorizedPaymasters   avl.Tree // address -> bool
	authorizedShareOps     avl.Tree // address -> bool
	nextLeaseID            uint64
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
	bountyPolicy = bounty_dutch_v1.PolicyHandle()
}

func VaultHandle() storage_if.StorageVault { return &vaultHandle{} }

func Address() address             { return selfAddr }
func Admin() address               { return admin }
func PendingAdmin() address        { return pendingAdmin }
func Guardian() address            { return guardian }
func Treasury() address            { return treasury }
func IsPaused() bool               { return paused }
func TotalGnotAssets() uint64      { return totalGnotAssets }
func TotalLeasedGnot() uint64      { return totalLeasedGnot }
func IdleUgnot() uint64            { return idleUgnot }
func TotalShares() uint64          { return totalShares }
func TotalTenantAusd() uint64      { return totalTenantAusd }
func TreasuryFeeAusd() uint64      { return treasuryFeeAusd }
func InsuranceReserveAusd() uint64 { return insuranceReserveAusd }
func UtilizationBps() uint64       { return CurrentUtilizationBps() }

func (v *vaultHandle) Address() address             { return Address() }
func (v *vaultHandle) IsPaused() bool               { return IsPaused() }
func (v *vaultHandle) TotalGnotAssets() uint64      { return TotalGnotAssets() }
func (v *vaultHandle) TotalShares() uint64          { return TotalShares() }
func (v *vaultHandle) UtilizationBps() uint64       { return UtilizationBps() }
func (v *vaultHandle) SharePriceWad() uint64          { return SharePriceWad() }
func (v *vaultHandle) BalanceOfShares(o address) uint64 { return BalanceOfShares(o) }

func (v *vaultHandle) PendingYieldAusd(u address) uint64 { return PendingYieldAusd(u) }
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

func SharePriceWad() uint64 {
	vAssets, okA := fp.AddU64(totalGnotAssets, fp.VirtualAssets)
	vShares, okS := fp.AddU64(totalShares, fp.VirtualShares)
	if !okA || !okS || vShares == 0 {
		return fp.WAD
	}
	sp, ok := fp.MulDivU128x64ToU64Floor(types_v2.Mul64(fp.WAD, fp.VirtualShares), vAssets, vShares)
	if !ok || sp == 0 {
		return fp.WAD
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

func getOrCreateLender(user address) *LenderAccount {
	k := user.String()
	if v := lenders.Get(k); v != nil {
		return v.(*LenderAccount)
	}
	a := &LenderAccount{
		RewardDebt: 0,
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

func rewardEntitlement(shares, accPerShare uint64) uint64 {
	if shares == 0 || accPerShare == 0 {
		return 0
	}
	ent, ok := fp.MulDivDown(shares, accPerShare, YieldScale)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	return ent
}

func settleLender(acct *LenderAccount) {
	ent := rewardEntitlement(acct.Shares, accAusdPerShare)
	if ent > acct.RewardDebt {
		acct.PendingAusd += ent - acct.RewardDebt
	}
	acct.RewardDebt = ent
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
			totalUnclaimedYieldAusd += amt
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
	splitProtocolFee(fee)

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

// ---------------------------------------------------------------- Governance & Zero-Redeploy Module Wiring

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("StorageVaultAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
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
	pendingAdmin = address("")
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() || g == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetTreasury(cur realm, t address) {
	assertAdmin(cur)
	if !t.IsValid() || t == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	treasury = t
}

func SetPaused(cur realm, p bool) {
	assertAdminOrGuardian(cur)
	if !p && paused && cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
	paused = p
	chain.Emit("StorageVaultPaused", "paused", strconv.FormatBool(p))
}

func SetRentCurve(cur realm, curve storage_if.RentCurve) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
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
	SetBountyPolicy(cur, bounty_dutch_v1.PolicyHandle())
}

func AuthorizePaymaster(cur realm, paymaster address, allowed bool) {
	assertAdmin(cur)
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
	if newMaxUtilBps < 2_000 || newMaxUtilBps > fp.BpsScale || newMaxSingleBps < 500 || newMaxSingleBps > fp.BpsScale || newInsResBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	maxUtilizationBps = newMaxUtilBps
	maxSingleLeaseBps = newMaxSingleBps
	insuranceReserveBps = newInsResBps
}

func SetTimingParams(cur realm, streamSec, cooldownSec int64) {
	assertAdmin(cur)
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
	chain.Emit("StorageShareApproval", "owner", owner.String(), "spender", spender.String(), "amount", strconv.FormatUint(amount, 10))
}

func CanTransferShares(owner address, shares uint64) error {
	if paused {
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

func transferSharesInternal(from, to address, shares uint64) {
	if paused {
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
	// Anti-JIT cooldown bypass guard: depositors cannot transfer shares immediately after depositing.
	// Share operators (LastDepositAt == 0) remain liquid so collateral withdrawals & liquidations never freeze.
	if withdrawCooldownSec > 0 && fromAcct.LastDepositAt > 0 && now < fromAcct.LastDepositAt+withdrawCooldownSec {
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
	fromAcct.RewardDebt = rewardEntitlement(fromAcct.Shares, accAusdPerShare)
	toAcct.RewardDebt = rewardEntitlement(toAcct.Shares, accAusdPerShare)

	saveOrPruneLender(from, fromAcct)
	saveOrPruneLender(to, toAcct)

	chain.Emit("StorageSharesTransferred", "from", from.String(), "to", to.String(), "shares", strconv.FormatUint(shares, 10))
}

func TransferShares(cur realm, to address, shares uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	caller := cur.Previous().Address()
	transferSharesInternal(caller, to, shares)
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
	transferSharesInternal(from, to, shares)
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
	if !isSponsored && payer != admin && !IsSponsorApproved(sponsorAddr) {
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
		LeasedBytes:         leasedUgnot / StoragePriceUgnotPerByte,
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
		caller == lease.RefundRecipient ||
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
	if caller != lease.Tenant && caller != lease.RefundRecipient && caller != admin {
		panic(types.ErrUnauthorized)
	}
	prunables.Remove(leaseKey(leaseID))
	chain.Emit("StoragePrunableUnbound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

func SetLeaseBountyRange(cur realm, leaseID, basePerItemAusd, maxPerItemAusd, maxSweepAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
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
	return accrueLeaseRentInternal(cur, lease, time.Now().Unix(), packedObs)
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
	accrueLeaseRentInternal(cur, lease, time.Now().Unix(), "")

	caller := cur.Previous().Address()
	pullAusd(cur, caller, amount)
	lease.AusdBalance += amount
	totalTenantAusd += amount

	chain.Emit("StorageRentToppedUp", "lease_id", leaseKey(leaseID), "from", caller.String(), "ausd", strconv.FormatUint(amount, 10))
}

// WithdrawExcessAusd ONLY sends surplus back to lease.RefundRecipient, preventing tenants from
// draining DAO-sponsored grant escrows.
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
	if caller != lease.RefundRecipient {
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
	pushAusd(cur, lease.RefundRecipient, amount)
}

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
	if caller != lease.Tenant && caller != lease.RefundRecipient && caller != admin {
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
		pushAusd(cur, lease.RefundRecipient, refund)
	}
	chain.Emit("StorageLeaseClosed", "lease_id", leaseKey(leaseID), "refund_to", lease.RefundRecipient.String(), "refund_ausd", strconv.FormatUint(refund, 10))
	return refund
}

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
	var oldestExpiredAt int64
	if aged, okA := vTarget.(storage_if.AgedPrunable); okA {
		if ts, okOld := aged.OldestExpiredAt(now); okOld {
			oldestExpiredAt = ts
		}
	}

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
	totalLeasedGnot -= badDebt
	totalGnotAssets = fp.SatSubU64(totalGnotAssets, badDebt)
	totalBadDebtUgnot += badDebt
	chain.Emit("StorageBadDebtWrittenOff", "lease_id", leaseKey(lease.ID), "bad_debt_ugnot", strconv.FormatUint(badDebt, 10))
	return badDebt
}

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
	if caller == lease.Tenant || caller == lease.Sponsor || caller == lease.RefundRecipient {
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
		return errors.New("storage_vault invariant: non-zero reentrancyDepth")
	}
	if totalLeasedGnot > totalGnotAssets {
		return errors.New("storage_vault invariant: totalLeasedGnot > totalGnotAssets")
	}
	if idleUgnot != totalGnotAssets-totalLeasedGnot {
		return errors.New("storage_vault invariant: idleUgnot accounting mismatch")
	}

	ro := banker.NewReadonlyBanker()
	ugBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugBal < 0 || uint64(ugBal) < idleUgnot {
		return errors.New("storage_vault invariant: physical ugnot < idleUgnot")
	}

	var sumLeased, sumTenantAusd uint64
	activeLeases.Iterate("", "", func(_ string, val any) bool {
		l := val.(*StorageLease)
		sumLeased += l.LeasedUgnot
		sumTenantAusd += l.AusdBalance
		return false
	})
	if sumLeased != totalLeasedGnot {
		return errors.New("storage_vault invariant: active lease ugnot sum mismatch")
	}
	if sumTenantAusd != totalTenantAusd {
		return errors.New("storage_vault invariant: active tenant aUSD sum mismatch")
	}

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
		return errors.New("storage_vault invariant: lender shares sum mismatch")
	}
	if sumEntitlements > totalUnclaimedYieldAusd {
		return errors.New("storage_vault invariant: total lender entitlements > totalUnclaimedYieldAusd")
	}

	tok := grc20reg.Get(ausdTokenKey)
	needAusd := totalTenantAusd + totalUnclaimedYieldAusd + yieldStreamRemaining + treasuryFeeAusd + insuranceReserveAusd
	if needAusd > 0 && (tok == nil || uint64(tok.BalanceOf(selfAddr)) < needAusd) {
		return errors.New("storage_vault invariant: physical aUSD < required escrow+yield+stream+fees+insurance")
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

func formatLeaseJSON(l *StorageLease, now int64) string {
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
	hasPrunable := false
	oldestAt := int64(0)
	hasOldest := false
	liveItemBounty := l.BountyPerItemAusd
	if vT := prunables.Get(leaseKey(l.ID)); vT != nil {
		hasPrunable = true
		expCount = vT.(ttl_v2.Prunable).ExpiredCount(now)
		if ap, ok := vT.(storage_if.AgedPrunable); ok {
			oldestAt, hasOldest = ap.OldestExpiredAt(now)
		}
		if bountyPolicy != nil && expCount > 0 && hasOldest {
			cfg := storage_if.BountyConfig{
				BaseBountyPerItemAusd: l.BountyPerItemAusd,
				MaxBountyPerItemAusd:  l.MaxBountyPerItem,
				MaxBountySweepAusd:    l.MaxBountySweepAusd,
			}
			q := bountyPolicy.QuoteSweepBounty(cfg, 1, 0, oldestAt, now)
			if q > liveItemBounty {
				liveItemBounty = q
			}
			if l.MaxBountyPerItem > 0 && liveItemBounty > l.MaxBountyPerItem {
				liveItemBounty = l.MaxBountyPerItem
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
		b.WriteString(formatLeaseJSON(val.(*StorageLease), now))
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
		`,"storage_price_ugnot":` + strconv.FormatUint(StoragePriceUgnotPerByte, 10) +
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
		b.WriteString(formatLeaseJSON(val.(*StorageLease), now))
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
	return "# AstroLend Storage Custody Vault (`storage_vault_v1`)\n\n" +
		"- Policy: `" + pid + "`\n" +
		"- Pooled GNOT: `" + strconv.FormatUint(totalGnotAssets, 10) + " ugnot`\n" +
		"- Leased GNOT: `" + strconv.FormatUint(totalLeasedGnot, 10) + " ugnot`\n" +
		"- Total `stGNOT` Shares: `" + strconv.FormatUint(totalShares, 10) + "`\n" +
		"- Active Leases: `" + strconv.Itoa(activeLeases.Size()) + "`\n" +
		"- Treasury Fees: `" + strconv.FormatUint(treasuryFeeAusd, 10) + " uaUSD`\n" +
		"- Insurance Reserve: `" + strconv.FormatUint(insuranceReserveAusd, 10) + " uaUSD`\n"
}
