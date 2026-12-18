// Package payoutresolver creates router markets settled only by legacy Polygon
// ConditionalTokens proofs. It is not a custodian and never receives LP funds.
package payoutresolver

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/resolver"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/stateoracle"
)

const (
	ChainId  uint64 = 137
	Contract        = "0x4D97DCd97eC945f40cF65F87097ACe5EA0476045"
	FeeId           = "30"
)

// Condition is a value snapshot. The YES payout threshold uses a scale of
// 10^18. Until Settled is true, Outcome is not a reported result.
type Condition struct {
	MarketId, Requester, ConditionId string
	BlockNumberMin                   uint64
	Threshold                        string
	BlockNumber                      uint64
	Numerator, Denominator           string
	Settled, Outcome                 bool
}

var conditions = avl.NewTree()

// ConditionOf distinguishes our own markets from arbitrary markets that name
// this realm as resolver. No post-creation registration is possible.
func ConditionOf(marketId string) (Condition, bool) {
	v := conditions.Get(marketId)
	if v == nil {
		return Condition{}, false
	}
	return *v.(*Condition), true
}

func rejectPayment() {
	if len(unsafe.OriginSend()) != 0 {
		errors.Fail(errors.Transfer, "payout resolver accepts no coins")
	}
}

// CreatePayoutMarket registers the market and its proof condition in one call.
// The router sees this realm as creator, so include the original requester and
// condition in the ID preimage. A wallet seeds the empty pool separately via
// router.ProvideLiquidity; the resolver cannot forward a user's payment.
func CreatePayoutMarket(cur realm, description, conditionId string, blockNumberMin uint64,
	thresholdText string, close int64, canClose bool) (string, string) {
	rejectPayment()
	if strings.TrimSpace(description) == "" {
		errors.Fail(errors.Validation, "empty description")
	}
	if len(conditionId) != 66 || !strings.HasPrefix(conditionId, "0x") || strings.ToLower(conditionId) != conditionId {
		errors.Fail(errors.Validation, "expected a lowercase 0x-prefixed condition id")
	}
	// Validate the exact slot encoding before creating any market state.
	resolver.PayoutSlots(conditionId)
	if blockNumberMin == 0 {
		errors.Fail(errors.Validation, "block number is zero")
	}
	threshold := math.ParseDecimal(thresholdText)
	if threshold.IsZero() || threshold.Gt(math.Q()) || threshold.String() != thresholdText {
		errors.Fail(errors.Validation, "expected a decimal threshold between 1 and 1e18")
	}
	requester := cur.Previous().Address().String()
	label := description + " [Polygon CTF " + conditionId + " by " + requester + "]"
	id, noId := router.BootstrapMarket(cross(cur), label, unsafe.CurrentRealm().Address(), close,
		canClose, FeeId, 0, address(""))
	conditions.Set(id, &Condition{
		MarketId: id, Requester: requester, ConditionId: conditionId,
		BlockNumberMin: blockNumberMin, Threshold: thresholdText,
	})
	chain.Emit("RoutedPayoutCreated", "marketId", id, "conditionId", conditionId,
		"requester", requester, "blockNumberMin", strconv.FormatUint(blockNumberMin, 10), "threshold", thresholdText)
	return id, noId
}

// ConditionalTokens can report a split. A 1:1 split is YES at a threshold
// of one half, but NO for a market requiring a full YES payout.
func meetsThreshold(numerator, denominator, threshold *uint256.Uint) bool {
	return math.MulDiv(numerator, math.Q(), denominator).Gte(threshold)
}

// ResolvePayoutFromStateOracle verifies both slots against one registered
// header. Only an actual payout may trigger early close, never a deadline or
// a missing report. The arguments match the existing payout proof CLI.
func ResolvePayoutFromStateOracle(cur realm, marketId string, blockNumber uint64,
	accountProof, numeratorProof, denominatorProof string) bool {
	rejectPayment()
	condition, ok := ConditionOf(marketId)
	if !ok {
		errors.Fail(errors.NotFound, "market has no payout binding")
	}
	if condition.Settled {
		errors.Fail(errors.State, "market already settled")
	}
	if blockNumber < condition.BlockNumberMin {
		errors.Fail(errors.Timing, "block is before the minimum of the condition")
	}
	market := pamm.MarketInfo(marketId)
	early := time.Now().Unix() < market.Close
	if early && !market.CanClose {
		errors.Fail(errors.Timing, "market is not closed yet")
	}
	nSlot, dSlot := resolver.PayoutSlots(condition.ConditionId)
	denominator := stateoracle.VerifyAndStoreSlot(cross(cur), ChainId, blockNumber, Contract, dSlot, accountProof, denominatorProof)
	if denominator.IsZero() {
		errors.Fail(errors.State, "the condition has no reported payout at that block")
	}
	numerator := stateoracle.VerifyAndStoreSlot(cross(cur), ChainId, blockNumber, Contract, nSlot, accountProof, numeratorProof)
	outcome := meetsThreshold(numerator, denominator, math.ParseDecimal(condition.Threshold))
	if early {
		pamm.CloseMarket(cross(cur), marketId)
	}
	pamm.Resolve(cross(cur), marketId, outcome)
	condition.BlockNumber = blockNumber
	condition.Numerator = numerator.String()
	condition.Denominator = denominator.String()
	condition.Settled = true
	condition.Outcome = outcome
	conditions.Set(marketId, &condition)
	chain.Emit("RoutedPayoutResolved", "marketId", marketId, "blockNumber", strconv.FormatUint(blockNumber, 10),
		"outcome", strconv.FormatBool(outcome), "numerator", condition.Numerator, "denominator", condition.Denominator)
	return outcome
}
