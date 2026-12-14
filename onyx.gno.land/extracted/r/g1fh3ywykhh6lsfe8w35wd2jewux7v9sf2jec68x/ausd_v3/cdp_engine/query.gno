package cdp_engine

import (
	"chain/banker"
	"chain/runtime"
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
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/stability_pool"
	"gno.land/r/nt/grc20reg/v0"
)

// ---------------------------------------------------------------- getters

func Admin() address                  { return admin }
func PendingAdmin() address           { return pendingAdmin }
func Guardian() address               { return guardian }
func ProtocolReserveAddress() address { return protocolReserveAddr }
func EcosystemAddress() address       { return ecosystemAddr }
func Paused() bool                    { return paused }
func TotalGasReserveAusd() uint64     { return totalGasReserveAusd }
func ProtocolReserveAusd() uint64     { return protocolReserveAusd }
func NextVaultID() uint64             { return nextVaultID }
func HasBranch(id string) bool        { return branches.Has(id) }

func GetBranchConfig(branchID string) types.BranchConfig {
	return mustGetBranch(branchID).Config
}

func GetBranchState(branchID string) types.BranchState {
	return mustGetBranch(branchID).State
}

func GetBranchVaultCount(branchID string) int {
	return mustGetBranch(branchID).VaultCount
}

func GetVault(vaultID uint64) types.Vault {
	return *mustGetVault(vaultID)
}

func HasVault(vaultID uint64) bool {
	return vaults.Has(vaultKey(vaultID))
}

// ---------------------------------------------------------------- JSON helpers

func writeBranchJSON(b *strings.Builder, rec *BranchRecord, priceUsd8 uint64, now int64) {
	effDebt := branchEffectiveDebt(rec)
	tcr := math.TCRBps(rec.State.TotalCollateral, priceUsd8, rec.Config.CollateralDecimals, effDebt)
	recovery := effDebt > 0 && tcr < rec.Config.CCRBps
	decayedE18 := math.DecayBaseRate(rec.State.RedeemBaseRateE18, now-rec.State.LastRedeemTime, rec.Config.RedeemBaseHalfLifeSec)
	decayedBase := math.BaseRateE18ToBpsCeil(decayedE18)

	b.WriteString(`{"branch_id":"`)
	b.WriteString(types_v2.EscapeJSON(rec.Config.BranchID))
	b.WriteString(`","kind":"`)
	b.WriteString(types_v2.EscapeJSON(string(rec.Config.Kind)))
	b.WriteString(`","symbol":"`)
	b.WriteString(types_v2.EscapeJSON(rec.Config.Symbol))
	b.WriteString(`","collateral_decimals":`)
	b.WriteString(strconv.Itoa(int(rec.Config.CollateralDecimals)))
	b.WriteString(`,"oracle_feed_id":"`)
	b.WriteString(types_v2.EscapeJSON(rec.Config.OracleFeedID))
	b.WriteString(`","por_reserve_id":"`)
	b.WriteString(types_v2.EscapeJSON(rec.Config.PoRReserveID))
	b.WriteString(`","mcr_bps":`)
	b.WriteString(strconv.FormatUint(rec.Config.MCRBps, 10))
	b.WriteString(`,"ccr_bps":`)
	b.WriteString(strconv.FormatUint(rec.Config.CCRBps, 10))
	b.WriteString(`,"scr_bps":`)
	b.WriteString(strconv.FormatUint(rec.Config.SCRBps, 10))
	b.WriteString(`,"min_rate_bps":`)
	b.WriteString(strconv.FormatUint(rec.Config.MinRateBps, 10))
	b.WriteString(`,"max_rate_bps":`)
	b.WriteString(strconv.FormatUint(rec.Config.MaxRateBps, 10))
	b.WriteString(`,"rate_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(rec.Config.RateCooldownSec, 10))
	b.WriteString(`,"total_collateral":`)
	b.WriteString(strconv.FormatUint(rec.State.TotalCollateral, 10))
	b.WriteString(`,"total_debt_ausd":`)
	b.WriteString(strconv.FormatUint(rec.State.TotalPrincipalDebt, 10))
	b.WriteString(`,"debt_cap_ausd":`)
	b.WriteString(strconv.FormatUint(rec.Config.DebtCapAusd, 10))
	b.WriteString(`,"price_usd8":`)
	b.WriteString(strconv.FormatUint(priceUsd8, 10))
	b.WriteString(`,"tcr_bps":`)
	b.WriteString(strconv.FormatUint(tcr, 10))
	b.WriteString(`,"vault_count":`)
	b.WriteString(strconv.Itoa(rec.VaultCount))
	b.WriteString(`,"avg_rate_bps":`)
	b.WriteString(strconv.FormatUint(branchAvgRateBps(rec), 10))
	b.WriteString(`,"redeem_base_rate_bps":`)
	b.WriteString(strconv.FormatUint(decayedBase, 10))
	b.WriteString(`,"recovery_mode":`)
	b.WriteString(strconv.FormatBool(recovery))
	b.WriteString(`,"mint_paused":`)
	b.WriteString(strconv.FormatBool(rec.Config.MintPaused))
	b.WriteString(`,"shutdown":`)
	b.WriteString(strconv.FormatBool(rec.Config.Shutdown))
	b.WriteByte('}')
}

func writeVaultJSON(b *strings.Builder, rec *BranchRecord, v *types.Vault, priceUsd8 uint64, now int64) {
	snapC := fp.MustParseU128(v.RedistCollSnapshot)
	snapD := fp.MustParseU128(v.RedistDebtSnapshot)
	pColl, pDebt, _ := math.PendingRedist(v.PrincipalDebt, rec.Redist, snapC, snapD)
	effColl, _ := fp.AddU64(v.Collateral, pColl)
	effPrincipal, _ := math.VaultTotalDebt(v.PrincipalDebt, pDebt, v.AnnualRateBps, v.LastInterestTime, now)
	effTotal, _ := fp.AddU64(effPrincipal, v.LiqGasReserveAusd)
	icr := math.ICRBps(effColl, priceUsd8, rec.Config.CollateralDecimals, effTotal)

	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(v.ID, 10))
	b.WriteString(`,"branch_id":"`)
	b.WriteString(types_v2.EscapeJSON(v.BranchID))
	b.WriteString(`","owner":"`)
	b.WriteString(types_v2.EscapeJSON(v.Owner.String()))
	b.WriteString(`","collateral":`)
	b.WriteString(strconv.FormatUint(effColl, 10))
	b.WriteString(`,"principal_debt":`)
	b.WriteString(strconv.FormatUint(v.PrincipalDebt, 10))
	b.WriteString(`,"total_debt_ausd":`)
	b.WriteString(strconv.FormatUint(effTotal, 10))
	b.WriteString(`,"liq_gas_reserve_ausd":`)
	b.WriteString(strconv.FormatUint(v.LiqGasReserveAusd, 10))
	b.WriteString(`,"annual_rate_bps":`)
	b.WriteString(strconv.FormatUint(v.AnnualRateBps, 10))
	b.WriteString(`,"last_interest_time":`)
	b.WriteString(strconv.FormatInt(v.LastInterestTime, 10))
	b.WriteString(`,"last_rate_change_time":`)
	b.WriteString(strconv.FormatInt(v.LastRateChangeTime, 10))
	b.WriteString(`,"icr_bps":`)
	b.WriteString(strconv.FormatUint(icr, 10))
	b.WriteString(`,"delegate":{"delegate":"`)
	b.WriteString(types_v2.EscapeJSON(v.Delegate.Delegate.String()))
	b.WriteString(`","min_rate_bps":`)
	b.WriteString(strconv.FormatUint(v.Delegate.MinRateBps, 10))
	b.WriteString(`,"max_rate_bps":`)
	b.WriteString(strconv.FormatUint(v.Delegate.MaxRateBps, 10))
	b.WriteString(`,"enabled":`)
	b.WriteString(strconv.FormatBool(v.Delegate.Enabled))
	b.WriteString(`}}`)
}

func latestFeedPrice(rec *BranchRecord) uint64 {
	if rec.Config.Shutdown && rec.State.ShutdownPriceUsd8 > 0 {
		return rec.State.ShutdownPriceUsd8
	}
	if pd, ok := oracle_adapter.LastGoodPrice(rec.Config.OracleFeedID); ok {
		return pd.Price
	}
	return 0
}

// ---------------------------------------------------------------- SDK & indexer JSON exports

// ExportBranchesJSON returns all branches in @ausd/sdk BranchOverview format.
func ExportBranchesJSON() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"branches":[`)
	i := 0
	branches.Iterate("", "", func(_ string, v any) bool {
		if i > 0 {
			b.WriteByte(',')
		}
		rec := v.(*BranchRecord)
		writeBranchJSON(&b, rec, latestFeedPrice(rec), now)
		i++
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// ExportEngineJSON is an alias for ExportBranchesJSON.
func ExportEngineJSON() string { return ExportBranchesJSON() }

// ExportBranchJSON returns one branch overview.
func ExportBranchJSON(branchID string) string {
	rec := mustGetBranch(branchID)
	var b strings.Builder
	writeBranchJSON(&b, rec, latestFeedPrice(rec), time.Now().Unix())
	return b.String()
}

// ExportVaultJSON returns one vault's live view (with accrued interest & pending redist).
func ExportVaultJSON(vaultID uint64) string {
	v := mustGetVault(vaultID)
	rec := mustGetBranch(v.BranchID)
	var b strings.Builder
	writeVaultJSON(&b, rec, v, latestFeedPrice(rec), time.Now().Unix())
	return b.String()
}

// GetVaultJSON is an alias for ExportVaultJSON.
func GetVaultJSON(vaultID uint64) string { return ExportVaultJSON(vaultID) }

// ExportVaultsJSON returns paginated open vaults for branchID (or all branches if branchID == ""),
// matching offchain/pkg/keeper pagination.
func ExportVaultsJSON(branchID string, offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 200 {
		limit = 200
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"vaults":[`)
	emitted := 0
	seen := 0
	emitVault := func(rec *BranchRecord, v *types.Vault) bool {
		if seen < offset {
			seen++
			return false
		}
		if emitted >= limit {
			return true
		}
		if emitted > 0 {
			b.WriteByte(',')
		}
		writeVaultJSON(&b, rec, v, latestFeedPrice(rec), now)
		emitted++
		seen++
		return emitted >= limit
	}
	if branchID != "" {
		rec := mustGetBranch(branchID)
		rec.SortedVaultIndex.Iterate("", "", func(_ string, val any) bool {
			raw := vaults.Get(vaultKey(val.(uint64)))
			if raw == nil {
				return false
			}
			return emitVault(rec, raw.(*types.Vault))
		})
	} else {
		vaults.Iterate("", "", func(_ string, val any) bool {
			v := val.(*types.Vault)
			rec := mustGetBranch(v.BranchID)
			return emitVault(rec, v)
		})
	}
	b.WriteString(`]}`)
	return b.String()
}

// ExportVaultsByOwnerJSON returns all open vaults owned by owner.
func ExportVaultsByOwnerJSON(owner address) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"vaults":[`)
	prefix := owner.String() + ":"
	i := 0
	ownerVaults.Iterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		vid := val.(uint64)
		raw := vaults.Get(vaultKey(vid))
		if raw == nil {
			return false
		}
		v := raw.(*types.Vault)
		rec := mustGetBranch(v.BranchID)
		if i > 0 {
			b.WriteByte(',')
		}
		writeVaultJSON(&b, rec, v, latestFeedPrice(rec), now)
		i++
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// ExportRateCurveJSON aggregates a branch's ascending redemption queue into bandBps-wide buckets.
func ExportRateCurveJSON(branchID string, bandBps uint64) string {
	rec := mustGetBranch(branchID)
	if bandBps == 0 {
		bandBps = 50
	}
	type bandAgg struct {
		debt  uint64
		count int
	}
	buckets := avl.NewTree() // pad6(bucketRate) -> *bandAgg
	rec.SortedVaultIndex.Iterate("", "", func(_ string, val any) bool {
		raw := vaults.Get(vaultKey(val.(uint64)))
		if raw == nil {
			return false
		}
		v := raw.(*types.Vault)
		bucket := (v.AnnualRateBps / bandBps) * bandBps
		k := pad6(bucket)
		if cur := buckets.Get(k); cur != nil {
			agg := cur.(*bandAgg)
			agg.debt, _ = fp.AddU64(agg.debt, v.PrincipalDebt)
			agg.count++
		} else {
			buckets.Set(k, &bandAgg{debt: v.PrincipalDebt, count: 1})
		}
		return false
	})
	var b strings.Builder
	b.WriteString(`{"branch_id":"`)
	b.WriteString(types_v2.EscapeJSON(branchID))
	b.WriteString(`","band_bps":`)
	b.WriteString(strconv.FormatUint(bandBps, 10))
	b.WriteString(`,"bands":[`)
	i := 0
	buckets.Iterate("", "", func(k string, val any) bool {
		rate, _ := strconv.ParseUint(k, 10, 64)
		agg := val.(*bandAgg)
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"rate_bps":`)
		b.WriteString(strconv.FormatUint(rate, 10))
		b.WriteString(`,"debt_ausd":`)
		b.WriteString(strconv.FormatUint(agg.debt, 10))
		b.WriteString(`,"vault_count":`)
		b.WriteString(strconv.Itoa(agg.count))
		b.WriteByte('}')
		i++
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// GetRateCurveJSON is an alias for ExportRateCurveJSON.
func GetRateCurveJSON(branchID string, bandBps uint64) string {
	return ExportRateCurveJSON(branchID, bandBps)
}

// ExportSolvencyStatelessJSON evaluates protocol solvency using optional stateless packed
// oracle bundles ("feedID|packedObs\nfeedID2|packedObs2" or "feedID=packedObs||...", or ""
// to use LastGoodPrice), matching offchain/pkg/solvency and offchain/pkg/store.SolvencySnapshot.
func ExportSolvencyStatelessJSON(packedFeeds string) string {
	overridePrices := make(map[string]uint64)
	if trimmed := strings.TrimSpace(packedFeeds); trimmed != "" {
		sep := "\n"
		if !strings.Contains(trimmed, "\n") && strings.Contains(trimmed, "||") {
			sep = "||"
		}
		entries := strings.Split(trimmed, sep)
		for _, entry := range entries {
			entry = strings.TrimSpace(entry)
			if entry == "" {
				continue
			}
			idx := strings.Index(entry, "|")
			if idx <= 0 {
				idx = strings.Index(entry, "=")
			}
			if idx <= 0 {
				continue
			}
			feedID := strings.TrimSpace(entry[:idx])
			packed := strings.TrimSpace(entry[idx+1:])
			if feedID == "" || packed == "" {
				continue
			}
			pd := oracle_adapter.VerifyStateless(feedID, packed, 0)
			overridePrices[feedID] = pd.Price
		}
	}

	now := time.Now().Unix()
	var totalCDPDebt, totalCollUsd8, totalBadDebt uint64
	var branchJSON strings.Builder
	branchJSON.WriteByte('[')
	i := 0
	branches.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*BranchRecord)
		price := latestFeedPrice(rec)
		if ov, ok := overridePrices[rec.Config.OracleFeedID]; ok {
			price = ov
		}
		collVal, _ := math.CollValueUsd8U64(rec.State.TotalCollateral, price, rec.Config.CollateralDecimals)
		tcr := math.TCRBps(rec.State.TotalCollateral, price, rec.Config.CollateralDecimals, branchEffectiveDebt(rec))
		var scrHeadroom int64
		if tcr == math.MaxICR {
			scrHeadroom = int64(fp.BpsScale)
		} else if tcr >= rec.Config.SCRBps {
			diff := tcr - rec.Config.SCRBps
			if diff > maxInt64 {
				diff = maxInt64
			}
			scrHeadroom = int64(diff)
		} else {
			scrHeadroom = -int64(rec.Config.SCRBps - tcr)
		}

		totalCDPDebt, _ = fp.AddU64(totalCDPDebt, rec.State.TotalPrincipalDebt)
		totalCollUsd8, _ = fp.AddU64(totalCollUsd8, collVal)
		totalBadDebt, _ = fp.AddU64(totalBadDebt, rec.BadDebtAusd)

		if i > 0 {
			branchJSON.WriteByte(',')
		}
		branchJSON.WriteString(`{"branch_id":"`)
		branchJSON.WriteString(types_v2.EscapeJSON(rec.Config.BranchID))
		branchJSON.WriteString(`","total_collateral":`)
		branchJSON.WriteString(strconv.FormatUint(rec.State.TotalCollateral, 10))
		branchJSON.WriteString(`,"collateral_value_usd8":`)
		branchJSON.WriteString(strconv.FormatUint(collVal, 10))
		branchJSON.WriteString(`,"total_debt_ausd":`)
		branchJSON.WriteString(strconv.FormatUint(rec.State.TotalPrincipalDebt, 10))
		branchJSON.WriteString(`,"tcr_bps":`)
		branchJSON.WriteString(strconv.FormatUint(tcr, 10))
		branchJSON.WriteString(`,"mcr_bps":`)
		branchJSON.WriteString(strconv.FormatUint(rec.Config.MCRBps, 10))
		branchJSON.WriteString(`,"ccr_bps":`)
		branchJSON.WriteString(strconv.FormatUint(rec.Config.CCRBps, 10))
		branchJSON.WriteString(`,"scr_bps":`)
		branchJSON.WriteString(strconv.FormatUint(rec.Config.SCRBps, 10))
		branchJSON.WriteString(`,"scr_headroom_bps":`)
		branchJSON.WriteString(strconv.FormatInt(scrHeadroom, 10))
		branchJSON.WriteString(`,"shutdown":`)
		branchJSON.WriteString(strconv.FormatBool(rec.Config.Shutdown))
		branchJSON.WriteByte('}')
		i++
		return false
	})
	branchJSON.WriteByte(']')

	globalCR := math.CRFromValueBps(fp.U128From64(totalCollUsd8), totalCDPDebt)
	engErr := CheckInvariants()
	spErr := stability_pool.CheckInvariants()

	var b strings.Builder
	b.WriteString(`{"chain_id":"`)
	b.WriteString(types_v2.EscapeJSON(runtime.ChainID()))
	b.WriteString(`","block_height":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"block_time":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"timestamp":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"ausd_total_supply":`)
	b.WriteString(strconv.FormatInt(ausd.TotalSupply(), 10))
	b.WriteString(`,"total_cdp_debt_ausd":`)
	b.WriteString(strconv.FormatUint(totalCDPDebt, 10))
	b.WriteString(`,"total_sp_deposits_ausd":`)
	b.WriteString(strconv.FormatUint(stability_pool.TotalDepositsAll(), 10))
	b.WriteString(`,"total_sp_unclaimed_yield_ausd":`)
	b.WriteString(strconv.FormatUint(stability_pool.TotalUnclaimedYield(), 10))
	b.WriteString(`,"protocol_reserve_ausd":`)
	b.WriteString(strconv.FormatUint(protocolReserveAusd, 10))
	b.WriteString(`,"bad_debt_ausd":`)
	b.WriteString(strconv.FormatUint(totalBadDebt, 10))
	b.WriteString(`,"total_collateral_usd8":`)
	b.WriteString(strconv.FormatUint(totalCollUsd8, 10))
	b.WriteString(`,"global_cr_bps":`)
	b.WriteString(strconv.FormatUint(globalCR, 10))
	b.WriteString(`,"branches":`)
	b.WriteString(branchJSON.String())
	b.WriteString(`,"invariants":{"cdp_engine_ok":`)
	b.WriteString(strconv.FormatBool(engErr == nil))
	b.WriteString(`,"stability_pool_ok":`)
	b.WriteString(strconv.FormatBool(spErr == nil))
	b.WriteString(`,"all_ok":`)
	b.WriteString(strconv.FormatBool(engErr == nil && spErr == nil))
	b.WriteString(`},"healthy":`)
	b.WriteString(strconv.FormatBool(engErr == nil && spErr == nil && totalBadDebt == 0))
	b.WriteByte('}')
	return b.String()
}

// ---------------------------------------------------------------- invariants & render

// CheckInvariants verifies AVL index integrity, stake/rate sums, physical ugnot & GRC-20
// collateral solvency, engine-held aUSD gas/protocol reserves, and Stability Pool invariants.
func CheckInvariants() error {
	var ugnotNeeded uint64
	grc20Needed := make(map[string]uint64)
	var sumGasReserves uint64
	totalIndexedVaults := 0

	var invErr error
	branches.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*BranchRecord)
		if err := rec.State.Validate(); err != nil {
			invErr = types.ErrInvariantViolation
			return true
		}
		if rec.VaultCount != rec.SortedVaultIndex.Size() {
			invErr = types.ErrInvariantViolation
			return true
		}

		var sumColl, sumStake, branchSumGas uint64
		sumWeighted := fp.U128Zero()
		idxCount := 0
		rec.SortedVaultIndex.Iterate("", "", func(k string, val any) bool {
			vid := val.(uint64)
			raw := vaults.Get(vaultKey(vid))
			if raw == nil {
				invErr = types.ErrInvariantViolation
				return true
			}
			vt := raw.(*types.Vault)
			if vt.BranchID != rec.Config.BranchID || k != rateKey(vt.AnnualRateBps, vt.ID) {
				invErr = types.ErrInvariantViolation
				return true
			}
			if !ownerVaults.Has(ownerVaultKey(vt.Owner, vt.ID)) {
				invErr = types.ErrInvariantViolation
				return true
			}
			var ok bool
			sumColl, ok = fp.AddU64(sumColl, vt.Collateral)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
			sumStake, ok = fp.AddU64(sumStake, vt.PrincipalDebt)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
			sumWeighted, ok = fp.AddU128(sumWeighted, math.WeightedDebtRate(vt.PrincipalDebt, vt.AnnualRateBps))
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
			branchSumGas, ok = fp.AddU64(branchSumGas, vt.LiqGasReserveAusd)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
			sumGasReserves, ok = fp.AddU64(sumGasReserves, vt.LiqGasReserveAusd)
			if !ok {
				invErr = types.ErrInvariantViolation
				return true
			}
			idxCount++
			return false
		})
		if invErr != nil {
			return true
		}
		if idxCount != rec.VaultCount || sumStake != rec.TotalStake || sumWeighted.Cmp(rec.WeightedDebtRateSum) != 0 || branchSumGas != rec.TotalGasReserveAusd {
			invErr = types.ErrInvariantViolation
			return true
		}
		if rec.VaultCount == 0 && !rec.Config.Shutdown && rec.StreamedInterestCredit != 0 {
			invErr = types.ErrInvariantViolation
			return true
		}
		if !rec.Config.Shutdown && sumColl > rec.State.TotalCollateral {
			invErr = types.ErrInvariantViolation
			return true
		}
		if rec.Config.Shutdown && rec.State.ShutdownRedeemableColl > rec.State.TotalCollateral {
			invErr = types.ErrInvariantViolation
			return true
		}
		totalIndexedVaults += idxCount

		var ok bool
		switch rec.Config.Kind {
		case types.BranchNativeUgnot:
			ugnotNeeded, ok = fp.AddU64(ugnotNeeded, rec.State.TotalCollateral)
		case types.BranchBridgedGRC20:
			grc20Needed[rec.Config.TokenRegistryKey], ok = fp.AddU64(grc20Needed[rec.Config.TokenRegistryKey], rec.State.TotalCollateral)
		default:
			ok = true
		}
		if !ok {
			invErr = types.ErrInvariantViolation
			return true
		}
		return false
	})
	if invErr != nil {
		return invErr
	}
	if vaults.Size() != totalIndexedVaults || ownerVaults.Size() != totalIndexedVaults {
		return types.ErrInvariantViolation
	}
	if sumGasReserves != totalGasReserveAusd {
		return types.ErrInvariantViolation
	}

	// Physical aUSD reserve coverage (gas reserves + protocol bad-debt reserve).
	ausdNeeded, ok := fp.AddU64(totalGasReserveAusd, protocolReserveAusd)
	if !ok {
		return types.ErrInvariantViolation
	}
	ausdBal := ausd.BalanceOf(selfAddr)
	if ausdBal < 0 || uint64(ausdBal) < ausdNeeded {
		return types.ErrInvariantViolation
	}

	// Physical ugnot collateral solvency.
	ro := banker.NewReadonlyBanker()
	ugnotBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugnotBal < 0 || uint64(ugnotBal) < ugnotNeeded {
		return types.ErrInvariantViolation
	}

	// Physical GRC-20 collateral solvency.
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

	return stability_pool.CheckInvariants()
}

// Render presents a GnoWeb overview of the aUSD CDP Engine and live branch solvency.
func Render(path string) string {
	_ = path
	var b strings.Builder
	b.WriteString("# aUSD CDP Engine\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- **Open Vaults:** " + strconv.Itoa(vaults.Size()) + "\n")
	b.WriteString("- **aUSD Total Supply:** " + types_v2.FormatFixed(uint64(ausd.TotalSupply()), 6) + " aUSD\n")
	b.WriteString("- **Protocol Reserve:** " + types_v2.FormatFixed(protocolReserveAusd, 6) + " aUSD\n")
	b.WriteString("- **Liquidation Gas Reserves:** " + types_v2.FormatFixed(totalGasReserveAusd, 6) + " aUSD\n")
	invStatus := "PASS"
	if err := CheckInvariants(); err != nil {
		invStatus = "FAIL (" + err.Error() + ")"
	}
	b.WriteString("- **Invariants:** " + invStatus + "\n\n")

	b.WriteString("| Branch | Kind | Vaults | Collateral | Debt (aUSD) | TCR | MCR | Avg Rate | Status |\n")
	b.WriteString("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |\n")
	if branches.Size() == 0 {
		b.WriteString("| _none_ | - | - | - | - | - | - | - | - |\n")
		return b.String()
	}
	branches.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*BranchRecord)
		price := latestFeedPrice(rec)
		effDebt := branchEffectiveDebt(rec)
		tcr := math.TCRBps(rec.State.TotalCollateral, price, rec.Config.CollateralDecimals, effDebt)
		tcrStr := "∞"
		if tcr != math.MaxICR {
			tcrStr = types_v2.FormatFixed(tcr, 2) + "%"
		}
		status := "ACTIVE"
		if rec.Config.Shutdown {
			status = "SHUTDOWN"
		} else if rec.Config.MintPaused {
			status = "MINT_PAUSED"
		} else if effDebt > 0 && tcr < rec.Config.CCRBps {
			status = "RECOVERY"
		}
		b.WriteString("| " + rec.Config.BranchID + " | " + string(rec.Config.Kind) + " | " +
			strconv.Itoa(rec.VaultCount) + " | " +
			types_v2.FormatFixed(rec.State.TotalCollateral, rec.Config.CollateralDecimals) + " " + rec.Config.Symbol + " | " +
			types_v2.FormatFixed(rec.State.TotalPrincipalDebt, 6) + " | " +
			tcrStr + " | " +
			types_v2.FormatFixed(rec.Config.MCRBps, 2) + "% | " +
			types_v2.FormatFixed(branchAvgRateBps(rec), 2) + "% | " +
			status + " |\n")
		return false
	})
	return b.String()
}
