// Package cdp_engine is the core multi-branch isolated CDP engine for aUSD.
//
// Security & architectural guarantees (TECHNICAL_SPEC §3.5, §4):
//   - Isolated collateral branches ("ugnot" native, "weth"/"watom" bridged GRC-20,
//     plus reserved CollateralPositionAdapter hook for Phase 2 GnoSwap CLMM LP NFT).
//   - Strict cur.Previous().IsUserCall() before reading OriginSend() on ugnot entrypoints.
//   - Pre/post balance-delta checks on every GRC-20 TransferFrom.
//   - por_guard.AssertBridgeHealthy(reserveID) before any bridged-branch debt expansion.
//   - Oracle Safe Mode blocks debt expansion/collateral withdrawal while keeping
//     repay, add-collateral, and full CloseVault operational.
//   - O(log N + k) ascending interest-rate AVL index "%06d:%020d" for redemptions.
//   - Complete AVL node removal on CloseVault / LiquidateBatch / full Redeem.
//   - Zero admin backdoors: no function allows admin/guardian to withdraw vault collateral.
package cdp_engine

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/por_guard"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/stability_pool"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	UgnotBranchID       = "ugnot"
	maxInt64            = uint64(1<<63 - 1)
	maxRedeemIterations = 200
	defaultRedeemIters  = 50
)

// CollateralPositionAdapter is the Phase 2 hook (compatible with p/astrolock/types.PositionAdapter)
// for self-repaying GnoSwap CLMM LP NFT vaults (BranchLPNFTFuture).
type CollateralPositionAdapter interface {
	ValueUsd8(positionID uint64, fairPriceUsd8 uint64) (uint64, bool)
	HarvestFeesAusd(cur realm, positionID uint64, recipient address) uint64
}

// BranchRecord stores the isolated config, live state, redistribution accumulators,
// and ascending interest-rate AVL index for a single collateral branch.
type BranchRecord struct {
	Config                 types.BranchConfig
	State                  types.BranchState
	Redist                 math.RedistState
	SortedVaultIndex       *avl.Tree     // "%06d:%020d" -> uint64 (vaultID)
	TotalStake             uint64        // exact sum of open vault PrincipalDebt
	WeightedDebtRateSum    types_v2.U128 // exact sum of (v.PrincipalDebt * v.AnnualRateBps)
	TotalGasReserveAusd    uint64        // sum of open vault LiqGasReserveAusd in this branch (ECON-08)
	UnappliedRedistColl    uint64        // redistributed collateral waiting for surviving vaults to settle
	UnappliedRedistDebt    uint64        // redistributed debt waiting for surviving vaults to settle
	VaultCount             int
	BadDebtAusd            uint64
	LastStreamTime         int64  // last branch-level interest stream timestamp (ECON-06)
	StreamedInterestCredit uint64 // branch interest already streamed to SP/Reserve/Eco awaiting vault settle
	StreamedInterestRem    uint64 // fractional numerator carry (< BpsScale*SecPerYear)
	HourlyMintedUsed       uint64 // 1h leaky-bucket mint velocity accumulator (ECON-04)
	LastMintVelocityTime   int64  // last mint velocity timestamp
	PositionAdapter        CollateralPositionAdapter // Phase 2 reserved hook
}

type spInterestSyncer struct{}

func (s *spInterestSyncer) SyncBranchInterest(cur realm, branchID string) uint64 {
	_, spShare := accrueBranchInterestInternal(cur, mustGetBranch(branchID), time.Now().Unix(), false)
	return spShare
}

var (
	selfAddr            address
	spAddr              address
	admin               address
	pendingAdmin        address
	guardian            address
	protocolReserveAddr address
	ecosystemAddr       address
	paused              bool

	nextVaultID         uint64
	totalGasReserveAusd uint64
	protocolReserveAusd uint64

	branches    avl.Tree // branchID -> *BranchRecord
	vaults      avl.Tree // pad20(vaultID) -> *types.Vault
	ownerVaults avl.Tree // owner.String() + ":" + pad20(vaultID) -> uint64 (vaultID)
)

func init(cur realm) {
	selfAddr = cur.Address()
	spAddr = chain.PackageAddress("gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/stability_pool")
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	protocolReserveAddr = deployer
	ecosystemAddr = deployer
}

// ---------------------------------------------------------------- key & math helpers

func pad6(v uint64) string {
	var buf [6]byte
	for i := 5; i >= 0; i-- {
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[:])
}

func pad20(v uint64) string {
	var buf [20]byte
	for i := 19; i >= 0; i-- {
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[:])
}

func rateKey(annualRateBps, vaultID uint64) string {
	return pad6(annualRateBps) + ":" + pad20(vaultID)
}

func vaultKey(vaultID uint64) string {
	return pad20(vaultID)
}

func ownerVaultKey(owner address, vaultID uint64) string {
	return owner.String() + ":" + pad20(vaultID)
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrOverflow)
	}
	return int64(v)
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func mustGetBranch(branchID string) *BranchRecord {
	v := branches.Get(branchID)
	if v == nil {
		panic(types.ErrBranchNotFound)
	}
	return v.(*BranchRecord)
}

func mustGetVault(vaultID uint64) *types.Vault {
	v := vaults.Get(vaultKey(vaultID))
	if v == nil {
		panic(types.ErrVaultNotFound)
	}
	return v.(*types.Vault)
}

func sendCollateral(cur realm, cfg types.BranchConfig, to address, amount uint64) {
	if amount == 0 {
		return
	}
	amt64 := mustInt64(amount)
	switch cfg.Kind {
	case types.BranchNativeUgnot:
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: amt64}})
	case types.BranchBridgedGRC20:
		grc20reg.Transfer(0, cur, cfg.TokenRegistryKey, to, amt64)
	default:
		panic(types.ErrInvalidConfig)
	}
}

func pullGRC20Collateral(cur realm, tokenKey string, from address, amount uint64) {
	amt64 := mustInt64(amount)
	tok := grc20reg.MustGet(tokenKey)
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, tokenKey, from, selfAddr, amt64)
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != amount {
		panic(types.ErrFundsNotReceived)
	}
}

func addWeightedRate(rec *BranchRecord, debt, rateBps uint64) {
	if debt == 0 || rateBps == 0 {
		return
	}
	term := math.WeightedDebtRate(debt, rateBps)
	sum, ok := fp.AddU128(rec.WeightedDebtRateSum, term)
	if !ok {
		panic(types.ErrOverflow)
	}
	rec.WeightedDebtRateSum = sum
}

func subWeightedRate(rec *BranchRecord, debt, rateBps uint64) {
	if debt == 0 || rateBps == 0 {
		return
	}
	term := math.WeightedDebtRate(debt, rateBps)
	if rec.WeightedDebtRateSum.Cmp(term) <= 0 {
		rec.WeightedDebtRateSum = fp.U128Zero()
		return
	}
	diff, ok := fp.SubU128(rec.WeightedDebtRateSum, term)
	if !ok {
		rec.WeightedDebtRateSum = fp.U128Zero()
		return
	}
	rec.WeightedDebtRateSum = diff
}

func syncRedistStrings(rec *BranchRecord) {
	rec.State.RedistCollPerDebt = fp.U128String(rec.Redist.LColl)
	rec.State.RedistDebtPerDebt = fp.U128String(rec.Redist.LDebt)
}

func mintProtocolFeeAusd(cur realm, to address, amount int64, accrued bool) {
	if accrued {
		ausd.MintAccruedInterest(cross(cur), to, amount)
		return
	}
	ausd.Mint(cross(cur), to, amount)
}

// distributeProtocolFee mints `fee` aUSD and routes it 75% SP / 15% Reserve / 10% Ecosystem.
// When accrued == true (borrow interest already owed by existing debt), it uses
// ausd.MintAccruedInterest so MintPaused/GlobalDebtCap never forgive accrued interest (H-02).
// Returns spShare so stability_pool's InterestSyncer can apply yield without cross-realm re-entrancy.
func distributeProtocolFee(cur realm, rec *BranchRecord, fee uint64, accrued, notifySP bool) uint64 {
	if fee == 0 {
		return 0
	}
	spShare, resShare, ecoShare := math.SplitFee(fee)
	if spShare > 0 {
		mintProtocolFeeAusd(cur, spAddr, mustInt64(spShare), accrued)
		if notifySP {
			stability_pool.DistributeInterest(cross(cur), rec.Config.BranchID, spShare)
		}
	}
	if resShare > 0 {
		mintProtocolFeeAusd(cur, selfAddr, mustInt64(resShare), accrued)
		var ok bool
		protocolReserveAusd, ok = fp.AddU64(protocolReserveAusd, resShare)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	if ecoShare > 0 {
		mintProtocolFeeAusd(cur, ecosystemAddr, mustInt64(ecoShare), accrued)
	}
	return spShare
}

// accrueBranchInterest continuously streams floor-bounded branch aggregate borrow interest into
// stability_pool / Reserve / Ecosystem using WeightedDebtRateSum + remainder carry (ECON-06),
// defeating semi-JIT SP sniping ahead of lazy vault settlement.
func accrueBranchInterest(cur realm, rec *BranchRecord, now int64) uint64 {
	agg, _ := accrueBranchInterestInternal(cur, rec, now, true)
	return agg
}

func accrueBranchInterestInternal(cur realm, rec *BranchRecord, now int64, notifySP bool) (uint64, uint64) {
	if rec.Config.Shutdown {
		return 0, 0
	}
	if rec.LastStreamTime == 0 {
		rec.LastStreamTime = now
		return 0, 0
	}
	if now <= rec.LastStreamTime {
		return 0, 0
	}
	if rec.WeightedDebtRateSum.IsZero() {
		rec.LastStreamTime = now
		rec.StreamedInterestRem = 0
		return 0, 0
	}
	agg, rem, ok := math.AggregateInterestFloorWithRem(rec.WeightedDebtRateSum, now-rec.LastStreamTime, rec.StreamedInterestRem)
	if !ok {
		panic(types.ErrOverflow)
	}
	rec.LastStreamTime = now
	rec.StreamedInterestRem = rem
	var spShare uint64
	if agg > 0 {
		rec.StreamedInterestCredit, ok = fp.AddU64(rec.StreamedInterestCredit, agg)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, agg)
		if !ok {
			panic(types.ErrOverflow)
		}
		avgRate := branchAvgRateBps(rec)
		if avgRate > 0 && now > rec.State.LastAccrualTime {
			if idx, okIdx := math.AccrueBorrowIndex(fp.MustParseU128(rec.State.BorrowIndex), avgRate, now-rec.State.LastAccrualTime); okIdx {
				rec.State.BorrowIndex = fp.U128String(idx)
			}
		}
		rec.State.LastAccrualTime = now
		spShare = distributeProtocolFee(cur, rec, agg, true, notifySP)
	}
	return agg, spShare
}

// AccrueBranchInterest permissionlessly settles continuous branch-level interest to SP/Reserve/Eco.
func AccrueBranchInterest(cur realm, branchID string) uint64 {
	return accrueBranchInterest(cur, mustGetBranch(branchID), time.Now().Unix())
}

// settleVault applies pending redistribution rewards/debt and continuous accrued interest
// to vault v, reconciling against already-streamed branch interest without forgiving debt (H-02, ECON-06).
func settleVault(cur realm, rec *BranchRecord, v *types.Vault, now int64) (interest uint64) {
	accrueBranchInterest(cur, rec, now)

	snapC := fp.MustParseU128(v.RedistCollSnapshot)
	snapD := fp.MustParseU128(v.RedistDebtSnapshot)
	pendingColl, pendingDebt, err := math.PendingRedist(v.PrincipalDebt, rec.Redist, snapC, snapD)
	if err != nil {
		panic(err)
	}
	if pendingColl > 0 || pendingDebt > 0 {
		v.RedistCollSnapshot = fp.U128String(rec.Redist.LColl)
		v.RedistDebtSnapshot = fp.U128String(rec.Redist.LDebt)
	}

	if pendingColl > 0 {
		var ok bool
		v.Collateral, ok = fp.AddU64(v.Collateral, pendingColl)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.UnappliedRedistColl = fp.SatSubU64(rec.UnappliedRedistColl, pendingColl)
	}

	var ok bool
	interest, ok = math.AccruedInterest(v.PrincipalDebt, v.AnnualRateBps, now-v.LastInterestTime)
	if !ok {
		panic(types.ErrOverflow)
	}
	if now > v.LastInterestTime {
		v.LastInterestTime = now
	}

	debtInc, ok := fp.AddU64(pendingDebt, interest)
	if !ok {
		panic(types.ErrOverflow)
	}
	if debtInc > 0 {
		subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		v.PrincipalDebt, ok = fp.AddU64(v.PrincipalDebt, debtInc)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.TotalStake, ok = fp.AddU64(rec.TotalStake, debtInc)
		if !ok {
			panic(types.ErrOverflow)
		}
		addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)

		// pendingDebt was already inside TotalPrincipalDebt when redistributed; add any ceil excess.
		if pendingDebt > rec.UnappliedRedistDebt {
			ceilExcess := pendingDebt - rec.UnappliedRedistDebt
			rec.UnappliedRedistDebt = 0
			rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, ceilExcess)
			if !ok {
				panic(types.ErrOverflow)
			}
		} else {
			rec.UnappliedRedistDebt -= pendingDebt
		}
		if interest > 0 {
			alreadyStreamed := fp.MinU64(interest, rec.StreamedInterestCredit)
			rec.StreamedInterestCredit -= alreadyStreamed
			netNewInterest := interest - alreadyStreamed
			if netNewInterest > 0 {
				rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, netNewInterest)
				if !ok {
					panic(types.ErrOverflow)
				}
				avgRate := branchAvgRateBps(rec)
				if avgRate > 0 && now > rec.State.LastAccrualTime {
					if idx, okIdx := math.AccrueBorrowIndex(fp.MustParseU128(rec.State.BorrowIndex), avgRate, now-rec.State.LastAccrualTime); okIdx {
						rec.State.BorrowIndex = fp.U128String(idx)
					}
				}
				rec.State.LastAccrualTime = now
				distributeProtocolFee(cur, rec, netNewInterest, true, true)
			}
		}
	}
	return interest
}

func branchAvgRateBps(rec *BranchRecord) uint64 {
	if rec.TotalStake == 0 {
		return 0
	}
	q, ok := fp.MulDivU128x64ToU64Floor(rec.WeightedDebtRateSum, 1, rec.TotalStake)
	if !ok {
		return 0
	}
	return q
}

func effectiveVaultDebt(v *types.Vault) uint64 {
	d, ok := fp.AddU64(v.PrincipalDebt, v.LiqGasReserveAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	return d
}

func branchEffectiveDebt(rec *BranchRecord) uint64 {
	d, ok := fp.AddU64(rec.State.TotalPrincipalDebt, rec.TotalGasReserveAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	return d
}

func checkBranchMintVelocity(rec *BranchRecord, mintAusd uint64, now int64) (uint64, int64, bool) {
	maxH := rec.Config.MaxHourlyMintAusd
	if maxH == 0 || mintAusd == 0 {
		return rec.HourlyMintedUsed, rec.LastMintVelocityTime, true
	}
	if rec.LastMintVelocityTime == 0 {
		if mintAusd > maxH {
			return 0, 0, false
		}
		return mintAusd, now, true
	}
	curUsed := rec.HourlyMintedUsed
	if now > rec.LastMintVelocityTime {
		dt := now - rec.LastMintVelocityTime
		if dt >= types.MintVelocityWindowSec {
			curUsed = 0
		} else {
			decayed, ok := fp.MulDiv64Floor(maxH, uint64(dt), uint64(types.MintVelocityWindowSec))
			if !ok {
				curUsed = 0
			} else {
				curUsed = fp.SatSubU64(curUsed, decayed)
			}
		}
	} else {
		now = rec.LastMintVelocityTime
	}
	nextUsed, ok := fp.AddU64(curUsed, mintAusd)
	if !ok || nextUsed > maxH {
		return 0, 0, false
	}
	return nextUsed, now, true
}

func isBranchRecoveryMode(rec *BranchRecord, priceUsd8 uint64) bool {
	effDebt := branchEffectiveDebt(rec)
	if effDebt == 0 {
		return false
	}
	tcr := math.TCRBps(rec.State.TotalCollateral, priceUsd8, rec.Config.CollateralDecimals, effDebt)
	return tcr < rec.Config.CCRBps
}

func removeVaultRecords(rec *BranchRecord, v *types.Vault) {
	vaults.Remove(vaultKey(v.ID))
	ownerVaults.Remove(ownerVaultKey(v.Owner, v.ID))
	rec.SortedVaultIndex.Remove(rateKey(v.AnnualRateBps, v.ID))
	if rec.VaultCount > 0 {
		rec.VaultCount--
	}
	if rec.VaultCount == 0 {
		rec.StreamedInterestRem = 0
	}
	rec.TotalStake = fp.SatSubU64(rec.TotalStake, v.PrincipalDebt)
	subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
}

func changeVaultRate(cur realm, rec *BranchRecord, v *types.Vault, newRateBps uint64, now int64) uint64 {
	if !rec.Config.IsRateInBounds(newRateBps) {
		panic(types.ErrRateOutOfBounds)
	}
	if newRateBps == v.AnnualRateBps {
		return 0
	}
	rateFee, ok := math.RateChangeFee(v.PrincipalDebt, v.AnnualRateBps, newRateBps, now, v.LastRateChangeTime, rec.Config.RateCooldownSec)
	if !ok {
		panic(types.ErrOverflow)
	}

	// Remove old index & weighted rate term
	rec.SortedVaultIndex.Remove(rateKey(v.AnnualRateBps, v.ID))
	subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)

	if rateFee > 0 {
		v.PrincipalDebt, ok = fp.AddU64(v.PrincipalDebt, rateFee)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.TotalStake, ok = fp.AddU64(rec.TotalStake, rateFee)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, rateFee)
		if !ok {
			panic(types.ErrOverflow)
		}
		distributeProtocolFee(cur, rec, rateFee, false, true)
	}

	v.AnnualRateBps = newRateBps
	v.LastRateChangeTime = now
	rec.SortedVaultIndex.Set(rateKey(v.AnnualRateBps, v.ID), v.ID)
	addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
	return rateFee
}

// ---------------------------------------------------------------- governance

// RegisterBranch registers an isolated collateral branch and ensures its Stability Pool exists.
func RegisterBranch(cur realm, cfg types.BranchConfig) {
	assertAdmin(cur)
	if strings.Contains(cfg.BranchID, ":") {
		panic(types.ErrInvalidConfig)
	}
	if err := cfg.Validate(); err != nil {
		panic(err)
	}
	if branches.Has(cfg.BranchID) {
		panic(types.ErrBranchExists)
	}
	if cfg.Kind == types.BranchBridgedGRC20 && grc20reg.Get(cfg.TokenRegistryKey) == nil {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	rec := &BranchRecord{
		Config:           cfg,
		State:            types.NewBranchState(now),
		SortedVaultIndex: avl.NewTree(),
	}
	branches.Set(cfg.BranchID, rec)

	if cfg.Kind != types.BranchLPNFTFuture && stability_pool.EngineAddress() == selfAddr {
		if !stability_pool.HasPool(cfg.BranchID) {
			stability_pool.RegisterPool(cross(cur), cfg.BranchID, cfg.Kind, cfg.TokenRegistryKey, cfg.CollateralDecimals, 0)
		}
		if !stability_pool.HasInterestSyncer() {
			stability_pool.SetInterestSyncer(cross(cur), &spInterestSyncer{})
		}
	}

	chain.Emit(
		"BranchRegistered",
		"branch_id", cfg.BranchID,
		"kind", string(cfg.Kind),
		"mcr_bps", strconv.FormatUint(cfg.MCRBps, 10),
		"debt_cap_ausd", strconv.FormatUint(cfg.DebtCapAusd, 10),
	)
}

// RegisterBranchParams is the primitive-argument wrapper of RegisterBranch for gnokey CLI / scripts.
func RegisterBranchParams(
	cur realm,
	branchID string,
	kind string,
	symbol string,
	tokenRegistryKey string,
	collateralDecimals uint8,
	oracleFeedID string,
	porReserveID string,
	mcrBps, ccrBps, scrBps uint64,
	minDebtAusd, liqGasReserveAusd uint64,
	liqSPBonusBps, liqKeeperTipBps uint64,
	minRateBps, maxRateBps uint64,
	rateCooldownSec int64,
	debtCapAusd uint64,
	redeemBaseHalfLifeSec int64,
	minRedeemFeeBps, maxRedeemFeeBps uint64,
) {
	RegisterBranch(cur, types.BranchConfig{
		BranchID:              branchID,
		Kind:                  types.BranchKind(kind),
		Symbol:                symbol,
		TokenRegistryKey:      tokenRegistryKey,
		CollateralDecimals:    collateralDecimals,
		OracleFeedID:          oracleFeedID,
		PoRReserveID:          porReserveID,
		MCRBps:                mcrBps,
		CCRBps:                ccrBps,
		SCRBps:                scrBps,
		MinDebtAusd:           minDebtAusd,
		LiqGasReserveAusd:     liqGasReserveAusd,
		LiqSPBonusBps:         liqSPBonusBps,
		LiqKeeperTipBps:       liqKeeperTipBps,
		MinRateBps:            minRateBps,
		MaxRateBps:            maxRateBps,
		RateCooldownSec:       rateCooldownSec,
		DebtCapAusd:           debtCapAusd,
		RedeemBaseHalfLifeSec: redeemBaseHalfLifeSec,
		MinRedeemFeeBps:       minRedeemFeeBps,
		MaxRedeemFeeBps:       maxRedeemFeeBps,
	})
}

// RegisterPositionAdapter binds a Phase 2 CLMM LP NFT CollateralPositionAdapter to a BranchLPNFTFuture branch.
func RegisterPositionAdapter(cur realm, branchID string, adapter CollateralPositionAdapter) {
	assertAdmin(cur)
	rec := mustGetBranch(branchID)
	if rec.Config.Kind != types.BranchLPNFTFuture || adapter == nil {
		panic(types.ErrInvalidConfig)
	}
	rec.PositionAdapter = adapter
	chain.Emit("PositionAdapterRegistered", "branch_id", branchID)
}

// HarvestAndRepay is the Phase 2 self-repaying LP NFT hook: harvests accrued swap fees
// from the registered CollateralPositionAdapter and applies them directly to reduce vault debt.
// Any excess above what can be repaid while keeping PrincipalDebt >= MinDebtAusd is refunded to Owner.
func HarvestAndRepay(cur realm, vaultID uint64) uint64 {
	v := mustGetVault(vaultID)
	rec := mustGetBranch(v.BranchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}
	if rec.Config.Kind != types.BranchLPNFTFuture || rec.PositionAdapter == nil {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	settleVault(cur, rec, v, now)

	preBal := ausd.BalanceOf(selfAddr)
	harvested := rec.PositionAdapter.HarvestFeesAusd(cross(cur), v.ID, selfAddr)
	if harvested == 0 {
		return 0
	}
	postBal := ausd.BalanceOf(selfAddr)
	if postBal < preBal || uint64(postBal-preBal) < harvested {
		panic(types.ErrFundsNotReceived)
	}
	repay := fp.MinU64(harvested, fp.SatSubU64(v.PrincipalDebt, rec.Config.MinDebtAusd))
	if repay > 0 {
		subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		v.PrincipalDebt -= repay
		rec.TotalStake = fp.SatSubU64(rec.TotalStake, repay)
		rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, repay)
		addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		ausd.Burn(cross(cur), mustInt64(repay))
	}
	if excess := harvested - repay; excess > 0 {
		ausd.Transfer(cross(cur), v.Owner, mustInt64(excess))
	}
	chain.Emit("VaultHarvestRepaid", "vault_id", strconv.FormatUint(v.ID, 10), "repaid_ausd", strconv.FormatUint(repay, 10))
	return repay
}

// SetBranchMintPaused pauses (admin or guardian) or unpauses (admin only) debt expansion on one branch.
func SetBranchMintPaused(cur realm, branchID string, p bool) {
	caller := cur.Previous().Address()
	if p {
		if caller != admin && caller != guardian {
			panic(types.ErrUnauthorized)
		}
	} else if caller != admin {
		panic(types.ErrUnauthorized)
	}
	rec := mustGetBranch(branchID)
	rec.Config.MintPaused = p
	chain.Emit("BranchMintPausedSet", "branch_id", branchID, "paused", strconv.FormatBool(p))
}

// BindInterestSyncer attaches cdp_engine's continuous interest sync hook to stability_pool (admin only).
func BindInterestSyncer(cur realm) {
	assertAdmin(cur)
	if stability_pool.EngineAddress() != selfAddr {
		panic(types.ErrEngineNotSet)
	}
	stability_pool.SetInterestSyncer(cross(cur), &spInterestSyncer{})
}

// SetBranchMintVelocityCap updates the 1-hour leaky-bucket mint cap for branchID (admin only; 0 disables).
func SetBranchMintVelocityCap(cur realm, branchID string, maxHourlyAusd uint64) {
	assertAdmin(cur)
	rec := mustGetBranch(branchID)
	rec.Config.MaxHourlyMintAusd = maxHourlyAusd
	chain.Emit("BranchMintVelocityCapSet", "branch_id", branchID, "max_hourly_ausd", strconv.FormatUint(maxHourlyAusd, 10))
}

// TopUpProtocolReserve allows anyone to donate aUSD directly into the in-contract bad-debt buffer (ECON-03).
func TopUpProtocolReserve(cur realm, amount uint64) {
	if amount == 0 || amount > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	pre := ausd.BalanceOf(selfAddr)
	ausd.TransferFrom(cross(cur), caller, selfAddr, int64(amount))
	post := ausd.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != amount {
		panic(types.ErrFundsNotReceived)
	}
	var ok bool
	protocolReserveAusd, ok = fp.AddU64(protocolReserveAusd, amount)
	if !ok {
		panic(types.ErrOverflow)
	}
	chain.Emit("ProtocolReserveToppedUp", "from", caller.String(), "amount", strconv.FormatUint(amount, 10))
}

// SetBranchDebtCap updates the branch debt cap (admin only).
func SetBranchDebtCap(cur realm, branchID string, cap uint64) {
	assertAdmin(cur)
	rec := mustGetBranch(branchID)
	if cap < rec.Config.MinDebtAusd {
		panic(types.ErrInvalidConfig)
	}
	rec.Config.DebtCapAusd = cap
	chain.Emit("BranchDebtCapSet", "branch_id", branchID, "debt_cap_ausd", strconv.FormatUint(cap, 10))
}

// EmergencyPause pauses debt expansion globally (admin or guardian).
func EmergencyPause(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(types.ErrUnauthorized)
	}
	paused = true
	chain.Emit("EnginePaused", "by", caller.String())
}

// SetPaused pauses or unpauses globally (admin only).
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("EnginePauseSet", "paused", strconv.FormatBool(p))
}

// SetGuardian replaces the guardian (admin only).
func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	guardian = g
	chain.Emit("GuardianSet", "guardian", g.String())
}

// SetProtocolReserve configures the recipient of collateral redemption fees (admin only).
func SetProtocolReserve(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	protocolReserveAddr = addr
	chain.Emit("ProtocolReserveSet", "reserve", addr.String())
}

// SetEcosystemTreasury configures the recipient of the 10% ecosystem fee share (admin only).
func SetEcosystemTreasury(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	ecosystemAddr = addr
	chain.Emit("EcosystemTreasurySet", "ecosystem", addr.String())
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

// CancelPendingAdmin clears a pending admin handover.
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
}

// ---------------------------------------------------------------- vault lifecycle

func openVaultInternal(cur realm, rec *BranchRecord, owner address, collAmount, mintAusd, annualRateBps uint64, packedObs string) uint64 {
	if paused {
		panic(types.ErrPaused)
	}
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}
	if rec.Config.MintPaused {
		panic(types.ErrMintPaused)
	}
	if collAmount == 0 || mintAusd == 0 || collAmount > maxInt64 || mintAusd > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	if mintAusd < rec.Config.MinDebtAusd {
		panic(types.ErrBelowMinDebt)
	}
	if !rec.Config.IsRateInBounds(annualRateBps) {
		panic(types.ErrRateOutOfBounds)
	}

	// Verify fresh oracle price & ensure oracle is not in Safe Mode.
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), rec.Config.OracleFeedID, packedObs, 0)
	oracle_adapter.AssertDebtExpansionAllowed(rec.Config.OracleFeedID)

	now := time.Now().Unix()
	accrueBranchInterest(cur, rec, now)

	nextVelUsed, nextVelTime, okVel := checkBranchMintVelocity(rec, mintAusd, now)
	if !okVel {
		panic(types.ErrMintVelocityExceeded)
	}

	totalVaultDebt, ok := fp.AddU64(mintAusd, rec.Config.LiqGasReserveAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	newBranchDebt, ok := fp.AddU64(rec.State.TotalPrincipalDebt, mintAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	if newBranchDebt > rec.Config.DebtCapAusd {
		panic(types.ErrDebtCapExceeded)
	}

	icr := math.ICRBps(collAmount, pd.Price, rec.Config.CollateralDecimals, totalVaultDebt)
	if icr < rec.Config.MCRBps {
		panic(types.ErrBelowMCR)
	}
	newBranchColl, ok := fp.AddU64(rec.State.TotalCollateral, collAmount)
	if !ok {
		panic(types.ErrOverflow)
	}
	if isBranchRecoveryMode(rec, pd.Price) && icr < rec.Config.CCRBps {
		panic(types.ErrBelowCCR)
	}
	// Include LiqGasReserveAusd in postTCR liability denominator (ECON-08).
	postBranchEffDebt, okED := fp.AddU64(newBranchDebt, rec.TotalGasReserveAusd+rec.Config.LiqGasReserveAusd)
	if !okED {
		panic(types.ErrOverflow)
	}
	postTCR := math.TCRBps(newBranchColl, pd.Price, rec.Config.CollateralDecimals, postBranchEffDebt)
	if postTCR < rec.Config.CCRBps && icr < rec.Config.CCRBps {
		panic(types.ErrBelowCCR)
	}

	nextVaultID++
	vid := nextVaultID
	v := &types.Vault{
		ID:                 vid,
		BranchID:           rec.Config.BranchID,
		Owner:              owner,
		Collateral:         collAmount,
		PrincipalDebt:      mintAusd,
		LiqGasReserveAusd:  rec.Config.LiqGasReserveAusd,
		AnnualRateBps:      annualRateBps,
		LastInterestTime:   now,
		LastRateChangeTime: now,
		RedistCollSnapshot: fp.U128String(rec.Redist.LColl),
		RedistDebtSnapshot: fp.U128String(rec.Redist.LDebt),
	}

	// State updates before minting
	vaults.Set(vaultKey(vid), v)
	ownerVaults.Set(ownerVaultKey(owner, vid), vid)
	rec.SortedVaultIndex.Set(rateKey(annualRateBps, vid), vid)
	rec.VaultCount++
	rec.State.TotalCollateral = newBranchColl
	rec.State.TotalPrincipalDebt = newBranchDebt
	rec.TotalGasReserveAusd, ok = fp.AddU64(rec.TotalGasReserveAusd, rec.Config.LiqGasReserveAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	rec.HourlyMintedUsed = nextVelUsed
	rec.LastMintVelocityTime = nextVelTime
	rec.TotalStake, ok = fp.AddU64(rec.TotalStake, mintAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	addWeightedRate(rec, mintAusd, annualRateBps)

	if rec.Config.LiqGasReserveAusd > 0 {
		totalGasReserveAusd, ok = fp.AddU64(totalGasReserveAusd, rec.Config.LiqGasReserveAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		ausd.Mint(cross(cur), selfAddr, mustInt64(rec.Config.LiqGasReserveAusd))
	}
	ausd.Mint(cross(cur), owner, mustInt64(mintAusd))

	chain.Emit(
		"VaultOpened",
		"vault_id", strconv.FormatUint(vid, 10),
		"branch_id", rec.Config.BranchID,
		"owner", owner.String(),
		"collateral", strconv.FormatUint(collAmount, 10),
		"mint_ausd", strconv.FormatUint(mintAusd, 10),
		"annual_rate_bps", strconv.FormatUint(annualRateBps, 10),
		"icr_bps", strconv.FormatUint(icr, 10),
	)
	return vid
}

// OpenVaultUgnot opens a native ugnot CDP vault using coins attached to a direct user TX.
func OpenVaultUgnot(cur realm, mintAusd, annualRateBps uint64, packedObs string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(types.ErrOriginSendNotAllowed)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic(types.ErrInvalidAmount)
	}
	rec := mustGetBranch(UgnotBranchID)
	if rec.Config.Kind != types.BranchNativeUgnot {
		panic(types.ErrInvalidConfig)
	}
	return openVaultInternal(cur, rec, cur.Previous().Address(), uint64(sent[0].Amount), mintAusd, annualRateBps, packedObs)
}

// OpenVaultGRC20 opens a bridged GRC-20 CDP vault after asserting por_v2 bridge health.
func OpenVaultGRC20(cur realm, branchID string, collAmount, mintAusd, annualRateBps uint64, packedObs string) uint64 {
	rec := mustGetBranch(branchID)
	if rec.Config.Kind != types.BranchBridgedGRC20 {
		panic(types.ErrInvalidConfig)
	}
	// CRITICAL: verify por_v2 bridge solvency + same-block GRC-20 TotalSupply FIRST before touching user tokens or minting (ECON-04).
	if rec.Config.PoRReserveID != "" {
		por_guard.AssertBridgeHealthyWithSupply(rec.Config.PoRReserveID, rec.Config.TokenRegistryKey)
	}
	if collAmount == 0 || collAmount > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	pullGRC20Collateral(cur, rec.Config.TokenRegistryKey, caller, collAmount)
	return openVaultInternal(cur, rec, caller, collAmount, mintAusd, annualRateBps, packedObs)
}

// AdjustVault modifies collateral, debt, and/or annual interest rate on a vault owned by caller.
// Pure debt repayment and collateral top-ups stay operational during Oracle Safe Mode and PoR pause.
func AdjustVault(
	cur realm,
	vaultID, addColl, withdrawColl, mintAusd, repayAusd, newRateBps uint64,
	isUgnot bool,
	packedObs string,
) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic(types.ErrUnauthorized)
	}
	rec := mustGetBranch(v.BranchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}
	if addColl > 0 && withdrawColl > 0 {
		panic(types.ErrInvalidAmount)
	}
	if mintAusd > 0 && repayAusd > 0 {
		panic(types.ErrInvalidAmount)
	}
	if isUgnot != (rec.Config.Kind == types.BranchNativeUgnot) {
		panic(types.ErrInvalidConfig)
	}
	// Reject pure no-op calls so AdjustVault cannot be abused as an empty state-touch (H-02).
	if addColl == 0 && withdrawColl == 0 && mintAusd == 0 && repayAusd == 0 && (newRateBps == 0 || newRateBps == v.AnnualRateBps) {
		panic(types.ErrInvalidAmount)
	}

	now := time.Now().Unix()
	inCooldownFee := newRateBps > 0 && newRateBps != v.AnnualRateBps && math.InRateCooldown(now, v.LastRateChangeTime, rec.Config.RateCooldownSec)
	expanding := mintAusd > 0 || withdrawColl > 0 || inCooldownFee
	var verifiedPrice uint64
	if expanding {
		if paused {
			panic(types.ErrPaused)
		}
		if rec.Config.MintPaused {
			panic(types.ErrMintPaused)
		}
		if rec.Config.PoRReserveID != "" {
			por_guard.AssertBridgeHealthyWithSupply(rec.Config.PoRReserveID, rec.Config.TokenRegistryKey)
		}
		pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), rec.Config.OracleFeedID, packedObs, 0)
		oracle_adapter.AssertDebtExpansionAllowed(rec.Config.OracleFeedID)
		verifiedPrice = pd.Price
	}

	// Verify 1h mint velocity cap before pulling tokens or mutating state (ECON-04).
	nextVelUsed, nextVelTime, okVel := checkBranchMintVelocity(rec, mintAusd, now)
	if !okVel {
		panic(types.ErrMintVelocityExceeded)
	}

	// Verify ugnot attachment early for direct user calls (no token movement; OriginSend is already attached).
	if isUgnot && addColl > 0 {
		if !cur.Previous().IsUserCall() {
			panic(types.ErrOriginSendNotAllowed)
		}
		sent := unsafe.OriginSend()
		if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != mustInt64(addColl) {
			panic(types.ErrInvalidAmount)
		}
	}

	settleVault(cur, rec, v, now)

	// Pre-validate post-adjustment collateral, debt, cap, and MCR/CCR BEFORE pulling tokens or mutating v (CEI).
	var ok bool
	postColl := v.Collateral
	if addColl > 0 {
		postColl, ok = fp.AddU64(postColl, addColl)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	if withdrawColl > 0 {
		postColl, ok = fp.SubU64(postColl, withdrawColl)
		if !ok {
			panic(types.ErrInsufficientBalance)
		}
	}
	var estRateFee uint64
	if newRateBps > 0 && newRateBps != v.AnnualRateBps {
		if !rec.Config.IsRateInBounds(newRateBps) {
			panic(types.ErrRateOutOfBounds)
		}
		estRateFee, ok = math.RateChangeFee(v.PrincipalDebt, v.AnnualRateBps, newRateBps, now, v.LastRateChangeTime, rec.Config.RateCooldownSec)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	postDebt, ok := fp.AddU64(v.PrincipalDebt, estRateFee)
	if !ok {
		panic(types.ErrOverflow)
	}
	if mintAusd > 0 {
		postDebt, ok = fp.AddU64(postDebt, mintAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	if mintAusd > 0 || estRateFee > 0 {
		estBranchDebt, okBD := fp.AddU64(rec.State.TotalPrincipalDebt, mintAusd)
		if !okBD {
			panic(types.ErrOverflow)
		}
		estBranchDebt, okBD = fp.AddU64(estBranchDebt, estRateFee)
		if !okBD || estBranchDebt > rec.Config.DebtCapAusd {
			panic(types.ErrDebtCapExceeded)
		}
	}
	if repayAusd > 0 {
		if repayAusd > postDebt {
			panic(types.ErrInvalidAmount)
		}
		postDebt -= repayAusd
		if postDebt < rec.Config.MinDebtAusd {
			panic(types.ErrBelowMinDebt)
		}
	}
	if expanding {
		postEffDebt, okED := fp.AddU64(postDebt, v.LiqGasReserveAusd)
		if !okED {
			panic(types.ErrOverflow)
		}
		icr := math.ICRBps(postColl, verifiedPrice, rec.Config.CollateralDecimals, postEffDebt)
		if icr < rec.Config.MCRBps {
			panic(types.ErrBelowMCR)
		}
		postBranchColl := rec.State.TotalCollateral
		if addColl > 0 {
			postBranchColl, ok = fp.AddU64(postBranchColl, addColl)
			if !ok {
				panic(types.ErrOverflow)
			}
		}
		if withdrawColl > 0 {
			postBranchColl = fp.SatSubU64(postBranchColl, withdrawColl)
		}
		postBranchDebt := rec.State.TotalPrincipalDebt
		if mintAusd > 0 {
			postBranchDebt, ok = fp.AddU64(postBranchDebt, mintAusd)
			if !ok {
				panic(types.ErrOverflow)
			}
		}
		if estRateFee > 0 {
			postBranchDebt, ok = fp.AddU64(postBranchDebt, estRateFee)
			if !ok {
				panic(types.ErrOverflow)
			}
		}
		if repayAusd > 0 {
			postBranchDebt = fp.SatSubU64(postBranchDebt, repayAusd)
		}
		postBranchEffDebt, okBED := fp.AddU64(postBranchDebt, rec.TotalGasReserveAusd)
		if !okBED {
			panic(types.ErrOverflow)
		}
		postTCR := math.TCRBps(postBranchColl, verifiedPrice, rec.Config.CollateralDecimals, postBranchEffDebt)
		if (isBranchRecoveryMode(rec, verifiedPrice) || postTCR < rec.Config.CCRBps) && icr < rec.Config.CCRBps {
			panic(types.ErrBelowCCR)
		}
	}

	// Pull GRC-20 collateral only after every pre-validation check passes (clean under revive too).
	if !isUgnot && addColl > 0 {
		pullGRC20Collateral(cur, rec.Config.TokenRegistryKey, caller, addColl)
	}
	if mintAusd > 0 {
		rec.HourlyMintedUsed = nextVelUsed
		rec.LastMintVelocityTime = nextVelTime
	}

	// Optional rate adjustment (charges 7-day cooldown fee if within RateCooldownSec).
	var rateFee uint64
	if newRateBps > 0 && newRateBps != v.AnnualRateBps {
		rateFee = changeVaultRate(cur, rec, v, newRateBps, now)
	}

	// Collateral changes.
	if addColl > 0 {
		v.Collateral, ok = fp.AddU64(v.Collateral, addColl)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.State.TotalCollateral, ok = fp.AddU64(rec.State.TotalCollateral, addColl)
		if !ok {
			panic(types.ErrOverflow)
		}
	}
	if withdrawColl > 0 {
		v.Collateral, ok = fp.SubU64(v.Collateral, withdrawColl)
		if !ok {
			panic(types.ErrInsufficientBalance)
		}
		rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, withdrawColl)
	}

	// Debt changes.
	if mintAusd > 0 {
		subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		v.PrincipalDebt, ok = fp.AddU64(v.PrincipalDebt, mintAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.TotalStake, ok = fp.AddU64(rec.TotalStake, mintAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		rec.State.TotalPrincipalDebt, ok = fp.AddU64(rec.State.TotalPrincipalDebt, mintAusd)
		if !ok {
			panic(types.ErrOverflow)
		}
		addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
	}
	if repayAusd > 0 {
		subWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		v.PrincipalDebt -= repayAusd
		rec.TotalStake = fp.SatSubU64(rec.TotalStake, repayAusd)
		rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, repayAusd)
		addWeightedRate(rec, v.PrincipalDebt, v.AnnualRateBps)
		ausd.BurnFrom(cross(cur), caller, mustInt64(repayAusd))
	}

	// Outbound transfers after all checks & state updates (CEI).
	if mintAusd > 0 {
		ausd.Mint(cross(cur), caller, mustInt64(mintAusd))
	}
	if withdrawColl > 0 {
		sendCollateral(cur, rec.Config, caller, withdrawColl)
	}

	chain.Emit(
		"VaultAdjusted",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"branch_id", rec.Config.BranchID,
		"collateral", strconv.FormatUint(v.Collateral, 10),
		"principal_debt", strconv.FormatUint(v.PrincipalDebt, 10),
		"annual_rate_bps", strconv.FormatUint(v.AnnualRateBps, 10),
		"rate_fee_ausd", strconv.FormatUint(rateFee, 10),
	)
}

// CloseVault repays the vault's net debt (PrincipalDebt, automatically retiring its
// LiqGasReserveAusd), returns 100% of its collateral, and deletes every AVL entry to
// reclaim storage deposit. Stays open during Oracle Safe Mode and PoR pause.
func CloseVault(cur realm, vaultID uint64, packedObs string) {
	_ = packedObs
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic(types.ErrUnauthorized)
	}
	rec := mustGetBranch(v.BranchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}

	now := time.Now().Unix()
	settleVault(cur, rec, v, now)

	debtToRepay := v.PrincipalDebt
	gasReserve := v.LiqGasReserveAusd
	collToReturn := v.Collateral

	// Remove all AVL nodes & update totals (saturating branch debt per #11).
	removeVaultRecords(rec, v)
	rec.State.TotalCollateral = fp.SatSubU64(rec.State.TotalCollateral, collToReturn)
	rec.State.TotalPrincipalDebt = fp.SatSubU64(rec.State.TotalPrincipalDebt, debtToRepay)
	if gasReserve > 0 {
		totalGasReserveAusd = fp.SatSubU64(totalGasReserveAusd, gasReserve)
		rec.TotalGasReserveAusd = fp.SatSubU64(rec.TotalGasReserveAusd, gasReserve)
	}

	// Burn borrower's principal debt & retire the engine-held gas reserve.
	if debtToRepay > 0 {
		ausd.BurnFrom(cross(cur), caller, mustInt64(debtToRepay))
	}
	if gasReserve > 0 {
		ausd.Burn(cross(cur), mustInt64(gasReserve))
	}
	sendCollateral(cur, rec.Config, caller, collToReturn)

	chain.Emit(
		"VaultClosed",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"branch_id", rec.Config.BranchID,
		"owner", caller.String(),
		"repaid_ausd", strconv.FormatUint(debtToRepay, 10),
		"returned_coll", strconv.FormatUint(collToReturn, 10),
	)
}

// SetRateDelegate configures a non-custodial Auto-Rate Delegate bounded to [minRateBps, maxRateBps].
func SetRateDelegate(cur realm, vaultID uint64, delegate address, minRateBps, maxRateBps uint64, enabled bool) {
	v := mustGetVault(vaultID)
	if cur.Previous().Address() != v.Owner {
		panic(types.ErrUnauthorized)
	}
	rec := mustGetBranch(v.BranchID)
	cfg := types.RateDelegateConfig{
		Delegate:   delegate,
		MinRateBps: minRateBps,
		MaxRateBps: maxRateBps,
		Enabled:    enabled,
	}
	if err := cfg.Validate(rec.Config); err != nil {
		panic(err)
	}
	v.Delegate = cfg
	chain.Emit(
		"RateDelegateSet",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"delegate", delegate.String(),
		"min_rate_bps", strconv.FormatUint(minRateBps, 10),
		"max_rate_bps", strconv.FormatUint(maxRateBps, 10),
		"enabled", strconv.FormatBool(enabled),
	)
}

// UpdateDelegatedRate lets an authorized delegate adjust ONLY the vault's annual rate
// inside its approved [minRateBps, maxRateBps] band once the 7-day cooldown has elapsed.
// Delegates can never incur cooldown fees, move collateral, or expand debt.
func UpdateDelegatedRate(cur realm, vaultID, newRateBps uint64) {
	if paused {
		panic(types.ErrPaused)
	}
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if !v.Delegate.Enabled || caller != v.Delegate.Delegate {
		panic(types.ErrNotDelegate)
	}
	if !v.Delegate.CanSetRate(caller, newRateBps) {
		panic(types.ErrRateOutOfBounds)
	}
	rec := mustGetBranch(v.BranchID)
	if rec.Config.Shutdown {
		panic(types.ErrBranchShutdown)
	}

	now := time.Now().Unix()
	if math.InRateCooldown(now, v.LastRateChangeTime, rec.Config.RateCooldownSec) {
		panic(types.ErrMaxFeeExceeded)
	}
	settleVault(cur, rec, v, now)
	rateFee := changeVaultRate(cur, rec, v, newRateBps, now)
	chain.Emit(
		"DelegatedRateUpdated",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"delegate", caller.String(),
		"new_rate_bps", strconv.FormatUint(newRateBps, 10),
		"rate_fee_ausd", strconv.FormatUint(rateFee, 10),
	)
}
