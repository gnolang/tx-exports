package cribb

import (
	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// STAGE B - UNAUDITED. NOT PRODUCTION READY.
//
// CreateMarketSimple is the wallet-callable form of CreateMarket. The Gno v1.8.0
// VM converts MsgCall arguments with convertArgToGno
// (gno.land/pkg/sdk/vm/convert.go), which accepts only primitive, array and
// slice types and panics with "unexpected type in contract arg" for a struct, so
// CreateMarket(cur, path, cfg pcribb.RiskConfig, quorum) cannot be reached from
// a MsgCall. This entry point takes the same twelve RiskConfig fields as
// primitive uint64 arguments (a uint64 string is parsed by the VM), builds the
// RiskConfig and runs the IDENTICAL guarded path (createMarketWith with the
// production resolver). CreateMarket is unchanged and stays available to realms.
//
// Every field is range-checked BEFORE narrowing: collateralDecimals is
// narrowed to uint8 only after rejecting values above 18, so 256+6 can never
// wrap to 6.
func CreateMarketSimple(
	cur realm,
	collateralTokenKey string,
	ltvBps, liquidationThresholdBps, liquidationBonusBps uint64,
	baseRateBps, slopeLowBps, slopeHighBps, kinkBps uint64,
	reserveFactorBps, collateralDecimals uint64,
	maxPriceAgeBlocks, maxPriceJumpBps, minDebtAssets uint64,
	minOracleQuorum uint64,
) uint64 {
	if collateralDecimals > uint64(pcribb.MaxCollateralDecimals) {
		panic(pcribb.ErrInvalidDecimals.Error())
	}
	cfg := pcribb.RiskConfig{
		LtvBps:                  ltvBps,
		LiquidationThresholdBps: liquidationThresholdBps,
		LiquidationBonusBps:     liquidationBonusBps,
		BaseRateBps:             baseRateBps,
		SlopeLowBps:             slopeLowBps,
		SlopeHighBps:            slopeHighBps,
		KinkBps:                 kinkBps,
		ReserveFactorBps:        reserveFactorBps,
		CollateralDecimals:      uint8(collateralDecimals),
		MaxPriceAgeBlocks:       maxPriceAgeBlocks,
		MaxPriceJumpBps:         maxPriceJumpBps,
		MinDebtAssets:           minDebtAssets,
	}
	return createMarketWith(cur, productionResolver(cur), collateralTokenKey, cfg, minOracleQuorum)
}
