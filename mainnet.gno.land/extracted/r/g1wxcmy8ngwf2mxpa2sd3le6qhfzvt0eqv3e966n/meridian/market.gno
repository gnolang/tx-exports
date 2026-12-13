package meridian

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1wxcmy8ngwf2mxpa2sd3le6qhfzvt0eqv3e966n/cpmm"
)

// CreateMarket creates a new binary YES/NO prediction market funded by the
// ugnot attached to the transaction (>= MinSeedUgnot).
//
// If initialYesBps != 5000, surplus shares on the scarcer side are credited to
// the creator's Position so 1:1 collateralization holds with zero trapped dust.
func CreateMarket(
	cur realm,
	question string,
	category string,
	criteria string,
	closeTime int64,
	challengeWindowSec int64,
	initialYesBps int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("meridian: CreateMarket requires a direct EOA MsgCall")
	}

	caller := cur.Previous().Address()
	sent := requireUgnotSend()
	if sent < MinSeedUgnot {
		panic("meridian: initial liquidity seed must be at least 1 GNOT (1000000 ugnot)")
	}

	q := strings.TrimSpace(question)
	if len(q) < 10 || len(q) > MaxQuestionLen {
		panic("meridian: question length must be between 10 and 180 characters")
	}
	if !isValidCategory(category) {
		panic("meridian: category must be one of Gno, Crypto, Tech, Macro, Other")
	}
	crit := strings.TrimSpace(criteria)
	if len(crit) < 10 || len(crit) > MaxCriteriaLen {
		panic("meridian: resolution criteria length must be between 10 and 500 characters")
	}

	now := time.Now().Unix()
	if closeTime <= now {
		panic("meridian: closeTime must be in the future")
	}
	if challengeWindowSec == 0 {
		challengeWindowSec = 3600
	}
	if challengeWindowSec < MinChallengeWindowSec || challengeWindowSec > MaxChallengeWindowSec {
		panic("meridian: challengeWindowSec out of allowed range (300..604800)")
	}

	pool, creatorYes, creatorNo, err := cpmm.NewPool(sent, initialYesBps, DefaultFeeBps)
	if err != nil {
		panic(err.Error())
	}

	id := nextMarketID
	nextMarketID++

	m := &Market{
		ID:                 id,
		Creator:            caller,
		Question:           q,
		Category:           category,
		Criteria:           crit,
		CreatedAt:          now,
		CloseTime:          closeTime,
		ChallengeWindowSec: challengeWindowSec,
		Pool:               pool,
		CollateralUgnot:    sent,
		Status:             StatusOpen,
		ResolutionBond:     DefaultResolutionBond,
	}
	recordPricePoint(m, now, runtime.ChainHeight(), pool.ProbYesBps(), 0)
	markets.Set(marketKey(id), m)
	userMarkets.Set(userMarketKey(caller, id), id)

	if creatorYes > 0 || creatorNo > 0 {
		pos := getOrCreatePosition(id, caller)
		pos.YesShares += creatorYes
		pos.NoShares += creatorNo
	}

	totalCollateralUgnot += sent

	chain.Emit(
		"MarketCreated",
		"marketID", strconv.FormatUint(id, 10),
		"creator", caller.String(),
		"category", category,
		"seedUgnot", strconv.FormatInt(sent, 10),
		"yesProbBps", strconv.FormatInt(pool.ProbYesBps(), 10),
	)

	return id
}

// Buy purchases YES (buyYes=true) or NO (buyYes=false) outcome shares using the
// ugnot attached to the transaction. Reverts if received shares < minSharesOut.
func Buy(cur realm, marketID uint64, buyYes bool, minSharesOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("meridian: Buy requires a direct EOA MsgCall")
	}

	caller := cur.Previous().Address()
	amountIn := requireUgnotSend()
	if amountIn < MinTradeUgnot {
		panic("meridian: trade amount must be at least 10000 ugnot")
	}
	if minSharesOut < 0 {
		panic("meridian: minSharesOut cannot be negative")
	}

	m := mustGetMarket(marketID)
	now := time.Now().Unix()
	if m.Status != StatusOpen {
		panic("meridian: market is not open for trading")
	}
	if now >= m.CloseTime {
		panic("meridian: market trading window has closed")
	}

	sharesOut, fee, err := m.Pool.ApplyBuy(buyYes, amountIn)
	if err != nil {
		panic(err.Error())
	}
	if sharesOut < minSharesOut {
		panic("meridian: slippage limit exceeded")
	}

	netIn := amountIn - fee
	m.CollateralUgnot += netIn
	m.FeesAccrued += fee
	m.VolumeUgnot += amountIn
	m.TradeCount++

	totalCollateralUgnot += netIn
	totalVolumeUgnot += amountIn
	totalTrades++

	pos := getOrCreatePosition(marketID, caller)
	if buyYes {
		pos.YesShares += sharesOut
	} else {
		pos.NoShares += sharesOut
	}

	newProb := m.Pool.ProbYesBps()
	recordPricePoint(m, now, runtime.ChainHeight(), newProb, amountIn)

	side := "NO"
	if buyYes {
		side = "YES"
	}
	chain.Emit(
		"Trade",
		"action", "BUY",
		"marketID", strconv.FormatUint(marketID, 10),
		"trader", caller.String(),
		"side", side,
		"ugnot", strconv.FormatInt(amountIn, 10),
		"shares", strconv.FormatInt(sharesOut, 10),
		"yesProbBps", strconv.FormatInt(newProb, 10),
	)

	return sharesOut
}

// Sell redeems sharesIn YES or NO shares back into ugnot via the CPMM pool.
// Reverts if net payout < minPayout. Follows strict checks-effects-interactions.
func Sell(cur realm, marketID uint64, sellYes bool, sharesIn int64, minPayout int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("meridian: Sell requires a direct EOA MsgCall")
	}
	if sharesIn <= 0 {
		panic("meridian: sharesIn must be positive")
	}
	if minPayout < 0 {
		panic("meridian: minPayout cannot be negative")
	}

	caller := cur.Previous().Address()
	m := mustGetMarket(marketID)
	now := time.Now().Unix()
	if m.Status != StatusOpen {
		panic("meridian: market is not open for trading")
	}
	if now >= m.CloseTime {
		panic("meridian: market trading window has closed")
	}

	pos := getPosition(marketID, caller)
	if pos == nil {
		panic("meridian: caller has no position in this market")
	}
	if sellYes && pos.YesShares < sharesIn {
		panic("meridian: insufficient YES shares")
	}
	if !sellYes && pos.NoShares < sharesIn {
		panic("meridian: insufficient NO shares")
	}

	payout, fee, err := m.Pool.ApplySell(sellYes, sharesIn)
	if err != nil {
		panic(err.Error())
	}
	if payout < minPayout {
		panic("meridian: slippage limit exceeded")
	}

	// Effects before external banker transfer (CEI)
	grossOut := payout + fee
	if sellYes {
		pos.YesShares -= sharesIn
	} else {
		pos.NoShares -= sharesIn
	}
	m.CollateralUgnot -= grossOut
	m.FeesAccrued += fee
	m.VolumeUgnot += grossOut
	m.TradeCount++

	totalCollateralUgnot -= grossOut
	totalVolumeUgnot += grossOut
	totalTrades++

	newProb := m.Pool.ProbYesBps()
	recordPricePoint(m, now, runtime.ChainHeight(), newProb, grossOut)

	// Interaction
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: DenomUgnot, Amount: payout}})

	side := "NO"
	if sellYes {
		side = "YES"
	}
	chain.Emit(
		"Trade",
		"action", "SELL",
		"marketID", strconv.FormatUint(marketID, 10),
		"trader", caller.String(),
		"side", side,
		"ugnot", strconv.FormatInt(payout, 10),
		"shares", strconv.FormatInt(sharesIn, 10),
		"yesProbBps", strconv.FormatInt(newProb, 10),
	)

	return payout
}

// TransferArbiter rotates the dispute arbiter address. Callable only by the
// current arbiter.
func TransferArbiter(cur realm, next address) {
	if cur.Previous().Address() != arbiter {
		panic("meridian: only current arbiter may transfer role")
	}
	if !next.IsValid() {
		panic("meridian: invalid arbiter address")
	}
	prev := arbiter
	arbiter = next
	chain.Emit("ArbiterTransferred", "previous", prev.String(), "next", next.String())
}
