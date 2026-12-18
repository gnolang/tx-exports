// Condition kinds, window markets, and the create and buy helpers of the metric
// factory.
//
// GasPM.sol creates markets on a metric with a condition that the factory
// evaluates at resolution. This file ports the condition kinds and the window
// variants that the source factory exposes.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package gaspm

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// Condition kinds of the source metric factory. GTE, LTE, RangeMarket,
// SpreadMarket and AverageMarket live in gaspm.gno; the rest are added here.
const (
	// Peak wins when the highest value of the window reaches the threshold.
	Peak Kind = iota + 10
	// Trough wins when the lowest value of the window falls to the threshold.
	Trough
	// VolatilityMarket wins when the window spread reaches the threshold.
	VolatilityMarket
	// StabilityMarket wins when the window spread stays at or below the
	// threshold.
	StabilityMarket
	// SpotMarket wins when the latest value reaches the threshold.
	SpotMarket
	// BreakoutMarket wins when the latest value passes the upper band.
	BreakoutMarket
	// ComparisonMarket wins when the latest value exceeds the value recorded
	// when the market opened by at least the threshold.
	ComparisonMarket
)

// Only event conditions may settle on an early hit. End-of-period values
// and conditions that must hold throughout the period wait for the deadline.
func canCloseOnHit(kind Kind) bool {
	switch kind {
	case GTE, LTE, Peak, Trough, SpreadMarket, VolatilityMarket, BreakoutMarket:
		return true
	}
	return false
}

// createMetric opens a metric market through the shared path of every
// constructor. Each constructor calls it in its own frame, so the caller of the
// constructor is the creator of the market (pamm.CreateMarketFor).
func createMetric(
	cur realm, description string, kind Kind, threshold, upper *uint256.Uint, window int,
	close int64, windowed bool,
) (string, string) {
	if !publicCreation && callerAddr() != owner {
		errors.Fail(errors.State, "creation is restricted")
	}
	if close <= nowUnix() {
		errors.Fail(errors.Validation, "invalid close time")
	}
	if window <= 0 || window > WindowSize {
		errors.Fail(errors.Validation, "invalid window")
	}
	// The two declared groups of metric kinds have a gap between them.
	if !(GTE <= kind && kind <= AverageMarket || Peak <= kind && kind <= ComparisonMarket) {
		errors.Fail(errors.Validation, "invalid metric kind")
	}
	if kind == RangeMarket && threshold.Gt(upper) {
		errors.Fail(errors.Validation, "invalid range")
	}
	marketId, noId := pamm.CreateMarketFor(cross(cur), cur.Previous().Address(), description, thisAddr(), Denom,
		close, canCloseOnHit(kind))
	m := &Market{
		MarketId:    marketId,
		Kind:        kind,
		Threshold:   threshold.Clone(),
		Upper:       upper.Clone(),
		Window:      window,
		CreatedAt:   nowUnix(),
		StartIndex:  sampleCount,
		Deadline:    close,
		Windowed:    windowed,
		StartValue:  Current(),
		StartHeight: runtime.ChainHeight(),
	}
	if kind == BreakoutMarket {
		m.Threshold = upper.Clone()
	}
	markets.Set(marketId, m)
	marketIndex.Set(indexKey(marketCount), marketId)
	marketCount++
	payReward(cur)
	chain.Emit("MarketCreated", "marketId", marketId, "kind", strconvItoa(int(kind)),
		"threshold", m.Threshold.String(), "upper", m.Upper.String(),
		"window", strconvItoa(window), "windowed", boolString(windowed))
	return marketId, noId
}

func strconvItoa(v int) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	out := ""
	for v > 0 {
		out = string(rune('0'+v%10)) + out
		v /= 10
	}
	if neg {
		return "-" + out
	}
	return out
}

// CreatePeakMarket opens a market on the peak of the window.
func CreatePeakMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, Peak, math.ParseDecimal(threshold), zero(), window, close, false)
}

// CreateTroughMarket opens a market on the trough of the window.
func CreateTroughMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, Trough, math.ParseDecimal(threshold), zero(), window, close, false)
}

// CreateVolatilityMarket opens a market on the spread of the window.
func CreateVolatilityMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, VolatilityMarket, math.ParseDecimal(threshold), zero(), window, close, false)
}

// CreateStabilityMarket opens a market on the spread staying inside a band.
func CreateStabilityMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, StabilityMarket, math.ParseDecimal(threshold), zero(), window, close, false)
}

// CreateSpotMarket opens a market on the latest value.
func CreateSpotMarket(cur realm, description string, threshold string,
	close int64) (string, string) {
	return createMetric(cur, description, SpotMarket, math.ParseDecimal(threshold), zero(), 1, close, false)
}

// CreateBreakoutMarket opens a market on a move past an upper band.
func CreateBreakoutMarket(cur realm, description string, upper string, window int,
	close int64) (string, string) {
	bound := math.ParseDecimal(upper)
	return createMetric(cur, description, BreakoutMarket, bound, bound, window, close, false)
}

// CreateComparisonMarket opens a market on the move since it was created.
func CreateComparisonMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, ComparisonMarket, math.ParseDecimal(threshold), zero(), window, close, false)
}

// CreateWindowMarket opens a market that counts only the samples recorded after
// it opened, with a lower bound when op is GTE and an upper bound when op is LTE.
func CreateWindowMarket(cur realm, description string, op Kind, threshold string, window int,
	close int64) (string, string) {
	if op != GTE && op != LTE {
		errors.Fail(errors.State, "a window market takes GTE or LTE")
	}
	return createMetric(cur, description, op, math.ParseDecimal(threshold), zero(), window, close, true)
}

// CreateWindowRangeMarket opens a range market over the window since creation.
func CreateWindowRangeMarket(cur realm, description string, lower, upper string,
	window int, close int64) (string, string) {
	return createMetric(cur, description, RangeMarket, math.ParseDecimal(lower),
		math.ParseDecimal(upper), window, close, true)
}

// CreateWindowBreakoutMarket opens a breakout market over the window since
// creation.
func CreateWindowBreakoutMarket(cur realm, description string, upper string, window int,
	close int64) (string, string) {
	bound := math.ParseDecimal(upper)
	return createMetric(cur, description, BreakoutMarket, bound, bound, window, close, true)
}

// CreateWindowPeakMarket opens a peak market over the window since creation.
func CreateWindowPeakMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, Peak, math.ParseDecimal(threshold), zero(), window, close, true)
}

// CreateWindowTroughMarket opens a trough market over the window since creation.
func CreateWindowTroughMarket(cur realm, description string, threshold string, window int,
	close int64) (string, string) {
	return createMetric(cur, description, Trough, math.ParseDecimal(threshold), zero(), window, close, true)
}

// CreateWindowVolatilityMarket opens a volatility market over the window since
// creation.
func CreateWindowVolatilityMarket(cur realm, description string, threshold string,
	window int, close int64) (string, string) {
	return createMetric(cur, description, VolatilityMarket, math.ParseDecimal(threshold), zero(), window, close, true)
}

// CreateWindowStabilityMarket opens a stability market over the window since
// creation.
func CreateWindowStabilityMarket(cur realm, description string, threshold string,
	window int, close int64) (string, string) {
	return createMetric(cur, description, StabilityMarket, math.ParseDecimal(threshold), zero(), window, close, true)
}

// fundPamm moves collateral into the market realm so that a buy can mint.
func fundPamm(cur realm, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	have := banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
	if have < n {
		errors.Fail(errors.Transfer, "factory balance below the order size")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), pammAddr(),
		chain.NewCoins(chain.NewCoin(Denom, n)))
	pamm.Credit(cross(cur), amount)
}

func pammAddr() address {
	return chain.PackageAddress("gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm")
}

// buySide buys the chosen side of a market with factory collateral.
func buySide(cur realm, marketId string, buyYes bool, collateral *uint256.Uint, feeId string) *uint256.Uint {
	fundPamm(cur, collateral)
	if buyYes {
		return pamm.BuyYes(cross(cur), marketId, math.ToInt64(collateral), 0, 0, feeId, callerAddr(), 0)
	}
	return pamm.BuyNo(cross(cur), marketId, math.ToInt64(collateral), 0, 0, feeId, callerAddr(), 0)
}

// seedAndBuy seeds the pool of a new market and buys one side of it, which is
// what the SeedAndBuy constructors of the source factory do in one message.
func seedAndBuy(cur realm, marketId string, seed *uint256.Uint, buyYes bool,
	collateral *uint256.Uint, feeId string) *uint256.Uint {
	if !seed.IsZero() {
		fundPamm(cur, seed)
		pamm.SplitAndAddLiquidity(cross(cur), marketId, math.ToInt64(seed), feeId, 0, 0, 0,
			callerAddr(), 0)
	}
	sharesOut := buySide(cur, marketId, buyYes, collateral, feeId)
	chain.Emit("MarketCreatedAndBought", "marketId", marketId, "buyYes", boolString(buyYes),
		"shares", sharesOut.String())
	return sharesOut
}

// requirePayment checks that the caller paid the collateral a create-and-buy
// constructor is about to spend from the factory, whose balance also holds the
// owner's reward reserve. Only a direct user call can pay: in a MsgCall the
// chain credits the sent coins to this realm before execution. A MsgRun script
// also reports its coins in OriginSend, but they stay with the script's caller,
// so IsUserCall is required rather than IsUser. The coins must be exactly the
// amount, in the collateral denom only, so nothing is left here.
//
// It reports whether a payment was due. The entry point then calls
// runtime.AssertOriginCall in its own body, because that assertion counts call
// frames and fails from inside a helper. It runs at the end of the body: a
// message is atomic, so its failure reverts everything the call did.
func requirePayment(cur realm, amount *uint256.Uint) bool {
	if amount.IsZero() {
		return false
	}
	if !cur.Previous().IsUserCall() {
		errors.Fail(errors.Unauthorized, "collateral can only be paid by a direct user call")
	}
	sent := zero()
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != Denom {
			errors.Fail(errors.Transfer, "the call sent a coin other than the collateral")
		}
		sent = math.Add(sent, uint256.NewUint(uint64(coin.Amount)))
	}
	if !sent.Eq(amount) {
		errors.Fail(errors.Transfer, "the call must send exactly the collateral it spends")
	}
	return true
}

// CreateMarketAndBuy opens a metric market, seeds its pool, and buys one side of
// it in the same call. The call sends the seed plus the collateral of the buy.
func CreateMarketAndBuy(cur realm, description string, kind Kind, threshold, upper string,
	window int, close int64, seed int64, buyYes bool, collateral int64,
	feeId string) (string, *uint256.Uint) {
	thresholdValue := math.ParseDecimal(threshold)
	upperValue := math.ParseDecimal(upper)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	marketId, _ := createMetric(cur, description, kind, thresholdValue, upperValue, window, close, false)
	sharesOut := seedAndBuy(cur, marketId, seedAmount, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, sharesOut
}

// CreateRangeMarketAndBuy opens a range market, seeds its pool, and buys one
// side of it.
func CreateRangeMarketAndBuy(cur realm, description string, lower, upper string,
	window int, close int64, seed int64, buyYes bool, collateral int64,
	feeId string) (string, *uint256.Uint) {
	lowerValue := math.ParseDecimal(lower)
	upperValue := math.ParseDecimal(upper)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	marketId, _ := createMetric(cur, description, RangeMarket, lowerValue, upperValue, window, close, false)
	sharesOut := seedAndBuy(cur, marketId, seedAmount, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, sharesOut
}

// CreateWindowMarketAndBuy opens a window market, seeds its pool, and buys one
// side of it.
func CreateWindowMarketAndBuy(cur realm, description string, op Kind, threshold string,
	window int, close int64, seed int64, buyYes bool, collateral int64,
	feeId string) (string, *uint256.Uint) {
	thresholdValue := math.ParseDecimal(threshold)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	if op != GTE && op != LTE {
		errors.Fail(errors.State, "a window market takes GTE or LTE")
	}
	marketId, _ := createMetric(cur, description, op, thresholdValue, zero(), window, close, true)
	sharesOut := seedAndBuy(cur, marketId, seedAmount, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, sharesOut
}

// CreateWindowRangeMarketAndBuy opens a window range market, seeds its pool, and
// buys one side of it.
func CreateWindowRangeMarketAndBuy(cur realm, description string, lower, upper string,
	window int, close int64, seed int64, buyYes bool, collateral int64,
	feeId string) (string, *uint256.Uint) {
	lowerValue := math.ParseDecimal(lower)
	upperValue := math.ParseDecimal(upper)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	marketId, _ := createMetric(cur, description, RangeMarket, lowerValue, upperValue, window, close, true)
	sharesOut := seedAndBuy(cur, marketId, seedAmount, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, sharesOut
}

// SetObservationReward configures a reward paid to the reporter of every accepted
// observation, which is how the source factory rewards pokes. A zero amount
// disables it.
func SetObservationReward(cur realm, amount int64) {
	requireOwner()
	observationReward = math.Amount("amount", amount)
	chain.Emit("ObservationRewardSet", "amount", observationReward.String())
}

// ObservationReward returns the reward paid per observation.
func ObservationReward() *uint256.Uint {
	return observationReward.Clone()
}

// payObservationReward sends the configured observation reward to the reporter.
func payObservationReward(cur realm, reporter address) {
	if observationReward.IsZero() {
		return
	}
	have := banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
	if uint256.NewUint(uint64(have)).Lt(observationReward) {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), reporter,
		chain.NewCoins(chain.NewCoin(Denom, math.ToInt64(observationReward))))
	chain.Emit("ObservationRewardPaid", "to", reporter.String(), "amount", observationReward.String())
}
