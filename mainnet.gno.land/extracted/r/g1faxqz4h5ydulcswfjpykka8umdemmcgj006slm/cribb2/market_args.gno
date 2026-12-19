package cribb2

import (
	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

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
		LtvBps: ltvBps,
		LiquidationThresholdBps: liquidationThresholdBps,
		LiquidationBonusBps: liquidationBonusBps,
		BaseRateBps: baseRateBps,
		SlopeLowBps: slopeLowBps,
		SlopeHighBps: slopeHighBps,
		KinkBps: kinkBps,
		ReserveFactorBps: reserveFactorBps,
		CollateralDecimals: uint8(collateralDecimals),
		MaxPriceAgeBlocks: maxPriceAgeBlocks,
		MaxPriceJumpBps: maxPriceJumpBps,
		MinDebtAssets: minDebtAssets,
	}
	return createMarketWith(cur, productionResolver(cur), collateralTokenKey, cfg, minOracleQuorum)
}
