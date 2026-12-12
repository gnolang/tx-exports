package engine

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/types"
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
		feeUSD, cowMatchedUSD, ok = math.BatchSideFeeUSD(
			sizeDeltaUSD,
			ov.sideTotalUSD,
			ov.matchedUSD,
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
		feeUSD, cowMatchedUSD, ok = math.BatchSideFeeUSD(
			closeNotionalUSD,
			ov.sideTotalUSD,
			ov.matchedUSD,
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
