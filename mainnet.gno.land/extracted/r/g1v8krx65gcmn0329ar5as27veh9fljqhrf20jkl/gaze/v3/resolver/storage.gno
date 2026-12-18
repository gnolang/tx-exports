// Storage proof markets and cross chain price average markets.
//
// The oracle realm of the port settles a market from a signed report. This file
// adds the state proof path. A market binds to one storage slot of one contract on
// one chain at one block, and any caller can settle it by presenting a Merkle
// Patricia Trie proof of the slot at that block. The proof is checked in
// r/gaze/stateoracle against the state root of that block, so the settlement
// depends on the attested root, not on a relayer report about this market.
//
// The second path binds a market to the average of a cumulative price counter over
// two blocks. Its time window depends on when the pair updated. See
// docs/STATE-ORACLE-SPEC.md for the derivation.
package resolver

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/mpt"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/stateoracle"
)

// StorageCondition binds a market to one storage slot of a foreign contract at
// one block. The market settles on the value of the slot at BlockNumber and at no
// other height.
type StorageCondition struct {
	MarketId    string
	ChainId     uint64
	Contract    string
	Slot        string
	BlockNumber uint64
	Op          Op
	Threshold   *uint256.Uint
	Upper       *uint256.Uint
	Value       *uint256.Uint
	Settled     bool
}

// TwapCondition binds a market to a cumulative price average over two blocks.
type TwapCondition struct {
	MarketId       string
	ChainId        uint64
	Contract       string
	CumulativeSlot string
	TimestampSlot  string
	BlockA         uint64
	BlockB         uint64
	Decimals       int64
	Op             Op
	Threshold      *uint256.Uint
	Upper          *uint256.Uint
	Average        *uint256.Uint
	Price          *uint256.Uint
	Seconds        int64
	Settled        bool
}

var (
	storageConditions *avl.Tree
	storageIndex      []string
	twapConditions    *avl.Tree
	twapIndex         []string
)

func init() {
	storageConditions = avl.NewTree()
	twapConditions = avl.NewTree()
	storageIndex = make([]string, 0, 16)
	twapIndex = make([]string, 0, 16)
}

// CreateStorageMarket opens a market that settles from the value of one foreign
// storage slot at one block, and binds it in the same call. The block is the
// exact height whose header settles the market, so it must be nonzero: the header
// registry refuses block zero.
func CreateStorageMarket(cur realm, description string, chainId uint64, contractAddr, storageSlot string,
	blockNumber uint64, op Op, thresholdText, upperText string,
	close int64, dispute int64, canClose bool) (string, string) {
	threshold, upper := math.ParseDecimal(thresholdText), math.ParseDecimal(upperText)
	requireBinding(chainId, contractAddr)
	requireSlot(storageSlot)
	if blockNumber == 0 {
		errors.Fail(errors.Validation, "block number is zero")
	}
	marketId, noId := createMarket(cur, description, Scalar, op, threshold, upper, close, dispute, canClose)
	storageConditions.Set(marketId, &StorageCondition{
		MarketId:    marketId,
		ChainId:     chainId,
		Contract:    contractAddr,
		Slot:        storageSlot,
		BlockNumber: blockNumber,
		Op:          op,
		Threshold:   threshold.Clone(),
		Upper:       upper.Clone(),
		Value:       uint256.Zero(),
	})
	storageIndex = append(storageIndex, marketId)
	chain.Emit("StorageMarketCreated", "marketId", marketId, "chainId", strconv.FormatUint(chainId, 10),
		"contract", contractAddr, "slot", storageSlot, "blockNumber", strconv.FormatUint(blockNumber, 10))
	return marketId, noId
}

// requireBinding refuses a binding that no proof could ever settle: a zero chain id
// or a contract that is not a 20 byte address.
func requireBinding(chainId uint64, contractAddr string) {
	if chainId == 0 {
		errors.Fail(errors.Validation, "chain id is zero")
	}
	if _, ok := mpt.AddressBytes(contractAddr); !ok {
		errors.Fail(errors.Validation, "contract must be a 20 byte hex address")
	}
}

// requireSlot refuses a storage slot that is not hex of at most 32 bytes and
// returns its 32 byte word, the form that the proof walk reads. A slot needs at
// least one hex digit, because the walk pads an empty slot to slot zero.
func requireSlot(storageSlot string) []byte {
	word, ok := mpt.WordBytes(storageSlot)
	if !ok || strings.TrimPrefix(strings.ToLower(storageSlot), "0x") == "" {
		errors.Fail(errors.Validation, "storage slot must be nonempty hex of at most 32 bytes")
	}
	return word
}

// hasProofBinding reports whether a market settles from a state proof. Such a
// market never takes a relayer report, because the proof is its only source.
func hasProofBinding(marketId string) bool {
	return storageConditions.Has(marketId) || twapConditions.Has(marketId) || payoutConditions.Has(marketId)
}

// StorageConditionOf returns a copy of the storage binding of a market. The copy
// shares no pointer with the stored binding.
func StorageConditionOf(marketId string) (StorageCondition, bool) {
	stored, ok := storageConditionPtr(marketId)
	if !ok {
		return StorageCondition{}, false
	}
	condition := *stored
	condition.Threshold = stored.Threshold.Clone()
	condition.Upper = stored.Upper.Clone()
	condition.Value = stored.Value.Clone()
	return condition, true
}

// storageConditionPtr returns the binding that the realm stores, so that a
// settlement writes through to the table rather than to a copy.
func storageConditionPtr(marketId string) (*StorageCondition, bool) {
	v := storageConditions.Get(marketId)
	if v == nil {
		return nil, false
	}
	return v.(*StorageCondition), true
}

// StorageMarketCount returns the number of storage bound markets.
func StorageMarketCount() int {
	return len(storageIndex)
}

// StorageMarketAt returns the market id at an index.
func StorageMarketAt(i int) (string, bool) {
	if i < 0 || i >= len(storageIndex) {
		return "", false
	}
	return storageIndex[i], true
}

// ResolveFromStateOracle settles a storage bound market from a Merkle proof of its
// slot at the block of the market. The caller supplies the proofs of the account
// and of the slot, the oracle realm verifies them against the header of that
// block and caches the value, and the market resolves on it. A proof taken at any
// other block does not verify against that header. Each proof is one string of
// comma separated hex nodes, as stateoracle.VerifyAndStoreSlot takes it, so a
// MsgCall can settle the market.
func ResolveFromStateOracle(cur realm, marketId, accountProof, storageProof string) bool {
	condition := openStorageCondition(marketId)
	value := stateoracle.VerifyAndStoreSlot(cross(cur), condition.ChainId, condition.BlockNumber,
		condition.Contract, condition.Slot, accountProof, storageProof)
	return settleStorage(cur, condition, value)
}

// ResolveFromVerifiedSlot settles a storage bound market from the value that the
// oracle realm already verified for its slot at the block of the market. It lets
// a caller pay for the proof once and settle every market on the same slot and
// block. A value verified at another block does not settle the market.
func ResolveFromVerifiedSlot(cur realm, marketId string) bool {
	condition := openStorageCondition(marketId)
	value, found := stateoracle.ReadSlot(condition.ChainId, condition.BlockNumber, condition.Contract, condition.Slot)
	if !found {
		errors.Fail(errors.NotFound, "slot is not verified at the block of the market")
	}
	return settleStorage(cur, condition, value)
}

// openStorageCondition returns the stored binding of a storage market that has
// not settled.
func openStorageCondition(marketId string) *StorageCondition {
	condition, ok := storageConditionPtr(marketId)
	if !ok {
		errors.Fail(errors.NotFound, "market has no storage binding")
	}
	if condition.Settled {
		errors.Fail(errors.State, "market already settled")
	}
	return condition
}

// settleStorage resolves a storage market on the value of its slot at its block.
func settleStorage(cur realm, condition *StorageCondition, value *uint256.Uint) bool {
	outcome := evaluateValue(condition.Op, value, condition.Threshold, condition.Upper)
	settleMarket(cross(cur), condition.MarketId, outcome)
	condition.Value = value.Clone()
	condition.Settled = true
	chain.Emit("StorageMarketResolved", "marketId", condition.MarketId, "blockNumber",
		strconv.FormatUint(condition.BlockNumber, 10), "value", value.String(), "outcome", boolString(outcome))
	return outcome
}

// CreateTwapMarket opens a market that settles from a verified cumulative price
// average between two blocks.
func CreateTwapMarket(cur realm, description string, chainId uint64, contractAddr, cumulativeSlot, timestampSlot string,
	blockA, blockB uint64, decimals int64, op Op, thresholdText, upperText string,
	close int64, dispute int64, canClose bool) (string, string) {
	threshold, upper := math.ParseDecimal(thresholdText), math.ParseDecimal(upperText)
	if blockA == 0 {
		errors.Fail(errors.Validation, "block A is zero")
	}
	if blockB <= blockA {
		errors.Fail(errors.Validation, "block B must be later than block A")
	}
	requireBinding(chainId, contractAddr)
	cumulative := requireSlot(cumulativeSlot)
	if mpt.EqualBytes(cumulative, requireSlot(timestampSlot)) {
		errors.Fail(errors.Validation, "the cumulative slot and the timestamp slot are the same")
	}
	if decimals < 0 || decimals > 36 {
		errors.Fail(errors.Validation, "decimals outside the supported range")
	}
	marketId, noId := createMarket(cur, description, Scalar, op, threshold, upper, close, dispute, canClose)
	condition := &TwapCondition{
		MarketId:       marketId,
		ChainId:        chainId,
		Contract:       contractAddr,
		CumulativeSlot: cumulativeSlot,
		TimestampSlot:  timestampSlot,
		BlockA:         blockA,
		BlockB:         blockB,
		Decimals:       decimals,
		Op:             op,
		Threshold:      threshold.Clone(),
		Upper:          upper.Clone(),
		Average:        uint256.Zero(),
		Price:          uint256.Zero(),
	}
	twapConditions.Set(marketId, condition)
	twapIndex = append(twapIndex, marketId)
	chain.Emit("TwapMarketCreated", "marketId", marketId, "chainId", strconv.FormatUint(chainId, 10),
		"contract", contractAddr, "blockA", strconv.FormatUint(blockA, 10), "blockB", strconv.FormatUint(blockB, 10))
	return marketId, noId
}

// TwapConditionOf returns a copy of the average binding of a market. The copy
// shares no pointer with the stored binding.
func TwapConditionOf(marketId string) (TwapCondition, bool) {
	stored, ok := twapConditionPtr(marketId)
	if !ok {
		return TwapCondition{}, false
	}
	condition := *stored
	condition.Threshold = stored.Threshold.Clone()
	condition.Upper = stored.Upper.Clone()
	condition.Average = stored.Average.Clone()
	condition.Price = stored.Price.Clone()
	return condition, true
}

// twapConditionPtr returns the binding that the realm stores.
func twapConditionPtr(marketId string) (*TwapCondition, bool) {
	v := twapConditions.Get(marketId)
	if v == nil {
		return nil, false
	}
	return v.(*TwapCondition), true
}

// TwapMarketCount returns the number of average bound markets.
func TwapMarketCount() int {
	return len(twapIndex)
}

// TwapMarketAt returns the market id at an index.
func TwapMarketAt(i int) (string, bool) {
	if i < 0 || i >= len(twapIndex) {
		return "", false
	}
	return twapIndex[i], true
}

// ResolveTwapFromStateOracle settles an average bound market. The caller supplies
// the proof of the cumulative slot and of the timestamp slot at both blocks, the
// oracle realm verifies them and computes the average, and the market resolves on
// the price that the average decodes to. Each proof is one string of comma
// separated hex nodes, as stateoracle.VerifyAndStoreSlot takes it.
func ResolveTwapFromStateOracle(cur realm, marketId string,
	accountProofA, cumulativeProofA, timestampProofA string,
	accountProofB, cumulativeProofB, timestampProofB string) bool {
	condition, ok := twapConditionPtr(marketId)
	if !ok {
		errors.Fail(errors.NotFound, "market has no average binding")
	}
	if condition.Settled {
		errors.Fail(errors.State, "market already settled")
	}
	average, seconds := stateoracle.VerifyAndComputeTwap(cross(cur), condition.ChainId,
		condition.BlockA, condition.BlockB, condition.Contract, condition.CumulativeSlot,
		condition.TimestampSlot,
		accountProofA, cumulativeProofA, timestampProofA,
		accountProofB, cumulativeProofB, timestampProofB)
	return settleTwap(cur, condition, average, seconds)
}

// ResolveTwapFromVerifiedAverage settles an average bound market from an average
// that the oracle realm already recorded for the same contract, slots, and blocks.
// The first market on a range pays for the six proofs, and every later market on
// that range settles without reading a proof.
func ResolveTwapFromVerifiedAverage(cur realm, marketId string) bool {
	condition, ok := twapConditionPtr(marketId)
	if !ok {
		errors.Fail(errors.NotFound, "market has no average binding")
	}
	if condition.Settled {
		errors.Fail(errors.State, "market already settled")
	}
	average, seconds, found := stateoracle.TwapOf(condition.ChainId, condition.BlockA, condition.BlockB,
		condition.Contract, condition.CumulativeSlot, condition.TimestampSlot)
	if !found {
		errors.Fail(errors.NotFound, "average is not recorded for that range")
	}
	return settleTwap(cur, condition, average, seconds)
}

func settleTwap(cur realm, condition *TwapCondition, average *uint256.Uint, seconds int64) bool {
	price := stateoracle.TwapPrice(average, condition.Decimals)
	outcome := evaluateValue(condition.Op, price, condition.Threshold, condition.Upper)
	settleMarket(cross(cur), condition.MarketId, outcome)
	condition.Average = average.Clone()
	condition.Price = price.Clone()
	condition.Seconds = seconds
	condition.Settled = true
	chain.Emit("TwapMarketResolved", "marketId", condition.MarketId, "average", average.String(),
		"price", price.String(), "seconds", strconv.FormatInt(seconds, 10), "outcome", boolString(outcome))
	return outcome
}

// evaluateValue applies the operator of a condition, and the upper bound when the
// condition carries one, to a verified value.
func evaluateValue(op Op, value, threshold, upper *uint256.Uint) bool {
	if !compare(op, value, threshold) {
		return false
	}
	if upper != nil && !upper.IsZero() {
		return value.Lte(upper)
	}
	return true
}

// settleMarket closes the collateral market when it is still open and resolves it.
func settleMarket(cur realm, marketId string, outcome bool) {
	m := getMarket(marketId)
	if m.Finalized {
		errors.Fail(errors.State, "market already settled")
	}
	info := pamm.MarketInfo(marketId)
	if nowUnix() < info.Close {
		if !info.CanClose {
			errors.Fail(errors.Timing, "market is not closed yet")
		}
		pamm.CloseMarket(cross(cur), marketId)
	}
	m.Finalized = true
	m.Outcome = outcome
	pamm.Resolve(cross(cur), marketId, outcome)
	chain.Emit("MarketResolved", "marketId", marketId, "outcome", boolString(outcome))
}

// renderStorage adds the storage and average markets to the realm view.
func renderStorage() string {
	out := "\n## Storage markets\n"
	for i := 0; i < len(storageIndex); i++ {
		condition, ok := StorageConditionOf(storageIndex[i])
		if !ok {
			continue
		}
		out += "\n### " + condition.MarketId + "\n"
		out += "- chain: " + strconv.FormatUint(condition.ChainId, 10) + "\n"
		out += "- contract: " + condition.Contract + "\n"
		out += "- slot: " + condition.Slot + "\n"
		out += "- block: " + strconv.FormatUint(condition.BlockNumber, 10) + "\n"
		out += "- threshold: " + condition.Threshold.String() + "\n"
		if condition.Settled {
			out += "- value: " + condition.Value.String() + "\n"
		}
	}
	out += "\n## Average markets\n"
	for i := 0; i < len(twapIndex); i++ {
		condition, ok := TwapConditionOf(twapIndex[i])
		if !ok {
			continue
		}
		out += "\n### " + condition.MarketId + "\n"
		out += "- chain: " + strconv.FormatUint(condition.ChainId, 10) + "\n"
		out += "- contract: " + condition.Contract + "\n"
		out += "- blocks: " + strconv.FormatUint(condition.BlockA, 10) + " to " +
			strconv.FormatUint(condition.BlockB, 10) + "\n"
		out += "- decimals: " + strconv.FormatInt(condition.Decimals, 10) + "\n"
		out += "- threshold: " + condition.Threshold.String() + "\n"
		if condition.Settled {
			out += "- average: " + condition.Average.String() + "\n"
			out += "- price: " + condition.Price.String() + "\n"
			out += "- seconds: " + strconv.FormatInt(condition.Seconds, 10) + "\n"
		}
	}
	return out
}
