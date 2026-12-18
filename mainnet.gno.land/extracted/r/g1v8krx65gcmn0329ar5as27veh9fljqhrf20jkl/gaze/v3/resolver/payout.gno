// Payout markets that mirror a conditional token framework.
//
// Polymarket settles a binary market on Polygon when its oracle calls
// reportPayouts on the ConditionalTokens contract. The contract stores the answer
// in two tables keyed by the condition id: payoutNumerators holds one number per
// outcome, and payoutDenominator holds their sum. Both are zero until the oracle
// reports, and reportPayouts refuses to write them twice.
//
// One slot cannot carry that answer. A numerator of zero means NO for a resolved
// condition and nothing at all for an open one, so a market bound to the YES
// numerator alone would settle NO from a proof taken before the oracle reported.
// A payout market therefore proves the YES numerator and the denominator at the
// same block and settles only when the denominator is set. The market resolves YES
// when the YES share of the payout, scaled by 1e18, meets the threshold, so a
// threshold of 1e18 asks for a clean YES and a 50-50 split resolves NO. A payout
// market is therefore a binary market on the payout ratio, not a copy of the
// Polymarket position. See docs/STATE-ORACLE-SPEC.md section 5 for the slot
// derivation.
//
// Unlike a storage market, a payout market binds a lowest block rather than one
// exact block. The oracle reports at a block that nobody knows when the mirror
// opens, so an exact block would leave a mirror unable to settle when the report
// comes later. The lower bound keeps the result determinate: reportPayouts writes
// the numerators and the denominator once, in one transaction, and refuses a
// second report, so every block at which the denominator is set holds the same
// payout, and every earlier block is refused. This relies on the bound contract
// being ConditionalTokens, which is not a proxy.
package resolver

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/mpt"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/stateoracle"
)

// Storage positions of the two payout tables in the ConditionalTokens contract
// that Polymarket uses on Polygon (0x4D97DCd97eC945f40cF65F87097ACe5EA0476045).
// Slots 0 to 2 hold the ERC165 and ERC1155 tables that it inherits.
const (
	PayoutNumeratorsSlot  = 3
	PayoutDenominatorSlot = 4
)

// PayoutCondition binds a market to the reported payout of one condition.
// BlockNumberMin is the lowest block whose proof the market accepts, and
// BlockNumber records the block whose proof settled it.
type PayoutCondition struct {
	MarketId        string
	ChainId         uint64
	Contract        string
	ConditionId     string
	NumeratorSlot   string
	DenominatorSlot string
	BlockNumberMin  uint64
	Threshold       *uint256.Uint
	Numerator       *uint256.Uint
	Denominator     *uint256.Uint
	BlockNumber     uint64
	Settled         bool
}

var (
	payoutConditions *avl.Tree
	payoutIndex      []string
)

func init() {
	payoutConditions = avl.NewTree()
	payoutIndex = make([]string, 0, 16)
}

// PayoutSlots returns the storage slots of the YES numerator and of the
// denominator of a condition. The numerator table maps a condition id to a
// dynamic array, so its elements start at keccak(keccak(id . 3)), and the YES
// outcome is element zero. The denominator sits at keccak(id . 4).
func PayoutSlots(conditionId string) (string, string) {
	id, ok := mpt.HexToBytes(conditionId)
	if !ok || len(id) != 32 {
		errors.Fail(errors.Validation, "condition id must be 32 bytes of hex")
	}
	numerator := mpt.Keccak(mpt.Keccak(mappingKey(id, PayoutNumeratorsSlot)))
	denominator := mpt.Keccak(mappingKey(id, PayoutDenominatorSlot))
	return mpt.BytesToHex(numerator), mpt.BytesToHex(denominator)
}

// mappingKey returns the 64 byte preimage of a Solidity mapping entry: the key
// followed by the slot of the mapping as a 32 byte word.
func mappingKey(key []byte, slot byte) []byte {
	out := make([]byte, 64)
	copy(out, key)
	out[63] = slot
	return out
}

// CreatePayoutMarket opens a market that settles from the payout that a
// conditional token contract recorded for one condition. The threshold is the
// YES share of the payout scaled by 1e18, and it must be above zero and at most
// 1e18. blockNumberMin is the lowest block whose proof the market accepts; a
// proof at any later block with a reported payout settles the market.
func CreatePayoutMarket(cur realm, description string, chainId uint64, contractAddr, conditionId string,
	blockNumberMin uint64, thresholdText string, close int64, dispute int64, canClose bool) (string, string) {
	threshold := math.ParseDecimal(thresholdText)
	requireBinding(chainId, contractAddr)
	if blockNumberMin == 0 {
		errors.Fail(errors.Validation, "block number is zero")
	}
	if threshold.IsZero() || threshold.Gt(math.Q()) {
		errors.Fail(errors.Validation, "threshold must be above zero and at most 1e18")
	}
	numeratorSlot, denominatorSlot := PayoutSlots(conditionId)
	marketId, noId := createMarket(cur, description, Scalar, GTE, threshold, uint256.Zero(), close, dispute, canClose)
	condition := &PayoutCondition{
		MarketId:        marketId,
		ChainId:         chainId,
		Contract:        contractAddr,
		ConditionId:     conditionId,
		NumeratorSlot:   numeratorSlot,
		DenominatorSlot: denominatorSlot,
		BlockNumberMin:  blockNumberMin,
		Threshold:       threshold.Clone(),
		Numerator:       uint256.Zero(),
		Denominator:     uint256.Zero(),
	}
	payoutConditions.Set(marketId, condition)
	payoutIndex = append(payoutIndex, marketId)
	chain.Emit("PayoutMarketCreated", "marketId", marketId, "chainId", strconv.FormatUint(chainId, 10),
		"contract", contractAddr, "conditionId", conditionId,
		"blockNumberMin", strconv.FormatUint(blockNumberMin, 10))
	return marketId, noId
}

// PayoutConditionOf returns a copy of the payout binding of a market. The copy
// shares no pointer with the stored binding.
func PayoutConditionOf(marketId string) (PayoutCondition, bool) {
	v := payoutConditions.Get(marketId)
	if v == nil {
		return PayoutCondition{}, false
	}
	stored := v.(*PayoutCondition)
	condition := *stored
	condition.Threshold = stored.Threshold.Clone()
	condition.Numerator = stored.Numerator.Clone()
	condition.Denominator = stored.Denominator.Clone()
	return condition, true
}

// PayoutMarketCount returns the number of payout bound markets.
func PayoutMarketCount() int {
	return len(payoutIndex)
}

// PayoutMarketAt returns the market id at an index.
func PayoutMarketAt(i int) (string, bool) {
	if i < 0 || i >= len(payoutIndex) {
		return "", false
	}
	return payoutIndex[i], true
}

// ResolvePayoutFromStateOracle settles a payout bound market. The caller supplies
// a registered block at or above the minimum of the market, the account proof of
// the contract, and the storage proofs of the YES numerator and of the
// denominator at that block. The market refuses to settle while the denominator
// is zero, because the oracle has not reported yet. Each proof is one string of
// comma separated hex nodes, as stateoracle.VerifyAndStoreSlot takes it.
func ResolvePayoutFromStateOracle(cur realm, marketId string, blockNumber uint64,
	accountProof, numeratorProof, denominatorProof string) bool {
	v := payoutConditions.Get(marketId)
	if v == nil {
		errors.Fail(errors.NotFound, "market has no payout binding")
	}
	condition := v.(*PayoutCondition)
	if condition.Settled {
		errors.Fail(errors.State, "market already settled")
	}
	if blockNumber < condition.BlockNumberMin {
		errors.Fail(errors.Timing, "block is before the minimum of the condition")
	}
	denominator := stateoracle.VerifyAndStoreSlot(cross(cur), condition.ChainId, blockNumber,
		condition.Contract, condition.DenominatorSlot, accountProof, denominatorProof)
	if denominator.IsZero() {
		errors.Fail(errors.State, "the condition has no reported payout at that block")
	}
	numerator := stateoracle.VerifyAndStoreSlot(cross(cur), condition.ChainId, blockNumber,
		condition.Contract, condition.NumeratorSlot, accountProof, numeratorProof)
	outcome := payoutOutcome(numerator, denominator, condition.Threshold)
	settleMarket(cross(cur), marketId, outcome)
	condition.Numerator = numerator.Clone()
	condition.Denominator = denominator.Clone()
	condition.BlockNumber = blockNumber
	condition.Settled = true
	chain.Emit("PayoutMarketResolved", "marketId", marketId, "blockNumber", strconv.FormatUint(blockNumber, 10),
		"numerator", numerator.String(), "denominator", denominator.String(), "outcome", boolString(outcome))
	return outcome
}

// payoutOutcome decides a payout market: YES when the YES share of the payout,
// numerator / denominator scaled by 1e18, is at or above the threshold. The market
// is binary on that ratio, so a 50-50 payout of [1, 1] resolves YES at a threshold
// of 5e17 and NO at any threshold above it, while a Polymarket position on the same
// split pays half to each side.
func payoutOutcome(numerator, denominator, threshold *uint256.Uint) bool {
	return math.MulDiv(numerator, math.Q(), denominator).Gte(threshold)
}

// renderPayout adds the payout markets to the realm view.
func renderPayout() string {
	out := "\n## Payout markets\n"
	for i := 0; i < len(payoutIndex); i++ {
		condition, ok := PayoutConditionOf(payoutIndex[i])
		if !ok {
			continue
		}
		out += "\n### " + condition.MarketId + "\n"
		out += "- chain: " + strconv.FormatUint(condition.ChainId, 10) + "\n"
		out += "- contract: " + condition.Contract + "\n"
		out += "- condition: " + condition.ConditionId + "\n"
		out += "- block at least: " + strconv.FormatUint(condition.BlockNumberMin, 10) + "\n"
		out += "- threshold: " + condition.Threshold.String() + "\n"
		if condition.Settled {
			out += "- payout: " + condition.Numerator.String() + " of " + condition.Denominator.String() + "\n"
			out += "- settled at block: " + strconv.FormatUint(condition.BlockNumber, 10) + "\n"
		}
	}
	return out
}
