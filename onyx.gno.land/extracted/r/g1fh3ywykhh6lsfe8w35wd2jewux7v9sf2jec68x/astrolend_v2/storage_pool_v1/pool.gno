// Package storage_pool_v1 implements AstroLend's Gno-native Storage Deposit
// Paymaster Pool ("Gno Storage Pool") & Expiring State Sweeper Market.
//
// GNO-NATIVE ARCHITECTURE:
//   - GNOT holders supply native ugnot -> mint spGNOT virtual shares (anti-inflation).
//   - Data-heavy dApps open over-collateralized Storage Leases (backed >=135% in aUSD)
//     to sponsor on-chain storage deposits (100 ugnot/byte on onyx-1) without locking
//     up their own GNOT capital, paying utilization-based rent in aUSD (85% to spGNOT
//     lenders via WAD accumulator, 15% to protocol treasury).
//   - dApps implementing ttl.Prunable (via gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/ttl) allow any
//     permissionless keeper to call SweepLease(leaseID, maxItems), physically deleting
//     expired AVL entries (bytes_delta < 0 -> GnoVM unlocks GNOT) and claiming a
//     capped aUSD sweeper bounty from the tenant's lease buffer.
package storage_pool_v1

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/ttl"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	// Live onyx-1 chain param: vm:p:storage_price = "100ugnot" per byte
	StoragePriceUgnotPerByte uint64 = 100
	MinLeaseUgnot            uint64 = 100_000 // 1,000 bytes (0.1 GNOT)

	YieldScale uint64 = 1_000_000_000_000 // 1e12 accumulator scale (micro-aUSD * 1e12)

	DefaultMinCollRatioBps uint64 = 13_500 // 135.00% initial collateralization
	DefaultLiqRatioBps     uint64 = 11_000 // 110.00% maintenance threshold
	DefaultLiqBonusBps     uint64 = 800    // 8.00% liquidation bonus
	DefaultProtocolFeeBps  uint64 = 1_500  // 15.00% treasury cut of rent

	BaseRentAprBps uint64 = 400   // 4.00% APR at 0% utilization
	KinkUtilBps    uint64 = 8_500 // 85.00% kink
	KinkRentAprBps uint64 = 1_200 // 12.00% APR at 85% utilization
	MaxRentAprBps  uint64 = 5_000 // 50.00% APR at 100% utilization

	MaxBountyPerItemAusd  uint64 = 10_000_000 // $10.00 max per item
	MaxBountyPerSweepAusd uint64 = 50_000_000 // $50.00 max per sweep tx

	DefaultGnotFeedID = "GNOT/USD"
	DefaultAusdFeedID = "AUSD/USD"
	maxInt64          = uint64(1<<63 - 1)
)

var (
	ErrLeaseNotFound    = errors.New("storage_pool: lease not found")
	ErrLeaseInactive    = errors.New("storage_pool: lease is inactive")
	ErrLeaseNotEmpty    = errors.New("storage_pool: leased ugnot principal still outstanding")
	ErrNoPrunableBound  = errors.New("storage_pool: no ttl.Prunable realm bound to lease")
	ErrZeroYield        = errors.New("storage_pool: no unclaimed aUSD yield")
)

type LenderAccount struct {
	Shares      uint64
	RewardDebt  uint64
	PendingAusd uint64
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
	TotalRentPaidAusd   uint64
	TotalPruned         uint64
	TotalFreedBytes     uint64
	TotalBountyPaidAusd uint64
	Active              bool
}

var (
	selfAddr        address
	admin           address
	guardian        address
	treasury        address
	ausdTokenKey    string
	paused          bool
	reentrancyDepth int

	minCollRatioBps uint64 = DefaultMinCollRatioBps
	liqRatioBps     uint64 = DefaultLiqRatioBps
	liqBonusBps     uint64 = DefaultLiqBonusBps
	protocolFeeBps  uint64 = DefaultProtocolFeeBps

	totalGnotAssets        uint64
	totalLeasedGnot        uint64
	idleUgnot              uint64
	totalShares            uint64
	accAusdPerShare        uint64 // scaled by YieldScale
	totalTenantAusd        uint64
	totalUnclaimedYieldAusd uint64
	treasuryFeeAusd        uint64
	totalRentCollectedAusd uint64
	totalBountiesPaidAusd  uint64
	totalPrunedItems       uint64
	totalFreedBytes        uint64

	lenders    avl.Tree // address.String() -> *LenderAccount
	leases     avl.Tree // strconv.FormatUint(id, 10) -> *StorageLease
	prunables  avl.Tree // strconv.FormatUint(id, 10) -> ttl.Prunable
	leaseOrder []uint64
	nextLeaseID uint64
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

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func leaseKey(id uint64) string {
	return strconv.FormatUint(id, 10)
}

func getLease(id uint64) *StorageLease {
	v := leases.Get(leaseKey(id))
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

func PendingYieldAusd(user address) uint64 {
	v := lenders.Get(user.String())
	if v == nil {
		return 0
	}
	acct := v.(*LenderAccount)
	ent := rewardEntitlement(acct.Shares, accAusdPerShare)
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

// CurrentRentAprBps computes utilization-driven lease rent APR in bps:
//   - [0%, 85%]:  linearly 4.00% -> 12.00%
//   - (85%, 100%]: linearly 12.00% -> 50.00%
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

func readGnotAusdPriceOrSnapshot(lease *StorageLease) (uint64, uint64, bool) {
	ora := oracle_adapter.OracleHandle()
	if ora != nil {
		gp, ap, stale := ora.GetPriceReadOnly(DefaultGnotFeedID, DefaultAusdFeedID)
		if !stale && gp > 0 && ap > 0 {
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
	if ugnotAmt == 0 {
		return 0
	}
	// Value of ugnot in aUSD6 (both have 6 decimals), rounded UP for protocol safety
	valAusd, ok1 := math.CollateralValueInLoan(ugnotAmt, gnotUSD8, ausdUSD8, 6, 6)
	if !ok1 {
		panic(types.ErrInvalidAmount)
	}
	req, ok2 := fp.MulDivUp(valAusd, ratioBps, fp.BpsScale)
	if !ok2 {
		panic(types.ErrInvalidAmount)
	}
	return req
}

func accrueLeaseRentInternal(lease *StorageLease, now int64) uint64 {
	if !lease.Active || lease.LeasedUgnot == 0 {
		lease.LastRentAccrual = now
		return 0
	}
	if now <= lease.LastRentAccrual {
		return 0
	}
	dt := uint64(now - lease.LastRentAccrual)
	gnotUSD8, ausdUSD8, fresh := readGnotAusdPriceOrSnapshot(lease)
	if fresh && gnotUSD8 > 0 {
		lease.LastGnotPriceUSD8 = gnotUSD8
	}
	lease.LastRentAccrual = now
	if gnotUSD8 == 0 || ausdUSD8 == 0 || lease.AusdBalance == 0 {
		return 0
	}
	leasedValAusd, ok1 := math.CollateralValueInLoan(lease.LeasedUgnot, gnotUSD8, ausdUSD8, 6, 6)
	if !ok1 || leasedValAusd == 0 {
		return 0
	}
	aprBps := CurrentRentAprBps()
	annualRent, ok2 := fp.MulDivUp(leasedValAusd, aprBps, fp.BpsScale)
	if !ok2 {
		panic(types.ErrInvalidAmount)
	}
	rentAusd, ok3 := fp.MulDivUp(annualRent, dt, fp.SecPerYear)
	if !ok3 {
		panic(types.ErrInvalidAmount)
	}
	if rentAusd == 0 {
		return 0
	}
	charged := rentAusd
	if charged > lease.AusdBalance {
		charged = lease.AusdBalance
	}
	lease.AusdBalance -= charged
	totalTenantAusd -= charged
	lease.TotalRentPaidAusd += charged
	totalRentCollectedAusd += charged

	fee, _ := fp.MulDivDown(charged, protocolFeeBps, fp.BpsScale)
	lenderAmt := charged - fee

	if totalShares > 0 && lenderAmt > 0 {
		deltaPerShare, okD := fp.MulDivDown(lenderAmt, YieldScale, totalShares)
		if okD && deltaPerShare > 0 {
			dist, _ := fp.MulDivDown(deltaPerShare, totalShares, YieldScale)
			if dist > lenderAmt {
				dist = lenderAmt
			}
			dust := lenderAmt - dist
			accAusdPerShare += deltaPerShare
			totalUnclaimedYieldAusd += dist
			treasuryFeeAusd += fee + dust
		} else {
			treasuryFeeAusd += charged
		}
	} else {
		treasuryFeeAusd += charged
	}

	chain.Emit(
		"StorageRentAccrued",
		"lease_id", strconv.FormatUint(lease.ID, 10),
		"rent_ausd", strconv.FormatUint(charged, 10),
	)
	return charged
}

// ---------------------------------------------------------------- Governance

func SetPaused(cur realm, p bool) {
	assertAdminOrGuardian(cur)
	paused = p
	chain.Emit("StoragePoolPaused", "paused", strconv.FormatBool(p))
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
	if minCollBps < 11_500 || liqBps < 10_200 || liqBps >= minCollBps || bonusBps > 1_500 || feeBps > types.MaxFeeBps {
		panic(types.ErrInvalidConfig)
	}
	minCollRatioBps = minCollBps
	liqRatioBps = liqBps
	liqBonusBps = bonusBps
	protocolFeeBps = feeBps
}

func WithdrawTreasuryFees(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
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

// ---------------------------------------------------------------- Lender Functions (Deposit GNOT / Earn aUSD)

// DepositGnot deposits native ugnot sent with the transaction, minting spGNOT shares.
func DepositGnot(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	if !cur.Previous().IsUserCall() {
		panic(types.ErrUnauthorized)
	}
	caller := cur.Previous().Address()
	sent64 := unsafe.OriginSend().AmountOf("ugnot")
	if sent64 <= 0 {
		panic(types.ErrInvalidAmount)
	}
	sent := uint64(sent64)

	ro := banker.NewReadonlyBanker()
	bal := uint64(ro.GetCoins(selfAddr).AmountOf("ugnot"))
	reqBal, okBal := fp.AddU64(idleUgnot, sent)
	if !okBal || bal < reqBal {
		panic(types.ErrInvalidAmount)
	}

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
	idleUgnot = reqBal
	totalShares = nextShares
	acct.Shares = nextUserShares
	acct.RewardDebt = rewardEntitlement(acct.Shares, accAusdPerShare)
	saveOrPruneLender(caller, acct)

	chain.Emit("StorageGnotDeposited", "lender", caller.String(), "ugnot", strconv.FormatUint(sent, 10), "shares", strconv.FormatUint(shares, 10))
	return shares
}

// WithdrawGnot redeems spGNOT shares (or exact ugnot assets) from idle liquidity and auto-claims pending aUSD yield.
func WithdrawGnot(cur realm, assets uint64, shares uint64) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	if (assets == 0) == (shares == 0) {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	v := lenders.Get(caller.String())
	if v == nil {
		panic(types.ErrInvalidAmount)
	}
	acct := v.(*LenderAccount)
	settleLender(acct)

	if assets > 0 {
		s, ok := math.ToSharesUp(assets, totalGnotAssets, totalShares)
		if !ok || s == 0 {
			panic(types.ErrZeroShares)
		}
		shares = s
	} else {
		a, ok := math.ToAssetsDown(shares, totalGnotAssets, totalShares)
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

// ClaimYield claims accrued aUSD storage-rent yield without unbonding GNOT.
func ClaimYield(cur realm) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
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

// OpenLease finances native ugnot storage deposits for a dApp/sponsor address,
// backed by >=135% aUSD collateral verified via AstroOracle (GNOT/USD + AUSD/USD).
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
	if leasedUgnot > idleUgnot {
		panic(types.ErrInsufficientLiq)
	}

	gnotUSD8, ausdUSD8, okOra := oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	reqAusd := requiredCollateralAusd(leasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
	if ausdDeposit < reqAusd {
		panic(types.ErrInsufficientHealth)
	}

	caller := cur.Previous().Address()
	pullAusd(cur, caller, ausdDeposit)

	nextLeaseID++
	now := time.Now().Unix()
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
		Active:             true,
	}

	leases.Set(leaseKey(lease.ID), lease)
	leaseOrder = append(leaseOrder, lease.ID)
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

// BindPrunable links a ttl.Prunable consumer realm to a StorageLease so permissionless
// keepers can call SweepLease to physically prune expired state and reclaim GNOT.
func BindPrunable(cur realm, leaseID uint64, target ttl.Prunable) {
	if target == nil {
		panic(types.ErrInvalidConfig)
	}
	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	prev := cur.Previous()
	caller := prev.Address()
	allowed := caller == lease.Tenant || caller == admin ||
		(lease.TargetRealmPath != "" && prev.PkgPath() == lease.TargetRealmPath)
	if !allowed {
		panic(types.ErrUnauthorized)
	}
	prunables.Set(leaseKey(leaseID), target)
	chain.Emit("StoragePrunableBound", "lease_id", leaseKey(leaseID), "caller", caller.String())
}

// AccrueLeaseRent realizes elapsed utilization-based storage rent in aUSD into spGNOT rewards.
func AccrueLeaseRent(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	lease := mustGetLease(leaseID)
	return accrueLeaseRentInternal(lease, time.Now().Unix())
}

// TopUpRentAusd allows anyone (dApp team or user) to add aUSD collateral/rent buffer to a lease.
func TopUpRentAusd(cur realm, leaseID uint64, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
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
	accrueLeaseRentInternal(lease, time.Now().Unix())

	caller := cur.Previous().Address()
	pullAusd(cur, caller, amount)
	lease.AusdBalance += amount
	totalTenantAusd += amount

	chain.Emit("StorageRentToppedUp", "lease_id", leaseKey(leaseID), "from", caller.String(), "ausd", strconv.FormatUint(amount, 10))
}

// RepayStorageGnot returns native ugnot principal back to the pool so idle liquidity grows.
func RepayStorageGnot(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	if !cur.Previous().IsUserCall() {
		panic(types.ErrUnauthorized)
	}
	sent64 := unsafe.OriginSend().AmountOf("ugnot")
	if sent64 <= 0 {
		panic(types.ErrInvalidAmount)
	}
	sent := uint64(sent64)

	lease := mustGetLease(leaseID)
	if !lease.Active {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(lease, time.Now().Unix())

	if lease.LeasedUgnot == 0 {
		panic(ErrLeaseNotEmpty) // nothing left to repay; send refund? Better reject 0-debt repay cleanly
	}
	repay := sent
	if repay > lease.LeasedUgnot {
		repay = lease.LeasedUgnot
	}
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

// CloseLease closes a fully-repaid lease and returns remaining aUSD buffer to the tenant.
func CloseLease(cur realm, leaseID uint64) uint64 {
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
	accrueLeaseRentInternal(lease, time.Now().Unix())
	if lease.LeasedUgnot > 0 {
		panic(ErrLeaseNotEmpty)
	}
	refund := lease.AusdBalance
	lease.AusdBalance = 0
	lease.Active = false
	if refund > 0 {
		totalTenantAusd -= refund
		pushAusd(cur, lease.Tenant, refund)
	}
	chain.Emit("StorageLeaseClosed", "lease_id", leaseKey(leaseID), "refund_ausd", strconv.FormatUint(refund, 10))
	return refund
}

// SweepLease permissionlessly prunes expired state on the bound ttl.Prunable realm
// (triggering GnoVM bytes_delta < 0 to unlock GNOT), optionally accepts returned
// ugnot principal, and pays a surplus-bounded aUSD sweeper bounty to caller.
func SweepLease(cur realm, leaseID uint64, maxItems int) (pruned uint64, freedBytes uint64, bountyAusd uint64) {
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
	accrueLeaseRentInternal(lease, now)

	if maxItems <= 0 {
		maxItems = ttl.DefaultPruneBatch
	}
	if maxItems > ttl.MaxPruneBatch {
		maxItems = ttl.MaxPruneBatch
	}

	// Cross-realm deletion: GnoVM refunds |bytes_delta| * 100 ugnot directly to OriginCaller.
	target := vTarget.(ttl.Prunable)
	pruned, freedBytes = target.PruneExpired(cross(cur), maxItems)

	caller := cur.Previous().Address()

	// Optional simultaneous GNOT principal repayment attached to this tx
	if cur.Previous().IsUserCall() {
		sent64 := unsafe.OriginSend().AmountOf("ugnot")
		if sent64 > 0 {
			sent := uint64(sent64)
			repay := sent
			if repay > lease.LeasedUgnot {
				repay = lease.LeasedUgnot
			}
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
	}

	if pruned == 0 {
		return 0, 0, 0
	}

	// Surplus-bounded bounty prevents spam-farming or eroding required collateralization
	if lease.BountyPerItemAusd > 0 && lease.MaxBountySweepAusd > 0 && lease.AusdBalance > 0 {
		rawBounty, okB := fp.MulU64(pruned, lease.BountyPerItemAusd)
		if !okB || rawBounty > lease.MaxBountySweepAusd {
			rawBounty = lease.MaxBountySweepAusd
		}
		gnotUSD8, ausdUSD8, _ := readGnotAusdPriceOrSnapshot(lease)
		minReq := uint64(0)
		if lease.LeasedUgnot > 0 && gnotUSD8 > 0 && ausdUSD8 > 0 {
			minReq = requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, minCollRatioBps)
		}
		surplus := uint64(0)
		if lease.AusdBalance > minReq {
			surplus = lease.AusdBalance - minReq
		}
		if rawBounty > surplus {
			rawBounty = surplus
		}
		bountyAusd = rawBounty
	}

	if bountyAusd > 0 {
		lease.AusdBalance -= bountyAusd
		totalTenantAusd -= bountyAusd
		lease.TotalBountyPaidAusd += bountyAusd
		totalBountiesPaidAusd += bountyAusd
		pushAusd(cur, caller, bountyAusd)
	}

	lease.TotalPruned += pruned
	lease.TotalFreedBytes += freedBytes
	totalPrunedItems += pruned
	totalFreedBytes += freedBytes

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

// LiquidateLease allows any liquidator to repay leased ugnot when a lease's aUSD buffer
// drops below Maintenance Ratio (110%), seizing discounted aUSD collateral (+8% bonus).
func LiquidateLease(cur realm, leaseID uint64, packedObs string) (repaidUgnot uint64, seizedAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	if paused {
		panic(types.ErrPaused)
	}
	if !cur.Previous().IsUserCall() {
		panic(types.ErrUnauthorized)
	}
	sent64 := unsafe.OriginSend().AmountOf("ugnot")
	if sent64 <= 0 {
		panic(types.ErrInvalidAmount)
	}
	sent := uint64(sent64)

	lease := mustGetLease(leaseID)
	if !lease.Active || lease.LeasedUgnot == 0 {
		panic(ErrLeaseInactive)
	}
	accrueLeaseRentInternal(lease, time.Now().Unix())

	gnotUSD8, ausdUSD8, okOra := oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), DefaultGnotFeedID, DefaultAusdFeedID, packedObs)
	if !okOra || gnotUSD8 == 0 || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	lease.LastGnotPriceUSD8 = gnotUSD8

	maintAusd := requiredCollateralAusd(lease.LeasedUgnot, gnotUSD8, ausdUSD8, liqRatioBps)
	if lease.AusdBalance >= maintAusd {
		panic(types.ErrPositionHealthy)
	}

	repaidUgnot = sent
	if repaidUgnot > lease.LeasedUgnot {
		repaidUgnot = lease.LeasedUgnot
	}
	lease.LeasedUgnot -= repaidUgnot
	lease.LeasedBytes = lease.LeasedUgnot / StoragePriceUgnotPerByte
	totalLeasedGnot -= repaidUgnot
	idleUgnot += repaidUgnot

	seizedAusd = requiredCollateralAusd(repaidUgnot, gnotUSD8, ausdUSD8, fp.BpsScale+liqBonusBps)
	if seizedAusd > lease.AusdBalance {
		seizedAusd = lease.AusdBalance
	}
	if seizedAusd > 0 {
		lease.AusdBalance -= seizedAusd
		totalTenantAusd -= seizedAusd
	}
	if lease.LeasedUgnot == 0 && lease.AusdBalance == 0 {
		lease.Active = false
	}

	caller := cur.Previous().Address()
	if sent > repaidUgnot {
		sendUgnot(cur, caller, sent-repaidUgnot)
	}
	if seizedAusd > 0 {
		pushAusd(cur, caller, seizedAusd)
	}

	chain.Emit(
		"StorageLeaseLiquidated",
		"lease_id", leaseKey(leaseID),
		"liquidator", caller.String(),
		"repaid_ugnot", strconv.FormatUint(repaidUgnot, 10),
		"seized_ausd", strconv.FormatUint(seizedAusd, 10),
	)
	return repaidUgnot, seizedAusd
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
	leases.Iterate("", "", func(_ string, val any) bool {
		l := val.(*StorageLease)
		sumLeased += l.LeasedUgnot
		sumTenantAusd += l.AusdBalance
		return false
	})
	if sumLeased != totalLeasedGnot {
		return errors.New("storage_pool invariant: lease ugnot sum mismatch")
	}
	if sumTenantAusd != totalTenantAusd {
		return errors.New("storage_pool invariant: tenant aUSD sum mismatch")
	}

	var sumShares, sumPending uint64
	lenders.Iterate("", "", func(_ string, val any) bool {
		a := val.(*LenderAccount)
		sumShares += a.Shares
		sumPending += a.PendingAusd
		return false
	})
	if sumShares != totalShares {
		return errors.New("storage_pool invariant: lender shares sum mismatch")
	}
	if sumPending > totalUnclaimedYieldAusd {
		return errors.New("storage_pool invariant: pending lender yield > tracked totalUnclaimedYieldAusd")
	}

	tok := grc20reg.Get(ausdTokenKey)
	needAusd := totalTenantAusd + totalUnclaimedYieldAusd + treasuryFeeAusd
	if needAusd > 0 && (tok == nil || uint64(tok.BalanceOf(selfAddr)) < needAusd) {
		return errors.New("storage_pool invariant: physical aUSD < required escrow+yield+fees")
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

func ExportStoragePoolJSON() string {
	now := time.Now().Unix()
	var activeCount int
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
		`,"treasury_fee_ausd":` + strconv.FormatUint(treasuryFeeAusd, 10) +
		`,"total_rent_collected_ausd":` + strconv.FormatUint(totalRentCollectedAusd, 10) +
		`,"total_bounties_paid_ausd":` + strconv.FormatUint(totalBountiesPaidAusd, 10) +
		`,"total_pruned_items":` + strconv.FormatUint(totalPrunedItems, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(totalFreedBytes, 10))

	var leasesJSON strings.Builder
	leasesJSON.WriteByte('[')
	written := 0
	for _, id := range leaseOrder {
		l := getLease(id)
		if l == nil {
			continue
		}
		if l.Active {
			activeCount++
		}
		if written > 0 {
			leasesJSON.WriteByte(',')
		}
		written++

		hasPrunable := false
		expiredCount := uint64(0)
		if vTarget := prunables.Get(leaseKey(l.ID)); vTarget != nil {
			hasPrunable = true
			expiredCount = vTarget.(ttl.Prunable).ExpiredCount(now)
		}
		gnotUSD8, ausdUSD8, _ := readGnotAusdPriceOrSnapshot(l)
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

		leasesJSON.WriteString(`{"lease_id":` + strconv.FormatUint(l.ID, 10) +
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
			`,"expired_count":` + strconv.FormatUint(expiredCount, 10) +
			`,"created_at":` + strconv.FormatInt(l.CreatedAt, 10) +
			`,"last_rent_accrual":` + strconv.FormatInt(l.LastRentAccrual, 10) +
			`,"active":` + strconv.FormatBool(l.Active) + `}`)
	}
	leasesJSON.WriteByte(']')

	b.WriteString(`,"active_lease_count":` + strconv.Itoa(activeCount) +
		`,"leases":` + leasesJSON.String() + `}`)
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Gno Storage Pool (`storage_pool_v1`)\n\n")
	b.WriteString("- Total GNOT Pooled: `" + strconv.FormatUint(totalGnotAssets, 10) + " ugnot`\n")
	b.WriteString("- Total GNOT Leased (Storage Credit): `" + strconv.FormatUint(totalLeasedGnot, 10) + " ugnot`\n")
	b.WriteString("- Current Rent APR: `" + strconv.FormatUint(CurrentRentAprBps(), 10) + " bps` (paid in aUSD)\n")
	b.WriteString("- Total Pruned Items: `" + strconv.FormatUint(totalPrunedItems, 10) + "` (`" + strconv.FormatUint(totalFreedBytes, 10) + " bytes` freed)\n")
	return b.String()
}
