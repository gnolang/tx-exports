package engine

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
)

func pnlShareSkewCapExceeded(cfg types.MarketConfig, longOI, shortOI uint64, isBuy bool, sizeDeltaUSD uint64) bool {
	if cfg.PnLShareMaxSkewBps == 0 || cfg.SkewScaleUSD == 0 || sizeDeltaUSD == 0 {
		return false
	}
	skewBefore, ok := types_v2.I128FromUint64(longOI).Sub(types_v2.I128FromUint64(shortOI))
	if !ok {
		return true
	}
	deltaSigned := types_v2.I128FromUint64(sizeDeltaUSD)
	if !isBuy {
		deltaSigned = deltaSigned.Negate()
	}
	skewAfter, ok := skewBefore.Add(deltaSigned)
	if !ok {
		return true
	}
	// Always permit counter-skew opens that reduce or maintain net market skew.
	if skewAfter.Mag.Cmp(skewBefore.Mag) <= 0 {
		return false
	}
	lhs, ok := fp.MulDivU128x64Ceil(skewAfter.Mag, fp.BpsScale, 1)
	if !ok {
		return true
	}
	rhs := types_v2.Mul64(cfg.SkewScaleUSD, cfg.PnLShareMaxSkewBps)
	return lhs.Cmp(rhs) > 0
}

func computeBatchDiscountedFee(
	notionalUSD uint64,
	eligibleEntryUSD uint64,
	sideTotalUSD uint64,
	matchedUSD uint64,
	takerFeeBps uint64,
	cowFeeDiscountBps uint64,
) (feeUSD, cowMatchedUSD uint64, ok bool) {
	if notionalUSD == 0 || takerFeeBps == 0 {
		return 0, 0, true
	}
	baseFeeUSD, fOk := fp.MulDiv64Ceil(notionalUSD, takerFeeBps, fp.BpsScale)
	if !fOk {
		return 0, 0, false
	}
	if eligibleEntryUSD == 0 || matchedUSD == 0 || sideTotalUSD == 0 || cowFeeDiscountBps == 0 {
		return baseFeeUSD, 0, true
	}
	m := matchedUSD
	if m > sideTotalUSD {
		m = sideTotalUSD
	}
	disc := cowFeeDiscountBps
	if disc > fp.BpsScale {
		disc = fp.BpsScale
	}
	proRataEntryUSD, pOk := fp.MulDiv64Floor(eligibleEntryUSD, m, sideTotalUSD)
	if !pOk {
		return 0, 0, false
	}
	matchedPortion, mOk := fp.MulDiv64Floor(notionalUSD, m, sideTotalUSD)
	if !mOk {
		return 0, 0, false
	}
	if matchedPortion > proRataEntryUSD {
		matchedPortion = proRataEntryUSD
	}
	unmatchedPortion := notionalUSD - matchedPortion
	discountDelta, dOk := fp.MulDiv64Floor(takerFeeBps, disc, fp.BpsScale)
	if !dOk {
		return 0, 0, false
	}
	matchedRate := takerFeeBps - discountDelta
	tMatched := types_v2.Mul64(matchedPortion, matchedRate)
	tUnmatched := types_v2.Mul64(unmatchedPortion, takerFeeBps)
	sumTerm, ov := tMatched.Add(tUnmatched)
	if ov {
		return 0, 0, false
	}
	feeU128, cOk := fp.MulDivU128x64Ceil(sumTerm, 1, fp.BpsScale)
	if !cOk || feeU128.Hi != 0 {
		return 0, 0, false
	}
	return feeU128.Lo, matchedPortion, true
}

func rawBatchMatchedPortion(entrySizeUSD uint64, ov batchExecOverride) uint64 {
	if !ov.active || entrySizeUSD == 0 || ov.matchedUSD == 0 || ov.sideTotalUSD == 0 {
		return 0
	}
	m := ov.matchedUSD
	if m > ov.sideTotalUSD {
		m = ov.sideTotalUSD
	}
	p, ok := fp.MulDiv64Floor(entrySizeUSD, m, ov.sideTotalUSD)
	if !ok {
		return entrySizeUSD
	}
	return p
}

func computeOpenFee(
	rec *marketRecord,
	feeMode string,
	sizeDeltaUSD uint64,
	ov batchExecOverride,
) (feeUSD, baseFeeUSD, cowMatchedUSD uint64, ok bool) {
	if types.EffectiveFeeMode(feeMode) == types.FeeModePnLShare {
		return 0, 0, 0, true
	}
	baseFeeUSD, ok = fp.MulDiv64Ceil(sizeDeltaUSD, rec.cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		return 0, 0, 0, false
	}
	if ov.active {
		eligibleEntry := sizeDeltaUSD
		sideTotal := ov.sideTotalUSD
		matched := ov.matchedUSD
		if ov.feeCapActive {
			if eligibleEntry > ov.feeOrderCapUSD {
				eligibleEntry = ov.feeOrderCapUSD
			}
			sideTotal = ov.feeSideTotalUSD
			matched = ov.feeMatchedUSD
		}
		feeUSD, cowMatchedUSD, ok = computeBatchDiscountedFee(
			sizeDeltaUSD,
			eligibleEntry,
			sideTotal,
			matched,
			rec.cfg.TakerFeeBps,
			ov.cowFeeDiscountBps,
		)
		return feeUSD, baseFeeUSD, cowMatchedUSD, ok
	}
	return baseFeeUSD, baseFeeUSD, 0, true
}

func computeCloseFee(
	rec *marketRecord,
	pos *types.Position,
	closeNotionalUSD uint64,
	closeEntryUSD uint64,
	preFeePnL types_v2.I128,
	now int64,
	ov batchExecOverride,
) (feeUSD, baseFeeUSD, cowMatchedUSD uint64, ok bool) {
	if types.EffectiveFeeMode(pos.FeeMode) == types.FeeModePnLShare {
		var heldSec int64
		if now > pos.OpenedAtTime {
			heldSec = now - pos.OpenedAtTime
		}
		shareBps := pos.PnLShareBps
		if shareBps == 0 {
			shareBps = rec.cfg.PnLShareBps
		}
		shareFee, sOk := math.ComputePnLShareCloseFee(
			closeNotionalUSD,
			preFeePnL,
			heldSec,
			rec.cfg.TakerFeeBps,
			shareBps,
			rec.cfg.PnLShareMinHoldSec,
		)
		return shareFee, shareFee, 0, sOk
	}
	baseFeeUSD, ok = fp.MulDiv64Ceil(closeNotionalUSD, rec.cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		return 0, 0, 0, false
	}
	if ov.active {
		eligibleEntry := closeEntryUSD
		sideTotal := ov.sideTotalUSD
		matched := ov.matchedUSD
		if ov.feeCapActive {
			if eligibleEntry > ov.feeOrderCapUSD {
				eligibleEntry = ov.feeOrderCapUSD
			}
			sideTotal = ov.feeSideTotalUSD
			matched = ov.feeMatchedUSD
		}
		feeUSD, cowMatchedUSD, ok = computeBatchDiscountedFee(
			closeNotionalUSD,
			eligibleEntry,
			sideTotal,
			matched,
			rec.cfg.TakerFeeBps,
			ov.cowFeeDiscountBps,
		)
		return feeUSD, baseFeeUSD, cowMatchedUSD, ok
	}
	return baseFeeUSD, baseFeeUSD, 0, true
}

func effectiveLockedPnLShareBps(existing *types.Position, cfgBps uint64) uint64 {
	if existing == nil {
		return cfgBps
	}
	if cfgBps > existing.PnLShareBps {
		return cfgBps
	}
	return existing.PnLShareBps
}
