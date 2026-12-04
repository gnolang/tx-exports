package cribb

import (
	"chain"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// STAGE B - UNAUDITED. READ-ONLY VIEWS (no state change, no crossing, no coins).
//
// Output conventions (frontend ABI, see docs/ABI.md):
//   - JSON text. EVERY uint64 is a quoted decimal string (JavaScript numbers lose
//     precision above 2^53). Booleans are JSON booleans; "unknown" values are null.
//   - `asOfHeight` is supplied by the caller (the frontend reads the latest block
//     height over RPC). The views deliberately do NOT read the chain height: how
//     a query context reports it was not verified. With asOfHeight 0, or a
//     height not above the market's last accrual, stored values are returned
//     ("accrued":false) and price usability is reported as unknown (null).
//   - Unknown market: panics with ErrUnknownMarket (a query error).
//
// Views never write: they work on copies and call only pure functions.

func jq(s string) string {
	out := "\""
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			out += "\\" + string(c)
		case c < 0x20:
			out += "?"
		default:
			out += string(c)
		}
	}
	return out + "\""
}

func jn(v uint64) string { return "\"" + u64s(v) + "\"" }

func jb(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func jf(key, val string) string { return jq(key) + ":" + val }

func mustMarket(id uint64) MarketState {
	ms, err := eng.loadMarket(id)
	if err != nil {
		panic(err.Error())
	}
	return ms
}

// marketAsOf returns the market with interest accrued to asOf on a COPY. It
// reports whether accrual was applied; on any accrual error the stored values
// are returned unchanged.
func marketAsOf(ms MarketState, asOf uint64) (pcribb.Market, bool) {
	if asOf <= ms.M.LastAccrualHeight {
		return ms.M, false
	}
	m, err := pcribb.AccrueInterest(ms.M, asOf)
	if err != nil {
		return ms.M, false
	}
	return m, true
}

// MarketCount is the number of markets; ids run 1..MarketCount.
func MarketCount() uint64 { return uint64(eng.markets.Size()) }

// MarketJSON describes one market: identity, full risk config, accounting
// totals (accrued to asOfHeight when possible), rate and oracle status.
func MarketJSON(marketID uint64, asOfHeight uint64) string {
	ms := mustMarket(marketID)
	m, accrued := marketAsOf(ms, asOfHeight)
	c := ms.InitialConfig

	util := pcribb.Utilization(m)
	rate := "null"
	if r, err := pcribb.BorrowRateWad(c, util); err == nil {
		rate = jn(r)
	}

	priceUsable, priceReason, fresh := "null", "null", "null"
	if asOfHeight > 0 {
		fresh = jn(uint64(len(eng.freshPrices(ms.ID, asOfHeight, c.MaxPriceAgeBlocks))))
		if _, err := eng.oraclePrice(ms, asOfHeight); err != nil {
			priceUsable, priceReason = "false", jq(err.Error())
		} else {
			priceUsable = "true"
		}
	}
	price, priceHeight := "null", "null"
	if ms.HasPrice {
		price, priceHeight = jn(ms.Price.Price), jn(ms.Price.Height)
	}

	cfg := "{" +
		jf("ltvBps", jn(c.LtvBps)) + "," +
		jf("liquidationThresholdBps", jn(c.LiquidationThresholdBps)) + "," +
		jf("liquidationBonusBps", jn(c.LiquidationBonusBps)) + "," +
		jf("baseRateBps", jn(c.BaseRateBps)) + "," +
		jf("slopeLowBps", jn(c.SlopeLowBps)) + "," +
		jf("slopeHighBps", jn(c.SlopeHighBps)) + "," +
		jf("kinkBps", jn(c.KinkBps)) + "," +
		jf("reserveFactorBps", jn(c.ReserveFactorBps)) + "," +
		jf("collateralDecimals", jn(uint64(c.CollateralDecimals))) + "," +
		jf("maxPriceAgeBlocks", jn(c.MaxPriceAgeBlocks)) + "," +
		jf("maxPriceJumpBps", jn(c.MaxPriceJumpBps)) + "," +
		jf("minDebtAssets", jn(c.MinDebtAssets)) + "}"

	return "{" +
		jf("id", jn(ms.ID)) + "," +
		jf("tokenPath", jq(ms.TokenPath)) + "," +
		jf("creator", jq(string(ms.Creator))) + "," +
		jf("createdHeight", jn(ms.CreatedHeight)) + "," +
		jf("paused", jb(ms.Paused)) + "," +
		jf("config", cfg) + "," +
		jf("asOfHeight", jn(asOfHeight)) + "," +
		jf("accrued", jb(accrued)) + "," +
		jf("lastAccrualHeight", jn(m.LastAccrualHeight)) + "," +
		jf("totalSupplyAssets", jn(m.TotalSupplyAssets)) + "," +
		jf("totalSupplyShares", jn(m.TotalSupplyShares)) + "," +
		jf("totalBorrowAssets", jn(m.TotalBorrowAssets)) + "," +
		jf("totalBorrowShares", jn(m.TotalBorrowShares)) + "," +
		jf("totalReserves", jn(m.TotalReserves)) + "," +
		jf("cash", jn(ms.Cash)) + "," +
		jf("availableLiquidity", jn(pcribb.AvailableLiquidity(m))) + "," +
		jf("totalCollateral", jn(ms.TotalCollateral)) + "," +
		jf("badDebtAssets", jn(ms.BadDebtAssets)) + "," +
		jf("reserveAbsorbed", jn(ms.ReserveAbsorbed)) + "," +
		jf("utilizationWad", jn(util)) + "," +
		jf("borrowRateWad", rate) + "," +
		jf("oracle", "{"+
			jf("hasPrice", jb(ms.HasPrice))+","+
			jf("price", price)+","+
			jf("priceHeight", priceHeight)+","+
			jf("tripped", jb(ms.OracleTripped))+","+
			jf("minQuorum", jn(ms.MinQuorum))+","+
			jf("registeredReporters", jn(eng.reporterCount()))+","+
			jf("freshReporters", fresh)+","+
			jf("usable", priceUsable)+","+
			jf("unusableReason", priceReason)+"}") +
		"}"
}

// PositionJSON describes one account in one market. Health factor, borrowing
// power and liquidation status are null unless a usable oracle price exists at
// asOfHeight (the same gate Borrow/Withdraw/Liquidate use: oraclePrice).
func PositionJSON(marketID uint64, user address, asOfHeight uint64) string {
	ms := mustMarket(marketID)
	m, accrued := marketAsOf(ms, asOfHeight)
	pos := eng.getPos(marketID, user)

	supplyAssets := uint64(0)
	if pos.SupplyShares > 0 {
		if a, err := pcribb.AssetsForSupplyShares(m, pos.SupplyShares); err == nil {
			supplyAssets = a
		}
	}
	debtOK := true
	debt, err := positionDebt(m, pos.BorrowShares)
	if err != nil {
		debtOK = false
	}

	hf, liq, collValue, maxExtra, maxRepay, usable := "null", "null", "null", "null", "null", false
	if asOfHeight > 0 && debtOK {
		if price, perr := eng.oraclePrice(ms, asOfHeight); perr == nil {
			usable = true
			cfg := ms.InitialConfig
			if h, e := pcribb.HealthFactor(cfg, pos.CollateralAmount, debt, price); e == nil {
				hf = jn(h)
			}
			if l, e := pcribb.IsLiquidatable(cfg, pos.CollateralAmount, debt, price); e == nil {
				liq = jb(l)
				if l {
					if r, e2 := pcribb.MaxLiquidatableDebt(cfg, debt); e2 == nil {
						maxRepay = jn(r)
					}
				}
			}
			if v, e := pcribb.CollateralValue(cfg, pos.CollateralAmount, price); e == nil {
				collValue = jn(v)
			}
			if x, e := pcribb.MaxAdditionalBorrow(cfg, pos.CollateralAmount, price, debt); e == nil {
				maxExtra = jn(x)
			}
		}
	}
	debtStr := "null"
	if debtOK {
		debtStr = jn(debt)
	}
	return "{" +
		jf("marketId", jn(marketID)) + "," +
		jf("user", jq(string(user))) + "," +
		jf("asOfHeight", jn(asOfHeight)) + "," +
		jf("accrued", jb(accrued)) + "," +
		jf("supplyShares", jn(pos.SupplyShares)) + "," +
		jf("supplyAssets", jn(supplyAssets)) + "," +
		jf("borrowShares", jn(pos.BorrowShares)) + "," +
		jf("debtAssets", debtStr) + "," +
		jf("collateral", jn(pos.CollateralAmount)) + "," +
		jf("priceUsable", jb(usable)) + "," +
		jf("collateralValue", collValue) + "," +
		jf("maxAdditionalBorrow", maxExtra) + "," +
		jf("healthFactorWad", hf) + "," +
		jf("liquidatable", liq) + "," +
		jf("liquidationMaxRepay", maxRepay) +
		"}"
}

// Preview* return the exact share amounts the matching entry point would use at
// asOfHeight, so a client can set minShares / maxShares / maxDebtShares guards.
// They panic on the same arithmetic errors the engine would return.

func PreviewSupplyShares(marketID uint64, assets uint64, asOfHeight uint64) uint64 {
	m, _ := marketAsOf(mustMarket(marketID), asOfHeight)
	s, err := pcribb.SharesForSupplyDeposit(m, assets)
	check(err)
	return s
}

func PreviewWithdrawShares(marketID uint64, assets uint64, asOfHeight uint64) uint64 {
	m, _ := marketAsOf(mustMarket(marketID), asOfHeight)
	s, err := pcribb.SharesForSupplyWithdraw(m, assets)
	check(err)
	return s
}

func PreviewBorrowShares(marketID uint64, assets uint64, asOfHeight uint64) uint64 {
	m, _ := marketAsOf(mustMarket(marketID), asOfHeight)
	s, err := pcribb.SharesForBorrow(m, assets)
	check(err)
	return s
}

// OracleJSON lists every registered reporter with its latest observation for
// the market and whether that observation is fresh at asOfHeight (null when
// asOfHeight is 0). It exists for monitoring: nothing here authenticates a price.
func OracleJSON(marketID uint64, asOfHeight uint64) string {
	ms := mustMarket(marketID)
	maxAge := ms.InitialConfig.MaxPriceAgeBlocks
	out := "["
	for i := 0; i < eng.reporters.Size(); i++ {
		key, _ := eng.reporters.GetByIndex(i)
		price, height, fresh := "null", "null", "null"
		if v, ok := avlGet(eng.observations, posKey(marketID, address(key))); ok {
			obs := v.(pcribb.PriceObservation)
			price, height = jn(obs.Price), jn(obs.Height)
			if asOfHeight > 0 {
				fresh = jb(obs.Price != 0 && obs.Height <= asOfHeight && asOfHeight-obs.Height <= maxAge)
			}
		}
		if i > 0 {
			out += ","
		}
		out += "{" + jf("reporter", jq(key)) + "," + jf("price", price) + "," + jf("height", height) + "," + jf("fresh", fresh) + "}"
	}
	return "{" + jf("marketId", jn(marketID)) + "," + jf("asOfHeight", jn(asOfHeight)) + "," +
		jf("minQuorum", jn(ms.MinQuorum)) + "," + jf("reporters", out+"]") + "}"
}

// realmPath is this realm's package path. It is the same path the realm is
// deployed under (the namespace owner's address is part of it) and is used only
// to derive the realm's own address.
const realmPath = "gno.land/r/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"

// RealmAddress is the address users must grant a GRC20 allowance to before
// DepositCollateral: grc20reg.TransferFrom spends as the CALLING REALM, i.e. this
// address. Returning it from the realm removes a hand-configured value that
// could silently point allowances at the wrong account.
func RealmAddress() string { return string(chain.PackageAddress(realmPath)) }
