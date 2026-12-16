// Package adp_stgnot_v1 adapts transferable stGNOT shares from storage_vault_v1
// as first-class AstroLend core_v1 collateral alongside a live discounted NAV
// oracle ("stgnot_nav_v1") and self-repaying yield harvesting.
package adp_stgnot_v1

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/fp"
	ausd "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/interfaces"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/core_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_vault_v1"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	AdapterID     = "stgnot"
	OracleID      = "stgnot_nav_v1"
	FeedStGnotUSD = "STGNOT/USD"
	FeedGnotUSD   = "GNOT/USD"
	FeedAusdUSD   = "AUSD/USD"
	StGnotDecimals uint8 = 9

	DefaultHaircutBps       uint64 = 300   // 3.00% collateral haircut
	DefaultMaxSafeUtilBps   uint64 = 9_500 // 95.00% storage vault utilization circuit breaker
	DefaultHarvestFeeBps    uint64 = 1_000 // 10.00% platform harvest fee on claimed stGNOT yield
	DefaultKeeperBountyBps  uint64 = 100   // 1.00% keeper bounty when caller != borrower
	DefaultHarvestCooldownSec int64 = 900  // 15m anti-JIT harvest cooldown

	MaxHaircutBps      uint64 = 2_500 // 25% hard ceiling
	MaxHarvestFeeBps   uint64 = 2_500 // 25% hard ceiling
	MaxKeeperBountyBps uint64 = 500   // 5% hard ceiling
	MaxCooldownSec     int64  = 86_400

	yieldScale = uint64(1_000_000_000_000) // 1e12 fixed-point scaling for uaUSD per stGNOT share
	maxInt64   = uint64(9223372036854775807)
)

var (
	ErrVaultPaused       = errors.New("adp_stgnot: storage vault paused")
	ErrHarvestCooldown   = errors.New("adp_stgnot: harvest cooldown active")
	ErrNothingToHarvest  = errors.New("adp_stgnot: no claimable collateral yield")
	ErrNoActiveDebt      = errors.New("adp_stgnot: borrower has no active debt")
	ErrActiveDebtUseHarvest = errors.New("adp_stgnot: active debt exists, call HarvestAndRepay first")
	ErrSubDustHarvest    = errors.New("adp_stgnot: harvest below 1 borrow share")
)

type BorrowerYieldAccount struct {
	User          address
	KnownShares   uint64
	RewardDebt    uint64
	PendingAusd   uint64
	TotalRepaidAusd uint64
	TotalClaimedAusd uint64
	LastHarvestAt int64
	HarvestCount  uint64
}

type stGnotAdapter struct{}
type stGnotOracle struct{}

var (
	adapterSingleton = &stGnotAdapter{}
	oracleSingleton  = &stGnotOracle{}

	admin        address
	pendingAdmin address
	feeRecipient address
	selfAddr     address
	coreAddr     address
	paused       bool

	haircutBps         uint64 = DefaultHaircutBps
	maxSafeUtilBps     uint64 = DefaultMaxSafeUtilBps
	harvestFeeBps      uint64 = DefaultHarvestFeeBps
	keeperBountyBps    uint64 = DefaultKeeperBountyBps
	harvestCooldownSec int64  = DefaultHarvestCooldownSec

	reentrancyDepth int
	accYieldPerShare uint64 // uaUSD * yieldScale per stGNOT share held in selfAddr escrow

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
	userList      []address
	harvestTimes  avl.Tree // marketID + ":" + borrower -> int64
	knownMarkets  avl.Tree // marketID -> bool
	marketIDs     []string
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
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

func entitlement(shares, acc uint64) uint64 {
	if shares == 0 || acc == 0 {
		return 0
	}
	v, ok := fp.MulDivDown(shares, acc, yieldScale)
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
	acct := &BorrowerYieldAccount{User: user}
	userAccts.Set(key, acct)
	userList = append(userList, user)
	return acct
}

func settleAcctKnown(acct *BorrowerYieldAccount, effectiveShares uint64) {
	if acct == nil {
		return
	}
	if effectiveShares > 0 {
		gross := entitlement(effectiveShares, accYieldPerShare)
		// If effectiveShares < acct.KnownShares (e.g. collateral reduced by liquidation),
		// scale prior debt conservatively to avoid negative delta or over-claiming.
		priorDebt := acct.RewardDebt
		if effectiveShares < acct.KnownShares && acct.KnownShares > 0 {
			scaledDebt, ok := fp.MulDivDown(acct.RewardDebt, effectiveShares, acct.KnownShares)
			if ok {
				priorDebt = scaledDebt
			}
		}
		if gross > priorDebt {
			delta := gross - priorDebt
			acct.PendingAusd += delta
			totalCreditedToUsersAusd += delta
		}
	}
}

func syncGlobalYield(cur realm) uint64 {
	escrowShares := storage_vault_v1.BalanceOfShares(selfAddr)
	claimed := storage_vault_v1.TryClaimYield(cross(cur))
	if claimed == 0 {
		return 0
	}
	totalClaimedFromVaultAusd += claimed
	if escrowShares > 0 {
		inc, ok := fp.MulDivDown(claimed, yieldScale, escrowShares)
		if ok && inc > 0 {
			accYieldPerShare += inc
		}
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

func reconcileUserCollateral(user address) *BorrowerYieldAccount {
	acct := getOrCreateYieldAcct(user)
	actualTotal := totalCoreCollateralAcrossTrackedMarkets(user)
	prevKnown := acct.KnownShares
	eff := fp.MinU64(prevKnown, actualTotal)
	settleAcctKnown(acct, eff)
	acct.KnownShares = actualTotal
	acct.RewardDebt = entitlement(actualTotal, accYieldPerShare)
	return acct
}

// ---------------------------------------------------------------- Handles & Read API

func Address() address                  { return selfAddr }
func Admin() address                    { return admin }
func FeeRecipient() address             { return feeRecipient }
func IsPaused() bool                    { return paused }
func AssetHandle() interfaces.AssetAdapter { return adapterSingleton }
func OracleHandle() interfaces.PriceOracle { return oracleSingleton }
func HaircutBps() uint64                { return haircutBps }
func MaxSafeUtilBps() uint64            { return maxSafeUtilBps }
func HarvestFeeBps() uint64             { return harvestFeeBps }
func KeeperBountyBps() uint64           { return keeperBountyBps }
func HarvestCooldownSec() int64         { return harvestCooldownSec }

func PendingYieldAusd(user address) uint64 {
	v := userAccts.Get(user.String())
	if v == nil {
		return 0
	}
	acct := v.(*BorrowerYieldAccount)
	previewAcc := accYieldPerShare
	escrowShares := storage_vault_v1.BalanceOfShares(selfAddr)
	if escrowShares > 0 {
		vaultPending := storage_vault_v1.PendingYieldAusd(selfAddr)
		if vaultPending > 0 {
			if inc, ok := fp.MulDivDown(vaultPending, yieldScale, escrowShares); ok {
				previewAcc += inc
			}
		}
	}
	unsettled := fp.SatSubU64(entitlement(acct.KnownShares, previewAcc), acct.RewardDebt)
	return acct.PendingAusd + unsettled
}

// ---------------------------------------------------------------- Admin & Governance

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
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

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	paused = p
	chain.Emit("StGnotAdapterPaused", "paused", strconv.FormatBool(p))
}

func SetRiskParams(cur realm, newHaircutBps, newMaxSafeUtilBps, newHarvestFeeBps, newKeeperBountyBps uint64, newCooldownSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if newHaircutBps > MaxHaircutBps || newMaxSafeUtilBps == 0 || newMaxSafeUtilBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	if newHarvestFeeBps > MaxHarvestFeeBps || newKeeperBountyBps > MaxKeeperBountyBps || newHarvestFeeBps+newKeeperBountyBps > 3_500 {
		panic(types.ErrInvalidConfig)
	}
	if newCooldownSec < 0 || newCooldownSec > MaxCooldownSec {
		panic(types.ErrInvalidConfig)
	}
	haircutBps = newHaircutBps
	maxSafeUtilBps = newMaxSafeUtilBps
	harvestFeeBps = newHarvestFeeBps
	keeperBountyBps = newKeeperBountyBps
	harvestCooldownSec = newCooldownSec
}

func TrackMarket(cur realm, marketID string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	_, _, ok := core_v1.GetMarket(marketID)
	if !ok {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)
}

// RegisterInCore registers both the "stgnot" AssetAdapter and "stgnot_nav_v1" PriceOracle in core_v1.
// Requires core_v1.AuthorizeModule(adp_stgnot_v1.Address(), true) to have been executed by core admin first.
func RegisterInCore(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	core_v1.RegisterAssetAdapter(cross(cur), AdapterID, AssetHandle())
	core_v1.RegisterOracle(cross(cur), OracleID, OracleHandle())
	chain.Emit("StGnotAdapterRegistered", "adapter_id", AdapterID, "oracle_id", OracleID)
}

func WithdrawTreasuryFees(cur realm, to address) uint64 {
	assertAdmin(cur)
	enterNonReentrant()
	defer exitNonReentrant()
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
	chain.Emit("StGnotTreasuryFeesWithdrawn", "to", to.String(), "amount_ausd", strconv.FormatUint(amt, 10))
	return amt
}

// SweepUnallocatedDust allows treasury to sweep residual unallocated rounding/forfeited yield
// strictly above sum(acct.PendingAusd) + treasuryFeeAusd.
func SweepUnallocatedDust(cur realm, to address) uint64 {
	assertAdmin(cur)
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	var pendingSum uint64
	for _, u := range userList {
		acct := userAccts.Get(u.String()).(*BorrowerYieldAccount)
		pendingSum += acct.PendingAusd
	}
	required := pendingSum + treasuryFeeAusd
	bal := safeAusdBalance(selfAddr)
	if bal <= required {
		return 0
	}
	dust := bal - required
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(dust))
	return dust
}

// ---------------------------------------------------------------- AssetAdapter ("stgnot")

func (a *stGnotAdapter) AssetID() string { return AdapterID }
func (a *stGnotAdapter) Decimals() uint8 { return StGnotDecimals }

func (a *stGnotAdapter) BalanceOf(owner address) uint64 {
	target := owner
	if owner == coreAddr {
		target = selfAddr
	}
	return storage_vault_v1.BalanceOfShares(target)
}

func (a *stGnotAdapter) ValidateTransferable(owner address, amount uint64) error {
	if paused || storage_vault_v1.IsPaused() {
		return ErrVaultPaused
	}
	if amount == 0 || !owner.IsValid() {
		return types.ErrInvalidAmount
	}
	return storage_vault_v1.CanTransferShares(owner, amount)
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

	syncGlobalYield(cur)
	beneficiary := parseBeneficiary(from, auxData)
	if beneficiary.IsValid() && beneficiary != coreAddr && beneficiary != selfAddr {
		var acct *BorrowerYieldAccount
		if len(marketIDs) > 0 {
			acct = reconcileUserCollateral(beneficiary)
		} else {
			acct = getOrCreateYieldAcct(beneficiary)
			settleAcctKnown(acct, acct.KnownShares)
		}
		nextShares, ok := fp.AddU64(acct.KnownShares, amount)
		if !ok {
			return types.ErrInvalidAmount
		}
		acct.KnownShares = nextShares
		acct.RewardDebt = entitlement(nextShares, accYieldPerShare)
	}

	storage_vault_v1.TransferSharesFrom(cross(cur), from, selfAddr, amount)
	return nil
}

// TransferOut MUST stay unblocked by cooldowns/high-utilization so core_v1.Liquidate never freezes.
func (a *stGnotAdapter) TransferOut(cur realm, to address, amount uint64, _ string) error {
	if cur.Previous().Address() != coreAddr {
		return types.ErrUnauthorized
	}
	if paused || storage_vault_v1.IsPaused() {
		return ErrVaultPaused
	}
	if amount == 0 || !to.IsValid() || to == selfAddr {
		return types.ErrInvalidAmount
	}

	syncGlobalYield(cur)
	if len(marketIDs) > 0 && userAccts.Has(to.String()) {
		acct := userAccts.Get(to.String()).(*BorrowerYieldAccount)
		actualTotal := totalCoreCollateralAcrossTrackedMarkets(to)
		if actualTotal < acct.KnownShares && acct.KnownShares-actualTotal == amount {
			settleAcctKnown(acct, acct.KnownShares)
			acct.KnownShares = actualTotal
			acct.RewardDebt = entitlement(actualTotal, accYieldPerShare)
		}
	}
	storage_vault_v1.TransferShares(cross(cur), to, amount)
	return nil
}

// ---------------------------------------------------------------- NAV PriceOracle ("stgnot_nav_v1")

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

func computeDiscountedNavUSD8(gnotUSD8 uint64) (uint64, bool) {
	if gnotUSD8 == 0 {
		return 0, false
	}
	sharePriceWad := storage_vault_v1.SharePriceWad()
	if sharePriceWad == 0 {
		return 0, false
	}
	rawNav, ok := fp.MulDivDown(gnotUSD8, sharePriceWad, fp.WAD)
	if !ok || rawNav == 0 {
		return 0, false
	}
	discNav, okD := fp.MulDivDown(rawNav, fp.BpsScale-haircutBps, fp.BpsScale)
	if !okD || discNav == 0 {
		return 0, false
	}
	return discNav, true
}

func (o *stGnotOracle) GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (uint64, uint64, bool) {
	if !isStGnotFeed(collFeedID) && !isStGnotFeed(loanFeedID) {
		return oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), collFeedID, loanFeedID, packedObs)
	}
	if paused {
		return 0, 0, false
	}
	collObs, loanObs := splitObsPair(packedObs)

	var collUSD8, loanUSD8 uint64
	if isStGnotFeed(collFeedID) {
		gnotPx, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), FeedGnotUSD, collObs, 0)
		if !ok {
			return 0, 0, false
		}
		nav, okN := computeDiscountedNavUSD8(gnotPx)
		if !okN {
			return 0, 0, false
		}
		collUSD8 = nav
	} else {
		p, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), collFeedID, collObs, 0)
		if !ok || p == 0 {
			return 0, 0, false
		}
		collUSD8 = p
	}

	if isStGnotFeed(loanFeedID) {
		gnotPx, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), FeedGnotUSD, loanObs, 0)
		if !ok {
			return 0, 0, false
		}
		nav, okN := computeDiscountedNavUSD8(gnotPx)
		if !okN {
			return 0, 0, false
		}
		loanUSD8 = nav
	} else {
		p, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), loanFeedID, loanObs, 0)
		if !ok || p == 0 {
			return 0, 0, false
		}
		loanUSD8 = p
	}

	return collUSD8, loanUSD8, true
}

func (o *stGnotOracle) GetPriceReadOnly(collFeedID, loanFeedID string) (uint64, uint64, bool) {
	base := oracle_adapter.OracleHandle()
	if !isStGnotFeed(collFeedID) && !isStGnotFeed(loanFeedID) {
		return base.GetPriceReadOnly(collFeedID, loanFeedID)
	}
	gnotPx, _, gStale := base.GetPriceReadOnly(FeedGnotUSD, FeedGnotUSD)

	var cUSD8, lUSD8 uint64
	var cStale, lStale bool

	if isStGnotFeed(collFeedID) {
		nav, ok := computeDiscountedNavUSD8(gnotPx)
		cUSD8 = nav
		cStale = paused || storage_vault_v1.IsPaused() || gStale || !ok
	} else {
		c, _, st := base.GetPriceReadOnly(collFeedID, collFeedID)
		cUSD8 = c
		cStale = st
	}

	if isStGnotFeed(loanFeedID) {
		nav, ok := computeDiscountedNavUSD8(gnotPx)
		lUSD8 = nav
		lStale = paused || storage_vault_v1.IsPaused() || gStale || !ok
	} else {
		_, l, st := base.GetPriceReadOnly(loanFeedID, loanFeedID)
		lUSD8 = l
		lStale = st
	}

	return cUSD8, lUSD8, cStale || lStale
}

func (o *stGnotOracle) AssertBridgeHealthy(reserveID string) {
	oracle_adapter.OracleHandle().AssertBridgeHealthy(reserveID)
}

func (o *stGnotOracle) IsSafeMode(feedID string) bool {
	if paused {
		return true
	}
	base := oracle_adapter.OracleHandle()
	if !isStGnotFeed(feedID) {
		return base.IsSafeMode(feedID)
	}
	if storage_vault_v1.IsPaused() || base.IsSafeMode(FeedGnotUSD) {
		return true
	}
	if storage_vault_v1.UtilizationBps() >= maxSafeUtilBps {
		return true
	}
	return false
}

// ---------------------------------------------------------------- Self-Repaying Yield Harvest & Claim

// SyncBorrowerPosition settles pending collateral yield without modifying debt.
func SyncBorrowerPosition(cur realm, marketID string, borrower address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if !borrower.IsValid() || borrower == selfAddr || borrower == coreAddr {
		panic(types.ErrInvalidConfig)
	}
	mp, _, okM := core_v1.GetMarket(marketID)
	if !okM || mp.CollAssetID != AdapterID {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)
	syncGlobalYield(cur)
	acct := reconcileUserCollateral(borrower)
	return acct.PendingAusd
}

// HarvestAndRepay claims storage yield earned by a borrower's pledged stGNOT collateral,
// takes the commercial 10% protocol fee (+ 1% keeper bounty if caller != borrower),
// and repays the borrower's aUSD debt in core_v1.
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
	if !okM || mp.CollAssetID != AdapterID || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != ausd.RegistryKey {
		panic(types.ErrInvalidConfig)
	}
	registerMarketSeen(marketID)

	caller := cur.Previous().Address()
	now := time.Now().Unix()
	hk := marketID + ":" + borrower.String()
	if harvestCooldownSec > 0 {
		if lv := harvestTimes.Get(hk); lv != nil {
			last := lv.(int64)
			if now < last+harvestCooldownSec {
				panic(ErrHarvestCooldown)
			}
		}
	}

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
	curDebt, okD := math.ToAssetsUp(pos.BorrowShares, mState.TotalBorrowAssets, mState.TotalBorrowShares)
	if !okD || curDebt == 0 {
		panic(ErrNoActiveDebt)
	}

	// Only harvest as much as needed (+ fees) to clear debt; surplus remains safely in PendingAusd.
	avail := acct.PendingAusd
	billable := fp.MinU64(avail, curDebt)
	protoCut, _ := fp.MulDivDown(billable, harvestFeeBps, fp.BpsScale)
	var keeperCut uint64
	if keeperBountyBps > 0 && caller != borrower && caller.IsValid() && caller != selfAddr {
		keeperCut, _ = fp.MulDivDown(billable, keeperBountyBps, fp.BpsScale)
	}
	repayBudget := fp.SatSubU64(avail, protoCut+keeperCut)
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

	consumed := protoCut + keeperCut + repaid
	if consumed > acct.PendingAusd {
		panic(types.ErrInvariantBroken)
	}
	acct.PendingAusd -= consumed
	acct.TotalRepaidAusd += repaid
	acct.LastHarvestAt = now
	acct.HarvestCount++
	harvestTimes.Set(hk, now)

	if protoCut > 0 {
		treasuryFeeAusd += protoCut
		totalTreasuryFeesAusd += protoCut
	}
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
		"proto_fee_ausd", strconv.FormatUint(protoCut, 10),
		"keeper_bounty_ausd", strconv.FormatUint(keeperCut, 10),
	)
	return repaid
}

// ClaimCollateralYield lets a collateral owner claim surplus unapplied yield directly in aUSD.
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
	acct.PendingAusd = 0
	acct.TotalClaimedAusd += amt
	totalUserClaimedAusd += amt
	grc20reg.Transfer(0, cur, ausd.RegistryKey, caller, mustInt64(amt))

	chain.Emit("StGnotYieldClaimed", "user", caller.String(), "amount_ausd", strconv.FormatUint(amt, 10))
	return amt
}

// ---------------------------------------------------------------- Invariants & Observability

func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("adp_stgnot invariant: non-zero reentrancyDepth")
	}
	var pendingSum uint64
	for _, u := range userList {
		acct := userAccts.Get(u.String()).(*BorrowerYieldAccount)
		pendingSum += acct.PendingAusd
	}
	required := pendingSum + treasuryFeeAusd
	bal := safeAusdBalance(selfAddr)
	if bal < required {
		return errors.New("adp_stgnot invariant: ausd balance < pending + treasury fees")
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
	escrow := storage_vault_v1.BalanceOfShares(selfAddr)
	gnotPx, _, stale := oracle_adapter.OracleHandle().GetPriceReadOnly(FeedGnotUSD, FeedGnotUSD)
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
		`,"share_price_wad":` + strconv.FormatUint(storage_vault_v1.SharePriceWad(), 10) +
		`,"discounted_nav_usd8":` + strconv.FormatUint(navUSD8, 10) +
		`,"haircut_bps":` + strconv.FormatUint(haircutBps, 10) +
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
	return "# AstroLend stGNOT Adapter (`adp_stgnot_v1`)\n\n" +
		"- Adapter ID: `" + AdapterID + "` (Decimals: `9`)\n" +
		"- Oracle ID: `" + OracleID + "`\n" +
		"- Escrowed Shares: `" + strconv.FormatUint(storage_vault_v1.BalanceOfShares(selfAddr), 10) + "`\n" +
		"- Self-Repaid Debt (uaUSD): `" + strconv.FormatUint(totalRepaidAusd, 10) + "`\n" +
		"- Harvests Executed: `" + strconv.FormatUint(totalHarvests, 10) + "`\n"
}
