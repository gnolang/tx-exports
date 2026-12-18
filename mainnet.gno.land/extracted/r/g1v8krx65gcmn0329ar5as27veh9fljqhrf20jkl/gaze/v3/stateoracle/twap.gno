package stateoracle

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// This file turns two verified headers into a manipulation resistant price
// average.
//
// A Uniswap V2 pair stores a cumulative price in each block that it is touched.
// The cumulative value is the sum of the marginal price over every second since
// the pair was created, encoded as a Q112.112 fixed point number, so the
// difference between two readings divided by the seconds between them is the
// average price over that window. The window is defined by the timestamp that the
// pair itself recorded in its reserves slot, not by the timestamp of the block
// header, because a pair that nobody traded does not advance its cumulative
// counters and a header based divisor would dilute the average with seconds that
// carry no observation.
//
// The average weights each price by how long it held. A price that is moved by dP
// for dt seconds of a window of W seconds moves the average by dP * dt / W, so a
// longer window dilutes a short distortion but does not bound it. The realm records
// the window in seconds next to the average and does not enforce a minimum;
// docs/STATE-ORACLE-SPEC.md recommends at least thirty minutes.

// VerifyAndComputeTwap verifies the cumulative slot and the timestamp slot at both
// blocks and records the average between them. Every proof is checked against the
// registered header of its block, so the average is a fact about the foreign chain
// and any caller may produce it.
//
// The timestamp slot is the reserves slot of a Uniswap V2 pair, which packs the
// two reserves and the timestamp of the last update into one word. The time is the
// top 32 bits of that word. The second result is the number of seconds the average
// covers.
//
// The record is keyed by the contract, both slots, and both blocks. A second call
// for a recorded range still checks its proofs and returns the record. A caller
// that only needs the recorded average reads it with TwapOf without any proof.
//
// Each proof is one string of comma separated hex nodes, as in VerifyAndStoreSlot.
func VerifyAndComputeTwap(cur realm, chainId, blockA, blockB uint64, contractAddr, cumulativeSlot, timestampSlot string,
	accountProofA, cumulativeProofA, timestampProofA string,
	accountProofB, cumulativeProofB, timestampProofB string) (*uint256.Uint, int64) {
	if blockB <= blockA {
		errors.Fail(errors.Validation, "block B must be later than block A")
	}
	if sameSlot(cumulativeSlot, timestampSlot) {
		errors.Fail(errors.Validation, "the cumulative slot and the timestamp slot are the same")
	}
	cumulativeA := VerifyAndStoreSlot(cross(cur), chainId, blockA, contractAddr, cumulativeSlot, accountProofA, cumulativeProofA)
	timeA := VerifyAndStoreSlot(cross(cur), chainId, blockA, contractAddr, timestampSlot, accountProofA, timestampProofA)
	cumulativeB := VerifyAndStoreSlot(cross(cur), chainId, blockB, contractAddr, cumulativeSlot, accountProofB, cumulativeProofB)
	timeB := VerifyAndStoreSlot(cross(cur), chainId, blockB, contractAddr, timestampSlot, accountProofB, timestampProofB)

	secondsA := packedTimestamp(timeA)
	secondsB := packedTimestamp(timeB)
	if secondsB <= secondsA {
		errors.Fail(errors.State, "the pair recorded no update between the blocks")
	}
	delta := CumulativeDelta(cumulativeA, cumulativeB)
	seconds := secondsB - secondsA
	average := new(uint256.Uint).Div(delta, math.U64(uint64(seconds)))

	contract := normalizeAddress(contractAddr)
	slot := normalizeSlot(cumulativeSlot)
	stampSlot := normalizeSlot(timestampSlot)
	key := twapKey(chainId, contract, slot, stampSlot, blockA, blockB)
	if v := twaps.Get(key); v != nil {
		record := v.(*Twap)
		return decimalToUint(record.Average), record.Seconds
	}
	record := &Twap{
		ChainId:       chainId,
		Contract:      contract,
		Slot:          slot,
		TimestampSlot: stampSlot,
		BlockA:        blockA,
		BlockB:        blockB,
		CumulativeA:   cumulativeA.String(),
		CumulativeB:   cumulativeB.String(),
		Seconds:       seconds,
		Average:       average.String(),
		Reader:        callerAddr(),
		ComputedAt:    nowUnix(),
	}
	twaps.Set(key, record)
	twapIndex = append(twapIndex, key)
	chain.Emit("TwapVerified", "chainId", strconv.FormatUint(chainId, 10),
		"contract", contract, "slot", slot, "timestampSlot", stampSlot,
		"blockA", strconv.FormatUint(blockA, 10), "blockB", strconv.FormatUint(blockB, 10),
		"seconds", strconv.FormatInt(seconds, 10), "average", record.Average)
	return average, seconds
}

// CumulativeDelta returns the difference between two cumulative readings of a
// uint256 counter that is allowed to overflow. The source contract lets the sum
// wrap, and the difference of two readings stays correct as long as the counter
// wrapped at most once between them.
func CumulativeDelta(a, b *uint256.Uint) *uint256.Uint {
	if b.Gte(a) {
		return new(uint256.Uint).Sub(b, a)
	}
	max := new(uint256.Uint).SetAllOne()
	delta := new(uint256.Uint).Sub(max, a)
	delta = new(uint256.Uint).Add(delta, b)
	return new(uint256.Uint).Add(delta, uint256.One())
}

// TwapPrice decodes a Q112.112 average into a price scaled by 1e18. The decimals
// argument adjusts for the decimal places of the two assets, so the USDC/WETH pair
// with six and eighteen decimals passes twelve.
func TwapPrice(average *uint256.Uint, decimals int64) *uint256.Uint {
	if decimals < 0 || decimals > 36 {
		errors.Fail(errors.Validation, "decimals outside the supported range")
	}
	scale := pow10(18 + decimals)
	return math.MulDiv(average, scale, q112())
}

// TwapPriceOf reads a recorded average and decodes it into a price scaled by 1e18.
// The second result is false when no average has been computed for that range.
func TwapPriceOf(chainId, blockA, blockB uint64, contractAddr, cumulativeSlot, timestampSlot string, decimals int64) (*uint256.Uint, bool) {
	average, _, ok := TwapOf(chainId, blockA, blockB, contractAddr, cumulativeSlot, timestampSlot)
	if !ok {
		return nil, false
	}
	return TwapPrice(average, decimals), true
}

// q112 returns 2^112, the denominator of the Q112.112 encoding.
func q112() *uint256.Uint {
	return new(uint256.Uint).Lsh(uint256.One(), 112)
}

// pow10 returns 10^n as a uint256.
func pow10(n int64) *uint256.Uint {
	out := uint256.One()
	ten := math.U64(10)
	for i := int64(0); i < n; i++ {
		out = new(uint256.Uint).Mul(out, ten)
	}
	return out
}

// packedTimestamp reads the top 32 bits of a packed reserves word, which is the
// timestamp of the last update that a Uniswap V2 pair recorded.
func packedTimestamp(word *uint256.Uint) int64 {
	shifted := new(uint256.Uint).Rsh(word, 224)
	return math.ToInt64(shifted)
}

func sameSlot(a, b string) bool {
	return normalizeSlot(a) == normalizeSlot(b)
}
