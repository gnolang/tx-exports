// Market constructors, settlement previews, and the expiry of unreported markets.
//
// Resolver.sol creates numeric and ratio markets, seeds them, and settles a
// market that ended without a report. This file ports those entries. A market
// takes its condition in the call that opens it; no entry attaches a condition
// to a market afterwards.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package resolver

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

// OpName returns the readable form of a comparison operator.
func OpName(op Op) string {
	switch op {
	case EQ:
		return "equals"
	case GT:
		return "above"
	case LT:
		return "below"
	case GTE:
		return "at or above"
	case LTE:
		return "at or below"
	case NEQ:
		return "not equal to"
	}
	return "unknown"
}

// BuildDescription renders the condition of a market as a sentence. The source
// contract builds the same observable description from the market parameters so
// that the resolver can register a market on any target.
func BuildDescription(subject string, kind Kind, op Op, threshold, upper *uint256.Uint) string {
	switch kind {
	case Range:
		return subject + " stays between " + threshold.String() + " and " + upper.String()
	case Ratio:
		return subject + " ratio is " + OpName(op) + " " + threshold.String()
	case Boolean:
		return subject + " is " + OpName(op) + " " + threshold.String()
	}
	return subject + " is " + OpName(op) + " " + threshold.String()
}

// CreateNumericMarket opens a scalar market whose condition compares one
// reported value.
func CreateNumericMarket(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool) (string, string) {
	return CreateMarket(cur, description, Scalar, op, threshold, "0", close,
		dispute, canClose)
}

// CreateRatioMarket opens a market whose condition compares two reported values.
func CreateRatioMarket(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool) (string, string) {
	return CreateMarket(cur, description, Ratio, op, threshold, "0", close,
		dispute, canClose)
}

// fundPamm moves collateral into the market realm so that a split can mint.
func fundPamm(cur realm, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	have := banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
	if have < n {
		errors.Fail(errors.Transfer, "resolver balance below the order size")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), pammAddr(),
		chain.NewCoins(chain.NewCoin(Denom, n)))
	pamm.Credit(cross(cur), amount)
}

// Denom is the collateral denom of resolver markets.
const Denom = pamm.CollateralUgnot

func pammAddr() address {
	return chain.PackageAddress("gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm")
}

func seedPool(cur realm, marketId string, seed *uint256.Uint, feeId string) *uint256.Uint {
	if seed.IsZero() {
		return uint256.Zero()
	}
	fundPamm(cur, seed)
	_, liquidity := pamm.SplitAndAddLiquidity(cross(cur), marketId, math.ToInt64(seed), feeId,
		0, 0, 0, callerAddr(), 0)
	return liquidity
}

func buySide(cur realm, marketId string, buyYes bool, collateral *uint256.Uint,
	feeId string) *uint256.Uint {
	if collateral.IsZero() {
		return uint256.Zero()
	}
	fundPamm(cur, collateral)
	if buyYes {
		return pamm.BuyYes(cross(cur), marketId, math.ToInt64(collateral), 0, 0, feeId,
			callerAddr(), 0)
	}
	return pamm.BuyNo(cross(cur), marketId, math.ToInt64(collateral), 0, 0, feeId,
		callerAddr(), 0)
}

// requirePayment checks that the caller paid the collateral a constructor is
// about to spend from this realm. Only a direct user call can pay: in a MsgCall
// the chain credits the sent coins to this realm before execution. A MsgRun
// script also reports its coins in OriginSend, but they stay with the script's
// caller, so IsUserCall is required rather than IsUser. The coins must be
// exactly the amount, in the collateral denom only, so nothing is left here.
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
	sent := uint256.Zero()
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

// CreateNumericMarketAndSeed opens a scalar market and seeds its pool. The call
// sends the seed.
func CreateNumericMarketAndSeed(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool, seed int64, feeId string) (string, *uint256.Uint) {
	bound := math.ParseDecimal(threshold)
	seedAmount := math.Amount("seed", seed)
	paid := requirePayment(cur, seedAmount)
	marketId, _ := createMarket(cur, description, Scalar, op, bound, uint256.Zero(), close, dispute, canClose)
	liquidity := seedPool(cur, marketId, seedAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, liquidity
}

// CreateRatioMarketAndSeed opens a ratio market and seeds its pool. The call
// sends the seed.
func CreateRatioMarketAndSeed(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool, seed int64, feeId string) (string, *uint256.Uint) {
	bound := math.ParseDecimal(threshold)
	seedAmount := math.Amount("seed", seed)
	paid := requirePayment(cur, seedAmount)
	marketId, _ := createMarket(cur, description, Ratio, op, bound, uint256.Zero(), close, dispute, canClose)
	liquidity := seedPool(cur, marketId, seedAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, liquidity
}

// CreateNumericMarketSeedAndBuy opens a scalar market, seeds the pool, and buys
// one side. The call sends the seed plus the collateral of the buy.
func CreateNumericMarketSeedAndBuy(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool, seed int64, buyYes bool,
	collateral int64, feeId string) (string, *uint256.Uint) {
	bound := math.ParseDecimal(threshold)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	marketId, _ := createMarket(cur, description, Scalar, op, bound, uint256.Zero(), close, dispute, canClose)
	seedPool(cur, marketId, seedAmount, feeId)
	bought := buySide(cur, marketId, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, bought
}

// CreateRatioMarketSeedAndBuy opens a ratio market, seeds the pool, and buys one
// side. The call sends the seed plus the collateral of the buy.
func CreateRatioMarketSeedAndBuy(cur realm, description string, op Op, threshold string,
	close int64, dispute int64, canClose bool, seed int64, buyYes bool,
	collateral int64, feeId string) (string, *uint256.Uint) {
	bound := math.ParseDecimal(threshold)
	seedAmount := math.Amount("seed", seed)
	buyAmount := math.Amount("collateral", collateral)
	paid := requirePayment(cur, math.Add(seedAmount, buyAmount))
	marketId, _ := createMarket(cur, description, Ratio, op, bound, uint256.Zero(), close, dispute, canClose)
	seedPool(cur, marketId, seedAmount, feeId)
	bought := buySide(cur, marketId, buyYes, buyAmount, feeId)
	if paid {
		runtime.AssertOriginCall()
	}
	return marketId, bought
}

// Preview returns what a settlement would decide right now: whether a report
// exists, whether the condition holds, the reported value, and whether the
// market is ready to settle.
func Preview(marketId string) (bool, bool, *uint256.Uint, bool) {
	m := getMarket(marketId)
	if m.Report == nil {
		return false, false, uint256.Zero(), false
	}
	info := pamm.MarketInfo(marketId)
	outcome := evaluate(m)
	return true, outcome, m.Report.Value.Clone(), reportReady(m, info, outcome, nowUnix())
}

// ResolveExpiredFalse settles NO a report market that received no report by its
// close plus its expiry grace: its dispute window, and at least MinExpiryGrace.
// The source resolver pushes a resolution for a market that ended without its
// condition ever becoming observable. The grace leaves the relayers time to
// report the value at the close, and SubmitReport refuses a first report from
// the second this call is allowed, so a market without a report has one
// outcome. A market with a proof binding never takes a report, so it is refused
// here and stays pending after its close until a proof settles it.
func ResolveExpiredFalse(cur realm, marketId string) bool {
	m := getMarket(marketId)
	if m.Finalized {
		errors.Fail(errors.State, "market already settled")
	}
	if hasProofBinding(marketId) {
		errors.Fail(errors.State, "market settles from a state proof")
	}
	if m.Reported {
		errors.Fail(errors.State, "a report exists for the market")
	}
	if !reportWindowEnded(m, pamm.CloseOf(marketId), nowUnix()) {
		errors.Fail(errors.Timing, "the reporting window has not ended")
	}
	m.Finalized = true
	m.Outcome = false
	pamm.Resolve(cross(cur), marketId, false)
	chain.Emit("MarketResolved", "marketId", marketId, "outcome", "false")
	return false
}
